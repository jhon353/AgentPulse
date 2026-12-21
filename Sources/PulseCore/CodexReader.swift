import Foundation

/// Read on the monitor's serial queue. Never opens auth.json or starts the CLI.
public final class CodexReader {
    private let root: URL
    private var sessions: [URL: Rollout] = [:]
    private var titles: [String: String] = [:]
    private var indexModified: Date?

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        root = home.appendingPathComponent(".codex", isDirectory: true)
    }

    public func read(now: Date = Date()) -> SourceSnapshot {
        let cutoff = now.addingTimeInterval(-WindowKind.weekly.duration)
        let directory = root.appendingPathComponent("sessions", isDirectory: true)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .fileResourceIdentifierKey]
        var incomplete = false
        guard FileManager.default.isReadableFile(atPath: directory.path),
              let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                  options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                      incomplete = true
                      return true
                  }) else {
            sessions.removeAll()
            return SourceSnapshot(note: "未找到可读的 Codex 会话目录")
        }

        // A thread can be resumed months after its creation date, so use mtime, not the date in its path.
        var recent: [CodexLogFile] = []
        for case let url as URL in files where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, modified >= cutoff,
                  let size = values.fileSize else { continue }
            recent.append(CodexLogFile(url: url, modified: modified, size: size, identifier: values.fileResourceIdentifier as? AnyHashable))
        }
        recent.sort { $0.modified > $1.modified }
        refreshTitles()
        var next: [URL: Rollout] = [:]
        var runs: [String: AgentRun] = [:]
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
                if let run = log.run(named: titles[log.id], now: now), run.updated >= cutoff,
                   run.updated <= now.addingTimeInterval(60), run.updated > (runs[run.id]?.updated ?? .distantPast) {
                    runs[run.id] = run
                }
                snapshot.samples.append(contentsOf: log.samples.filter { $0.date >= cutoff })
            }
        }
        sessions = next
        snapshot.runs = runs.values.sorted { $0.updated > $1.updated }
        snapshot.samples.sort { $0.date < $1.date }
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

    private func refreshTitles() {
        let url = root.appendingPathComponent("session_index.jsonl")
        guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]),
              attrs.isSymbolicLink != true, let modified = attrs.contentModificationDate else {
            titles.removeAll()
            indexModified = nil
            return
        }
        guard indexModified != modified, let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        do {
            let size = try file.seekToEnd()
            try file.seek(toOffset: size > 1_048_576 ? size - 1_048_576 : 0)
            let data = try file.read(upToCount: 1_048_576) ?? Data()
            titles.removeAll()
            for line in data.split(separator: 10) {
                guard let item = try? JSONSerialization.jsonObject(with: line) as? JSONObject,
                      let id = item["id"] as? String, let name = item["thread_name"] as? String,
                      let title = Rollout.title(name) else { continue }
                titles[id] = title
            }
            indexModified = modified
        } catch { /* Fallback to the rollout title. */ }
    }
}

private typealias JSONObject = [String: Any]

private struct CodexLogFile {
    let url: URL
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
    private var title: String?
    private var folder: String?
    private var model = ""
    private var started: Date?
    private var updated: Date?
    private var status = RunStatus.unknown
    private var detail = "等待活动记录"
    private var summary = ""
    private var inferred = false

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
              let payload = row["payload"] as? JSONObject, let type = row["type"] as? String else { return }
        if type == "session_meta" {
            // Spawned agents and approval reviews contain copies of the parent's turns.
            internalThread = (payload["source"] as? JSONObject)?["subagent"] != nil ||
                (payload["source"] as? String) == "subagent" || payload["parent_thread_id"] is String ||
                ["subagent", "guardian_review"].contains(payload["thread_source"] as? String ?? "")
            id = payload["id"] as? String ?? payload["session_id"] as? String ?? ""
            folder = payload["cwd"] as? String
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
        case "token_count":
            if status == .running { updated = time }
            if let limits = payload["rate_limits"] as? JSONObject { record(limits, at: time) }
        default: break
        }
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
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("<"), !value.hasPrefix("# AGENTS.md") else { return nil }
        let prompt = value.components(separatedBy: "## My request for Codex:").last ?? value
        let short = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return short.isEmpty ? nil : String(short.prefix(72))
    }

    func run(named name: String?, now: Date) -> AgentRun? {
        guard !id.isEmpty, let updated, let started else { return nil }
        let location = folder.flatMap { $0.hasPrefix("/") ? $0 : nil }

        // If a turn completed while explicitly awaiting confirmation for a recent async question,
        // surface .waiting for 10 minutes and gracefully fall back to .completed afterwards.
        if let asyncInput = pendingAsyncInput, let finished = completedAfterPendingInput,
           now.timeIntervalSince(asyncInput.time) > 600 {
            return AgentRun(id: "codex:\(id)", provider: .codex, title: name ?? title ?? "Codex 任务",
                            project: location.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Codex",
                            status: .completed, detail: finished.detail,
                            started: min(started, finished.updated), updated: finished.updated,
                            model: model, folder: location, inferred: false,
                            summary: finished.summary)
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
                                summary: esc.prompt)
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
                        summary: (resolvedStatus == .completed || resolvedStatus == .waiting) ? summary : "")
    }
}
