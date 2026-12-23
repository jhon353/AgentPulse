import React, { useState } from "react";
import {
  ArrowUpRight,
  Check,
  ChevronUp,
  Hand,
  Info,
  Maximize2,
  Pin,
  PlusCircle,
  RefreshCw,
  SlidersHorizontal,
} from "lucide-react";
import type { PulseController } from "../hooks/usePulseState";
import type { Provider } from "../types";
import {
  displaySource,
  formatAgo,
  formatElapsed,
  formatPrediction,
  formatReset,
  getForecast,
  isRunUnread,
  isRunWaiting,
  needsCompaction,
  PROVIDERS,
  providerName,
  visibleWindows,
} from "../utils/format";
import { BreathGauge } from "./BreathGauge";
import { ContextCompactBadge } from "./ContextCompactBadge";
import { PulseMark, ToolGlyph, Wave } from "./Icons";
import { SlidePicker } from "./SlidePicker";

export const WidgetView: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot, nowTick } = ctrl;
  const [filter, setFilter] = useState<Provider | null>(null);

  const records = snapshot.runs.filter((r) => filter === null || r.provider === filter);
  const waitingRuns = records.filter((r) => isRunWaiting(r, snapshot));
  const runningRuns = records.filter((r) => r.status === "running");
  const unreadRuns = records.filter((r) => isRunUnread(r, snapshot));
  const recentDone = records
    .filter((r) => r.status === "completed" && !isRunUnread(r, snapshot))
    .slice(0, 6);

  const windows = visibleWindows(snapshot, snapshot.provider);

  return (
    <div className="w-full h-screen flex flex-col ap-bg text-ink overflow-hidden">
      {/* Header */}
      <div className="h-[44px] px-3.5 bg-white/45 border-b border-shadow-ink/10 flex items-center gap-2 shrink-0">
        <PulseMark size={20} />
        <span className="text-[13.5px] font-bold">Agent Pulse</span>
        <div className="flex-1" />
        <div className="flex items-center gap-1">
          <button
            type="button"
            onClick={() => ctrl.refresh(true)}
            title="刷新任务和额度 (Ctrl+R)"
            className="w-6 h-6 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <RefreshCw className={`w-3.5 h-3.5 ${snapshot.busy ? "animate-spin" : ""}`} />
          </button>
          <button
            type="button"
            onClick={() => ctrl.updateSettings({ pinned: !snapshot.pinned })}
            title={snapshot.pinned ? "取消窗口置顶" : "窗口置顶"}
            className={`w-6 h-6 rounded-full flex items-center justify-center transition-colors ${
              snapshot.pinned
                ? "bg-white text-ocean"
                : "text-quiet hover:text-ink hover:bg-white/90"
            }`}
          >
            <Pin className="w-3.5 h-3.5" />
          </button>
          <button
            type="button"
            onClick={() => ctrl.setSheet("settings")}
            title="连接与提醒设置 (Ctrl+,)"
            className="w-6 h-6 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <SlidersHorizontal className="w-3.5 h-3.5" />
          </button>
          <button
            type="button"
            onClick={() => ctrl.setMode("full")}
            title="展开完整双栏面板 (Ctrl+3)"
            className="w-6 h-6 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <Maximize2 className="w-3.5 h-3.5" />
          </button>
          <button
            type="button"
            onClick={() => ctrl.setMode("capsule")}
            title="收起为悬浮横条胶囊 (Ctrl+1)"
            className="w-6 h-6 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <ChevronUp className="w-3.5 h-3.5" />
          </button>
        </div>
      </div>

      {/* Filter Bar */}
      <div className="px-3 pt-2.5 pb-1.5 flex items-center justify-between gap-2 shrink-0">
        <SlidePicker
          compact
          items={[
            { value: null as Provider | null, label: "全部" },
            { value: "codex" as Provider, label: "Codex" },
            { value: "antigravity" as Provider, label: "Antigravity" },
          ]}
          selected={filter}
          onChange={(v) => {
            setFilter(v);
            if (v) ctrl.setProvider(v);
          }}
        />

        {waitingRuns.length > 0 ? (
          <span className="inline-flex items-center gap-1 px-2 h-[22px] rounded-full bg-apricot/15 text-apricot text-[10.5px] font-semibold">
            <Hand className="w-3 h-3" />
            {waitingRuns.length} 项待确认
          </span>
        ) : unreadRuns.length > 0 ? (
          <button
            type="button"
            onClick={() => ctrl.acknowledge(unreadRuns.map((r) => r.id))}
            className="inline-flex items-center gap-1 px-2 h-[22px] rounded-full bg-jade/12 text-jade text-[10.5px] font-semibold"
          >
            <span className="w-1.5 h-1.5 rounded-full bg-jade" />
            {unreadRuns.length} 待处理 · 已读
          </button>
        ) : (
          <span className="text-[11px] font-medium text-quiet">
            {runningRuns.length > 0 ? `${runningRuns.length} 项进行中` : "近 7 天"}
          </span>
        )}
      </div>

      {/* Task Feed */}
      <div className="flex-1 overflow-y-auto no-scrollbar px-3 py-1.5 space-y-2">
        {[...waitingRuns, ...runningRuns, ...unreadRuns, ...recentDone].length === 0 ? (
          <div className="ap-surface rounded-2xl py-8 text-center text-[12px] text-quiet">
            近 7 天暂无本地会话
          </div>
        ) : (
          [...waitingRuns, ...runningRuns, ...unreadRuns, ...recentDone].map((run) => {
            const waiting = isRunWaiting(run, snapshot);
            const unread = isRunUnread(run, snapshot);
            const running = run.status === "running";
            const showCompact = needsCompaction(run, snapshot);
            return (
              <div
                key={run.id}
                className="ap-surface rounded-[14px] px-2.5 py-2 flex items-center gap-2.5"
                style={{
                  borderColor: waiting
                    ? "rgba(199,121,38,0.48)"
                    : unread
                    ? "rgba(33,157,117,0.40)"
                    : undefined,
                }}
              >
                <ToolGlyph provider={run.provider} size={18} />
                <div className="min-w-0 flex-1">
                  <div className="text-[12.5px] font-semibold text-ink truncate">{run.title}</div>
                  <div className="text-[10.5px] text-quiet truncate">
                    {displaySource(run)}
                    {running || waiting ? ` · ${run.detail}` : ""}
                  </div>
                </div>
                <div className="flex flex-col items-end gap-1 shrink-0">
                  {running ? (
                    <span className="inline-flex items-center gap-1 px-2 h-5 rounded-full bg-ocean/10 text-ocean text-[10.5px] font-semibold tabular-nums">
                      <Wave compact />
                      {formatElapsed(run.started, nowTick)}
                    </span>
                  ) : waiting ? (
                    <div className="flex items-center gap-1">
                      <button
                        type="button"
                        onClick={() => ctrl.openSession(run.id)}
                        className="px-2 h-[22px] rounded-full bg-apricot text-white text-[10.5px] font-semibold"
                      >
                        去处理
                      </button>
                      <button
                        type="button"
                        onClick={() => ctrl.dismissWaiting([run.id])}
                        className="w-[22px] h-[22px] rounded-full bg-apricot/15 text-apricot flex items-center justify-center"
                      >
                        <Check className="w-3 h-3" />
                      </button>
                    </div>
                  ) : unread ? (
                    <div className="flex items-center gap-1">
                      <button
                        type="button"
                        onClick={() => ctrl.openSession(run.id)}
                        className="px-2 h-[22px] rounded-full bg-jade text-white text-[10.5px] font-semibold"
                      >
                        前往
                      </button>
                      <button
                        type="button"
                        onClick={() => ctrl.acknowledge([run.id])}
                        className="w-[22px] h-[22px] rounded-full bg-jade/12 text-jade flex items-center justify-center"
                      >
                        <Check className="w-3 h-3" />
                      </button>
                    </div>
                  ) : (
                    <button
                      type="button"
                      onClick={() => ctrl.openSession(run.id)}
                      className="inline-flex items-center gap-1 text-[10.5px] text-quiet hover:text-ink"
                    >
                      <span>{formatAgo(run.updated, nowTick)}</span>
                      <ArrowUpRight className="w-3 h-3" />
                    </button>
                  )}
                  {showCompact && (
                    <ContextCompactBadge
                      run={run}
                      threshold={snapshot.compactThreshold}
                      copied={ctrl.lastCompactedRunId === run.id}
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

      {/* Compact Quota Card */}
      <div className="px-3 py-2.5 border-t border-shadow-ink/8 shrink-0">
        <div className="ap-surface rounded-[18px] p-3 space-y-2.5">
          <div className="flex items-center justify-between">
            <div className="inline-flex items-center p-0.5 rounded-full bg-[#E8ECF4]/80">
              {PROVIDERS.map((p) => {
                const active = snapshot.provider === p;
                return (
                  <button
                    key={p}
                    type="button"
                    onClick={() => ctrl.setProvider(p)}
                    className={`inline-flex items-center gap-1 px-2.5 h-6 rounded-full text-[11px] font-semibold transition-colors ${
                      active ? "bg-white text-ink shadow-sm" : "text-quiet hover:text-ink"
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
              onClick={() => ctrl.setSheet("explanation")}
              className="inline-flex items-center gap-1 text-[10.5px] text-tertiary-ink hover:text-ink"
            >
              <span>按速率预计</span>
              <Info className="w-3 h-3" />
            </button>
          </div>

          <div className={`grid gap-2 ${windows.length > 1 ? "grid-cols-2" : "grid-cols-1"}`}>
            {windows.map((kind) => {
              const f = getForecast(snapshot, snapshot.provider, kind);
              return (
                <button
                  key={kind}
                  type="button"
                  onClick={() => ctrl.setSheet("explanation")}
                  className="flex items-center gap-2 text-left"
                >
                  <BreathGauge
                    kind={kind}
                    remaining={f.remaining}
                    stale={f.stale}
                    compact
                    size={42}
                  />
                  <div className="min-w-0">
                    <div className="text-[10.5px] font-semibold text-quiet">
                      {kind === "fiveHour" ? "5 小时" : "每周"}
                    </div>
                    <div
                      className={`text-[11px] font-semibold truncate ${
                        f.atRisk || f.remaining === 0
                          ? "text-apricot"
                          : f.untilEmpty !== null && !f.stale
                          ? "text-jade"
                          : "text-ink"
                      }`}
                    >
                      {formatPrediction(f, true)}
                    </div>
                    <div className="text-[10px] text-tertiary-ink truncate">
                      {formatReset(f, true)}
                    </div>
                  </div>
                </button>
              );
            })}
          </div>
        </div>
      </div>

      {/* Footer */}
      <div className="h-[30px] px-3 bg-white/50 border-t border-shadow-ink/8 flex items-center justify-between text-[11px] shrink-0">
        <button
          type="button"
          onClick={() => ctrl.toggleDemo()}
          className="inline-flex items-center gap-1.5 font-medium"
        >
          <span
            className="w-1.5 h-1.5 rounded-full"
            style={{ backgroundColor: snapshot.demo ? "#C77926" : "#219D75" }}
          />
          <span className={snapshot.demo ? "text-apricot" : "text-quiet"}>
            {snapshot.demo ? "演示中 · 退出" : snapshot.synced ? "本机实时" : "同步中…"}
          </span>
        </button>

        {!snapshot.demo ? (
          <button
            type="button"
            onClick={() => ctrl.setSheet("entry")}
            className="inline-flex items-center gap-1 text-ocean font-medium hover:underline"
          >
            <PlusCircle className="w-3 h-3" />
            <span>记录额度</span>
          </button>
        ) : (
          <span className="text-tertiary-ink text-[10.5px]">支持快捷键 Ctrl+1/2/3</span>
        )}
      </div>
    </div>
  );
};
