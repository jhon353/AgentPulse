import Foundation
import SQLite3

/// Reads only the local session index and the metadata of each latest step.
/// Keep one instance per serial polling queue so unchanged steps can be reused.
public final class AntigravityReader {
    private let root: URL
    private var cachedTails: [String: TailInfo] = [:]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        root = home.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    }

    public func read(now: Date = Date()) -> SourceSnapshot {
        let index = root.appendingPathComponent("conversation_summaries.db")
        let files = FileManager.default
        guard files.fileExists(atPath: index.path) else {
            return SourceSnapshot(note: "未找到 Antigravity 本机会话索引")
        }

        // A closed WAL-mode database has no sidecar files. Avoid creating any.
        // While the app is writing (WAL or rollback journal), use regular read-only mode.
        let hasWAL = files.fileExists(atPath: index.path + "-wal")
        let hasSHM = files.fileExists(atPath: index.path + "-shm")
        let hasJournal = files.fileExists(atPath: index.path + "-journal")
        let uri = index.absoluteString + ((hasWAL && hasSHM) || hasJournal ? "?mode=ro" : "?mode=ro&immutable=1")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            return SourceSnapshot(note: "无法读取 Antigravity 本机会话索引")
        }
        sqlite3_busy_timeout(db, 80)
        let query = """
            SELECT conversation_id, substr(title, 1, 140), workspace_uris, status,
                   strftime('%s',last_user_input_time), strftime('%s',last_modified_time),
                   step_count, not_fully_idle, killed
              FROM conversation_summaries
             WHERE nesting_depth = 0 AND coalesce(parent_conversation_id,'') = ''
             ORDER BY last_modified_time DESC LIMIT 80
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            return SourceSnapshot(note: "Antigravity 会话索引暂时不可用或格式不兼容")
        }
        var runs: [AgentRun] = []
        var seen = Set<String>()
        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            defer { result = sqlite3_step(statement) }
            let id = text(0)
            let dbDate = Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
            guard UUID(uuidString: id) != nil else { continue }
            let dbAge = now.timeIntervalSince(dbDate)
            guard (-60...604800).contains(dbAge) else { continue }
            seen.insert(id)
            let start = Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
            let count = Int(sqlite3_column_int64(statement, 6))
            let tail = latestTail(id: id)
            let effectiveDate: Date
            if let modified = tail?.modified, modified > dbDate, modified <= now.addingTimeInterval(60) {
                effectiveDate = modified
            } else {
                effectiveDate = dbDate
            }
            let age = now.timeIntervalSince(effectiveDate)
            let stallAge: TimeInterval
            if let modified = tail?.modified,
               modified >= dbDate.addingTimeInterval(-5),
               modified <= now.addingTimeInterval(60) {
                stallAge = max(0, now.timeIntervalSince(modified))
            } else {
                stallAge = max(0, age)
            }
            let last = tail?.steps.last
            let previous = (tail?.steps.count ?? 0) >= 2 ? tail?.steps[tail!.steps.count - 2] : nil
            let state = Self.state(
                status: text(3), age: age, stallAge: stallAge,
                busy: sqlite3_column_int(statement, 7) != 0,
                killed: sqlite3_column_int(statement, 8) != 0,
                count: count, last: last, previous: previous
            )
            let folder = Self.localWorkspace(text(2))
            let title = text(1).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let model = last?.model ?? previous?.model ?? tail?.contextModel ?? ""
            runs.append(AgentRun(
                id: "antigravity:\(id)", provider: .antigravity,
                title: title.isEmpty ? "Antigravity 会话" : title,
                project: folder?.lastPathComponent ?? "Antigravity",
                status: state.status, detail: state.detail,
                started: start.timeIntervalSince1970 > 0 && start <= effectiveDate ? start : effectiveDate,
                updated: effectiveDate, model: model, folder: folder?.path, inferred: state.inferred,
                summary: state.summary, contextUsage: tail?.contextUsage
            ))
        }
        guard result == SQLITE_DONE else {
            return SourceSnapshot(note: "暂时无法读取 Antigravity 会话，稍后重试")
        }
        cachedTails = cachedTails.filter { seen.contains($0.key) }
        return SourceSnapshot(runs: runs, note: runs.isEmpty ? "近 7 天暂无可读取的会话" : "")
    }

    private static func localWorkspace(_ json: String) -> URL? {
        guard let paths = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return nil }
        return paths.compactMap { URL(string: $0) }.first {
            $0.isFileURL && ($0.host?.isEmpty != false || $0.host == "localhost") && $0.path.hasPrefix("/")
        }
    }

    private enum JSONValue: Decodable {
        case string(String)
        case bool(Bool)
        case number(Double)
        case object([String: JSONValue])
        case array([JSONValue])
        case null

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() {
                self = .null
            } else if let b = try? single.decode(Bool.self) {
                self = .bool(b)
            } else if let n = try? single.decode(Double.self) {
                self = .number(n)
            } else if let s = try? single.decode(String.self) {
                self = .string(s)
            } else if let a = try? single.decode([JSONValue].self) {
                self = .array(a)
            } else if let o = try? single.decode([String: JSONValue].self) {
                self = .object(o)
            } else {
                self = .null
            }
        }

        var unquotedString: String? {
            guard case .string(let raw) = self else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""),
               let data = trimmed.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(String.self, from: data) {
                return decoded
            }
            return raw
        }

        var boolValue: Bool? {
            switch self {
            case .bool(let b): return b
            case .string(let s):
                switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true": return true
                case "false": return false
                default: return nil
                }
            default: return nil
            }
        }

        var objectValue: [String: JSONValue]? {
            switch self {
            case .object(let o): return o
            case .string(let s):
                guard let data = s.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return nil }
                return decoded
            default: return nil
            }
        }

        var arrayValue: [JSONValue]? {
            switch self {
            case .array(let a): return a
            case .string(let s):
                guard let data = s.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode([JSONValue].self, from: data) else { return nil }
                return decoded
            default: return nil
            }
        }
    }

    private struct Step: Decodable {
        struct Tool: Decodable {
            let name: String?
            let args: [String: JSONValue]?
        }
        let step_index: Int
        let type: String
        let status: String
        let model: String?
        let content: String?
        let tool_calls: [Tool]?
        let input_tokens: Int?
        let cache_read_tokens: Int?
        let output_tokens: Int?
    }

    private struct TailInfo {
        let modified: Date
        let size: Int
        let steps: [Step]
        let contextUsage: ContextUsage?
        let contextModel: String?
    }

    static func estimatedContextWindow(forModel model: String, observedTokens: Int) -> Int {
        let lower = model.lowercased()
        if lower.contains("gemini") {
            return observedTokens > 512_000 ? 1_000_000 : 512_000
        }
        if lower.contains("claude") {
            if lower.contains("5-") || lower.contains("5.") || lower.contains("4-6") || lower.contains("4.6") || observedTokens > 200_000 {
                return observedTokens > 512_000 ? 1_000_000 : 512_000
            }
            return 200_000
        }
        if lower.contains("gpt-") || lower.hasPrefix("o3") || lower.hasPrefix("o4") {
            if observedTokens > 512_000 { return 1_000_000 }
            return observedTokens > 256_000 ? 512_000 : 256_000
        }
        return observedTokens > 512_000 ? 1_000_000 : 512_000
    }

    private func latestTail(id: String) -> TailInfo? {
        let url = root.appendingPathComponent("brain/\(id)/.system_generated/logs/transcript.jsonl")
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let modified = values.contentModificationDate, let size = values.fileSize, size > 0 else { return nil }
        if let prior = cachedTails[id], prior.modified == modified && prior.size == size {
            return prior
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let limit = 256 * 1024
        let offset = max(0, size - limit)
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: limit),
              let end = data.lastIndex(where: { $0 != 10 && $0 != 13 }) else { return nil }
        let slice = data[...end]
        let newline = slice.lastIndex(of: 10)
        guard offset == 0 || newline != nil else { return nil }
        let start = (newline ?? -1) + 1
        let decoder = JSONDecoder()
        guard let lastStep = try? decoder.decode(Step.self, from: slice[start...]) else {
            let empty = TailInfo(modified: modified, size: size, steps: [], contextUsage: nil, contextModel: nil)
            cachedTails[id] = empty
            return empty
        }
        var steps: [Step] = []
        if let nl = newline, nl > slice.startIndex {
            let beforeLast = slice[..<nl]
            if let prevEnd = beforeLast.lastIndex(where: { $0 != 10 && $0 != 13 }) {
                let prevSlice = beforeLast[...prevEnd]
                let prevNL = prevSlice.lastIndex(of: 10)
                if offset == 0 || prevNL != nil {
                    let prevStart = (prevNL ?? -1) + 1
                    if let prevStep = try? decoder.decode(Step.self, from: prevSlice[prevStart...]) {
                        steps.append(prevStep)
                    }
                }
            }
        }
        steps.append(lastStep)

        // Walk backwards across recent lines in the already-loaded tail buffer (max 24 lines)
        // to find the latest context token measurement or compaction CHECKPOINT.
        var contextUsage: ContextUsage?
        var contextModel: String?
        var cursor = slice.endIndex
        var scanned = 0
        while cursor > slice.startIndex && scanned < 24 {
            let remaining = slice[..<cursor]
            guard let lineEnd = remaining.lastIndex(where: { $0 != 10 && $0 != 13 }) else { break }
            let trimmed = remaining[...lineEnd]
            let prevNL = trimmed.lastIndex(of: 10)
            if offset > 0 && prevNL == nil { break }
            let lineStart = prevNL.map { $0 + 1 } ?? trimmed.startIndex
            let lineData = trimmed[lineStart...]
            cursor = prevNL ?? slice.startIndex
            scanned += 1

            let decoded: Step?
            if scanned == 1 {
                decoded = lastStep
            } else if scanned == 2 && steps.count == 2 {
                decoded = steps[0]
            } else {
                decoded = try? decoder.decode(Step.self, from: lineData)
            }
            guard let step = decoded else { continue }
            if step.type == "CHECKPOINT" {
                let summaryTokens = max(0, step.output_tokens ?? 0)
                let limitTokens = Self.estimatedContextWindow(forModel: contextModel ?? step.model ?? "", observedTokens: summaryTokens)
                contextUsage = ContextUsage(
                    usedTokens: summaryTokens,
                    maxTokens: limitTokens,
                    estimatedLimit: true,
                    recentlyCompacted: true
                )
                break
            }
            let inTok = step.input_tokens ?? 0
            let cacheTok = step.cache_read_tokens ?? 0
            let outTok = step.output_tokens ?? 0
            let totalTok = inTok + cacheTok + outTok
            if totalTok > 0 && (step.type == "PLANNER_RESPONSE" || step.model != nil) {
                let m = step.model ?? ""
                contextModel = m.isEmpty ? nil : m
                let limitTokens = Self.estimatedContextWindow(forModel: m, observedTokens: totalTok)
                contextUsage = ContextUsage(
                    usedTokens: totalTok,
                    maxTokens: limitTokens,
                    estimatedLimit: true,
                    recentlyCompacted: false
                )
                break
            }
        }

        let info = TailInfo(modified: modified, size: size, steps: steps, contextUsage: contextUsage, contextModel: contextModel)
        cachedTails[id] = info
        return info
    }

    private struct ResolvedState {
        let status: RunStatus
        let detail: String
        let inferred: Bool
        let summary: String
    }

    private static func isWaitingDBStatus(_ status: String) -> Bool {
        let upper = status.uppercased()
        return upper.contains("WAITING") || upper.contains("APPROVAL") || upper.contains("AWAITING") || upper.contains("PENDING_USER")
    }

    private static func isWaitingStepStatus(_ status: String) -> Bool {
        let upper = status.uppercased()
        return upper.contains("WAIT") || upper.contains("APPROV") || upper.contains("PENDING_USER") || upper.contains("PENDING_CONFIRM") || upper.contains("AWAIT")
    }

    private static func waitingInfo(from tools: [Step.Tool]?, allowStalledCommand: Bool, stallAge: TimeInterval, fallbackContent: String?) -> (detail: String, summary: String, inferred: Bool)? {
        guard let tools, !tools.isEmpty else { return nil }
        for tool in tools {
            let name = tool.name ?? ""
            let args = tool.args ?? [:]
            switch name {
            case "ask_question", "request_user_input", "request_user_input_async", "ask_user":
                let prompt = extractQuestionPrompt(args) ?? fallbackContent.map { SummaryText.excerpt($0) } ?? ""
                return ("等待你回答问题", prompt, false)
            case "notify_user":
                if args["BlockedOnUser"]?.boolValue ?? true {
                    let msg = args["Message"]?.unquotedString ?? args["message"]?.unquotedString ?? fallbackContent ?? ""
                    return ("等待用户确认", SummaryText.excerpt(msg), false)
                }
            case "write_file", "edit_file":
                if let meta = args["ArtifactMetadata"]?.objectValue,
                   meta["RequestFeedback"]?.boolValue == true {
                    let raw = meta["Summary"]?.unquotedString
                        ?? args["Path"]?.unquotedString.map { URL(fileURLWithPath: $0).lastPathComponent }
                        ?? fallbackContent ?? ""
                    return ("等待你审批方案", SummaryText.excerpt(raw), false)
                }
            case "run_command", "exec_command", "command":
                let explicitApproval = (args["SafeToAutoRun"]?.boolValue == false)
                    || (args["RequiresApproval"]?.boolValue == true)
                if explicitApproval || (allowStalledCommand && stallAge >= 15 && stallAge <= 3600) {
                    let cmd = args["toolSummary"]?.unquotedString
                        ?? args["CommandLine"]?.unquotedString
                        ?? args["command"]?.unquotedString
                        ?? fallbackContent ?? ""
                    return ("等待你审批命令", SummaryText.excerpt(cmd), !explicitApproval)
                }
            default:
                break
            }
        }
        return nil
    }

    private static func extractQuestionPrompt(_ args: [String: JSONValue]) -> String? {
        if let questions = args["questions"]?.arrayValue {
            for item in questions {
                if let obj = item.objectValue {
                    for key in ["question", "title", "prompt", "text", "header"] {
                        if let raw = obj[key]?.unquotedString {
                            let excerpt = SummaryText.excerpt(raw)
                            if !excerpt.isEmpty { return excerpt }
                        }
                    }
                } else if let raw = item.unquotedString {
                    let excerpt = SummaryText.excerpt(raw)
                    if !excerpt.isEmpty { return excerpt }
                }
            }
        }
        for key in ["question", "title", "prompt", "message", "text"] {
            if let raw = args[key]?.unquotedString {
                let excerpt = SummaryText.excerpt(raw)
                if !excerpt.isEmpty { return excerpt }
            }
        }
        return nil
    }

    private static func waitingFromTranscript(last: Step?, previous: Step?, activeStatus: Bool, stallAge: TimeInterval) -> (detail: String, summary: String, inferred: Bool)? {
        guard let last else { return nil }
        if isWaitingStepStatus(last.status) {
            if let info = waitingInfo(from: last.tool_calls, allowStalledCommand: true, stallAge: max(stallAge, 15), fallbackContent: last.content) {
                return (info.detail, info.summary, false)
            }
            if let info = waitingInfo(from: previous?.tool_calls, allowStalledCommand: true, stallAge: max(stallAge, 15), fallbackContent: last.content ?? previous?.content) {
                return (info.detail, info.summary, false)
            }
            let text = (last.content ?? previous?.content).map { SummaryText.excerpt($0) } ?? ""
            return ("等待用户确认", text, false)
        }
        if last.type == "PLANNER_RESPONSE", (last.status == "DONE" || last.status == "RUNNING") {
            if let info = waitingInfo(from: last.tool_calls, allowStalledCommand: activeStatus, stallAge: stallAge, fallbackContent: last.content) {
                return info
            }
        }
        if activeStatus, last.type == "GENERIC", last.status == "RUNNING" {
            let content = last.content ?? ""
            let lower = content.lowercased()
            let isBackgroundTask = lower.contains("tool is running as a background task")
            if !isBackgroundTask {
                if lower.contains("waiting for user") || lower.contains("awaiting approval")
                    || lower.contains("requires approval") || lower.contains("pending approval") {
                    let fallback = waitingInfo(from: previous?.tool_calls, allowStalledCommand: true, stallAge: max(stallAge, 15), fallbackContent: content)
                    return (fallback?.detail ?? "等待用户确认", fallback?.summary ?? SummaryText.excerpt(content), true)
                }
                if previous?.type == "PLANNER_RESPONSE",
                   let info = waitingInfo(from: previous?.tool_calls, allowStalledCommand: false, stallAge: stallAge, fallbackContent: previous?.content) {
                    return (info.detail, info.summary, true)
                }
            }
        }
        return nil
    }

    private static func runningDetail(from last: Step?) -> String {
        guard let tools = last?.tool_calls, !tools.isEmpty else { return "正在执行任务" }
        for tool in tools {
            switch tool.name {
            case "run_command", "exec_command": return "正在执行命令"
            case "edit_file", "write_file": return "正在修改文件"
            case "search_web": return "正在搜索资料"
            default: break
            }
        }
        return "正在执行任务"
    }

    private static func state(status: String, age: TimeInterval, stallAge: TimeInterval, busy: Bool, killed: Bool,
                              count: Int, last: Step?, previous: Step?) -> ResolvedState {
        if killed { return ResolvedState(status: .stopped, detail: "会话已终止", inferred: false, summary: "") }
        if isWaitingDBStatus(status) {
            if age > 3600 { return ResolvedState(status: .unknown, detail: "等待状态长时间未更新", inferred: true, summary: "") }
            if let info = waitingFromTranscript(last: last, previous: previous, activeStatus: true, stallAge: max(stallAge, 15)) {
                return ResolvedState(status: .waiting, detail: info.detail, inferred: false, summary: info.summary)
            }
            if let info = waitingInfo(from: last?.tool_calls ?? previous?.tool_calls, allowStalledCommand: true, stallAge: max(stallAge, 15), fallbackContent: last?.content ?? previous?.content) {
                return ResolvedState(status: .waiting, detail: info.detail, inferred: false, summary: info.summary)
            }
            let summary = (last?.content ?? previous?.content).map { SummaryText.excerpt($0) } ?? ""
            return ResolvedState(status: .waiting, detail: "等待用户确认", inferred: false, summary: summary)
        }
        switch status {
        case "CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_STREAMING":
            if let waiting = waitingFromTranscript(last: last, previous: previous, activeStatus: true, stallAge: stallAge) {
                if age > 3600 { return ResolvedState(status: .unknown, detail: "等待状态长时间未更新", inferred: true, summary: "") }
                return ResolvedState(status: .waiting, detail: waiting.detail, inferred: waiting.inferred, summary: waiting.summary)
            }
            if age > 900 { return ResolvedState(status: .unknown, detail: "运行状态长时间未更新", inferred: true, summary: "") }
            return ResolvedState(status: .running, detail: runningDetail(from: last), inferred: false, summary: "")
        case "CASCADE_RUN_STATUS_CANCELED", "CASCADE_RUN_STATUS_ERROR":
            return ResolvedState(status: .stopped, detail: "会话已中断", inferred: false, summary: "")
        case "CASCADE_RUN_STATUS_COMPLETED":
            let summary = last?.content.map { SummaryText.excerpt($0) } ?? ""
            return ResolvedState(status: .completed, detail: "本轮已完成", inferred: false, summary: summary)
        case "CASCADE_RUN_STATUS_IDLE":
            if busy {
                if let waiting = waitingFromTranscript(last: last, previous: previous, activeStatus: true, stallAge: stallAge) {
                    if age > 3600 { return ResolvedState(status: .unknown, detail: "等待状态长时间未更新", inferred: true, summary: "") }
                    return ResolvedState(status: .waiting, detail: waiting.detail, inferred: waiting.inferred, summary: waiting.summary)
                }
                if age <= 900 {
                    return ResolvedState(status: .running, detail: "后台任务进行中", inferred: true, summary: "")
                }
                break
            }
            if let last, (count == 0 || last.step_index >= count - 1),
               let waiting = waitingFromTranscript(last: last, previous: previous, activeStatus: false, stallAge: stallAge),
               age <= 600 {
                return ResolvedState(status: .waiting, detail: waiting.detail, inferred: waiting.inferred, summary: waiting.summary)
            }
            // Idle also covers abandoned turns. Require a terminal step at or ahead of the DB count
            // (transcript.jsonl often flushes before conversation_summaries.db catches up).
            guard count > 0, let last, last.step_index >= count - 1 else { break }
            if last.status == "CANCELED" || last.status == "ERROR" || last.type == "ERROR_MESSAGE" {
                return ResolvedState(status: .stopped, detail: "最后一步已中断", inferred: false, summary: "")
            }
            if last.type == "PLANNER_RESPONSE", last.status == "DONE", last.tool_calls?.isEmpty != false {
                let summary = last.content.map { SummaryText.excerpt($0) } ?? ""
                return ResolvedState(status: .completed, detail: "本轮已回复", inferred: true, summary: summary)
            }
        default:
            break
        }
        return ResolvedState(status: .unknown, detail: "未确认本轮结果", inferred: true, summary: "")
    }
}
