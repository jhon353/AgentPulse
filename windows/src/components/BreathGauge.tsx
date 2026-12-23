import React from "react";
import type { WindowKind } from "../types";
import { formatPercent } from "../utils/format";

interface BreathGaugeProps {
  kind: WindowKind;
  remaining: number | null;
  stale: boolean;
  compact?: boolean;
  dark?: boolean;
  size?: number;
}

export const BreathGauge: React.FC<BreathGaugeProps> = ({
  kind,
  remaining,
  stale,
  compact = false,
  dark = false,
  size = compact ? 44 : 142,
}) => {
  const id = React.useId();
  const progress = remaining === null ? 0 : Math.min(1, Math.max(0, remaining / 100));
  const strokeWidth = compact ? 3.6 : 4.8;
  const inset = compact ? 3.5 : 6.5;
  const radius = size / 2 - inset;
  const circumference = 2 * Math.PI * radius;
  const dashOffset = circumference * (1 - progress);

  const colors =
    kind === "fiveHour"
      ? ["#58D4C3", "#5A93EF", "#7B72EC"]
      : ["#7EA8FC", "#9570EE", "#D390EC"];

  const coreBg = dark ? "#161922" : "#FFFFFF";
  const trackStroke = dark ? "rgba(255,255,255,0.10)" : "#EDF0F7";
  const shouldBreathe = remaining !== null && !stale;

  return (
    <div
      className="relative flex items-center justify-center shrink-0"
      style={{ width: size, height: size }}
    >
      {/* Soft backing disc */}
      <div
        className="absolute inset-0 rounded-full"
        style={{
          backgroundColor: coreBg,
          boxShadow: dark
            ? "0 4px 10px rgba(0,0,0,0.35)"
            : compact
            ? "0 3px 7px rgba(63,73,114,0.12), 0 1px 2px rgba(63,73,114,0.06)"
            : "0 8px 18px rgba(63,73,114,0.10), 0 2px 4px rgba(63,73,114,0.05)",
        }}
      />

      {/* Breathing 6-petal halo */}
      <svg
        width={size}
        height={size}
        viewBox="0 0 120 120"
        className={`absolute inset-0 pointer-events-none ${shouldBreathe ? "ap-breathe" : ""}`}
        style={{
          opacity: remaining === null ? 0.14 : compact ? (dark ? 0.28 : 0.34) : 0.42,
          animationDelay: kind === "weekly" ? "-0.8s" : "0s",
        }}
      >
        <defs>
          <linearGradient id={`p0-${id}`} x1="0%" y1="100%" x2="100%" y2="0%">
            <stop offset="0%" stopColor={colors[0]} />
            <stop offset="100%" stopColor={colors[1]} stopOpacity="0.08" />
          </linearGradient>
          <linearGradient id={`p1-${id}`} x1="0%" y1="100%" x2="100%" y2="0%">
            <stop offset="0%" stopColor={colors[1]} />
            <stop offset="100%" stopColor={colors[2]} stopOpacity="0.08" />
          </linearGradient>
          <linearGradient id={`p2-${id}`} x1="0%" y1="100%" x2="100%" y2="0%">
            <stop offset="0%" stopColor={colors[2]} />
            <stop offset="100%" stopColor={colors[0]} stopOpacity="0.08" />
          </linearGradient>
        </defs>
        {[0, 1, 2, 3, 4, 5].map((i) => (
          <g key={i} transform={`rotate(${i * 60} 60 60)`}>
            <circle cx="60" cy="49" r="31" fill={`url(#p${i % 3}-${id})`} />
          </g>
        ))}
      </svg>

      {/* Center radial mask */}
      <div
        className="absolute rounded-full pointer-events-none"
        style={{
          width: size * 0.72,
          height: size * 0.72,
          background: `radial-gradient(circle, ${coreBg} 45%, rgba(255,255,255,0) 100%)`,
          opacity: dark ? 0.92 : 0.96,
        }}
      />

      {/* Track + progress arc */}
      <svg
        width={size}
        height={size}
        className="absolute inset-0 -rotate-90 pointer-events-none"
      >
        <defs>
          <linearGradient id={`arc-${id}`} x1="0%" y1="0%" x2="100%" y2="100%">
            <stop offset="0%" stopColor={colors[0]} />
            <stop offset="50%" stopColor={colors[1]} />
            <stop offset="100%" stopColor={colors[2]} />
          </linearGradient>
        </defs>
        <circle
          cx={size / 2}
          cy={size / 2}
          r={radius}
          fill="none"
          stroke={trackStroke}
          strokeWidth={strokeWidth}
        />
        {remaining !== null && progress > 0.001 && (
          <circle
            cx={size / 2}
            cy={size / 2}
            r={radius}
            fill="none"
            stroke={`url(#arc-${id})`}
            strokeWidth={strokeWidth}
            strokeLinecap="round"
            strokeDasharray={circumference}
            strokeDashoffset={dashOffset}
            opacity={stale ? 0.45 : 1}
            style={{ transition: "stroke-dashoffset 600ms cubic-bezier(0.25, 0.9, 0.35, 1)" }}
          />
        )}
      </svg>

      {/* Center readout */}
      {compact ? (
        <span
          className="relative z-10 text-[12px] font-bold tabular-nums leading-none"
          style={{ color: stale ? "#717B90" : dark ? "#FFFFFF" : "#1F2535" }}
        >
          {formatPercent(remaining)}
        </span>
      ) : (
        <div className="relative z-10 flex flex-col items-center leading-tight">
          <span
            className="text-[26px] font-bold tabular-nums"
            style={{ color: dark ? "#FFFFFF" : "#1F2535" }}
          >
            {formatPercent(remaining)}
          </span>
          <span className="text-[11px] font-medium text-quiet">
            {stale ? "上次剩余" : "剩余"}
          </span>
        </div>
      )}
    </div>
  );
};
