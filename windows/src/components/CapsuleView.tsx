import React, { useEffect, useRef, useState } from "react";
import { getCurrentWindow } from "@tauri-apps/api/window";
import {
  AlignHorizontalJustifyCenter,
  ArrowUpRight,
  Check,
  ChevronDown,
  Hand,
  LayoutGrid,
  Maximize2,
  RefreshCw,
  SlidersHorizontal,
  Sparkles,
  X,
} from "lucide-react";
import type { PulseController } from "../hooks/usePulseState";
import { isTauriEnv } from "../hooks/usePulseState";
import type { AgentRun, Provider } from "../types";
import {
  displaySource,
  formatAgo,
  formatElapsed,
  formatPercent,
  formatPrediction,
  formatReset,
  getForecast,
  isRunUnread,
  isRunWaiting,
  needsCompaction,
  primaryQuota,
  PROVIDERS,
  providerName,
  visibleWindows,
} from "../utils/format";
import { BreathGauge } from "./BreathGauge";
import { ContextCompactBadge } from "./ContextCompactBadge";
import { CopyToastHud } from "./CopyToastHud";
import { PulseMark, ToolGlyph, Wave } from "./Icons";

export const CapsuleView: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot, nowTick } = ctrl;
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [filter, setFilter] = useState<Provider | null>(null);
  const dragStartRef = useRef<{ x: number; y: number } | null>(null);
  const didDragRef = useRef(false);
  const hoveringRef = useRef(false);
  const suppressHoverUntilLeaveRef = useRef(false);
  const openTimerRef = useRef<number | null>(null);
  const closeTimerRef = useRef<number | null>(null);
  const toastTimerRef = useRef<number | null>(null);

  const hasToast = !drawerOpen && snapshot.toast !== null;
  const viewState: "collapsed" | "toast" | "drawer" = drawerOpen
    ? "drawer"
    : hasToast
    ? "toast"
    : "collapsed";

  const clearHoverTimers = () => {
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
      openTimerRef.current = null;
    }
    if (closeTimerRef.current !== null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
  };

  const clearToastTimer = () => {
    if (toastTimerRef.current !== null) {
      window.clearTimeout(toastTimerRef.current);
      toastTimerRef.current = null;
    }
  };

  const scheduleToastDismiss = (delayMs: number) => {
    clearToastTimer();
    toastTimerRef.current = window.setTimeout(() => {
      toastTimerRef.current = null;
      if (!hoveringRef.current) {
        ctrl.dismissToast();
      }
    }, delayMs);
  };

  useEffect(() => {
    ctrl.setCapsuleViewState(viewState);
  }, [viewState, ctrl.setCapsuleViewState]);

  // Mac-style auto-dismiss for both completed (5.5s) and waiting (8s) toasts, pausing on hover
  useEffect(() => {
    clearToastTimer();
    if (!snapshot.toast || drawerOpen) return;
    if (!hoveringRef.current) {
      scheduleToastDismiss(snapshot.toast.kind === "waiting" ? 8000 : 5500);
    }
    return clearToastTimer;
  }, [snapshot.toast, drawerOpen]);

  useEffect(() => {
    return () => {
      clearHoverTimers();
      clearToastTimer();
    };
  }, []);

  const handleContainerMouseEnter = () => {
    hoveringRef.current = true;
    if (closeTimerRef.current !== null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
    if (snapshot.toast) {
      clearToastTimer();
    }
  };

  const handlePillMouseEnter = () => {
    handleContainerMouseEnter();
    if (drawerOpen || suppressHoverUntilLeaveRef.current || dragStartRef.current) return;
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
    }
    openTimerRef.current = window.setTimeout(() => {
      openTimerRef.current = null;
      if (hoveringRef.current && !dragStartRef.current && !suppressHoverUntilLeaveRef.current) {
        setDrawerOpen(true);
      }
    }, 140);
  };

  const handlePillMouseLeave = () => {
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
      openTimerRef.current = null;
    }
  };

  const handleContainerMouseLeave = () => {
    hoveringRef.current = false;
    suppressHoverUntilLeaveRef.current = false;
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
      openTimerRef.current = null;
    }
    if (snapshot.toast && !drawerOpen) {
      scheduleToastDismiss(1500);
      return;
    }
    if (!drawerOpen) return;
    if (closeTimerRef.current !== null) {
      window.clearTimeout(closeTimerRef.current);
    }
    closeTimerRef.current = window.setTimeout(() => {
      closeTimerRef.current = null;
      if (!hoveringRef.current) {
        setDrawerOpen(false);
      }
    }, 280);
  };

  const hasAttention = snapshot.pendingCount > 0 || snapshot.hasRisks;
  const attentionBorder =
    snapshot.waitingCount > 0 || snapshot.hasRisks
      ? "rgba(245, 168, 75, 0.65)"
      : snapshot.pendingCount > 0
      ? "rgba(55, 211, 155, 0.58)"
      : "rgba(255, 255, 255, 0.14)";

  const handleCapsuleMouseDown = (e: React.MouseEvent) => {
    if (e.button !== 0) return;
    clearHoverTimers();
    dragStartRef.current = { x: e.screenX, y: e.screenY };
    didDragRef.current = false;
  };

  const handleCapsuleMouseMove = async (e: React.MouseEvent) => {
    const start = dragStartRef.current;
    if (!start || didDragRef.current) return;
    if (Math.abs(e.screenX - start.x) > 4 || Math.abs(e.screenY - start.y) > 4) {
      didDragRef.current = true;
      dragStartRef.current = null;
      clearHoverTimers();
      if (isTauriEnv()) {
        try {
          await getCurrentWindow().startDragging();
          await ctrl.saveCapsulePosition();
        } catch {}
      }
    }
  };

  const handleCapsuleClick = () => {
    dragStartRef.current = null;
    if (didDragRef.current) {
      didDragRef.current = false;
      return;
    }
    clearHoverTimers();
    if (drawerOpen) {
      suppressHoverUntilLeaveRef.current = true;
      setDrawerOpen(false);
    } else {
      setDrawerOpen(true);
    }
  };

  const filteredRuns = snapshot.runs.filter((r) => filter === null || r.provider === filter);
  const waitingRuns = filteredRuns.filter((r) => isRunWaiting(r, snapshot));
  const runningRuns = filteredRuns.filter((r) => r.status === "running");
  const pendingReviewRuns = filteredRuns.filter((r) => isRunUnread(r, snapshot));
  const recentCompletedRuns = filteredRuns
    .filter((r) => r.status === "completed" && !isRunUnread(r, snapshot))
    .slice(0, 4);

  const displayedRuns: AgentRun[] = [
    ...waitingRuns,
    ...runningRuns,
    ...pendingReviewRuns,
    ...(waitingRuns.length + runningRuns.length + pendingReviewRuns.length < 4
      ? recentCompletedRuns
      : []),
  ].slice(0, 8);

  const selectedWindows = visibleWindows(snapshot, snapshot.provider);

  return (
    <div className="w-full h-full flex flex-col items-center pt-[12px] px-[14px] bg-transparent">
      <CopyToastHud command={ctrl.copyHudCommand} />

      <div
        onMouseEnter={handleContainerMouseEnter}
        onMouseLeave={handleContainerMouseLeave}
        className="flex flex-col items-center"
      >
        {/* Main Horizontal Floating Capsule Bar */}
        <div
          onMouseEnter={handlePillMouseEnter}
          onMouseLeave={handlePillMouseLeave}
          onMouseDown={handleCapsuleMouseDown}
          onMouseMove={handleCapsuleMouseMove}
          onClick={handleCapsuleClick}
          onDoubleClick={() => {
            clearHoverTimers();
            suppressHoverUntilLeaveRef.current = true;
            setDrawerOpen(false);
            ctrl.setMode("full");
          }}
          title="悬停自动展开 · 拖拽自由移动 · 双击打开完整面板"
          className="ap-capsule-shell cursor-pointer w-[356px] h-[42px] px-2.5 rounded-full bg-[#111521]/95 backdrop-blur-xl flex items-center gap-2 text-white transition-all duration-200 hover:bg-[#161B2B]/98"
          style={{
            border: `1.2px solid ${attentionBorder}`,
          }}
        >
        {/* Brand mark */}
        <div className="relative flex items-center justify-center shrink-0">
          <PulseMark size={22} />
          {snapshot.demo && (
            <span className="absolute -bottom-0.5 -right-0.5 w-2 h-2 rounded-full bg-[#F5A84B] ring-1 ring-[#111521]" />
          )}
        </div>

        {/* Running count pill */}
        <span
          className={`inline-flex items-center gap-1.5 px-2 h-6 rounded-full text-[11px] font-semibold tabular-nums shrink-0 ${
            snapshot.runningCount > 0
              ? "bg-[#3978EC]/22 text-[#7AB1FF]"
              : "bg-white/8 text-white/55"
          }`}
        >
          {snapshot.runningCount > 0 ? (
            <Wave compact color="#6CA8FF" />
          ) : (
            <span className="w-1.5 h-1.5 rounded-full bg-white/40" />
          )}
          <span>执行</span>
          <span>{snapshot.runningCount}</span>
        </span>

        {/* Pending / waiting count pill */}
        <span
          className={`inline-flex items-center gap-1 px-2 h-6 rounded-full text-[11px] font-semibold tabular-nums shrink-0 ${
            snapshot.waitingCount > 0
              ? "bg-[#F5A84B]/22 text-[#F8BE6D]"
              : snapshot.pendingCount > 0
              ? "bg-[#37D39B]/20 text-[#5BE3B0]"
              : "bg-white/6 text-white/40"
          }`}
        >
          {snapshot.waitingCount > 0 ? (
            <Hand className="w-3 h-3" />
          ) : (
            <Check className="w-3 h-3" />
          )}
          <span>待处理</span>
          <span>{snapshot.pendingCount}</span>
        </span>

        <span className="w-px h-4 bg-white/12 shrink-0" />

        {/* Dual provider quota chips */}
        <div className="flex items-center gap-2 shrink-0">
          {PROVIDERS.map((p) => {
            const q = primaryQuota(snapshot, p);
            return (
              <span
                key={p}
                className="inline-flex items-center gap-1 text-[11.5px] font-semibold tabular-nums"
                title={`${providerName(p)} 剩余 ${formatPercent(q.remaining)}`}
              >
                <ToolGlyph provider={p} size={13} />
                <span
                  className={
                    q.atRisk
                      ? "text-[#F8BE6D]"
                      : q.stale || q.remaining === null
                      ? "text-white/40"
                      : "text-white/92"
                  }
                >
                  {formatPercent(q.remaining)}
                </span>
              </span>
            );
          })}
        </div>

        <ChevronDown
          className={`ml-auto w-3.5 h-3.5 text-white/50 transition-transform duration-200 shrink-0 ${
            drawerOpen ? "rotate-180 text-white" : ""
          }`}
        />
      </div>

      {/* Slide-down Waiting / Completed Toast Card (Mac-style pop-out notification) */}
      {hasToast && snapshot.toast && (
        <div className="pt-2">
          <div
            className="ap-capsule-drawer ap-drop-in w-[412px] rounded-2xl bg-[#131826]/96 backdrop-blur-xl px-3.5 py-3 text-white"
            style={{
              border: `1.2px solid ${
                snapshot.toast.kind === "waiting"
                  ? "rgba(245, 168, 75, 0.58)"
                  : "rgba(55, 211, 155, 0.50)"
              }`,
            }}
          >
            <div className="flex items-start gap-2.5">
              <div className="mt-0.5 p-1.5 rounded-xl bg-white/8 shrink-0">
                <ToolGlyph provider={snapshot.toast.run.provider} size={18} />
              </div>
              <div className="min-w-0 flex-1">
                <div className="flex items-center gap-1.5 text-[11px] font-semibold">
                  <span
                    className="w-1.5 h-1.5 rounded-full shrink-0"
                    style={{
                      backgroundColor:
                        snapshot.toast.kind === "waiting" ? "#F5A84B" : "#37D39B",
                    }}
                  />
                  <span
                    style={{
                      color: snapshot.toast.kind === "waiting" ? "#F8BE6D" : "#5BE3B0",
                    }}
                  >
                    {displaySource(snapshot.toast.run)} ·{" "}
                    {snapshot.toast.kind === "waiting" ? snapshot.toast.run.detail : "任务已完成"}
                  </span>
                  <button
                    type="button"
                    onClick={() => ctrl.dismissToast()}
                    className="ml-auto text-white/40 hover:text-white/80 p-0.5"
                    title="收起提示"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                </div>
                <div className="text-[13px] font-semibold text-white truncate mt-0.5">
                  {snapshot.toast.run.title}
                </div>
                {snapshot.toast.run.summary && (
                  <div className="text-[11.5px] text-white/65 line-clamp-2 mt-0.5">
                    {snapshot.toast.run.summary}
                  </div>
                )}
                <div className="mt-2.5 flex items-center justify-end gap-2">
                  {snapshot.toast.kind === "completed" &&
                    needsCompaction(snapshot.toast.run, snapshot) && (
                      <div className="mr-auto">
                        <ContextCompactBadge
                          run={snapshot.toast.run}
                          threshold={snapshot.compactThreshold}
                          copied={ctrl.lastCompactedRunId === snapshot.toast.run.id}
                          dark
                          compact
                          onClick={() => {
                            const id = snapshot.toast!.run.id;
                            ctrl.dismissToast();
                            ctrl.triggerCompaction(id);
                          }}
                        />
                      </div>
                    )}
                  {snapshot.toast.kind === "waiting" ? (
                    <>
                      <button
                        type="button"
                        onClick={() => ctrl.dismissWaiting([snapshot.toast!.run.id])}
                        className="px-2.5 h-6 rounded-full bg-white/10 hover:bg-white/16 text-[11px] text-white/75"
                      >
                        ✓ 忽略
                      </button>
                      <button
                        type="button"
                        onClick={() => {
                          const id = snapshot.toast!.run.id;
                          ctrl.dismissToast();
                          ctrl.openSession(id);
                        }}
                        className="inline-flex items-center gap-1 px-3 h-6 rounded-full bg-[#E59234] hover:bg-[#EE9D42] text-[11px] font-semibold text-[#0F131E]"
                      >
                        <span>去处理</span>
                        <ArrowUpRight className="w-3 h-3" />
                      </button>
                    </>
                  ) : (
                    <>
                      <button
                        type="button"
                        onClick={() => ctrl.acknowledge([snapshot.toast!.run.id])}
                        className="px-2.5 h-6 rounded-full bg-white/10 hover:bg-white/16 text-[11px] text-white/75"
                      >
                        ✓ 已知晓
                      </button>
                      <button
                        type="button"
                        onClick={() => {
                          const id = snapshot.toast!.run.id;
                          ctrl.dismissToast();
                          ctrl.openSession(id);
                        }}
                        className="inline-flex items-center gap-1 px-3 h-6 rounded-full bg-[#2CB987] hover:bg-[#36C995] text-[11px] font-semibold text-[#0B1612]"
                      >
                        <span>前往查看</span>
                        <ArrowUpRight className="w-3 h-3" />
                      </button>
                    </>
                  )}
                </div>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* Slide-down Interactive Quick Drawer */}
      {drawerOpen && (
        <div className="pt-2">
          <div className="ap-capsule-drawer ap-drop-in w-[398px] rounded-2xl bg-[#111624]/96 backdrop-blur-2xl border border-white/12 text-white overflow-hidden flex flex-col max-h-[488px]">
          {/* Drawer Toolbar */}
          <div className="flex items-center justify-between px-3.5 py-2.5 border-b border-white/8">
            <div className="inline-flex items-center gap-1 bg-white/8 p-0.5 rounded-full text-[11px]">
              {[
                { val: null as Provider | null, label: "全部" },
                { val: "codex" as Provider, label: "Codex" },
                { val: "antigravity" as Provider, label: "Antigravity" },
              ].map((tab) => {
                const active = filter === tab.val;
                return (
                  <button
                    key={tab.label}
                    type="button"
                    onClick={() => {
                      setFilter(tab.val);
                      if (tab.val) ctrl.setProvider(tab.val);
                    }}
                    className={`px-2.5 h-6 rounded-full transition-colors ${
                      active
                        ? "bg-white/18 text-white font-semibold"
                        : "text-white/55 hover:text-white/85"
                    }`}
                  >
                    {tab.label}
                  </button>
                );
              })}
            </div>

            <div className="flex items-center gap-1">
              <button
                type="button"
                onClick={() => ctrl.refresh(true)}
                title="立即刷新"
                className="p-1.5 rounded-full text-white/60 hover:text-white hover:bg-white/10"
              >
                <RefreshCw className={`w-3.5 h-3.5 ${snapshot.busy ? "animate-spin" : ""}`} />
              </button>
              <button
                type="button"
                onClick={() => ctrl.snapCapsuleTopCenter()}
                title="吸顶居中"
                className="p-1.5 rounded-full text-white/60 hover:text-white hover:bg-white/10"
              >
                <AlignHorizontalJustifyCenter className="w-3.5 h-3.5" />
              </button>
              <button
                type="button"
                onClick={() => {
                  setDrawerOpen(false);
                  ctrl.setMode("widget");
                }}
                title="打开独立桌面小组件 (Ctrl+2)"
                className="p-1.5 rounded-full text-white/60 hover:text-white hover:bg-white/10"
              >
                <LayoutGrid className="w-3.5 h-3.5" />
              </button>
              <button
                type="button"
                onClick={() => {
                  setDrawerOpen(false);
                  ctrl.setMode("full");
                }}
                title="展开完整双栏面板 (Ctrl+3)"
                className="p-1.5 rounded-full text-white/60 hover:text-white hover:bg-white/10"
              >
                <Maximize2 className="w-3.5 h-3.5" />
              </button>
              <button
                type="button"
                onClick={() => {
                  setDrawerOpen(false);
                  ctrl.setMode("full", "settings");
                }}
                title="连接与提醒设置"
                className="p-1.5 rounded-full text-white/60 hover:text-white hover:bg-white/10"
              >
                <SlidersHorizontal className="w-3.5 h-3.5" />
              </button>
            </div>
          </div>

          {/* Live Task List */}
          <div className="flex-1 overflow-y-auto no-scrollbar px-3 py-2.5 space-y-2">
            {displayedRuns.length === 0 ? (
              <div className="py-8 text-center text-white/45 text-[12px]">
                近 7 天没有正在进行或待处理的任务
              </div>
            ) : (
              displayedRuns.map((run) => {
                const waiting = isRunWaiting(run, snapshot);
                const unread = isRunUnread(run, snapshot);
                const running = run.status === "running";
                const showCompact = needsCompaction(run, snapshot);
                return (
                  <div
                    key={run.id}
                    className="rounded-xl px-2.5 py-2 bg-white/[0.06] hover:bg-white/[0.09] transition-colors flex items-center gap-2.5"
                    style={{
                      border: waiting
                        ? "1px solid rgba(245,168,75,0.45)"
                        : unread
                        ? "1px solid rgba(55,211,155,0.35)"
                        : "1px solid rgba(255,255,255,0.06)",
                    }}
                  >
                    <div className="w-7 h-7 rounded-lg bg-white/8 flex items-center justify-center shrink-0">
                      <ToolGlyph provider={run.provider} size={16} />
                    </div>
                    <div className="min-w-0 flex-1">
                      <div className="text-[12px] font-semibold text-white truncate">
                        {run.title}
                      </div>
                      <div className="text-[10.5px] text-white/55 truncate flex items-center gap-1">
                        <span>{displaySource(run)}</span>
                        {run.project && run.project !== providerName(run.provider) && (
                          <>
                            <span>·</span>
                            <span className="truncate">{run.project}</span>
                          </>
                        )}
                        {(running || waiting) && (
                          <>
                            <span>·</span>
                            <span className={waiting ? "text-[#F8BE6D]" : "text-[#7AB1FF]"}>
                              {run.detail}
                            </span>
                          </>
                        )}
                      </div>
                      {(waiting || unread) && run.summary && (
                        <div
                          className={`text-[10.5px] truncate mt-0.5 ${
                            waiting ? "text-[#F8BE6D]/90" : "text-white/65"
                          }`}
                        >
                          {run.summary}
                        </div>
                      )}
                    </div>

                    <div className="flex flex-col items-end gap-1 shrink-0">
                      {running ? (
                        <div className="flex items-center gap-1">
                          <span className="inline-flex items-center gap-1 px-2 h-5 rounded-full bg-[#3978EC]/20 text-[#7AB1FF] text-[10.5px] font-semibold tabular-nums">
                            <Wave compact color="#7AB1FF" />
                            {formatElapsed(run.started, nowTick)}
                          </span>
                          <button
                            type="button"
                            onClick={() => ctrl.openSession(run.id)}
                            className="w-5 h-5 rounded-full bg-white/10 hover:bg-white/20 flex items-center justify-center"
                            title="前往会话"
                          >
                            <ArrowUpRight className="w-3 h-3" />
                          </button>
                        </div>
                      ) : waiting ? (
                        <div className="flex items-center gap-1">
                          <button
                            type="button"
                            onClick={() => ctrl.openSession(run.id)}
                            className="px-2 h-5 rounded-full bg-[#E59234] text-[#0F131E] text-[10px] font-bold"
                          >
                            去处理
                          </button>
                          <button
                            type="button"
                            onClick={() => ctrl.dismissWaiting([run.id])}
                            className="w-5 h-5 rounded-full bg-[#F5A84B]/20 text-[#F8BE6D] flex items-center justify-center"
                            title="忽略"
                          >
                            <Check className="w-3 h-3" />
                          </button>
                        </div>
                      ) : unread ? (
                        <div className="flex items-center gap-1">
                          <button
                            type="button"
                            onClick={() => ctrl.openSession(run.id)}
                            className="px-2 h-5 rounded-full bg-[#2CB987] text-[#081611] text-[10px] font-bold"
                          >
                            前往
                          </button>
                          <button
                            type="button"
                            onClick={() => ctrl.acknowledge([run.id])}
                            className="w-5 h-5 rounded-full bg-[#37D39B]/20 text-[#5BE3B0] flex items-center justify-center"
                            title="标为已处理"
                          >
                            <Check className="w-3 h-3" />
                          </button>
                        </div>
                      ) : (
                        <div className="flex items-center gap-1.5">
                          <span className="text-[10.5px] text-white/45">
                            {formatAgo(run.updated, nowTick)}
                          </span>
                          <button
                            type="button"
                            onClick={() => ctrl.openSession(run.id)}
                            className="w-5 h-5 rounded-full bg-white/10 hover:bg-white/20 flex items-center justify-center text-white/75 hover:text-white"
                            title="前往会话"
                          >
                            <ArrowUpRight className="w-3 h-3" />
                          </button>
                        </div>
                      )}

                      {showCompact && (
                        <ContextCompactBadge
                          run={run}
                          threshold={snapshot.compactThreshold}
                          copied={ctrl.lastCompactedRunId === run.id}
                          dark
                          compact
                          onClick={() => ctrl.triggerCompaction(run.id)}
                        />
                      )}
                    </div>
                  </div>
                );
              })
            )}
          </div>

          {/* Quota Summary Strip inside Drawer */}
          <div className="px-3 py-2.5 border-t border-white/8 bg-white/[0.03]">
            <div className="flex items-center justify-between mb-2">
              <div className="inline-flex items-center gap-1">
                {PROVIDERS.map((p) => {
                  const active = snapshot.provider === p;
                  return (
                    <button
                      key={p}
                      type="button"
                      onClick={() => ctrl.setProvider(p)}
                      className={`inline-flex items-center gap-1.5 px-2.5 h-6 rounded-full text-[11px] font-semibold transition-colors ${
                        active ? "bg-white/16 text-white" : "text-white/50 hover:text-white/80"
                      }`}
                    >
                      <ToolGlyph provider={p} size={12} />
                      <span>{providerName(p)}</span>
                    </button>
                  );
                })}
              </div>
              <button
                type="button"
                onClick={() => {
                  setDrawerOpen(false);
                  ctrl.setMode("full", "explanation");
                }}
                className="text-[10.5px] text-white/45 hover:text-white/80"
              >
                预测依据 →
              </button>
            </div>

            <div className="grid grid-cols-2 gap-2">
              {selectedWindows.map((kind) => {
                const f = getForecast(snapshot, snapshot.provider, kind);
                return (
                  <div
                    key={kind}
                    className="flex items-center gap-2 rounded-xl bg-white/[0.05] px-2.5 py-2"
                  >
                    <BreathGauge
                      kind={kind}
                      remaining={f.remaining}
                      stale={f.stale}
                      compact
                      dark
                      size={40}
                    />
                    <div className="min-w-0">
                      <div className="text-[10.5px] text-white/55 font-medium">
                        {kind === "fiveHour" ? "5 小时" : "每周"}
                      </div>
                      <div
                        className={`text-[11px] font-semibold truncate ${
                          f.atRisk || f.remaining === 0
                            ? "text-[#F8BE6D]"
                            : f.untilEmpty !== null && !f.stale
                            ? "text-[#5BE3B0]"
                            : "text-white/90"
                        }`}
                      >
                        {formatPrediction(f, true)}
                      </div>
                      <div className="text-[10px] text-white/40 truncate">
                        {formatReset(f, true)}
                      </div>
                    </div>
                  </div>
                );
              })}
            </div>
          </div>

          {/* Drawer Footer */}
          <div className="px-3.5 py-2 border-t border-white/8 flex items-center justify-between text-[11px] text-white/55">
            <button
              type="button"
              onClick={() => ctrl.toggleDemo()}
              className="inline-flex items-center gap-1.5 hover:text-white"
            >
              <span
                className="w-1.5 h-1.5 rounded-full"
                style={{ backgroundColor: snapshot.demo ? "#F5A84B" : "#37D39B" }}
              />
              <span>{snapshot.demo ? "演示中 · 点击退出" : "本机实时"}</span>
            </button>
            <div className="flex items-center gap-3">
              <button
                type="button"
                onClick={() => {
                  clearHoverTimers();
                  hoveringRef.current = false;
                  suppressHoverUntilLeaveRef.current = true;
                  setDrawerOpen(false);
                  ctrl.triggerDemoWaiting();
                }}
                className="inline-flex items-center gap-1 text-[#F8BE6D] hover:text-white"
                title="体验待审批滑出提醒动效"
              >
                <Sparkles className="w-3 h-3" />
                <span>模拟审批弹窗</span>
              </button>
              <button
                type="button"
                onClick={() => {
                  clearHoverTimers();
                  suppressHoverUntilLeaveRef.current = true;
                  setDrawerOpen(false);
                }}
                className="text-white/60 hover:text-white"
              >
                收起
              </button>
            </div>
          </div>
        </div>
        </div>
      )}
      </div>
    </div>
  );
};
