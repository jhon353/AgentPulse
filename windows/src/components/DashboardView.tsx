import React, { useState } from "react";
import {
  LayoutGrid,
  Minimize2,
  Pin,
  RefreshCw,
  SlidersHorizontal,
} from "lucide-react";
import type { PulseController } from "../hooks/usePulseState";
import type { Provider } from "../types";
import { ActivityPanel } from "./ActivityPanel";
import { PulseMark } from "./Icons";
import { QuotaPanel } from "./QuotaPanel";
import { SlidePicker } from "./SlidePicker";

export const DashboardView: React.FC<{ ctrl: PulseController }> = ({ ctrl }) => {
  const { snapshot } = ctrl;
  const [filter, setFilter] = useState<Provider | null>(null);

  return (
    <div className="w-full h-screen flex flex-col ap-bg text-ink overflow-hidden">
      {/* Top Bar */}
      <header className="relative h-[64px] px-6 bg-white/40 border-b border-shadow-ink/10 flex items-center justify-between shrink-0">
        <div className="flex items-center gap-2.5">
          <PulseMark size={30} />
          <span className="text-[19px] font-bold tracking-tight">Agent Pulse</span>
          <span className="px-2 py-0.5 rounded-full bg-ocean/10 text-ocean text-[10.5px] font-semibold">
            Windows
          </span>
        </div>

        <div className="absolute left-1/2 -translate-x-1/2">
          <SlidePicker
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
        </div>

        <div className="flex items-center gap-1.5">
          <button
            type="button"
            onClick={() => ctrl.toggleDemo()}
            title={snapshot.demo ? "回到真实数据" : "切换到演示数据，可模拟任务完成"}
            className="h-7 px-2.5 rounded-full bg-white/70 hover:bg-white inline-flex items-center gap-1.5 text-[12px] font-medium transition-colors"
          >
            <span
              className="w-1.5 h-1.5 rounded-full"
              style={{ backgroundColor: snapshot.demo ? "#C77926" : "#219D75" }}
            />
            <span className={snapshot.demo ? "text-apricot" : "text-quiet"}>
              {snapshot.demo ? "退出演示" : snapshot.synced ? "本机实时" : "同步中"}
            </span>
          </button>

          <button
            type="button"
            onClick={() => ctrl.refresh(true)}
            title="刷新任务和额度 (Ctrl+R)"
            className="w-8 h-8 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <RefreshCw className={`w-4 h-4 ${snapshot.busy ? "animate-spin" : ""}`} />
          </button>

          <button
            type="button"
            onClick={() => ctrl.updateSettings({ pinned: !snapshot.pinned })}
            title={snapshot.pinned ? "取消窗口置顶" : "窗口置顶"}
            className={`w-8 h-8 rounded-full flex items-center justify-center transition-colors ${
              snapshot.pinned ? "bg-white text-ocean" : "text-quiet hover:text-ink hover:bg-white/90"
            }`}
          >
            <Pin className="w-4 h-4" />
          </button>

          <button
            type="button"
            onClick={() => ctrl.setMode("widget")}
            title="收起为桌面小组件 (Ctrl+2)"
            className="w-8 h-8 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <LayoutGrid className="w-4 h-4" />
          </button>

          <button
            type="button"
            onClick={() => ctrl.setMode("capsule")}
            title="收起为顶部悬浮横条胶囊 (Ctrl+1)"
            className="w-8 h-8 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <Minimize2 className="w-4 h-4" />
          </button>

          <button
            type="button"
            onClick={() => ctrl.setSheet("settings")}
            title="连接与提醒设置 (Ctrl+,)"
            className="w-8 h-8 rounded-full flex items-center justify-center text-quiet hover:text-ink hover:bg-white/90"
          >
            <SlidersHorizontal className="w-4 h-4" />
          </button>
        </div>
      </header>

      {/* Dual Column Body */}
      <main className="flex-1 min-h-0 flex gap-3 pt-6 px-3 overflow-hidden">
        <ActivityPanel ctrl={ctrl} filter={filter} />
        <aside className="w-[410px] xl:w-[445px] shrink-0 overflow-y-auto no-scrollbar px-4 pb-6">
          <QuotaPanel ctrl={ctrl} />
        </aside>
      </main>
    </div>
  );
};
