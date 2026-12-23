use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn now_secs() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

/// Extracts the last path component handling both Windows (`\`) and POSIX (`/`) separators.
pub fn path_basename(path: &str) -> Option<&str> {
    path.trim_end_matches(|c| c == '/' || c == '\\')
        .rsplit(|c| c == '/' || c == '\\')
        .next()
        .filter(|s| !s.is_empty())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Provider {
    Codex,
    Antigravity,
}

impl Provider {
    pub const ALL: [Provider; 2] = [Provider::Codex, Provider::Antigravity];

    pub fn id(self) -> &'static str {
        match self {
            Provider::Codex => "codex",
            Provider::Antigravity => "antigravity",
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Provider::Codex => "Codex",
            Provider::Antigravity => "Antigravity",
        }
    }

    pub fn compact_command(self) -> &'static str {
        "/compact"
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContextUsage {
    pub used_tokens: u64,
    pub max_tokens: u64,
    pub estimated_limit: bool,
    pub recently_compacted: bool,
}

impl ContextUsage {
    pub fn new(
        used_tokens: u64,
        max_tokens: u64,
        estimated_limit: bool,
        recently_compacted: bool,
    ) -> Self {
        Self {
            used_tokens,
            max_tokens,
            estimated_limit,
            recently_compacted,
        }
    }

    pub fn used_percent(&self) -> f64 {
        if self.max_tokens == 0 {
            return 0.0;
        }
        ((self.used_tokens as f64 / self.max_tokens as f64) * 100.0).clamp(0.0, 100.0)
    }

    pub fn rounded_percent(&self) -> i32 {
        self.used_percent().round() as i32
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RunStatus {
    Running,
    Waiting,
    Completed,
    Stopped,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentRun {
    pub id: String,
    pub provider: Provider,
    pub title: String,
    pub project: String,
    pub status: RunStatus,
    pub detail: String,
    pub started: f64,
    pub updated: f64,
    pub model: String,
    pub folder: Option<String>,
    pub inferred: bool,
    pub summary: String,
    pub client: String,
    pub context_usage: Option<ContextUsage>,
}

impl AgentRun {
    pub fn completion_key(&self) -> String {
        format!("{}@{}", self.id, self.updated.floor() as i64)
    }

    pub fn waiting_key(&self) -> String {
        format!("{}@waiting@{}\u{001F}{}", self.id, self.detail, self.summary)
    }
}

pub struct SummaryText;

impl SummaryText {
    /// Extracts a concise single-line preview from markdown agent output.
    pub fn excerpt(raw: &str, limit: usize) -> String {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return String::new();
        }
        if trimmed.starts_with('{') && trimmed.ends_with('}') {
            return String::new();
        }

        let mut in_fence = false;
        let mut candidates: Vec<String> = Vec::new();
        for raw_line in trimmed.lines() {
            let line = raw_line.trim();
            if line.starts_with("```") || line.starts_with("~~~") {
                in_fence = !in_fence;
                continue;
            }
            if in_fence || line.is_empty() {
                continue;
            }
            if Self::is_separator(line) || (line.starts_with("![") && line.ends_with(')')) {
                continue;
            }
            let cleaned = Self::clean(line);
            if cleaned.is_empty() {
                continue;
            }
            candidates.push(cleaned);
            if candidates.len() >= 2
                && candidates[0].chars().count() >= 12
                && !candidates[0].ends_with(':')
                && !candidates[0].ends_with('：')
            {
                break;
            }
            if candidates.len() >= 3 {
                break;
            }
        }

        let Some(first) = candidates.first() else {
            return String::new();
        };

        let combined = if (first.chars().count() < 10
            || first.ends_with(':')
            || first.ends_with('：'))
            && candidates.len() > 1
        {
            let head = first.trim_matches(|c: char| c == ':' || c == '：' || c.is_whitespace());
            if head.is_empty() {
                candidates[1].clone()
            } else {
                format!("{head} · {}", candidates[1])
            }
        } else {
            first.clone()
        };

        Self::truncate(&combined, limit)
    }

    fn is_separator(line: &str) -> bool {
        let stripped: String = line.chars().filter(|c| !c.is_whitespace()).collect();
        if stripped.len() >= 3 && stripped.chars().all(|c| c == '-' || c == '*' || c == '_') {
            return true;
        }
        if stripped.contains('|') && stripped.chars().all(|c| c == '|' || c == '-' || c == ':') {
            return true;
        }
        false
    }

    fn clean(input: &str) -> String {
        let mut line = input.trim().to_string();
        loop {
            let trimmed = line.trim_start();
            if let Some(rest) = trimmed.strip_prefix('#').or_else(|| trimmed.strip_prefix('>')) {
                line = rest.trim_start().to_string();
            } else {
                break;
            }
        }
        for prefix in ["- [x] ", "- [X] ", "- [ ] ", "- ", "* ", "+ ", "• "] {
            if let Some(rest) = line.strip_prefix(prefix) {
                line = rest.to_string();
                break;
            }
        }
        // Strip leading ordered list prefix like "1. " or "2) "
        if let Some(rest) = Self::strip_ordered_prefix(&line) {
            line = rest.to_string();
        }
        // Convert table rows into dot-separated fragments
        if line.starts_with('|') && line.ends_with('|') {
            let cells: Vec<&str> = line
                .split('|')
                .map(|c| c.trim())
                .filter(|c| !c.is_empty())
                .collect();
            line = cells.join(" · ");
        }
        // Replace markdown links [label](url) with label
        line = Self::strip_markdown_links(&line);
        line = line.replace("**", "").replace("__", "").replace('`', "");
        line.split_whitespace().collect::<Vec<_>>().join(" ")
    }

    fn strip_ordered_prefix(s: &str) -> Option<&str> {
        let bytes = s.as_bytes();
        let mut i = 0;
        while i < bytes.len() && bytes[i].is_ascii_digit() {
            i += 1;
        }
        if i == 0 || i + 1 >= bytes.len() {
            return None;
        }
        if (bytes[i] == b'.' || bytes[i] == b')') && bytes[i + 1].is_ascii_whitespace() {
            Some(s[i + 1..].trim_start())
        } else {
            None
        }
    }

    fn strip_markdown_links(input: &str) -> String {
        let mut out = String::with_capacity(input.len());
        let mut rest = input;
        while let Some(open) = rest.find('[') {
            out.push_str(&rest[..open]);
            let after_open = &rest[open + 1..];
            if let Some(close_bracket) = after_open.find("](") {
                let label = &after_open[..close_bracket];
                let after_mid = &after_open[close_bracket + 2..];
                if let Some(close_paren) = after_mid.find(')') {
                    out.push_str(label);
                    rest = &after_mid[close_paren + 1..];
                    continue;
                }
            }
            out.push('[');
            rest = after_open;
        }
        out.push_str(rest);
        out
    }

    fn truncate(text: &str, limit: usize) -> String {
        if text.chars().count() <= limit {
            return text.to_string();
        }
        let take = limit.saturating_sub(1).max(1);
        let prefix: String = text.chars().take(take).collect();
        format!("{}…", prefix.trim_end())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WindowKind {
    FiveHour,
    Weekly,
}

impl WindowKind {
    pub const ALL: [WindowKind; 2] = [WindowKind::FiveHour, WindowKind::Weekly];

    pub fn duration(self) -> f64 {
        match self {
            WindowKind::FiveHour => 18_000.0,
            WindowKind::Weekly => 604_800.0,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            WindowKind::FiveHour => "5 小时",
            WindowKind::Weekly => "每周",
        }
    }

    pub fn raw_value(self) -> &'static str {
        match self {
            WindowKind::FiveHour => "fiveHour",
            WindowKind::Weekly => "weekly",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UsageSample {
    pub provider: Provider,
    pub kind: WindowKind,
    pub date: f64,
    /// Percentage points consumed: 0.0 ..= 100.0
    pub used: f64,
    /// Reset timestamp in Unix seconds; `None` represents `.distantFuture` (unused bucket).
    pub reset: Option<f64>,
}

#[derive(Debug, Clone, Default)]
pub struct SourceSnapshot {
    pub runs: Vec<AgentRun>,
    pub samples: Vec<UsageSample>,
    pub note: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn summary_excerpt_cleans_markdown_and_fences() {
        let md = "```rust\nfn main() {}\n```\n## 修复完成：\n- [x] 已更新 [Windows胶囊](https://example.com) 的 **拖拽逻辑**";
        let ex = SummaryText::excerpt(md, 96);
        assert_eq!(ex, "修复完成 · 已更新 Windows胶囊 的 拖拽逻辑");
    }

    #[test]
    fn summary_excerpt_skips_json() {
        assert_eq!(SummaryText::excerpt(r#"{"decision":"approve"}"#, 96), "");
    }
}
