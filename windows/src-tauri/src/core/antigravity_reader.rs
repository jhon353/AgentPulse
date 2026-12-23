use crate::core::models::{
    path_basename, AgentRun, ContextUsage, Provider, RunStatus, SourceSnapshot, SummaryText,
};
use rusqlite::{Connection, OpenFlags};
use serde::Deserialize;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;
use uuid::Uuid;

#[derive(Debug, Clone, Deserialize)]
struct StepTool {
    name: Option<String>,
    args: Option<HashMap<String, Value>>,
}

#[derive(Debug, Clone, Deserialize)]
struct Step {
    step_index: i64,
    #[serde(rename = "type")]
    step_type: String,
    status: String,
    model: Option<String>,
    content: Option<String>,
    tool_calls: Option<Vec<StepTool>>,
    input_tokens: Option<u64>,
    cache_read_tokens: Option<u64>,
    output_tokens: Option<u64>,
}

#[derive(Clone)]
struct TailInfo {
    modified: f64,
    size: u64,
    steps: Vec<Step>,
    context_usage: Option<ContextUsage>,
    context_model: Option<String>,
}

struct ResolvedState {
    status: RunStatus,
    detail: String,
    inferred: bool,
    summary: String,
}

pub struct AntigravityReader {
    root: PathBuf,
    cached_tails: HashMap<String, TailInfo>,
}

impl AntigravityReader {
    pub fn new(home: PathBuf) -> Self {
        Self {
            root: home.join(".gemini").join("antigravity"),
            cached_tails: HashMap::new(),
        }
    }

    pub fn read(&mut self, now: f64) -> SourceSnapshot {
        let index = self.root.join("conversation_summaries.db");
        if !index.exists() {
            return SourceSnapshot {
                note: "未找到 Antigravity 本机会话索引".into(),
                ..Default::default()
            };
        }

        let index_str = index.to_string_lossy();
        let has_wal = Path::new(&format!("{index_str}-wal")).exists();
        let has_shm = Path::new(&format!("{index_str}-shm")).exists();
        let has_journal = Path::new(&format!("{index_str}-journal")).exists();

        let normalized = index_str.replace('\\', "/");
        let prefix = if normalized.starts_with('/') {
            "file:"
        } else {
            "file:///"
        };
        let suffix = if (has_wal && has_shm) || has_journal {
            "?mode=ro"
        } else {
            "?mode=ro&immutable=1"
        };
        let uri = format!("{prefix}{normalized}{suffix}");

        let flags = OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_URI;
        let conn = match Connection::open_with_flags(&uri, flags)
            .or_else(|_| Connection::open_with_flags(&index, OpenFlags::SQLITE_OPEN_READ_ONLY))
        {
            Ok(c) => c,
            Err(_) => {
                return SourceSnapshot {
                    note: "无法读取 Antigravity 本机会话索引".into(),
                    ..Default::default()
                };
            }
        };
        let _ = conn.busy_timeout(std::time::Duration::from_millis(80));

        let query = r#"
            SELECT conversation_id, substr(title, 1, 140), workspace_uris, status,
                   CAST(strftime('%s', last_user_input_time) AS REAL),
                   CAST(strftime('%s', last_modified_time) AS REAL),
                   step_count, not_fully_idle, killed
              FROM conversation_summaries
             WHERE nesting_depth = 0 AND coalesce(parent_conversation_id, '') = ''
             ORDER BY last_modified_time DESC LIMIT 80
        "#;

        let mut stmt = match conn.prepare(query) {
            Ok(s) => s,
            Err(_) => {
                return SourceSnapshot {
                    note: "Antigravity 会话索引暂时不可用或格式不兼容".into(),
                    ..Default::default()
                };
            }
        };

        let rows_iter = match stmt.query_map([], |row| {
            Ok((
                row.get::<_, Option<String>>(0)?.unwrap_or_default(),
                row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                row.get::<_, Option<String>>(2)?.unwrap_or_default(),
                row.get::<_, Option<String>>(3)?.unwrap_or_default(),
                row.get::<_, Option<f64>>(4)?.unwrap_or(0.0),
                row.get::<_, Option<f64>>(5)?.unwrap_or(0.0),
                row.get::<_, Option<i64>>(6)?.unwrap_or(0),
                row.get::<_, Option<i64>>(7)?.unwrap_or(0) != 0,
                row.get::<_, Option<i64>>(8)?.unwrap_or(0) != 0,
            ))
        }) {
            Ok(r) => r,
            Err(_) => {
                return SourceSnapshot {
                    note: "暂时无法读取 Antigravity 会话，稍后重试".into(),
                    ..Default::default()
                };
            }
        };

        let mut runs = Vec::new();
        let mut seen = HashSet::new();
        for item in rows_iter.flatten() {
            let (id, raw_title, workspace_json, status, start, db_date, count, busy, killed) = item;
            if Uuid::parse_str(&id).is_err() {
                continue;
            }
            let db_age = now - db_date;
            if !(-60.0..=604_800.0).contains(&db_age) {
                continue;
            }
            seen.insert(id.clone());

            let tail = self.latest_tail(&id);
            let effective_date = match tail.as_ref().map(|t| t.modified) {
                Some(m) if m > db_date && m <= now + 60.0 => m,
                _ => db_date,
            };
            let age = now - effective_date;
            let stall_age = match tail.as_ref().map(|t| t.modified) {
                Some(m) if m >= db_date - 5.0 && m <= now + 60.0 => (now - m).max(0.0),
                _ => age.max(0.0),
            };

            let last = tail.as_ref().and_then(|t| t.steps.last());
            let previous = tail
                .as_ref()
                .filter(|t| t.steps.len() >= 2)
                .map(|t| &t.steps[t.steps.len() - 2]);

            let resolved = Self::resolve_state(
                &status, age, stall_age, busy, killed, count, last, previous,
            );
            let folder = Self::local_workspace(&workspace_json);
            let title = raw_title.split_whitespace().collect::<Vec<_>>().join(" ");
            let model = last
                .and_then(|s| s.model.clone())
                .or_else(|| previous.and_then(|s| s.model.clone()))
                .or_else(|| tail.as_ref().and_then(|t| t.context_model.clone()))
                .unwrap_or_default();

            let project = folder
                .as_deref()
                .and_then(path_basename)
                .unwrap_or("Antigravity")
                .to_string();

            runs.push(AgentRun {
                id: format!("antigravity:{id}"),
                provider: Provider::Antigravity,
                title: if title.is_empty() {
                    "Antigravity 会话".into()
                } else {
                    title
                },
                project,
                status: resolved.status,
                detail: resolved.detail,
                started: if start > 0.0 && start <= effective_date {
                    start
                } else {
                    effective_date
                },
                updated: effective_date,
                model,
                folder,
                inferred: resolved.inferred,
                summary: resolved.summary,
                client: String::new(),
                context_usage: tail.and_then(|t| t.context_usage),
            });
        }

        self.cached_tails.retain(|k, _| seen.contains(k));
        let note = if runs.is_empty() {
            "近 7 天暂无可读取的会话".into()
        } else {
            String::new()
        };
        SourceSnapshot {
            runs,
            samples: Vec::new(),
            note,
        }
    }

    fn local_workspace(json: &str) -> Option<String> {
        let paths: Vec<String> = serde_json::from_str(json).ok()?;
        for uri in paths {
            if let Some(rest) = uri.strip_prefix("file:///") {
                let decoded = percent_decode(rest);
                // Windows file URI like file:///C:/Users/... -> C:\Users\...
                if decoded.len() >= 2 && decoded.as_bytes()[1] == b':' {
                    return Some(decoded.replace('/', "\\"));
                }
                return Some(format!("/{decoded}"));
            }
        }
        None
    }

    pub fn estimated_context_window(model: &str, observed_tokens: u64) -> u64 {
        let lower = model.to_lowercase();
        if lower.contains("gemini") {
            return if observed_tokens > 512_000 {
                1_000_000
            } else {
                512_000
            };
        }
        if lower.contains("claude") {
            if lower.contains("5-")
                || lower.contains("5.")
                || lower.contains("4-6")
                || lower.contains("4.6")
                || observed_tokens > 200_000
            {
                return if observed_tokens > 512_000 {
                    1_000_000
                } else {
                    512_000
                };
            }
            return 200_000;
        }
        if lower.contains("gpt-") || lower.starts_with("o3") || lower.starts_with("o4") {
            if observed_tokens > 512_000 {
                return 1_000_000;
            }
            return if observed_tokens > 256_000 {
                512_000
            } else {
                256_000
            };
        }
        if observed_tokens > 512_000 {
            1_000_000
        } else {
            512_000
        }
    }

    fn latest_tail(&mut self, id: &str) -> Option<TailInfo> {
        let path = self
            .root
            .join("brain")
            .join(id)
            .join(".system_generated")
            .join("logs")
            .join("transcript.jsonl");
        let meta = fs::symlink_metadata(&path).ok()?;
        if !meta.is_file() || meta.file_type().is_symlink() || meta.len() == 0 {
            return None;
        }
        let modified = meta
            .modified()
            .ok()?
            .duration_since(UNIX_EPOCH)
            .ok()?
            .as_secs_f64();
        let size = meta.len();

        if let Some(prior) = self.cached_tails.get(id) {
            if (prior.modified - modified).abs() < 0.0001 && prior.size == size {
                return Some(prior.clone());
            }
        }

        let mut file = File::open(&path).ok()?;
        let limit: u64 = 256 * 1024;
        let offset = size.saturating_sub(limit);
        file.seek(SeekFrom::Start(offset)).ok()?;
        let mut data = Vec::new();
        file.take(limit).read_to_end(&mut data).ok()?;

        let mut lines: Vec<&[u8]> = data
            .split(|&b| b == b'\n')
            .map(|l| l.strip_suffix(b"\r").unwrap_or(l))
            .filter(|l| !l.is_empty())
            .collect();
        if offset > 0 && !lines.is_empty() {
            lines.remove(0);
        }
        let last_line = *lines.last()?;
        let Ok(last_step) = serde_json::from_slice::<Step>(last_line) else {
            let empty = TailInfo {
                modified,
                size,
                steps: Vec::new(),
                context_usage: None,
                context_model: None,
            };
            self.cached_tails.insert(id.to_string(), empty.clone());
            return Some(empty);
        };

        let mut steps = Vec::new();
        if lines.len() >= 2 {
            if let Ok(prev_step) = serde_json::from_slice::<Step>(lines[lines.len() - 2]) {
                steps.push(prev_step);
            }
        }
        steps.push(last_step.clone());

        let mut context_usage = None;
        let mut context_model: Option<String> = None;
        for (idx, line) in lines.iter().rev().take(24).enumerate() {
            let step = if idx == 0 {
                Some(last_step.clone())
            } else {
                serde_json::from_slice::<Step>(line).ok()
            };
            let Some(step) = step else { continue };
            if step.step_type == "CHECKPOINT" {
                let summary_tokens = step.output_tokens.unwrap_or(0);
                let limit_tokens = Self::estimated_context_window(
                    context_model
                        .as_deref()
                        .or(step.model.as_deref())
                        .unwrap_or(""),
                    summary_tokens,
                );
                context_usage = Some(ContextUsage::new(summary_tokens, limit_tokens, true, true));
                break;
            }
            let total = step.input_tokens.unwrap_or(0)
                + step.cache_read_tokens.unwrap_or(0)
                + step.output_tokens.unwrap_or(0);
            if total > 0 && (step.step_type == "PLANNER_RESPONSE" || step.model.is_some()) {
                let m = step.model.as_deref().unwrap_or("");
                if !m.is_empty() {
                    context_model = Some(m.to_string());
                }
                let limit_tokens = Self::estimated_context_window(m, total);
                context_usage = Some(ContextUsage::new(total, limit_tokens, true, false));
                break;
            }
        }

        let info = TailInfo {
            modified,
            size,
            steps,
            context_usage,
            context_model,
        };
        self.cached_tails.insert(id.to_string(), info.clone());
        Some(info)
    }

    fn is_waiting_db_status(status: &str) -> bool {
        let u = status.to_uppercase();
        u.contains("WAITING")
            || u.contains("APPROVAL")
            || u.contains("AWAITING")
            || u.contains("PENDING_USER")
    }

    fn is_waiting_step_status(status: &str) -> bool {
        let u = status.to_uppercase();
        u.contains("WAIT")
            || u.contains("APPROV")
            || u.contains("PENDING_USER")
            || u.contains("PENDING_CONFIRM")
            || u.contains("AWAIT")
    }

    fn val_str(v: &Value) -> Option<String> {
        let s = v.as_str()?;
        let t = s.trim();
        if t.starts_with('"') && t.ends_with('"') {
            if let Ok(decoded) = serde_json::from_str::<String>(t) {
                return Some(decoded);
            }
        }
        Some(s.to_string())
    }

    fn val_bool(v: &Value) -> Option<bool> {
        if let Some(b) = v.as_bool() {
            return Some(b);
        }
        match v.as_str()?.trim().to_lowercase().as_str() {
            "true" => Some(true),
            "false" => Some(false),
            _ => None,
        }
    }

    fn val_obj(v: &Value) -> Option<serde_json::Map<String, Value>> {
        if let Some(o) = v.as_object() {
            return Some(o.clone());
        }
        let s = v.as_str()?;
        serde_json::from_str::<Value>(s)
            .ok()?
            .as_object()
            .cloned()
    }

    fn val_arr(v: &Value) -> Option<Vec<Value>> {
        if let Some(a) = v.as_array() {
            return Some(a.clone());
        }
        let s = v.as_str()?;
        serde_json::from_str::<Value>(s).ok()?.as_array().cloned()
    }

    fn extract_question_prompt(args: &HashMap<String, Value>) -> Option<String> {
        if let Some(qs) = args.get("questions").and_then(Self::val_arr) {
            for item in qs {
                if let Some(obj) = Self::val_obj(&item) {
                    for key in ["question", "title", "prompt", "text", "header"] {
                        if let Some(raw) = obj.get(key).and_then(Self::val_str) {
                            let ex = SummaryText::excerpt(&raw, 96);
                            if !ex.is_empty() {
                                return Some(ex);
                            }
                        }
                    }
                } else if let Some(raw) = Self::val_str(&item) {
                    let ex = SummaryText::excerpt(&raw, 96);
                    if !ex.is_empty() {
                        return Some(ex);
                    }
                }
            }
        }
        for key in ["question", "title", "prompt", "message", "text"] {
            if let Some(raw) = args.get(key).and_then(Self::val_str) {
                let ex = SummaryText::excerpt(&raw, 96);
                if !ex.is_empty() {
                    return Some(ex);
                }
            }
        }
        None
    }

    fn waiting_info(
        tools: Option<&[StepTool]>,
        allow_stalled_command: bool,
        stall_age: f64,
        fallback_content: Option<&str>,
    ) -> Option<(String, String, bool)> {
        let tools = tools?;
        for tool in tools {
            let name = tool.name.as_deref().unwrap_or("");
            let empty_map = HashMap::new();
            let args = tool.args.as_ref().unwrap_or(&empty_map);
            match name {
                "ask_question"
                | "request_user_input"
                | "request_user_input_async"
                | "ask_user" => {
                    let prompt = Self::extract_question_prompt(args)
                        .or_else(|| fallback_content.map(|c| SummaryText::excerpt(c, 96)))
                        .unwrap_or_default();
                    return Some(("等待你回答问题".into(), prompt, false));
                }
                "notify_user" => {
                    let blocked = args
                        .get("BlockedOnUser")
                        .and_then(Self::val_bool)
                        .unwrap_or(true);
                    if blocked {
                        let msg = args
                            .get("Message")
                            .or_else(|| args.get("message"))
                            .and_then(Self::val_str)
                            .or_else(|| fallback_content.map(String::from))
                            .unwrap_or_default();
                        return Some(("等待用户确认".into(), SummaryText::excerpt(&msg, 96), false));
                    }
                }
                "write_file" | "edit_file" => {
                    if let Some(meta) = args.get("ArtifactMetadata").and_then(Self::val_obj) {
                        if meta.get("RequestFeedback").and_then(Self::val_bool) == Some(true) {
                            let raw = meta
                                .get("Summary")
                                .and_then(Self::val_str)
                                .or_else(|| {
                                    args.get("Path").and_then(Self::val_str).and_then(|p| {
                                        Path::new(&p)
                                            .file_name()
                                            .and_then(|n| n.to_str())
                                            .map(String::from)
                                    })
                                })
                                .or_else(|| fallback_content.map(String::from))
                                .unwrap_or_default();
                            return Some((
                                "等待你审批方案".into(),
                                SummaryText::excerpt(&raw, 96),
                                false,
                            ));
                        }
                    }
                }
                "run_command" | "exec_command" | "command" => {
                    let explicit = args.get("SafeToAutoRun").and_then(Self::val_bool) == Some(false)
                        || args.get("RequiresApproval").and_then(Self::val_bool) == Some(true);
                    if explicit
                        || (allow_stalled_command && (15.0..=3600.0).contains(&stall_age))
                    {
                        let cmd = args
                            .get("toolSummary")
                            .or_else(|| args.get("CommandLine"))
                            .or_else(|| args.get("command"))
                            .and_then(Self::val_str)
                            .or_else(|| fallback_content.map(String::from))
                            .unwrap_or_default();
                        return Some((
                            "等待你审批命令".into(),
                            SummaryText::excerpt(&cmd, 96),
                            !explicit,
                        ));
                    }
                }
                _ => {}
            }
        }
        None
    }

    fn waiting_from_transcript(
        last: Option<&Step>,
        previous: Option<&Step>,
        active_status: bool,
        stall_age: f64,
    ) -> Option<(String, String, bool)> {
        let last = last?;
        if Self::is_waiting_step_status(&last.status) {
            if let Some(info) = Self::waiting_info(
                last.tool_calls.as_deref(),
                true,
                stall_age.max(15.0),
                last.content.as_deref(),
            ) {
                return Some((info.0, info.1, false));
            }
            if let Some(info) = Self::waiting_info(
                previous.and_then(|p| p.tool_calls.as_deref()),
                true,
                stall_age.max(15.0),
                last.content
                    .as_deref()
                    .or_else(|| previous.and_then(|p| p.content.as_deref())),
            ) {
                return Some((info.0, info.1, false));
            }
            let text = last
                .content
                .as_deref()
                .or_else(|| previous.and_then(|p| p.content.as_deref()))
                .map(|c| SummaryText::excerpt(c, 96))
                .unwrap_or_default();
            return Some(("等待用户确认".into(), text, false));
        }
        if last.step_type == "PLANNER_RESPONSE"
            && matches!(last.status.as_str(), "DONE" | "RUNNING")
        {
            if let Some(info) = Self::waiting_info(
                last.tool_calls.as_deref(),
                active_status,
                stall_age,
                last.content.as_deref(),
            ) {
                return Some(info);
            }
        }
        if active_status && last.step_type == "GENERIC" && last.status == "RUNNING" {
            let content = last.content.as_deref().unwrap_or("");
            let lower = content.to_lowercase();
            if !lower.contains("tool is running as a background task") {
                if lower.contains("waiting for user")
                    || lower.contains("awaiting approval")
                    || lower.contains("requires approval")
                    || lower.contains("pending approval")
                {
                    let fb = Self::waiting_info(
                        previous.and_then(|p| p.tool_calls.as_deref()),
                        true,
                        stall_age.max(15.0),
                        Some(content),
                    );
                    return Some((
                        fb.as_ref()
                            .map(|i| i.0.clone())
                            .unwrap_or_else(|| "等待用户确认".into()),
                        fb.map(|i| i.1)
                            .unwrap_or_else(|| SummaryText::excerpt(content, 96)),
                        true,
                    ));
                }
                if previous.map(|p| p.step_type.as_str()) == Some("PLANNER_RESPONSE") {
                    if let Some(info) = Self::waiting_info(
                        previous.and_then(|p| p.tool_calls.as_deref()),
                        false,
                        stall_age,
                        previous.and_then(|p| p.content.as_deref()),
                    ) {
                        return Some((info.0, info.1, true));
                    }
                }
            }
        }
        None
    }

    fn running_detail(last: Option<&Step>) -> &'static str {
        if let Some(tools) = last.and_then(|s| s.tool_calls.as_deref()) {
            for t in tools {
                match t.name.as_deref() {
                    Some("run_command" | "exec_command") => return "正在执行命令",
                    Some("edit_file" | "write_file") => return "正在修改文件",
                    Some("search_web") => return "正在搜索资料",
                    _ => {}
                }
            }
        }
        "正在执行任务"
    }

    #[allow(clippy::too_many_arguments)]
    fn resolve_state(
        status: &str,
        age: f64,
        stall_age: f64,
        busy: bool,
        killed: bool,
        count: i64,
        last: Option<&Step>,
        previous: Option<&Step>,
    ) -> ResolvedState {
        if killed {
            return ResolvedState {
                status: RunStatus::Stopped,
                detail: "会话已终止".into(),
                inferred: false,
                summary: String::new(),
            };
        }
        if Self::is_waiting_db_status(status) {
            if age > 3600.0 {
                return ResolvedState {
                    status: RunStatus::Unknown,
                    detail: "等待状态长时间未更新".into(),
                    inferred: true,
                    summary: String::new(),
                };
            }
            if let Some(info) =
                Self::waiting_from_transcript(last, previous, true, stall_age.max(15.0))
            {
                return ResolvedState {
                    status: RunStatus::Waiting,
                    detail: info.0,
                    inferred: false,
                    summary: info.1,
                };
            }
            let summary = last
                .and_then(|s| s.content.as_deref())
                .or_else(|| previous.and_then(|s| s.content.as_deref()))
                .map(|c| SummaryText::excerpt(c, 96))
                .unwrap_or_default();
            return ResolvedState {
                status: RunStatus::Waiting,
                detail: "等待用户确认".into(),
                inferred: false,
                summary,
            };
        }

        match status {
            "CASCADE_RUN_STATUS_RUNNING" | "CASCADE_RUN_STATUS_STREAMING" => {
                if let Some(w) = Self::waiting_from_transcript(last, previous, true, stall_age) {
                    if age > 3600.0 {
                        return ResolvedState {
                            status: RunStatus::Unknown,
                            detail: "等待状态长时间未更新".into(),
                            inferred: true,
                            summary: String::new(),
                        };
                    }
                    return ResolvedState {
                        status: RunStatus::Waiting,
                        detail: w.0,
                        inferred: w.2,
                        summary: w.1,
                    };
                }
                if age > 900.0 {
                    return ResolvedState {
                        status: RunStatus::Unknown,
                        detail: "运行状态长时间未更新".into(),
                        inferred: true,
                        summary: String::new(),
                    };
                }
                ResolvedState {
                    status: RunStatus::Running,
                    detail: Self::running_detail(last).into(),
                    inferred: false,
                    summary: String::new(),
                }
            }
            "CASCADE_RUN_STATUS_CANCELED" | "CASCADE_RUN_STATUS_ERROR" => ResolvedState {
                status: RunStatus::Stopped,
                detail: "会话已中断".into(),
                inferred: false,
                summary: String::new(),
            },
            "CASCADE_RUN_STATUS_COMPLETED" => ResolvedState {
                status: RunStatus::Completed,
                detail: "本轮已完成".into(),
                inferred: false,
                summary: last
                    .and_then(|s| s.content.as_deref())
                    .map(|c| SummaryText::excerpt(c, 96))
                    .unwrap_or_default(),
            },
            "CASCADE_RUN_STATUS_IDLE" => {
                if busy {
                    if let Some(w) = Self::waiting_from_transcript(last, previous, true, stall_age)
                    {
                        if age > 3600.0 {
                            return ResolvedState {
                                status: RunStatus::Unknown,
                                detail: "等待状态长时间未更新".into(),
                                inferred: true,
                                summary: String::new(),
                            };
                        }
                        return ResolvedState {
                            status: RunStatus::Waiting,
                            detail: w.0,
                            inferred: w.2,
                            summary: w.1,
                        };
                    }
                    if age <= 900.0 {
                        return ResolvedState {
                            status: RunStatus::Running,
                            detail: "后台任务进行中".into(),
                            inferred: true,
                            summary: String::new(),
                        };
                    }
                } else if let Some(last) = last {
                    if (count == 0 || last.step_index >= count - 1) && age <= 600.0 {
                        if let Some(w) =
                            Self::waiting_from_transcript(Some(last), previous, false, stall_age)
                        {
                            return ResolvedState {
                                status: RunStatus::Waiting,
                                detail: w.0,
                                inferred: w.2,
                                summary: w.1,
                            };
                        }
                    }
                    if count > 0 && last.step_index >= count - 1 {
                        if matches!(last.status.as_str(), "CANCELED" | "ERROR")
                            || last.step_type == "ERROR_MESSAGE"
                        {
                            return ResolvedState {
                                status: RunStatus::Stopped,
                                detail: "最后一步已中断".into(),
                                inferred: false,
                                summary: String::new(),
                            };
                        }
                        if last.step_type == "PLANNER_RESPONSE"
                            && last.status == "DONE"
                            && last
                                .tool_calls
                                .as_ref()
                                .map(|t| t.is_empty())
                                .unwrap_or(true)
                        {
                            return ResolvedState {
                                status: RunStatus::Completed,
                                detail: "本轮已回复".into(),
                                inferred: true,
                                summary: last
                                    .content
                                    .as_deref()
                                    .map(|c| SummaryText::excerpt(c, 96))
                                    .unwrap_or_default(),
                            };
                        }
                    }
                }
                ResolvedState {
                    status: RunStatus::Unknown,
                    detail: "未确认本轮结果".into(),
                    inferred: true,
                    summary: String::new(),
                }
            }
            _ => ResolvedState {
                status: RunStatus::Unknown,
                detail: "未确认本轮结果".into(),
                inferred: true,
                summary: String::new(),
            },
        }
    }
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn antigravity_reader_reads_sqlite_and_transcript() {
        let dir = tempdir().unwrap();
        let ag = dir.path().join(".gemini").join("antigravity");
        let conv_id = Uuid::new_v4().to_string();
        let logs = ag
            .join("brain")
            .join(&conv_id)
            .join(".system_generated")
            .join("logs");
        fs::create_dir_all(&logs).unwrap();

        let db_path = ag.join("conversation_summaries.db");
        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch(
            r#"
            CREATE TABLE conversation_summaries (
                conversation_id TEXT,
                title TEXT,
                workspace_uris TEXT,
                status TEXT,
                last_user_input_time TEXT,
                last_modified_time TEXT,
                step_count INTEGER,
                not_fully_idle INTEGER,
                killed INTEGER,
                nesting_depth INTEGER,
                parent_conversation_id TEXT
            );
            "#,
        )
        .unwrap();
        let now = chrono::Utc::now();
        let ts = now.to_rfc3339();
        conn.execute(
            "INSERT INTO conversation_summaries VALUES (?1, ?2, ?3, ?4, ?5, ?6, 2, 0, 0, 0, '')",
            rusqlite::params![
                conv_id,
                "Windows 悬浮胶囊实现",
                r#"["file:///C:/Users/dev/AgentPulse"]"#,
                "CASCADE_RUN_STATUS_IDLE",
                ts,
                ts,
            ],
        )
        .unwrap();
        drop(conn);

        let transcript = r#"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-2.5-pro","content":"已完成 Windows 悬浮胶囊布局","input_tokens":180000,"cache_read_tokens":200000,"output_tokens":4000}"#;
        fs::write(logs.join("transcript.jsonl"), transcript).unwrap();

        let mut reader = AntigravityReader::new(dir.path().to_path_buf());
        let snap = reader.read(now.timestamp() as f64 + 1.0);
        assert_eq!(snap.runs.len(), 1);
        let run = &snap.runs[0];
        assert_eq!(run.status, RunStatus::Completed);
        assert_eq!(run.project, "AgentPulse");
        assert!(run.context_usage.as_ref().unwrap().rounded_percent() >= 70);
    }
}
