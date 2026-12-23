import { useCallback, useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import type {
  AppSnapshot,
  DisplayMode,
  Provider,
  SheetKind,
  UsageSample,
  WindowKind,
} from "../types";

export const isTauriEnv = (): boolean =>
  typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

function createFallbackSnapshot(): AppSnapshot {
  const now = Date.now() / 1000;
  return {
    now,
    synced: true,
    busy: false,
    demo: true,
    mode: "full",
    provider: "codex",
    runs: [
      {
        id: "1",
        provider: "codex",
        title: "重构 Windows 悬浮横条胶囊窗口层",
        project: "AgentPulse",
        status: "running",
        detail: "正在修改文件",
        started: now - 195,
        updated: now - 1,
        model: "GPT-5",
        folder: "C:\\Users\\dev\\AgentPulse",
        inferred: false,
        summary: "",
        client: "Orca",
        contextUsage: { usedTokens: 112400, maxTokens: 258400, estimatedLimit: false, recentlyCompacted: false },
      },
      {
        id: "2",
        provider: "codex",
        title: "为支付回调补充单元测试",
        project: "studio-api",
        status: "waiting",
        detail: "等待你审批命令",
        started: now - 310,
        updated: now - 4,
        model: "GPT-5",
        folder: "C:\\Users\\dev\\studio-api",
        inferred: false,
        summary: "是否允许执行 pnpm test --filter windows-capsule？",
        client: "",
        contextUsage: { usedTokens: 204200, maxTokens: 258400, estimatedLimit: false, recentlyCompacted: false },
      },
      {
        id: "4",
        provider: "antigravity",
        title: "整理深色模式配色方案",
        project: "design-kit",
        status: "completed",
        detail: "本轮任务已完成",
        started: now - 920,
        updated: now - 110,
        model: "Gemini Pro",
        folder: "C:\\Users\\dev\\design-kit",
        inferred: false,
        summary: "统一了 6 组表面层级与边框透明度，对比度均已满足 AA 标准。",
        client: "",
        contextUsage: { usedTokens: 390000, maxTokens: 512000, estimatedLimit: true, recentlyCompacted: false },
      },
    ],
    unread: [`4@${Math.floor(now - 110)}`],
    dismissedWaiting: [],
    manual: [],
    notes: { codex: "示例数据", antigravity: "示例数据" },
    forecasts: {
      codex: {
        fiveHour: {
          sample: { provider: "codex", kind: "fiveHour", date: now, used: 48, reset: now + 10080 },
          span: 7200,
          minimumSpan: 480,
          ratePerSecond: 20 / 3600,
          stale: false,
          untilReset: 10080,
          historical: false,
          basis: "direct",
          remaining: 52,
          untilEmpty: 9360,
          atRisk: true,
          reduction: 8,
        },
        weekly: {
          sample: { provider: "codex", kind: "weekly", date: now, used: 64, reset: now + 302400 },
          span: 259200,
          minimumSpan: 3600,
          ratePerSecond: 15 / 86400,
          stale: false,
          untilReset: 302400,
          historical: false,
          basis: "direct",
          remaining: 36,
          untilEmpty: 207360,
          atRisk: true,
          reduction: 32,
        },
        visibleWindows: ["fiveHour", "weekly"],
      },
      antigravity: {
        fiveHour: {
          sample: { provider: "antigravity", kind: "fiveHour", date: now, used: 28, reset: now + 10080 },
          span: 7200,
          minimumSpan: 480,
          ratePerSecond: 9 / 3600,
          stale: false,
          untilReset: 10080,
          historical: false,
          basis: "direct",
          remaining: 72,
          untilEmpty: 28800,
          atRisk: false,
          reduction: null,
        },
        weekly: {
          sample: { provider: "antigravity", kind: "weekly", date: now, used: 71, reset: now + 302400 },
          span: 259200,
          minimumSpan: 3600,
          ratePerSecond: 13 / 86400,
          stale: false,
          untilReset: 302400,
          historical: false,
          basis: "direct",
          remaining: 29,
          untilEmpty: 192738,
          atRisk: true,
          reduction: 37,
        },
        visibleWindows: ["fiveHour", "weekly"],
      },
    },
    runningCount: 1,
    waitingCount: 1,
    pendingCount: 2,
    hasRisks: true,
    toast: null,
    alerts: true,
    capsuleEnabled: true,
    pinned: true,
    compactReminderEnabled: true,
    compactThreshold: 70,
    agyEnabled: true,
    agyBusy: false,
    agyNote: "已通过 agy 同步额度",
    agyGroups: ["Gemini"],
    codexBusy: false,
    codexNote: "已同步当前账号额度",
    watchStatus: "实时监听 Codex + Orca + Antigravity（30 秒兜底）",
    customCodexRoots: [],
    extraDetectedCodexRoots: [],
    codexRootError: null,
    launchAtLogin: false,
  };
}

export function usePulseState() {
  const [snapshot, setSnapshot] = useState<AppSnapshot>(() => createFallbackSnapshot());
  const [nowTick, setNowTick] = useState<number>(() => Date.now() / 1000);
  const [sheet, setSheet] = useState<SheetKind>(null);
  const [lastCompactedRunId, setLastCompactedRunId] = useState<string | null>(null);
  const [copyHudCommand, setCopyHudCommand] = useState<string | null>(null);

  useEffect(() => {
    const timer = window.setInterval(() => setNowTick(Date.now() / 1000), 1000);
    return () => window.clearInterval(timer);
  }, []);

  useEffect(() => {
    if (!isTauriEnv()) return;
    let active = true;

    invoke<AppSnapshot>("get_snapshot")
      .then((s) => {
        if (active) setSnapshot(s);
      })
      .catch(() => {});

    const unlistenState = listen<AppSnapshot>("pulse://state", (event) => {
      if (active) setSnapshot(event.payload);
    });
    const unlistenSheet = listen<string>("pulse://open-sheet", (event) => {
      if (!active) return;
      if (event.payload === "settings" || event.payload === "entry" || event.payload === "explanation") {
        setSheet(event.payload);
      }
    });
    const unlistenHud = listen<string>("pulse://copy-hud", (event) => {
      if (!active) return;
      setCopyHudCommand(event.payload);
      window.setTimeout(() => setCopyHudCommand(null), 2400);
    });

    return () => {
      active = false;
      unlistenState.then((fn) => fn());
      unlistenSheet.then((fn) => fn());
      unlistenHud.then((fn) => fn());
    };
  }, []);

  const refresh = useCallback(async (forceUsage = true) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("refresh_now", { forceUsage });
    setSnapshot(s);
  }, []);

  const setMode = useCallback(async (mode: DisplayMode, openSheet?: SheetKind) => {
    if (!isTauriEnv()) {
      setSnapshot((prev) => ({ ...prev, mode }));
      if (openSheet) setSheet(openSheet);
      return;
    }
    await invoke("set_display_mode", { mode, openSheet: openSheet ?? null });
  }, []);

  const setCapsuleViewState = useCallback(async (viewState: "collapsed" | "toast" | "drawer") => {
    if (!isTauriEnv()) return;
    await invoke("set_capsule_view_state", { viewState });
  }, []);

  const snapCapsuleTopCenter = useCallback(async () => {
    if (!isTauriEnv()) return;
    await invoke("snap_capsule_top_center");
  }, []);

  const saveCapsulePosition = useCallback(async () => {
    if (!isTauriEnv()) return;
    await invoke("save_capsule_position");
  }, []);

  const setProvider = useCallback(async (provider: Provider) => {
    if (!isTauriEnv()) {
      setSnapshot((prev) => ({ ...prev, provider }));
      return;
    }
    const s = await invoke<AppSnapshot>("set_provider", { provider });
    setSnapshot(s);
  }, []);

  const toggleDemo = useCallback(async () => {
    if (!isTauriEnv()) {
      setSnapshot((prev) => ({ ...prev, demo: !prev.demo }));
      return;
    }
    const s = await invoke<AppSnapshot>("toggle_demo");
    setSnapshot(s);
  }, []);

  const finishDemoRun = useCallback(async (id: string) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("finish_demo_run", { id });
    setSnapshot(s);
  }, []);

  const triggerDemoWaiting = useCallback(async () => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("trigger_demo_waiting");
    setSnapshot(s);
  }, []);

  const acknowledge = useCallback(async (ids: string[]) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("acknowledge_runs", { ids });
    setSnapshot(s);
  }, []);

  const dismissWaiting = useCallback(async (ids: string[]) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("dismiss_waiting_runs", { ids });
    setSnapshot(s);
  }, []);

  const dismissToast = useCallback(async () => {
    if (!isTauriEnv()) {
      setSnapshot((prev) => ({ ...prev, toast: null }));
      return;
    }
    const s = await invoke<AppSnapshot>("dismiss_toast");
    setSnapshot(s);
  }, []);

  const openSession = useCallback(async (id: string) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("open_session", { id });
    setSnapshot(s);
  }, []);

  const openFolder = useCallback(async (folder: string) => {
    if (!isTauriEnv()) return;
    await invoke("open_folder", { folder });
  }, []);

  const triggerCompaction = useCallback(async (id: string) => {
    setLastCompactedRunId(id);
    setCopyHudCommand("/compact");
    window.setTimeout(() => {
      setLastCompactedRunId((prev) => (prev === id ? null : prev));
      setCopyHudCommand(null);
    }, 2400);
    if (!isTauriEnv()) {
      try {
        await navigator.clipboard.writeText("/compact");
      } catch {}
      return;
    }
    const s = await invoke<AppSnapshot>("trigger_compaction", { id });
    setSnapshot(s);
  }, []);

  const updateSettings = useCallback(
    async (patch: {
      alerts?: boolean;
      capsuleEnabled?: boolean;
      pinned?: boolean;
      compactReminderEnabled?: boolean;
      compactThreshold?: number;
      agyEnabled?: boolean;
    }) => {
      if (!isTauriEnv()) {
        setSnapshot((prev) => ({ ...prev, ...patch }));
        return;
      }
      const s = await invoke<AppSnapshot>("update_settings", { patch });
      setSnapshot(s);
    },
    []
  );

  const setLaunchAtLogin = useCallback(async (enabled: boolean) => {
    if (!isTauriEnv()) {
      setSnapshot((prev) => ({ ...prev, launchAtLogin: enabled }));
      return;
    }
    const s = await invoke<AppSnapshot>("set_launch_at_login", { enabled });
    setSnapshot(s);
  }, []);

  const recordManual = useCallback(async (sample: UsageSample) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("record_manual_sample", { sample });
    setSnapshot(s);
  }, []);

  const removeManual = useCallback(
    async (date: number, provider: Provider, kind: WindowKind) => {
      if (!isTauriEnv()) return;
      const s = await invoke<AppSnapshot>("remove_manual_sample", { date, provider, kind });
      setSnapshot(s);
    },
    []
  );

  const pickAndAddCodexRoot = useCallback(async () => {
    if (!isTauriEnv()) return;
    const selected = await openDialog({
      directory: true,
      multiple: false,
      title: "选择包含 sessions 文件夹的 Codex 数据目录（支持 Orca / WSL 路径）",
    });
    if (typeof selected === "string" && selected.length > 0) {
      const s = await invoke<AppSnapshot>("add_custom_codex_root", { path: selected });
      setSnapshot(s);
    }
  }, []);

  const removeCustomCodexRoot = useCallback(async (path: string) => {
    if (!isTauriEnv()) return;
    const s = await invoke<AppSnapshot>("remove_custom_codex_root", { path });
    setSnapshot(s);
  }, []);

  return {
    snapshot,
    nowTick,
    sheet,
    setSheet,
    lastCompactedRunId,
    copyHudCommand,
    refresh,
    setMode,
    setCapsuleViewState,
    snapCapsuleTopCenter,
    saveCapsulePosition,
    setProvider,
    toggleDemo,
    finishDemoRun,
    triggerDemoWaiting,
    acknowledge,
    dismissWaiting,
    dismissToast,
    openSession,
    openFolder,
    triggerCompaction,
    updateSettings,
    setLaunchAtLogin,
    recordManual,
    removeManual,
    pickAndAddCodexRoot,
    removeCustomCodexRoot,
  };
}

export type PulseController = ReturnType<typeof usePulseState>;
