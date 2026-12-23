import React from "react";
import type { AgentRun } from "../types";
import { contextPercent, formatTokens } from "../utils/format";

interface ContextCompactBadgeProps {
  run: AgentRun;
  threshold: number;
  copied: boolean;
  dark?: boolean;
  compact?: boolean;
  onClick: () => void;
}

export const ContextCompactBadge: React.FC<ContextCompactBadgeProps> = ({
  run,
  threshold,
  copied,
  dark = false,
  compact = false,
  onClick,
}) => {
  const usage = run.contextUsage;
  if (!usage || usage.maxTokens <= 0) return null;

  const pct = contextPercent(run);
  const ratio = Math.min(1, Math.max(0, usage.usedTokens / usage.maxTokens));
  const highPressure = pct >= 85;

  const accent = copied
    ? dark
      ? "#37D39B"
      : "#219D75"
    : highPressure
    ? dark
      ? "#F07B74"
      : "#D3544E"
    : dark
    ? "#F5A84B"
    : "#C77926";

  const ringSize = compact ? 11 : 12;
  const r = ringSize / 2 - 1.5;
  const c = 2 * Math.PI * r;
  const approx = usage.estimatedLimit ? "约 " : "";
  const tooltip = `当前上下文${approx}${formatTokens(usage.usedTokens)} / ${formatTokens(
    usage.maxTokens
  )}（${approx}${pct}%），已达 ${threshold}% 提醒阈值。点击复制 /compact 并切回会话。`;

  return (
    <div className="inline-flex items-center gap-1.5 shrink-0" title={tooltip}>
      <span className="inline-flex items-center gap-1" style={{ color: accent }}>
        <svg width={ringSize} height={ringSize} className="-rotate-90">
          <circle
            cx={ringSize / 2}
            cy={ringSize / 2}
            r={r}
            fill="none"
            stroke={dark ? "rgba(255,255,255,0.18)" : `${accent}35`}
            strokeWidth="1.8"
          />
          <circle
            cx={ringSize / 2}
            cy={ringSize / 2}
            r={r}
            fill="none"
            stroke={accent}
            strokeWidth="1.8"
            strokeLinecap="round"
            strokeDasharray={c}
            strokeDashoffset={c * (1 - ratio)}
          />
        </svg>
        <span className={`${compact ? "text-[10px]" : "text-[11px]"} font-semibold tabular-nums`}>
          {pct}%
        </span>
      </span>

      <button
        type="button"
        onClick={(e) => {
          e.stopPropagation();
          onClick();
        }}
        className={`rounded-full font-semibold transition-all active:scale-95 ${
          compact ? "px-2 h-5 text-[10px]" : "px-2.5 h-[22px] text-[11px]"
        }`}
        style={{
          backgroundColor: copied
            ? accent
            : dark
            ? highPressure
              ? "#2B191A"
              : "#2A2014"
            : highPressure
            ? "#FDF2F1"
            : "#FDF5EB",
          color: copied ? (dark ? "#0D1119" : "#FFFFFF") : dark ? "#FCE0B6" : accent,
          border: `1px solid ${copied ? accent : `${accent}66`}`,
        }}
      >
        {copied ? "已复制" : "压缩"}
      </button>
    </div>
  );
};
