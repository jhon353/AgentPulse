use crate::core::models::{
    now_secs, path_basename, AgentRun, ContextUsage, Provider, RunStatus, SourceSnapshot,
    SummaryText, UsageSample, WindowKind,
};
use chrono::DateTime;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CodexRoot {
    pub path: String,
    pub label: String,
    pub is_primary: bool,
    pub is_orca: bool,
    pub is_custom: bool,
}

pub struct CodexDiscovery;

impl CodexDiscovery {
    pub fn default_home() -> PathBuf {
        directories::UserDirs::new()
            .map(|u| u.home_dir().to_path_buf())
            .or_else(|| std::env::var_os("USERPROFILE").map(PathBuf::from))
            .or_else(|| std::env::var_os("HOME").map(PathBuf::from))
            .unwrap_or_else(|| PathBuf::from("."))
    }

    pub fn primary_codex_home(home: &Path) -> (PathBuf, bool) {
        let official = home.join(".codex-official");
        if official.is_dir()
            && (official.join("sessions").is_dir() || official.join("auth.json").is_file())
        {
            return (official, true);
        }
        (home.join(".codex"), false)
    }

    pub fn is_orca_path(path: &Path) -> bool {
        let lower = path.to_string_lossy().replace('\\', "/").to_lowercase();
        lower.contains("/appdata/roaming/orca/")
            || lower.ends_with("/appdata/roaming/orca")
            || lower.contains("/appdata/local/orca/")
            || lower.ends_with("/appdata/local/orca")
            || lower.contains("/library/application support/orca/")
            || lower.ends_with("/library/application support/orca")
            || lower.contains("/.local/share/orca/")
            || lower.ends_with("/.local/share/orca")
    }

    pub fn normalize_root(raw: &Path) -> Option<PathBuf> {
        let meta = fs::symlink_metadata(raw).ok()?;
        if meta.file_type().is_symlink() || !meta.is_dir() {
            return None;
        }
        if raw
            .file_name()
            .and_then(|n| n.to_str())
            .map(|n| n.eq_ignore_ascii_case("sessions"))
            .unwrap_or(false)
        {
            let parent = raw.parent()?;
            if parent.as_os_str().is_empty() {
                return None;
            }
            if fs::read_dir(raw).is_ok() {
                return Some(parent.to_path_buf());
            }
            return None;
        }
        let sessions = raw.join("sessions");
        let s_meta = fs::symlink_metadata(&sessions).ok()?;
        if s_meta.file_type().is_symlink() || !s_meta.is_dir() {
            return None;
        }
        fs::read_dir(&sessions).ok()?;
        Some(raw.to_path_buf())
    }

    pub fn discover_roots(
        home: &Path,
        extra_roots: &[PathBuf],
        env_codex_home: Option<&str>,
        include_primary_without_sessions: bool,
    ) -> Vec<CodexRoot> {
        let mut result = Vec::new();
        let mut seen = HashSet::<String>::new();

        let mut append_if_new = |raw: PathBuf,
                                 label: String,
                                 is_primary: bool,
                                 is_orca: bool,
                                 is_custom: bool,
                                 require_sessions: bool| {
            let candidate = if require_sessions {
                match Self::normalize_root(&raw) {
                    Some(p) => p,
                    None => return,
                }
            } else {
                if !raw.is_dir() {
                    return;
                }
                raw
            };
            let key = fs::canonicalize(&candidate)
                .unwrap_or_else(|_| candidate.clone())
                .to_string_lossy()
                .to_lowercase();
            if !seen.insert(key) {
                return;
            }
            result.push(CodexRoot {
                path: candidate.to_string_lossy().to_string(),
                label,
                is_primary,
                is_orca,
                is_custom,
            });
        };

        // 1. Primary default Codex home (prefers ~/.codex-official if present, otherwise ~/.codex)
        let (primary_dir, is_official_override) = Self::primary_codex_home(home);
        append_if_new(
            primary_dir,
            "Codex".into(),
            true,
            false,
            false,
            !include_primary_without_sessions,
        );

        // 2. Orca managed homes (Windows %APPDATA%\orca, %LOCALAPPDATA%\orca + macOS/Linux)
        let mut orca_bases: Vec<PathBuf> = Vec::new();
        if let Some(appdata) = std::env::var_os("APPDATA") {
            let base = PathBuf::from(appdata);
            orca_bases.push(base.join("orca"));
            orca_bases.push(base.join("Orca"));
        }
        if let Some(local_appdata) = std::env::var_os("LOCALAPPDATA") {
            let base = PathBuf::from(local_appdata);
            orca_bases.push(base.join("orca"));
            orca_bases.push(base.join("Orca"));
        }
        orca_bases.push(home.join("AppData").join("Roaming").join("orca"));
        orca_bases.push(home.join("Library").join("Application Support").join("orca"));
        orca_bases.push(home.join("Library").join("Application Support").join("Orca"));

        let mut seen_bases = HashSet::<String>::new();
        for base in orca_bases {
            if !base.is_dir() {
                continue;
            }
            let key = fs::canonicalize(&base)
                .unwrap_or_else(|_| base.clone())
                .to_string_lossy()
                .to_lowercase();
            if !seen_bases.insert(key) {
                continue;
            }
            append_if_new(
                base.join("codex-runtime-home").join("home"),
                "Orca".into(),
                false,
                true,
                false,
                true,
            );
            for child in Self::child_homes(&base.join("codex-accounts")) {
                append_if_new(child, "Orca".into(), false, true, false, true);
            }
        }

        for child in Self::child_homes(&home.join(".local/share/orca/codex-accounts")) {
            append_if_new(child, "Orca".into(), false, true, false, true);
        }

        // 3. Ambient $CODEX_HOME (skip when isolated ~/.codex-official is active so official Codex stays clean)
        if !is_official_override {
            if let Some(env_path) = env_codex_home.map(str::trim).filter(|s| !s.is_empty()) {
                let p = PathBuf::from(env_path);
                let is_orca = Self::is_orca_path(&p);
                let label = if is_orca {
                    "Orca".to_string()
                } else {
                    p.file_name()
                        .and_then(|s| s.to_str())
                        .unwrap_or("Codex")
                        .to_string()
                };
                append_if_new(p, label, false, is_orca, false, true);
            }
        }

        // 4. User custom directories (including WSL \\wsl$\... paths on Windows)
        for extra in extra_roots {
            let is_orca = Self::is_orca_path(extra);
            let label = if is_orca {
                "Orca".to_string()
            } else {
                extra
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("Codex")
                    .to_string()
            };
            append_if_new(extra.clone(), label, false, is_orca, true, true);
        }

        result
    }

    pub fn orca_account_parents(home: &Path) -> Vec<PathBuf> {
        let mut parents = Vec::new();
        if let Some(appdata) = std::env::var_os("APPDATA") {
            parents.push(PathBuf::from(appdata).join("orca").join("codex-accounts"));
        }
        parents.push(home.join("AppData/Roaming/orca/codex-accounts"));
        parents.push(home.join("Library/Application Support/orca/codex-accounts"));
        parents.push(home.join(".local/share/orca/codex-accounts"));
        let mut dedup = Vec::new();
        let mut seen = HashSet::new();
        for p in parents {
            if p.is_dir() {
                let k = p.to_string_lossy().to_lowercase();
                if seen.insert(k) {
                    dedup.push(p);
                }
            }
        }
        dedup
    }

    fn child_homes(accounts_root: &Path) -> Vec<PathBuf> {
        let Ok(entries) = fs::read_dir(accounts_root) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for entry in entries.flatten() {
            let path = entry.path();
            if let Ok(meta) = fs::symlink_metadata(&path) {
                if meta.is_dir() && !meta.file_type().is_symlink() {
                    out.push(path.join("home"));
                }
            }
        }
        out
    }
}

#[derive(Clone)]
struct CodexLogFile {
    path: PathBuf,
    root: CodexRoot,
    modified: f64,
    size: u64,
}

pub struct CodexReader {
    home: PathBuf,
    env_codex_home: Option<String>,
    extra_roots: Vec<PathBuf>,
    sessions: HashMap<PathBuf, Rollout>,
    title_caches: HashMap<String, (f64, HashMap<String, String>)>,
}

impl CodexReader {
    pub fn new(
        home: PathBuf,
        extra_roots: Vec<PathBuf>,
        env_codex_home: Option<String>,
    ) -> Self {
        Self {
            home,
            env_codex_home,
            extra_roots,
            sessions: HashMap::new(),
            title_caches: HashMap::new(),
        }
    }

    pub fn update_extra_roots(&mut self, roots: Vec<PathBuf>) {
        self.extra_roots = roots;
    }

    pub fn discovered_roots(&self) -> Vec<CodexRoot> {
        CodexDiscovery::discover_roots(
            &self.home,
            &self.extra_roots,
            self.env_codex_home.as_deref(),
            false,
        )
    }

    pub fn read(&mut self, now: f64) -> SourceSnapshot {
        let cutoff = now - WindowKind::Weekly.duration();
        let roots = self.discovered_roots();
        if roots.is_empty() {
            self.sessions.clear();
            self.title_caches.clear();
            return SourceSnapshot {
                note: "未找到可读的 Codex 会话目录".into(),
                ..Default::default()
            };
        }

        let mut incomplete = false;
        let mut recent: Vec<CodexLogFile> = Vec::new();
        for root in &roots {
            let dir = PathBuf::from(&root.path).join("sessions");
            Self::enumerate_logs(&dir, root, cutoff, 0, 4, &mut recent, &mut incomplete);
        }
        recent.sort_by(|a, b| b.modified.total_cmp(&a.modified));

        let active_roots: HashSet<String> = roots.iter().map(|r| r.path.clone()).collect();
        self.title_caches.retain(|k, _| active_roots.contains(k));
        for root in &roots {
            self.refresh_titles(&root.path);
        }

        let mut next_sessions: HashMap<PathBuf, Rollout> = HashMap::new();
        let mut runs: HashMap<String, AgentRun> = HashMap::new();
        let mut primary_samples: Vec<UsageSample> = Vec::new();
        let mut extra_samples: HashMap<String, (f64, Vec<UsageSample>)> = HashMap::new();
        let limit = 256;

        for file in recent.iter().take(limit) {
            let mut log = self
                .sessions
                .remove(&file.path)
                .filter(|prev| prev.can_reuse(file))
                .unwrap_or_default();
            if log.refresh(file).is_err() {
                incomplete = true;
                continue;
            }
            if !log.internal_thread {
                let title = self
                    .title_caches
                    .get(&file.root.path)
                    .and_then(|(_, map)| map.get(&log.id))
                    .map(String::as_str);
                let client = if file.root.is_orca || log.is_orca_originator() {
                    "Orca"
                } else {
                    ""
                };
                if let Some(run) = log.to_run(title, client, now) {
                    if run.updated >= cutoff && run.updated <= now + 60.0 {
                        match runs.get(&run.id) {
                            Some(existing)
                                if !(run.updated > existing.updated
                                    || (run.updated == existing.updated
                                        && !run.client.is_empty()
                                        && existing.client.is_empty())) => {}
                            _ => {
                                runs.insert(run.id.clone(), run);
                            }
                        }
                    }
                }
                let recent_samples: Vec<UsageSample> = log
                    .samples
                    .iter()
                    .filter(|s| s.date >= cutoff)
                    .cloned()
                    .collect();
                if !recent_samples.is_empty() {
                    if file.root.is_primary {
                        primary_samples.extend(recent_samples);
                    } else {
                        let bucket = extra_samples
                            .entry(file.root.path.clone())
                            .or_insert((0.0, Vec::new()));
                        for s in &recent_samples {
                            if s.date > bucket.0 {
                                bucket.0 = s.date;
                            }
                        }
                        bucket.1.extend(recent_samples);
                    }
                }
            }
            next_sessions.insert(file.path.clone(), log);
        }
        self.sessions = next_sessions;

        let mut sorted_runs: Vec<AgentRun> = runs.into_values().collect();
        sorted_runs.sort_by(|a, b| b.updated.total_cmp(&a.updated));

        let primary_has_auth = CodexDiscovery::primary_codex_home(&self.home)
            .0
            .join("auth.json")
            .exists();
        let mut samples = if !primary_samples.is_empty() || primary_has_auth {
            primary_samples
        } else {
            extra_samples
                .into_values()
                .max_by(|a, b| a.0.total_cmp(&b.0))
                .map(|(_, v)| v)
                .unwrap_or_default()
        };
        samples.sort_by(|a, b| a.date.total_cmp(&b.date));

        let note = if incomplete {
            "部分 Codex 记录暂时无法读取".to_string()
        } else if recent.len() > limit {
            format!("已读取最近 {limit} 个 Codex 日志")
        } else if sorted_runs.is_empty() && samples.is_empty() {
            "近 7 天没有可识别的 Codex 记录".to_string()
        } else if samples.is_empty() {
            "会话日志未提供额度记录".to_string()
        } else {
            String::new()
        };

        SourceSnapshot {
            runs: sorted_runs,
            samples,
            note,
        }
    }

    fn enumerate_logs(
        dir: &Path,
        root: &CodexRoot,
        cutoff: f64,
        depth: usize,
        max_depth: usize,
        out: &mut Vec<CodexLogFile>,
        incomplete: &mut bool,
    ) {
        let Ok(entries) = fs::read_dir(dir) else {
            if depth == 0 {
                *incomplete = true;
            }
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let Ok(meta) = fs::symlink_metadata(&path) else {
                continue;
            };
            if meta.file_type().is_symlink() {
                continue;
            }
            if meta.is_dir() {
                if depth < max_depth {
                    Self::enumerate_logs(
                        &path,
                        root,
                        cutoff,
                        depth + 1,
                        max_depth,
                        out,
                        incomplete,
                    );
                }
                continue;
            }
            if !meta.is_file() {
                continue;
            }
            if path.extension().and_then(|e| e.to_str()) != Some("jsonl") {
                continue;
            }
            let modified = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_secs_f64())
                .unwrap_or(0.0);
            if modified < cutoff {
                continue;
            }
            out.push(CodexLogFile {
                path,
                root: root.clone(),
                modified,
                size: meta.len(),
            });
        }
    }

    fn refresh_titles(&mut self, root_path: &str) {
        let index_path = Path::new(root_path).join("session_index.jsonl");
        let Ok(meta) = fs::symlink_metadata(&index_path) else {
            self.title_caches.remove(root_path);
            return;
        };
        if meta.file_type().is_symlink() {
            return;
        }
        let modified = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs_f64())
            .unwrap_or(0.0);
        if self
            .title_caches
            .get(root_path)
            .map(|(m, _)| (*m - modified).abs() < 0.0001)
            .unwrap_or(false)
        {
            return;
        }
        let Ok(mut file) = File::open(&index_path) else {
            return;
        };
        let size = meta.len();
        let seek_pos = size.saturating_sub(1_048_576);
        if file.seek(SeekFrom::Start(seek_pos)).is_err() {
            return;
        }
        let mut buf = Vec::new();
        if file.take(1_048_576).read_to_end(&mut buf).is_err() {
            return;
        }
        let mut titles = HashMap::new();
        for line in buf.split(|&b| b == b'\n') {
            if let Ok(Value::Object(obj)) = serde_json::from_slice::<Value>(line) {
                if let (Some(id), Some(name)) = (
                    obj.get("id").and_then(Value::as_str),
                    obj.get("thread_name").and_then(Value::as_str),
                ) {
                    if let Some(clean) = Rollout::clean_title(name) {
                        titles.insert(id.to_string(), clean);
                    }
                }
            }
        }
        self.title_caches
            .insert(root_path.to_string(), (modified, titles));
    }
}

#[derive(Clone)]
struct PendingAsyncInput {
    call_id: String,
    time: f64,
}

#[derive(Clone)]
struct PendingEscalation {
    call_id: String,
    detail: String,
    prompt: String,
    time: f64,
    auto_reviewed: bool,
}

struct Rollout {
    id: String,
    internal_thread: bool,
    samples: Vec<UsageSample>,
    originator: String,
    title: Option<String>,
    folder: Option<String>,
    model: String,
    started: Option<f64>,
    updated: Option<f64>,
    status: RunStatus,
    detail: String,
    summary: String,
    inferred: bool,
    last_context_tokens: u64,
    context_window_limit: u64,
    recently_compacted: bool,
    approval_policy: String,
    approvals_reviewer: String,
    pending_async_input: Option<PendingAsyncInput>,
    pending_sync_waiting_call_id: Option<String>,
    pending_escalation: Option<PendingEscalation>,
    completed_after_pending_input: Option<(String, String, f64)>,
    offset: u64,
    last_size: u64,
    last_modified: f64,
    discarding_long_line: bool,
}

impl Default for Rollout {
    fn default() -> Self {
        Self {
            id: String::new(),
            internal_thread: false,
            samples: Vec::new(),
            originator: String::new(),
            title: None,
            folder: None,
            model: String::new(),
            started: None,
            updated: None,
            status: RunStatus::Unknown,
            detail: "等待活动记录".into(),
            summary: String::new(),
            inferred: false,
            last_context_tokens: 0,
            context_window_limit: 0,
            recently_compacted: false,
            approval_policy: String::new(),
            approvals_reviewer: String::new(),
            pending_async_input: None,
            pending_sync_waiting_call_id: None,
            pending_escalation: None,
            completed_after_pending_input: None,
            offset: 0,
            last_size: 0,
            last_modified: 0.0,
            discarding_long_line: false,
        }
    }
}

impl Rollout {
    fn is_orca_originator(&self) -> bool {
        self.originator.to_lowercase().contains("orca")
    }

    fn can_reuse(&self, file: &CodexLogFile) -> bool {
        self.last_size < file.size
            || (self.last_size == file.size && (self.last_modified - file.modified).abs() < 0.0001)
    }

    fn refresh(&mut self, info: &CodexLogFile) -> std::io::Result<()> {
        if self.last_size == info.size && (self.last_modified - info.modified).abs() < 0.0001 {
            return Ok(());
        }
        self.last_size = info.size;
        self.last_modified = info.modified;
        if self.internal_thread {
            return Ok(());
        }

        let mut file = File::open(&info.path)?;
        let size = info.size;
        let max_line: usize = 128 * 1024;
        let chunk: usize = 512 * 1024;
        let tail: u64 = 64 * 1024 * 1024;

        file.seek(SeekFrom::Start(self.offset))?;
        let mut buf = vec![0u8; chunk];

        while self.offset < size {
            let to_read = chunk.min((size - self.offset) as usize);
            let n = file.read(&mut buf[..to_read])?;
            if n == 0 {
                break;
            }
            let data = &buf[..n];
            let mut start = 0usize;
            while let Some(rel) = data[start..].iter().position(|&b| b == b'\n') {
                let nl = start + rel;
                if !self.discarding_long_line && nl - start <= max_line {
                    self.consume(&data[start..nl]);
                    if self.internal_thread {
                        return Ok(());
                    }
                }
                self.discarding_long_line = false;
                start = nl + 1;
            }

            let read_end = self.offset + n as u64;
            if read_end == size || n < chunk {
                let last = &data[start..];
                self.offset = read_end - last.len() as u64;
                if !self.discarding_long_line
                    && !last.is_empty()
                    && last.len() <= max_line
                    && serde_json::from_slice::<Value>(last)
                        .map(|v| v.is_object())
                        .unwrap_or(false)
                {
                    self.consume(last);
                    self.offset = read_end;
                }
                break;
            }

            if start == 0 {
                self.discarding_long_line = true;
                self.offset = read_end;
            } else {
                self.offset += start as u64;
            }
            if size.saturating_sub(self.offset) > tail {
                self.offset = size - tail;
                self.discarding_long_line = true;
            }
            file.seek(SeekFrom::Start(self.offset))?;
        }
        Ok(())
    }

    fn clear_pending_waiting(&mut self) {
        self.pending_async_input = None;
        self.pending_sync_waiting_call_id = None;
        self.pending_escalation = None;
        self.completed_after_pending_input = None;
    }

    fn consume(&mut self, bytes: &[u8]) {
        let Ok(Value::Object(row)) = serde_json::from_slice::<Value>(bytes) else {
            return;
        };
        let Some(row_type) = row.get("type").and_then(Value::as_str) else {
            return;
        };
        if row_type == "compacted" {
            self.recently_compacted = true;
            return;
        }
        let Some(payload) = row.get("payload").and_then(Value::as_object) else {
            return;
        };

        if row_type == "session_meta" {
            let source_is_sub = payload
                .get("source")
                .and_then(Value::as_object)
                .and_then(|o| o.get("subagent"))
                .is_some()
                || payload.get("source").and_then(Value::as_str) == Some("subagent")
                || payload.get("parent_thread_id").and_then(Value::as_str).is_some()
                || matches!(
                    payload.get("thread_source").and_then(Value::as_str),
                    Some("subagent" | "guardian_review")
                );
            self.internal_thread = source_is_sub;
            self.id = payload
                .get("id")
                .or_else(|| payload.get("session_id"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            if let Some(cwd) = payload.get("cwd").and_then(Value::as_str) {
                self.folder = Some(cwd.to_string());
            }
            if let Some(orig) = payload.get("originator").and_then(Value::as_str) {
                self.originator = orig.to_string();
            }
            if let Some(win) = payload.get("context_window").and_then(Value::as_u64) {
                if win > 0 {
                    self.context_window_limit = win;
                }
            }
            return;
        }

        if row_type == "turn_context" {
            if let Some(m) = payload.get("model").and_then(Value::as_str) {
                self.model = m.to_string();
            }
            if let Some(cwd) = payload.get("cwd").and_then(Value::as_str) {
                self.folder = Some(cwd.to_string());
            }
            if let Some(ap) = payload.get("approval_policy").and_then(Value::as_str) {
                self.approval_policy = ap.to_string();
            }
            if let Some(ar) = payload.get("approvals_reviewer").and_then(Value::as_str) {
                self.approvals_reviewer = ar.to_string();
            }
            return;
        }

        if row_type != "response_item" && row_type != "event_msg" {
            return;
        }
        let Some(ts) = row.get("timestamp").and_then(Value::as_str) else {
            return;
        };
        let Some(time) = parse_iso8601(ts) else {
            return;
        };
        let Some(event) = payload.get("type").and_then(Value::as_str) else {
            return;
        };

        if row_type == "response_item" {
            match event {
                "message" if payload.get("role").and_then(Value::as_str) == Some("user") => {
                    if let Some(content) = payload.get("content").and_then(Value::as_array) {
                        let texts: Vec<&str> = content
                            .iter()
                            .filter_map(|c| c.get("text").and_then(Value::as_str))
                            .collect();
                        if texts
                            .iter()
                            .any(|t| t.contains("<send_user_message_question_reply>"))
                        {
                            self.pending_async_input = None;
                            self.completed_after_pending_input = None;
                            self.set(RunStatus::Running, "正在处理你的回复", time, false);
                            return;
                        }
                        if let Some(name) = texts.iter().find_map(|t| Self::clean_title(t)) {
                            if self.title.is_none() {
                                self.title = Some(name);
                            }
                            self.clear_pending_waiting();
                            if self.status != RunStatus::Running {
                                self.set(RunStatus::Running, "正在处理请求", time, true);
                            }
                        }
                    }
                }
                "message"
                    if payload.get("phase").and_then(Value::as_str) == Some("final_answer") =>
                {
                    let text = Self::extract_content_text(payload.get("content"));
                    let excerpt = text
                        .as_deref()
                        .map(|t| SummaryText::excerpt(t, 96))
                        .unwrap_or_default();
                    if let Some(ref async_in) = self.pending_async_input {
                        if Self::should_retain_async_waiting(async_in, time, text.as_deref()) {
                            let keep_summary = if !excerpt.is_empty() {
                                excerpt
                            } else {
                                self.completed_after_pending_input
                                    .as_ref()
                                    .map(|(_, s, _)| s.clone())
                                    .unwrap_or_default()
                            };
                            self.completed_after_pending_input =
                                Some(("已生成最终回复".into(), keep_summary, time));
                            return;
                        }
                    }
                    self.clear_pending_waiting();
                    if !excerpt.is_empty() {
                        self.summary = excerpt;
                    }
                    self.set(RunStatus::Completed, "已生成最终回复", time, true);
                }
                "function_call" | "custom_tool_call" => {
                    let name = payload.get("name").and_then(Value::as_str).unwrap_or("");
                    let call_id = payload
                        .get("call_id")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string();
                    let raw_input = payload.get("arguments").or_else(|| payload.get("input"));
                    match name {
                        "request_user_input_async" => {
                            let prompt =
                                Self::extract_waiting_prompt_value(raw_input).unwrap_or_default();
                            self.pending_async_input = Some(PendingAsyncInput { call_id, time });
                            self.completed_after_pending_input = None;
                            if !prompt.is_empty() {
                                self.summary = prompt;
                            }
                            self.set(RunStatus::Waiting, "等待你补充信息", time, false);
                        }
                        "request_user_input"
                        | "ask_user"
                        | "request_permissions"
                        | "elicitation" => {
                            let prompt =
                                Self::extract_waiting_prompt_value(raw_input).unwrap_or_default();
                            let wait_detail = if name == "request_permissions" {
                                "等待你审批权限"
                            } else {
                                "等待你补充信息"
                            };
                            self.pending_sync_waiting_call_id = if call_id.is_empty() {
                                None
                            } else {
                                Some(call_id)
                            };
                            if !prompt.is_empty() {
                                self.summary = prompt;
                            }
                            self.set(RunStatus::Waiting, wait_detail, time, false);
                        }
                        _ => {
                            if self.approval_policy != "never" {
                                if let Some(esc_prompt) = Self::extract_escalation_prompt(raw_input)
                                {
                                    let is_auto = self.approvals_reviewer == "auto_review";
                                    self.pending_escalation = Some(PendingEscalation {
                                        call_id,
                                        detail: "等待你审批操作".into(),
                                        prompt: esc_prompt.clone(),
                                        time,
                                        auto_reviewed: is_auto,
                                    });
                                    if self.pending_async_input.is_none() {
                                        if is_auto {
                                            self.set(
                                                RunStatus::Running,
                                                "正在审核权限请求",
                                                time,
                                                false,
                                            );
                                        } else {
                                            if !esc_prompt.is_empty() {
                                                self.summary = esc_prompt;
                                            }
                                            self.set(
                                                RunStatus::Waiting,
                                                "等待你审批操作",
                                                time,
                                                false,
                                            );
                                        }
                                    }
                                    return;
                                }
                            }
                            if self.pending_async_input.is_none()
                                && self.pending_sync_waiting_call_id.is_none()
                                && self.pending_escalation.is_none()
                            {
                                let d = match name {
                                    "apply_patch" => "正在修改文件",
                                    "exec_command" | "exec" | "shell_command" => "正在执行命令",
                                    _ => "正在调用工具",
                                };
                                self.set(RunStatus::Running, d, time, false);
                            }
                        }
                    }
                }
                "function_call_output" | "custom_tool_call_output" => {
                    let call_id = payload.get("call_id").and_then(Value::as_str).unwrap_or("");
                    if let Some(ref esc) = self.pending_escalation {
                        if call_id.is_empty() || esc.call_id == call_id {
                            self.pending_escalation = None;
                        }
                    }
                    if self.pending_async_input.is_some() {
                        return;
                    }
                    if let Some(ref sync_id) = self.pending_sync_waiting_call_id {
                        if !call_id.is_empty() && sync_id != call_id {
                            return;
                        }
                        self.pending_sync_waiting_call_id = None;
                    }
                    self.set(RunStatus::Running, "正在处理工具结果", time, false);
                }
                _ => {}
            }
            return;
        }

        // event_msg
        match event {
            "thread_settings_applied" => {
                if let Some(settings) = payload.get("thread_settings").and_then(Value::as_object) {
                    if let Some(m) = settings.get("model").and_then(Value::as_str) {
                        self.model = m.to_string();
                    }
                    if let Some(ap) = settings.get("approval_policy").and_then(Value::as_str) {
                        self.approval_policy = ap.to_string();
                    }
                    if let Some(ar) = settings.get("approvals_reviewer").and_then(Value::as_str) {
                        self.approvals_reviewer = ar.to_string();
                    }
                }
            }
            "task_started" | "turn_started" => {
                self.clear_pending_waiting();
                self.started = Some(time);
                self.summary.clear();
                self.set(RunStatus::Running, "正在处理请求", time, false);
            }
            "user_message" => {
                if self.title.is_none() {
                    if let Some(msg) = payload.get("message").and_then(Value::as_str) {
                        self.title = Self::clean_title(msg);
                    }
                }
                self.clear_pending_waiting();
                if self.status != RunStatus::Running {
                    self.set(RunStatus::Running, "正在处理请求", time, true);
                }
            }
            "task_complete" | "turn_complete" => {
                self.pending_sync_waiting_call_id = None;
                self.pending_escalation = None;
                let last_msg = payload.get("last_agent_message").and_then(Value::as_str);
                let excerpt = last_msg
                    .map(|m| SummaryText::excerpt(m, 96))
                    .unwrap_or_default();
                if let Some(ref async_in) = self.pending_async_input {
                    if Self::should_retain_async_waiting(async_in, time, last_msg) {
                        let keep_summary = if !excerpt.is_empty() {
                            excerpt
                        } else {
                            self.completed_after_pending_input
                                .as_ref()
                                .map(|(_, s, _)| s.clone())
                                .unwrap_or_default()
                        };
                        self.completed_after_pending_input =
                            Some(("本轮任务已完成".into(), keep_summary, time));
                        return;
                    }
                }
                self.clear_pending_waiting();
                if !excerpt.is_empty() {
                    self.summary = excerpt;
                }
                self.set(RunStatus::Completed, "本轮任务已完成", time, false);
            }
            "turn_aborted" | "task_aborted" => {
                self.clear_pending_waiting();
                self.set(RunStatus::Stopped, "任务已中断", time, false);
            }
            "shutdown_complete" => {
                self.clear_pending_waiting();
                if matches!(self.status, RunStatus::Running | RunStatus::Waiting) {
                    self.set(RunStatus::Stopped, "会话已关闭", time, false);
                }
            }
            "error" | "task_failed" => {
                self.clear_pending_waiting();
                self.set(RunStatus::Stopped, "执行遇到错误", time, false);
            }
            e if Self::is_waiting_event(e) => {
                if let Some(prompt) = Self::extract_waiting_prompt_obj(payload) {
                    self.summary = prompt;
                }
                self.set(RunStatus::Waiting, Self::waiting_detail(e), time, false);
            }
            "item_completed" => {
                let Some(item) = payload.get("item").and_then(Value::as_object) else {
                    return;
                };
                let Some(kind) = item.get("type").and_then(Value::as_str) else {
                    return;
                };
                if kind == "UserMessage" {
                    if self.pending_async_input.is_some()
                        || self.pending_sync_waiting_call_id.is_some()
                        || self.pending_escalation.is_some()
                        || self.status != RunStatus::Running
                    {
                        self.clear_pending_waiting();
                        self.set(RunStatus::Running, "正在处理请求", time, true);
                    }
                    return;
                }
                if let Some(ref async_in) = self.pending_async_input {
                    if let Some(item_id) = item.get("id").and_then(Value::as_str) {
                        if !async_in.call_id.is_empty() && item_id == async_in.call_id {
                            return;
                        }
                    }
                }
                if item.get("phase").and_then(Value::as_str) == Some("final_answer") {
                    let text = Self::extract_content_text(item.get("content"))
                        .or_else(|| item.get("text").and_then(Value::as_str).map(String::from));
                    let excerpt = text
                        .as_deref()
                        .map(|t| SummaryText::excerpt(t, 96))
                        .unwrap_or_default();
                    if let Some(ref async_in) = self.pending_async_input {
                        if Self::should_retain_async_waiting(async_in, time, text.as_deref()) {
                            let keep_summary = if !excerpt.is_empty() {
                                excerpt
                            } else {
                                self.completed_after_pending_input
                                    .as_ref()
                                    .map(|(_, s, _)| s.clone())
                                    .unwrap_or_default()
                            };
                            self.completed_after_pending_input =
                                Some(("已生成最终回复".into(), keep_summary, time));
                            return;
                        }
                    }
                    self.clear_pending_waiting();
                    if !excerpt.is_empty() {
                        self.summary = excerpt;
                    }
                    self.set(RunStatus::Completed, "已生成最终回复", time, true);
                } else if self.status == RunStatus::Running
                    && self.pending_async_input.is_none()
                    && self.pending_escalation.is_none()
                {
                    let desc = match kind {
                        "CommandExecution" => "正在处理命令结果",
                        "Reasoning" => "正在分析任务",
                        "FileChange" => "正在检查更改",
                        "SubAgentActivity" => "正在协作处理任务",
                        "McpToolCall" => "正在处理工具结果",
                        _ => "正在处理请求",
                    };
                    self.set(RunStatus::Running, desc, time, false);
                }
            }
            "context_compacted" | "thread_compacted" => {
                self.recently_compacted = true;
            }
            "token_count" => {
                if self.status == RunStatus::Running {
                    self.updated = Some(time);
                }
                if let Some(limits) = payload.get("rate_limits").and_then(Value::as_object) {
                    self.record_limits(limits, time);
                }
                if let Some(info) = payload.get("info").and_then(Value::as_object) {
                    self.record_context(info);
                }
            }
            _ => {}
        }
    }

    fn record_context(&mut self, info: &serde_json::Map<String, Value>) {
        if let Some(win) = info.get("model_context_window").and_then(Value::as_u64) {
            if win > 0 {
                self.context_window_limit = win;
            }
        }
        if let Some(last) = info.get("last_token_usage").and_then(Value::as_object) {
            let total = last.get("total_tokens").and_then(Value::as_u64).unwrap_or(0);
            let input = last.get("input_tokens").and_then(Value::as_u64).unwrap_or(0);
            let output = last.get("output_tokens").and_then(Value::as_u64).unwrap_or(0);
            let used = if total > 0 { total } else { input + output };
            if used > 0 {
                self.last_context_tokens = used;
                self.recently_compacted = false;
            }
        }
    }

    fn record_limits(&mut self, limits: &serde_json::Map<String, Value>, date: f64) {
        if limits
            .get("limit_id")
            .and_then(Value::as_str)
            .unwrap_or("codex")
            != "codex"
        {
            return;
        }
        for slot in ["primary", "secondary"] {
            let Some(entry) = limits.get(slot).and_then(Value::as_object) else {
                continue;
            };
            let Some(minutes) = entry.get("window_minutes").and_then(Value::as_i64) else {
                continue;
            };
            let Some(kind) = WindowKind::ALL
                .into_iter()
                .find(|k| (k.duration() - (minutes as f64) * 60.0).abs() < 0.1)
            else {
                continue;
            };
            let Some(used) = entry.get("used_percent").and_then(Value::as_f64) else {
                continue;
            };
            if !(0.0..=100.0).contains(&used) {
                continue;
            }
            let Some(epoch) = entry.get("resets_at").and_then(Value::as_f64) else {
                continue;
            };
            if epoch <= date || (epoch - date) > kind.duration() + 300.0 {
                continue;
            }
            self.samples.push(UsageSample {
                provider: Provider::Codex,
                kind,
                date,
                used,
                reset: Some(epoch),
            });
        }
    }

    fn set(&mut self, status: RunStatus, detail: &str, time: f64, inferred: bool) {
        if self.started.is_none()
            || (status == RunStatus::Running
                && matches!(self.status, RunStatus::Completed | RunStatus::Stopped))
        {
            self.started = Some(time);
        }
        if status == RunStatus::Running && self.status != RunStatus::Running {
            self.summary.clear();
        }
        self.status = status;
        self.detail = detail.to_string();
        self.inferred = inferred;
        self.updated = Some(time);
    }

    fn is_waiting_event(event: &str) -> bool {
        matches!(
            event,
            "request_user_input"
                | "request_user_input_async"
                | "user_input_request"
                | "exec_approval_request"
                | "apply_patch_approval_request"
                | "command_approval_request"
                | "file_change_approval_request"
                | "mcp_tool_call_approval_request"
                | "permission_request"
                | "request_permissions"
                | "elicitation_request"
        ) || event.ends_with("_approval_request")
            || event.ends_with("_user_input_request")
    }

    fn waiting_detail(event: &str) -> &'static str {
        if event.contains("user_input") || event.contains("elicitation") {
            "等待你补充信息"
        } else if event.contains("patch") || event.contains("file_change") {
            "等待你审批文件修改"
        } else if event.contains("exec") || event.contains("command") {
            "等待你审批命令"
        } else if event.contains("permission") {
            "等待你审批权限"
        } else {
            "等待你确认操作"
        }
    }

    fn extract_content_text(content: Option<&Value>) -> Option<String> {
        let val = content?;
        if let Some(s) = val.as_str() {
            return Some(s.to_string());
        }
        let arr = val.as_array()?;
        for item in arr {
            if let Some(t) = item.get("text").and_then(Value::as_str) {
                if !t.trim().is_empty() {
                    return Some(t.to_string());
                }
            }
        }
        None
    }

    fn extract_waiting_prompt_obj(payload: &serde_json::Map<String, Value>) -> Option<String> {
        if let Some(questions) = payload.get("questions").and_then(Value::as_array) {
            for q in questions {
                if let Some(obj) = q.as_object() {
                    for key in ["question", "title", "prompt", "text", "header"] {
                        if let Some(s) = obj.get(key).and_then(Value::as_str) {
                            let ex = SummaryText::excerpt(s, 96);
                            if !ex.is_empty() {
                                return Some(ex);
                            }
                        }
                    }
                }
            }
        }
        for key in [
            "justification",
            "reason",
            "message",
            "prompt",
            "command",
            "cmd",
            "parsed_cmd",
        ] {
            if let Some(s) = payload.get(key).and_then(Value::as_str) {
                let ex = SummaryText::excerpt(s, 96);
                if !ex.is_empty() {
                    return Some(ex);
                }
            }
            if let Some(arr) = payload.get(key).and_then(Value::as_array) {
                let joined: Vec<&str> = arr.iter().filter_map(Value::as_str).collect();
                if !joined.is_empty() {
                    let ex = SummaryText::excerpt(&joined.join(" "), 96);
                    if !ex.is_empty() {
                        return Some(ex);
                    }
                }
            }
        }
        None
    }

    fn extract_waiting_prompt_value(raw: Option<&Value>) -> Option<String> {
        let v = raw?;
        if let Some(obj) = v.as_object() {
            return Self::extract_waiting_prompt_obj(obj);
        }
        if let Some(text) = v.as_str() {
            if let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(text) {
                return Self::extract_waiting_prompt_obj(&obj);
            }
        }
        None
    }

    fn extract_escalation_prompt(raw: Option<&Value>) -> Option<String> {
        let v = raw?;
        if let Some(obj) = v.as_object() {
            let escalated = obj.get("sandbox_permissions").and_then(Value::as_str)
                == Some("require_escalated")
                || obj
                    .get("with_escalated_permissions")
                    .and_then(Value::as_bool)
                    == Some(true);
            if !escalated {
                return None;
            }
            return Some(Self::extract_waiting_prompt_obj(obj).unwrap_or_default());
        }
        if let Some(text) = v.as_str() {
            if let Ok(parsed) = serde_json::from_str::<Value>(text) {
                if parsed.is_object() {
                    return Self::extract_escalation_prompt(Some(&parsed));
                }
            }
            if text.contains("require_escalated") && text.contains("sandbox_permissions") {
                return Some(String::new());
            }
        }
        None
    }

    fn should_retain_async_waiting(
        async_in: &PendingAsyncInput,
        completion_time: f64,
        message: Option<&str>,
    ) -> bool {
        if completion_time - async_in.time > 180.0 {
            return false;
        }
        let text = message.unwrap_or("").trim();
        if text.is_empty() {
            return true;
        }
        let lower = text.to_lowercase();
        const CUES: &[&str] = &[
            "等待你确认",
            "等你确认",
            "等待确认",
            "请确认",
            "是否确认",
            "等待回复",
            "等待你回复",
            "尚未下载",
            "尚未安装",
            "尚未执行",
            "待你确认",
            "请回复",
            "请告知",
            "waiting for your confirmation",
            "awaiting confirmation",
            "please confirm",
            "let me know",
            "?",
            "？",
        ];
        CUES.iter().any(|c| lower.contains(c))
    }

    fn clean_title(text: &str) -> Option<String> {
        let value = text.trim();
        if value.is_empty() || value.starts_with('<') || value.starts_with("# AGENTS.md") {
            return None;
        }
        let prompt = value
            .rsplit("## My request for Codex:")
            .next()
            .unwrap_or(value);
        let short = prompt.split_whitespace().collect::<Vec<_>>().join(" ");
        if short.is_empty() {
            None
        } else {
            Some(short.chars().take(72).collect())
        }
    }

    fn current_context_usage(&self) -> Option<ContextUsage> {
        if (self.last_context_tokens > 0 || self.recently_compacted)
            && self.context_window_limit > 0
        {
            Some(ContextUsage::new(
                self.last_context_tokens,
                self.context_window_limit,
                false,
                self.recently_compacted,
            ))
        } else {
            None
        }
    }

    fn to_run(&self, named: Option<&str>, client: &str, now: f64) -> Option<AgentRun> {
        if self.id.is_empty() {
            return None;
        }
        let updated = self.updated?;
        let started = self.started?;
        let location = self.folder.clone().filter(|p| {
            p.starts_with('/')
                || p.starts_with("\\\\")
                || (p.len() >= 3 && p.as_bytes()[1] == b':')
        });
        let project = location
            .as_deref()
            .and_then(path_basename)
            .unwrap_or("Codex")
            .to_string();
        let title = named
            .map(String::from)
            .or_else(|| self.title.clone())
            .unwrap_or_else(|| "Codex 任务".into());
        let context = self.current_context_usage();

        if let (Some(ref async_in), Some((ref det, ref sum, fin_time))) = (
            &self.pending_async_input,
            &self.completed_after_pending_input,
        ) {
            if now - async_in.time > 600.0 {
                return Some(AgentRun {
                    id: format!("codex:{}", self.id),
                    provider: Provider::Codex,
                    title,
                    project,
                    status: RunStatus::Completed,
                    detail: det.clone(),
                    started: started.min(*fin_time),
                    updated: *fin_time,
                    model: self.model.clone(),
                    folder: location,
                    inferred: false,
                    summary: sum.clone(),
                    client: client.to_string(),
                    context_usage: context,
                });
            }
        }

        if self.pending_async_input.is_none()
            && self.status == RunStatus::Running
            && self.approval_policy != "never"
        {
            if let Some(ref esc) = self.pending_escalation {
                if esc.auto_reviewed {
                    let esc_age = now - esc.time;
                    if (12.0..=3600.0).contains(&esc_age) {
                        return Some(AgentRun {
                            id: format!("codex:{}", self.id),
                            provider: Provider::Codex,
                            title,
                            project,
                            status: RunStatus::Waiting,
                            detail: esc.detail.clone(),
                            started: started.min(esc.time),
                            updated: esc.time,
                            model: self.model.clone(),
                            folder: location,
                            inferred: true,
                            summary: esc.prompt.clone(),
                            client: client.to_string(),
                            context_usage: context,
                        });
                    }
                }
            }
        }

        let age = now - updated;
        let stale = (self.status == RunStatus::Running && age > 30.0 * 60.0)
            || (self.status == RunStatus::Waiting && age > 3600.0);
        let resolved_status = if stale {
            RunStatus::Unknown
        } else {
            self.status
        };
        let summary = if matches!(resolved_status, RunStatus::Completed | RunStatus::Waiting) {
            self.summary.clone()
        } else {
            String::new()
        };

        Some(AgentRun {
            id: format!("codex:{}", self.id),
            provider: Provider::Codex,
            title,
            project,
            status: resolved_status,
            detail: if stale {
                "长时间没有新记录，状态待确认".into()
            } else {
                self.detail.clone()
            },
            started: started.min(updated),
            updated,
            model: self.model.clone(),
            folder: location,
            inferred: stale || self.inferred,
            summary,
            client: client.to_string(),
            context_usage: context,
        })
    }
}

pub fn parse_iso8601(s: &str) -> Option<f64> {
    DateTime::parse_from_rfc3339(s)
        .ok()
        .map(|dt| dt.timestamp() as f64 + (dt.timestamp_subsec_nanos() as f64) / 1e9)
}

#[allow(dead_code)]
fn _keep_now_secs_used() -> f64 {
    now_secs()
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn codex_reader_parses_windows_session_and_waiting_approval() {
        let dir = tempdir().unwrap();
        let sessions = dir.path().join(".codex").join("sessions").join("2026");
        fs::create_dir_all(&sessions).unwrap();
        let now = chrono::Utc::now();
        let ts1 = (now - chrono::Duration::seconds(30)).to_rfc3339();
        let ts2 = (now - chrono::Duration::seconds(5)).to_rfc3339();
        let log = format!(
            concat!(
                r#"{{"type":"session_meta","payload":{{"id":"thr-win-1","cwd":"C:\\Users\\dev\\orbit-win","context_window":258400}}}}"#,
                "\n",
                r#"{{"type":"turn_context","payload":{{"model":"GPT-5","approval_policy":"on-request"}}}}"#,
                "\n",
                r#"{{"type":"event_msg","timestamp":"{}","payload":{{"type":"user_message","message":"重构 Windows 悬浮横条胶囊"}}}}"#,
                "\n",
                r#"{{"type":"event_msg","timestamp":"{}","payload":{{"type":"exec_approval_request","command":"pnpm test"}}}}"#,
                "\n"
            ),
            ts1, ts2
        );
        fs::write(sessions.join("rollout-1.jsonl"), log).unwrap();

        let mut reader = CodexReader::new(dir.path().to_path_buf(), vec![], None);
        let snap = reader.read(now.timestamp() as f64);
        assert_eq!(snap.runs.len(), 1);
        let run = &snap.runs[0];
        assert_eq!(run.id, "codex:thr-win-1");
        assert_eq!(run.status, RunStatus::Waiting);
        assert_eq!(run.detail, "等待你审批命令");
        assert_eq!(run.summary, "pnpm test");
    }

    #[test]
    fn codex_discovery_prefers_official_home_and_isolates_ambient_env() {
        let dir = tempdir().unwrap();
        let official = dir.path().join(".codex-official");
        let ambient = dir.path().join(".custom-codex-wrapper").join("codex-home");
        fs::create_dir_all(official.join("sessions")).unwrap();
        fs::create_dir_all(ambient.join("sessions")).unwrap();

        let (primary, is_official) = CodexDiscovery::primary_codex_home(dir.path());
        assert!(is_official);
        assert_eq!(primary, official);

        let roots = CodexDiscovery::discover_roots(
            dir.path(),
            &[],
            Some(ambient.to_str().unwrap()),
            false,
        );
        assert_eq!(roots.len(), 1);
        assert!(roots[0].is_primary);
        assert!(roots[0].path.ends_with(".codex-official"));
    }
}
