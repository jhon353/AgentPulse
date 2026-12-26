import AppKit
import SwiftUI
import PulseCore

struct Dashboard: View {
    @ObservedObject var monitor: Monitor
    @State private var filter: Provider?
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Group {
            if monitor.mode == .full {
                fullBody
            } else {
                WidgetView(monitor: monitor, filter: $filter)
            }
        }
        .foregroundStyle(Color.ink)
        .background {
            LinearGradient(colors: [Color(0xF7F9FC), Color(0xF0F2F8), Color(0xF6F6FA)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(RadialGradient(colors: [Color(0xDAE6FF).opacity(0.4), .clear], center: .topTrailing, startRadius: 5, endRadius: 540))
                .ignoresSafeArea()
        }
        .sheet(item: $monitor.sheet) { panel in
            Panels(monitor: monitor, panel: panel)
        }
        .onChange(of: monitor.demo) { _, _ in filter = nil }
        .onChange(of: monitor.provider) { _, p in if filter != nil { filter = p } }
        .onChange(of: filter) { _, value in if let value { monitor.provider = value } }
    }

    private var fullBody: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.shadowInk.opacity(0.085)).frame(height: 1)
            GeometryReader { geo in
                let width = min(465, max(370, geo.size.width * 0.385))
                HStack(alignment: .top, spacing: 10) {
                    Activity(monitor: monitor, filter: filter).padding(.leading, 14)
                    ScrollView(showsIndicators: false) {
                        Quota(monitor: monitor).padding(.horizontal, 17).padding(.bottom, 8)
                    }.frame(width: width + 34).padding(.trailing, 15)
                }.padding(.top, 24)
            }
        }
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 9) {
                PulseMark().frame(width: 31, height: 31)
                Text("Agent Pulse").font(.round(20, .bold))
                Spacer()
                HStack(spacing: 6) {
                    Button {
                        monitor.toggleDemo()
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(monitor.demo ? Color.apricot : Color.jade).frame(width: 6, height: 6)
                            Text(monitor.demo ? "退出演示" : (monitor.synced == nil ? "同步中" : "本机实时"))
                                .font(.round(12, .medium))
                        }.foregroundStyle(monitor.demo ? Color.apricot : .quiet)
                            .frame(height: 28).padding(.horizontal, 9).background(.white.opacity(0.64), in: Capsule())
                    }.buttonStyle(Press()).help(monitor.demo ? "回到真实数据" : "切换到演示数据，可模拟任务完成")
                    IconControl(symbol: "arrow.clockwise", help: "刷新任务和额度") {
                        Task { await monitor.refresh(forceUsage: true) }
                    }.disabled(monitor.busy).keyboardShortcut("r", modifiers: .command)
                    IconControl(symbol: monitor.pinned ? "pin.fill" : "pin", help: monitor.pinned ? "取消窗口置顶" : "窗口置顶", active: monitor.pinned) {
                        monitor.pinned.toggle()
                    }
                    IconControl(symbol: "arrow.down.right.and.arrow.up.left", help: "收起为桌面小组件 (⌘2)") {
                        monitor.setMode(.widget)
                    }.keyboardShortcut("\\", modifiers: .command)
                    IconControl(symbol: "slider.horizontal.3", help: "连接与提醒设置") {
                        monitor.sheet = .settings
                    }.keyboardShortcut(",", modifiers: .command)
                }
            }
            SlidePicker(items: [nil, Provider.codex, Provider.antigravity], selected: $filter) { $0?.name ?? "全部" }
        }
        .padding(.leading, 94).padding(.trailing, 24).frame(height: 67)
        .background(.white.opacity(0.34))
    }
}

struct Panels: View {
    @ObservedObject var monitor: Monitor
    let panel: Monitor.Panel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPeriod: WindowKind = .fiveHour
    private var period: WindowKind { monitor.quotaWindows.contains(selectedPeriod) ? selectedPeriod : .weekly }
    @State private var amount = ""
    @State private var observed = Date()
    @State private var reset = Date().addingTimeInterval(7200)

    var body: some View {
        let narrow = monitor.compact
        VStack(alignment: .leading, spacing: narrow ? 14 : 18) {
            HStack {
                Text(panel == .settings ? "连接与提醒" : (panel == .entry ? "记录剩余额度" : "预测依据"))
                    .font(.system(size: narrow ? 17 : 21, weight: .bold))
                Spacer()
                IconControl(symbol: "xmark", help: "关闭", compact: narrow) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if narrow {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        switch panel {
                        case .settings: settings
                        case .explanation: explanation
                        case .entry: entry
                        }
                    }
                }
                .frame(maxHeight: 420)
            } else {
                switch panel {
                case .settings: settings
                case .explanation: explanation
                case .entry: entry
                }
            }
        }
        .padding(narrow ? 18 : 26)
        .frame(width: narrow ? 328 : 492)
        .background(Color(0xF4F6FB)).foregroundStyle(Color.ink)
    }

    private var settings: some View {
        Group {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("完成与待确认提醒（通知与声音）", isOn: Binding(get: { monitor.alerts }, set: monitor.requestAlerts))
                        .toggleStyle(.switch).controlSize(.small)
                    Spacer()
                }
                HStack {
                    Toggle("MacBook 顶部灵动刘海", isOn: $monitor.notchEnabled)
                        .toggleStyle(.switch).controlSize(.small)
                    Spacer()
                }
                HStack(spacing: 8) {
                    Text("菜单栏显示")
                        .font(.system(size: 12))
                    Spacer()
                    Picker("", selection: $monitor.menuBarStyle) {
                        ForEach(MenuBarStyle.allCases) { style in
                            Text(style.shortLabel).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }
                HStack {
                    Toggle("隐藏 Dock 图标（仅菜单栏与刘海）", isOn: $monitor.hideDockIcon)
                        .toggleStyle(.switch).controlSize(.small)
                    Spacer()
                }
                HStack {
                    Toggle("开机自动启动", isOn: Binding(get: { monitor.launchAtLogin }, set: monitor.setLaunchAtLogin))
                        .toggleStyle(.switch).controlSize(.small)
                    Spacer()
                }
                Divider().opacity(0.6)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Toggle("任务完成时提醒压缩上下文", isOn: $monitor.compactReminderEnabled)
                            .toggleStyle(.switch).controlSize(.small)
                        Spacer()
                    }
                    if monitor.compactReminderEnabled {
                        HStack(spacing: 8) {
                            Text("触发阈值")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.quiet)
                            Slider(
                                value: Binding(
                                    get: { Double(monitor.compactThreshold) },
                                    set: { monitor.compactThreshold = Int($0.rounded()) }
                                ),
                                in: 40...90,
                                step: 5
                            )
                            .controlSize(.small)
                            .tint(Color.apricot)
                            Text("\(monitor.compactThreshold)%")
                                .font(.round(11.5, .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.apricot)
                                .padding(.horizontal, 7)
                                .frame(minWidth: 42, minHeight: 20)
                                .background(Color.apricot.opacity(0.12), in: Capsule())
                        }
                        .padding(.leading, 4)
                        Text("仅在完成态且上下文占比达到阈值时展示，点击一键复制 /compact 并切回会话。")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 4)
                    }
                }
            }
            .onAppear { monitor.syncLoginItemStatus() }
            if let error = monitor.alertError { Text(error).foregroundStyle(Color.apricot).font(.caption) }
            if let loginError = monitor.loginItemError { Text(loginError).foregroundStyle(Color.apricot).font(.caption) }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Provider.allCases) { provider in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            ToolGlyph(provider: provider, size: 20)
                            Text(provider.name).font(.round(14, .semibold))
                            Spacer()
                            Text("\(monitor.runs.filter { $0.provider == provider }.count) 个会话").foregroundStyle(Color.quiet)
                        }
                        if !monitor.demo {
                            Text(provider == .codex ? "读取本机会话，通过 Codex CLI 同步当前账号额度" : "读取 Antigravity 本机会话索引和最后一步状态")
                            if let note = monitor.notes[provider], !note.isEmpty {
                                Text(note).foregroundStyle(Color.quiet)
                            }
                            if provider == .codex {
                                codexExtraDirsSection
                            }
                        }
                    }
                    if provider == .codex { Divider() }
                }
                if !monitor.demo {
                    Toggle("通过 agy 每 5 分钟获取额度", isOn: Binding(get: { monitor.agyEnabled }, set: monitor.enableAgy))
                        .toggleStyle(.switch).controlSize(.small)
                    HStack {
                        Text(monitor.agyBusy ? "正在获取额度…" : monitor.agyNote).foregroundStyle(Color.quiet)
                        Spacer()
                        Button("立即读取") { monitor.fetchAgy() }.disabled(!monitor.agyEnabled || monitor.agyBusy)
                    }
                }
            }.font(.system(size: 12)).padding(18).surface()
            Text("\(monitor.watchStatus)。Codex 和 agy 分别向 OpenAI 和 Google 查询额度，应用不会上传会话内容。关闭窗口后仍会在菜单栏与刘海运行。")
                .foregroundStyle(Color.quiet).font(.system(size: 12)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(monitor.demo ? "退出演示" : "体验演示数据") { monitor.toggleDemo() }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var codexExtraDirsSection: some View {
        let orcaRoots = monitor.extraDetectedCodexRoots.filter(\.isOrca)
        let otherAutoRoots = monitor.extraDetectedCodexRoots.filter { !$0.isOrca }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !orcaRoots.isEmpty {
                    HStack(spacing: 4) {
                        Circle().fill(Color.jade).frame(width: 5.5, height: 5.5)
                        Text("已自动识别 Orca（\(orcaRoots.count) 个目录）")
                            .foregroundStyle(Color.jade)
                    }
                } else {
                    Text("自动检测 ~/.codex 与 Orca 目录")
                        .foregroundStyle(Color.quiet)
                }
                Spacer(minLength: 4)
                Button("+ 添加目录") {
                    pickCodexDirectory()
                }
                .controlSize(.small)
            }
            .padding(.top, 2)

            ForEach(otherAutoRoots) { root in
                HStack(spacing: 6) {
                    Text("自动 · \(abbreviatedPath(root.url.path))")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.quiet)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
            }

            ForEach(monitor.customCodexRoots, id: \.path) { url in
                HStack(spacing: 6) {
                    Text(abbreviatedPath(url.path))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.ink.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.path)
                    Spacer(minLength: 4)
                    Button("移除") {
                        monitor.removeCustomCodexRoot(url)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.quiet)
                }
            }

            if let error = monitor.codexRootError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color.apricot)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func pickCodexDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "添加目录"
        panel.message = "选择包含 sessions 文件夹的 Codex 数据目录（如 Orca 或其他第三方客户端的 CODEX_HOME）"
        if panel.runModal() == .OK, let url = panel.url {
            monitor.addCustomCodexRoot(url)
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private var explanation: some View {
        Group {
            Text(monitor.provider.name + (monitor.demo ? " · 演示" : ""))
                .font(.round(15, .semibold))
            ForEach(monitor.quotaWindows, id: \.self) { kind in
                let result = monitor.forecast(monitor.provider, kind)
                VStack(alignment: .leading, spacing: 7) {
                    Text(kind == .weekly ? "每周额度" : "5 小时额度").fontWeight(.semibold)
                    if let sample = result.sample {
                        Text("采样  \(ClockText.stamp(sample.date))    剩余 \(ClockText.percent(100 - sample.used))" + (monitor.manual.contains(sample) ? " · 手动" : ""))
                        Text("重置  " + (sample.reset == .distantFuture ? "时间待定" : ClockText.stamp(sample.reset)))
                        if result.stale { Text("采样时间较早，暂停预测。").foregroundStyle(Color.apricot) }
                        else if let rate = result.ratePerSecond {
                            let unit = kind == .weekly ? "天" : "小时"
                            let perUnit = rate * (kind == .weekly ? 86400 : 3600)
                            if result.basis == .cycleAverage {
                                Text("本周期已流逝 " + ClockText.duration(result.span) + String(format: "，累计均速每%@消耗 %.1f%%", unit, perUnit))
                                Text("本周实测采样不足 1 小时，暂按本周期已流逝时间与累计用量估算，采满 1 小时后自动切换为近期实测速度。")
                                    .font(.caption).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text((result.historical ? "参考历史 " : "过去 ") + ClockText.duration(result.span) + String(format: "，平均每%@消耗 %.1f%%", unit, perUnit))
                                if result.historical {
                                    Text(monitor.provider == .codex ? "本周实测采样不足 1 小时，参考近 7 天内当前账号的其他周期。" : "本周实测采样不足 1 小时，参考近 7 天内同一工具的其他周期。")
                                        .font(.caption).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let until = result.untilEmpty, until > 0 {
                                Text("按这个速度约可用 " + ClockText.duration(until) + (result.atRisk ? "，早于重置" : "，期间会先重置"))
                                    .foregroundStyle(result.atRisk ? Color.apricot : Color.jade)
                            }
                        } else if sample.reset == .distantFuture {
                            Text("本周期尚未使用，开始消耗后会记录重置时间并估算。").foregroundStyle(Color.quiet)
                        } else if result.remaining == 0 {
                            Text("本周期额度已用完，等待重置。").foregroundStyle(Color.apricot)
                        } else if result.span > 0 {
                            let needed = max(60, result.minimumSpan - result.span)
                            Text("已连续采样 \(ClockText.duration(result.span))，还需约 \(ClockText.duration(needed)) 完成初次估算。")
                                .foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("已获取最新采样，等待下一次采样以计算消耗速度（冷启动期间会自动加快采样频率）。")
                                .foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                        }
                    } else { Text("没有当前周期的有效记录。").foregroundStyle(Color.quiet) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(15).surface(14)
            }
            Text("同一周期内，用剩余额度除以近期平均消耗速度，并自动平滑小幅回调波动。" + (monitor.quotaWindows.contains(.fiveHour) ? "短期参考最近 2 小时，至少需 8 分钟记录。" : "") + "周额度参考近 3 天，至少需 1 小时记录；样本不足时优先参考近 7 天历史或本周期均速估算。实际用量会随模型和并发任务变化。")
                .font(.system(size: 12)).foregroundStyle(Color.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var automaticAG: Bool {
        monitor.provider == .antigravity && monitor.agyEnabled && !monitor.agyGroups.isEmpty && !monitor.demo
    }
    private var valid: Bool {
        guard let n = Double(amount), n.isFinite && (0...100).contains(n) else { return false }
        return !automaticAG && reset > Date() && observed <= Date() && reset.timeIntervalSince(observed) <= period.duration + 60
    }
    private func setReset() {
        reset = monitor.forecast(monitor.provider, period).sample.flatMap { $0.reset == .distantFuture ? nil : $0.reset }
            ?? Date().addingTimeInterval(period.duration * 0.5)
    }
    private var entry: some View {
        Group {
            Picker("工具", selection: $monitor.provider) {
                ForEach(Provider.allCases) { provider in Text(provider.name).tag(provider) }
            }.onChange(of: monitor.provider) { _, _ in setReset() }
            Group {
                if monitor.quotaWindows.count > 1 {
                    Picker("周期", selection: $selectedPeriod) {
                        ForEach(monitor.quotaWindows, id: \.self) { kind in Text(kind.title).tag(kind) }
                    }.pickerStyle(.segmented)
                } else {
                    LabeledContent("周期", value: "每周")
                }
            }.onChange(of: period) { _, _ in setReset() }.onAppear { setReset() }
            if automaticAG {
                Text("正在自动记录 Antigravity 额度。如需使用手动记录，请先在设置里关闭 agy 自动采样。").fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("剩余额度")
                    Spacer()
                    TextField("0–100", text: $amount).frame(width: 82)
                    Text("%")
                }
                DatePicker("采样时间", selection: $observed, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                DatePicker("重置时间", selection: $reset, displayedComponents: [.date, .hourAndMinute])
                Text("可补录当前周期的历史数据。多次采样请使用同一重置时间，且采样至重置的间隔不能超过所选周期。")
                    .font(.system(size: 12)).foregroundStyle(Color.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            let entries = monitor.manual.filter { $0.kind == period && $0.provider == monitor.provider }.sorted { $0.date > $1.date }
            if !entries.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(entries, id: \.date) { sample in
                            HStack {
                                Text(ClockText.stamp(sample.date) + "    剩余 " + ClockText.percent(100 - sample.used))
                                Spacer()
                                Button("删除") { monitor.remove(sample) }
                            }
                        }
                    }
                }.frame(height: 80)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存记录") {
                    guard valid, let n = Double(amount) else { return }
                    monitor.record(UsageSample(provider: monitor.provider, kind: period, date: observed, used: 100 - n, reset: reset))
                    dismiss()
                }.disabled(!valid).keyboardShortcut(.defaultAction)
            }
        }
    }
}
