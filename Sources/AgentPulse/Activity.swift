import AppKit
import SwiftUI
import PulseCore

enum TaskSection: String, CaseIterable, Hashable {
    case waiting, running, pendingReview, completed, stopped, unknown

    static let defaultFolded: Set<TaskSection> = [.completed, .stopped, .unknown]

    var label: String {
        switch self {
        case .waiting: "待确认"
        case .running: "进行中"
        case .pendingReview: "完成待处理"
        case .completed: "已完成"
        case .stopped: "已中断"
        case .unknown: "状态未知"
        }
    }

    var color: Color {
        switch self {
        case .waiting: .apricot
        case .running: .ocean
        case .pendingReview: .jade
        case .completed: .quiet
        case .stopped: Color(0xD36462)
        case .unknown: .quiet
        }
    }

    func items(from runs: [AgentRun], unread: Set<String>, dismissedWaiting: Set<String> = []) -> [AgentRun] {
        switch self {
        case .waiting: runs.filter { $0.status == .waiting && !dismissedWaiting.contains($0.waitingKey) }
        case .running: runs.filter { $0.status == .running }
        case .pendingReview: runs.filter { $0.status == .completed && unread.contains($0.completionKey) }
        case .completed: runs.filter { $0.status == .completed && !unread.contains($0.completionKey) }
        case .stopped: runs.filter { $0.status == .stopped }
        case .unknown: runs.filter { $0.status == .unknown || ($0.status == .waiting && dismissedWaiting.contains($0.waitingKey)) }
        }
    }
}

struct Activity: View {
    @ObservedObject var monitor: Monitor
    let filter: Provider?
    @State private var search = ""
    @State private var showSearch = false
    @State private var expanded: String?
    @State private var folded: Set<TaskSection> = TaskSection.defaultFolded
    @State private var limit = 8
    @Namespace private var order
    @Environment(\.accessibilityReduceMotion) var reduced
    @FocusState private var focused: Bool
    private var matches: [AgentRun] {
        monitor.runs.filter {
            (filter == nil || $0.provider == filter) && (search.isEmpty ||
            [$0.title, $0.project, $0.provider.name, $0.client, $0.model].joined(separator: " ").localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        let records = matches
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("任务动态").font(.system(size: 22, weight: .bold))
                Spacer()
                if showSearch {
                    TextField("搜索任务、项目或模型", text: $search).textFieldStyle(.plain)
                        .focused($focused).padding(.horizontal, 13).frame(width: 190, height: 30)
                        .background(.white, in: Capsule()).onSubmit { focused = false }
                        .onExitCommand { search = ""; showSearch = false }
                        .transition(.opacity.combined(with: .scale(scale: 0.93, anchor: .trailing)))
                } else {
                    Text("近 7 天").font(.round(12)).foregroundStyle(Color.quiet)
                }
                IconControl(symbol: showSearch ? "xmark" : "magnifyingglass", help: showSearch ? "关闭搜索" : "搜索任务") {
                    withAnimation(reduced ? nil : .smooth(duration: 0.23)) {
                        showSearch.toggle()
                        search = ""
                    }
                    focused = showSearch
                }.keyboardShortcut("f", modifiers: .command)
            }.frame(height: 34).padding(.horizontal, 18).padding(.bottom, 6)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if monitor.synced == nil && !monitor.demo {
                        empty("正在读取本地会话", "首次读取需要一点时间", "arrow.triangle.2.circlepath")
                    } else if records.isEmpty {
                        empty(search.isEmpty ? "近 7 天没有会话" : "没有匹配的任务",
                              search.isEmpty ? "可在设置中检查工具连接" : "试试其他项目或模型名称", "tray")
                    } else {
                        ForEach(TaskSection.allCases, id: \.self) { group in
                            let list = group.items(from: records, unread: monitor.unread, dismissedWaiting: monitor.dismissedWaiting)
                            if !list.isEmpty || (group == .running && search.isEmpty) {
                                section(group, list)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 28)
                .animation(reduced ? nil : .spring(duration: 0.45, bounce: 0.12), value: records.map { $0.id + $0.status.rawValue } + Array(monitor.unread).sorted() + Array(monitor.dismissedWaiting).sorted())
            }
            .onChange(of: filter) { _, _ in limit = 8; expanded = nil }
        }
    }

    private func empty(_ title: String, _ subtitle: String, _ icon: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 27, weight: .light)).foregroundStyle(Color.tertiaryInk)
            Text(title).font(.round(15, .semibold))
            Text(subtitle).foregroundStyle(Color.quiet)
        }.frame(maxWidth: .infinity).frame(height: 190).surface().padding(.top, 20)
    }

    @ViewBuilder func section(_ group: TaskSection, _ list: [AgentRun]) -> some View {
        let collapsed = folded.contains(group) && search.isEmpty
        let visible = group == .completed ? limit : max(limit, 15)
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Button {
                    withAnimation(reduced ? nil : .spring(duration: 0.37, bounce: 0.12)) {
                        if collapsed { folded.remove(group) } else { folded.insert(group) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(group.color).frame(width: 8, height: 8)
                            .shadow(color: group.color.opacity(0.45), radius: 3, y: 1)
                        Text(group.label).font(.system(size: 14, weight: .semibold))
                        Text(String(list.count)).font(.round(12, .bold)).foregroundStyle(group.color)
                            .padding(.horizontal, 7).frame(height: 19).background(group.color.opacity(0.105), in: Capsule())
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.tertiaryInk)
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                    }
                }.buttonStyle(Press()).disabled(!search.isEmpty || list.isEmpty)
                Spacer()
                if group == .waiting && !list.isEmpty {
                    Button("全部忽略") { monitor.dismissWaiting(list) }
                        .buttonStyle(Press()).foregroundStyle(Color.apricot).font(.round(12, .medium))
                } else if group == .pendingReview && !list.isEmpty {
                    Button("全部已处理") { monitor.acknowledge(list) }
                        .buttonStyle(Press()).foregroundStyle(Color.jade).font(.round(12, .medium))
                }
            }.frame(height: 23).padding(.horizontal, 2)
            if !collapsed {
                if list.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "moon.zzz").font(.system(size: 17))
                        Text("当前没有任务在执行").font(.system(size: 13, weight: .medium))
                        Spacer()
                    }.foregroundStyle(Color.quiet).padding(.horizontal, 18).frame(height: 58)
                        .background(.white.opacity(0.54), in: RoundedRectangle(cornerRadius: 16))
                }
                ForEach(list.prefix(visible)) { run in
                    TaskCard(monitor: monitor, run: run, expanded: expanded == run.id) {
                        withAnimation(reduced ? nil : .spring(duration: 0.38, bounce: 0.13)) {
                            expanded = expanded == run.id ? nil : run.id
                        }
                    }.matchedGeometryEffect(id: run.id, in: order, properties: .position)
                        .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
                if list.count > visible {
                    Button("再显示 \(min(12, list.count - visible)) 条") { limit = visible + 12 }
                        .buttonStyle(Press()).foregroundStyle(Color.ocean).padding(6)
                }
            }
        }.padding(.top, 12).padding(.bottom, 10)
    }
}

extension RunStatus {
    var color: Color {
        switch self {
        case .running: .ocean
        case .completed: .jade
        case .waiting: .apricot
        case .stopped: Color(0xD36462)
        case .unknown: .quiet
        }
    }
    var icon: String {
        switch self {
        case .running: "waveform"
        case .completed: "checkmark"
        case .waiting: "hand.raised.fill"
        case .unknown: "questionmark"
        case .stopped: "stop.fill"
        }
    }
}

private struct TaskCard: View {
    @ObservedObject var monitor: Monitor
    let run: AgentRun
    let expanded: Bool
    let open: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) var reduced
    private var running: Bool { run.status == .running }
    private var waiting: Bool { monitor.isWaiting(run) }
    private var unread: Bool { monitor.unread.contains(run.completionKey) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Button(action: open) {
                    HStack(spacing: 13) {
                        ToolGlyph(provider: run.provider, size: 25)
                            .frame(width: 43, height: 43)
                            .background(LinearGradient(colors: waiting ? [Color.apricot.opacity(0.18), Color.apricot.opacity(0.06)] : [run.provider.tint.opacity(0.13), run.provider.tint.opacity(0.05)],
                                                       startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if waiting {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.apricot)
                                } else if unread {
                                    Circle().fill(Color.jade).frame(width: 6, height: 6)
                                }
                                Text(run.title).font(.system(size: 14.5, weight: .semibold))
                                    .lineLimit(expanded ? 4 : 1).truncationMode(.tail)
                            }
                            HStack(spacing: 6) {
                                Text(run.displaySource).fontWeight(.medium).fixedSize()
                                if run.project != run.provider.name && !run.project.isEmpty {
                                    Text("·")
                                    Text(run.project).truncationMode(.middle)
                                }
                                if running && !run.detail.isEmpty {
                                    Text("·")
                                    Text(run.detail).foregroundStyle(Color.ocean).layoutPriority(1)
                                } else if waiting {
                                    Text("·")
                                    Text(run.detail).foregroundStyle(Color.apricot).layoutPriority(1)
                                }
                            }.font(.round(11.5)).lineLimit(1).foregroundStyle(Color.quiet)
                            if (unread || waiting), !run.summary.isEmpty {
                                Text(run.summary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(unread ? Color.ink.opacity(0.75) : Color.apricot)
                                    .lineLimit(expanded ? 4 : 2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityHint("展开或收起任务详情")

                if running {
                    HStack(spacing: 7) {
                        HStack(spacing: 7) {
                            Wave()
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(ClockText.elapsed(run.started, context.date)).font(.round(12.5, .semibold)).monospacedDigit()
                            }
                        }.foregroundStyle(Color.ocean)
                            .padding(.horizontal, 11).frame(height: 28).background(Color.ocean.opacity(0.08), in: Capsule())
                        jumpButton
                    }.fixedSize()
                } else if waiting {
                    HStack(spacing: 7) {
                        Text(ClockText.ago(run.updated, now: monitor.now)).font(.round(12)).foregroundStyle(Color.quiet)
                        Button {
                            monitor.openSession(for: run)
                        } label: {
                            HStack(spacing: 4) {
                                Text("去处理").font(.round(11.5, .semibold))
                                Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 25)
                            .background(Color.apricot, in: Capsule())
                        }.buttonStyle(Press()).help(run.provider == .codex ? "打开 Codex 会话处理待确认操作" : "切换到 Antigravity 处理待确认操作")
                        Button {
                            monitor.dismissWaiting([run])
                        } label: {
                            Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color.apricot)
                                .frame(width: 25, height: 25)
                                .background(Color.apricot.opacity(0.14), in: Circle())
                        }.buttonStyle(Press()).help("已处理，忽略此待确认提示")
                    }.fixedSize()
                } else if unread {
                    let showCompact = monitor.needsCompaction(run)
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(ClockText.ago(run.updated, now: monitor.now)).font(.round(12)).foregroundStyle(Color.quiet)
                            Button {
                                monitor.openSession(for: run)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("前往").font(.round(11.5, .semibold))
                                    Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .frame(width: showCompact ? 62 : nil, height: 25)
                                .padding(.horizontal, showCompact ? 0 : 10)
                                .background(Color.jade, in: Capsule())
                            }.buttonStyle(Press()).help(run.provider == .codex ? "打开 Codex 会话并标记已处理" : "切换到 Antigravity 并标记已处理")
                            Button {
                                monitor.acknowledge([run])
                            } label: {
                                Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(Color.jade)
                                    .frame(width: 25, height: 25)
                                    .background(Color.jade.opacity(0.12), in: Circle())
                            }.buttonStyle(Press()).help("仅标记已处理")
                        }.fixedSize()
                        if showCompact, let usage = run.contextUsage {
                            ContextCompactBadge(
                                run: run,
                                usage: usage,
                                threshold: monitor.compactThreshold,
                                copied: monitor.lastCompactedRunID == run.id,
                                dark: false,
                                height: 23,
                                targetWidth: 93
                            ) {
                                monitor.triggerCompaction(for: run)
                            }
                        }
                    }.fixedSize()
                } else {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 7) {
                            Text(ClockText.ago(run.updated, now: monitor.now)).font(.round(12)).foregroundStyle(Color.quiet)
                            jumpButton
                        }
                        if monitor.needsCompaction(run), let usage = run.contextUsage {
                            ContextCompactBadge(
                                run: run,
                                usage: usage,
                                threshold: monitor.compactThreshold,
                                copied: monitor.lastCompactedRunID == run.id,
                                dark: false,
                                height: 23
                            ) {
                                monitor.triggerCompaction(for: run)
                            }
                        }
                    }.fixedSize()
                }
            }.padding(.horizontal, 16).padding(.vertical, running ? 17 : 13)
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    Divider()
                    Text(run.detail + (run.inferred ? "（根据日志推断）" : "")).foregroundStyle(run.status.color)
                    if !run.summary.isEmpty && !unread && !waiting {
                        Text(run.summary)
                            .foregroundStyle(Color.ink.opacity(0.84))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !run.model.isEmpty { Text("模型  \(run.model)").textSelection(.enabled) }
                    if let ctxText = run.contextDetailText { Text("上下文  \(ctxText)") }
                    Text("开始  \(ClockText.stamp(run.started))     最近活动  \(ClockText.stamp(run.updated))")
                    HStack(spacing: 14) {
                        Button {
                            monitor.openSession(for: run)
                        } label: {
                            Label(run.openActionTitle, systemImage: "arrow.up.forward.app")
                        }.buttonStyle(.link)
                        if let folder = run.folder {
                            Button {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                            } label: {
                                Label(folder, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.link).help("在访达中打开项目文件夹")
                        }
                    }
                    if running && monitor.demo {
                        Button("模拟完成任务") { monitor.finishExample(run) }.buttonStyle(.borderedProminent)
                    }
                    if waiting {
                        Button("忽略此提示") { monitor.dismissWaiting([run]) }.buttonStyle(.bordered)
                    }
                    if unread {
                        Button("标记已处理") { monitor.acknowledge([run]) }.buttonStyle(.bordered)
                    }
                }.font(.round(12)).foregroundStyle(Color.quiet).padding([.horizontal, .bottom], 17)
                    .transition(.opacity)
            }
        }
        .surface(17, lift: expanded || hovered)
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .stroke(waiting ? Color.apricot.opacity(0.55) : (unread ? Color.jade.opacity(0.44) : (expanded || hovered ? run.provider.tint.opacity(0.30) : .clear)), lineWidth: waiting ? 1.2 : 1)
                .allowsHitTesting(false)
        }
        .offset(y: hovered && !reduced ? -1 : 0)
        .animation(reduced ? nil : .smooth(duration: 0.18), value: hovered)
        .onHover { hovered = $0 }
    }

    private var jumpButton: some View {
        Button {
            monitor.openSession(for: run)
        } label: {
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(hovered ? Color.ink : Color.quiet)
                .frame(width: 26, height: 26)
                .background(Color(0xEFF2F8), in: Circle())
        }.buttonStyle(Press()).help(run.openActionHelp)
    }
}

struct Wave: View {
    var compact = false
    var tint: Color = .ocean
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var width: CGFloat { compact ? 11.3 : 14 }
    private var height: CGFloat { compact ? 11 : 15 }

    var body: some View {
        WaveLayerView(compact: compact, tint: NSColor(tint), animate: !reduced)
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}

private struct WaveLayerView: NSViewRepresentable {
    let compact: Bool
    let tint: NSColor
    let animate: Bool

    func makeNSView(context: Context) -> WaveNSView {
        WaveNSView(compact: compact, tint: tint, animate: animate)
    }

    func updateNSView(_ nsView: WaveNSView, context: Context) {
        nsView.configure(compact: compact, tint: tint, animate: animate)
    }
}

private final class WaveNSView: NSView {
    private var bars: [CALayer] = []
    private var compact: Bool
    private var tint: NSColor
    private var shouldAnimate: Bool
    private var animationsInstalled = false

    init(compact: Bool, tint: NSColor, animate: Bool) {
        self.compact = compact
        self.tint = tint
        self.shouldAnimate = animate
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for _ in 0..<4 {
            let bar = CALayer()
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        applyGeometryAndStyle()
        syncAnimation()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        applyGeometryAndStyle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncAnimation()
    }

    func configure(compact: Bool, tint: NSColor, animate: Bool) {
        let layoutChanged = self.compact != compact
        let animChanged = self.shouldAnimate != animate
        let tintChanged = self.tint != tint
        self.compact = compact
        self.tint = tint
        self.shouldAnimate = animate
        if layoutChanged || tintChanged {
            applyGeometryAndStyle()
        }
        if animChanged || layoutChanged {
            animationsInstalled = false
            syncAnimation()
        }
    }

    private func applyGeometryAndStyle() {
        let barW: CGFloat = compact ? 1.7 : 2.0
        let spacing: CGFloat = compact ? 1.5 : 2.0
        let maxH: CGFloat = compact ? 10.0 : 14.0
        let viewH: CGFloat = bounds.height > 0 ? bounds.height : (compact ? 11.0 : 15.0)
        let midY = viewH / 2
        let staticScales: [CGFloat] = [0.58, 0.96, 0.68, 0.86]
        let cgTint = tint.cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: barW, height: maxH)
            bar.position = CGPoint(x: barW / 2 + CGFloat(i) * (barW + spacing), y: midY)
            bar.cornerRadius = barW / 2
            bar.backgroundColor = cgTint
            if !animationsInstalled {
                bar.transform = CATransform3DMakeScale(1, staticScales[i], 1)
            }
        }
        CATransaction.commit()
    }

    private func syncAnimation() {
        let active = shouldAnimate && window != nil
        if !active {
            if animationsInstalled {
                bars.forEach { $0.removeAnimation(forKey: "wave") }
                animationsInstalled = false
                applyGeometryAndStyle()
            }
            return
        }
        guard !animationsInstalled else { return }
        let now = CACurrentMediaTime()
        let minScale: CGFloat = compact ? 0.32 : 0.30
        for (i, bar) in bars.enumerated() {
            let anim = CABasicAnimation(keyPath: "transform.scale.y")
            anim.fromValue = minScale
            anim.toValue = 1.0
            anim.duration = 0.56
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            anim.beginTime = now - Double(i) * 0.21
            anim.isRemovedOnCompletion = false
            bar.add(anim, forKey: "wave")
        }
        animationsInstalled = true
    }
}
