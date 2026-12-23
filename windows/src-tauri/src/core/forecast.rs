use crate::core::models::{AgentRun, Provider, RunStatus, UsageSample, WindowKind};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ForecastBasis {
    Direct,
    PriorWindow,
    CycleAverage,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Forecast {
    pub sample: Option<UsageSample>,
    pub span: f64,
    pub minimum_span: f64,
    pub rate_per_second: Option<f64>,
    pub stale: bool,
    pub until_reset: f64,
    pub historical: bool,
    pub basis: Option<ForecastBasis>,
    pub remaining: Option<f64>,
    pub until_empty: Option<f64>,
    pub at_risk: bool,
    pub reduction: Option<i32>,
}

impl Forecast {
    pub const JITTER_TOLERANCE: f64 = 1.5;

    pub fn reset_tolerance(kind: WindowKind) -> f64 {
        match kind {
            WindowKind::FiveHour => 180.0,
            WindowKind::Weekly => 600.0,
        }
    }

    pub fn minimum_span(kind: WindowKind) -> f64 {
        match kind {
            WindowKind::FiveHour => 8.0 * 60.0,
            WindowKind::Weekly => 60.0 * 60.0,
        }
    }

    pub fn visible_windows(provider: Provider, five_hour: &Forecast) -> Vec<WindowKind> {
        if provider == Provider::Codex && five_hour.sample.is_none() {
            vec![WindowKind::Weekly]
        } else {
            WindowKind::ALL.to_vec()
        }
    }

    pub fn compute(records: &[UsageSample], provider: Provider, kind: WindowKind, now: f64) -> Self {
        let minimum = Self::minimum_span(kind);
        let mut history: Vec<UsageSample> = records
            .iter()
            .filter(|s| {
                if s.provider != provider
                    || s.kind != kind
                    || !(0.0..=100.0).contains(&s.used)
                    || s.date > now
                {
                    return false;
                }
                match s.reset {
                    Some(reset) => {
                        reset > s.date && (reset - s.date) <= kind.duration() + 300.0
                    }
                    None => s.used == 0.0 && (now - s.date) < kind.duration(),
                }
            })
            .cloned()
            .collect();
        history.sort_by(|a, b| a.date.total_cmp(&b.date));

        let Some(last) = history.last().cloned() else {
            return Self::empty(minimum);
        };
        if let Some(reset) = last.reset {
            if reset <= now {
                return Self::empty(minimum);
            }
        }

        let until_reset = match last.reset {
            Some(reset) => (reset - now).max(0.0),
            None => f64::MAX,
        };
        let stale = (now - last.date)
            > match kind {
                WindowKind::FiveHour => 1800.0,
                WindowKind::Weekly => 86_400.0,
            };

        let lookback = match kind {
            WindowKind::FiveHour => 7200.0,
            WindowKind::Weekly => 3.0 * 86_400.0,
        };
        let reset_tol = Self::reset_tolerance(kind);
        let is_idle_sliding = Self::is_idle_sliding_window(&last, kind);

        let mut first = last.clone();
        let mut low = last.used;
        for entry in history[..history.len().saturating_sub(1)].iter().rev() {
            if is_idle_sliding && Self::is_idle_sliding_window(entry, kind) {
                first = entry.clone();
                if last.date - first.date >= lookback {
                    break;
                }
                continue;
            }
            if !Self::resets_match(entry.reset, last.reset, reset_tol)
                || entry.used > low + Self::JITTER_TOLERANCE
            {
                break;
            }
            if entry.used < low {
                low = entry.used;
            }
            first = entry.clone();
            if last.date - first.date >= lookback {
                break;
            }
        }

        let current_span = (last.date - first.date).max(0.0);
        let mut historical = false;
        let (span, rate_per_second, basis) = if current_span >= minimum {
            let rate = (last.used - first.used).max(0.0) / current_span;
            (current_span, Some(rate), Some(ForecastBasis::Direct))
        } else if kind == WindowKind::Weekly
            && last.used > 0.0
            && last.used < 100.0
            && !stale
            && Self::recent_baseline(&history, &last, now).is_some()
        {
            let (base_span, base_rate) = Self::recent_baseline(&history, &last, now).unwrap();
            historical = true;
            (base_span, Some(base_rate), Some(ForecastBasis::PriorWindow))
        } else if kind == WindowKind::Weekly
            && current_span >= 60.0
            && last.used >= 1.0
            && last.used < 100.0
            && !stale
        {
            if let Some(reset) = last.reset {
                let cycle_elapsed = kind.duration() - (reset - last.date);
                if cycle_elapsed >= 4.0 * 3600.0 {
                    historical = true;
                    (
                        cycle_elapsed,
                        Some(last.used / cycle_elapsed),
                        Some(ForecastBasis::CycleAverage),
                    )
                } else {
                    (current_span, None, None)
                }
            } else {
                (current_span, None, None)
            }
        } else {
            (current_span, None, None)
        };

        let remaining = Some((100.0 - last.used).clamp(0.0, 100.0));
        let until_empty = if stale {
            None
        } else if remaining == Some(0.0) {
            Some(0.0)
        } else if let (Some(rem), Some(rate)) = (remaining, rate_per_second) {
            if rate > 0.0 {
                Some(rem / rate)
            } else {
                None
            }
        } else {
            None
        };

        let at_risk = match (until_empty, last.reset) {
            (Some(eta), Some(_)) => eta < until_reset,
            _ => false,
        };
        let reduction = if at_risk {
            match until_empty {
                Some(eta) if eta > 0.0 && until_reset > 0.0 && until_reset.is_finite() => {
                    Some((((1.0 - eta / until_reset) * 100.0).ceil() as i32).min(100))
                }
                _ => None,
            }
        } else {
            None
        };

        Self {
            sample: Some(last),
            span,
            minimum_span: minimum,
            rate_per_second,
            stale,
            until_reset: if until_reset.is_finite() {
                until_reset
            } else {
                0.0
            },
            historical,
            basis,
            remaining,
            until_empty,
            at_risk,
            reduction,
        }
    }

    fn empty(minimum_span: f64) -> Self {
        Self {
            sample: None,
            span: 0.0,
            minimum_span,
            rate_per_second: None,
            stale: false,
            until_reset: 0.0,
            historical: false,
            basis: None,
            remaining: None,
            until_empty: None,
            at_risk: false,
            reduction: None,
        }
    }

    fn resets_match(a: Option<f64>, b: Option<f64>, tol: f64) -> bool {
        match (a, b) {
            (Some(x), Some(y)) => (x - y).abs() <= tol,
            (None, None) => true,
            _ => false,
        }
    }

    fn is_idle_sliding_window(sample: &UsageSample, kind: WindowKind) -> bool {
        if sample.used != 0.0 {
            return false;
        }
        match sample.reset {
            None => true,
            Some(reset) => ((reset - sample.date) - kind.duration()).abs() <= 120.0,
        }
    }

    fn recent_baseline(
        history: &[UsageSample],
        current: &UsageSample,
        now: f64,
    ) -> Option<(f64, f64)> {
        let reset_tol = Self::reset_tolerance(WindowKind::Weekly);
        let minimum_baseline = 6.0 * 3600.0;
        let mut end: Option<&UsageSample> = None;
        let mut low: Option<f64> = None;
        let mut baseline: Option<(f64, f64)> = None;

        for point in history.iter().rev() {
            if now - point.date > WindowKind::Weekly.duration() {
                break;
            }
            if point.reset.is_none() || Self::resets_match(current.reset, point.reset, reset_tol) {
                if baseline.is_some() {
                    break;
                }
                end = None;
                low = None;
                continue;
            }
            let Some(newest) = end else {
                end = Some(point);
                low = Some(point.used);
                continue;
            };
            let current_low = low.unwrap_or(point.used);
            if !Self::resets_match(point.reset, newest.reset, reset_tol)
                || point.used > current_low + Self::JITTER_TOLERANCE
            {
                if baseline.is_some() {
                    break;
                }
                end = Some(point);
                low = Some(point.used);
                continue;
            }
            if point.used < current_low {
                low = Some(point.used);
            }
            let duration = newest.date - point.date;
            if duration >= minimum_baseline && newest.used > point.used {
                baseline = Some((duration, (newest.used - point.used) / duration));
                if duration >= 3.0 * 86_400.0 {
                    break;
                }
            }
        }
        baseline
    }
}

/// Tracks live session state transitions without generating spurious notifications on startup.
#[derive(Debug, Default)]
pub struct CompletionTracker {
    prior: Option<HashMap<String, AgentRun>>,
    pub unread: HashSet<String>,
    pub dismissed_waiting: HashSet<String>,
    notified_waiting: HashSet<String>,
    announced_completions: HashSet<String>,
}

impl CompletionTracker {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn update_events(
        &mut self,
        runs: &[AgentRun],
        now: f64,
    ) -> (Vec<AgentRun>, Vec<AgentRun>) {
        let previous = self.prior.take();
        let mut next_prior: HashMap<String, AgentRun> = HashMap::new();
        for run in runs {
            next_prior
                .entry(run.id.clone())
                .and_modify(|existing| {
                    if run.updated >= existing.updated {
                        *existing = run.clone();
                    }
                })
                .or_insert_with(|| run.clone());
        }
        self.prior = Some(next_prior);

        if let Some(ref prev_map) = previous {
            for run in runs.iter().filter(|r| r.status == RunStatus::Completed) {
                if let Some(old) = prev_map.get(&run.id) {
                    if old.status == RunStatus::Completed
                        && (old.started - run.started).abs() < 0.001
                        && old.completion_key() != run.completion_key()
                    {
                        if self.unread.remove(&old.completion_key()) {
                            self.unread.insert(run.completion_key());
                        }
                        if self.announced_completions.remove(&old.completion_key()) {
                            self.announced_completions.insert(run.completion_key());
                        }
                    }
                }
            }
        }

        let current_completed_keys: HashSet<String> = runs
            .iter()
            .filter(|r| r.status == RunStatus::Completed)
            .map(AgentRun::completion_key)
            .collect();
        self.unread.retain(|k| current_completed_keys.contains(k));

        let current_waiting_keys: HashSet<String> = runs
            .iter()
            .filter(|r| r.status == RunStatus::Waiting)
            .map(AgentRun::waiting_key)
            .collect();
        self.notified_waiting
            .retain(|k| current_waiting_keys.contains(k));
        self.dismissed_waiting
            .retain(|k| current_waiting_keys.contains(k));

        let Some(prev_map) = previous else {
            self.announced_completions = current_completed_keys;
            return (Vec::new(), Vec::new());
        };

        let live_ids: HashSet<&str> = runs.iter().map(|r| r.id.as_str()).collect();
        self.announced_completions.retain(|key| {
            key.rfind('@')
                .map(|idx| live_ids.contains(&key[..idx]))
                .unwrap_or(false)
        });

        let mut completed = Vec::new();
        for run in runs.iter().filter(|r| r.status == RunStatus::Completed) {
            let old = prev_map.get(&run.id);
            let transitioned_from_active = old
                .map(|o| matches!(o.status, RunStatus::Running | RunStatus::Waiting))
                .unwrap_or(false);
            let max_age = if transitioned_from_active { 300.0 } else { 90.0 };
            if now - run.updated >= max_age {
                continue;
            }
            if let Some(old) = old {
                if old.status == RunStatus::Completed {
                    if (old.started - run.started).abs() < 0.001 || run.updated <= old.updated {
                        continue;
                    }
                } else if transitioned_from_active {
                    if run.updated < old.updated - 1.0 {
                        continue;
                    }
                } else if run.updated < old.updated {
                    continue;
                }
            }
            let key = run.completion_key();
            if self.announced_completions.insert(key.clone()) && self.unread.insert(key) {
                completed.push(run.clone());
            }
        }

        let mut waiting = Vec::new();
        for run in runs.iter().filter(|r| r.status == RunStatus::Waiting) {
            let transitioned_from_other = prev_map
                .get(&run.id)
                .map(|o| o.status != RunStatus::Waiting)
                .unwrap_or(false);
            let max_age = if transitioned_from_other {
                1800.0
            } else {
                600.0
            };
            let key = run.waiting_key();
            if self.dismissed_waiting.contains(&key) || now - run.updated >= max_age {
                continue;
            }
            if let Some(old) = prev_map.get(&run.id) {
                if old.status == RunStatus::Waiting
                    && old.summary == run.summary
                    && old.detail == run.detail
                {
                    continue;
                }
            }
            if self.notified_waiting.insert(key) {
                waiting.push(run.clone());
            }
        }

        (completed, waiting)
    }

    pub fn acknowledge(&mut self, runs: &[AgentRun]) {
        for run in runs {
            self.unread.remove(&run.completion_key());
        }
    }

    pub fn dismiss_waiting(&mut self, runs: &[AgentRun]) {
        for run in runs {
            self.dismissed_waiting.insert(run.waiting_key());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn direct_five_hour_forecast_detects_risk() {
        let now = 1_700_000_000.0;
        let reset = now + 3.0 * 3600.0;
        let samples = vec![
            UsageSample {
                provider: Provider::Codex,
                kind: WindowKind::FiveHour,
                date: now - 3600.0,
                used: 30.0,
                reset: Some(reset),
            },
            UsageSample {
                provider: Provider::Codex,
                kind: WindowKind::FiveHour,
                date: now,
                used: 60.0,
                reset: Some(reset),
            },
        ];
        let f = Forecast::compute(&samples, Provider::Codex, WindowKind::FiveHour, now);
        assert_eq!(f.basis, Some(ForecastBasis::Direct));
        assert_eq!(f.remaining, Some(40.0));
        assert!(f.at_risk);
        // 30% per hour -> 40% remaining = 4800s (< 10800s until reset)
        assert!((f.until_empty.unwrap() - 4800.0).abs() < 1.0);
    }

    #[test]
    fn completion_tracker_does_not_alert_on_first_snapshot() {
        let now = 1_700_000_000.0;
        let mut tracker = CompletionTracker::new();
        let initial = AgentRun {
            id: "codex:1".into(),
            provider: Provider::Codex,
            title: "Task".into(),
            project: "proj".into(),
            status: RunStatus::Running,
            detail: "running".into(),
            started: now - 30.0,
            updated: now - 2.0,
            model: "GPT-5".into(),
            folder: None,
            inferred: false,
            summary: String::new(),
            client: String::new(),
            context_usage: None,
        };
        let (c1, w1) = tracker.update_events(&[initial.clone()], now);
        assert!(c1.is_empty() && w1.is_empty());

        let mut done = initial;
        done.status = RunStatus::Completed;
        done.updated = now;
        let (c2, _) = tracker.update_events(&[done.clone()], now + 1.0);
        assert_eq!(c2.len(), 1);
        assert!(tracker.unread.contains(&done.completion_key()));
    }
}
