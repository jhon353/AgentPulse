import AppKit
import SwiftUI
import PulseCore

struct NotchToast: Equatable {
    enum Kind: Equatable { case completed, waiting }
    let kind: Kind
    let run: AgentRun
}

struct NotchGeometry {
    let screenFrame: NSRect
    let notchCenterX: CGFloat
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasPhysicalNotch: Bool

    static func detect() -> NotchGeometry {
        let notched = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
        let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero })
        let screen = notched ?? primary ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1512, height: 982)
        if let s = notched {
            let notchHeight = max(s.safeAreaInsets.top, 30)
            if let left = s.auxiliaryTopLeftArea,
               let right = s.auxiliaryTopRightArea,
               right.minX > left.maxX {
                let width = right.minX - left.maxX
                let center = (left.maxX + right.minX) / 2
                if width >= 80, width <= frame.width * 0.5, center >= frame.minX, center <= frame.maxX {
                    return NotchGeometry(
                        screenFrame: frame,
                        notchCenterX: center,
                        notchWidth: width,
                        notchHeight: notchHeight,
                        hasPhysicalNotch: true
                    )
                }
            }
            return NotchGeometry(
                screenFrame: frame,
                notchCenterX: frame.midX,
                notchWidth: 185,
                notchHeight: notchHeight,
                hasPhysicalNotch: true
            )
        }
        let rawMenuBar = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 0
        let barHeight: CGFloat = (rawMenuBar >= 22 && rawMenuBar <= 40) ? rawMenuBar : 30
        return NotchGeometry(
            screenFrame: frame,
            notchCenterX: frame.midX,
            notchWidth: 168,
            notchHeight: barHeight,
            hasPhysicalNotch: false
        )
    }

    var leftWingWidth: CGFloat { 104 }
    var rightWingWidth: CGFloat { 104 }
    var collapsedBodyWidth: CGFloat { leftWingWidth + notchWidth + rightWingWidth }
    var toastBodyWidth: CGFloat { max(collapsedBodyWidth, 424) }
    var toastHeight: CGFloat { notchHeight + 62 }
    var expandedBodyWidth: CGFloat { max(436, notchWidth + 252) }
    var expandedHeight: CGFloat { 496 }
    var closedEarRadius: CGFloat { 8 }
    var openEarRadius: CGFloat { 13 }

    private func even(_ value: CGFloat) -> CGFloat {
        ceil(value / 2) * 2
    }

    /// Keep a constant horizontal panel width across collapsed/toast/expanded states so
    /// the window's minX never shifts left during expansion (eliminating horizontal slide).
    var panelWidth: CGFloat {
        even(max(
            collapsedBodyWidth + closedEarRadius * 2 + 4,
            max(toastBodyWidth + openEarRadius * 2 + 80,
                expandedBodyWidth + openEarRadius * 2 + 104)
        ))
    }

    var collapsedPanelFrame: NSRect {
        let w = panelWidth
        let h = notchHeight + 2
        return NSRect(x: round(notchCenterX - w / 2), y: screenFrame.maxY - h, width: w, height: h)
    }

    var toastPanelFrame: NSRect {
        let w = panelWidth
        let h = toastHeight + 48
        return NSRect(x: round(notchCenterX - w / 2), y: screenFrame.maxY - h, width: w, height: h)
    }

    var expandedPanelFrame: NSRect {
        let w = panelWidth
        let h = expandedHeight + 60
        return NSRect(x: round(notchCenterX - w / 2), y: screenFrame.maxY - h, width: w, height: h)
    }

    var expandedVisibleFrame: NSRect {
        let w = even(expandedBodyWidth + openEarRadius * 2)
        let h = expandedHeight
        return NSRect(x: round(notchCenterX - w / 2), y: screenFrame.maxY - h, width: w, height: h)
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchController: ObservableObject {
    @Published var isOpen = false
    @Published var isLocked = false
    @Published var toast: NotchToast?
    @Published var geometry = NotchGeometry.detect()

    private var panel: NotchPanel?
    private var openWork: DispatchWorkItem?
    private var openAnimWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var shrinkWork: DispatchWorkItem?
    private var toastWork: DispatchWorkItem?
    private var toastAnimWork: DispatchWorkItem?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var hovering = false
    private var suppressHoverOpenUntil: Date = .distantPast

    func attach(
        monitor: Monitor,
        onOpenFull: @escaping () -> Void,
        onOpenPanel: @escaping (Monitor.Panel) -> Void,
        onExitNotch: @escaping () -> Void
    ) {
        if panel != nil {
            refreshGeometry()
            panel?.orderFrontRegardless()
            return
        }
        geometry = NotchGeometry.detect()
        let root = NotchView(
            monitor: monitor,
            controller: self,
            onOpenFull: onOpenFull,
            onOpenPanel: onOpenPanel,
            onExitNotch: onExitNotch
        )
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "zh_CN"))

        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.safeAreaRegions = []

        let p = NotchPanel(
            contentRect: geometry.collapsedPanelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.contentView = host
        p.orderFrontRegardless()
        panel = p

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshGeometry() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshGeometry() }
        }
    }

    func hide() {
        cancelTimers()
        removeClickMonitors()
        isOpen = false
        isLocked = false
        toast = nil
        hovering = false
        suppressHoverOpenUntil = .distantPast
        panel?.orderOut(nil)
    }

    func suppressHoverOpen(for duration: TimeInterval = 0.75) {
        openWork?.cancel()
        openAnimWork?.cancel()
        let deadline = Date().addingTimeInterval(duration)
        if deadline > suppressHoverOpenUntil {
            suppressHoverOpenUntil = deadline
        }
    }

    private func setPanelFrame(_ target: NSRect, display: Bool) {
        guard let panel, panel.frame != target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(target, display: display)
        panel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    func refreshGeometry() {
        geometry = NotchGeometry.detect()
        let target = isOpen ? geometry.expandedPanelFrame : (toast != nil ? geometry.toastPanelFrame : geometry.collapsedPanelFrame)
        setPanelFrame(target, display: true)
    }

    func showToast(for run: AgentRun, kind: NotchToast.Kind) {
        guard panel != nil, !isOpen else { return }
        // Keep an active waiting toast from being overwritten by a lower-priority completion toast.
        if kind == .completed, toast?.kind == .waiting { return }
        toastWork?.cancel()
        toastAnimWork?.cancel()
        openWork?.cancel()
        openAnimWork?.cancel()
        shrinkWork?.cancel()
        let needsResize = panel?.frame != geometry.toastPanelFrame
        if needsResize {
            setPanelFrame(geometry.toastPanelFrame, display: true)
        }
        panel?.orderFrontRegardless()
        let animate = { [weak self] in
            guard let self, !self.isOpen else { return }
            withAnimation(.spring(duration: 0.38, bounce: 0.16)) {
                self.toast = NotchToast(kind: kind, run: run)
            }
        }
        if needsResize {
            let work = DispatchWorkItem(block: animate)
            toastAnimWork = work
            DispatchQueue.main.async(execute: work)
        } else {
            animate()
        }
        scheduleToastDismiss(after: kind == .waiting ? 8.0 : 5.5)
    }

    func reconcileToast(with runs: [AgentRun]) {
        guard let active = toast else { return }
        guard let updated = runs.first(where: { $0.id == active.run.id }) else { return }
        if active.kind == .waiting && updated.status != .waiting {
            dismissToast()
        } else if active.run.summary != updated.summary || active.run.title != updated.title || active.run.contextUsage != updated.contextUsage {
            toast = NotchToast(kind: active.kind, run: updated)
        }
    }

    private func scheduleToastDismiss(after delay: TimeInterval) {
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen, !self.hovering else { return }
            self.dismissToast()
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func dismissToast(suppressHover: Bool = false) {
        toastWork?.cancel()
        toastAnimWork?.cancel()
        openWork?.cancel()
        openAnimWork?.cancel()
        if suppressHover {
            hovering = false
            suppressHoverOpen(for: 0.75)
        }
        guard toast != nil else { return }
        withAnimation(.spring(duration: 0.28, bounce: 0.05)) {
            toast = nil
        }
        guard !isOpen else { return }
        let shrink = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen, self.toast == nil else { return }
            self.setPanelFrame(self.geometry.collapsedPanelFrame, display: true)
        }
        shrinkWork = shrink
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: shrink)
    }

    func hoverChanged(_ inside: Bool) {
        hovering = inside
        if inside {
            closeWork?.cancel()
            shrinkWork?.cancel()
            if toast != nil {
                // Keep toast visible while hovering so the user can read or click "前往"/"去处理"
                // without triggering an unwanted notch expansion.
                toastWork?.cancel()
                openWork?.cancel()
                return
            }
            guard !isOpen else { return }
            guard Date() >= suppressHoverOpenUntil else { return }
            openWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.hovering, !self.isOpen, self.toast == nil else { return }
                guard Date() >= self.suppressHoverOpenUntil else { return }
                self.open(lock: false)
            }
            openWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
        } else {
            openWork?.cancel()
            if let pendingAnim = openAnimWork, !isOpen, !isLocked {
                pendingAnim.cancel()
                openAnimWork = nil
                if toast == nil {
                    setPanelFrame(geometry.collapsedPanelFrame, display: true)
                }
            }
            if toast != nil && !isOpen {
                scheduleToastDismiss(after: 1.5)
                return
            }
            guard isOpen, !isLocked else { return }
            scheduleClose(delay: 0.28)
        }
    }

    func open(lock: Bool) {
        cancelTimers()
        if lock { isLocked = true }
        if !isOpen {
            let needsResize = panel?.frame != geometry.expandedPanelFrame
            if needsResize {
                setPanelFrame(geometry.expandedPanelFrame, display: true)
            }
            panel?.orderFrontRegardless()
            let animate = { [weak self] in
                guard let self else { return }
                guard self.isLocked || self.hovering else {
                    if self.toast == nil {
                        self.setPanelFrame(self.geometry.collapsedPanelFrame, display: true)
                    }
                    return
                }
                withAnimation(.spring(duration: 0.40, bounce: 0.14)) {
                    self.toast = nil
                    self.isOpen = true
                }
            }
            if needsResize {
                let work = DispatchWorkItem(block: animate)
                openAnimWork = work
                DispatchQueue.main.async(execute: work)
            } else {
                animate()
            }
        } else {
            toast = nil
        }
        installClickMonitors()
    }

    func toggleLock() {
        if !isOpen {
            open(lock: true)
            return
        }
        isLocked.toggle()
        if !isLocked && !hovering {
            scheduleClose(delay: 0.22)
        }
    }

    func collapse() {
        cancelTimers()
        removeClickMonitors()
        isLocked = false
        hovering = false
        suppressHoverOpen(for: 0.55)
        guard isOpen else {
            if toast == nil {
                setPanelFrame(geometry.collapsedPanelFrame, display: true)
            }
            return
        }
        withAnimation(.spring(duration: 0.30, bounce: 0.04)) {
            isOpen = false
        }
        let shrink = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen, self.toast == nil else { return }
            self.setPanelFrame(self.geometry.collapsedPanelFrame, display: true)
        }
        shrinkWork = shrink
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34, execute: shrink)
    }

    private func scheduleClose(delay: TimeInterval) {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering, !self.isLocked else { return }
            self.collapse()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelTimers() {
        openWork?.cancel()
        openWork = nil
        openAnimWork?.cancel()
        openAnimWork = nil
        closeWork?.cancel()
        closeWork = nil
        shrinkWork?.cancel()
        shrinkWork = nil
        toastWork?.cancel()
        toastWork = nil
        toastAnimWork?.cancel()
        toastAnimWork = nil
    }

    private func installClickMonitors() {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isOpen else { return }
                    if !self.geometry.expandedVisibleFrame.contains(NSEvent.mouseLocation) {
                        self.collapse()
                    }
                }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, self.isOpen, event.window === self.panel else { return event }
                if !self.geometry.expandedVisibleFrame.contains(NSEvent.mouseLocation) {
                    self.collapse()
                    return nil
                }
                return event
            }
        }
    }

    private func removeClickMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localClickMonitor {
            NSEvent.removeMonitor(m)
            localClickMonitor = nil
        }
    }
}

struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let topR = min(topCornerRadius, rect.width * 0.25, rect.height * 0.45)
        let botR = min(bottomCornerRadius, (rect.width - topR * 2) * 0.45, rect.height * 0.5)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + topR, y: rect.minY + topR),
            control: CGPoint(x: rect.minX + topR, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: rect.minX + topR, y: rect.maxY - botR))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + topR + botR, y: rect.maxY),
            control: CGPoint(x: rect.minX + topR, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - topR - botR, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - topR, y: rect.maxY - botR),
            control: CGPoint(x: rect.maxX - topR, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - topR, y: rect.minY + topR))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - topR, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var controller: NotchController
    var onOpenFull: () -> Void
    var onOpenPanel: (Monitor.Panel) -> Void
    var onExitNotch: () -> Void = {}

    @State private var filter: Provider?
    @State private var expandedRun: String?
    @State private var folded: Set<TaskSection> = TaskSection.defaultFolded
    @State private var limit = 5
    @State private var scrollToWaitingTrigger = 0
    @Namespace private var order
    @Namespace private var filterSlide
    @Namespace private var quotaSlide
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var geo: NotchGeometry { controller.geometry }
    private var open: Bool { controller.isOpen }

    private var records: [AgentRun] {
        monitor.runs.filter { filter == nil || $0.provider == filter }
    }

    private var waitingRuns: [AgentRun] {
        records.filter { monitor.isWaiting($0) }
    }

    private var unreadRuns: [AgentRun] {
        records.filter { $0.status == .completed && monitor.unread.contains($0.completionKey) }
    }

    var body: some View {
        let activeToast = open ? nil : controller.toast
        let hasToast = activeToast != nil
        let toastTint: Color = activeToast?.kind == .waiting ? Color(0xF5A84B) : Color(0x37D39B)
        let topR = (open || hasToast) ? geo.openEarRadius : geo.closedEarRadius
        let botR: CGFloat = open ? 24 : (hasToast ? 18 : 11)
        let bodyW = open ? geo.expandedBodyWidth : (hasToast ? geo.toastBodyWidth : geo.collapsedBodyWidth)
        let totalW = bodyW + topR * 2
        let totalH = open ? geo.expandedHeight : (hasToast ? geo.toastHeight : geo.notchHeight)
        let headerH = max(geo.notchHeight, 34)
        let shape = NotchShape(topCornerRadius: topR, bottomCornerRadius: botR)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(
                        LinearGradient(
                            colors: [Color.black, (open || hasToast) ? Color(0x0B0D13) : Color.black],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(
                        color: .black.opacity(open ? 0.28 : (hasToast ? 0.24 : 0)),
                        radius: open ? 14 : (hasToast ? 10 : 0),
                        y: open ? 6 : (hasToast ? 4 : 0)
                    )

                ZStack(alignment: .top) {
                    if open {
                        VStack(spacing: 0) {
                            openHeader
                                .frame(width: geo.expandedBodyWidth, height: headerH)
                            openContent
                                .frame(width: geo.expandedBodyWidth, height: geo.expandedHeight - headerH)
                        }
                        .transition(.opacity)
                    } else {
                        VStack(spacing: 0) {
                            closedBar
                                .frame(width: geo.collapsedBodyWidth, height: geo.notchHeight)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    controller.open(lock: true)
                                }
                            if let toast = activeToast {
                                toastBar(toast)
                                    .frame(width: geo.toastBodyWidth, height: 62)
                                    .transition(.opacity)
                            }
                        }
                    }
                }
                .frame(width: totalW, height: totalH, alignment: .top)
                .clipShape(shape)

                if open || hasToast {
                    shape
                        .stroke(hasToast ? toastTint.opacity(0.45) : Color.white.opacity(0.10), lineWidth: hasToast ? 1 : 0.75)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: totalW, height: totalH)
            .onHover { inside in
                controller.hoverChanged(inside)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: filter) { _, _ in
            limit = 5
            expandedRun = nil
        }
        .onChange(of: monitor.dismissedWaiting) { _, dismissed in
            if let active = controller.toast, active.kind == .waiting, dismissed.contains(active.run.waitingKey) {
                controller.dismissToast()
            }
        }
    }

    private func toastBar(_ toast: NotchToast) -> some View {
        let run = toast.run
        let isWaiting = toast.kind == .waiting
        let accent = isWaiting ? Color(0xF5A84B) : Color(0x37D39B)
        let preview = run.previewText
        let shouldCompact = !isWaiting && monitor.needsCompaction(run)
        let compactCopied = monitor.lastCompactedRunID == run.id

        return HStack(spacing: 8) {
            Button {
                controller.open(lock: true)
            } label: {
                HStack(spacing: 8) {
                    ToolGlyph(provider: run.provider, size: 16)
                        .frame(width: 28, height: 28)
                        .background(accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: isWaiting ? "hand.raised.fill" : "checkmark.circle.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(accent)
                            Text(isWaiting ? "\(run.provider.name) 等待你确认" : "\(run.provider.name) 任务已完成")
                                .font(.round(10.5, .semibold))
                                .foregroundStyle(accent)
                                .fixedSize()
                            Text("· \(run.title)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.72))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if !preview.isEmpty {
                            Text(preview)
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(Press())

            VStack(alignment: .trailing, spacing: 5) {
                HStack(spacing: 5) {
                    Button {
                        controller.dismissToast(suppressHover: true)
                        monitor.openSession(for: run)
                    } label: {
                        HStack(spacing: 3) {
                            Text(isWaiting ? "去处理" : "前往")
                                .font(.round(11, .semibold))
                            Image(systemName: "arrow.up.forward")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .frame(width: shouldCompact ? 59 : nil, height: 23)
                        .padding(.horizontal, shouldCompact ? 0 : 9)
                        .background(accent, in: Capsule())
                    }
                    .buttonStyle(Press())
                    .help(run.openActionHelp)

                    if isWaiting {
                        Button {
                            controller.dismissToast(suppressHover: true)
                            monitor.dismissWaiting([run])
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(accent)
                                .frame(width: 22, height: 22)
                                .background(accent.opacity(0.22), in: Circle())
                        }
                        .buttonStyle(Press())
                        .help("已处理，忽略此待确认")
                    }

                    Button {
                        controller.dismissToast(suppressHover: true)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .frame(width: 20, height: 20)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(Press())
                    .help("关闭提醒")
                }

                if shouldCompact, let usage = run.contextUsage {
                    ContextCompactBadge(
                        run: run,
                        usage: usage,
                        threshold: monitor.compactThreshold,
                        copied: compactCopied,
                        dark: true,
                        height: 20,
                        targetWidth: 84
                    ) {
                        controller.suppressHoverOpen(for: 1.0)
                        monitor.triggerCompaction(for: run) {
                            controller.dismissToast(suppressHover: true)
                        }
                    }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 13)
    }

    private var closedBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if monitor.running > 0 {
                    HStack(spacing: 4) {
                        Wave(compact: true, tint: Color(0x6BA4FF))
                        Text("\(monitor.running)")
                            .font(.round(11.5, .bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(Color(0x6BA4FF))
                    .padding(.horizontal, 6.5)
                    .frame(height: 20)
                    .background(Color(0x3978EC).opacity(0.24), in: Capsule())
                } else {
                    HStack(spacing: 3.5) {
                        Circle().fill(Color.white.opacity(0.35)).frame(width: 5, height: 5)
                        Text("0")
                            .font(.round(11, .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }

                if monitor.pending > 0 {
                    let hasWaiting = monitor.waiting > 0
                    let tint = hasWaiting ? Color(0xF5A84B) : Color(0x37D39B)
                    let helpText = hasWaiting
                        ? "\(monitor.waiting) 项待确认" + (monitor.unread.isEmpty ? "" : "，\(monitor.unread.count) 项完成待处理")
                        : "\(monitor.unread.count) 项完成待处理"
                    HStack(spacing: 3.5) {
                        Image(systemName: hasWaiting ? "hand.raised.fill" : "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("\(monitor.pending)")
                            .font(.round(11.5, .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6.5)
                    .frame(height: 20)
                    .background(tint.opacity(hasWaiting ? 0.26 : 0.22), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(hasWaiting ? Color(0xF5A84B).opacity(0.55) : .clear, lineWidth: 0.75)
                    )
                    .help(helpText)
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                        Text("0")
                            .font(.round(11, .medium))
                    }
                    .foregroundStyle(Color.white.opacity(0.42))
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .frame(width: geo.leftWingWidth)

            Color.clear.frame(width: geo.notchWidth)

            HStack(spacing: 7) {
                ForEach(Provider.allCases) { provider in
                    let info = monitor.primaryQuota(provider)
                    HStack(spacing: 3.5) {
                        ToolGlyph(provider: provider, size: 12)
                        Text(info.remaining.map(ClockText.percent) ?? "—")
                            .font(.round(11.5, info.atRisk ? .bold : .semibold))
                            .monospacedDigit()
                            .foregroundStyle(
                                info.atRisk ? Color(0xF7B155) :
                                    (info.stale || info.remaining == nil ? Color.white.opacity(0.45) : Color.white.opacity(0.92))
                            )
                    }
                    .fixedSize().help(monitor.quotaDescription(provider))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .frame(width: geo.rightWingWidth)
        }
    }

    private var openHeader: some View {
        let sideWidth = max((geo.expandedBodyWidth - geo.notchWidth) / 2, 118)
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    PulseMark().frame(width: 16, height: 16)
                    if monitor.demo {
                        Circle()
                            .fill(Color(0xF7B155))
                            .frame(width: 5.5, height: 5.5)
                            .overlay(Circle().stroke(Color.black, lineWidth: 1))
                            .offset(x: 1, y: 1)
                    }
                }
                Text("Agent Pulse")
                    .font(.round(12, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .frame(width: sideWidth)

            Color.clear.frame(width: geo.notchWidth)

            HStack(spacing: 4) {
                Spacer(minLength: 0)
                notchIcon(
                    symbol: controller.isLocked ? "pin.fill" : "pin",
                    help: controller.isLocked ? "取消固定展开" : "固定展开",
                    active: controller.isLocked
                ) {
                    controller.toggleLock()
                }
                notchIcon(symbol: "arrow.clockwise", help: "刷新任务和额度") {
                    Task { await monitor.refresh(forceUsage: true) }
                }
                notchIcon(symbol: "arrow.up.left.and.arrow.down.right", help: "打开完整面板") {
                    controller.collapse()
                    onOpenFull()
                }
                notchIcon(symbol: "chevron.up", help: "收起到刘海") {
                    controller.collapse()
                }
            }
            .padding(.trailing, 12)
            .frame(width: sideWidth)
        }
    }

    private func notchIcon(symbol: String, help: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? Color(0x6BA4FF) : Color.white.opacity(0.72))
                .frame(width: 22, height: 22)
                .background(active ? Color(0x3978EC).opacity(0.24) : Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(Press())
        .help(help)
    }

    private var openContent: some View {
        VStack(spacing: 0) {
            // 1. Primary: Task Filter & Active / Pending Task Feed
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach([nil, Provider.codex, Provider.antigravity], id: \.self) { item in
                        let selected = filter == item
                        Button {
                            withAnimation(reduced ? nil : .spring(duration: 0.30, bounce: 0.16)) {
                                filter = item
                            }
                        } label: {
                            Text(item?.name ?? "全部")
                                .font(.round(11, selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : Color.white.opacity(0.58))
                                .padding(.horizontal, 10)
                                .frame(height: 22)
                                .background {
                                    if selected {
                                        Capsule().fill(Color.white.opacity(0.16))
                                            .matchedGeometryEffect(id: "notchFilter", in: filterSlide)
                                    }
                                }
                        }
                        .buttonStyle(Press())
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.06), in: Capsule())

                Spacer(minLength: 4)

                if !waitingRuns.isEmpty {
                    Button {
                        withAnimation(reduced ? nil : .spring(duration: 0.30, bounce: 0.12)) {
                            _ = folded.remove(.waiting)
                        }
                        scrollToWaitingTrigger += 1
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "hand.raised.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("\(waitingRuns.count) 项待确认")
                                .font(.round(10.5, .semibold))
                        }
                        .foregroundStyle(Color(0xF5A84B))
                        .padding(.horizontal, 8.5)
                        .frame(height: 22)
                        .background(Color(0xF5A84B).opacity(0.20), in: Capsule())
                        .overlay(Capsule().stroke(Color(0xF5A84B).opacity(0.45), lineWidth: 0.75))
                    }
                    .buttonStyle(Press())
                    .help("展开并定位待确认任务")
                } else if !unreadRuns.isEmpty {
                    Button {
                        monitor.acknowledge(unreadRuns)
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(Color(0x37D39B)).frame(width: 5, height: 5)
                            Text("\(unreadRuns.count) 待处理 · 已读")
                                .font(.round(10.5, .semibold))
                        }
                        .foregroundStyle(Color(0x37D39B))
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color(0x37D39B).opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(Press())
                } else {
                    let count = records.filter { $0.status == .running }.count
                    Text(count > 0 ? "\(count) 项进行中" : "近 7 天")
                        .font(.round(11, .medium))
                        .foregroundStyle(count > 0 ? Color(0x6BA4FF) : Color.white.opacity(0.5))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        if monitor.synced == nil && !monitor.demo {
                            darkEmpty("正在读取本地会话", "arrow.triangle.2.circlepath")
                        } else if records.isEmpty {
                            darkEmpty("近 7 天没有会话", "tray")
                        } else {
                            ForEach(TaskSection.allCases, id: \.self) { group in
                                let list = group.items(from: records, unread: monitor.unread, dismissedWaiting: monitor.dismissedWaiting)
                                if !list.isEmpty || group == .running {
                                    darkSection(group, list)
                                        .id(group)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .animation(reduced ? nil : .spring(duration: 0.38, bounce: 0.12), value: records.map { $0.id + $0.status.rawValue } + Array(monitor.unread).sorted() + Array(monitor.dismissedWaiting).sorted())
                }
                .onChange(of: scrollToWaitingTrigger) { _, _ in
                    withAnimation(reduced ? nil : .smooth(duration: 0.24)) {
                        proxy.scrollTo(TaskSection.waiting, anchor: .top)
                    }
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 14)

            // 2. Secondary: Compact 5h & Weekly Quota Card below tasks
            darkQuotaCard
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

            darkFooter
        }
    }

    private var darkFooter: some View {
        HStack(spacing: 8) {
            Button {
                controller.collapse()
                onOpenPanel(.settings)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .semibold))
                    Text("设置")
                        .font(.round(11, .medium))
                }
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Color.white.opacity(0.06), in: Capsule())
            }
            .buttonStyle(Press())
            .help("连接与提醒设置")

            Spacer(minLength: 4)

            Button {
                onExitNotch()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.topthird.inset.filled")
                        .font(.system(size: 10, weight: .semibold))
                    Text("退出刘海模式")
                        .font(.round(11, .medium))
                }
                .foregroundStyle(Color.white.opacity(0.74))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Color.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(Press())
            .help("关闭顶部灵动刘海，仅在菜单栏安静运行 (⌘N)")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func darkEmpty(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13))
            Text(title).font(.round(12, .medium))
            Spacer()
        }
        .foregroundStyle(Color.white.opacity(0.55))
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 4)
    }

    @ViewBuilder
    private func darkSection(_ group: TaskSection, _ list: [AgentRun]) -> some View {
        let collapsed = folded.contains(group)
        let visible = group == .completed ? limit : max(limit, 10)
        let accent = darkAccent(for: group)
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(reduced ? nil : .spring(duration: 0.30, bounce: 0.12)) {
                        if collapsed { folded.remove(group) } else { folded.insert(group) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(accent).frame(width: 6, height: 6)
                        Text(group.label)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.88))
                        Text("\(list.count)")
                            .font(.round(10, .bold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 5.5)
                            .frame(height: 15)
                            .background(accent.opacity(0.18), in: Capsule())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.42))
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                    }
                }
                .buttonStyle(Press())
                .disabled(list.isEmpty)
                Spacer()
                if group == .waiting && !list.isEmpty {
                    Button("全部忽略") { monitor.dismissWaiting(list) }
                        .buttonStyle(Press())
                        .font(.round(10.5, .medium))
                        .foregroundStyle(Color(0xF5A84B))
                } else if group == .pendingReview && !list.isEmpty {
                    Button("全部已处理") { monitor.acknowledge(list) }
                        .buttonStyle(Press())
                        .font(.round(10.5, .medium))
                        .foregroundStyle(Color(0x37D39B))
                }
            }
            .frame(height: 18)
            .padding(.horizontal, 2)

            if !collapsed {
                if list.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "moon.zzz").font(.system(size: 12))
                        Text("当前没有任务在执行").font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(Color.white.opacity(0.5))
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    ForEach(list.prefix(visible)) { run in
                        darkTaskCard(run)
                            .matchedGeometryEffect(id: run.id, in: order, properties: .position)
                            .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    }
                    if list.count > visible {
                        Button("展开更多 (\(list.count - visible))") { limit = visible + 8 }
                            .buttonStyle(Press())
                            .font(.round(10.5, .medium))
                            .foregroundStyle(Color(0x6BA4FF))
                    }
                }
            }
        }
        .padding(.top, 5)
        .padding(.bottom, 5)
    }

    private func darkAccent(for group: TaskSection) -> Color {
        switch group {
        case .waiting: Color(0xF5A84B)
        case .running: Color(0x6BA4FF)
        case .pendingReview: Color(0x37D39B)
        case .completed: Color.white.opacity(0.48)
        case .stopped: Color(0xE87A78)
        case .unknown: Color.white.opacity(0.45)
        }
    }

    private func darkTaskCard(_ run: AgentRun) -> some View {
        let running = run.status == .running
        let waiting = monitor.isWaiting(run)
        let unread = monitor.unread.contains(run.completionKey)
        let isExp = expandedRun == run.id

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Button {
                    withAnimation(reduced ? nil : .spring(duration: 0.30, bounce: 0.12)) {
                        expandedRun = isExp ? nil : run.id
                    }
                } label: {
                    HStack(spacing: 9) {
                        ToolGlyph(provider: run.provider, size: 16)
                            .frame(width: 28, height: 28)
                            .background(
                                (waiting ? Color(0xF5A84B).opacity(0.22) : run.provider.tint.opacity(0.20)),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                if waiting {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color(0xF5A84B))
                                } else if unread {
                                    Circle().fill(Color(0x37D39B)).frame(width: 5, height: 5)
                                }
                                Text(run.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(isExp ? 3 : 1)
                            }
                            HStack(spacing: 4) {
                                if !run.client.isEmpty {
                                    Text(run.client)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color(0x88B4FF))
                                        .fixedSize()
                                    Text("·")
                                }
                                let label = (run.project != run.provider.name && !run.project.isEmpty) ? run.project : run.provider.name
                                Text(label).truncationMode(.middle)
                                if running && !run.detail.isEmpty {
                                    Text("·")
                                    Text(run.detail).foregroundStyle(Color(0x6BA4FF)).layoutPriority(1)
                                } else if waiting {
                                    Text("·")
                                    Text(run.detail).foregroundStyle(Color(0xF5A84B)).layoutPriority(1)
                                }
                            }
                            .font(.round(10.5))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .lineLimit(1)

                            if (unread || waiting), !run.summary.isEmpty {
                                Text(run.summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(unread ? Color(0x9EE7CB) : Color(0xFBD298))
                                    .lineLimit(isExp ? 4 : 2)
                                    .multilineTextAlignment(.leading)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Press())

                if running {
                    HStack(spacing: 5) {
                        HStack(spacing: 4.5) {
                            Wave(compact: true, tint: Color(0x6BA4FF))
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                Text(ClockText.elapsed(run.started, ctx.date))
                                    .font(.round(10.5, .semibold))
                                    .monospacedDigit()
                            }
                        }
                        .foregroundStyle(Color(0x6BA4FF))
                        .padding(.horizontal, 7)
                        .frame(height: 21)
                        .background(Color(0x3978EC).opacity(0.22), in: Capsule())

                        darkJumpButton(for: run)
                    }
                    .fixedSize()
                } else if waiting {
                    HStack(spacing: 5) {
                        Button {
                            monitor.openSession(for: run)
                            controller.collapse()
                        } label: {
                            HStack(spacing: 3) {
                                Text("去处理").font(.round(10.5, .semibold))
                                Image(systemName: "arrow.up.forward").font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .frame(height: 21)
                            .background(Color(0xF5A84B), in: Capsule())
                        }
                        .buttonStyle(Press())
                        .help(run.client == "Orca" ? "切换到 Orca 处理待确认操作" : (run.provider == .codex ? "打开 Codex 会话处理待确认操作" : "切换到 Antigravity 处理待确认操作"))

                        Button {
                            monitor.dismissWaiting([run])
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color(0xF5A84B))
                                .frame(width: 21, height: 21)
                                .background(Color(0xF5A84B).opacity(0.20), in: Circle())
                        }
                        .buttonStyle(Press())
                        .help("已处理，忽略此待确认提示")
                    }
                    .fixedSize()
                } else if unread {
                    let showCompact = monitor.needsCompaction(run)
                    VStack(alignment: .trailing, spacing: 5) {
                        HStack(spacing: 5) {
                            Button {
                                monitor.openSession(for: run)
                                controller.collapse()
                            } label: {
                                HStack(spacing: 3) {
                                    Text("前往").font(.round(10.5, .semibold))
                                    Image(systemName: "arrow.up.forward").font(.system(size: 8, weight: .bold))
                                }
                                .foregroundStyle(.black)
                                .frame(width: showCompact ? 58 : nil, height: 21)
                                .padding(.horizontal, showCompact ? 0 : 7.5)
                                .background(Color(0x37D39B), in: Capsule())
                            }
                            .buttonStyle(Press())
                            .help(run.client == "Orca" ? "切换到 Orca 并标记已处理" : (run.provider == .codex ? "打开 Codex 会话并标记已处理" : "切换到 Antigravity 并标记已处理"))

                            Button {
                                monitor.acknowledge([run])
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Color(0x37D39B))
                                    .frame(width: 21, height: 21)
                                    .background(Color(0x37D39B).opacity(0.20), in: Circle())
                            }
                            .buttonStyle(Press())
                            .help("仅标记已处理")
                        }

                        if showCompact, let usage = run.contextUsage {
                            ContextCompactBadge(
                                run: run,
                                usage: usage,
                                threshold: monitor.compactThreshold,
                                copied: monitor.lastCompactedRunID == run.id,
                                dark: true,
                                height: 20,
                                targetWidth: 84
                            ) {
                                monitor.triggerCompaction(for: run) {
                                    controller.collapse()
                                }
                            }
                        }
                    }
                    .fixedSize()
                } else {
                    VStack(alignment: .trailing, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(ClockText.ago(run.updated, now: monitor.now))
                                .font(.round(10))
                                .foregroundStyle(Color.white.opacity(0.45))
                            darkJumpButton(for: run)
                        }
                        if monitor.needsCompaction(run), let usage = run.contextUsage {
                            ContextCompactBadge(
                                run: run,
                                usage: usage,
                                threshold: monitor.compactThreshold,
                                copied: monitor.lastCompactedRunID == run.id,
                                dark: true,
                                height: 20
                            ) {
                                monitor.triggerCompaction(for: run) {
                                    controller.collapse()
                                }
                            }
                        }
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)

            if isExp {
                VStack(alignment: .leading, spacing: 5) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                    HStack(spacing: 6) {
                        Text(run.displaySource).fontWeight(.medium)
                        if !run.model.isEmpty {
                            Text("·")
                            Text(run.model)
                        }
                    }
                    if let ctxText = run.contextDetailText {
                        Text("上下文 \(ctxText)")
                    }
                    Text("开始 \(ClockText.stamp(run.started)) · 更新 \(ClockText.stamp(run.updated))")
                    if !run.summary.isEmpty && !unread && !waiting {
                        Text(run.summary)
                            .foregroundStyle(Color.white.opacity(0.82))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button {
                            controller.collapse()
                            monitor.openSession(for: run)
                        } label: {
                            Label(run.openActionTitle, systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.link)
                        if let folder = run.folder {
                            Button {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                            } label: {
                                Label("打开目录", systemImage: "folder")
                            }
                            .buttonStyle(.link)
                        }
                        if running && monitor.demo {
                            Button("模拟完成") { monitor.finishExample(run) }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                        }
                        if waiting {
                            Button("忽略此提示") { monitor.dismissWaiting([run]) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                        if unread {
                            Button("标记已处理") { monitor.acknowledge([run]) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                }
                .font(.round(10.5))
                .foregroundStyle(Color.white.opacity(0.6))
                .padding([.horizontal, .bottom], 10)
            }
        }
        .background(
            waiting
                ? Color(0xF5A84B).opacity(isExp ? 0.15 : 0.10)
                : Color.white.opacity(isExp ? 0.11 : 0.07),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    waiting ? Color(0xF5A84B).opacity(0.55) : (unread ? Color(0x37D39B).opacity(0.42) : Color.white.opacity(0.08)),
                    lineWidth: waiting ? 1 : 0.8
                )
        )
    }

    private func darkJumpButton(for run: AgentRun) -> some View {
        Button {
            monitor.openSession(for: run)
            controller.collapse()
        } label: {
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(Press())
        .help(run.openActionHelp)
    }

    private var darkQuotaCard: some View {
        let fiveHour = monitor.forecast(monitor.provider, .fiveHour)
        let weekly = monitor.forecast(monitor.provider, .weekly)
        let showFiveHour = monitor.quotaWindows.contains(.fiveHour)

        return VStack(spacing: 9) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(Provider.allCases) { p in
                        let selected = monitor.provider == p
                        let risky = WindowKind.allCases.contains { monitor.forecast(p, $0).atRisk }
                        Button {
                            monitor.provider = p
                        } label: {
                            HStack(spacing: 4.5) {
                                ToolGlyph(provider: p, size: 12)
                                Text(p.name)
                                    .font(.round(11, selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .white : Color.white.opacity(0.55))
                                if risky {
                                    Circle().fill(Color(0xF7B155)).frame(width: 4.5, height: 4.5)
                                }
                            }
                            .padding(.horizontal, 8.5)
                            .frame(height: 22)
                            .background {
                                if selected {
                                    Capsule().fill(Color.white.opacity(0.16))
                                        .matchedGeometryEffect(id: "notchQuota", in: quotaSlide)
                                }
                            }
                        }
                        .buttonStyle(Press())
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.06), in: Capsule())
                .animation(reduced ? nil : .spring(duration: 0.28, bounce: 0.14), value: monitor.provider)

                Spacer(minLength: 4)

                Button {
                    controller.collapse()
                    onOpenPanel(.explanation)
                } label: {
                    HStack(spacing: 3.5) {
                        Text("按当前速率预计")
                            .font(.round(10, .medium))
                            .lineLimit(1)
                        Image(systemName: "info.circle")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.white.opacity(0.48))
                }
                .buttonStyle(Press())
                .help("查看采样时间与详细预测依据")
            }

            HStack(spacing: 8) {
                if showFiveHour {
                    darkGaugeTile(kind: .fiveHour, forecast: fiveHour)
                    Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1, height: 34)
                }
                darkGaugeTile(kind: .weekly, forecast: weekly)
            }
            .frame(height: 46)
            .id("\(monitor.provider.rawValue)-\(showFiveHour ? 2 : 1)")
            .transition(.identity)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
        }
        .padding(10)
        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.8))
    }

    private func darkGaugeTile(kind: WindowKind, forecast: Forecast) -> some View {
        HStack(spacing: 8) {
            BreathGauge(kind: kind, remaining: forecast.remaining, stale: forecast.stale, compact: true, dark: true, fixedDiameter: 42)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(kind == .fiveHour ? "5 小时" : "每周")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                    if forecast.atRisk {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Color(0xF7B155))
                    }
                }
                Text(darkPrediction(forecast))
                    .font(.round(11.5, .semibold))
                    .foregroundStyle(
                        forecast.atRisk || forecast.remaining == 0 ? Color(0xF7B155) :
                            (forecast.untilEmpty != nil && !forecast.stale ? Color(0x37D39B) : Color.white.opacity(0.92))
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                Text(darkReset(forecast))
                    .font(.round(9.5))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(darkQuotaTooltip(kind: kind, forecast: forecast))
    }

    private func darkPrediction(_ forecast: Forecast) -> String {
        if forecast.sample == nil { return "暂无记录" }
        if forecast.stale { return "等待更新" }
        if forecast.remaining == 0 { return "已用完" }
        if forecast.sample?.reset == .distantFuture { return "尚未使用" }
        if let eta = forecast.untilEmpty {
            if !forecast.atRisk { return forecast.historical ? "估算可用至重置" : "预计可用至重置" }
            let prefix = forecast.historical ? "估算可用 " : "预计可用 "
            return prefix + ClockText.duration(eta)
        }
        if forecast.ratePerSecond == 0 { return "无消耗" }
        return "采样中"
    }

    private func darkQuotaTooltip(kind: WindowKind, forecast: Forecast) -> String {
        let label = kind == .fiveHour ? "5 小时额度" : "每周额度"
        guard let sample = forecast.sample else {
            return "\(label)：暂无当前周期记录，点击右上角查看详情"
        }
        if forecast.stale {
            return "\(label)：采样时间较早，等待获取最新余额"
        }
        if forecast.remaining == 0 {
            return "\(label)：本周期额度已用完，约 \(ClockText.duration(forecast.untilReset))后重置"
        }
        if sample.reset == .distantFuture {
            return "\(label)：本周期尚未使用，开始消耗后会记录重置时间并估算"
        }
        if let rate = forecast.ratePerSecond {
            if rate == 0 {
                return "\(label)：近期无消耗，约 \(ClockText.duration(forecast.untilReset))后重置"
            }
            let unit = kind == .weekly ? "天" : "小时"
            let perUnit = rate * (kind == .weekly ? 86400 : 3600)
            let speed = String(format: "%.1f%%/%@", perUnit, unit)
            let basis = forecast.historical ? "参考历史/本周期平均速度" : "按近期平均消耗速度"
            if let eta = forecast.untilEmpty {
                let relation = forecast.atRisk ? "早于重置" : "晚于重置"
                return "\(basis)（约 \(speed)），预计可用 \(ClockText.duration(eta))，\(relation)"
            }
        }
        if forecast.span > 0 {
            let needed = max(60, forecast.minimumSpan - forecast.span)
            return "\(label)：已连续采样 \(ClockText.duration(forecast.span))，还需约 \(ClockText.duration(needed)) 完成初次估算"
        }
        return "\(label)：正在积累采样记录，点击右上角查看预测依据"
    }

    private func darkReset(_ forecast: Forecast) -> String {
        guard let sample = forecast.sample else { return "重置未知" }
        if sample.reset == .distantFuture { return "重置待定" }
        return ClockText.duration(forecast.untilReset) + "后重置"
    }
}
