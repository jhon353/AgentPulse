import AppKit
import SwiftUI
import PulseCore
import UserNotifications

private struct PopoverContent: View {
    @ObservedObject var monitor: Monitor
    @State private var filter: Provider?
    var onOpenFull: () -> Void
    var onPopOut: () -> Void
    var onOpenPanel: (Monitor.Panel) -> Void

    var body: some View {
        WidgetView(
            monitor: monitor,
            filter: $filter,
            embeddedInPopover: true,
            onOpenFull: onOpenFull,
            onPopOut: onPopOut,
            onOpenPanel: onOpenPanel
        )
        .foregroundStyle(Color.ink)
        .background {
            LinearGradient(colors: [Color(0xF7F9FC), Color(0xF0F2F8), Color(0xF6F6FA)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(RadialGradient(colors: [Color(0xDAE6FF).opacity(0.4), .clear], center: .topTrailing, startRadius: 5, endRadius: 420))
        }
        .onChange(of: monitor.demo) { _, _ in filter = nil }
        .onChange(of: monitor.provider) { _, p in if filter != nil { filter = p } }
        .onChange(of: filter) { _, value in if let value { monitor.provider = value } }
    }
}

@main
@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var window: NSWindow!
    private var pillWindow: PillPanel!
    private var popover: NSPopover!
    private var statusMenu: NSMenu!
    private var menuItem: NSStatusItem!
    private let monitor = Monitor()
    private let notch = NotchController()
    private var isTransitioning = false

    private enum Layout {
        static let widgetDefault = NSSize(width: 348, height: 514)
        static let widgetMin = NSSize(width: 320, height: 360)
        static let widgetMax = NSSize(width: 440, height: 960)
        static let fullDefault = NSSize(width: 1080, height: 742)
        static let fullMin = NSSize(width: 938, height: 630)
        static let fullMax = NSSize(width: 4000, height: 4000)

        static func key(for mode: DisplayMode) -> String {
            switch mode {
            case .pill: "AgentPulseFrame.pill"
            case .widget: "AgentPulseFrame.widget.v2"
            case .full: "AgentPulseFrame.full"
            }
        }
    }

    static func main() {
        if CommandLine.arguments.contains("--check-codex") || CommandLine.arguments.contains("--check") {
            var state = CodexUsageState()
            guard let response = CodexQuota.fetch(), state.login == CodexLogin(),
                  state.accept(response, requested: state.login) else {
                print("Codex quota sync failed")
                exit(1)
            }
            print("Codex account identified", state.accountKey != nil)
            let visible = WindowKind.visible(for: .codex, fiveHour: Forecast(state.samples, provider: .codex, kind: .fiveHour, now: Date()))
            for kind in visible {
                let value = Forecast(state.samples, provider: .codex, kind: kind, now: Date())
                print("Codex", kind.rawValue, value.remaining.map(ClockText.percent) ?? "missing")
            }
            if CommandLine.arguments.contains("--check-codex") { return }
            let now = Date()
            let codex = CodexReader().read(now: now)
            let ag = AntigravityReader().read(now: now)
            let usage = AgyUsage().fetch(now: now)
            print("Codex: \(codex.runs.count) sessions; Antigravity: \(ag.runs.count) sessions. \(usage.note)")
            for pair in usage.groups {
                guard let provider = pair.1.first?.provider else { continue }
                for kind in WindowKind.allCases {
                    let forecast = Forecast(pair.1, provider: provider, kind: kind, now: now)
                    print(pair.0, kind.rawValue, forecast.sample == nil ? "missing" : "available",
                          "span (min)", Int(forecast.span / 60), "estimate", forecast.untilEmpty != nil)
                }
            }
            return
        }
        let application = NSApplication.shared
        let delegate = App()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if args.contains("--icon") {
            renderIcon(to: args.last!)
            NSApp.terminate(nil)
            return
        }
        let captureFull = args.contains("--preview")
        let captureWidget = args.contains("--preview-widget")
        let capturePill = args.contains("--preview-pill")
        let captureNotchClosed = args.contains("--preview-notch-closed")
        let captureNotchOpen = args.contains("--preview-notch-open")
        let captureNotchToast = args.contains("--preview-notch-toast")
        let captureNotchWaiting = args.contains("--preview-notch-waiting")
        let captureSettings = args.contains("--preview-settings")
        let captureCopyHUD = args.contains("--preview-copy-hud")
        let finishDemoCompaction = args.contains("--preview-compaction")
        let capture = captureFull || captureWidget || capturePill || captureNotchClosed || captureNotchOpen || captureNotchToast || captureNotchWaiting || captureSettings || captureCopyHUD
        if capture || args.contains("--demo") { monitor.toggleDemo(weeklyOnly: args.contains("--weekly-only")) }
        if finishDemoCompaction, let target = monitor.runs.first(where: { $0.id == "2" }) {
            monitor.finishExample(target)
        }
        if captureFull { monitor.mode = .full }
        if captureWidget { monitor.mode = .widget }
        if capturePill { monitor.mode = .pill }

        let initialSize = monitor.mode == .full ? Layout.fullDefault : Layout.widgetDefault
        let view = NSHostingView(rootView: Dashboard(monitor: monitor)
            .environment(\.colorScheme, .light).environment(\.locale, Locale(identifier: "zh_CN")))
        view.sizingOptions = []
        view.safeAreaRegions = []
        window = NSWindow(contentRect: NSRect(origin: .zero, size: initialSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Agent Pulse"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .aqua)
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = view

        let pillView = NSHostingView(rootView: PillView(monitor: monitor)
            .environment(\.colorScheme, .light).environment(\.locale, Locale(identifier: "zh_CN")))
        pillView.sizingOptions = []
        pillView.safeAreaRegions = []
        pillWindow = PillPanel(contentRect: NSRect(origin: .zero, size: PillView.panelSize),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        pillWindow.isOpaque = false
        pillWindow.backgroundColor = .clear
        pillWindow.hasShadow = false
        pillWindow.appearance = NSAppearance(named: .aqua)
        pillWindow.level = .floating
        pillWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pillWindow.isReleasedWhenClosed = false
        pillWindow.hidesOnDeactivate = false
        pillWindow.contentView = pillView
        pillWindow.onTap = { [weak self] in
            self?.monitor.setMode(.widget)
        }
        pillWindow.onMoveEnd = { [weak self] in
            self?.clampAndSavePill()
        }

        monitor.window = window
        monitor.onModeChange = { [weak self] from, to in
            self?.transition(from: from, to: to, animated: true)
        }
        monitor.onNotchToggle = { [weak self] enabled in
            self?.applyNotch(enabled)
        }
        monitor.onDockVisibilityChange = { [weak self] hidden in
            self?.applyDockVisibility(hidden)
        }
        monitor.onTaskCompleted = { [weak self] run in
            guard let self, self.monitor.notchEnabled else { return }
            self.notch.showToast(for: run, kind: .completed)
        }
        monitor.onTaskWaiting = { [weak self] run in
            guard let self, self.monitor.notchEnabled else { return }
            self.notch.showToast(for: run, kind: .waiting)
        }
        monitor.onRunsUpdated = { [weak self] runs in
            self?.notch.reconcileToast(with: runs)
        }

        if captureNotchClosed || captureNotchOpen || captureNotchToast || captureNotchWaiting {
            let previewController = NotchController()
            previewController.geometry = NotchGeometry(
                screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
                notchCenterX: 756,
                notchWidth: 185,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
            previewController.isOpen = captureNotchOpen
            if captureNotchToast {
                if let done = monitor.runs.first(where: { $0.status == .completed }) {
                    previewController.toast = NotchToast(kind: .completed, run: done)
                }
            } else if captureNotchWaiting {
                let sample = AgentRun(
                    id: "preview-wait",
                    provider: .codex,
                    title: "重构工作台的快捷指令面板",
                    project: "orbit-desktop",
                    status: .waiting,
                    detail: "等待你确认操作",
                    started: Date().addingTimeInterval(-195),
                    updated: Date().addingTimeInterval(-2),
                    model: "GPT-5",
                    summary: "是否允许执行 pnpm test --filter orbit-desktop 以验证快捷键改动？"
                )
                previewController.toast = NotchToast(kind: .waiting, run: sample)
            }
            let canvasSize = captureNotchOpen
                ? NSSize(width: 488, height: 506)
                : ((captureNotchToast || captureNotchWaiting) ? NSSize(width: 488, height: 120) : NSSize(width: 488, height: 68))
            let previewRoot = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(0x5E6CE8), Color(0x7C5CE6), Color(0x4C8CF5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                NotchView(monitor: monitor, controller: previewController, onOpenFull: {}, onOpenPanel: { _ in })
                    .environment(\.colorScheme, .dark).environment(\.locale, Locale(identifier: "zh_CN"))
            }
            let host = NSHostingView(rootView: previewRoot)
            host.frame = NSRect(origin: .zero, size: canvasSize)
            let previewWin = NSWindow(contentRect: NSRect(origin: .zero, size: canvasSize), styleMask: [.borderless], backing: .buffered, defer: false)
            previewWin.isReleasedWhenClosed = false
            previewWin.contentView = host
            previewWin.center()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                withExtendedLifetime(previewWin) {
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args.last!))
                    }
                }
                NSApp.terminate(nil)
            }
            return
        }

        if capturePill {
            let previewRoot = ZStack {
                LinearGradient(colors: [Color(0xF0F3FA), Color(0xE8EDF7)], startPoint: .topLeading, endPoint: .bottomTrailing)
                PillView(monitor: monitor)
                    .environment(\.colorScheme, .light).environment(\.locale, Locale(identifier: "zh_CN"))
            }
            let previewHost = NSHostingView(rootView: previewRoot)
            previewHost.frame = NSRect(origin: .zero, size: PillView.panelSize)
            pillWindow.contentView = previewHost
            pillWindow.center()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                previewHost.layoutSubtreeIfNeeded()
                if let rep = previewHost.bitmapImageRepForCachingDisplay(in: previewHost.bounds) {
                    previewHost.cacheDisplay(in: previewHost.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args.last!))
                }
                NSApp.terminate(nil)
            }
            return
        }

        if captureCopyHUD {
            let previewRoot = ZStack {
                LinearGradient(colors: [Color(0x5E6CE8), Color(0x7C5CE6), Color(0x4C8CF5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                CopyToastHUDView(command: "/compact", visible: true)
                    .environment(\.colorScheme, .dark).environment(\.locale, Locale(identifier: "zh_CN"))
            }
            let host = NSHostingView(rootView: previewRoot)
            let size = NSSize(width: max(390, host.fittingSize.width), height: max(110, host.fittingSize.height))
            host.frame = NSRect(origin: .zero, size: size)
            let previewWin = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            previewWin.isReleasedWhenClosed = false
            previewWin.contentView = host
            previewWin.center()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withExtendedLifetime(previewWin) {
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args.last!))
                    }
                }
                NSApp.terminate(nil)
            }
            return
        }

        if captureSettings {
            let previewRoot = Panels(monitor: monitor, panel: .settings)
                .environment(\.colorScheme, .light).environment(\.locale, Locale(identifier: "zh_CN"))
            let host = NSHostingView(rootView: previewRoot)
            let fitting = host.fittingSize
            let size = NSSize(width: max(492, fitting.width), height: max(500, fitting.height))
            host.frame = NSRect(origin: .zero, size: size)
            let previewWin = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            previewWin.isReleasedWhenClosed = false
            previewWin.contentView = host
            previewWin.center()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withExtendedLifetime(previewWin) {
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args.last!))
                    }
                }
                NSApp.terminate(nil)
            }
            return
        }

        if capture {
            configureMainWindow(for: monitor.mode, animated: false, useSaved: false)
            window.center()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                view.layoutSubtreeIfNeeded()
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args.last!))
                }
                NSApp.terminate(nil)
            }
            return
        }

        applyDockVisibility(monitor.hideDockIcon)
        installPopover()
        installMenus()
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            monitor.syncNotificationAuthorization()
        }
        monitor.applyPin()
        applyNotch(monitor.notchEnabled)
        if !monitor.notchEnabled {
            if monitor.mode == .pill {
                positionPill(anchoredTo: nil)
                pillWindow.orderFrontRegardless()
            } else {
                configureMainWindow(for: monitor.mode, animated: false, useSaved: true)
                show()
            }
        }
        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        monitor.syncLoginItemStatus()
    }

    private func applyDockVisibility(_ hidden: Bool) {
        let targetPolicy: NSApplication.ActivationPolicy = hidden ? .accessory : .regular
        if NSApp.activationPolicy() != targetPolicy {
            NSApp.setActivationPolicy(targetPolicy)
        }
        if hidden {
            NSApp.dockTile.badgeLabel = nil
        } else {
            NSApp.dockTile.badgeLabel = (monitor.pending == 0 || monitor.demo) ? nil : String(monitor.pending)
        }
        if !hidden && window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func installPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 348, height: 514)
        let controller = NSHostingController(
            rootView: PopoverContent(
                monitor: monitor,
                onOpenFull: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.showFull()
                },
                onPopOut: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.showWidget()
                },
                onOpenPanel: { [weak self] panel in
                    self?.popover.performClose(nil)
                    self?.openPanelInWindow(panel)
                }
            )
            .environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "zh_CN"))
        )
        popover.contentViewController = controller
    }

    private func applyNotch(_ enabled: Bool) {
        if enabled {
            pillWindow.orderOut(nil)
            notch.attach(
                monitor: monitor,
                onOpenFull: { [weak self] in self?.showFull() },
                onOpenPanel: { [weak self] panel in self?.openPanelInWindow(panel) }
            )
        } else {
            notch.hide()
        }
    }

    private func openPanelInWindow(_ panel: Monitor.Panel) {
        if monitor.mode == .pill { monitor.setMode(.widget) }
        configureMainWindow(for: monitor.mode, animated: false, useSaved: true)
        show()
        monitor.sheet = panel
    }

    func windowDidMove(_ notification: Notification) {
        if monitor.mode != .pill { saveFrame(for: monitor.mode) }
    }
    func windowDidResize(_ notification: Notification) {
        if monitor.mode != .pill { saveFrame(for: monitor.mode) }
    }

    private func saveFrame(for mode: DisplayMode) {
        guard !isTransitioning else { return }
        let frame = mode == .pill ? pillWindow.frame : window.frame
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: Layout.key(for: mode))
    }

    private func savedFrame(for mode: DisplayMode) -> NSRect? {
        guard let raw = UserDefaults.standard.string(forKey: Layout.key(for: mode)) else { return nil }
        let rect = NSRectFromString(raw)
        if mode == .pill {
            guard rect.width >= 100, rect.height >= 30 else { return nil }
            return NSRect(origin: rect.origin, size: PillView.panelSize)
        }
        guard rect.width >= 280, rect.height >= 280 else { return nil }
        return rect
    }

    private func clamped(_ rect: NSRect, on screen: NSScreen?, inset: CGFloat = 8) -> NSRect {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return rect }
        let w = min(rect.width, visible.width)
        let h = min(rect.height, visible.height)
        let x = min(max(rect.origin.x, visible.minX + inset), visible.maxX - w - inset)
        let y = min(max(rect.origin.y, visible.minY + inset), visible.maxY - h - inset)
        return NSRect(x: x, y: y, width: w, height: h)
    }

    private func clampAndSavePill() {
        let inset = PillView.shadowInset
        let screen = pillWindow.screen ?? NSScreen.main
        let clampedRect = clamped(pillWindow.frame, on: screen, inset: -inset + 8)
        pillWindow.setFrameOrigin(clampedRect.origin)
        saveFrame(for: .pill)
    }

    private func positionPill(anchoredTo reference: NSRect?) {
        let inset = PillView.shadowInset
        let size = PillView.panelSize
        let screen = (reference != nil ? window.screen : pillWindow.screen) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let target: NSRect
        if let ref = reference {
            let alignRight = ref.midX >= visible.midX
            let visualX = alignRight ? (ref.maxX - PillView.capsuleWidth) : ref.minX
            let visualY = ref.maxY - PillView.capsuleHeight
            let raw = NSRect(x: visualX - inset, y: visualY - inset, width: size.width, height: size.height)
            target = clamped(raw, on: screen, inset: -inset + 8)
        } else if let stored = savedFrame(for: .pill) {
            target = clamped(stored, on: screen, inset: -inset + 8)
        } else {
            let visualX = visible.maxX - PillView.capsuleWidth - 20
            let visualY = visible.maxY - PillView.capsuleHeight - 16
            target = NSRect(x: visualX - inset, y: visualY - inset, width: size.width, height: size.height)
        }
        pillWindow.setFrame(target, display: true)
        saveFrame(for: .pill)
    }

    private func configureMainWindow(for mode: DisplayMode, animated: Bool, useSaved: Bool, anchoredTo pillVisual: NSRect? = nil) {
        let isWidget = mode == .widget
        let screen = (pillVisual != nil ? pillWindow.screen : window.screen) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let saved = useSaved ? savedFrame(for: mode) : nil
        let targetSize = saved?.size ?? (isWidget ? Layout.widgetDefault : Layout.fullDefault)

        let target: NSRect
        if let anchor = pillVisual {
            let alignRight = anchor.midX >= visible.midX
            let alignTop = anchor.midY >= visible.midY
            let x = alignRight ? (anchor.maxX - targetSize.width) : anchor.minX
            let y = alignTop ? (anchor.maxY - targetSize.height) : anchor.minY
            target = clamped(NSRect(x: x, y: y, width: targetSize.width, height: targetSize.height), on: screen)
        } else if let stored = saved {
            target = clamped(stored, on: screen)
        } else if animated {
            let raw = NSRect(x: window.frame.maxX - targetSize.width, y: window.frame.maxY - targetSize.height,
                             width: targetSize.width, height: targetSize.height)
            target = clamped(raw, on: screen)
        } else if isWidget {
            target = NSRect(x: visible.maxX - targetSize.width - 20,
                            y: visible.maxY - targetSize.height - 20,
                            width: targetSize.width, height: targetSize.height)
        } else {
            target = NSRect(x: visible.midX - targetSize.width / 2,
                            y: visible.midY - targetSize.height / 2,
                            width: targetSize.width, height: targetSize.height)
        }

        isTransitioning = true
        window.minSize = NSSize(width: min(window.minSize.width, isWidget ? Layout.widgetMin.width : Layout.fullMin.width),
                                height: min(window.minSize.height, isWidget ? Layout.widgetMin.height : Layout.fullMin.height))
        window.maxSize = NSSize(width: max(window.maxSize.width, isWidget ? Layout.widgetMax.width : Layout.fullMax.width),
                                height: max(window.maxSize.height, isWidget ? Layout.widgetMax.height : Layout.fullMax.height))
        window.standardWindowButton(.zoomButton)?.isEnabled = !isWidget
        window.setFrame(target, display: true, animate: animated)
        window.minSize = isWidget ? Layout.widgetMin : Layout.fullMin
        window.maxSize = isWidget ? Layout.widgetMax : Layout.fullMax
        isTransitioning = false
        if useSaved { saveFrame(for: mode) }
    }

    private func transition(from: DisplayMode, to: DisplayMode, animated: Bool) {
        if from != .pill { saveFrame(for: from) }
        if to == .pill {
            if monitor.notchEnabled {
                window.orderOut(nil)
                notch.collapse()
                return
            }
            let ref = window.isVisible ? window.frame : nil
            positionPill(anchoredTo: ref)
            window.orderOut(nil)
            pillWindow.orderFrontRegardless()
            return
        }
        let pillVisual: NSRect? = (from == .pill && pillWindow.isVisible)
            ? pillWindow.frame.insetBy(dx: PillView.shadowInset, dy: PillView.shadowInset)
            : nil
        pillWindow.orderOut(nil)
        configureMainWindow(for: to, animated: animated && from != .pill, useSaved: true, anchoredTo: pillVisual)
        monitor.applyPin()
        show()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                             withCompletionHandler handler: @escaping () -> Void) {
        let runID = response.notification.request.content.userInfo["runID"] as? String
        Task { @MainActor in
            if let runID, !runID.isEmpty {
                self.monitor.openSession(byID: runID)
            } else if self.monitor.notchEnabled {
                self.notch.open(lock: true)
            } else {
                if self.monitor.mode == .pill { self.monitor.setMode(.widget) }
                self.show()
            }
            handler()
        }
    }

    @objc func show() {
        if monitor.mode == .pill {
            if monitor.notchEnabled {
                notch.open(lock: true)
                return
            }
            if !pillWindow.isVisible { positionPill(anchoredTo: nil) }
            pillWindow.orderFrontRegardless()
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if window.isVisible {
            show()
        } else {
            showWidget()
        }
        return true
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            if popover.isShown { popover.performClose(nil) }
            menuItem.menu = statusMenu
            menuItem.button?.performClick(nil)
            menuItem.menu = nil
            return
        }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    @objc private func settings() { openPanelInWindow(.settings) }
    @objc private func toggleDemo() { monitor.toggleDemo() }
    @objc private func toggleNotch() { monitor.notchEnabled.toggle() }
    @objc private func toggleDockIcon() { monitor.hideDockIcon.toggle() }
    @objc private func toggleLoginItem() { monitor.setLaunchAtLogin(!monitor.launchAtLogin) }
    @objc private func toggleCompact() { monitor.toggleCompact() }
    @objc private func showPill() {
        if monitor.notchEnabled {
            window.orderOut(nil)
            notch.collapse()
        } else {
            monitor.setMode(.pill)
            show()
        }
    }
    @objc private func showWidget() {
        if monitor.mode == .widget {
            configureMainWindow(for: .widget, animated: false, useSaved: true)
            show()
        } else {
            monitor.setMode(.widget)
        }
    }
    @objc private func showFull() {
        if monitor.mode == .full {
            configureMainWindow(for: .full, animated: false, useSaved: true)
            show()
        } else {
            monitor.setMode(.full)
        }
    }
    @objc private func refresh() { Task { await monitor.refresh(forceUsage: true) } }

    private func installMenus() {
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = bar.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: name)
            item.submenu = menu
            return menu
        }
        let app = submenu("Agent Pulse")
        app.addItem(withTitle: "连接与提醒…", action: #selector(settings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "切换演示模式", action: #selector(toggleDemo), keyEquivalent: "d").target = self
        app.addItem(withTitle: "开关顶部灵动刘海", action: #selector(toggleNotch), keyEquivalent: "n").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 Agent Pulse", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 Agent Pulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let panel = submenu("窗口")
        panel.addItem(withTitle: "收起到刘海 / 迷你胶囊", action: #selector(showPill), keyEquivalent: "1").target = self
        panel.addItem(withTitle: "独立桌面小组件", action: #selector(showWidget), keyEquivalent: "2").target = self
        panel.addItem(withTitle: "完整面板", action: #selector(showFull), keyEquivalent: "3").target = self
        panel.addItem(.separator())
        panel.addItem(withTitle: "切换小组件 / 完整面板", action: #selector(toggleCompact), keyEquivalent: "\\").target = self
        panel.addItem(withTitle: "刷新", action: #selector(refresh), keyEquivalent: "r").target = self
        panel.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        panel.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar

        menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu = NSMenu()
        statusMenu.delegate = self
        if let button = menuItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        monitor.didChange = { [weak self] in self?.status() }
        status()
    }

    private func status() {
        guard let button = menuItem.button else { return }
        let alert = monitor.waiting > 0 || !monitor.risks.isEmpty
        let icon = alert ? "exclamationmark.circle.fill" : (monitor.pending > 0 ? "checkmark.circle.fill" : "waveform")
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: "Agent Pulse")
        button.imagePosition = .imageLeading
        let codexPct = monitor.primaryQuota(.codex).remaining.map(ClockText.percent)
        let agPct = monitor.primaryQuota(.antigravity).remaining.map(ClockText.percent)
        let quotaText = [codexPct, agPct].compactMap { $0 }.joined(separator: "/")
        let waitingCount = monitor.waiting
        let unreadCount = monitor.unread.count
        var pendingParts: [String] = []
        if waitingCount > 0 { pendingParts.append("!\(waitingCount)") }
        if unreadCount > 0 { pendingParts.append("✓\(unreadCount)") }
        let pendingText = pendingParts.isEmpty ? "" : " " + pendingParts.joined(separator: " ")
        let quotaSuffix = quotaText.isEmpty ? "" : " · \(quotaText)"
        button.title = " \(monitor.running)\(pendingText)\(quotaSuffix)" + (monitor.demo ? " · 演示" : "")
        let details = Provider.allCases.map { monitor.quotaDescription($0) }.joined(separator: "  /  ")
        var statusParts = ["\(monitor.running) 项进行中"]
        if waitingCount > 0 { statusParts.append("\(waitingCount) 项待确认") }
        if unreadCount > 0 { statusParts.append("\(unreadCount) 项待查看") }
        if waitingCount == 0 && unreadCount == 0 { statusParts.append("0 项待处理") }
        button.toolTip = "左键弹出小组件 · 右键更多选项\n\(statusParts.joined(separator: "，"))\n\(details)"
        NSApp.dockTile.badgeLabel = (monitor.hideDockIcon || monitor.pending == 0 || monitor.demo) ? nil : String(monitor.pending)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let notchItem = menu.addItem(withTitle: "顶部灵动刘海", action: #selector(toggleNotch), keyEquivalent: "n")
        notchItem.target = self
        notchItem.state = monitor.notchEnabled ? .on : .off
        let dockItem = menu.addItem(withTitle: "隐藏 Dock 图标（仅菜单栏）", action: #selector(toggleDockIcon), keyEquivalent: "")
        dockItem.target = self
        dockItem.state = monitor.hideDockIcon ? .on : .off
        let loginItem = menu.addItem(withTitle: "开机自动启动", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = monitor.launchAtLogin ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "打开独立小组件", action: #selector(showWidget), keyEquivalent: "2").target = self
        menu.addItem(withTitle: "打开完整面板", action: #selector(showFull), keyEquivalent: "3").target = self
        if !monitor.notchEnabled {
            menu.addItem(withTitle: "切换为悬浮迷你胶囊", action: #selector(showPill), keyEquivalent: "1").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: monitor.demo ? "退出演示模式" : "切换演示模式", action: #selector(toggleDemo), keyEquivalent: "d").target = self
        menu.addItem(withTitle: "立即刷新", action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "连接与提醒…", action: #selector(settings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Agent Pulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func renderIcon(to path: String) {
        let renderer = ImageRenderer(content: ZStack {
            RoundedRectangle(cornerRadius: 194, style: .continuous)
                .fill(LinearGradient(colors: [.white, Color(0xE5F1FF)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 832, height: 832).shadow(color: .black.opacity(0.20), radius: 24, y: 21)
            PulseMark().frame(width: 708, height: 708).shadow(color: .shadowInk.opacity(0.16), radius: 20, y: 16)
        }.frame(width: 1024, height: 1024))
        if let image = renderer.cgImage {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
