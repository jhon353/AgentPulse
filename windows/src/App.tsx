import React, { useEffect } from "react";
import { CapsuleView } from "./components/CapsuleView";
import { CopyToastHud } from "./components/CopyToastHud";
import { DashboardView } from "./components/DashboardView";
import { Modals } from "./components/Modals";
import { WidgetView } from "./components/WidgetView";
import { usePulseState } from "./hooks/usePulseState";

export const App: React.FC = () => {
  const ctrl = usePulseState();
  const params = new URLSearchParams(window.location.search);
  const windowKind = params.get("window") ?? "main";

  // Global keyboard shortcuts (Ctrl+1/2/3/\/D/R/,)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (!e.ctrlKey && !e.metaKey) return;
      const key = e.key.toLowerCase();
      if (key === "1") {
        e.preventDefault();
        ctrl.setMode("capsule");
      } else if (key === "2") {
        e.preventDefault();
        ctrl.setMode("widget");
      } else if (key === "3") {
        e.preventDefault();
        ctrl.setMode("full");
      } else if (key === "\\") {
        e.preventDefault();
        ctrl.setMode(ctrl.snapshot.mode === "full" ? "widget" : "full");
      } else if (key === "d") {
        e.preventDefault();
        ctrl.toggleDemo();
      } else if (key === "r") {
        e.preventDefault();
        ctrl.refresh(true);
      } else if (key === ",") {
        e.preventDefault();
        ctrl.setSheet("settings");
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [ctrl]);

  if (windowKind === "capsule") {
    return <CapsuleView ctrl={ctrl} />;
  }

  return (
    <>
      {ctrl.snapshot.mode === "widget" ? (
        <WidgetView ctrl={ctrl} />
      ) : (
        <DashboardView ctrl={ctrl} />
      )}
      <Modals ctrl={ctrl} />
      <CopyToastHud command={ctrl.copyHudCommand} />
    </>
  );
};
