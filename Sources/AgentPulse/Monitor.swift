import AppKit
import ServiceManagement
import SwiftUI
import PulseCore
import UserNotifications

private actor Reader {
    private let codex = CodexReader()
    private let antigravity = AntigravityReader()
    private var cached: [Provider: SourceSnapshot] = [:]

    func setExtraCodexRoots(_ roots: [URL]) {
        codex.updateExtraRoots(roots)
    }

    func poll(providers: Set<Provider> = Set(Provider.allCases)) -> [Provider: SourceSnapshot] {
        let now = Date()
        if providers.contains(.codex) || cached[.codex] == nil {
            cached[.codex] = codex.read(now: now)
        }
        if providers.contains(.antigravity) || cached[.antigravity] == nil {
            cached[.antigravity] = antigravity.read(now: now)
        }
        return cached
    }
}

extension WindowKind {
    var title: String { self == .fiveHour ? "5 小时" : "每周" }
}

extension RunStatus {
    var label: String {
        switch self {
        case .running: "进行中"
        case .waiting: "待确认"
        case .completed: "已完成"
        case .stopped: "已中断"
        case .unknown: "状态未知"
        }
    }
}

extension AgentRun {
    var displaySource: String {
        client.isEmpty ? provider.name : "\(provider.name) · \(client)"
    }

    var openActionTitle: String {
        if client == "Orca" { return "切换到 Orca" }
        switch provider {
        case .codex: return "打开 Codex 会话"
        case .antigravity: return "切换到 Antigravity"
        }
    }

    var openActionHelp: String {
        if client == "Orca" { return "切换到 Orca 查看该会话" }
        switch provider {
        case .codex: return "在 Codex 中打开该会话"
        case .antigravity: return "切换到 Antigravity"
        }
    }

    var contextDetailText: String? {
        guard let usage = contextUsage else { return nil }
        if usage.recentlyCompacted {
            return "刚刚完成上下文压缩"
        }
        guard usage.maxTokens > 0 else { return nil }
        let suffix = usage.estimatedLimit ? "，按模型窗口估算" : ""
        return "\(usage.roundedPercent)%（\(ClockText.tokens(usage.usedTokens)) / \(ClockText.tokens(usage.maxTokens))\(suffix)）"
    }

    func contextCompactHelp(threshold: Int) -> String {
        let cmd = provider.compactCommand
        let target: String
        if client == "Orca" {
            target = "切回 Orca 窗口"
        } else {
            switch provider {
            case .codex: target = "打开 Codex 会话"
            case .antigravity: target = "切回 Antigravity 窗口"
            }
        }
        guard let usage = contextUsage, usage.maxTokens > 0 else {
            return "点击复制 \(cmd) 并\(target)"
        }
        let approx = usage.estimatedLimit ? "约 " : ""
        return "当前上下文\(approx)\(ClockText.tokens(usage.usedTokens)) / \(ClockText.tokens(usage.maxTokens))（\(approx)\(usage.roundedPercent)%），已达 \(threshold)% 提醒阈值。点击复制 \(cmd) 并\(target)。"
    }
}

enum DisplayMode: String {
    case pill, widget, full
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case auto
    case compact
    case iconOnly
    case detailed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "智能（刘海时纯图标 / 平时双行）"
        case .compact: "紧凑双行（任务 + 额度）"
        case .iconOnly: "极简纯图标"
        case .detailed: "经典单行"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: "智能（推荐）"
        case .compact: "紧凑双行"
        case .iconOnly: "极简纯图标"
        case .detailed: "经典单行"
        }
    }
}

@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var runs: [AgentRun] = []
    @Published private(set) var samples: [UsageSample] = []
    @Published private(set) var manual: [UsageSample] = []
    @Published private(set) var notes: [Provider: String] = [:]
    @Published private(set) var now = Date()
    @Published private(set) var synced: Date?
    @Published private(set) var busy = false
    @Published private(set) var demo = false
    @Published private(set) var unread = Set<String>()
    @Published private(set) var dismissedWaiting = Set<String>()
    @Published var provider: Provider = .codex
    @Published var mode: DisplayMode = UserDefaults.standard.string(forKey: "displayMode").flatMap(DisplayMode.init(rawValue:)) ?? .pill {
        didSet {
            guard oldValue != mode else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "displayMode")
            onModeChange?(oldValue, mode)
            didChange?()
        }
    }
    var compact: Bool { mode != .full }
    @Published var pinned = UserDefaults.standard.object(forKey: "pinned") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(pinned, forKey: "pinned")
            applyPin()
        }
    }
    @Published var notchEnabled = UserDefaults.standard.object(forKey: "notchEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notchEnabled, forKey: "notchEnabled")
            onNotchToggle?(notchEnabled)
            didChange?()
        }
    }
    @Published var menuBarStyle: MenuBarStyle = UserDefaults.standard.string(forKey: "menuBarStyle")
        .flatMap(MenuBarStyle.init(rawValue:)) ?? .auto {
        didSet {
            guard oldValue != menuBarStyle else { return }
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "menuBarStyle")
            didChange?()
        }
    }
    var effectiveMenuBarStyle: MenuBarStyle {
        menuBarStyle == .auto ? (notchEnabled ? .iconOnly : .compact) : menuBarStyle
    }
    @Published var alerts = UserDefaults.standard.bool(forKey: "alerts")
    @Published var alertError: String?
    @Published var compactReminderEnabled: Bool = UserDefaults.standard.object(forKey: "compactReminderEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(compactReminderEnabled, forKey: "compactReminderEnabled")
            didChange?()
        }
    }
    @Published var compactThreshold: Int = {
        let raw = UserDefaults.standard.object(forKey: "compactThreshold") as? Int ?? 70
        return min(max(raw, 40), 90)
    }() {
        didSet {
            let clamped = min(max(compactThreshold, 40), 90)
            if clamped != compactThreshold {
                compactThreshold = clamped
                return
            }
            UserDefaults.standard.set(compactThreshold, forKey: "compactThreshold")
            didChange?()
        }
    }
    @Published private(set) var lastCompactedRunID: String?
    private var compactResetWork: DispatchWorkItem?
    @Published var hideDockIcon = UserDefaults.standard.bool(forKey: "hideDockIcon") {
        didSet {
            guard oldValue != hideDockIcon else { return }
            UserDefaults.standard.set(hideDockIcon, forKey: "hideDockIcon")
            onDockVisibilityChange?(hideDockIcon)
        }
    }
    @Published private(set) var launchAtLogin = false
    @Published var loginItemError: String?
    @Published private(set) var watchStatus = "正在启动实时监听…"
    @Published private(set) var agyNote = "正在检查 agy"
    @Published private(set) var agyBusy = false
    @Published private(set) var agyGroups: [String] = []
    @Published private(set) var agyEnabled = UserDefaults.standard.object(forKey: "enableAgy") as? Bool ?? true
    var activeAgyGroup: String {
        agyHistory["Gemini"] != nil ? "Gemini" : (agyGroups.first ?? "Gemini")
    }
    private var agyHistory: [String: [UsageSample]] = [:]
    @Published private(set) var codexBusy = false
    @Published private(set) var codexNote = "正在同步当前 Codex 账号…"
    @Published private(set) var customCodexRoots: [URL] = []
    @Published private(set) var extraDetectedCodexRoots: [CodexRoot] = []
    @Published var codexRootError: String?
    private var codexUsage = CodexUsageState(saved: UserDefaults.standard.data(forKey: "codexUsageByAccount"))
    private var codexRequest: Task<Void, Never>?
    private var lastCodexPoll = Date.distantPast
    private var lastAgyPoll = Date.distantPast
    private let agyStore = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AgentPulse/agy.json")
    @Published var sheet: Panel?
    enum Panel: String, Identifiable {
        case settings, entry, explanation
        var id: String { rawValue }
    }

    weak var window: NSWindow?
    var didChange: (() -> Void)?
    var onModeChange: ((DisplayMode, DisplayMode) -> Void)?
    var onNotchToggle: ((Bool) -> Void)?
    var onDockVisibilityChange: ((Bool) -> Void)?
    var onTaskCompleted: ((AgentRun) -> Void)?
    var onTaskWaiting: ((AgentRun) -> Void)?
    var onRunsUpdated: (([AgentRun]) -> Void)?

    func applyPin() {
        window?.level = pinned ? .floating : .normal
        window?.collectionBehavior = pinned ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
    }

    func setMode(_ target: DisplayMode) {
        mode = target
    }

    func toggleCompact() {
        switch mode {
        case .pill: mode = .widget
        case .widget: mode = .full
        case .full: mode = .widget
        }
    }

    func openSession(for run: AgentRun) {
        if run.status == .completed {
            acknowledge([run])
        }
        if run.client == "Orca" {
            let orcaURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.stablyai.orca")
                ?? URL(fileURLWithPath: "/Applications/Orca.app")
            if FileManager.default.fileExists(atPath: orcaURL.path) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: orcaURL, configuration: config)
                return
            }
            if let url = URL(string: "orca://"),
               NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                NSWorkspace.shared.open(url)
                return
            }
        }
        switch run.provider {
        case .codex:
            let rawID = run.id.hasPrefix("codex:") ? String(run.id.dropFirst("codex:".count)) : run.id
            if !demo, !rawID.isEmpty,
               rawID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
               let url = URL(string: "codex://threads/\(rawID)"),
               NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                NSWorkspace.shared.open(url)
                return
            }
            if let schemeURL = URL(string: "codex://"),
               let appURL = NSWorkspace.shared.urlForApplication(toOpen: schemeURL) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
            let fallback = URL(fileURLWithPath: "/Applications/ChatGPT.app")
            if FileManager.default.fileExists(atPath: fallback.path) {
                NSWorkspace.shared.openApplication(at: fallback, configuration: NSWorkspace.OpenConfiguration())
            }
        case .antigravity:
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity")
                ?? URL(fileURLWithPath: "/Applications/Antigravity.app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            } else if let url = URL(string: "antigravity://") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func openSession(byID id: String) {
        if let run = runs.first(where: { $0.id == id }) {
            openSession(for: run)
        }
    }

    func needsCompaction(_ run: AgentRun) -> Bool {
        guard compactReminderEnabled,
              run.status == .completed,
              let usage = run.contextUsage,
              !usage.recentlyCompacted,
              usage.maxTokens > 0 else { return false }
        return usage.roundedPercent >= compactThreshold
    }

    func triggerCompaction(for run: AgentRun, afterJump: (() -> Void)? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(run.provider.compactCommand, forType: .string)

        CopyToastHUD.shared.show(command: run.provider.compactCommand)

        lastCompactedRunID = run.id
        compactResetWork?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            guard let self, self.lastCompactedRunID == run.id else { return }
            self.lastCompactedRunID = nil
        }
        compactResetWork = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: reset)

        // Brief visual beat so the user sees "已复制" before macOS activates the target app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            self?.openSession(for: run)
            afterJump?()
        }
    }

    func syncNotificationAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let userHasPreference = UserDefaults.standard.object(forKey: "alerts") != nil
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                if !userHasPreference {
                    alerts = true
                    UserDefaults.standard.set(true, forKey: "alerts")
                }
            case .notDetermined:
                if !userHasPreference {
                    let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                    alerts = granted
                    UserDefaults.standard.set(granted, forKey: "alerts")
                }
            default:
                break
            }
        }
    }
    private var real: [Provider: SourceSnapshot] = [:]
    private var tracker = CompletionTracker()
    private var demoTracker = CompletionTracker()
    private let reader = Reader()
    private let watcher = FileWatcher()
    private var polling: Task<Void, Never>?
    private var needsRefresh = false
    private var pendingProviders = Set<Provider>()
    private var pendingForceUsage = false
    private var notified = Set<String>()
    private var demoData: [Provider: SourceSnapshot] = [:]
    private var forecastCache: [Provider: [WindowKind: Forecast]] = [:]

    var running: Int { runs.filter { $0.status == .running }.count }
    func isWaiting(_ run: AgentRun) -> Bool {
        run.status == .waiting && !dismissedWaiting.contains(run.waitingKey)
    }
    var waiting: Int { runs.filter { isWaiting($0) }.count }
    var pending: Int { waiting + unread.count }
    var risks: [(Provider, WindowKind)] {
        Provider.allCases.flatMap { p in
            WindowKind.allCases.compactMap { w in
                forecast(p, w).atRisk ? (p, w) : nil
            }
        }
    }
    func forecast(_ p: Provider, _ kind: WindowKind) -> Forecast {
        forecastCache[p]?[kind] ?? Forecast([], provider: p, kind: kind, now: now)
    }

    var quotaWindows: [WindowKind] {
        WindowKind.visible(for: provider, fiveHour: forecast(provider, .fiveHour))
    }

    func quotaDescription(_ provider: Provider) -> String {
        let quota = primaryQuota(provider)
        guard let sample = quota.sample, let remaining = quota.remaining else { return provider.name + " 暂无额度" }
        return "\(provider.name) · \(sample.kind.title)剩余 \(ClockText.percent(remaining))"
    }

    func primaryQuota(_ p: Provider) -> Forecast {
        let fiveHour = forecast(p, .fiveHour)
        if fiveHour.sample != nil { return fiveHour }
        return forecast(p, .weekly)
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: "usage"),
           let entries = try? JSONDecoder().decode([UsageSample].self, from: data) {
            manual = entries.filter { $0.provider != .codex }
        }
        restoreCodexManual()
        if let data = try? Data(contentsOf: agyStore),
           let history = try? JSONDecoder().decode([String: [UsageSample]].self, from: data) {
            agyHistory = history
            agyGroups = history.keys.sorted()
        }
        if !agyEnabled { agyNote = "已关闭自动采样" }
        if let storedRoots = UserDefaults.standard.stringArray(forKey: "customCodexRoots") {
            customCodexRoots = storedRoots.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        }
        refreshDetectedCodexRoots()
        syncLoginItemStatus()
    }

    func refreshDetectedCodexRoots() {
        let all = CodexDiscovery.discoverRoots(
            extraRoots: customCodexRoots,
            envCodexHome: ProcessInfo.processInfo.environment["CODEX_HOME"]
        )
        extraDetectedCodexRoots = all.filter { !$0.isPrimary && !$0.isCustom }
    }

    @discardableResult
    func addCustomCodexRoot(_ rawURL: URL) -> Bool {
        codexRootError = nil
        guard let normalized = CodexDiscovery.normalizeRoot(rawURL) else {
            codexRootError = "该目录未包含可读的 sessions 文件夹，请选择 Codex 数据目录（或其 sessions 子目录）。"
            return false
        }
        let defaultRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").standardizedFileURL
        if normalized.resolvingSymlinksInPath() == defaultRoot.resolvingSymlinksInPath() {
            codexRootError = "默认 ~/.codex 目录已在监控中，无需重复添加。"
            return false
        }
        if customCodexRoots.contains(where: { $0.resolvingSymlinksInPath() == normalized.resolvingSymlinksInPath() }) {
            codexRootError = "该目录已在自定义列表中。"
            return false
        }
        customCodexRoots.append(normalized)
        persistCustomCodexRoots()
        return true
    }

    func removeCustomCodexRoot(_ url: URL) {
        codexRootError = nil
        customCodexRoots.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        persistCustomCodexRoots()
    }

    private func persistCustomCodexRoots() {
        UserDefaults.standard.set(customCodexRoots.map(\.path), forKey: "customCodexRoots")
        refreshDetectedCodexRoots()
        watcher.updateExtraCodexRoots(customCodexRoots)
        updateWatchStatus()
        Task {
            await reader.setExtraCodexRoots(customCodexRoots)
            await refresh(providers: [.codex])
        }
    }

    func start() {
        guard polling == nil else { return }
        watcher.updateExtraCodexRoots(customCodexRoots)
        watcher.start { [weak self] providers in
            Task { await self?.refresh(providers: providers) }
        }
        updateWatchStatus()
        polling = Task { [weak self] in
            if let self {
                await self.reader.setExtraCodexRoots(self.customCodexRoots)
            }
            var lastWatcherMaintenance = Date()
            while !Task.isCancelled {
                await self?.refresh()
                let interval = (self?.running ?? 0) > 0 ? 8 : 30
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { break }
                if Date().timeIntervalSince(lastWatcherMaintenance) >= 30 {
                    lastWatcherMaintenance = Date()
                    self.refreshDetectedCodexRoots()
                    self.watcher.rebuildStreamIfNeeded()
                    self.updateWatchStatus()
                }
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
        codexRequest?.cancel()
        codexRequest = nil
        watcher.stop()
    }

    private func updateWatchStatus() {
        let labels = watcher.activeLabels
        if labels.isEmpty {
            watchStatus = "每 30 秒检查本地目录"
        } else {
            watchStatus = "实时监听 \(labels.joined(separator: " + "))（30 秒兜底）"
        }
    }

    func syncLoginItemStatus() {
        guard Bundle.main.bundleIdentifier != nil else {
            launchAtLogin = false
            return
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = (status == .enabled)
        if status == .requiresApproval {
            loginItemError = "请在系统设置的「通用 → 登录项」中允许 Agent Pulse。"
        } else if status != .notFound {
            loginItemError = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        guard Bundle.main.bundleIdentifier != nil else {
            launchAtLogin = false
            loginItemError = "请打开安装到「应用程序」的 Agent Pulse.app 后再开启开机自启。"
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginItemError = enabled
                ? "无法开启开机自启，请确认应用位于「应用程序」目录后再试。"
                : "无法关闭开机自启，请在系统设置「登录项」中调整。"
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = (status == .enabled)
        if enabled && status == .requiresApproval {
            loginItemError = "请在系统设置的「通用 → 登录项」中允许 Agent Pulse。"
        }
    }

    // Ignore legacy manual Codex samples without an account identifier.
    private var manualKey: String {
        "codexManual." + (codexUsage.accountKey ?? codexUsage.login.revision)
    }

    private func restoreCodexManual() {
        manual.removeAll { $0.provider == .codex }
        if let data = UserDefaults.standard.data(forKey: manualKey),
           let entries = try? JSONDecoder().decode([UsageSample].self, from: data) {
            manual += entries.filter { $0.provider == .codex }
        }
    }

    private func needsWarmup(for provider: Provider) -> Bool {
        WindowKind.allCases.contains { kind in
            let f = forecast(provider, kind)
            guard let sample = f.sample, !f.stale, sample.reset != .distantFuture, f.remaining != 0 else { return false }
            return f.ratePerSecond == nil
        }
    }

    private func syncCodex(force: Bool) {
        let login = CodexLogin()
        let changed = codexUsage.observe(login)
        if changed {
            codexRequest?.cancel()
            codexRequest = nil
            restoreCodexManual()
        }
        let age = Date().timeIntervalSince(lastCodexPoll)
        let interval: TimeInterval = !codexUsage.synced ? 30 : (needsWarmup(for: .codex) ? 60 : 120)
        guard codexRequest == nil, changed || force || age >= interval else { return }
        lastCodexPoll = Date()
        codexBusy = true
        codexNote = "正在同步当前 Codex 账号…"
        if changed { update() }
        codexRequest = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { CodexQuota.fetch() }
            let result = await withTaskCancellationHandler(operation: { await worker.value },
                                                          onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled else { return }
            self.codexRequest = nil
            guard login == CodexLogin() else {
                self.syncCodex(force: true)
                return
            }
            self.codexBusy = false
            let oldKey = self.manualKey
            if let result, self.codexUsage.accept(result, requested: login) {
                if oldKey != self.manualKey { self.restoreCodexManual() }
                UserDefaults.standard.set(self.codexUsage.saved, forKey: "codexUsageByAccount")
                self.codexNote = result.samples.isEmpty ? "当前账号没有可用的额度窗口" : "已同步当前账号额度"
            } else {
                self.codexNote = self.codexUsage.synced ? "同步失败，暂时显示本次登录期间最近同步的余额" : "未能同步当前账号，仅检查登录后的本机记录"
            }
            self.update()
        }
    }

    func enableAgy(_ enabled: Bool) {
        agyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "enableAgy")
        agyNote = enabled ? "正在检查 agy" : "已关闭自动采样"
        if enabled { fetchAgy() }
        update()
    }
    func fetchAgy() {
        guard !agyBusy, agyEnabled, !demo else { return }
        agyBusy = true
        lastAgyPoll = Date()
        Task {
            let result = await Task.detached(priority: .utility) { AgyUsage().fetch() }.value
            agyBusy = false
            guard agyEnabled else { return }
            agyNote = result.note
            guard !result.groups.isEmpty else { return }
            for (name, readings) in result.groups {
                agyHistory[name, default: []].append(contentsOf: readings)
            }
            let cutoff = Date().addingTimeInterval(-7 * 86400)
            agyHistory = agyHistory.mapValues { $0.filter { $0.date >= cutoff } }.filter { !$0.value.isEmpty }
            agyGroups = result.groups.keys.sorted()
            do {
                try FileManager.default.createDirectory(at: agyStore.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(agyHistory).write(to: agyStore, options: .atomic)
            } catch { agyNote = "已获取额度，但未能保存历史采样" }
            update()
        }
    }
    func refresh(providers: Set<Provider>? = nil, forceUsage: Bool = false) async {
        let target = providers ?? Set(Provider.allCases)
        if busy {
            needsRefresh = true
            pendingProviders.formUnion(target)
            if forceUsage { pendingForceUsage = true }
            return
        }
        busy = true
        var batchProviders = target
        var runForceUsage = forceUsage
        repeat {
            needsRefresh = false
            let doProviders = batchProviders.union(pendingProviders)
            let doForceUsage = runForceUsage || pendingForceUsage
            batchProviders.removeAll()
            pendingProviders.removeAll()
            runForceUsage = false
            pendingForceUsage = false
            if !demo {
                syncCodex(force: doForceUsage)
                let agyInterval: TimeInterval = needsWarmup(for: .antigravity) ? 90 : 300
                if doForceUsage || Date().timeIntervalSince(lastAgyPoll) >= agyInterval { fetchAgy() }
                real = await reader.poll(providers: doProviders)
                if synced == nil { synced = Date() }
            }
            update()
        } while needsRefresh && !Task.isCancelled
        busy = false
    }

    func toggleDemo(weeklyOnly: Bool = false) {
        demo.toggle()
        demoTracker = CompletionTracker()
        demoData = demo ? Example.make(now: Date()) : [:]
        if demo && weeklyOnly { demoData[.codex]?.samples.removeAll { $0.kind == .fiveHour } }
        if !demo { syncCodex(force: true) }
        sheet = nil
        provider = .codex
        update()
        if !demo { Task { await refresh() } }
    }

    func finishExample(_ run: AgentRun) {
        guard demo, let index = demoData[run.provider]?.runs.firstIndex(where: { $0.id == run.id }) else { return }
        var changed = run
        changed.updated = Date()
        changed.status = .completed
        changed.detail = "本轮任务已完成"
        changed.summary = "已生成最终改动并验证通过，可直接切回查看详情。"
        demoData[run.provider]?.runs[index] = changed
        update()
    }

    func acknowledge(_ items: [AgentRun]) {
        if demo { demoTracker.acknowledge(items) } else { tracker.acknowledge(items) }
        unread = demo ? demoTracker.unread : tracker.unread
        didChange?()
    }

    func dismissWaiting(_ items: [AgentRun]) {
        if demo { demoTracker.dismissWaiting(items) } else { tracker.dismissWaiting(items) }
        dismissedWaiting = demo ? demoTracker.dismissedWaiting : tracker.dismissedWaiting
        onRunsUpdated?(runs)
        didChange?()
    }

    private func update() {
        let currentNow = Date()
        let source = demo ? demoData : real
        let combined = source.values.flatMap(\.runs)
        let unique = Dictionary(combined.map { ($0.id, $0) }, uniquingKeysWith: { $0.updated >= $1.updated ? $0 : $1 })
        let ordered = unique.values.sorted {
            let ta = $0.status == .running ? $0.started : $0.updated
            let tb = $1.status == .running ? $1.started : $1.updated
            return ta == tb ? $0.id < $1.id : ta > tb
        }
        var hasEvents = false
        if demo {
            let events = demoTracker.updateEvents(ordered, now: currentNow)
            hasEvents = !events.waiting.isEmpty || !events.completed.isEmpty
            for run in events.waiting {
                onTaskWaiting?(run)
            }
            for run in events.completed {
                onTaskCompleted?(run)
            }
        } else if synced != nil {
            let events = tracker.updateEvents(ordered, now: currentNow)
            hasEvents = !events.waiting.isEmpty || !events.completed.isEmpty
            for run in events.waiting {
                let sourceTitle = run.client.isEmpty ? run.provider.name : "\(run.provider.name) (\(run.client))"
                notify(
                    title: "\(sourceTitle) · 等待你确认",
                    message: run.summary.isEmpty ? "\(run.title)（\(run.detail)）" : "\(run.title)\n\(run.summary)",
                    runID: run.id
                )
                onTaskWaiting?(run)
            }
            for run in events.completed {
                let sourceTitle = run.client.isEmpty ? run.provider.name : "\(run.provider.name) (\(run.client))"
                notify(
                    title: "\(sourceTitle) · 任务完成",
                    message: run.summary.isEmpty ? run.title : "\(run.title)\n\(run.summary)",
                    runID: run.id
                )
                onTaskCompleted?(run)
            }
        }
        onRunsUpdated?(ordered)

        let nextUnread = demo ? demoTracker.unread : tracker.unread
        let nextDismissedWaiting = demo ? demoTracker.dismissedWaiting : tracker.dismissedWaiting
        var nextNotes = source.mapValues(\.note)
        let hasAgy = agyEnabled && !agyGroups.isEmpty
        var nextSamples = source.values.flatMap(\.samples)
        if !demo {
            // A log timestamp alone cannot identify an account. Use the current
            // account snapshot as a whole, including any absent quota windows.
            let logs = source[.codex]?.samples ?? []
            nextSamples.removeAll { $0.provider == .codex }
            var codexNoteText = codexNote
            if !codexBusy || codexUsage.synced {
                if !codexUsage.synced && !codexUsage.login.hasAuth && !logs.isEmpty {
                    // Pure Orca / custom-home fallback: CodexReader already strictly isolated
                    // `logs` to the single most-active extra directory (zero subprocesses).
                    let latestDate = logs.map(\.date).max() ?? .distantPast
                    let activeKinds = Set(logs.filter { $0.date == latestDate }.map(\.kind))
                    let codexManual = manual.filter { $0.provider == .codex && activeKinds.contains($0.kind) }
                    nextSamples += logs.filter { activeKinds.contains($0.kind) } + codexManual
                    codexNoteText = "默认目录未登录，已从扩展目录会话日志只读估算额度"
                } else {
                    nextSamples += codexUsage.readings(logs: logs, manual: manual.filter { $0.provider == .codex })
                }
            }
            nextNotes[.codex] = codexNoteText
            if !hasAgy { nextSamples += manual.filter { $0.provider == .antigravity } }
            if hasAgy { nextSamples += agyHistory[activeAgyGroup] ?? [] }
        }

        let runsChanged = (runs != ordered)
        let unreadChanged = (unread != nextUnread)
        let dismissedWaitingChanged = (dismissedWaiting != nextDismissedWaiting)
        let notesChanged = (notes != nextNotes)
        let samplesChanged = (samples != nextSamples)
        let clockTick = currentNow.timeIntervalSince(now) >= 25

        var nextForecasts = forecastCache
        var forecastsChanged = false
        if samplesChanged || clockTick || forecastCache.isEmpty {
            for p in Provider.allCases {
                for kind in WindowKind.allCases {
                    let result = Forecast(nextSamples, provider: p, kind: kind, now: currentNow)
                    if nextForecasts[p]?[kind] != result {
                        nextForecasts[p, default: [:]][kind] = result
                        forecastsChanged = true
                    }
                    if alerts, !demo, result.atRisk, !result.historical, let reset = result.sample?.reset {
                        let key = "\(p == .codex ? manualKey : p.id)-\(kind.rawValue)-\(Int(reset.timeIntervalSince1970 / 60))"
                        if notified.insert(key).inserted {
                            notify(title: "\(p.name) · \(kind.title)额度预警", message: result.remaining == 0 ? "本周期额度已用完。" : "按近期速度，额度可能在重置前用完。可减少使用或切换模型。")
                        }
                    }
                }
            }
        }

        guard runsChanged || unreadChanged || dismissedWaitingChanged || notesChanged || samplesChanged || forecastsChanged || hasEvents || clockTick else {
            return
        }
        if clockTick || runsChanged || unreadChanged || dismissedWaitingChanged || samplesChanged {
            now = currentNow
        }
        if unreadChanged { unread = nextUnread }
        if dismissedWaitingChanged { dismissedWaiting = nextDismissedWaiting }
        if runsChanged { runs = ordered }
        if notesChanged { notes = nextNotes }
        if samplesChanged { samples = nextSamples }
        if forecastsChanged { forecastCache = nextForecasts }
        didChange?()
    }

    func record(_ entry: UsageSample) {
        guard !demo else { return }
        manual.removeAll { $0.date < Date().addingTimeInterval(-8 * 86400) ||
            ($0.provider == entry.provider && $0.kind == entry.kind && abs($0.date.timeIntervalSince(entry.date)) < 1) }
        manual.append(entry)
        persist()
    }
    func remove(_ entry: UsageSample) {
        manual.removeAll { $0 == entry }
        persist()
    }
    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(manual.filter { $0.provider == .antigravity }), forKey: "usage")
        UserDefaults.standard.set(try? JSONEncoder().encode(manual.filter { $0.provider == .codex }), forKey: manualKey)
        update()
    }

    func requestAlerts(_ enabled: Bool) {
        alertError = nil
        if !enabled {
            alerts = false
            UserDefaults.standard.set(false, forKey: "alerts")
            return
        }
        guard Bundle.main.bundleIdentifier != nil else {
            alertError = "请打开打包后的应用以启用系统通知。"
            return
        }
        Task {
            alerts = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            UserDefaults.standard.set(alerts, forKey: "alerts")
            if !alerts { alertError = "请在系统设置的「通知」中允许 Agent Pulse 发送通知。" }
        }
    }
    private func notify(title: String, message: String, runID: String? = nil) {
        guard alerts, !demo, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.sound = .default
        if let runID {
            content.userInfo = ["runID": runID]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

private enum Example {
    static func make(now: Date) -> [Provider: SourceSnapshot] {
        func run(_ id: String, _ provider: Provider, _ title: String, _ project: String, _ detail: String, _ seconds: Double, done: Bool = false, summary: String = "", context: ContextUsage? = nil) -> AgentRun {
            let model = [Provider.codex: "GPT-5", .antigravity: "Gemini Pro"][provider]!
            return AgentRun(id: id, provider: provider, title: title, project: project, status: done ? .completed : .running,
                            detail: done ? "本轮任务已完成" : detail, started: now.addingTimeInterval(-seconds - (done ? 864 : 0)),
                            updated: done ? now.addingTimeInterval(-seconds) : now.addingTimeInterval(-1), model: model, summary: summary,
                            contextUsage: context)
        }
        func history(_ provider: Provider, _ hour: Double, _ week: Double, _ hRate: Double, _ wRate: Double) -> [UsageSample] {
            (0...6).flatMap { i -> [UsageSample] in
                let t = Double(i)
                return [
                    UsageSample(provider: provider, kind: .fiveHour, date: now.addingTimeInterval(-1200 * t), used: 100 - hour - hRate * t / 3, reset: now.addingTimeInterval(2.8 * 3600)),
                    UsageSample(provider: provider, kind: .weekly, date: now.addingTimeInterval(-43200 * t), used: 100 - week - wRate * t / 2, reset: now.addingTimeInterval(3.5 * 86400))
                ]
            }
        }
        return [
            .codex: SourceSnapshot(runs: [
                run("1", .codex, "重构工作台的快捷指令面板", "orbit-desktop", "正在修改文件", 203,
                    context: ContextUsage(usedTokens: 112_400, maxTokens: 258_400)),
                run("2", .codex, "为支付回调补充单元测试", "studio-api", "正在运行测试", 458,
                    context: ContextUsage(usedTokens: 204_200, maxTokens: 258_400)),
                run("5", .codex, "修复登录页的键盘遮挡问题", "nomad-ios", "", 552, done: true,
                    summary: "已改用 keyboardLayoutGuide 动态避让输入框，真机与模拟器回归通过。",
                    context: ContextUsage(usedTokens: 201_550, maxTokens: 258_400))
            ], samples: history(.codex, 52, 36, 20, 15)),
            .antigravity: SourceSnapshot(runs: [
                run("3", .antigravity, "优化首页卡片的展开动效", "lumen-web", "正在预览效果", 736,
                    context: ContextUsage(usedTokens: 163_000, maxTokens: 512_000, estimatedLimit: true)),
                run("6", .antigravity, "更新组件库使用文档", "design-kit", "", 1320, done: true,
                    summary: "补齐了 Button、Modal 和 Toast 的交互示例与暗色模式说明。",
                    context: ContextUsage(usedTokens: 143_000, maxTokens: 512_000, estimatedLimit: true)),
                run("4", .antigravity, "整理深色模式配色方案", "design-kit", "", 123, done: true,
                    summary: "统一了 6 组表面层级与边框透明度，对比度均已满足 AA 标准。",
                    context: ContextUsage(usedTokens: 390_000, maxTokens: 512_000, estimatedLimit: true))
            ], samples: history(.antigravity, 72, 29, 9, 13))
        ]
    }
}
