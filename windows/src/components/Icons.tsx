import React from "react";
import type { Provider } from "../types";

export const PulseMark: React.FC<{ size?: number; className?: string }> = ({
  size = 24,
  className = "",
}) => {
  const id = React.useId();
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 100 100"
      className={`shrink-0 ${className}`}
      aria-hidden="true"
    >
      <defs>
        <linearGradient id={`petal-${id}`} x1="0%" y1="0%" x2="0%" y2="100%">
          <stop offset="0%" stopColor="#ffffff" stopOpacity="0.92" />
          <stop offset="32%" stopColor="#57D7CE" stopOpacity="0.72" />
          <stop offset="72%" stopColor="#407DFC" stopOpacity="0.94" />
          <stop offset="100%" stopColor="#8662EF" stopOpacity="1" />
        </linearGradient>
      </defs>
      {[0, 1, 2, 3, 4].map((i) => (
        <g key={i} transform={`rotate(${i * 72 + 20} 50 50)`}>
          <rect
            x="27"
            y="6"
            width="46"
            height="68"
            rx="23"
            fill={`url(#petal-${id})`}
            stroke="rgba(255,255,255,0.55)"
            strokeWidth="1.4"
          />
        </g>
      ))}
      <circle cx="50" cy="50" r="14" fill="#ffffff" />
    </svg>
  );
};

export const ToolGlyph: React.FC<{ provider: Provider; size?: number }> = ({
  provider,
  size = 20,
}) => {
  const id = React.useId();
  if (provider === "codex") {
    return (
      <svg width={size} height={size} viewBox="0 0 32 32" className="shrink-0" aria-hidden="true">
        <defs>
          <linearGradient id={`cx-${id}`} x1="30%" y1="12%" x2="50%" y2="92%">
            <stop offset="0%" stopColor="#63C2FF" />
            <stop offset="100%" stopColor="#2564E9" />
          </linearGradient>
        </defs>
        <path
          d="M10 28 C-2 28 -3 13 6 10 C10 0 25 1 27 12 C35 15 33 28 23 28 Z"
          fill={`url(#cx-${id})`}
        />
        <path
          d="M9.5 13 L14 17.5 L9.5 22 M17 22 L22.5 22"
          fill="none"
          stroke="#ffffff"
          strokeWidth="2.3"
          strokeLinecap="round"
          strokeLinejoin="round"
        />
      </svg>
    );
  }
  return (
    <svg width={size} height={size} viewBox="0 0 32 32" className="shrink-0" aria-hidden="true">
      <defs>
        <linearGradient id={`ag-${id}`} x1="0%" y1="70%" x2="100%" y2="35%">
          <stop offset="0%" stopColor="#F5A520" />
          <stop offset="25%" stopColor="#E9456B" />
          <stop offset="52%" stopColor="#8A54EA" />
          <stop offset="78%" stopColor="#3484F2" />
          <stop offset="100%" stopColor="#3DCBA7" />
        </linearGradient>
      </defs>
      <path
        d="M3 25.6 C10.8 20.5 9.8 6.1 15.8 6.1 C22.3 6.1 20.1 20.1 29 25.6"
        fill="none"
        stroke={`url(#ag-${id})`}
        strokeWidth="5.4"
        strokeLinecap="round"
      />
    </svg>
  );
};

export const Wave: React.FC<{ compact?: boolean; color?: string }> = ({
  compact = false,
  color = "#3978EC",
}) => {
  const barW = compact ? 1.8 : 2.1;
  const maxH = compact ? 10 : 14;
  const delays = [0, 0.18, 0.36, 0.54];
  return (
    <span
      className="inline-flex items-center shrink-0"
      style={{ gap: compact ? 1.5 : 2, height: maxH }}
      aria-hidden="true"
    >
      {delays.map((delay, i) => (
        <span
          key={i}
          className="ap-wave-bar rounded-full"
          style={{
            width: barW,
            height: maxH,
            backgroundColor: color,
            animationDelay: `${delay}s`,
          }}
        />
      ))}
    </span>
  );
};
