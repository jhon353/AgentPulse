use crate::core::{
    models::now_secs, AgentRun, AgyUsage, AntigravityReader, CodexDiscovery, CodexLogin,
    CodexQuota, CodexReader, CodexRoot, CodexUsageState, CompletionTracker, ContextUsage, Forecast,
    Provider, RunStatus, SourceSnapshot, UsageSample, WindowKind,
};
use crate::win32;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::PathBuf;
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DisplayMode {
    Capsule,
    Widget,
    Full,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ToastKind {
    Completed,
    Waiting,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CapsuleToast {
    pub kind: ToastKind,
    pub run: AgentRun,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersistedSettings {
    pub alerts: bool,
    pub capsule_enabled: bool,
    pub pinned: bool,
    pub compact_reminder_enabled: bool,
    pub compact_threshold: i32,
    pub agy_enabled: bool,
    pub custom_codex_roots: Vec<String>,
    pub manual_samples: Vec<UsageSample>,
    pub codex_usage_history: HashMap<String, Vec<UsageSample>>,
    pub capsule_position: Option<(i32, i32)>,
    #[serde(default)]
    pub cached_codex_bin: Option<String>,
}

impl Default for PersistedSettings {
    fn default() -> Self {
        Self {
            alerts: true,
            capsule_enabled: true,
            pinned: true,
            compact_reminder_enabled: true,
            compact_threshold: 70,
            agy_enabled: true,
            custom_codex_roots: Vec::new(),
            manual_samples: Vec::new(),
            codex_usage_history: HashMap::new(),
            capsule_position: None,
            cached_codex_bin: None,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderForecasts {
    pub five_hour: Forecast,
    pub weekly: Forecast,
    pub visible_windows: Vec<WindowKind>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppSnapshot {
    pub now: f64,
    pub synced: bool,
    pub busy: bool,
    pub demo: bool,
    pub mode: DisplayMode,
    pub provider: Provider,
    pub runs: Vec<AgentRun>,
    pub unread: Vec<String>,
    pub dismissed_waiting: Vec<String>,
    pub manual: Vec<UsageSample>,
    pub notes: HashMap<String, String>,
    pub forecasts: HashMap<String, ProviderForecasts>,
    pub running_count: usize,
    pub waiting_count: usize,
    pub pending_count: usize,
    pub has_risks: bool,
    pub toast: Option<CapsuleToast>,
    pub alerts: bool,
    pub capsule_enabled: bool,
    pub pinned: bool,
    pub compact_reminder_enabled: bool,
    pub compact_threshold: i32,
    pub agy_enabled: bool,
    pub agy_busy: bool,
    pub agy_note: String,
    pub agy_groups: Vec<String>,
    pub codex_busy: bool,
    pub codex_note: String,
    pub watch_status: String,
    pub custom_codex_roots: Vec<String>,
    pub extra_detected_codex_roots: Vec<CodexRoot>,
    pub codex_root_error: Option<String>,
    pub launch_at_login: bool,
}

#[derive(Debug, Clone)]
pub struct PendingNotification {
    pub title: String,
    pub body: String,
}

pub struct Monitor {
    pub home: PathBuf,
    store_dir: PathBuf,
    settings: PersistedSettings,
    codex_reader: CodexReader,
    antigravity_reader: AntigravityReader,
    real: HashMap<Provider, SourceSnapshot>,
    demo_data: HashMap<Provider, SourceSnapshot>,
    tracker: CompletionTracker,
    demo_tracker: CompletionTracker,
    codex_usage: CodexUsageState,
    agy_history: HashMap<String, Vec<UsageSample>>,
    agy_groups: Vec<String>,
    agy_note: String,
    agy_busy: bool,
    codex_busy: bool,
    codex_note: String,
    last_codex_poll: f64,
    last_agy_poll: f64,
    pub synced: bool,
    pub busy: bool,
    pub demo: bool,
    pub mode: DisplayMode,
    pub provider: Provider,
    pub watch_status: String,
    pub codex_root_error: Option<String>,
    pub launch_at_login: bool,
    pub toast: Option<CapsuleToast>,
    notified_risks: HashSet<String>,
    runs: Vec<AgentRun>,
    samples: Vec<UsageSample>,
    notes: HashMap<Provider, String>,
    forecasts: HashMap<Provider, ProviderForecasts>,
}

impl Monitor {
    pub fn new() -> Self {
        let home = CodexDiscovery::default_home();
        let store_dir = directories::ProjectDirs::from("local", "AgentPulse", "AgentPulse")
            .map(|p| p.data_local_dir().to_path_buf())
            .unwrap_or_else(|| home.join(".agentpulse"));
        let settings = load_settings(&store_dir);
        let agy_history = load_agy_history(&store_dir);
        let mut agy_groups: Vec<String> = agy_history.keys().cloned().collect();
        agy_groups.sort();

        let extra_paths: Vec<PathBuf> = settings
            .custom_codex_roots
            .iter()
            .map(PathBuf::from)
            .collect();
        let env_codex = std::env::var("CODEX_HOME").ok();
        let codex_reader = CodexReader::new(home.clone(), extra_paths, env_codex);
        let antigravity_reader = AntigravityReader::new(home.clone());
        let login = CodexLogin::inspect(&home);
        let codex_usage = CodexUsageState::new(login, settings.codex_usage_history.clone());

        let mut monitor = Self {
            home,
            store_dir,
            agy_note: if settings.agy_enabled {
                "正在检查 agy".into()
            } else {
                "已关闭自动采样".into()
            },
            settings,
            codex_reader,
            antigravity_reader,
            real: HashMap::new(),
            demo_data: HashMap::new(),
            tracker: CompletionTracker::new(),
            demo_tracker: CompletionTracker::new(),
            codex_usage,
            agy_history,
            agy_groups,
            agy_busy: false,
            codex_busy: false,
            codex_note: "正在同步当前 Codex 账号…".into(),
            last_codex_poll: 0.0,
            last_agy_poll: 0.0,
            synced: false,
            busy: false,
            demo: false,
            mode: DisplayMode::Capsule,
            provider: Provider::Codex,
            watch_status: "正在启动实时监听…".into(),
            codex_root_error: None,
            launch_at_login: false,
            toast: None,
            notified_risks: HashSet::new(),
            runs: Vec::new(),
            samples: Vec::new(),
            notes: HashMap::new(),
            forecasts: HashMap::new(),
        };
        monitor.recompute(now_secs());
        monitor
    }

    pub fn custom_root_paths(&self) -> Vec<PathBuf> {
        self.settings
            .custom_codex_roots
            .iter()
            .map(PathBuf::from)
            .collect()
    }

    pub fn set_watch_labels(&mut self, labels: Vec<String>) {
        if labels.is_empty() {
            self.watch_status = "每 30 秒检查本地目录".into();
        } else {
            self.watch_status = format!("实时监听 {}（30 秒兜底）", labels.join(" + "));
        }
    }

    pub fn cached_codex_bin(&self) -> Option<PathBuf> {
        self.settings
            .cached_codex_bin
            .as_deref()
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
    }

    pub fn capsule_position(&self) -> Option<(i32, i32)> {
        self.settings.capsule_position
    }

    pub fn set_capsule_position(&mut self, pos: Option<(i32, i32)>) {
        self.settings.capsule_position = pos;
        self.save_settings();
    }

    pub fn poll_readers(&mut self, providers: &HashSet<Provider>) -> Vec<PendingNotification> {
        let now = now_secs();
        if !self.demo {
            if providers.contains(&Provider::Codex) || !self.real.contains_key(&Provider::Codex) {
                let snap = self.codex_reader.read(now);
                self.real.insert(Provider::Codex, snap);
            }
            if providers.contains(&Provider::Antigravity)
                || !self.real.contains_key(&Provider::Antigravity)
            {
                let snap = self.antigravity_reader.read(now);
                self.real.insert(Provider::Antigravity, snap);
            }
            self.synced = true;
        }
        self.recompute(now)
    }

    pub fn should_poll_codex_quota(&mut self, force: bool) -> Option<CodexLogin> {
        if self.demo || self.codex_busy {
            return None;
        }
        let login = CodexLogin::inspect(&self.home);
        let changed = self.codex_usage.observe(login.clone());
        let now = now_secs();
        let interval = if !self.codex_usage.synced {
            30.0
        } else if self.needs_warmup(Provider::Codex) {
            60.0
        } else {
            120.0
        };
        if changed || force || now - self.last_codex_poll >= interval {
            self.last_codex_poll = now;
            self.codex_busy = true;
            self.codex_note = "正在同步当前 Codex 账号…".into();
            Some(login)
        } else {
            None
        }
    }

    pub fn apply_codex_quota(
        &mut self,
        requested: CodexLogin,
        result: Option<(CodexQuota, PathBuf)>,
    ) -> Vec<PendingNotification> {
        self.codex_busy = false;
        let now = now_secs();
        if let Some((quota, exe)) = result {
            let exe_str = exe.to_string_lossy().to_string();
            let bin_changed = self.settings.cached_codex_bin.as_deref() != Some(exe_str.as_str());
            if bin_changed {
                self.settings.cached_codex_bin = Some(exe_str);
            }
            if self.codex_usage.accept(&quota, &requested, now) {
                self.settings.codex_usage_history = self.codex_usage.saved_history().clone();
                self.save_settings();
                self.codex_note = if quota.samples.is_empty() {
                    "当前账号没有可用的额度窗口".into()
                } else {
                    "已同步当前账号额度".into()
                };
            } else if bin_changed {
                self.save_settings();
            }
        } else {
            self.codex_note = if self.codex_usage.synced {
                "同步失败，暂时显示本次登录期间最近同步的余额".into()
            } else {
                "未能同步当前账号，仅检查登录后的本机记录".into()
            };
        }
        self.recompute(now)
    }

    pub fn should_poll_agy(&mut self, force: bool) -> bool {
        if self.demo || self.agy_busy || !self.settings.agy_enabled {
            return false;
        }
        let now = now_secs();
        let interval = if self.needs_warmup(Provider::Antigravity) {
            90.0
        } else {
            300.0
        };
        if force || now - self.last_agy_poll >= interval {
            self.last_agy_poll = now;
            self.agy_busy = true;
            true
        } else {
            false
        }
    }

    pub fn apply_agy_result(&mut self, result: crate::core::AgyResult) -> Vec<PendingNotification> {
        self.agy_busy = false;
        if !self.settings.agy_enabled {
            return Vec::new();
        }
        self.agy_note = result.note;
        let now = now_secs();
        if !result.groups.is_empty() {
            for (name, readings) in &result.groups {
                self.agy_history
                    .entry(name.clone())
                    .or_default()
                    .extend(readings.iter().cloned());
            }
            let cutoff = now - 7.0 * 86_400.0;
            self.agy_history.retain(|_, list| {
                list.retain(|s| s.date >= cutoff);
                !list.is_empty()
            });
            let mut groups: Vec<String> = result.groups.keys().cloned().collect();
            groups.sort();
            self.agy_groups = groups;
            save_agy_history(&self.store_dir, &self.agy_history);
        }
        self.recompute(now)
    }

    fn needs_warmup(&self, provider: Provider) -> bool {
        let Some(pf) = self.forecasts.get(&provider) else {
            return false;
        };
        [&pf.five_hour, &pf.weekly].into_iter().any(|f| {
            f.sample
                .as_ref()
                .map(|s| s.reset.is_some())
                .unwrap_or(false)
                && !f.stale
                && f.remaining != Some(0.0)
                && f.rate_per_second.is_none()
        })
    }

    pub fn toggle_demo(&mut self) {
        self.demo = !self.demo;
        self.demo_tracker = CompletionTracker::new();
        self.toast = None;
        if self.demo {
            self.demo_data = make_demo_data(now_secs());
        } else {
            self.demo_data.clear();
        }
        self.provider = Provider::Codex;
        self.recompute(now_secs());
    }

    pub fn finish_demo_run(&mut self, id: &str) {
        if !self.demo {
            return;
        }
        let now = now_secs();
        for snap in self.demo_data.values_mut() {
            if let Some(run) = snap.runs.iter_mut().find(|r| r.id == id) {
                run.status = RunStatus::Completed;
                run.updated = now;
                run.detail = "本轮任务已完成".into();
                run.summary = "已生成最终改动并验证通过，可直接切回查看详情。".into();
                break;
            }
        }
        self.recompute(now);
    }

    pub fn trigger_demo_waiting(&mut self) {
        if !self.demo {
            self.toggle_demo();
        }
        let now = now_secs();
        if let Some(snap) = self.demo_data.get_mut(&Provider::Codex) {
            if let Some(run) = snap.runs.first_mut() {
                run.status = RunStatus::Waiting;
                run.updated = now;
                run.detail = "等待你审批命令".into();
                run.summary = "是否允许执行 pnpm test --filter windows-capsule 以验证构建？".into();
            }
        }
        self.recompute(now);
    }

    pub fn acknowledge(&mut self, ids: &[String]) {
        let targets: Vec<AgentRun> = self
            .runs
            .iter()
            .filter(|r| ids.contains(&r.id))
            .cloned()
            .collect();
        if self.demo {
            self.demo_tracker.acknowledge(&targets);
        } else {
            self.tracker.acknowledge(&targets);
        }
        if let Some(ref toast) = self.toast {
            if toast.kind == ToastKind::Completed && ids.contains(&toast.run.id) {
                self.toast = None;
            }
        }
    }

    pub fn dismiss_waiting(&mut self, ids: &[String]) {
        let targets: Vec<AgentRun> = self
            .runs
            .iter()
            .filter(|r| ids.contains(&r.id))
            .cloned()
            .collect();
        if self.demo {
            self.demo_tracker.dismiss_waiting(&targets);
        } else {
            self.tracker.dismiss_waiting(&targets);
        }
        if let Some(ref toast) = self.toast {
            if toast.kind == ToastKind::Waiting && ids.contains(&toast.run.id) {
                self.toast = None;
            }
        }
    }

    pub fn dismiss_toast(&mut self) {
        self.toast = None;
    }

    pub fn open_session(&mut self, id: &str) {
        let Some(run) = self.runs.iter().find(|r| r.id == id).cloned() else {
            return;
        };
        if run.status == RunStatus::Completed {
            self.acknowledge(&[run.id.clone()]);
        }
        match run.provider {
            Provider::Codex => {
                if run.client == "Orca" {
                    if !win32::focus_window_by_process_or_title(&["Orca.exe"], &["Orca"]) {
                        win32::open_target("orca://");
                    }
                    return;
                }
                if win32::focus_window_by_process_or_title(
                    &["Codex.exe", "ChatGPT.exe"],
                    &["Codex", "ChatGPT", "Windows Terminal"],
                ) {
                    return;
                }
                let raw_id = run.id.strip_prefix("codex:").unwrap_or(&run.id);
                if !self.demo
                    && !raw_id.is_empty()
                    && raw_id
                        .chars()
                        .all(|c| c.is_alphanumeric() || c == '-' || c == '_')
                {
                    if win32::open_target(&format!("codex://threads/{raw_id}")) {
                        return;
                    }
                }
                win32::open_target("codex://");
            }
            Provider::Antigravity => {
                if win32::focus_window_by_process_or_title(&["Antigravity.exe"], &["Antigravity"]) {
                    return;
                }
                if let Some(local) = std::env::var_os("LOCALAPPDATA") {
                    let exe = PathBuf::from(local)
                        .join("Programs")
                        .join("antigravity")
                        .join("Antigravity.exe");
                    if exe.is_file() && win32::open_target(&exe.to_string_lossy()) {
                        return;
                    }
                }
                win32::open_target("antigravity://");
            }
        }
    }

    pub fn open_folder(&self, folder: &str) {
        win32::open_target(folder);
    }

    pub fn record_manual(&mut self, entry: UsageSample) {
        if self.demo {
            return;
        }
        let cutoff = now_secs() - 8.0 * 86_400.0;
        self.settings.manual_samples.retain(|s| {
            s.date >= cutoff
                && !(s.provider == entry.provider
                    && s.kind == entry.kind
                    && (s.date - entry.date).abs() < 1.0)
        });
        self.settings.manual_samples.push(entry);
        self.save_settings();
        self.recompute(now_secs());
    }

    pub fn remove_manual(&mut self, date: f64, provider: Provider, kind: WindowKind) {
        self.settings.manual_samples.retain(|s| {
            !(s.provider == provider && s.kind == kind && (s.date - date).abs() < 0.001)
        });
        self.save_settings();
        self.recompute(now_secs());
    }

    pub fn update_settings(
        &mut self,
        alerts: Option<bool>,
        capsule_enabled: Option<bool>,
        pinned: Option<bool>,
        compact_reminder_enabled: Option<bool>,
        compact_threshold: Option<i32>,
        agy_enabled: Option<bool>,
    ) {
        if let Some(v) = alerts {
            self.settings.alerts = v;
        }
        if let Some(v) = capsule_enabled {
            self.settings.capsule_enabled = v;
        }
        if let Some(v) = pinned {
            self.settings.pinned = v;
        }
        if let Some(v) = compact_reminder_enabled {
            self.settings.compact_reminder_enabled = v;
        }
        if let Some(v) = compact_threshold {
            self.settings.compact_threshold = v.clamp(40, 90);
        }
        if let Some(v) = agy_enabled {
            self.settings.agy_enabled = v;
            self.agy_note = if v {
                "正在检查 agy".into()
            } else {
                "已关闭自动采样".into()
            };
        }
        self.save_settings();
        self.recompute(now_secs());
    }

    pub fn add_custom_codex_root(&mut self, raw: &str) -> bool {
        self.codex_root_error = None;
        let path = PathBuf::from(raw);
        let Some(normalized) = CodexDiscovery::normalize_root(&path) else {
            self.codex_root_error =
                Some("该目录未包含可读的 sessions 文件夹，请选择 Codex 数据目录（或其 sessions 子目录）。".into());
            return false;
        };
        let (default_root, _) = CodexDiscovery::primary_codex_home(&self.home);
        let norm_key = normalized.to_string_lossy().to_lowercase();
        if norm_key == default_root.to_string_lossy().to_lowercase() {
            self.codex_root_error = Some("默认 Codex 目录已在监控中，无需重复添加。".into());
            return false;
        }
        if self
            .settings
            .custom_codex_roots
            .iter()
            .any(|p| p.to_lowercase() == norm_key)
        {
            self.codex_root_error = Some("该目录已在自定义列表中。".into());
            return false;
        }
        self.settings
            .custom_codex_roots
            .push(normalized.to_string_lossy().to_string());
        self.codex_reader
            .update_extra_roots(self.custom_root_paths());
        self.save_settings();
        true
    }

    pub fn remove_custom_codex_root(&mut self, target: &str) {
        self.codex_root_error = None;
        self.settings
            .custom_codex_roots
            .retain(|p| !p.eq_ignore_ascii_case(target));
        self.codex_reader
            .update_extra_roots(self.custom_root_paths());
        self.save_settings();
    }

    pub fn running_count(&self) -> usize {
        self.runs
            .iter()
            .filter(|r| r.status == RunStatus::Running)
            .count()
    }

    fn active_agy_group(&self) -> &str {
        if self.agy_history.contains_key("Gemini") {
            "Gemini"
        } else {
            self.agy_groups.first().map(String::as_str).unwrap_or("Gemini")
        }
    }

    fn recompute(&mut self, now: f64) -> Vec<PendingNotification> {
        let mut notifications = Vec::new();
        let source = if self.demo { &self.demo_data } else { &self.real };

        let mut unique: HashMap<String, AgentRun> = HashMap::new();
        for snap in source.values() {
            for run in &snap.runs {
                unique
                    .entry(run.id.clone())
                    .and_modify(|existing| {
                        if run.updated >= existing.updated {
                            *existing = run.clone();
                        }
                    })
                    .or_insert_with(|| run.clone());
            }
        }
        let mut ordered: Vec<AgentRun> = unique.into_values().collect();
        ordered.sort_by(|a, b| {
            let ta = if a.status == RunStatus::Running {
                a.started
            } else {
                a.updated
            };
            let tb = if b.status == RunStatus::Running {
                b.started
            } else {
                b.updated
            };
            tb.total_cmp(&ta).then_with(|| a.id.cmp(&b.id))
        });

        let (completed_events, waiting_events) = if self.demo {
            self.demo_tracker.update_events(&ordered, now)
        } else if self.synced {
            self.tracker.update_events(&ordered, now)
        } else {
            (Vec::new(), Vec::new())
        };

        for run in &waiting_events {
            if self.settings.capsule_enabled {
                self.toast = Some(CapsuleToast {
                    kind: ToastKind::Waiting,
                    run: run.clone(),
                });
            }
            if !self.demo && self.settings.alerts {
                let src = if run.client.is_empty() {
                    run.provider.name().to_string()
                } else {
                    format!("{} ({})", run.provider.name(), run.client)
                };
                notifications.push(PendingNotification {
                    title: format!("{src} · 等待你确认"),
                    body: if run.summary.is_empty() {
                        format!("{}（{}）", run.title, run.detail)
                    } else {
                        format!("{}\n{}", run.title, run.summary)
                    },
                });
            }
        }
        for run in &completed_events {
            if self.settings.capsule_enabled
                && !matches!(self.toast, Some(CapsuleToast { kind: ToastKind::Waiting, .. }))
            {
                self.toast = Some(CapsuleToast {
                    kind: ToastKind::Completed,
                    run: run.clone(),
                });
            }
            if !self.demo && self.settings.alerts {
                let src = if run.client.is_empty() {
                    run.provider.name().to_string()
                } else {
                    format!("{} ({})", run.provider.name(), run.client)
                };
                notifications.push(PendingNotification {
                    title: format!("{src} · 任务完成"),
                    body: if run.summary.is_empty() {
                        run.title.clone()
                    } else {
                        format!("{}\n{}", run.title, run.summary)
                    },
                });
            }
        }

        // Reconcile existing toast if the run moved out of waiting
        if let Some(ref toast) = self.toast {
            if toast.kind == ToastKind::Waiting {
                let still_waiting = ordered
                    .iter()
                    .find(|r| r.id == toast.run.id)
                    .map(|r| {
                        r.status == RunStatus::Waiting
                            && !self.active_dismissed_waiting().contains(&r.waiting_key())
                    })
                    .unwrap_or(false);
                if !still_waiting {
                    self.toast = None;
                }
            }
        }

        let mut next_notes: HashMap<Provider, String> = HashMap::new();
        for (&p, snap) in source {
            next_notes.insert(p, snap.note.clone());
        }

        let mut next_samples: Vec<UsageSample> = source
            .values()
            .flat_map(|s| s.samples.iter().cloned())
            .collect();

        if !self.demo {
            let logs = source
                .get(&Provider::Codex)
                .map(|s| s.samples.as_slice())
                .unwrap_or(&[]);
            next_samples.retain(|s| s.provider != Provider::Codex);
            let mut codex_note_text = self.codex_note.clone();
            if !self.codex_busy || self.codex_usage.synced {
                if !self.codex_usage.synced && !self.codex_usage.login.has_auth() && !logs.is_empty()
                {
                    let latest = logs.iter().map(|s| s.date).reduce(f64::max).unwrap_or(0.0);
                    let active_kinds: HashSet<WindowKind> = logs
                        .iter()
                        .filter(|s| (s.date - latest).abs() < 0.001)
                        .map(|s| s.kind)
                        .collect();
                    next_samples.extend(
                        logs.iter()
                            .filter(|s| active_kinds.contains(&s.kind))
                            .cloned(),
                    );
                    next_samples.extend(
                        self.settings
                            .manual_samples
                            .iter()
                            .filter(|s| {
                                s.provider == Provider::Codex && active_kinds.contains(&s.kind)
                            })
                            .cloned(),
                    );
                    codex_note_text = "默认目录未登录，已从扩展目录会话日志只读估算额度".into();
                } else {
                    let codex_manual: Vec<UsageSample> = self
                        .settings
                        .manual_samples
                        .iter()
                        .filter(|s| s.provider == Provider::Codex)
                        .cloned()
                        .collect();
                    next_samples.extend(self.codex_usage.readings(logs, &codex_manual));
                }
            }
            next_notes.insert(Provider::Codex, codex_note_text);

            let has_agy = self.settings.agy_enabled && !self.agy_groups.is_empty();
            if has_agy {
                if let Some(list) = self.agy_history.get(self.active_agy_group()) {
                    next_samples.extend(list.iter().cloned());
                }
            } else {
                next_samples.extend(
                    self.settings
                        .manual_samples
                        .iter()
                        .filter(|s| s.provider == Provider::Antigravity)
                        .cloned(),
                );
            }
        }

        let mut next_forecasts = HashMap::new();
        for p in Provider::ALL {
            let five_hour = Forecast::compute(&next_samples, p, WindowKind::FiveHour, now);
            let weekly = Forecast::compute(&next_samples, p, WindowKind::Weekly, now);
            let visible_windows = Forecast::visible_windows(p, &five_hour);
            for (kind, f) in [(WindowKind::FiveHour, &five_hour), (WindowKind::Weekly, &weekly)] {
                if self.settings.alerts && !self.demo && f.at_risk && !f.historical {
                    if let Some(reset) = f.sample.as_ref().and_then(|s| s.reset) {
                        let key = format!("{}-{}-{}", p.id(), kind.raw_value(), (reset / 60.0) as i64);
                        if self.notified_risks.insert(key) {
                            notifications.push(PendingNotification {
                                title: format!("{} · {}额度预警", p.name(), kind.title()),
                                body: if f.remaining == Some(0.0) {
                                    "本周期额度已用完。".into()
                                } else {
                                    "按近期速度，额度可能在重置前用完。可减少使用或切换模型。".into()
                                },
                            });
                        }
                    }
                }
            }
            next_forecasts.insert(
                p,
                ProviderForecasts {
                    five_hour,
                    weekly,
                    visible_windows,
                },
            );
        }

        self.runs = ordered;
        self.samples = next_samples;
        self.notes = next_notes;
        self.forecasts = next_forecasts;
        notifications
    }

    fn active_unread(&self) -> &HashSet<String> {
        if self.demo {
            &self.demo_tracker.unread
        } else {
            &self.tracker.unread
        }
    }

    fn active_dismissed_waiting(&self) -> &HashSet<String> {
        if self.demo {
            &self.demo_tracker.dismissed_waiting
        } else {
            &self.tracker.dismissed_waiting
        }
    }

    pub fn snapshot(&self) -> AppSnapshot {
        let unread_set = self.active_unread();
        let dismissed_set = self.active_dismissed_waiting();
        let running_count = self
            .runs
            .iter()
            .filter(|r| r.status == RunStatus::Running)
            .count();
        let waiting_count = self
            .runs
            .iter()
            .filter(|r| r.status == RunStatus::Waiting && !dismissed_set.contains(&r.waiting_key()))
            .count();
        let pending_count = waiting_count + unread_set.len();
        let has_risks = self
            .forecasts
            .values()
            .any(|pf| pf.five_hour.at_risk || pf.weekly.at_risk);

        let all_roots = CodexDiscovery::discover_roots(
            &self.home,
            &self.custom_root_paths(),
            std::env::var("CODEX_HOME").ok().as_deref(),
            false,
        );
        let extra_detected: Vec<CodexRoot> = all_roots
            .into_iter()
            .filter(|r| !r.is_primary && !r.is_custom)
            .collect();

        AppSnapshot {
            now: now_secs(),
            synced: self.synced,
            busy: self.busy,
            demo: self.demo,
            mode: self.mode,
            provider: self.provider,
            runs: self.runs.clone(),
            unread: unread_set.iter().cloned().collect(),
            dismissed_waiting: dismissed_set.iter().cloned().collect(),
            manual: self.settings.manual_samples.clone(),
            notes: self
                .notes
                .iter()
                .map(|(k, v)| (k.id().to_string(), v.clone()))
                .collect(),
            forecasts: self
                .forecasts
                .iter()
                .map(|(k, v)| (k.id().to_string(), v.clone()))
                .collect(),
            running_count,
            waiting_count,
            pending_count,
            has_risks,
            toast: self.toast.clone(),
            alerts: self.settings.alerts,
            capsule_enabled: self.settings.capsule_enabled,
            pinned: self.settings.pinned,
            compact_reminder_enabled: self.settings.compact_reminder_enabled,
            compact_threshold: self.settings.compact_threshold,
            agy_enabled: self.settings.agy_enabled,
            agy_busy: self.agy_busy,
            agy_note: self.agy_note.clone(),
            agy_groups: self.agy_groups.clone(),
            codex_busy: self.codex_busy,
            codex_note: self.codex_note.clone(),
            watch_status: self.watch_status.clone(),
            custom_codex_roots: self.settings.custom_codex_roots.clone(),
            extra_detected_codex_roots: extra_detected,
            codex_root_error: self.codex_root_error.clone(),
            launch_at_login: self.launch_at_login,
        }
    }

    fn save_settings(&self) {
        let _ = fs::create_dir_all(&self.store_dir);
        let path = self.store_dir.join("settings.json");
        if let Ok(json) = serde_json::to_vec_pretty(&self.settings) {
            let _ = fs::write(path, json);
        }
    }
}

fn load_settings(dir: &PathBuf) -> PersistedSettings {
    fs::read(dir.join("settings.json"))
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

fn load_agy_history(dir: &PathBuf) -> HashMap<String, Vec<UsageSample>> {
    fs::read(dir.join("agy.json"))
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

fn save_agy_history(dir: &PathBuf, history: &HashMap<String, Vec<UsageSample>>) {
    let _ = fs::create_dir_all(dir);
    if let Ok(json) = serde_json::to_vec(history) {
        let _ = fs::write(dir.join("agy.json"), json);
    }
}

pub fn run_cli_diagnostics(codex_only: bool) -> i32 {
    let home = CodexDiscovery::default_home();
    let store_dir = directories::ProjectDirs::from("local", "AgentPulse", "AgentPulse")
        .map(|p| p.data_local_dir().to_path_buf())
        .unwrap_or_else(|| home.join(".agentpulse"));
    let settings = load_settings(&store_dir);
    let cached_bin = settings
        .cached_codex_bin
        .as_deref()
        .filter(|s| !s.is_empty())
        .map(PathBuf::from);
    let (codex_home, is_official) = CodexDiscovery::primary_codex_home(&home);
    let codex_bin = CodexQuota::find_executable_with_hint(&home, cached_bin.as_deref());
    println!(
        "Codex home: {} (official={})",
        codex_home.display(),
        is_official
    );
    println!(
        "Codex CLI: {}",
        codex_bin
            .as_ref()
            .map(|p| p.display().to_string())
            .unwrap_or_else(|| "not found".into())
    );
    let login = CodexLogin::inspect(&home);
    let mut state = CodexUsageState::new(login.clone(), HashMap::new());
    let now = now_secs();
    if let Some((quota, _)) =
        CodexQuota::fetch_with_hint(&home, cached_bin.as_deref(), Duration::from_secs(15))
    {
        state.accept(&quota, &login, now);
        println!("Codex account identified: {}", state.account_key.is_some());
        let five_hour = Forecast::compute(&state.samples, Provider::Codex, WindowKind::FiveHour, now);
        for kind in Forecast::visible_windows(Provider::Codex, &five_hour) {
            let f = Forecast::compute(&state.samples, Provider::Codex, kind, now);
            let pct = f
                .remaining
                .map(|r| format!("{}%", r.round() as i32))
                .unwrap_or_else(|| "missing".into());
            println!("Codex {} {}", kind.raw_value(), pct);
        }
    } else {
        println!("Codex quota sync failed (ensure codex CLI is installed & signed in)");
        if codex_only {
            return 1;
        }
    }
    if codex_only {
        return 0;
    }

    let mut codex_reader = CodexReader::new(home.clone(), vec![], std::env::var("CODEX_HOME").ok());
    let mut ag_reader = AntigravityReader::new(home.clone());
    let codex_snap = codex_reader.read(now);
    let ag_snap = ag_reader.read(now);
    let agy = AgyUsage::new(home).fetch_at(now);
    println!(
        "Codex: {} sessions; Antigravity: {} sessions. {}",
        codex_snap.runs.len(),
        ag_snap.runs.len(),
        agy.note
    );
    0
}

fn make_demo_data(now: f64) -> HashMap<Provider, SourceSnapshot> {
    let make_run = |id: &str,
                    provider: Provider,
                    title: &str,
                    project: &str,
                    detail: &str,
                    secs: f64,
                    done: bool,
                    summary: &str,
                    ctx: Option<ContextUsage>| {
        AgentRun {
            id: id.into(),
            provider,
            title: title.into(),
            project: project.into(),
            status: if done {
                RunStatus::Completed
            } else {
                RunStatus::Running
            },
            detail: if done {
                "本轮任务已完成".into()
            } else {
                detail.into()
            },
            started: now - secs - if done { 864.0 } else { 0.0 },
            updated: if done { now - secs } else { now - 1.0 },
            model: match provider {
                Provider::Codex => "GPT-5".into(),
                Provider::Antigravity => "Gemini Pro".into(),
            },
            folder: None,
            inferred: false,
            summary: summary.into(),
            client: String::new(),
            context_usage: ctx,
        }
    };

    let make_history = |provider: Provider, hour: f64, week: f64, h_rate: f64, w_rate: f64| {
        let mut out = Vec::new();
        for i in 0..=6 {
            let t = i as f64;
            out.push(UsageSample {
                provider,
                kind: WindowKind::FiveHour,
                date: now - 1200.0 * t,
                used: 100.0 - hour - h_rate * t / 3.0,
                reset: Some(now + 2.8 * 3600.0),
            });
            out.push(UsageSample {
                provider,
                kind: WindowKind::Weekly,
                date: now - 43_200.0 * t,
                used: 100.0 - week - w_rate * t / 2.0,
                reset: Some(now + 3.5 * 86_400.0),
            });
        }
        out
    };

    let mut map = HashMap::new();
    map.insert(
        Provider::Codex,
        SourceSnapshot {
            runs: vec![
                make_run(
                    "1",
                    Provider::Codex,
                    "重构工作台的快捷指令面板",
                    "orbit-desktop",
                    "正在修改文件",
                    203.0,
                    false,
                    "",
                    Some(ContextUsage::new(112_400, 258_400, false, false)),
                ),
                make_run(
                    "2",
                    Provider::Codex,
                    "为支付回调补充单元测试",
                    "studio-api",
                    "正在运行测试",
                    458.0,
                    false,
                    "",
                    Some(ContextUsage::new(204_200, 258_400, false, false)),
                ),
                make_run(
                    "5",
                    Provider::Codex,
                    "修复登录页的键盘遮挡问题",
                    "nomad-win",
                    "",
                    552.0,
                    true,
                    "已改用动态工作区布局避让输入框，多分辨率回归通过。",
                    Some(ContextUsage::new(201_550, 258_400, false, false)),
                ),
            ],
            samples: make_history(Provider::Codex, 52.0, 36.0, 20.0, 15.0),
            note: String::new(),
        },
    );
    map.insert(
        Provider::Antigravity,
        SourceSnapshot {
            runs: vec![
                make_run(
                    "3",
                    Provider::Antigravity,
                    "优化悬浮横条胶囊的展开动效",
                    "lumen-web",
                    "正在预览效果",
                    736.0,
                    false,
                    "",
                    Some(ContextUsage::new(163_000, 512_000, true, false)),
                ),
                make_run(
                    "6",
                    Provider::Antigravity,
                    "更新组件库使用文档",
                    "design-kit",
                    "",
                    1320.0,
                    true,
                    "补齐了 Button、Modal 和 Toast 的交互示例与暗色模式说明。",
                    Some(ContextUsage::new(143_000, 512_000, true, false)),
                ),
                make_run(
                    "4",
                    Provider::Antigravity,
                    "整理深色模式配色方案",
                    "design-kit",
                    "",
                    123.0,
                    true,
                    "统一了 6 组表面层级与边框透明度，对比度均已满足 AA 标准。",
                    Some(ContextUsage::new(390_000, 512_000, true, false)),
                ),
            ],
            samples: make_history(Provider::Antigravity, 72.0, 29.0, 9.0, 13.0),
            note: String::new(),
        },
    );
    map
}
