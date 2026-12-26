import AppKit
import SwiftUI
import PulseCore

struct WidgetView: View {
    @ObservedObject var monitor: Monitor
    @Binding var filter: Provider?
    var embeddedInPopover = false
    var onOpenFull: (() -> Void)?
    var onPopOut: (() -> Void)?
    var onOpenPanel: ((Monitor.Panel) -> Void)?
    @State private var expanded: String?
    @State private var folded: Set<TaskSection> = TaskSection.defaultFolded
    @State private var limit = 6
    @State private var scrollToWaitingTrigger = 0
    @Namespace private var order
    @Namespace private var providerSlide
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var records: [AgentRun] {
        monitor.runs.filter { filter == nil || $0.provider == filter }
    }

    private var waitingRuns: [AgentRun] {
        records.filter { monitor.isWaiting($0) }
    }

    private var unreadRuns: [AgentRun] {
        records.filter { $0.status == .completed && monitor.unread.contains($0.completionKey) }
    }

    private var isAgy: Bool {
        monitor.provider == .antigravity && monitor.agyEnabled && !monitor.agyGroups.isEmpty && !monitor.demo
    }

    private func openPanel(_ panel: Monitor.Panel) {
        if let onOpenPanel {
            onOpenPanel(panel)
        } else {
            monitor.sheet = panel
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.shadowInk.opacity(0.08)).frame(height: 1)
            filterBar
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            taskFeed
            Rectangle().fill(Color.shadowInk.opacity(0.06)).frame(height: 1)
            quotaCard
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            Rectangle().fill(Color.shadowInk.opacity(0.07)).frame(height: 1)
            footer
        }
        .onChange(of: filter) { _, _ in
            limit = 6
            expanded = nil
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            PulseMark().frame(width: 20, height: 20)
            Text("Agent Pulse")
                .font(.round(13.5, .bold))
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                IconControl(symbol: "arrow.clockwise", help: "刷新任务和额度", compact: true) {
                    Task { await monitor.refresh(forceUsage: true) }
                }
                .disabled(monitor.busy)
                .keyboardShortcut("r", modifiers: .command)

                if embeddedInPopover {
                    IconControl(
                        symbol: "macwindow.on.rectangle",
                        help: "独立窗口置顶显示",
                        compact: true
                    ) {
                        onPopOut?()
                    }
                } else {
                    IconControl(
                        symbol: monitor.pinned ? "pin.fill" : "pin",
                        help: monitor.pinned ? "取消窗口置顶" : "窗口置顶",
                        active: monitor.pinned,
                        compact: true
                    ) {
                        monitor.pinned.toggle()
                    }
                }

                IconControl(symbol: "slider.horizontal.3", help: "连接与提醒设置", compact: true) {
                    openPanel(.settings)
                }
                .keyboardShortcut(",", modifiers: .command)

                IconControl(
                    symbol: "arrow.up.left.and.arrow.down.right",
                    help: "展开完整面板 (⌘3)",
                    compact: true
                ) {
                    if let onOpenFull {
                        onOpenFull()
                    } else {
                        monitor.setMode(.full)
                    }
                }
                .keyboardShortcut("\\", modifiers: .command)

                if !embeddedInPopover {
                    IconControl(
                        symbol: "chevron.up",
                        help: monitor.notchEnabled ? "收起到顶部刘海 (⌘1)" : "收起到菜单栏 (⌘1)",
                        compact: true
                    ) {
                        monitor.setMode(.pill)
                    }
                }
            }
        }
        .padding(.leading, embeddedInPopover ? 14 : 76)
        .padding(.trailing, 10)
        .frame(height: 42)
        .background(.white.opacity(0.42))
    }

    private var quotaCard: some View {
        let fiveHour = monitor.forecast(monitor.provider, .fiveHour)
        let weekly = monitor.forecast(monitor.provider, .weekly)
        let alert = compactAlert(fiveHour: fiveHour, weekly: weekly)
        let showFiveHour = monitor.quotaWindows.contains(.fiveHour)

        return VStack(spacing: 10) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(Provider.allCases) { p in
                        let selected = monitor.provider == p
                        let risky = WindowKind.allCases.contains { monitor.forecast(p, $0).atRisk }
                        Button {
                            monitor.provider = p
                        } label: {
                            HStack(spacing: 5) {
                                ToolGlyph(provider: p, size: 13)
                                Text(p.name)
                                    .font(.round(11.5, selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.ink : Color.quiet)
                                if risky {
                                    Circle().fill(Color.apricot).frame(width: 5, height: 5)
                                }
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background {
                                if selected {
                                    Capsule().fill(.white)
                                        .shadow(color: .shadowInk.opacity(0.12), radius: 3, y: 1)
                                        .matchedGeometryEffect(id: "widgetProvider", in: providerSlide)
                                }
                            }
                        }
                        .buttonStyle(Press())
                    }
                }
                .padding(2)
                .background(Color(0xE8ECF4).opacity(0.8), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
                .animation(reduced ? nil : .spring(duration: 0.28, bounce: 0.14), value: monitor.provider)

                Spacer(minLength: 4)

                Button {
                    openPanel(.explanation)
                } label: {
                    HStack(spacing: 3) {
                        Text("按速率预计")
                            .font(.round(10, .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Image(systemName: "info.circle")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.tertiaryInk)
                    .frame(height: 22)
                }
                .buttonStyle(Press())
                .help("查看用量与详细预测依据")
            }

            HStack(spacing: 6) {
                if showFiveHour {
                    compactGaugeTile(kind: .fiveHour, forecast: fiveHour)
                    Rectangle()
                        .fill(Color.shadowInk.opacity(0.08))
                        .frame(width: 1, height: 38)
                }
                compactGaugeTile(kind: .weekly, forecast: weekly)
            }
            .frame(height: 48)
            .id("\(monitor.provider.rawValue)-\(showFiveHour ? 2 : 1)")
            .transition(.identity)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }

            if let alert {
                Button {
                    openPanel(alert.openEntry ? .entry : .explanation)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: alert.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(alert.tint)
                        Text(alert.text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.ink.opacity(0.86))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(alert.tint.opacity(0.7))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(alert.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(Press())
                .transition(.identity)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
            }
        }
        .padding(11)
        .surface(18)
    }

    private func compactGaugeTile(kind: WindowKind, forecast: Forecast) -> some View {
        Button {
            openPanel(.explanation)
        } label: {
            HStack(spacing: 7) {
                BreathGauge(kind: kind, remaining: forecast.remaining, stale: forecast.stale, compact: true, fixedDiameter: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(kind == .fiveHour ? "5 小时" : "每周")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.quiet)
                        if forecast.atRisk {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(Color.apricot)
                        }
                    }
                    Text(compactPrediction(forecast))
                        .font(.round(11.5, .semibold))
                        .foregroundStyle(predictionColor(forecast))
                        .lineLimit(1)
                        .minimumScaleFactor(0.66)
                    Text(compactReset(forecast))
                        .font(.round(10))
                        .foregroundStyle(Color.tertiaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(compactQuotaTooltip(kind: kind, forecast: forecast))
    }

    private func compactPrediction(_ forecast: Forecast) -> String {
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

    private func compactQuotaTooltip(kind: WindowKind, forecast: Forecast) -> String {
        let label = kind == .fiveHour ? "5 小时额度" : "每周额度"
        guard let sample = forecast.sample else {
            return "\(label)：暂无当前周期记录，点击查看详情"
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
        return "\(label)：正在积累采样记录，点击查看预测依据"
    }

    private func compactReset(_ forecast: Forecast) -> String {
        guard let sample = forecast.sample else { return "重置未知" }
        if sample.reset == .distantFuture { return "重置待定" }
        return ClockText.duration(forecast.untilReset) + "后重置"
    }

    private func predictionColor(_ forecast: Forecast) -> Color {
        if forecast.atRisk || forecast.remaining == 0 { return .apricot }
        if forecast.untilEmpty != nil && !forecast.stale { return .jade }
        return .ink
    }

    private func compactAlert(fiveHour: Forecast, weekly: Forecast) -> (icon: String, tint: Color, text: String, openEntry: Bool)? {
        let pairs: [(WindowKind, Forecast)] = monitor.quotaWindows.map { ($0, $0 == .weekly ? weekly : fiveHour) }
        if let (kind, data) = pairs.filter({ $0.1.atRisk && !$0.1.historical })
            .max(by: { ($0.1.reduction ?? 100) < ($1.1.reduction ?? 100) }) {
            let label = kind == .weekly ? "周额度" : "5 小时额度"
            if let eta = data.untilEmpty, eta > 0 {
                let early = max(0, data.untilReset - eta)
                if early >= 60 {
                    return ("bolt.fill", .apricot, "\(label)消耗偏快，预计比重置早 \(ClockText.duration(early)) 用完，可换轻量模型", false)
                }
                return ("bolt.fill", .apricot, "\(label)消耗偏快，可能在重置前用完，可换轻量模型", false)
            }
            return ("bolt.fill", .apricot, "\(label)已用完，可切换模型或等待重置", false)
        }
        if let (kind, _) = pairs.first(where: { $0.1.atRisk && $0.1.historical }) {
            let label = kind == .weekly ? "周额度" : "5 小时额度"
            return ("clock.arrow.circlepath", .apricot, "参考历史速度，\(label)可能提前用完", false)
        }
        if pairs.allSatisfy({ $0.1.sample == nil }) {
            if monitor.provider == .codex && monitor.codexBusy { return ("arrow.triangle.2.circlepath", .ocean, monitor.codexNote, false) }
            if monitor.provider == .antigravity && monitor.agyBusy {
                return ("arrow.triangle.2.circlepath", .ocean, "正在通过 agy 读取剩余额度…", false)
            }
            return ("plus.circle.fill", .ocean, "暂无额度记录，点击补充或检查连接", !monitor.demo && !isAgy)
        }
        return nil
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            SlidePicker(items: [nil, Provider.codex, Provider.antigravity], selected: $filter, compact: true) {
                $0?.name ?? "全部"
            }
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
                    .foregroundStyle(Color.apricot)
                    .padding(.horizontal, 8.5)
                    .frame(height: 22)
                    .background(Color.apricot.opacity(0.13), in: Capsule())
                    .overlay(Capsule().stroke(Color.apricot.opacity(0.32), lineWidth: 0.75))
                }
                .buttonStyle(Press())
                .help("展开并定位待确认任务")
            } else if !unreadRuns.isEmpty {
                Button {
                    monitor.acknowledge(unreadRuns)
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color.jade).frame(width: 5.5, height: 5.5)
                        Text("\(unreadRuns.count) 待处理 · 已读")
                            .font(.round(10.5, .semibold))
                    }
                    .foregroundStyle(Color.jade)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Color.jade.opacity(0.11), in: Capsule())
                }
                .buttonStyle(Press())
            } else {
                let runningCount = records.filter { $0.status == .running }.count
                Text(runningCount > 0 ? "\(runningCount) 项进行中" : "近 7 天")
                    .font(.round(11, .medium))
                    .foregroundStyle(runningCount > 0 ? Color.ocean : Color.quiet)
            }
        }
    }

    private var taskFeed: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if monitor.synced == nil && !monitor.demo {
                        compactEmpty("正在读取本地会话", "首次读取需要一点时间", "arrow.triangle.2.circlepath")
                    } else if records.isEmpty {
                        compactEmpty("近 7 天没有会话", "可在设置中检查工具连接", "tray")
                    } else {
                        ForEach(TaskSection.allCases, id: \.self) { group in
                            let list = group.items(from: records, unread: monitor.unread, dismissedWaiting: monitor.dismissedWaiting)
                            if !list.isEmpty || group == .running {
                                section(group, list)
                                    .id(group)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .animation(reduced ? nil : .spring(duration: 0.42, bounce: 0.12), value: records.map { $0.id + $0.status.rawValue } + Array(monitor.unread).sorted() + Array(monitor.dismissedWaiting).sorted())
            }
            .onChange(of: scrollToWaitingTrigger) { _, _ in
                withAnimation(reduced ? nil : .smooth(duration: 0.24)) {
                    proxy.scrollTo(TaskSection.waiting, anchor: .top)
                }
            }
        }
    }

    private func compactEmpty(_ title: String, _ subtitle: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Color.tertiaryInk)
            Text(title).font(.round(13, .semibold))
            Text(subtitle).font(.round(11)).foregroundStyle(Color.quiet)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .surface(15)
        .padding(.top, 6)
    }

    @ViewBuilder
    private func section(_ group: TaskSection, _ list: [AgentRun]) -> some View {
        let collapsed = folded.contains(group)
        let visible = group == .completed ? limit : max(limit, 12)
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(reduced ? nil : .spring(duration: 0.34, bounce: 0.12)) {
                        if collapsed { folded.remove(group) } else { folded.insert(group) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(group.color)
                            .frame(width: 6.5, height: 6.5)
                            .shadow(color: group.color.opacity(0.4), radius: 2, y: 1)
                        Text(group.label)
                            .font(.system(size: 12, weight: .semibold))
                        Text(String(list.count))
                            .font(.round(10.5, .bold))
                            .foregroundStyle(group.color)
                            .padding(.horizontal, 5.5)
                            .frame(height: 16)
                            .background(group.color.opacity(0.11), in: Capsule())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color.tertiaryInk)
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
                        .foregroundStyle(Color.apricot)
                } else if group == .pendingReview && !list.isEmpty {
                    Button("全部已处理") { monitor.acknowledge(list) }
                        .buttonStyle(Press())
                        .font(.round(10.5, .medium))
                        .foregroundStyle(Color.jade)
                }
            }
            .frame(height: 20)
            .padding(.horizontal, 2)

            if !collapsed {
                if list.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "moon.zzz").font(.system(size: 13))
                        Text("当前没有任务在执行").font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(Color.quiet)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(.white.opacity(0.56), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ForEach(list.prefix(visible)) { run in
                        CompactTaskCard(monitor: monitor, run: run, expanded: expanded == run.id) {
                            withAnimation(reduced ? nil : .spring(duration: 0.34, bounce: 0.12)) {
                                expanded = expanded == run.id ? nil : run.id
                            }
                        }
                        .matchedGeometryEffect(id: run.id, in: order, properties: .position)
                        .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    }
                    if list.count > visible {
                        Button("展开更多 (\(list.count - visible))") {
                            limit = visible + 8
                        }
                        .buttonStyle(Press())
                        .font(.round(11, .medium))
                        .foregroundStyle(Color.ocean)
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                monitor.toggleDemo()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(monitor.demo ? Color.apricot : Color.jade)
                        .frame(width: 6, height: 6)
                    Text(monitor.demo ? "演示中 · 退出" : (monitor.synced == nil ? "同步中…" : "本机实时"))
                        .font(.round(11, .medium))
                        .foregroundStyle(monitor.demo ? Color.apricot : Color.quiet)
                }
            }
            .buttonStyle(Press())
            .help(monitor.demo ? "退出演示并回到本机真实数据" : "切换到演示数据，可点击模拟任务完成")

            Spacer()

            if !monitor.demo {
                Button {
                    openPanel(.entry)
                } label: {
                    Label("记录额度", systemImage: "plus.circle")
                        .font(.round(11, .medium))
                        .foregroundStyle(Color.ocean)
                }
                .buttonStyle(Press())
            } else {
                Text("点击进行中任务可模拟完成")
                    .font(.round(10.5))
                    .foregroundStyle(Color.tertiaryInk)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.white.opacity(0.45))
    }
}

private struct CompactTaskCard: View {
    @ObservedObject var monitor: Monitor
    let run: AgentRun
    let expanded: Bool
    let open: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var running: Bool { run.status == .running }
    private var waiting: Bool { monitor.isWaiting(run) }
    private var unread: Bool { monitor.unread.contains(run.completionKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Button(action: open) {
                    HStack(spacing: 9) {
                        ToolGlyph(provider: run.provider, size: 17)
                            .frame(width: 30, height: 30)
                            .background(
                                LinearGradient(
                                    colors: waiting
                                        ? [Color.apricot.opacity(0.18), Color.apricot.opacity(0.07)]
                                        : [run.provider.tint.opacity(0.14), run.provider.tint.opacity(0.05)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 5) {
                                if waiting {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color.apricot)
                                } else if unread {
                                    Circle().fill(Color.jade).frame(width: 5.5, height: 5.5)
                                }
                                Text(run.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(expanded ? 3 : 1)
                                    .truncationMode(.tail)
                            }
                            HStack(spacing: 4) {
                                if !run.client.isEmpty {
                                    Text(run.client)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.ocean)
                                        .fixedSize()
                                    Text("·")
                                }
                                let label = (run.project != run.provider.name && !run.project.isEmpty) ? run.project : run.provider.name
                                Text(label)
                                    .truncationMode(.middle)
                                if running && !run.detail.isEmpty {
                                    Text("·")
                                    Text(run.detail)
                                        .foregroundStyle(Color.ocean)
                                        .layoutPriority(1)
                                } else if waiting {
                                    Text("·")
                                    Text(run.detail)
                                        .foregroundStyle(Color.apricot)
                                        .layoutPriority(1)
                                }
                            }
                            .font(.round(10.5))
                            .lineLimit(1)
                            .foregroundStyle(Color.quiet)

                            if (unread || waiting), !run.summary.isEmpty {
                                Text(run.summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(unread ? Color.ink.opacity(0.76) : Color.apricot)
                                    .lineLimit(expanded ? 4 : 2)
                                    .multilineTextAlignment(.leading)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .accessibilityHint("展开或收起任务详情")

                if running {
                    HStack(spacing: 5) {
                        HStack(spacing: 5) {
                            Wave(compact: true)
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(ClockText.elapsed(run.started, context.date))
                                    .font(.round(11, .semibold))
                                    .monospacedDigit()
                            }
                        }
                        .foregroundStyle(Color.ocean)
                        .padding(.horizontal, 7.5)
                        .frame(height: 22)
                        .background(Color.ocean.opacity(0.09), in: Capsule())

                        jumpButton
                    }
                    .fixedSize()
                } else if waiting {
                    HStack(spacing: 4.5) {
                        Button {
                            monitor.openSession(for: run)
                        } label: {
                            HStack(spacing: 3) {
                                Text("去处理")
                                    .font(.round(10.5, .semibold))
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Color.apricot, in: Capsule())
                        }
                        .buttonStyle(Press())
                        .help(run.client == "Orca" ? "切换到 Orca 处理待确认操作" : (run.provider == .codex ? "打开 Codex 会话处理待确认操作" : "切换到 Antigravity 处理待确认操作"))

                        Button {
                            monitor.dismissWaiting([run])
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color.apricot)
                                .frame(width: 22, height: 22)
                                .background(Color.apricot.opacity(0.14), in: Circle())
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
                            } label: {
                                HStack(spacing: 3) {
                                    Text("前往")
                                        .font(.round(10.5, .semibold))
                                    Image(systemName: "arrow.up.forward")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .frame(width: showCompact ? 58 : nil, height: 22)
                                .padding(.horizontal, showCompact ? 0 : 7.5)
                                .background(Color.jade, in: Capsule())
                            }
                            .buttonStyle(Press())
                            .help(run.client == "Orca" ? "切换到 Orca 并标记已处理" : (run.provider == .codex ? "打开 Codex 会话并标记已处理" : "切换到 Antigravity 并标记已处理"))

                            Button {
                                monitor.acknowledge([run])
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Color.jade)
                                    .frame(width: 22, height: 22)
                                    .background(Color.jade.opacity(0.12), in: Circle())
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
                                dark: false,
                                height: 20,
                                targetWidth: 85
                            ) {
                                monitor.triggerCompaction(for: run)
                            }
                        }
                    }
                    .fixedSize()
                } else {
                    VStack(alignment: .trailing, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(ClockText.ago(run.updated, now: monitor.now))
                                .font(.round(10.5))
                                .foregroundStyle(Color.quiet)
                            jumpButton
                        }
                        if monitor.needsCompaction(run), let usage = run.contextUsage {
                            ContextCompactBadge(
                                run: run,
                                usage: usage,
                                threshold: monitor.compactThreshold,
                                copied: monitor.lastCompactedRunID == run.id,
                                dark: false,
                                height: 20
                            ) {
                                monitor.triggerCompaction(for: run)
                            }
                        }
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, running ? 10 : 8.5)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    Divider()
                    HStack(spacing: 6) {
                        Text(run.displaySource).fontWeight(.medium)
                        if !run.model.isEmpty {
                            Text("·")
                            Text(run.model).textSelection(.enabled)
                        }
                    }
                    Text(run.detail + (run.inferred ? "（日志推断）" : ""))
                        .foregroundStyle(run.status.color)
                    if !run.summary.isEmpty && !unread && !waiting {
                        Text(run.summary)
                            .foregroundStyle(Color.ink.opacity(0.82))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let ctxText = run.contextDetailText {
                        Text("上下文  \(ctxText)")
                    }
                    Text("开始 \(ClockText.stamp(run.started)) · 更新 \(ClockText.stamp(run.updated))")
                    HStack(spacing: 10) {
                        Button {
                            monitor.openSession(for: run)
                        } label: {
                            Label(run.openActionTitle, systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.link)
                        if let folder = run.folder {
                            Button {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                            } label: {
                                Label("项目目录", systemImage: "folder")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.link)
                            .help(folder)
                        }
                    }
                    if running && monitor.demo {
                        Button("模拟完成任务") {
                            monitor.finishExample(run)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    if waiting {
                        Button("忽略此提示") {
                            monitor.dismissWaiting([run])
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if unread {
                        Button("标记已处理") {
                            monitor.acknowledge([run])
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .font(.round(11))
                .foregroundStyle(Color.quiet)
                .padding([.horizontal, .bottom], 11)
                .transition(.opacity)
            }
        }
        .surface(13, lift: expanded || hovered)
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    waiting ? Color.apricot.opacity(0.55) : (unread ? Color.jade.opacity(0.45) : (expanded || hovered ? run.provider.tint.opacity(0.32) : .clear)),
                    lineWidth: waiting ? 1.2 : 1
                )
                .allowsHitTesting(false)
        }
        .offset(y: hovered && !reduced ? -1 : 0)
        .animation(reduced ? nil : .smooth(duration: 0.16), value: hovered)
        .onHover { hovered = $0 }
    }

    private var jumpButton: some View {
        Button {
            monitor.openSession(for: run)
        } label: {
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hovered ? Color.ink : Color.quiet)
                .frame(width: 22, height: 22)
                .background(Color(0xEFF2F8), in: Circle())
        }
        .buttonStyle(Press())
        .help(run.openActionHelp)
    }
}
