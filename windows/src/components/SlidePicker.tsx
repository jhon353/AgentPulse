import React from "react";

interface SlidePickerItem<T> {
  value: T;
  label: string;
}

interface SlidePickerProps<T> {
  items: SlidePickerItem<T>[];
  selected: T;
  onChange: (value: T) => void;
  compact?: boolean;
  dark?: boolean;
}

export function SlidePicker<T>({
  items,
  selected,
  onChange,
  compact = false,
  dark = false,
}: SlidePickerProps<T>) {
  return (
    <div
      className={`inline-flex items-center p-[3px] rounded-full shrink-0 ${
        dark ? "bg-white/10" : "bg-[#E6E9F1]/80"
      }`}
    >
      {items.map((item, idx) => {
        const active = item.value === selected;
        return (
          <button
            key={idx}
            type="button"
            onClick={() => onChange(item.value)}
            className={`rounded-full transition-all duration-200 ${
              compact ? "px-3 h-6 text-[11px]" : "px-4 h-[30px] text-[12.5px]"
            } ${
              active
                ? dark
                  ? "bg-white/20 text-white font-semibold shadow-sm"
                  : "bg-white text-ink font-semibold shadow-[0_2px_5px_rgba(63,73,114,0.14)]"
                : dark
                ? "text-white/60 hover:text-white/90 font-medium"
                : "text-quiet hover:text-ink font-medium"
            }`}
          >
            {item.label}
          </button>
        );
      })}
    </div>
  );
}
