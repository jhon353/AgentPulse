import React, { useState } from "react";
import { FolderPlus, Trash2, X } from "lucide-react";
import type { PulseController } from "../hooks/usePulseState";
import type { Provider, WindowKind } from "../types";
import {
  formatDuration,
  formatPercent,
  formatStamp,
  getForecast,
  PROVIDERS,
  providerName,
  visibleWindows,
  windowTitle,
} from "../utils/format";
import { ToolGlyph } from "./Icons";

export const Modals: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { sheet, setSheet } = ctrl;
  if (!sheet) return null;

  const title =
    sheet === "settings" ? "连接与提醒" : sheet === "entry" ? "记录剩余额度" : "预测依据";

  return (
    <div
      className="fixed inset-0 z-40 bg-ink/25 backdrop-blur-[2px] flex items-center justify-center p-4"
      onClick={() => setSheet(null)}
    >
      <div
        onClick={(e) => e.stopPropagation()}
        className="w-full max-w-[500px] max-h-[86vh] rounded-2xl bg-[#F4F6FB] border border-white shadow-2xl flex flex-col overflow-hidden text-ink"
      >
        <div className="flex items-center justify-between px-6 pt-5 pb-3 shrink-0">
          <h3 className="text-[19px] font-bold">{title}</h3>
          <button
            type="button"
            onClick={() => setSheet(null)}
            className="w-7 h-7 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <div className="flex-1 overflow-y-auto px-6 pb-6 space-y-4">
          {sheet === "settings" && <SettingsBody ctrl={ctrl} />}
          {sheet === "explanation" && <ExplanationBody ctrl={ctrl} />}
          {sheet === "entry" && <EntryBody ctrl={ctrl} />}
        </div>
      </div>
    </div>
  );
};

const SwitchRow: React.FC<{
  label: string;
  checked: boolean;
  onChange: (val: boolean) => void;
}> = ({ label, checked, onChange }) => (
  <label className="flex items-center justify-between gap-3 cursor-pointer text-[13px]">
    <span>{label}</span>
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      onClick={() => onChange(!checked)}
      className={`w-9 h-5 rounded-full transition-colors relative shrink-0 ${
        checked ? "bg-ocean" : "bg-shadow-ink/20"
      }`}
    >
      <span
        className={`absolute top-0.5 left-0.5 w-4 h-4 rounded-full bg-white shadow transition-transform ${
          checked ? "translate-x-4" : ""
        }`}
      />
    </button>
  </label>
);

const SettingsBody: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot } = ctrl;
  const orcaRoots = snapshot.extraDetectedCodexRoots.filter((r) => r.isOrca);
  const otherAutoRoots = snapshot.extraDetectedCodexRoots.filter((r) => !r.isOrca);

  return (
    <>
      <div className="space-y-3">
        <SwitchRow
          label="完成与待确认提醒（Windows 系统通知）"
          checked={snapshot.alerts}
          onChange={(v) => ctrl.updateSettings({ alerts: v })}
        />
        <SwitchRow
          label="常驻顶部悬浮横条胶囊"
          checked={snapshot.capsuleEnabled}
          onChange={(v) => ctrl.updateSettings({ capsuleEnabled: v })}
        />
        <SwitchRow
          label="开机自动启动"
          checked={snapshot.launchAtLogin}
          onChange={(v) => ctrl.setLaunchAtLogin(v)}
        />
        <div className="h-px bg-shadow-ink/10 my-1" />
        <SwitchRow
          label="任务完成时提醒压缩上下文"
          checked={snapshot.compactReminderEnabled}
          onChange={(v) => ctrl.updateSettings({ compactReminderEnabled: v })}
        />
        {snapshot.compactReminderEnabled && (
          <div className="pl-1 space-y-1.5">
            <div className="flex items-center gap-3 text-[12px]">
              <span className="text-quiet shrink-0">触发阈值</span>
              <input
                type="range"
                min={40}
                max={90}
                step={5}
                value={snapshot.compactThreshold}
                onChange={(e) =>
                  ctrl.updateSettings({ compactThreshold: Number(e.target.value) })
                }
                className="flex-1 accent-apricot"
              />
              <span className="px-2 py-0.5 rounded-full bg-apricot/12 text-apricot font-semibold tabular-nums">
                {snapshot.compactThreshold}%
              </span>
            </div>
            <p className="text-[11px] text-quiet">
              仅在完成态且上下文占比达到阈值时展示，点击一键复制 /compact 并切回会话（Ctrl+V 回车）。
            </p>
          </div>
        )}
      </div>

      {/* Data Sources Card */}
      <div className="ap-surface rounded-[18px] p-4 space-y-3 text-[12px]">
        {PROVIDERS.map((provider, idx) => (
          <div key={provider} className="space-y-1.5">
            <div className="flex items-center justify-between">
              <div className="flex items-center gap-2">
                <ToolGlyph provider={provider} size={18} />
                <span className="text-[13.5px] font-semibold">{providerName(provider)}</span>
              </div>
              <span className="text-quiet">
                {snapshot.runs.filter((r) => r.provider === provider).length} 个会话
              </span>
            </div>
            {!snapshot.demo && (
              <>
                <div className="text-ink/80">
                  {provider === "codex"
                    ? "读取本机会话，通过 Codex CLI 同步当前账号额度"
                    : "读取 Antigravity 本机会话索引和最后一步状态"}
                </div>
                {snapshot.notes[provider] && (
                  <div className="text-quiet">{snapshot.notes[provider]}</div>
                )}
                {provider === "codex" && (
                  <div className="pt-1 space-y-1.5">
                    <div className="flex items-center justify-between gap-2">
                      {orcaRoots.length > 0 ? (
                        <span className="text-jade font-medium">
                          ● 已自动识别 Orca（{orcaRoots.length} 个目录）
                        </span>
                      ) : (
                        <span className="text-quiet">自动检测 .codex 与 Orca 目录</span>
                      )}
                      <button
                        type="button"
                        onClick={() => ctrl.pickAndAddCodexRoot()}
                        className="inline-flex items-center gap-1 px-2.5 h-6 rounded-lg bg-white border border-shadow-ink/15 hover:bg-[#EFF2F8] text-[11.5px] font-medium"
                      >
                        <FolderPlus className="w-3 h-3" />
                        <span>添加目录 / WSL</span>
                      </button>
                    </div>
                    {otherAutoRoots.map((r) => (
                      <div key={r.path} className="text-[11px] text-quiet truncate">
                        自动 · {r.path}
                      </div>
                    ))}
                    {snapshot.customCodexRoots.map((p) => (
                      <div key={p} className="flex items-center justify-between gap-2 text-[11px]">
                        <span className="truncate text-ink/85" title={p}>
                          {p}
                        </span>
                        <button
                          type="button"
                          onClick={() => ctrl.removeCustomCodexRoot(p)}
                          className="text-quiet hover:text-apricot shrink-0"
                        >
                          移除
                        </button>
                      </div>
                    ))}
                    {snapshot.codexRootError && (
                      <div className="text-[11.5px] text-apricot">{snapshot.codexRootError}</div>
                    )}
                  </div>
                )}
              </>
            )}
            {idx === 0 && <div className="h-px bg-shadow-ink/10 pt-1" />}
          </div>
        ))}

        {!snapshot.demo && (
          <div className="pt-1 space-y-2 border-t border-shadow-ink/10">
            <SwitchRow
              label="通过 agy 每 5 分钟获取额度"
              checked={snapshot.agyEnabled}
              onChange={(v) => ctrl.updateSettings({ agyEnabled: v })}
            />
            <div className="flex items-center justify-between gap-2">
              <span className="text-quiet truncate">
                {snapshot.agyBusy ? "正在获取额度…" : snapshot.agyNote}
              </span>
              <button
                type="button"
                disabled={!snapshot.agyEnabled || snapshot.agyBusy}
                onClick={() => ctrl.refresh(true)}
                className="px-2.5 h-6 rounded-lg bg-white border border-shadow-ink/15 text-[11.5px] font-medium disabled:opacity-45 shrink-0"
              >
                立即读取
              </button>
            </div>
          </div>
        )}
      </div>

      <p className="text-[11.5px] text-quiet leading-relaxed">
        {snapshot.watchStatus}。应用 100% 本地只读，绝不上传会话内容。关闭主窗口后仍会在悬浮横条胶囊与系统托盘后台运行。
      </p>

      <div className="flex items-center justify-between pt-1">
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={() => ctrl.toggleDemo()}
            className="px-3 h-8 rounded-lg bg-white border border-shadow-ink/15 text-[12px] font-medium hover:bg-[#EFF2F8]"
          >
            {snapshot.demo ? "退出演示" : "体验演示数据"}
          </button>
          <button
            type="button"
            onClick={() => ctrl.snapCapsuleTopCenter()}
            className="px-3 h-8 rounded-lg bg-white border border-shadow-ink/15 text-[12px] font-medium hover:bg-[#EFF2F8]"
          >
            胶囊吸顶居中
          </button>
        </div>
        <button
          type="button"
          onClick={() => ctrl.setSheet(null)}
          className="px-4 h-8 rounded-lg bg-ocean text-white text-[12.5px] font-semibold"
        >
          完成
        </button>
      </div>
    </>
  );
};

const ExplanationBody: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot } = ctrl;
  const windows = visibleWindows(snapshot, snapshot.provider);
  return (
    <>
      <div className="text-[15px] font-semibold">
        {providerName(snapshot.provider)}
        {snapshot.demo ? " · 演示" : ""}
      </div>
      {windows.map((kind) => {
        const result = getForecast(snapshot, snapshot.provider, kind);
        const unit = kind === "weekly" ? "天" : "小时";
        const perUnit =
          result.ratePerSecond !== null
            ? result.ratePerSecond * (kind === "weekly" ? 86400 : 3600)
            : null;
        return (
          <div key={kind} className="ap-surface rounded-[14px] p-4 space-y-1.5 text-[12.5px]">
            <div className="font-semibold text-ink">
              {kind === "weekly" ? "每周额度" : "5 小时额度"}
            </div>
            {result.sample ? (
              <>
                <div className="text-ink/85">
                  采样 {formatStamp(result.sample.date)} · 剩余{" "}
                  {formatPercent(100 - result.sample.used)}
                </div>
                <div className="text-ink/85">
                  重置{" "}
                  {result.sample.reset === null ? "时间待定" : formatStamp(result.sample.reset)}
                </div>
                {result.stale ? (
                  <div className="text-apricot">采样时间较早，暂停预测。</div>
                ) : perUnit !== null ? (
                  <>
                    <div className="text-ink/85">
                      {result.basis === "cycleAverage"
                        ? `本周期已流逝 ${formatDuration(
                            result.span
                          )}，累计均速每${unit}消耗 ${perUnit.toFixed(1)}%`
                        : `${result.historical ? "参考历史 " : "过去 "}${formatDuration(
                            result.span
                          )}，平均每${unit}消耗 ${perUnit.toFixed(1)}%`}
                    </div>
                    {result.untilEmpty !== null && result.untilEmpty > 0 && (
                      <div className={result.atRisk ? "text-apricot font-medium" : "text-jade font-medium"}>
                        按这个速度约可用 {formatDuration(result.untilEmpty)}
                        {result.atRisk ? "，早于重置" : "，期间会先重置"}
                      </div>
                    )}
                  </>
                ) : result.sample.reset === null ? (
                  <div className="text-quiet">本周期尚未使用，开始消耗后会记录重置时间并估算。</div>
                ) : result.remaining === 0 ? (
                  <div className="text-apricot">本周期额度已用完，等待重置。</div>
                ) : (
                  <div className="text-quiet">
                    正在积累采样样本（短期需满 8 分钟，每周需满 1 小时）。
                  </div>
                )}
              </>
            ) : (
              <div className="text-quiet">没有当前周期的有效记录。</div>
            )}
          </div>
        );
      })}
      <p className="text-[12px] text-quiet leading-relaxed">
        同一周期内，用剩余额度除以近期平均消耗速度，并自动平滑小幅回调波动。短期参考最近 2 小时（至少 8 分钟），周额度参考近 3 天（至少 1 小时）；样本不足时参考历史或周期均速。
      </p>
    </>
  );
};

const EntryBody: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot } = ctrl;
  const [provider, setProvider] = useState<Provider>(snapshot.provider);
  const [kind, setKind] = useState<WindowKind>("fiveHour");
  const [remainingText, setRemainingText] = useState("");
  const [resetHours, setResetHours] = useState("2.5");

  const automaticAG =
    provider === "antigravity" && snapshot.agyEnabled && snapshot.agyGroups.length > 0 && !snapshot.demo;

  const pct = Number(remainingText);
  const hours = Number(resetHours);
  const maxHours = kind === "fiveHour" ? 5 : 168;
  const valid =
    !automaticAG &&
    remainingText.trim() !== "" &&
    Number.isFinite(pct) &&
    pct >= 0 &&
    pct <= 100 &&
    Number.isFinite(hours) &&
    hours > 0 &&
    hours <= maxHours;

  const entries = snapshot.manual
    .filter((s) => s.provider === provider && s.kind === kind)
    .sort((a, b) => b.date - a.date);

  return (
    <div className="space-y-3.5 text-[13px]">
      <div className="flex items-center justify-between">
        <span>工具</span>
        <div className="inline-flex gap-1.5">
          {PROVIDERS.map((p) => (
            <button
              key={p}
              type="button"
              onClick={() => setProvider(p)}
              className={`px-3 h-7 rounded-full text-[12px] font-semibold ${
                provider === p ? "bg-ocean text-white" : "bg-white text-quiet"
              }`}
            >
              {providerName(p)}
            </button>
          ))}
        </div>
      </div>

      <div className="flex items-center justify-between">
        <span>周期</span>
        <div className="inline-flex gap-1.5">
          {(["fiveHour", "weekly"] as WindowKind[]).map((k) => (
            <button
              key={k}
              type="button"
              onClick={() => {
                setKind(k);
                setResetHours(k === "fiveHour" ? "2.5" : "72");
              }}
              className={`px-3 h-7 rounded-full text-[12px] font-semibold ${
                kind === k ? "bg-ocean text-white" : "bg-white text-quiet"
              }`}
            >
              {windowTitle(k)}
            </button>
          ))}
        </div>
      </div>

      {automaticAG ? (
        <div className="ap-surface rounded-xl p-3 text-[12px] text-quiet">
          正在自动记录 Antigravity 额度。如需使用手动记录，请先在设置里关闭 agy 自动采样。
        </div>
      ) : (
        <div className="ap-surface rounded-xl p-4 space-y-3">
          <div className="flex items-center justify-between">
            <span>剩余额度</span>
            <div className="flex items-center gap-1.5">
              <input
                type="number"
                min={0}
                max={100}
                value={remainingText}
                onChange={(e) => setRemainingText(e.target.value)}
                placeholder="0–100"
                className="w-24 h-8 px-2.5 rounded-lg border border-shadow-ink/15 bg-white text-right tabular-nums"
              />
              <span>%</span>
            </div>
          </div>
          <div className="flex items-center justify-between">
            <span>距离重置（小时）</span>
            <div className="flex items-center gap-1.5">
              <input
                type="number"
                min={0.1}
                max={maxHours}
                step={0.5}
                value={resetHours}
                onChange={(e) => setResetHours(e.target.value)}
                className="w-24 h-8 px-2.5 rounded-lg border border-shadow-ink/15 bg-white text-right tabular-nums"
              />
              <span>h</span>
            </div>
          </div>
        </div>
      )}

      {entries.length > 0 && (
        <div className="space-y-1.5 max-h-28 overflow-y-auto">
          {entries.map((s) => (
            <div
              key={s.date}
              className="flex items-center justify-between px-3 py-1.5 rounded-lg bg-white text-[12px]"
            >
              <span>
                {formatStamp(s.date)} · 剩余 {formatPercent(100 - s.used)}
              </span>
              <button
                type="button"
                onClick={() => ctrl.removeManual(s.date, s.provider, s.kind)}
                className="text-quiet hover:text-apricot"
              >
                <Trash2 className="w-3.5 h-3.5" />
              </button>
            </div>
          ))}
        </div>
      )}

      <div className="flex justify-end gap-2 pt-1">
        <button
          type="button"
          onClick={() => ctrl.setSheet(null)}
          className="px-3.5 h-8 rounded-lg bg-white border border-shadow-ink/15 text-[12.5px]"
        >
          取消
        </button>
        <button
          type="button"
          disabled={!valid}
          onClick={() => {
            const now = Date.now() / 1000;
            ctrl.recordManual({
              provider,
              kind,
              date: now,
              used: 100 - pct,
              reset: now + hours * 3600,
            });
            ctrl.setSheet(null);
          }}
          className="px-4 h-8 rounded-lg bg-ocean text-white text-[12.5px] font-semibold disabled:opacity-40"
        >
          保存记录
        </button>
      </div>
    </div>
  );
};
