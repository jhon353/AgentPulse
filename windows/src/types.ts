export type Provider = "codex" | "antigravity";
export type WindowKind = "fiveHour" | "weekly";
export type RunStatus = "running" | "waiting" | "completed" | "stopped" | "unknown";
export type DisplayMode = "capsule" | "widget" | "full";
export type SheetKind = "settings" | "entry" | "explanation" | null;
export type ForecastBasis = "direct" | "priorWindow" | "cycleAverage";

export interface ContextUsage {
  usedTokens: number;
  maxTokens: number;
  estimatedLimit: boolean;
  recentlyCompacted: boolean;
}

export interface AgentRun {
  id: string;
  provider: Provider;
  title: string;
  project: string;
  status: RunStatus;
  detail: string;
  started: number;
  updated: number;
  model: string;
  folder: string | null;
  inferred: boolean;
  summary: string;
  client: string;
  contextUsage: ContextUsage | null;
}

export interface UsageSample {
  provider: Provider;
  kind: WindowKind;
  date: number;
  used: number;
  reset: number | null;
}

export interface Forecast {
  sample: UsageSample | null;
  span: number;
  minimumSpan: number;
  ratePerSecond: number | null;
  stale: boolean;
  untilReset: number;
  historical: boolean;
  basis: ForecastBasis | null;
  remaining: number | null;
  untilEmpty: number | null;
  atRisk: boolean;
  reduction: number | null;
}

export interface ProviderForecasts {
  fiveHour: Forecast;
  weekly: Forecast;
  visibleWindows: WindowKind[];
}

export interface CodexRoot {
  path: string;
  label: string;
  isPrimary: boolean;
  isOrca: boolean;
  isCustom: boolean;
}

export interface CapsuleToast {
  kind: "completed" | "waiting";
  run: AgentRun;
}

export interface AppSnapshot {
  now: number;
  synced: boolean;
  busy: boolean;
  demo: boolean;
  mode: DisplayMode;
  provider: Provider;
  runs: AgentRun[];
  unread: string[];
  dismissedWaiting: string[];
  manual: UsageSample[];
  notes: Record<string, string>;
  forecasts: Record<string, ProviderForecasts>;
  runningCount: number;
  waitingCount: number;
  pendingCount: number;
  hasRisks: boolean;
  toast: CapsuleToast | null;
  alerts: boolean;
  capsuleEnabled: boolean;
  pinned: boolean;
  compactReminderEnabled: boolean;
  compactThreshold: number;
  agyEnabled: boolean;
  agyBusy: boolean;
  agyNote: string;
  agyGroups: string[];
  codexBusy: boolean;
  codexNote: string;
  watchStatus: string;
  customCodexRoots: string[];
  extraDetectedCodexRoots: CodexRoot[];
  codexRootError: string | null;
  launchAtLogin: boolean;
}
