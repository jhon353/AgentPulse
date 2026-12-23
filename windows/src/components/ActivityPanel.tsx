import React, { useMemo, useState } from "react";
import {
  ArrowUpRight,
  Check,
  ChevronDown,
  FolderOpen,
  Hand,
  Moon,
  Search,
  X,
} from "lucide-react";
import type { PulseController } from "../hooks/usePulseState";
import type { AgentRun, Provider } from "../types";
import {
  contextPercent,
  displaySource,
  formatAgo,
  formatElapsed,
  formatStamp,
  formatTokens,
  isRunUnread,
  isRunWaiting,
  needsCompaction,
  openActionTitle,
  providerName,
  providerTint,
} from "../utils/format";
import { ContextCompactBadge } from "./ContextCompactBadge";
import { ToolGlyph, Wave } from "./Icons";

type SectionKey = "waiting" | "running" | "pendingReview" | "completed" | "stopped" | "unknown";

const SECTIONS: { key: SectionKey; label: string; color: string }[] = [
  { key: "waiting", label: "待确认", color: "#C77926" },
  { key: "running", label: "进行中", color: "#3978EC" },
  { key: "pendingReview", label: "完成待处理", color: "#219D75" },
  { key: "completed", label: "已完成", color: "#717B90" },
  { key: "stopped", label: "已中断", color: "#D36462" },
  { key: "unknown", label: "状态未知", color: "#717B90" },
];

export const ActivityPanel: React.FC<{
  ctrl: PulseController;
  filter: Provider | null;
}> = ({ ctrl, filter }) => {
  const { snapshot, nowTick } = ctrl;
  const [search, setSearch] = useState("");
  const [showSearch, setShowSearch] = useState(false);
  const [expandedId, setExpandedId] = useState<string | null>(null);
  const [folded, setFolded] = useState<Set<SectionKey>>(
    () => new Set(["completed", "stopped", "unknown"])
  );
  const [limit, setLimit] = useState(8);

  const matches = useMemo(() => {
    const q = search.trim().toLowerCase();
    return snapshot.runs.filter((run) => {
      if (filter !== null && run.provider !== filter) return false;
      if (!q) return true;
      const hay = [run.title, run.project, providerName(run.provider), run.client, run.model]
        .join(" ")
        .toLowerCase();
      return hay.includes(q);
    });
  }, [snapshot.runs, filter, search]);

  const groupItems = (key: SectionKey): AgentRun[] => {
    switch (key) {
      case "waiting":
        return matches.filter((r) => isRunWaiting(r, snapshot));
      case "running":
        return matches.filter((r) => r.status === "running");
      case "pendingReview":
        return matches.filter((r) => isRunUnread(r, snapshot));
      case "completed":
        return matches.filter((r) => r.status === "completed" && !isRunUnread(r, snapshot));
      case "stopped":
        return matches.filter((r) => r.status === "stopped");
      case "unknown":
        return matches.filter(
          (r) =>
            r.status === "unknown" || (r.status === "waiting" && !isRunWaiting(r, snapshot))
        );
    }
  };

  const toggleFold = (key: SectionKey) => {
    setFolded((prev) => {
      const next = new Set(prev);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  };

  return (
    <div className="flex-1 min-w-0 flex flex-col h-full">
      {/* Header */}
      <div className="flex items-center gap-2.5 h-9 px-5 mb-2 shrink-0">
        <h2 className="text-[22px] font-bold text-ink tracking-tight">任务动态</h2>
        <div className="flex-1" />
        {showSearch ? (
          <input
            autoFocus
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Escape") {
                setSearch("");
                setShowSearch(false);
              }
            }}
            placeholder="搜索任务、项目或模型"
            className="w-48 h-[30px] px-3.5 rounded-full bg-white border border-shadow-ink/10 text-[12.5px] text-ink outline-none focus:border-ocean/50"
          />
        ) : (
          <span className="text-[12px] text-quiet font-medium">近 7 天</span>
        )}
        <button
          type="button"
          onClick={() => {
            setShowSearch((prev) => !prev);
            setSearch("");
          }}
          title={showSearch ? "关闭搜索" : "搜索任务"}
          className="w-7 h-7 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90 transition-colors"
        >
          {showSearch ? <X className="w-3.5 h-3.5" /> : <Search className="w-3.5 h-3.5" />}
        </button>
      </div>

      {/* Scrollable Sections */}
      <div className="flex-1 overflow-y-auto no-scrollbar px-5 pb-7 space-y-5">
        {!snapshot.synced && !snapshot.demo ? (
          <div className="ap-surface rounded-[18px] h-48 flex flex-col items-center justify-center gap-2 mt-4">
            <div className="text-[15px] font-semibold text-ink">正在读取本地会话</div>
            <div className="text-[12.5px] text-quiet">首次读取需要一点时间</div>
          </div>
        ) : matches.length === 0 ? (
          <div className="ap-surface rounded-[18px] h-48 flex flex-col items-center justify-center gap-2 mt-4">
            <div className="text-[15px] font-semibold text-ink">
              {search ? "没有匹配的任务" : "近 7 天没有会话"}
            </div>
            <div className="text-[12.5px] text-quiet">
              {search ? "试试其他项目或模型名称" : "可在设置中检查工具连接，或切换演示模式体验"}
            </div>
          </div>
        ) : (
          SECTIONS.map((sec) => {
            const list = groupItems(sec.key);
            if (list.length === 0 && !(sec.key === "running" && !search)) return null;
            const collapsed = folded.has(sec.key) && !search;
            const visibleCount = sec.key === "completed" ? limit : Math.max(limit, 15);
            return (
              <div key={sec.key} className="space-y-2.5">
                <div className="flex items-center justify-between px-0.5">
                  <button
                    type="button"
                    disabled={!!search || list.length === 0}
                    onClick={() => toggleFold(sec.key)}
                    className="inline-flex items-center gap-2 text-left disabled:cursor-default"
                  >
                    <span
                      className="w-2 h-2 rounded-full"
                      style={{
                        backgroundColor: sec.color,
                        boxShadow: `0 1px 4px ${sec.color}70`,
                      }}
                    />
                    <span className="text-[14px] font-semibold text-ink">{sec.label}</span>
                    <span
                      className="px-2 h-[19px] inline-flex items-center rounded-full text-[11.5px] font-bold tabular-nums"
                      style={{ backgroundColor: `${sec.color}1C`, color: sec.color }}
                    >
                      {list.length}
                    </span>
                    <ChevronDown
                      className={`w-3.5 h-3.5 text-tertiary-ink transition-transform ${
                        collapsed ? "-rotate-90" : ""
                      }`}
                    />
                  </button>

                  {sec.key === "waiting" && list.length > 0 && (
                    <button
                      type="button"
                      onClick={() => ctrl.dismissWaiting(list.map((r) => r.id))}
                      className="text-[12px] font-medium text-apricot hover:underline"
                    >
                      全部忽略
                    </button>
                  )}
                  {sec.key === "pendingReview" && list.length > 0 && (
                    <button
                      type="button"
                      onClick={() => ctrl.acknowledge(list.map((r) => r.id))}
                      className="text-[12px] font-medium text-jade hover:underline"
                    >
                      全部已处理
                    </button>
                  )}
                </div>

                {!collapsed && (
                  <div className="space-y-2.5">
                    {list.length === 0 ? (
                      <div className="h-14 px-4 rounded-2xl bg-white/55 flex items-center gap-2.5 text-quiet text-[13px] font-medium">
                        <Moon className="w-4 h-4" />
                        <span>当前没有任务在执行</span>
                      </div>
                    ) : (
                      <>
                        {list.slice(0, visibleCount).map((run) => (
                          <TaskCard
                            key={run.id}
                            ctrl={ctrl}
                            run={run}
                            nowTick={nowTick}
                            expanded={expandedId === run.id}
                            onToggle={() =>
                              setExpandedId((prev) => (prev === run.id ? null : run.id))
                            }
                          />
                        ))}
                        {list.length > visibleCount && (
                          <button
                            type="button"
                            onClick={() => setLimit(visibleCount + 12)}
                            className="w-full py-1.5 text-[12px] font-medium text-ocean hover:underline"
                          >
                            再显示 {Math.min(12, list.length - visibleCount)} 条
                          </button>
                        )}
                      </>
                    )}
                  </div>
                )}
              </div>
            );
          })
        )}
      </div>
    </div>
  );
};

const TaskCard: React.FC<{
  ctrl: PulseController;
  run: AgentRun;
  nowTick: number;
  expanded: boolean;
  onToggle: () => void;
}> = ({ ctrl, run, nowTick, expanded, onToggle }) => {
  const { snapshot } = ctrl;
  const running = run.status === "running";
  const waiting = isRunWaiting(run, snapshot);
  const unread = isRunUnread(run, snapshot);
  const showCompact = needsCompaction(run, snapshot);
  const tint = providerTint(run.provider);

  const borderColor = waiting
    ? "rgba(199, 121, 38, 0.50)"
    : unread
    ? "rgba(33, 157, 117, 0.42)"
    : expanded
    ? `${tint}4D`
    : "rgba(255,255,255,0.98)";

  return (
    <div
      className={`rounded-[17px] transition-all duration-200 hover:-translate-y-[1px] ${
        expanded ? "ap-surface-lift" : "ap-surface"
      }`}
      style={{ borderColor }}
    >
      <div
        onClick={onToggle}
        className={`cursor-pointer px-4 flex items-center gap-3.5 ${
          running ? "py-4" : "py-3"
        }`}
      >
        <div
          className="w-[42px] h-[42px] rounded-[13px] flex items-center justify-center shrink-0"
          style={{
            background: waiting
              ? "linear-gradient(180deg, rgba(199,121,38,0.18), rgba(199,121,38,0.06))"
              : `linear-gradient(180deg, ${tint}22, ${tint}0D)`,
          }}
        >
          <ToolGlyph provider={run.provider} size={24} />
        </div>

        <div className="min-w-0 flex-1 space-y-1">
          <div className="flex items-center gap-1.5">
            {waiting && <Hand className="w-3 h-3 text-apricot shrink-0" />}
            {!waiting && unread && <span className="w-1.5 h-1.5 rounded-full bg-jade shrink-0" />}
            <span
              className={`text-[14.5px] font-semibold text-ink ${
                expanded ? "line-clamp-3" : "truncate"
              }`}
            >
              {run.title}
            </span>
          </div>

          <div className="flex items-center gap-1.5 text-[11.5px] text-quiet truncate">
            <span className="font-medium shrink-0">{displaySource(run)}</span>
            {run.project && run.project !== providerName(run.provider) && (
              <>
                <span>·</span>
                <span className="truncate">{run.project}</span>
              </>
            )}
            {running && run.detail && (
              <>
                <span>·</span>
                <span className="text-ocean shrink-0">{run.detail}</span>
              </>
            )}
            {waiting && (
              <>
                <span>·</span>
                <span className="text-apricot shrink-0">{run.detail}</span>
              </>
            )}
          </div>

          {(unread || waiting) && run.summary && (
            <p
              className={`text-[12px] leading-snug ${
                expanded ? "line-clamp-4" : "line-clamp-2"
              } ${waiting ? "text-apricot" : "text-ink/75"}`}
            >
              {run.summary}
            </p>
          )}
        </div>

        {/* Right Action Area */}
        <div className="shrink-0 flex flex-col items-end gap-1.5" onClick={(e) => e.stopPropagation()}>
          {running ? (
            <div className="flex items-center gap-1.5">
              <span className="inline-flex items-center gap-1.5 px-2.5 h-7 rounded-full bg-ocean/10 text-ocean text-[12.5px] font-semibold tabular-nums">
                <Wave compact />
                {formatElapsed(run.started, nowTick)}
              </span>
              <button
                type="button"
                onClick={() => ctrl.openSession(run.id)}
                title={openActionTitle(run)}
                className="w-[26px] h-[26px] rounded-full bg-[#EFF2F8] hover:bg-[#E4E9F4] flex items-center justify-center text-quiet hover:text-ink"
              >
                <ArrowUpRight className="w-3.5 h-3.5" />
              </button>
            </div>
          ) : waiting ? (
            <div className="flex items-center gap-1.5">
              <span className="text-[12px] text-quiet">{formatAgo(run.updated, nowTick)}</span>
              <button
                type="button"
                onClick={() => ctrl.openSession(run.id)}
                className="inline-flex items-center gap-1 px-2.5 h-[25px] rounded-full bg-apricot text-white text-[11.5px] font-semibold hover:opacity-90"
              >
                <span>去处理</span>
                <ArrowUpRight className="w-3 h-3" />
              </button>
              <button
                type="button"
                onClick={() => ctrl.dismissWaiting([run.id])}
                title="已处理，忽略此待确认提示"
                className="w-[25px] h-[25px] rounded-full bg-apricot/15 text-apricot flex items-center justify-center hover:bg-apricot/25"
              >
                <Check className="w-3 h-3" />
              </button>
            </div>
          ) : unread ? (
            <div className="flex flex-col items-end gap-1.5">
              <div className="flex items-center gap-1.5">
                <span className="text-[12px] text-quiet">{formatAgo(run.updated, nowTick)}</span>
                <button
                  type="button"
                  onClick={() => ctrl.openSession(run.id)}
                  className="inline-flex items-center gap-1 px-2.5 h-[25px] rounded-full bg-jade text-white text-[11.5px] font-semibold hover:opacity-90"
                >
                  <span>前往</span>
                  <ArrowUpRight className="w-3 h-3" />
                </button>
                <button
                  type="button"
                  onClick={() => ctrl.acknowledge([run.id])}
                  title="仅标记已处理"
                  className="w-[25px] h-[25px] rounded-full bg-jade/15 text-jade flex items-center justify-center hover:bg-jade/25"
                >
                  <Check className="w-3 h-3" />
                </button>
              </div>
              {showCompact && (
                <ContextCompactBadge
                  run={run}
                  threshold={snapshot.compactThreshold}
                  copied={ctrl.lastCompactedRunId === run.id}
                  onClick={() => ctrl.triggerCompaction(run.id)}
                />
              )}
            </div>
          ) : (
            <div className="flex flex-col items-end gap-1.5">
              <div className="flex items-center gap-1.5">
                <span className="text-[12px] text-quiet">{formatAgo(run.updated, nowTick)}</span>
                <button
                  type="button"
                  onClick={() => ctrl.openSession(run.id)}
                  title={openActionTitle(run)}
                  className="w-[26px] h-[26px] rounded-full bg-[#EFF2F8] hover:bg-[#E4E9F4] flex items-center justify-center text-quiet hover:text-ink"
                >
                  <ArrowUpRight className="w-3.5 h-3.5" />
                </button>
              </div>
              {showCompact && (
                <ContextCompactBadge
                  run={run}
                  threshold={snapshot.compactThreshold}
                  copied={ctrl.lastCompactedRunId === run.id}
                  onClick={() => ctrl.triggerCompaction(run.id)}
                />
              )}
            </div>
          )}
        </div>
      </div>

      {/* Expanded Details */}
      {expanded && (
        <div className="px-4 pb-4 pt-2 border-t border-shadow-ink/8 text-[12px] text-quiet space-y-2">
          <div className="font-medium text-ocean">
            {run.detail}
            {run.inferred ? "（根据日志推断）" : ""}
          </div>
          {run.summary && !unread && !waiting && (
            <p className="text-ink/85 leading-relaxed">{run.summary}</p>
          )}
          <div className="flex flex-wrap gap-x-5 gap-y-1 text-[11.5px]">
            {run.model && <span>模型：{run.model}</span>}
            {run.contextUsage && run.contextUsage.maxTokens > 0 && (
              <span>
                上下文：
                {run.contextUsage.recentlyCompacted
                  ? "刚刚完成上下文压缩"
                  : `${contextPercent(run)}%（${formatTokens(
                      run.contextUsage.usedTokens
                    )} / ${formatTokens(run.contextUsage.maxTokens)}${
                      run.contextUsage.estimatedLimit ? "，按模型估算" : ""
                    }）`}
              </span>
            )}
            <span>开始：{formatStamp(run.started)}</span>
            <span>最近活动：{formatStamp(run.updated)}</span>
          </div>

          <div className="flex flex-wrap items-center gap-3 pt-1">
            <button
              type="button"
              onClick={() => ctrl.openSession(run.id)}
              className="inline-flex items-center gap-1 text-ocean font-medium hover:underline"
            >
              <ArrowUpRight className="w-3.5 h-3.5" />
              <span>{openActionTitle(run)}</span>
            </button>
            {run.folder && (
              <button
                type="button"
                onClick={() => ctrl.openFolder(run.folder!)}
                className="inline-flex items-center gap-1 text-ocean font-medium hover:underline max-w-[300px] truncate"
                title={run.folder}
              >
                <FolderOpen className="w-3.5 h-3.5 shrink-0" />
                <span className="truncate">{run.folder}</span>
              </button>
            )}
            {running && snapshot.demo && (
              <button
                type="button"
                onClick={() => ctrl.finishDemoRun(run.id)}
                className="px-2.5 py-1 rounded-lg bg-ocean text-white text-[11.5px] font-semibold"
              >
                模拟完成任务
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
};
