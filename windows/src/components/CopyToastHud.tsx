import React from "react";
import { CheckCircle2 } from "lucide-react";

export const CopyToastHud: React.FC<{ command: string | null }> = ({ command }) => {
  if (!command) return null;
  return (
    <div className="fixed top-3 left-1/2 -translate-x-1/2 z-50 pointer-events-none">
      <div className="flex items-center gap-2 px-3.5 h-9 rounded-full bg-[#0D1119] border border-[#37D39B]/50 shadow-xl text-white">
        <CheckCircle2 className="w-3.5 h-3.5 text-[#37D39B] shrink-0" />
        <span className="text-[12.5px] font-semibold">已复制压缩命令</span>
        <code className="px-1.5 py-0.5 rounded bg-[#37D39B]/15 text-[#37D39B] text-[11.5px] font-mono font-semibold">
          {command}
        </code>
        <span className="text-[11.5px] text-white/60">· Ctrl+V 回车</span>
      </div>
    </div>
  );
};
