import type { AgentRun, AppSnapshot, Forecast, Provider, WindowKind } from "../types";

export const PROVIDERS: Provider[] = ["codex", "antigravity"];

export function providerName(provider: Provider): string {
  return provider === "codex" ? "Codex" : "Antigravity";
}

export function providerTint(provider: Provider): string {
  return provider === "codex" ? "#528AF4" : "#9273E5";
}

export function windowTitle(kind: WindowKind): string {
  return kind === "fiveHour" ? "5 小时" : "每周";
}

export function completionKey(run: AgentRun): string {
  return `${run.id}@${Math.floor(run.updated)}`;
}

export function waitingKey(run: AgentRun): string {
  return `${run.id}@waiting@${run.detail}\u001F${run.summary}`;
}

export function isRunWaiting(run: AgentRun, snap: AppSnapshot): boolean {
  return run.status === "waiting" && !snap.dismissedWaiting.includes(waitingKey(run));
}

export function isRunUnread(run: AgentRun, snap: AppSnapshot): boolean {
  return run.status === "completed" && snap.unread.includes(completionKey(run));
}

export function displaySource(run: AgentRun): string {
  return run.client ? `${providerName(run.provider)} · ${run.client}` : providerName(run.provider);
}

export function openActionTitle(run: AgentRun): string {
  if (run.provider === "codex") {
    return run.client === "Orca" ? "切换到 Orca" : "打开 Codex 会话";
  }
  return "切换到 Antigravity";
}

export function contextPercent(run: AgentRun): number {
  const u = run.contextUsage;
  if (!u || u.maxTokens <= 0) return 0;
  return Math.round(Math.min(100, Math.max(0, (u.usedTokens / u.maxTokens) * 100)));
}

export function needsCompaction(run: AgentRun, snap: AppSnapshot): boolean {
  if (!snap.compactReminderEnabled || run.status !== "completed" || !run.contextUsage) {
    return false;
  }
  if (run.contextUsage.recentlyCompacted || run.contextUsage.maxTokens <= 0) {
    return false;
  }
  return contextPercent(run) >= snap.compactThreshold;
}

export function primaryQuota(snap: AppSnapshot, provider: Provider): Forecast {
  const pf = snap.forecasts[provider];
  if (!pf) {
    return emptyForecast();
  }
  return pf.fiveHour.sample ? pf.fiveHour : pf.weekly;
}

export function getForecast(snap: AppSnapshot, provider: Provider, kind: WindowKind): Forecast {
  const pf = snap.forecasts[provider];
  if (!pf) return emptyForecast();
  return kind === "fiveHour" ? pf.fiveHour : pf.weekly;
}

export function visibleWindows(snap: AppSnapshot, provider: Provider): WindowKind[] {
  return snap.forecasts[provider]?.visibleWindows ?? ["fiveHour", "weekly"];
}

export function emptyForecast(): Forecast {
  return {
    sample: null,
    span: 0,
    minimumSpan: 480,
    ratePerSecond: null,
    stale: false,
    untilReset: 0,
    historical: false,
    basis: null,
    remaining: null,
    untilEmpty: null,
    atRisk: false,
    reduction: null,
  };
}

export function formatAgo(dateSec: number, nowSec: number): string {
  const t = Math.floor(nowSec - dateSec);
  if (t < 60) return "刚刚";
  if (t < 3600) return `${Math.floor(t / 60)} 分钟前`;
  if (t < 86400) return `${Math.floor(t / 3600)} 小时前`;
  return `${Math.floor(t / 86400)} 天前`;
}

export function formatElapsed(fromSec: number, toSec: number): string {
  const s = Math.max(0, Math.floor(toSec - fromSec));
  if (s >= 3600) {
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    const rem = s % 60;
    return `${h}:${String(m).padStart(2, "0")}:${String(rem).padStart(2, "0")}`;
  }
  const m = Math.floor(s / 60);
  const rem = s % 60;
  return `${String(m).padStart(2, "0")}:${String(rem).padStart(2, "0")}`;
}

export function formatDuration(seconds: number): string {
  if (seconds < 60) return "不足 1 分钟";
  if (seconds >= 86400) return `${(seconds / 86400).toFixed(1)} 天`;
  const mins = Math.floor(seconds / 60);
  if (mins < 60) return `${mins} 分钟`;
  const h = Math.floor(mins / 60);
  const m = mins % 60;
  return m === 0 ? `${h} 小时` : `${h} 小时 ${m} 分`;
}

export function formatStamp(dateSec: number): string {
  const d = new Date(dateSec * 1000);
  const mm = String(d.getMonth() + 1).padStart(2, "0");
  const dd = String(d.getDate()).padStart(2, "0");
  const hh = String(d.getHours()).padStart(2, "0");
  const min = String(d.getMinutes()).padStart(2, "0");
  return `${mm}/${dd} ${hh}:${min}`;
}

export function formatPercent(n: number | null): string {
  if (n === null || Number.isNaN(n)) return "—";
  if (n > 0 && n < 1) return "<1%";
  return `${Math.round(n)}%`;
}

export function formatTokens(count: number): string {
  if (count >= 1_000_000) {
    const m = count / 1_000_000;
    return Math.abs(m - Math.round(m)) < 0.05 ? `${Math.round(m)}M` : `${m.toFixed(1)}M`;
  }
  if (count >= 100_000) return `${Math.round(count / 1000)}k`;
  if (count >= 1_000) return `${(count / 1000).toFixed(1)}k`;
  return String(count);
}

export function formatPrediction(forecast: Forecast, compact = false): string {
  if (!forecast.sample) return "暂无记录";
  if (forecast.stale) return "等待更新";
  if (forecast.remaining === 0) return "已用完";
  if (forecast.sample.reset === null) return "尚未使用";
  if (forecast.untilEmpty !== null) {
    if (!forecast.atRisk) {
      return forecast.historical
        ? compact
          ? "估算可用至重置"
          : "历史估算可用至重置"
        : "预计可用至重置";
    }
    const prefix = forecast.historical ? (compact ? "估算可用 " : "历史估算 ") : "预计可用 ";
    return prefix + formatDuration(forecast.untilEmpty);
  }
  if (forecast.ratePerSecond === 0) return compact ? "无消耗" : "近期无消耗";
  return "采样中";
}

export function formatReset(forecast: Forecast, compact = false): string {
  if (!forecast.sample) return compact ? "重置未知" : "重置时间未知";
  if (forecast.sample.reset === null) return compact ? "重置待定" : "重置时间待定";
  return `${formatDuration(forecast.untilReset)}后重置`;
}
