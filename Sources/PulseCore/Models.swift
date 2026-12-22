import Foundation

public enum Provider: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, antigravity
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }
    public var compactCommand: String {
        switch self {
        case .codex: "/compact"
        case .antigravity: "/compact"
        }
    }
}

public struct ContextUsage: Codable, Sendable, Equatable {
    public let usedTokens: Int
    public let maxTokens: Int
    public let estimatedLimit: Bool
    public let recentlyCompacted: Bool

    public init(usedTokens: Int, maxTokens: Int, estimatedLimit: Bool = false, recentlyCompacted: Bool = false) {
        self.usedTokens = max(0, usedTokens)
        self.maxTokens = max(0, maxTokens)
        self.estimatedLimit = estimatedLimit
        self.recentlyCompacted = recentlyCompacted
    }

    public var usedPercent: Double {
        guard maxTokens > 0 else { return 0 }
        return min(max(Double(usedTokens) / Double(maxTokens) * 100.0, 0), 100)
    }

    public var roundedPercent: Int {
        Int(usedPercent.rounded())
    }
}

public enum RunStatus: String, Codable, CaseIterable, Sendable {
    case running, waiting, completed, stopped, unknown
}

public struct AgentRun: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let provider: Provider
    public var title: String
    public var project: String
    public var status: RunStatus
    public var detail: String
    public var started: Date
    public var updated: Date
    public var model: String
    public var folder: String?
    public var inferred: Bool
    public var summary: String
    public var client: String
    public var contextUsage: ContextUsage?
    public init(id: String, provider: Provider, title: String, project: String, status: RunStatus, detail: String, started: Date, updated: Date, model: String = "", folder: String? = nil, inferred: Bool = false, summary: String = "", client: String = "", contextUsage: ContextUsage? = nil) {
        self.id = id
        self.provider = provider
        self.title = title
        self.project = project
        self.status = status
        self.detail = detail
        self.started = started
        self.updated = updated
        self.model = model
        self.folder = folder
        self.inferred = inferred
        self.summary = summary
        self.client = client
        self.contextUsage = contextUsage
    }

    public var previewText: String {
        summary.isEmpty ? detail : summary
    }
}

public enum SummaryText {
    /// Extracts a concise single-line preview from markdown agent output.
    public static func excerpt(_ raw: String, limit: Int = 96) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // Skip pure JSON payloads (e.g. structured review decisions).
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") { return "" }

        var inFence = false
        var candidates: [String] = []
        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence || line.isEmpty { continue }
            // Skip horizontal rules, table separator lines, and pure images.
            if isSeparator(line) || (line.hasPrefix("![") && line.hasSuffix(")")) { continue }
            let cleaned = clean(line)
            guard !cleaned.isEmpty else { continue }
            candidates.append(cleaned)
            if candidates.count >= 2 && (candidates[0].count >= 12 && !candidates[0].hasSuffix(":") && !candidates[0].hasSuffix("：")) {
                break
            }
            if candidates.count >= 3 { break }
        }
        guard let first = candidates.first else { return "" }
        let combined: String
        if (first.count < 10 || first.hasSuffix(":") || first.hasSuffix("：")), candidates.count > 1 {
            let head = first.trimmingCharacters(in: CharacterSet(charactersIn: ":： "))
            combined = head.isEmpty ? candidates[1] : "\(head) · \(candidates[1])"
        } else {
            combined = first
        }
        return truncate(combined, limit: limit)
    }

    private static func isSeparator(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        if stripped.count >= 3 && stripped.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) {
            return true
        }
        if stripped.contains("|") && stripped.allSatisfy({ $0 == "|" || $0 == "-" || $0 == ":" }) {
            return true
        }
        return false
    }

    private static func clean(_ input: String) -> String {
        var line = input
        // Strip leading markdown headings, quotes, checkboxes, bullets, and ordered list prefixes.
        while let first = line.first, first == "#" || first == ">" {
            line.removeFirst()
            line = line.trimmingCharacters(in: .whitespaces)
        }
        for prefix in ["- [x] ", "- [X] ", "- [ ] ", "- ", "* ", "+ ", "• "] {
            if line.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count))
                break
            }
        }
        if let dotRange = line.range(of: #"^\d+[\.\)]\s+"#, options: .regularExpression) {
            line.removeSubrange(dotRange)
        }
        // Convert table rows into clean dot-separated fragments.
        if line.hasPrefix("|") && line.hasSuffix("|") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            line = cells.joined(separator: " · ")
        }
        // Replace markdown links [label](url) with label.
        line = line.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        // Strip bold/code markers without disturbing math or normal punctuation.
        line = line.replacingOccurrences(of: "**", with: "")
        line = line.replacingOccurrences(of: "__", with: "")
        line = line.replacingOccurrences(of: "`", with: "")
        return line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let idx = text.index(text.startIndex, offsetBy: max(1, limit - 1))
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

public enum WindowKind: String, Codable, CaseIterable, Sendable {
    case fiveHour, weekly
    public var duration: TimeInterval { self == .fiveHour ? 18000 : 604800 }
}

public struct UsageSample: Codable, Sendable, Equatable {
    public let provider: Provider
    public let kind: WindowKind
    public let date: Date
    public let used: Double  // percentage points, 0 ... 100
    public let reset: Date
    public init(provider: Provider, kind: WindowKind, date: Date, used: Double, reset: Date) {
        self.provider = provider
        self.kind = kind
        self.date = date
        self.used = used
        self.reset = reset
    }
}

public struct SourceSnapshot: Sendable {
    public var runs: [AgentRun]
    public var samples: [UsageSample]
    public var note: String
    public init(runs: [AgentRun] = [], samples: [UsageSample] = [], note: String = "") {
        self.runs = runs
        self.samples = samples
        self.note = note
    }
}
