import Foundation

public struct CodexRoot: Equatable, Hashable, Sendable, Identifiable {
    public let url: URL
    public let label: String
    public let isPrimary: Bool
    public let isOrca: Bool
    public let isCustom: Bool
    public var id: String { url.path }

    public init(url: URL, label: String, isPrimary: Bool, isOrca: Bool, isCustom: Bool) {
        self.url = url.standardizedFileURL
        self.label = label
        self.isPrimary = isPrimary
        self.isOrca = isOrca
        self.isCustom = isCustom
    }
}

public enum CodexDiscovery {
    public static func isOrcaPath(_ url: URL) -> Bool {
        let lower = url.standardizedFileURL.path.lowercased()
        return lower.contains("/library/application support/orca/")
            || lower.hasSuffix("/library/application support/orca")
            || lower.contains("/.local/share/orca/")
            || lower.hasSuffix("/.local/share/orca")
    }

    /// Validates and normalizes a user-selected or configured CODEX_HOME directory.
    /// Accepts either `<codex_home>` containing a readable `sessions/` directory,
    /// or `<codex_home>/sessions` directly (returning its parent). Rejects arbitrary
    /// broad folders (such as `~` or `~/Documents`) to prevent recursive scans and TCC prompts.
    public static func normalizeRoot(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let standardized = url.standardizedFileURL
        let files = FileManager.default
        let checkKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]

        if standardized.lastPathComponent == "sessions" {
            let parent = standardized.deletingLastPathComponent().standardizedFileURL
            guard parent.path != "/",
                  let vals = try? standardized.resourceValues(forKeys: checkKeys),
                  vals.isDirectory == true, vals.isSymbolicLink != true,
                  files.isReadableFile(atPath: standardized.path) else { return nil }
            return parent
        }

        let sessionsDir = standardized.appendingPathComponent("sessions", isDirectory: true)
        guard let vals = try? sessionsDir.resourceValues(forKeys: checkKeys),
              vals.isDirectory == true, vals.isSymbolicLink != true,
              files.isReadableFile(atPath: sessionsDir.path) else { return nil }
        return standardized
    }

    /// Discovers Codex home directories:
    /// 1. System default `~/.codex`
    /// 2. Orca runtime & multi-account homes (`~/Library/Application Support/orca/...` and `~/.local/share/orca/...`)
    /// 3. Ambient `$CODEX_HOME` (when using the real user home)
    /// 4. User-configured custom directories
    public static func discoverRoots(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraRoots: [URL] = [],
        envCodexHome: String? = nil,
        includePrimaryWithoutSessions: Bool = false
    ) -> [CodexRoot] {
        var result: [CodexRoot] = []
        var seen = Set<AnyHashable>()
        let files = FileManager.default

        func dedupeKey(for url: URL) -> AnyHashable {
            if let id = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? AnyHashable {
                return id
            }
            return url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        }

        func appendIfNew(_ rawURL: URL, label: String, isPrimary: Bool, isOrca: Bool, isCustom: Bool, requireSessions: Bool = true) {
            let candidate: URL
            if requireSessions {
                guard let normalized = normalizeRoot(rawURL) else { return }
                candidate = normalized
            } else {
                var isDir: ObjCBool = false
                guard files.fileExists(atPath: rawURL.path, isDirectory: &isDir), isDir.boolValue else { return }
                candidate = rawURL.standardizedFileURL
            }
            let key = dedupeKey(for: candidate)
            guard seen.insert(key).inserted else { return }
            result.append(CodexRoot(url: candidate, label: label, isPrimary: isPrimary, isOrca: isOrca, isCustom: isCustom))
        }

        // 1. Primary default ~/.codex
        let primary = home.appendingPathComponent(".codex", isDirectory: true)
        appendIfNew(primary, label: "Codex", isPrimary: true, isOrca: false, isCustom: false,
                    requireSessions: !includePrimaryWithoutSessions)

        // 2. Orca managed runtime & multi-account hot-swap homes
        let orcaUserDataCandidates = [
            home.appendingPathComponent("Library/Application Support/orca", isDirectory: true),
            home.appendingPathComponent("Library/Application Support/Orca", isDirectory: true)
        ]
        var seenOrcaBases = Set<AnyHashable>()
        for base in orcaUserDataCandidates {
            var isDir: ObjCBool = false
            guard files.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard seenOrcaBases.insert(dedupeKey(for: base)).inserted else { continue }

            let runtimeHome = base.appendingPathComponent("codex-runtime-home/home", isDirectory: true)
            appendIfNew(runtimeHome, label: "Orca", isPrimary: false, isOrca: true, isCustom: false)

            let accountsRoot = base.appendingPathComponent("codex-accounts", isDirectory: true)
            for accountHome in childHomes(under: accountsRoot) {
                appendIfNew(accountHome, label: "Orca", isPrimary: false, isOrca: true, isCustom: false)
            }
        }

        let guestAccountsRoot = home.appendingPathComponent(".local/share/orca/codex-accounts", isDirectory: true)
        for accountHome in childHomes(under: guestAccountsRoot) {
            appendIfNew(accountHome, label: "Orca", isPrimary: false, isOrca: true, isCustom: false)
        }

        // 3. Ambient $CODEX_HOME if provided
        if let envPath = envCodexHome?.trimmingCharacters(in: .whitespacesAndNewlines), !envPath.isEmpty {
            let envURL = URL(fileURLWithPath: envPath, isDirectory: true)
            let orca = isOrcaPath(envURL)
            appendIfNew(envURL, label: orca ? "Orca" : envURL.lastPathComponent, isPrimary: false, isOrca: orca, isCustom: false)
        }

        // 4. User-configured custom directories
        for extra in extraRoots {
            let orca = isOrcaPath(extra)
            let label = orca ? "Orca" : extra.standardizedFileURL.lastPathComponent
            appendIfNew(extra, label: label, isPrimary: false, isOrca: orca, isCustom: true)
        }

        return result
    }

    private static func childHomes(under accountsRoot: URL) -> [URL] {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(
            at: accountsRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries.compactMap { entry in
            guard let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isDirectory == true, vals.isSymbolicLink != true else { return nil }
            return entry.appendingPathComponent("home", isDirectory: true)
        }
    }
}

/// Read on the monitor's serial queue. Never opens auth.json or starts the CLI.
public final class CodexReader {
    private let home: URL
    private let envCodexHome: String?
    private var extraRoots: [URL]
    private var sessions: [URL: Rollout] = [:]
    private var titleCaches: [URL: (modified: Date, titles: [String: String])] = [:]
    private let orcaTitles: OrcaSessionTitleIndex

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraRoots: [URL] = [],
        envCodexHome: String? = nil
    ) {
        self.home = home.standardizedFileURL
        self.extraRoots = extraRoots
        self.orcaTitles = OrcaSessionTitleIndex(home: self.home)
        if let envCodexHome {
            self.envCodexHome = envCodexHome
        } else if home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            self.envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        } else {
            self.envCodexHome = nil
        }
    }

    public func updateExtraRoots(_ roots: [URL]) {
        extraRoots = roots
    }

    public func discoveredRoots() -> [CodexRoot] {
        CodexDiscovery.discoverRoots(home: home, extraRoots: extraRoots, envCodexHome: envCodexHome)
    }

    public func read(now: Date = Date()) -> SourceSnapshot {
        let cutoff = now.addingTimeInterval(-WindowKind.weekly.duration)
        let roots = discoveredRoots()
        guard !roots.isEmpty else {
            sessions.removeAll()
            titleCaches.removeAll()
            return SourceSnapshot(note: "未找到可读的 Codex 会话目录")
        }

        // A thread can be resumed months after its creation date, so use mtime, not the date in its path.
        var incomplete = false
        var recent: [CodexLogFile] = []
        for root in roots {
            let directory = root.url.appendingPathComponent("sessions", isDirectory: true)
            enumerateSessionLogs(in: directory, root: root, cutoff: cutoff, depth: 0, maxDepth: 4,
                                 into: &recent, incomplete: &incomplete)
        }
        recent.sort { $0.modified > $1.modified }

        let activeRootURLs = Set(roots.map(\.url))
        titleCaches = titleCaches.filter { activeRootURLs.contains($0.key) }
        for root in roots {
            refreshTitles(for: root.url)
        }
        orcaTitles.refresh()

        var next: [URL: Rollout] = [:]
        var runs: [String: AgentRun] = [:]
        var primarySamples: [UsageSample] = []
        var extraSamplesByRoot: [URL: (latest: Date, samples: [UsageSample])] = [:]
        var snapshot = SourceSnapshot()
        let limit = 256
        for file in recent.prefix(limit) {
            autoreleasepool {
                let log = sessions[file.url].flatMap { $0.canReuse(for: file) ? $0 : nil } ?? Rollout()
                do {
                    try log.refresh(file)
                } catch {
                    incomplete = true
                    return
                }
                next[file.url] = log
                guard !log.internalThread else { return }
                let indexTitle = titleCaches[file.root.url]?.titles[log.id]
                let orcaTitle = orcaTitles.codexTitle(for: log.id)
                let client = (file.root.isOrca || log.isOrcaOriginator || orcaTitle != nil) ? "Orca" : ""
                let title = (client == "Orca") ? (orcaTitle ?? indexTitle) : (indexTitle ?? orcaTitle)
                if let run = log.run(named: title, client: client, now: now), run.updated >= cutoff,
                   run.updated <= now.addingTimeInterval(60) {
                    if let existing = runs[run.id] {
                        if run.updated > existing.updated || (run.updated == existing.updated && !run.client.isEmpty && existing.client.isEmpty) {
                            runs[run.id] = run
                        }
                    } else {
                        runs[run.id] = run
                    }
                }
                let recentSamples = log.samples.filter { $0.date >= cutoff }
                if !recentSamples.isEmpty {
                    if file.root.isPrimary {
                        primarySamples.append(contentsOf: recentSamples)
                    } else {
                        var bucket = extraSamplesByRoot[file.root.url] ?? (.distantPast, [])
                        if let maxDate = recentSamples.map(\.date).max(), maxDate > bucket.latest {
                            bucket.latest = maxDate
                        }
                        bucket.samples.append(contentsOf: recentSamples)
                        extraSamplesByRoot[file.root.url] = bucket
                    }
                }
            }
        }
        sessions = next
        snapshot.runs = runs.values.sorted { $0.updated > $1.updated }

        // Strictly isolate quota samples by account home: never mix extra/Orca account
        // rate-limit samples into the primary ~/.codex account's forecast series.
        // Only fall back to the single most-active extra home when ~/.codex has no auth & no samples.
        let primaryAuthPath = home.appendingPathComponent(".codex/auth.json").path
        let primaryHasAuth = FileManager.default.fileExists(atPath: primaryAuthPath)
        if !primarySamples.isEmpty || primaryHasAuth {
            snapshot.samples = primarySamples.sorted { $0.date < $1.date }
        } else if let bestExtra = extraSamplesByRoot.values.max(by: { $0.latest < $1.latest }) {
            snapshot.samples = bestExtra.samples.sorted { $0.date < $1.date }
        }

        if incomplete {
            snapshot.note = "部分 Codex 记录暂时无法读取"
        } else if recent.count > limit {
            snapshot.note = "已读取最近 \(limit) 个 Codex 日志"
        } else if snapshot.runs.isEmpty && snapshot.samples.isEmpty {
            snapshot.note = "近 7 天没有可识别的 Codex 记录"
        } else if snapshot.samples.isEmpty {
            snapshot.note = "会话日志未提供额度记录"
        }
        return snapshot
    }

    private func enumerateSessionLogs(
        in directory: URL,
        root: CodexRoot,
        cutoff: Date,
        depth: Int,
        maxDepth: Int,
        into recent: inout [CodexLogFile],
        incomplete: inout Bool
    ) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileResourceIdentifierKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            if depth == 0 { incomplete = true }
            return
        }
        for url in entries {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                if depth < maxDepth {
                    enumerateSessionLogs(in: url, root: root, cutoff: cutoff, depth: depth + 1, maxDepth: maxDepth,
                                         into: &recent, incomplete: &incomplete)
                }
                continue
            }
            guard values.isRegularFile == true, url.pathExtension == "jsonl",
                  let modified = values.contentModificationDate, modified >= cutoff,
                  let size = values.fileSize else { continue }
            recent.append(CodexLogFile(url: url, root: root, modified: modified, size: size,
                                       identifier: values.fileResourceIdentifier as? AnyHashable))
        }
    }

    private func refreshTitles(for rootURL: URL) {
        let url = rootURL.appendingPathComponent("session_index.jsonl")
        guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]),
              attrs.isSymbolicLink != true, let modified = attrs.contentModificationDate else {
            titleCaches.removeValue(forKey: rootURL)
            return
        }
        if titleCaches[rootURL]?.modified == modified { return }
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        do {
            let size = try file.seekToEnd()
            try file.seek(toOffset: size > 1_048_576 ? size - 1_048_576 : 0)
            let data = try file.read(upToCount: 1_048_576) ?? Data()
            var titles: [String: String] = [:]
            for line in data.split(separator: 10) {
                guard let item = try? JSONSerialization.jsonObject(with: line) as? JSONObject,
                      let id = item["id"] as? String, let name = item["thread_name"] as? String,
                      let title = Rollout.title(name) else { continue }
                titles[id] = title
            }
            titleCaches[rootURL] = (modified, titles)
        } catch { /* Fallback to the rollout title. */ }
    }
}

private typealias JSONObject = [String: Any]

private struct CodexLogFile {
    let url: URL
    let root: CodexRoot
    let modified: Date
    let size: Int
    let identifier: AnyHashable?
}

private final class Rollout {
    private struct PendingAsyncInput {
        let callID: String
        let detail: String
        let prompt: String
        let time: Date
    }

    private struct PendingEscalation {
        let callID: String
        let detail: String
        let prompt: String
        let time: Date
        let autoReviewed: Bool
    }

    private(set) var id = ""
    private(set) var internalThread = false
    private(set) var samples: [UsageSample] = []
    private var originator = ""
    var isOrcaOriginator: Bool {
        originator.lowercased().contains("orca")
    }
    private var title: String?
    private var folder: String?
    private var model = ""
    private var started: Date?
    private var updated: Date?
    private var status = RunStatus.unknown
    private var detail = "等待活动记录"
    private var summary = ""
    private var inferred = false
    private var lastContextTokens = 0
    private var contextWindowLimit = 0
    private var recentlyCompacted = false

    private var approvalPolicy = ""
    private var approvalsReviewer = ""
    private var pendingAsyncInput: PendingAsyncInput?
    private var pendingSyncWaitingCallID: String?
    private var pendingEscalation: PendingEscalation?
    private var completedAfterPendingInput: (detail: String, summary: String, updated: Date)?

    private var offset = 0
    private var fileInfo: CodexLogFile?
    private var discardingLongLine = false

    func canReuse(for log: CodexLogFile) -> Bool {
        guard let old = fileInfo, old.identifier == log.identifier else { return false }
        return old.size < log.size || (old.size == log.size && old.modified == log.modified)
    }

    func refresh(_ info: CodexLogFile) throws {
        if fileInfo?.size == info.size { return }
        fileInfo = info
        guard !internalThread else { return }
        let size = info.size
        let file = try FileHandle(forReadingFrom: info.url)
        defer { try? file.close() }
        // Skip giant media/tool payloads. Leave an incomplete JSON object on disk
        // so the next refresh retries just that line when more data is appended.
        let lineFeed = Data([10])
        let maxLine = 128 * 1024
        let chunk = 512 * 1024
        let tail = 64 * 1024 * 1024
        try file.seek(toOffset: UInt64(offset))
        while offset < size {
            var shouldStop = false
            var readError: Error?
            autoreleasepool {
                do {
                    guard let data = try file.read(upToCount: min(chunk, size - offset)), !data.isEmpty else {
                        shouldStop = true
                        return
                    }
                    var start = data.startIndex
                    while let newline = data.range(of: lineFeed, in: start..<data.endIndex)?.lowerBound {
                        if !discardingLongLine && newline - start <= maxLine {
                            autoreleasepool {
                                consume(data[start..<newline])
                            }
                            if internalThread {
                                shouldStop = true
                                return
                            }
                        }
                        discardingLongLine = false
                        start = newline + 1
                    }
                    let readEnd = offset + data.count
                    if readEnd == size || data.count < chunk {
                        let last = data[start...]
                        offset = readEnd - last.count
                        if !discardingLongLine, !last.isEmpty, last.count <= maxLine,
                           (try? JSONSerialization.jsonObject(with: last) as? JSONObject) != nil {
                            consume(last)
                            offset = readEnd
                        }
                        shouldStop = true
                        return
                    }
                    if start == data.startIndex {
                        discardingLongLine = true
                        offset = readEnd
                    } else {
                        offset += start - data.startIndex
                    }
                    // Always read the header first. For exceptionally large logs, jump to the recent tail.
                    if size - offset > tail {
                        offset = size - tail
                        discardingLongLine = true
                    }
                    try file.seek(toOffset: UInt64(offset))
                } catch {
                    readError = error
                }
            }
            if let readError { throw readError }
            if shouldStop { break }
        }
    }

    private func clearPendingWaiting() {
        pendingAsyncInput = nil
        pendingSyncWaitingCallID = nil
        pendingEscalation = nil
        completedAfterPendingInput = nil
    }

    private func consume(_ data: Data) {
        guard let row = try? JSONSerialization.jsonObject(with: data) as? JSONObject,
              let type = row["type"] as? String else { return }
        if type == "compacted" {
            recentlyCompacted = true
            return
        }
        guard let payload = row["payload"] as? JSONObject else { return }
        if type == "session_meta" {
            // Spawned agents and approval reviews contain copies of the parent's turns.
            internalThread = (payload["source"] as? JSONObject)?["subagent"] != nil ||
                (payload["source"] as? String) == "subagent" || payload["parent_thread_id"] is String ||
                ["subagent", "guardian_review"].contains(payload["thread_source"] as? String ?? "")
            id = payload["id"] as? String ?? payload["session_id"] as? String ?? ""
            folder = payload["cwd"] as? String
            originator = payload["originator"] as? String ?? originator
            if let win = (payload["context_window"] as? NSNumber)?.intValue, win > 0 {
                contextWindowLimit = win
            }
            return
        }
        if type == "turn_context" {
            model = payload["model"] as? String ?? model
            folder = payload["cwd"] as? String ?? folder
            approvalPolicy = payload["approval_policy"] as? String ?? approvalPolicy
            approvalsReviewer = payload["approvals_reviewer"] as? String ?? approvalsReviewer
            return
        }
        guard type == "response_item" || type == "event_msg",
              let timestamp = row["timestamp"] as? String,
              let time = (try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ??
                         (try? Date(timestamp, strategy: .iso8601)),
              let event = payload["type"] as? String else { return }

        if type == "response_item" {
            if event == "message", payload["role"] as? String == "user",
               let content = payload["content"] as? [JSONObject] {
                let texts = content.compactMap { $0["text"] as? String }
                if texts.contains(where: { $0.contains("<send_user_message_question_reply>") }) {
                    pendingAsyncInput = nil
                    completedAfterPendingInput = nil
                    set(.running, "正在处理你的回复", time)
                    return
                }
                if let name = texts.compactMap(Self.title).first {
                    if title == nil { title = name }
                    clearPendingWaiting()
                    if status != .running { set(.running, "正在处理请求", time, inferred: true) }
                }
            } else if event == "message", payload["phase"] as? String == "final_answer" {
                let text = Self.extractContentText(payload["content"])
                let excerpt = text.map { SummaryText.excerpt($0) } ?? ""
                if let asyncInput = pendingAsyncInput,
                   Self.shouldRetainAsyncWaitingOnCompletion(asyncInput: asyncInput, completionTime: time, message: text) {
                    completedAfterPendingInput = ("已生成最终回复", excerpt.isEmpty ? (completedAfterPendingInput?.summary ?? "") : excerpt, time)
                } else {
                    clearPendingWaiting()
                    if !excerpt.isEmpty { summary = excerpt }
                    set(.completed, "已生成最终回复", time, inferred: true)
                }
            } else if event == "function_call" || event == "custom_tool_call" {
                let name = payload["name"] as? String ?? ""
                let callID = payload["call_id"] as? String ?? ""
                let rawInput = payload["arguments"] ?? payload["input"]
                switch name {
                case "request_user_input_async":
                    let prompt = Self.extractWaitingPrompt(fromArguments: rawInput) ?? ""
                    pendingAsyncInput = PendingAsyncInput(callID: callID, detail: "等待你补充信息", prompt: prompt, time: time)
                    completedAfterPendingInput = nil
                    if !prompt.isEmpty { summary = prompt }
                    set(.waiting, "等待你补充信息", time)
                case "request_user_input", "ask_user", "request_permissions", "elicitation":
                    let prompt = Self.extractWaitingPrompt(fromArguments: rawInput) ?? ""
                    let waitDetail = (name == "request_permissions") ? "等待你审批权限" : "等待你补充信息"
                    pendingSyncWaitingCallID = callID.isEmpty ? nil : callID
                    if !prompt.isEmpty { summary = prompt }
                    set(.waiting, waitDetail, time)
                default:
                    if approvalPolicy != "never", let escPrompt = Self.extractEscalationPrompt(from: rawInput) {
                        let isAuto = approvalsReviewer == "auto_review"
                        pendingEscalation = PendingEscalation(
                            callID: callID, detail: "等待你审批操作", prompt: escPrompt, time: time, autoReviewed: isAuto
                        )
                        if pendingAsyncInput == nil {
                            if isAuto {
                                set(.running, "正在审核权限请求", time)
                            } else {
                                if !escPrompt.isEmpty { summary = escPrompt }
                                set(.waiting, "等待你审批操作", time)
                            }
                        }
                    } else if pendingAsyncInput == nil && pendingSyncWaitingCallID == nil && pendingEscalation == nil {
                        switch name {
                        case "apply_patch": set(.running, "正在修改文件", time)
                        case "exec_command", "exec", "shell_command": set(.running, "正在执行命令", time)
                        default: set(.running, "正在调用工具", time)
                        }
                    }
                }
            } else if event == "function_call_output" || event == "custom_tool_call_output" {
                let callID = payload["call_id"] as? String ?? ""
                if let esc = pendingEscalation, callID.isEmpty || esc.callID == callID {
                    pendingEscalation = nil
                }
                if let asyncInput = pendingAsyncInput {
                    if callID == asyncInput.callID {
                        // Async user-input tool immediately returns {"accepted":true} while waiting for user reply.
                        return
                    }
                    // Keep surfacing the unanswered async user question instead of clobbering it with background tool results.
                    return
                }
                if let syncID = pendingSyncWaitingCallID {
                    if !callID.isEmpty && syncID != callID { return }
                    pendingSyncWaitingCallID = nil
                }
                set(.running, "正在处理工具结果", time)
            }
            return
        }
        switch event {
        case "thread_settings_applied":
            if let settings = payload["thread_settings"] as? JSONObject {
                model = settings["model"] as? String ?? model
                approvalPolicy = settings["approval_policy"] as? String ?? approvalPolicy
                approvalsReviewer = settings["approvals_reviewer"] as? String ?? approvalsReviewer
            }
        case "task_started", "turn_started":
            clearPendingWaiting()
            started = time
            summary = ""
            set(.running, "正在处理请求", time)
        case "user_message":
            if title == nil, let text = payload["message"] as? String { title = Self.title(text) }
            clearPendingWaiting()
            if status != .running { set(.running, "正在处理请求", time, inferred: true) }
        case "task_complete", "turn_complete":
            pendingSyncWaitingCallID = nil
            pendingEscalation = nil
            let lastMessage = payload["last_agent_message"] as? String
            let excerpt = lastMessage.map { SummaryText.excerpt($0) } ?? ""
            if let asyncInput = pendingAsyncInput,
               Self.shouldRetainAsyncWaitingOnCompletion(asyncInput: asyncInput, completionTime: time, message: lastMessage) {
                completedAfterPendingInput = ("本轮任务已完成", excerpt.isEmpty ? (completedAfterPendingInput?.summary ?? "") : excerpt, time)
            } else {
                clearPendingWaiting()
                if !excerpt.isEmpty { summary = excerpt }
                set(.completed, "本轮任务已完成", time)
            }
        case "turn_aborted", "task_aborted":
            clearPendingWaiting()
            set(.stopped, "任务已中断", time)
        case "shutdown_complete":
            clearPendingWaiting()
            if status == .running || status == .waiting { set(.stopped, "会话已关闭", time) }
        case "error", "task_failed":
            clearPendingWaiting()
            set(.stopped, "执行遇到错误", time)
        case let waitEvent where Self.isWaitingEvent(waitEvent):
            if let prompt = Self.extractWaitingPrompt(fromPayload: payload) {
                summary = prompt
            }
            set(.waiting, Self.waitingDetail(forEvent: waitEvent), time)
        case "item_completed":
            guard let item = payload["item"] as? JSONObject, let kind = item["type"] as? String else { return }
            if kind == "UserMessage" {
                // Lightweight user-message confirmation (also fires even if response_item/message exceeded maxLine due to images).
                if pendingAsyncInput != nil || pendingSyncWaitingCallID != nil || pendingEscalation != nil || status != .running {
                    clearPendingWaiting()
                    set(.running, "正在处理请求", time, inferred: true)
                }
                return
            }
            if let asyncInput = pendingAsyncInput,
               let itemID = item["id"] as? String, !asyncInput.callID.isEmpty, itemID == asyncInput.callID {
                // Codex emits an AgentMessage(phase=final_answer) echoing request_user_input_async with the same call_id.
                return
            }
            if item["phase"] as? String == "final_answer" {
                let text = Self.extractContentText(item["content"]) ?? (item["text"] as? String)
                let excerpt = text.map { SummaryText.excerpt($0) } ?? ""
                if let asyncInput = pendingAsyncInput,
                   Self.shouldRetainAsyncWaitingOnCompletion(asyncInput: asyncInput, completionTime: time, message: text) {
                    completedAfterPendingInput = ("已生成最终回复", excerpt.isEmpty ? (completedAfterPendingInput?.summary ?? "") : excerpt, time)
                } else {
                    clearPendingWaiting()
                    if !excerpt.isEmpty { summary = excerpt }
                    set(.completed, "已生成最终回复", time, inferred: true)
                }
            } else if status == .running && pendingAsyncInput == nil && pendingEscalation == nil {
                let descriptions = ["CommandExecution": "正在处理命令结果", "Reasoning": "正在分析任务",
                                    "FileChange": "正在检查更改", "SubAgentActivity": "正在协作处理任务",
                                    "McpToolCall": "正在处理工具结果"]
                set(.running, descriptions[kind] ?? "正在处理请求", time)
            }
        case "context_compacted", "thread_compacted":
            recentlyCompacted = true
        case "token_count":
            if status == .running { updated = time }
            if let limits = payload["rate_limits"] as? JSONObject { record(limits, at: time) }
            if let info = payload["info"] as? JSONObject { recordContext(info) }
        default: break
        }
    }

    private func recordContext(_ info: JSONObject) {
        if let win = (info["model_context_window"] as? NSNumber)?.intValue, win > 0 {
            contextWindowLimit = win
        }
        if let last = info["last_token_usage"] as? JSONObject {
            let total = (last["total_tokens"] as? NSNumber)?.intValue ?? 0
            let input = (last["input_tokens"] as? NSNumber)?.intValue ?? 0
            let output = (last["output_tokens"] as? NSNumber)?.intValue ?? 0
            let used = total > 0 ? total : (input + output)
            if used > 0 {
                lastContextTokens = used
                recentlyCompacted = false
            }
        }
    }

    private var currentContextUsage: ContextUsage? {
        guard lastContextTokens > 0 || recentlyCompacted else { return nil }
        if contextWindowLimit > 0 {
            return ContextUsage(
                usedTokens: lastContextTokens,
                maxTokens: contextWindowLimit,
                estimatedLimit: false,
                recentlyCompacted: recentlyCompacted
            )
        }
        return nil
    }

    private func record(_ limits: JSONObject, at date: Date) {
        guard (limits["limit_id"] as? String ?? "codex") == "codex" else { return }
        for slot in ["primary", "secondary"] {
            guard let entry = limits[slot] as? JSONObject, let minutes = entry["window_minutes"] as? Int,
                  let kind = WindowKind.allCases.first(where: { $0.duration == Double(minutes) * 60 }),
                  let used = entry["used_percent"] as? Double, (0...100).contains(used),
                  let epoch = entry["resets_at"] as? Double else { continue }
            let reset = Date(timeIntervalSince1970: epoch)
            guard reset > date, reset.timeIntervalSince(date) <= kind.duration + 300 else { continue }
            samples.append(UsageSample(provider: .codex, kind: kind, date: date, used: used, reset: reset))
        }
    }

    private func set(_ status: RunStatus, _ detail: String, _ time: Date, inferred: Bool = false) {
        if started == nil || (status == .running && (self.status == .completed || self.status == .stopped)) {
            started = time
        }
        if status == .running && self.status != .running {
            summary = ""
        }
        self.status = status
        self.detail = detail
        self.inferred = inferred
        updated = time
    }

    private static func isWaitingEvent(_ event: String) -> Bool {
        switch event {
        case "request_user_input", "request_user_input_async", "user_input_request",
             "exec_approval_request", "apply_patch_approval_request",
             "command_approval_request", "file_change_approval_request",
             "mcp_tool_call_approval_request", "permission_request",
             "request_permissions", "elicitation_request":
            return true
        default:
            return event.hasSuffix("_approval_request") || event.hasSuffix("_user_input_request")
        }
    }

    private static func waitingDetail(forEvent event: String) -> String {
        if event.contains("user_input") || event.contains("elicitation") {
            return "等待你补充信息"
        }
        if event.contains("patch") || event.contains("file_change") {
            return "等待你审批文件修改"
        }
        if event.contains("exec") || event.contains("command") {
            return "等待你审批命令"
        }
        if event.contains("permission") {
            return "等待你审批权限"
        }
        return "等待你确认操作"
    }

    private static func extractContentText(_ content: Any?) -> String? {
        guard let items = content as? [JSONObject] else { return content as? String }
        return items.compactMap { $0["text"] as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func extractWaitingPrompt(fromPayload payload: JSONObject) -> String? {
        if let questions = payload["questions"] as? [JSONObject] {
            for question in questions {
                for key in ["question", "title", "prompt", "text", "header"] {
                    if let q = question[key] as? String {
                        let excerpt = SummaryText.excerpt(q)
                        if !excerpt.isEmpty { return excerpt }
                    }
                }
            }
        }
        for key in ["justification", "reason", "message", "prompt", "command", "cmd", "parsed_cmd"] {
            if let text = payload[key] as? String {
                let excerpt = SummaryText.excerpt(text)
                if !excerpt.isEmpty { return excerpt }
            }
            if let parts = payload[key] as? [String], !parts.isEmpty {
                let excerpt = SummaryText.excerpt(parts.joined(separator: " "))
                if !excerpt.isEmpty { return excerpt }
            }
        }
        return nil
    }

    private static func extractWaitingPrompt(fromArguments arguments: Any?) -> String? {
        if let obj = arguments as? JSONObject { return extractWaitingPrompt(fromPayload: obj) }
        guard let text = arguments as? String,
              let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return nil }
        return extractWaitingPrompt(fromPayload: obj)
    }

    private static func extractEscalationPrompt(from raw: Any?) -> String? {
        if let obj = raw as? JSONObject {
            let escalated = (obj["sandbox_permissions"] as? String) == "require_escalated"
                || (obj["with_escalated_permissions"] as? Bool) == true
            guard escalated else { return nil }
            return extractWaitingPrompt(fromPayload: obj) ?? ""
        }
        guard let text = raw as? String else { return nil }
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? JSONObject {
            return extractEscalationPrompt(from: obj)
        }
        guard text.contains("require_escalated") && text.contains("sandbox_permissions") else { return nil }
        let patterns = [
            #"justification\s*:\s*"((?:[^"\\]|\\.)*)""#,
            #"justification\s*:\s*'((?:[^'\\]|\\.)*)'"#,
            #"reason\s*:\s*"((?:[^"\\]|\\.)*)""#,
            #"reason\s*:\s*'((?:[^'\\]|\\.)*)'"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text) {
                let unescaped = String(text[range])
                    .replacingOccurrences(of: #"\""#, with: "\"")
                    .replacingOccurrences(of: #"\'"#, with: "'")
                    .replacingOccurrences(of: #"\n"#, with: " ")
                let excerpt = SummaryText.excerpt(unescaped)
                if !excerpt.isEmpty { return excerpt }
            }
        }
        return ""
    }

    private static func shouldRetainAsyncWaitingOnCompletion(asyncInput: PendingAsyncInput, completionTime: Date, message: String?) -> Bool {
        // If Codex kept working for >3 minutes after an unanswered async question and then finished,
        // it bypassed the optional question rather than pausing for it.
        guard completionTime.timeIntervalSince(asyncInput.time) <= 180 else { return false }
        let text = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true }
        let lower = text.lowercased()
        let cues = [
            "等待你确认", "等你确认", "等待确认", "请确认", "是否确认", "等待回复", "等待你回复",
            "尚未下载", "尚未安装", "尚未执行", "待你确认", "请回复", "请告知",
            "waiting for your confirmation", "awaiting confirmation", "please confirm",
            "let me know", "?", "？"
        ]
        return cues.contains { lower.contains($0) }
    }

    static func title(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("<"), !value.hasPrefix("# AGENTS.md") else { return nil }

        // Orca prepends carried-over conversation context when switching providers mid-chat.
        if value.hasPrefix("[Conversation context carried over")
            || value.range(of: "[End of prior conversation context.", options: .caseInsensitive) != nil {
            if let endMarker = value.range(of: "[End of prior conversation context.", options: .caseInsensitive),
               let closingBracket = value[endMarker.upperBound...].firstIndex(of: "]") {
                value = String(value[value.index(after: closingBracket)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if value.hasPrefix("[Conversation context carried over") {
                return nil
            }
        }

        // Strip leading attachment placeholders such as "[Image #1] ".
        while value.hasPrefix("[Image #"),
              let closingBracket = value.firstIndex(of: "]") {
            let inside = value[value.index(value.startIndex, offsetBy: 8)..<closingBracket]
            guard !inside.isEmpty, inside.allSatisfy(\.isNumber) else { break }
            value = String(value[value.index(after: closingBracket)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !value.isEmpty, !value.hasPrefix("<"), !value.hasPrefix("# AGENTS.md"), !value.hasPrefix("[Orca:") else {
            return nil
        }
        let prompt = value.components(separatedBy: "## My request for Codex:").last ?? value
        let short = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return short.isEmpty ? nil : String(short.prefix(72))
    }

    func run(named name: String?, client: String = "", now: Date) -> AgentRun? {
        guard !id.isEmpty, let updated, let started else { return nil }
        let location = folder.flatMap { $0.hasPrefix("/") ? $0 : nil }

        let context = currentContextUsage

        // If a turn completed while explicitly awaiting confirmation for a recent async question,
        // surface .waiting for 10 minutes and gracefully fall back to .completed afterwards.
        if let asyncInput = pendingAsyncInput, let finished = completedAfterPendingInput,
           now.timeIntervalSince(asyncInput.time) > 600 {
            return AgentRun(id: "codex:\(id)", provider: .codex, title: name ?? title ?? "Codex 任务",
                            project: location.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Codex",
                            status: .completed, detail: finished.detail,
                            started: min(started, finished.updated), updated: finished.updated,
                            model: model, folder: location, inferred: false,
                            summary: finished.summary, client: client, contextUsage: context)
        }

        // Under Guardian auto_review, fast auto-approvals finish in ~3-8s.
        // If an escalated call remains unresolved past 12s, infer manual approval wait.
        if pendingAsyncInput == nil, status == .running, approvalPolicy != "never",
           let esc = pendingEscalation, esc.autoReviewed {
            let escAge = now.timeIntervalSince(esc.time)
            if escAge >= 12 && escAge <= 3600 {
                return AgentRun(id: "codex:\(id)", provider: .codex, title: name ?? title ?? "Codex 任务",
                                project: location.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Codex",
                                status: .waiting, detail: esc.detail,
                                started: min(started, esc.time), updated: esc.time,
                                model: model, folder: location, inferred: true,
                                summary: esc.prompt, client: client, contextUsage: context)
            }
        }

        let age = now.timeIntervalSince(updated)
        let stale = (status == .running && age > 30 * 60) || (status == .waiting && age > 3600)
        let resolvedStatus = stale ? .unknown : status
        return AgentRun(id: "codex:\(id)", provider: .codex, title: name ?? title ?? "Codex 任务",
                        project: location.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Codex",
                        status: resolvedStatus, detail: stale ? "长时间没有新记录，状态待确认" : detail,
                        started: min(started, updated), updated: updated, model: model, folder: location,
                        inferred: stale || inferred,
                        summary: (resolvedStatus == .completed || resolvedStatus == .waiting) ? summary : "",
                        client: client, contextUsage: context)
    }
}
