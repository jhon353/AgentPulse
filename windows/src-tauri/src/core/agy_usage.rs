use crate::core::codex_quota::{build_hidden_command, which_in_path};
use crate::core::codex_reader::parse_iso8601;
use crate::core::models::{now_secs, Provider, UsageSample, WindowKind};
use serde_json::Value;
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Default)]
pub struct AgyResult {
    pub groups: HashMap<String, Vec<UsageSample>>,
    pub note: String,
}

pub struct AgyUsage {
    home: PathBuf,
    timeout: Duration,
}

impl AgyUsage {
    pub fn new(home: PathBuf) -> Self {
        Self {
            home,
            timeout: Duration::from_secs(25),
        }
    }

    pub fn find_executable(&self) -> Option<PathBuf> {
        let mut candidates: Vec<PathBuf> = Vec::new();
        #[cfg(target_os = "windows")]
        {
            candidates.push(self.home.join(".local/bin/agy.exe"));
            candidates.push(self.home.join(".gemini/bin/agy.exe"));
            candidates.push(self.home.join(".agy/bin/agy.exe"));
            if let Some(local) = std::env::var_os("LOCALAPPDATA") {
                candidates.push(PathBuf::from(&local).join("agy/bin/agy.exe"));
                candidates.push(PathBuf::from(&local).join("Programs/Antigravity/agy.exe"));
                candidates.push(PathBuf::from(&local).join("Antigravity/bin/agy.exe"));
            }
            for name in ["agy.exe", "agy.cmd"] {
                if let Some(found) = which_in_path(name) {
                    candidates.push(found);
                }
            }
        }
        #[cfg(not(target_os = "windows"))]
        {
            candidates.push(self.home.join(".local/bin/agy"));
            candidates.push(self.home.join(".gemini/bin/agy"));
            candidates.push(self.home.join(".agy/bin/agy"));
            candidates.push(PathBuf::from("/opt/homebrew/bin/agy"));
            candidates.push(PathBuf::from("/usr/local/bin/agy"));
            if let Some(found) = which_in_path("agy") {
                candidates.push(found);
            }
        }
        candidates.into_iter().find(|p| p.is_file())
    }

    pub fn fetch(&self) -> AgyResult {
        self.fetch_at(now_secs())
    }

    pub fn fetch_at(&self, now: f64) -> AgyResult {
        let Some(exe) = self.find_executable() else {
            return AgyResult {
                groups: HashMap::new(),
                note: "未找到 agy，自动读取额度需要 Antigravity CLI 1.5.22 或更高版本".into(),
            };
        };

        let mut cmd = build_hidden_command(&exe, &["usage", "--json"]);
        cmd.env("AGY_CLI_DISABLE_AUTO_UPDATE", "true")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        // On Windows, setting SSH_TTY causes agy CLI >= 1.6 to skip desktop auth and fail with "Please sign in".
        #[cfg(not(target_os = "windows"))]
        cmd.env("SSH_TTY", "headless");

        let Ok(mut child) = cmd.spawn() else {
            return AgyResult {
                groups: HashMap::new(),
                note: "无法启动 agy".into(),
            };
        };

        let Some(stdout) = child.stdout.take() else {
            let _ = child.kill();
            return AgyResult {
                groups: HashMap::new(),
                note: "无法读取 agy 返回的数据".into(),
            };
        };

        let (tx, rx) = std::sync::mpsc::channel::<Result<Vec<u8>, ()>>();
        std::thread::spawn(move || {
            let mut buf = Vec::new();
            let res = stdout
                .take(512 * 1024 + 1)
                .read_to_end(&mut buf)
                .map(|_| buf)
                .map_err(|_| ());
            let _ = tx.send(res);
        });

        let deadline = Instant::now() + self.timeout;
        let bytes = loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                let _ = child.kill();
                let _ = child.wait();
                return AgyResult {
                    groups: HashMap::new(),
                    note: "读取 agy 额度超时".into(),
                };
            }
            match rx.recv_timeout(remaining.min(Duration::from_millis(80))) {
                Ok(Ok(data)) => break data,
                Ok(Err(())) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return AgyResult {
                        groups: HashMap::new(),
                        note: "无法读取 agy 返回的数据".into(),
                    };
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break Vec::new(),
            }
        };

        let status = child.wait().ok();
        if !status.map(|s| s.success()).unwrap_or(false) {
            return AgyResult {
                groups: HashMap::new(),
                note: "读取失败，请检查 agy 登录状态、网络和版本（需 1.5.22+）".into(),
            };
        }
        if bytes.len() > 512 * 1024 {
            return AgyResult {
                groups: HashMap::new(),
                note: "agy 返回数据过大".into(),
            };
        }
        Self::parse(&bytes, now)
    }

    pub fn parse(data: &[u8], now: f64) -> AgyResult {
        let Ok(Value::Object(root)) = serde_json::from_slice::<Value>(data) else {
            return AgyResult {
                groups: HashMap::new(),
                note: "agy 未返回有效的额度信息".into(),
            };
        };
        let groups_arr = root
            .get("status")
            .and_then(Value::as_str)
            .filter(|&s| s == "SUCCESS")
            .and_then(|_| root.get("command").and_then(Value::as_object))
            .filter(|c| c.get("name").and_then(Value::as_str) == Some("usage"))
            .and_then(|c| c.get("data").and_then(Value::as_object))
            .and_then(|d| d.get("groups").and_then(Value::as_array));

        let Some(groups_arr) = groups_arr else {
            return AgyResult {
                groups: HashMap::new(),
                note: "agy 未返回有效的额度信息".into(),
            };
        };

        let mut readings: HashMap<String, HashMap<WindowKind, UsageSample>> = HashMap::new();
        for group in groups_arr {
            let Some(group_obj) = group.as_object() else {
                continue;
            };
            let Some(buckets) = group_obj.get("buckets").and_then(Value::as_array) else {
                continue;
            };
            for bucket in buckets {
                let Some(b) = bucket.as_object() else {
                    continue;
                };
                if b.get("disabled").and_then(Value::as_bool) == Some(true) {
                    continue;
                }
                let Some(frac) = b.get("remaining_fraction").and_then(Value::as_f64) else {
                    continue;
                };
                if !(0.0..=1.0).contains(&frac) {
                    continue;
                }
                let kind = match b.get("window").and_then(Value::as_str) {
                    Some("5h") => WindowKind::FiveHour,
                    Some("weekly") => WindowKind::Weekly,
                    _ => continue,
                };
                let label = match b.get("id").and_then(Value::as_str) {
                    Some("gemini-5h" | "gemini-weekly") => "Gemini".to_string(),
                    Some("gemini-argon-wtu-5h" | "gemini-argon-wtu-weekly") => {
                        "Gemini Argon".to_string()
                    }
                    Some("3p-5h" | "3p-weekly") => "Claude / GPT".to_string(),
                    _ => {
                        let Some(name) = group_obj.get("name").and_then(Value::as_str) else {
                            continue;
                        };
                        if name.is_empty()
                            || name.len() > 40
                            || !name
                                .chars()
                                .all(|c| c.is_alphanumeric() || " /-+&.".contains(c))
                        {
                            continue;
                        }
                        name.to_string()
                    }
                };
                let reset_text = b.get("reset_time").and_then(Value::as_str).unwrap_or("");
                let parsed_ts = parse_iso8601(reset_text);
                let reset = if (frac - 1.0).abs() < 1e-9
                    && (reset_text.is_empty() || parsed_ts.map(|t| t <= 0.0).unwrap_or(false))
                {
                    None
                } else if let Some(ts) = parsed_ts {
                    if ts > now && (ts - now) <= kind.duration() + 300.0 {
                        Some(ts)
                    } else {
                        continue;
                    }
                } else {
                    continue;
                };

                readings.entry(label).or_default().insert(
                    kind,
                    UsageSample {
                        provider: Provider::Antigravity,
                        kind,
                        date: now,
                        used: (100.0 - frac * 100.0).clamp(0.0, 100.0),
                        reset,
                    },
                );
            }
        }

        let mut groups: HashMap<String, Vec<UsageSample>> = HashMap::new();
        for (label, map) in readings {
            let ordered: Vec<UsageSample> = WindowKind::ALL
                .into_iter()
                .filter_map(|k| map.get(&k).cloned())
                .collect();
            if !ordered.is_empty() {
                groups.insert(label, ordered);
            }
        }
        let note = if groups.is_empty() {
            "agy 未提供可用的百分比额度".into()
        } else {
            "已通过 agy 同步额度".into()
        };
        AgyResult { groups, note }
    }
}

#[allow(dead_code)]
fn _path_ref(_p: &Path) {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agy_usage_parses_gemini_and_3p_buckets() {
        let now = chrono::Utc::now();
        let reset_5h = (now + chrono::Duration::hours(3)).to_rfc3339();
        let reset_wk = (now + chrono::Duration::days(4)).to_rfc3339();
        let json = serde_json::json!({
            "status": "SUCCESS",
            "command": {
                "name": "usage",
                "data": {
                    "groups": [{
                        "name": "Gemini",
                        "buckets": [
                            { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.82, "reset_time": reset_5h },
                            { "id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.65, "reset_time": reset_wk }
                        ]
                    }]
                }
            }
        });
        let res = AgyUsage::parse(json.to_string().as_bytes(), now.timestamp() as f64);
        assert_eq!(res.groups.get("Gemini").unwrap().len(), 2);
        assert!((res.groups["Gemini"][0].used - 18.0).abs() < 0.01);
    }
}
