import React, { useState } from "react";
import {
  AlertCircle,
  CheckCircle2,
  ChevronRight,
  Clock,
  Info,
  PlusCircle,
  TrendingUp,
  Zap,
} from "lucide-react";
import type { PulseController } from "../hooks/usePulseState";
import type { Provider, WindowKind } from "../types";
import {
  formatDuration,
  formatPercent,
  formatPrediction,
  formatReset,
  getForecast,
  PROVIDERS,
  providerName,
  providerTint,
  visibleWindows,
  windowTitle,
} from "../utils/format";
import { BreathGauge } from "./BreathGauge";
import { ToolGlyph } from "./Icons";
import { SlidePicker } from "./SlidePicker";

export const QuotaPanel: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot } = ctrl;
  const selection = snapshot.provider;
  const windows = visibleWindows(snapshot, selection);
  const [selectedPeriod, setSelectedPeriod] = useState<WindowKind>("fiveHour");
  const period: WindowKind = windows.includes(selectedPeriod) ? selectedPeriod : "weekly";

  const ranked: Provider[] = PROVIDERS.filter((p) =>
    visibleWindows(snapshot, p).includes(period)
  ).sort(
    (a, b) =>
      (getForecast(snapshot, b, period).remaining ?? -1) -
      (getForecast(snapshot, a, period).remaining ?? -1)
  );

  const suggestion = (() => {
    const pairs = windows.map((k) => ({ kind: k, data: getForecast(snapshot, selection, k) }));
    const liveRisk = pairs
      .filter((p) => p.data.atRisk && !p.data.historical)
      .sort((a, b) => (b.data.reduction ?? 100) - (a.data.reduction ?? 100))[0];
    if (liveRisk) {
      const label = liveRisk.kind === "weekly" ? "周额度" : "5 小时额度";
      if (liveRisk.data.untilEmpty !== null && liveRisk.data.untilEmpty > 0) {
        const early = Math.max(0, liveRisk.data.untilReset - liveRisk.data.untilEmpty);
        if (early >= 60) {
          return {
            tint: "#C77926",
            icon: "bolt",
            text: `${label}当前消耗偏快，预计比重置早 ${formatDuration(
              early
            )} 用完，可换轻量模型或放慢节奏。`,
          };
        }
        return {
          tint: "#C77926",
          icon: "bolt",
          text: `${label}当前消耗偏快，可能在重置前用完，可换轻量模型或放慢节奏。`,
        };
      }
      return { tint: "#C77926", icon: "bolt", text: `${label}已用完，可切换模型或等待重置。` };
    }
    if (pairs.every((p) => !p.data.sample)) {
      if (selection === "codex" && snapshot.codexBusy) {
        return { tint: "#3978EC", icon: "trend", text: snapshot.codexNote };
      }
      if (selection === "antigravity" && snapshot.agyBusy) {
        return { tint: "#3978EC", icon: "trend", text: "正在通过 agy 读取剩余额度…" };
      }
      return {
        tint: "#3978EC",
        icon: "plus",
        text: "暂无有效额度记录。可连接数据源，或手动填写剩余比例和重置时间。",
      };
    }
    if (pairs.some((p) => p.data.stale)) {
      return {
        tint: "#717B90",
        icon: "clock",
        text: "部分记录较早，仅显示上次余额。获取新采样后会继续预测。",
      };
    }
    const hist = pairs.find((p) => p.data.historical)?.data;
    if (hist) {
      return {
        tint: hist.atRisk ? "#C77926" : "#3978EC",
        icon: "clock",
        text: hist.atRisk
          ? "参考以往的使用速度，周额度可能提前用完。可减少用量或切换模型。"
          : "本周样本较少，暂时参考历史或周期均速估算。本周实测满 1 小时后改用近期速度。",
      };
    }
    if (pairs.every((p) => p.data.untilEmpty !== null)) {
      return {
        tint: "#219D75",
        icon: "ok",
        text:
          pairs.length === 1
            ? "按近期使用速度，周额度预计能用到重置。"
            : "按近期使用速度，两项额度预计都能用到重置。",
      };
    }
    return {
      tint: "#3978EC",
      icon: "trend",
      text: "还在积累用量记录。点击这里查看采样时间与预测依据。",
    };
  })();

  return (
    <div className="space-y-5">
      {/* Header */}
      <div className="flex items-center gap-2 h-9">
        <h2 className="text-[22px] font-bold text-ink tracking-tight">额度预测</h2>
        <button
          type="button"
          onClick={() => ctrl.setSheet("explanation")}
          title="查看用量、采样时间与预测方法"
          className="w-7 h-7 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
        >
          <Info className="w-4 h-4" />
        </button>
        <div className="flex-1" />
        <div className="inline-flex items-center gap-1 p-1 rounded-full ap-surface">
          {PROVIDERS.map((p) => {
            const active = p === selection;
            return (
              <button
                key={p}
                type="button"
                onClick={() => ctrl.setProvider(p)}
                className={`inline-flex items-center gap-1.5 px-2.5 h-6 rounded-full text-[12px] font-semibold transition-colors ${
                  active ? "bg-ocean/12 text-ink" : "text-quiet hover:text-ink"
                }`}
              >
                <ToolGlyph provider={p} size={14} />
                <span>{providerName(p)}</span>
              </button>
            );
          })}
        </div>
      </div>

      {/* Main Gauge Card */}
      <div className="ap-surface rounded-[24px] p-5 space-y-4">
        <div className={`grid gap-4 ${windows.length > 1 ? "grid-cols-2" : "grid-cols-1"}`}>
          {windows.map((kind) => {
            const forecast = getForecast(snapshot, selection, kind);
            return (
              <div key={kind} className="flex flex-col items-center text-center">
                <div className="text-[13px] font-semibold text-ink mb-3">
                  {kind === "fiveHour" ? "5 小时额度" : "每周额度"}
                </div>
                <BreathGauge
                  kind={kind}
                  remaining={forecast.remaining}
                  stale={forecast.stale}
                  size={138}
                />
                <div className="mt-3 text-[14.5px] font-semibold text-ink truncate max-w-full">
                  {formatPrediction(forecast)}
                </div>
                <div className="mt-1 text-[11.5px] text-quiet truncate max-w-full">
                  {formatReset(forecast)}
                </div>
              </div>
            );
          })}
        </div>

        {/* Advice Banner */}
        <button
          type="button"
          onClick={() => ctrl.setSheet("explanation")}
          className="w-full rounded-[13px] px-3.5 py-3 flex items-center gap-2.5 text-left transition-transform active:scale-[0.99]"
          style={{ backgroundColor: `${suggestion.tint}15` }}
        >
          <span className="shrink-0" style={{ color: suggestion.tint }}>
            {suggestion.icon === "bolt" && <Zap className="w-4 h-4" />}
            {suggestion.icon === "ok" && <CheckCircle2 className="w-4 h-4" />}
            {suggestion.icon === "clock" && <Clock className="w-4 h-4" />}
            {suggestion.icon === "plus" && <PlusCircle className="w-4 h-4" />}
            {suggestion.icon === "trend" && <TrendingUp className="w-4 h-4" />}
          </span>
          <span className="text-[12px] font-medium text-ink/85 leading-relaxed">
            {suggestion.text}
          </span>
        </button>
      </div>

      {/* Ranking Section */}
      <div className="space-y-3">
        <div className="flex items-center justify-between">
          <h3 className="text-[17px] font-semibold text-ink">剩余额度</h3>
          {windows.length > 1 ? (
            <SlidePicker
              compact
              items={windows.map((k) => ({ value: k, label: windowTitle(k) }))}
              selected={period}
              onChange={setSelectedPeriod}
            />
          ) : (
            <span className="text-[12.5px] text-quiet font-medium">每周</span>
          )}
        </div>

        <div className="space-y-2.5">
          {ranked.map((provider) => {
            const f = getForecast(snapshot, provider, period);
            const selected = provider === selection;
            const tint = providerTint(provider);
            const clamped = f.remaining !== null ? Math.min(100, Math.max(0, f.remaining)) : 0;
            return (
              <button
                key={provider}
                type="button"
                onClick={() => ctrl.setProvider(provider)}
                className={`w-full h-12 px-4 rounded-[15px] flex items-center gap-2.5 transition-all ${
                  selected ? "ap-surface-lift" : "ap-surface"
                }`}
                style={{
                  borderColor: selected ? `${tint}60` : "rgba(255,255,255,0.98)",
                }}
              >
                <ToolGlyph provider={provider} size={20} />
                <span className="w-[86px] text-left text-[13.5px] font-semibold text-ink">
                  {providerName(provider)}
                </span>
                <div className="flex-1 h-1.5 rounded-full bg-[#EFF1F6] overflow-hidden">
                  {f.remaining !== null && (
                    <div
                      className="h-full rounded-full transition-all duration-500"
                      style={{
                        width: `${clamped}%`,
                        background: `linear-gradient(90deg, ${tint}B8, ${tint})`,
                      }}
                    />
                  )}
                </div>
                <span
                  className={`w-11 text-right text-[14px] font-semibold tabular-nums ${
                    f.remaining === null
                      ? "text-tertiary-ink text-[12px]"
                      : f.stale
                      ? "text-quiet"
                      : "text-ink"
                  }`}
                >
                  {f.remaining === null ? "暂无" : formatPercent(f.remaining)}
                </span>
                {f.atRisk ? (
                  <AlertCircle className="w-3.5 h-3.5 text-apricot shrink-0" />
                ) : (
                  <ChevronRight
                    className="w-3.5 h-3.5 shrink-0"
                    style={{ color: selected ? tint : "#8892A6" }}
                  />
                )}
              </button>
            );
          })}
        </div>

        {/* Footer links */}
        <div className="flex items-center justify-between px-1 pt-1 text-[12px] text-quiet">
          {snapshot.demo ? (
            <span>示例数据仅用于体验</span>
          ) : (
            <button
              type="button"
              onClick={() => ctrl.setSheet("entry")}
              className="inline-flex items-center gap-1 text-ocean font-medium hover:underline"
            >
              <PlusCircle className="w-3.5 h-3.5" />
              <span>记录额度</span>
            </button>
          )}
          {!snapshot.demo && (
            <button
              type="button"
              onClick={() => ctrl.setSheet("settings")}
              className="hover:text-ink"
            >
              数据来源与连接
            </button>
          )}
        </div>
      </div>
    </div>
  );
};
