use crate::core::{CodexDiscovery, Provider};
use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use tokio::sync::mpsc;

pub struct DirectoryWatcher {
    home: PathBuf,
    watcher: Option<RecommendedWatcher>,
    watched_paths: Vec<PathBuf>,
    active_labels: Arc<Mutex<Vec<String>>>,
    tx: mpsc::UnboundedSender<HashSet<Provider>>,
}

impl DirectoryWatcher {
    pub fn new(home: PathBuf, tx: mpsc::UnboundedSender<HashSet<Provider>>) -> Self {
        Self {
            home,
            watcher: None,
            watched_paths: Vec::new(),
            active_labels: Arc::new(Mutex::new(Vec::new())),
            tx,
        }
    }

    pub fn active_labels(&self) -> Vec<String> {
        self.active_labels
            .lock()
            .map(|g| g.clone())
            .unwrap_or_default()
    }

    pub fn rebuild(&mut self, extra_roots: &[PathBuf]) {
        let env_codex = std::env::var("CODEX_HOME").ok();
        let discovered =
            CodexDiscovery::discover_roots(&self.home, extra_roots, env_codex.as_deref(), true);
        let codex_paths: Vec<PathBuf> = discovered.iter().map(|r| PathBuf::from(&r.path)).collect();
        let orca_parents = CodexDiscovery::orca_account_parents(&self.home);
        let ag_path = self.home.join(".gemini").join("antigravity");

        let mut candidates: Vec<PathBuf> = Vec::new();
        let mut seen = HashSet::<String>::new();
        let mut push_dir = |p: PathBuf| {
            if p.is_dir() {
                let key = p.to_string_lossy().to_lowercase();
                if seen.insert(key) {
                    candidates.push(p);
                }
            }
        };

        for parent in &orca_parents {
            push_dir(parent.clone());
        }
        for path in &codex_paths {
            if orca_parents.iter().any(|parent| path.starts_with(parent)) {
                continue;
            }
            push_dir(path.clone());
        }
        push_dir(ag_path.clone());

        let mut labels = Vec::new();
        if discovered.iter().any(|r| !r.is_orca) {
            labels.push("Codex".to_string());
        }
        if discovered.iter().any(|r| r.is_orca) {
            labels.push("Orca".to_string());
        }
        if ag_path.is_dir() {
            labels.push("Antigravity".to_string());
        }
        if let Ok(mut guard) = self.active_labels.lock() {
            *guard = labels;
        }

        if candidates == self.watched_paths && self.watcher.is_some() {
            return;
        }
        self.watcher = None;
        self.watched_paths = candidates.clone();
        if candidates.is_empty() {
            return;
        }

        let codex_prefixes: Vec<String> = codex_paths
            .iter()
            .map(|p| normalize_prefix(p))
            .collect();
        let orca_prefixes: Vec<String> = orca_parents
            .iter()
            .map(|p| normalize_prefix(p))
            .collect();
        let ag_prefix = normalize_prefix(&ag_path);
        let tx = self.tx.clone();

        let created = notify::recommended_watcher(move |res: notify::Result<Event>| {
            let Ok(event) = res else { return };
            let mut dirty = HashSet::new();
            for path in &event.paths {
                if let Some(p) = classify_path(path, &codex_prefixes, &orca_prefixes, &ag_prefix) {
                    dirty.insert(p);
                    if dirty.len() == Provider::ALL.len() {
                        break;
                    }
                }
            }
            if !dirty.is_empty() {
                let _ = tx.send(dirty);
            }
        });

        let Ok(mut watcher) = created else {
            self.watched_paths.clear();
            return;
        };

        for path in &candidates {
            let _ = watcher.watch(path, RecursiveMode::Recursive);
        }
        self.watcher = Some(watcher);
    }
}

fn normalize_prefix(path: &Path) -> String {
    path.to_string_lossy()
        .replace('\\', "/")
        .trim_end_matches('/')
        .to_lowercase()
}

fn classify_path(
    path: &Path,
    codex_prefixes: &[String],
    orca_prefixes: &[String],
    ag_prefix: &str,
) -> Option<Provider> {
    let norm = path.to_string_lossy().replace('\\', "/").to_lowercase();
    for root in codex_prefixes {
        if norm == *root || norm.starts_with(&format!("{root}/")) {
            let rel = &norm[root.len()..];
            if rel == "/auth.json" || rel == "/session_index.jsonl" {
                return Some(Provider::Codex);
            }
            if rel.starts_with("/sessions/") && (rel.ends_with(".jsonl") || !rel.contains('.')) {
                return Some(Provider::Codex);
            }
            return None;
        }
    }
    for parent in orca_prefixes {
        if norm.starts_with(&format!("{parent}/")) {
            if norm.contains("/home/sessions/")
                && (norm.ends_with(".jsonl")
                    || path
                        .file_name()
                        .and_then(|n| n.to_str())
                        .map(|n| !n.contains('.'))
                        .unwrap_or(false))
            {
                return Some(Provider::Codex);
            }
            if norm.ends_with("/home/session_index.jsonl") {
                return Some(Provider::Codex);
            }
        }
    }
    if norm == ag_prefix || norm.starts_with(&format!("{ag_prefix}/")) {
        let rel = &norm[ag_prefix.len()..];
        if rel.starts_with("/conversation_summaries.db") {
            return Some(Provider::Antigravity);
        }
        if rel.starts_with("/brain/") && rel.ends_with("/transcript.jsonl") {
            return Some(Provider::Antigravity);
        }
    }
    None
}
