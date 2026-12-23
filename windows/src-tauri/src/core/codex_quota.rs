use crate::core::codex_reader::CodexDiscovery;
use crate::core::forecast::Forecast;
use crate::core::models::{now_secs, Provider, UsageSample, WindowKind};
use base64::Engine as _;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, UNIX_EPOCH};

#[derive(Debug, Clone, PartialEq)]
pub struct CodexLogin {
    pub modified: Option<f64>,
    size: u64,
}

impl CodexLogin {
    pub fn inspect(home: &Path) -> Self {
        let (codex_home, _) = CodexDiscovery::primary_codex_home(home);
        let path = codex_home.join("auth.json");
        match fs::metadata(&path) {
            Ok(meta) => {
                let modified = meta
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_secs_f64());
                Self {
                    modified,
                    size: meta.len(),
                }
            }
            Err(_) => Self {
                modified: None,
                size: 0,
            },
        }
    }

    pub fn has_auth(&self) -> bool {
        self.modified.is_some()
    }

    pub fn revision(&self) -> String {
        let bits = self.modified.map(f64::to_bits).unwrap_or(0);
        format!("{}-{bits}", self.size)
    }
}

#[derive(Debug, Clone)]
pub struct CodexQuota {
    pub account_key: Option<String>,
    pub samples: Vec<UsageSample>,
}

impl CodexQuota {
    pub fn parse(result: &serde_json::Map<String, Value>, now: f64) -> Option<Self> {
        let buckets = result.get("rateLimitsByLimitId").and_then(Value::as_object);
        let bucket = buckets
            .and_then(|b| b.get("codex"))
            .or_else(|| result.get("rateLimits"))
            .and_then(Value::as_object)?;
        if bucket
            .get("limitId")
            .and_then(Value::as_str)
            .unwrap_or("codex")
            != "codex"
        {
            return None;
        }
        let mut readings: Vec<UsageSample> = Vec::new();
        for name in ["primary", "secondary"] {
            let Some(window) = bucket.get(name).and_then(Value::as_object) else {
                continue;
            };
            let Some(minutes) = window.get("windowDurationMins").and_then(Value::as_i64) else {
                continue;
            };
            let Some(kind) = WindowKind::ALL
                .into_iter()
                .find(|k| (k.duration() - (minutes as f64) * 60.0).abs() < 0.1)
            else {
                continue;
            };
            if readings.iter().any(|r| r.kind == kind) {
                continue;
            }
            let Some(used) = window.get("usedPercent").and_then(Value::as_f64) else {
                continue;
            };
            if !(0.0..=100.0).contains(&used) {
                continue;
            }
            let Some(seconds) = window.get("resetsAt").and_then(Value::as_f64) else {
                continue;
            };
            if seconds <= now || (seconds - now) > kind.duration() + 300.0 {
                continue;
            }
            readings.push(UsageSample {
                provider: Provider::Codex,
                kind,
                date: now,
                used,
                reset: Some(seconds),
            });
        }

        let account_key = result
            .get("accountId")
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .map(|id| {
                let plan = bucket.get("planType").and_then(Value::as_str).unwrap_or("");
                let mut hasher = Sha256::new();
                hasher.update(format!("AgentPulse:{id}:{plan}").as_bytes());
                base64::engine::general_purpose::STANDARD.encode(hasher.finalize())
            });

        Some(Self {
            account_key,
            samples: readings,
        })
    }

    pub fn is_skipped_codex_binary(path: &Path) -> bool {
        let lower = path.to_string_lossy().replace('\\', "/").to_lowercase();
        if lower.contains("/windowsapps/") {
            return true;
        }
        // Skip third-party vendor CLI shims (e.g. `*-codex/bin/codex.cmd` launching `*-codex.exe`)
        let is_shim = lower.ends_with(".cmd") || lower.ends_with(".bat");
        if is_shim {
            if let Ok(content) = fs::read_to_string(path) {
                if content.len() <= 4096 && content.to_lowercase().contains("-codex.exe") {
                    return true;
                }
            }
        }
        false
    }

    pub fn find_executable(home: &Path) -> Option<PathBuf> {
        Self::find_executable_with_hint(home, None)
    }

    pub fn find_executable_with_hint(home: &Path, cached_bin: Option<&Path>) -> Option<PathBuf> {
        let mut candidates: Vec<PathBuf> = Vec::new();

        if let Some(env_bin) = std::env::var_os("AGENT_PULSE_CODEX_BIN") {
            let p = PathBuf::from(env_bin);
            if p.is_file() {
                return Some(p);
            }
        }
        if let Some(hint) = cached_bin {
            candidates.push(hint.to_path_buf());
        }

        #[cfg(target_os = "windows")]
        {
            candidates.extend(crate::win32::find_running_codex_executables());
            if let Some(local) = std::env::var_os("LOCALAPPDATA") {
                candidates.push(
                    PathBuf::from(&local)
                        .join("Programs")
                        .join("Codex")
                        .join("resources")
                        .join("codex.exe"),
                );
                candidates.push(
                    PathBuf::from(&local)
                        .join("Programs")
                        .join("codex")
                        .join("codex.exe"),
                );
            }
            if let Some(appdata) = std::env::var_os("APPDATA") {
                candidates.push(PathBuf::from(&appdata).join("npm").join("codex.cmd"));
                candidates.push(PathBuf::from(&appdata).join("npm").join("codex.exe"));
            }
            candidates.push(home.join(".local").join("bin").join("codex.exe"));
            candidates.push(home.join(".cargo").join("bin").join("codex.exe"));
            for name in ["codex.exe", "codex.cmd"] {
                candidates.extend(which_all_in_path(name));
            }
        }

        #[cfg(not(target_os = "windows"))]
        {
            candidates.push(PathBuf::from(
                "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            ));
            candidates.push(PathBuf::from("/Applications/Codex.app/Contents/Resources/codex"));
            candidates.push(PathBuf::from("/opt/homebrew/bin/codex"));
            candidates.push(PathBuf::from("/usr/local/bin/codex"));
            candidates.push(home.join(".local/bin/codex"));
            candidates.extend(which_all_in_path("codex"));
        }

        candidates
            .into_iter()
            .find(|p| p.is_file() && !Self::is_skipped_codex_binary(p))
    }

    pub fn fetch(home: &Path, timeout: Duration) -> Option<Self> {
        Self::fetch_with_hint(home, None, timeout).map(|(q, _)| q)
    }

    pub fn fetch_with_hint(
        home: &Path,
        cached_bin: Option<&Path>,
        timeout: Duration,
    ) -> Option<(Self, PathBuf)> {
        let exe = Self::find_executable_with_hint(home, cached_bin)?;
        let (codex_home, _) = CodexDiscovery::primary_codex_home(home);
        let mut cmd = build_hidden_command(&exe, &["app-server", "--stdio"]);
        cmd.env("CODEX_HOME", &codex_home)
            .env_remove("OPENAI_API_KEY")
            .env_remove("OPENAI_BASE_URL")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());

        let mut child = cmd.spawn().ok()?;
        let mut stdin = child.stdin.take()?;
        let stdout = child.stdout.take()?;

        let init = r#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"agent_pulse","version":"0.3.1"}}}"#;
        let read_req = concat!(
            r#"{"method":"initialized","params":{}}"#,
            "\n",
            r#"{"id":2,"method":"account/rateLimits/read","params":{}}"#,
            "\n"
        );
        writeln!(stdin, "{init}").ok()?;
        stdin.flush().ok()?;

        let (tx, rx) = std::sync::mpsc::channel::<String>();
        std::thread::spawn(move || {
            let reader = BufReader::new(stdout);
            for line in reader.lines().map_while(Result::ok) {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });

        let deadline = Instant::now() + timeout;
        let mut parsed = None;
        while Instant::now() < deadline {
            let wait = deadline
                .saturating_duration_since(Instant::now())
                .min(Duration::from_millis(120));
            match rx.recv_timeout(wait) {
                Ok(line) => {
                    let Ok(Value::Object(resp)) = serde_json::from_str::<Value>(&line) else {
                        continue;
                    };
                    let Some(id) = resp.get("id").and_then(Value::as_i64) else {
                        continue;
                    };
                    let Some(result) = resp.get("result").and_then(Value::as_object) else {
                        break;
                    };
                    if id == 1 {
                        if stdin.write_all(read_req.as_bytes()).is_err() || stdin.flush().is_err()
                        {
                            break;
                        }
                    } else if id == 2 {
                        parsed = Self::parse(result, now_secs());
                        break;
                    }
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
            }
        }

        drop(stdin);
        let _ = child.kill();
        let _ = child.wait();
        parsed.map(|q| (q, exe))
    }
}

pub struct CodexUsageState {
    pub login: CodexLogin,
    pub samples: Vec<UsageSample>,
    pub account_key: Option<String>,
    pub synced: bool,
    identity_changed_without_login: bool,
    history: HashMap<String, Vec<UsageSample>>,
}

impl CodexUsageState {
    pub fn new(login: CodexLogin, saved_history: HashMap<String, Vec<UsageSample>>) -> Self {
        Self {
            login,
            samples: Vec::new(),
            account_key: None,
            synced: false,
            identity_changed_without_login: false,
            history: saved_history,
        }
    }

    pub fn saved_history(&self) -> &HashMap<String, Vec<UsageSample>> {
        &self.history
    }

    pub fn observe(&mut self, current: CodexLogin) -> bool {
        if current == self.login {
            return false;
        }
        self.login = current;
        self.samples.clear();
        self.account_key = None;
        self.synced = false;
        self.identity_changed_without_login = false;
        true
    }

    pub fn accept(&mut self, quota: &CodexQuota, requested: &CodexLogin, now: f64) -> bool {
        if requested != &self.login {
            return false;
        }
        let previous = self.account_key.clone();
        if let Some(ref prev) = previous {
            if Some(prev.as_str()) != quota.account_key.as_deref() {
                self.identity_changed_without_login = true;
            }
        }
        self.account_key = quota.account_key.clone();
        self.synced = true;

        let cutoff = now - WindowKind::Weekly.duration();
        self.history.retain(|_, list| {
            list.retain(|s| s.date >= cutoff && s.date <= now);
            !list.is_empty()
        });

        let available: HashSet<WindowKind> = quota.samples.iter().map(|s| s.kind).collect();
        let mut records = self
            .account_key
            .as_ref()
            .and_then(|k| self.history.get(k).cloned())
            .unwrap_or_else(|| {
                if previous == self.account_key {
                    self.samples.clone()
                } else {
                    Vec::new()
                }
            });
        records.retain(|s| available.contains(&s.kind) && s.date >= cutoff && s.date <= now);
        records.extend(quota.samples.iter().cloned());
        self.samples = records.clone();
        if let Some(ref key) = self.account_key {
            self.history.insert(key.clone(), records);
        }
        true
    }

    pub fn readings(&self, logs: &[UsageSample], manual: &[UsageSample]) -> Vec<UsageSample> {
        if self.synced {
            let mut combined = self.samples.clone();
            for entry in manual {
                let tol = Forecast::reset_tolerance(entry.kind);
                if let Some(last) = self.samples.iter().rev().find(|s| s.kind == entry.kind) {
                    if entry.date < last.date && resets_close(last.reset, entry.reset, tol) {
                        combined.push(entry.clone());
                    }
                }
            }
            if !self.identity_changed_without_login {
                if let Some(boundary) = self.login.modified {
                    let mut by_kind: HashMap<WindowKind, Vec<&UsageSample>> = HashMap::new();
                    for s in &self.samples {
                        by_kind.entry(s.kind).or_default().push(s);
                    }
                    for list in by_kind.values_mut() {
                        list.sort_by(|a, b| a.date.total_cmp(&b.date));
                    }
                    for entry in logs {
                        if entry.provider != Provider::Codex || entry.date < boundary {
                            continue;
                        }
                        let Some(kind_samples) = by_kind.get(&entry.kind) else {
                            continue;
                        };
                        let Some(latest) = kind_samples.last() else {
                            continue;
                        };
                        if entry.date >= latest.date {
                            continue;
                        }
                        let tol = Forecast::reset_tolerance(entry.kind);
                        if !resets_close(latest.reset, entry.reset, tol) {
                            continue;
                        }
                        let in_bucket: Vec<&&UsageSample> = kind_samples
                            .iter()
                            .filter(|s| resets_close(latest.reset, s.reset, tol))
                            .collect();
                        if in_bucket.iter().any(|s| (s.date - entry.date).abs() < 5.0) {
                            continue;
                        }
                        if let Some(next) = in_bucket.iter().find(|s| s.date >= entry.date) {
                            if entry.used > next.used + Forecast::JITTER_TOLERANCE {
                                continue;
                            }
                        }
                        if let Some(prev) = in_bucket.iter().rev().find(|s| s.date <= entry.date) {
                            if entry.used + Forecast::JITTER_TOLERANCE < prev.used {
                                continue;
                            }
                        }
                        combined.push(entry.clone());
                    }
                }
            }
            return combined;
        }

        let Some(boundary) = self.login.modified else {
            return manual.to_vec();
        };
        let recent: Vec<UsageSample> = logs
            .iter()
            .filter(|s| s.date >= boundary)
            .cloned()
            .collect();
        let Some(latest_date) = recent.iter().map(|s| s.date).reduce(f64::max) else {
            return manual
                .iter()
                .filter(|s| s.date >= boundary)
                .cloned()
                .collect();
        };
        let kinds: HashSet<WindowKind> = recent
            .iter()
            .filter(|s| (s.date - latest_date).abs() < 0.001)
            .map(|s| s.kind)
            .collect();
        let mut out: Vec<UsageSample> = recent
            .into_iter()
            .filter(|s| kinds.contains(&s.kind))
            .collect();
        out.extend(
            manual
                .iter()
                .filter(|s| s.date >= boundary && kinds.contains(&s.kind))
                .cloned(),
        );
        out
    }
}

fn resets_close(a: Option<f64>, b: Option<f64>, tol: f64) -> bool {
    match (a, b) {
        (Some(x), Some(y)) => (x - y).abs() <= tol,
        _ => false,
    }
}

pub fn which_all_in_path(name: &str) -> Vec<PathBuf> {
    let Some(path_var) = std::env::var_os("PATH") else {
        return Vec::new();
    };
    std::env::split_paths(&path_var)
        .map(|dir| dir.join(name))
        .filter(|candidate| candidate.is_file())
        .collect()
}

pub fn which_in_path(name: &str) -> Option<PathBuf> {
    which_all_in_path(name).into_iter().next()
}

/// Spawns a CLI command cleanly on Windows with CREATE_NO_WINDOW (preventing console flashing),
/// including `.cmd`/`.bat` shims installed by npm.
pub fn build_hidden_command(exe: &Path, args: &[&str]) -> Command {
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        let ext = exe
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_lowercase();
        let mut cmd = if ext == "cmd" || ext == "bat" {
            let mut c = Command::new("cmd.exe");
            c.arg("/C").arg(exe);
            for a in args {
                c.arg(a);
            }
            c
        } else {
            let mut c = Command::new(exe);
            c.args(args);
            c
        };
        cmd.creation_flags(CREATE_NO_WINDOW);
        cmd
    }

    #[cfg(not(target_os = "windows"))]
    {
        let mut cmd = Command::new(exe);
        cmd.args(args);
        cmd
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codex_quota_parses_rpc_result_and_hashes_account() {
        let now = 1_700_000_000.0;
        let raw = serde_json::json!({
            "accountId": "acct_12345",
            "rateLimitsByLimitId": {
                "codex": {
                    "limitId": "codex",
                    "planType": "plus",
                    "primary": { "windowDurationMins": 300, "usedPercent": 26.0, "resetsAt": now + 7200.0 },
                    "secondary": { "windowDurationMins": 10080, "usedPercent": 41.5, "resetsAt": now + 200000.0 }
                }
            }
        });
        let q = CodexQuota::parse(raw.as_object().unwrap(), now).unwrap();
        assert!(q.account_key.is_some());
        assert_ne!(q.account_key.as_deref(), Some("acct_12345"));
        assert_eq!(q.samples.len(), 2);
    }

    #[test]
    fn codex_quota_skips_windowsapps_and_wrapper_shims() {
        assert!(CodexQuota::is_skipped_codex_binary(Path::new(
            r"C:\Program Files\WindowsApps\OpenAI.Codex_1.0\app\resources\codex.exe"
        )));
        let dir = tempfile::tempdir().unwrap();
        let shim = dir.path().join("codex.cmd");
        fs::write(&shim, "@echo off\n\"C:\\tools\\vendor-codex.exe\" %*\n").unwrap();
        assert!(CodexQuota::is_skipped_codex_binary(&shim));
        assert!(!CodexQuota::is_skipped_codex_binary(Path::new(
            r"D:\software\codex-official\app\resources\codex.exe"
        )));
    }
}
