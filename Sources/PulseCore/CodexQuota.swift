import CryptoKit
import Darwin
import Foundation

/// File replacement and rewrites both signal a possible account change.
/// Only stat the file. Authentication is handled by the official CLI.
public struct CodexLogin: Equatable, Sendable {
    let modified: Date?
    private let inode: UInt64

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let path = home.appendingPathComponent(".codex/auth.json").path
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        modified = attrs?[.modificationDate] as? Date
        inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    public var hasAuth: Bool { modified != nil }

    public var revision: String {
        "\(inode)-\(modified?.timeIntervalSince1970.bitPattern ?? 0)"
    }
}

public struct CodexQuota: Sendable {
    let accountKey: String?
    public let samples: [UsageSample]

    // Only decode metered usage, never log the RPC payload or persist the raw ID.
    static func parse(_ result: [String: Any], now: Date) -> CodexQuota? {
        typealias Object = [String: Any]
        let buckets = result["rateLimitsByLimitId"] as? Object
        guard let bucket = (buckets?["codex"] ?? result["rateLimits"]) as? Object,
              (bucket["limitId"] as? String ?? "codex") == "codex" else { return nil }
        var readings: [UsageSample] = []
        for name in ["primary", "secondary"] {
            guard let window = bucket[name] as? Object,
                  let minutes = window["windowDurationMins"] as? Int,
                  let kind = WindowKind.allCases.first(where: { $0.duration == Double(minutes) * 60 }),
                  !readings.contains(where: { $0.kind == kind }),
                  let percentage = window["usedPercent"] as? NSNumber,
                  CFGetTypeID(percentage) != CFBooleanGetTypeID(), (0...100).contains(percentage.doubleValue),
                  let seconds = window["resetsAt"] as? Double else { continue }
            let reset = Date(timeIntervalSince1970: seconds)
            guard reset > now, reset.timeIntervalSince(now) <= kind.duration + 300 else { continue }
            readings.append(UsageSample(provider: .codex, kind: kind, date: now, used: percentage.doubleValue, reset: reset))
        }
        let key = (result["accountId"] as? String).flatMap { id -> String? in
            guard !id.isEmpty else { return nil }
            let plan = bucket["planType"] as? String ?? ""
            return Data(SHA256.hash(data: Data("AgentPulse:\(id):\(plan)".utf8))).base64EncodedString()
        }
        return CodexQuota(accountKey: key, samples: readings)
    }

    /// A short, read-only stdio exchange with a fresh CLI so the process cannot
    /// retain another account's sign-in. Run off the main actor.
    public static func fetch(executable: URL? = nil, timeout: TimeInterval = 15) -> CodexQuota? {
        let locations = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path
        ]
        guard let url = executable ?? locations.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            .map({ URL(fileURLWithPath: $0) }) else { return nil }
        let process = Process()
        process.executableURL = url
        process.arguments = ["app-server", "--stdio"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let home = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment.filter {
            ["USER", "LOGNAME", "LANG", "TMPDIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY"].contains($0.key.uppercased())
        }
        environment["HOME"] = home.path
        environment["CODEX_HOME"] = home.appendingPathComponent(".codex").path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0, (try? process.run()) != nil else { return nil }
        defer {
            try? writer.close()
            try? reader.close()
            if done.wait(timeout: .now() + 0.2) == .timedOut, process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        let initialize = #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"agent_pulse","version":"0.1.0"}}}"#
        let read = #"{"method":"initialized","params":{}}"# + "\n" + #"{"id":2,"method":"account/rateLimits/read","params":{}}"#
        guard (try? writer.write(contentsOf: Data((initialize + "\n").utf8))) != nil else { return nil }
        var pending = Data(), total = 0
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let deadline = DispatchTime.now() + timeout
        var buffer = [UInt8](repeating: 0, count: 16384)
        while DispatchTime.now() < deadline && !Task.isCancelled {
            let ready = poll(&descriptor, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return nil }
            let count = Darwin.read(descriptor.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            total += count
            guard total <= 1_048_576 else { return nil }
            pending.append(contentsOf: buffer.prefix(count))
            while let end = pending.firstIndex(of: 10) {
                let line = pending[..<end]
                pending.removeSubrange(...end)
                guard let response = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = response["id"] as? Int else { continue }
                guard let result = response["result"] as? [String: Any] else { return nil }
                if id == 1 {
                    guard (try? writer.write(contentsOf: Data((read + "\n").utf8))) != nil else { return nil }
                } else if id == 2 { return parse(result, now: Date()) }
            }
        }
        return nil
    }
}

/// Keep balances and rates isolated even for accounts on the same plan with
/// identical reset dates. Never show saved history before a live identity match.
public struct CodexUsageState {
    public private(set) var login: CodexLogin
    public private(set) var samples: [UsageSample] = []
    public private(set) var accountKey: String?
    public private(set) var synced = false
    private var identityChangedWithoutLogin = false
    private var history: [String: [UsageSample]]

    public init(login: CodexLogin = CodexLogin(), saved: Data? = nil) {
        self.login = login
        history = saved.flatMap { try? JSONDecoder().decode([String: [UsageSample]].self, from: $0) } ?? [:]
    }

    public var saved: Data? { try? JSONEncoder().encode(history) }

    public mutating func observe(_ current: CodexLogin) -> Bool {
        guard current != login else { return false }
        login = current
        samples = []
        accountKey = nil
        synced = false
        identityChangedWithoutLogin = false
        return true
    }

    @discardableResult
    public mutating func accept(_ quota: CodexQuota, requested: CodexLogin, now: Date = Date()) -> Bool {
        guard requested == login else { return false }
        let previous = accountKey
        if let previous, previous != quota.accountKey {
            identityChangedWithoutLogin = true
        }
        accountKey = quota.accountKey
        synced = true
        let cutoff = now.addingTimeInterval(-WindowKind.weekly.duration)
        history = history.mapValues { $0.filter { $0.date >= cutoff && $0.date <= now } }.filter { !$0.value.isEmpty }
        let available = Set(quota.samples.map(\.kind))
        var records = accountKey.flatMap { history[$0] } ?? (previous == accountKey ? samples : [])
        records.removeAll { !available.contains($0.kind) || $0.date < cutoff || $0.date > now }
        records += quota.samples
        samples = records
        if let accountKey { history[accountKey] = records }
        return true
    }

    /// Unattributed logs can only serve as history after a known login boundary
    /// and within the exact same active reset window. Never carry forward an absent
    /// window from a previous event or let logs override the live RPC balance.
    public func readings(logs: [UsageSample], manual: [UsageSample]) -> [UsageSample] {
        if synced {
            var combined = samples
            combined += manual.filter { entry in
                let tolerance = Forecast.resetTolerance(for: entry.kind)
                return samples.last(where: { $0.kind == entry.kind }).map {
                    entry.date < $0.date && abs($0.reset.timeIntervalSince(entry.reset)) <= tolerance
                } ?? false
            }
            if !identityChangedWithoutLogin, let boundary = login.modified {
                var byKind: [WindowKind: [UsageSample]] = [:]
                for s in samples {
                    byKind[s.kind, default: []].append(s)
                }
                for kind in byKind.keys {
                    byKind[kind]?.sort { $0.date < $1.date }
                }
                let matchedLogs = logs.filter { entry in
                    guard entry.provider == .codex, entry.date >= boundary,
                          let kindSamples = byKind[entry.kind], let latest = kindSamples.last,
                          entry.date < latest.date else { return false }
                    let tolerance = Forecast.resetTolerance(for: entry.kind)
                    guard abs(latest.reset.timeIntervalSince(entry.reset)) <= tolerance else { return false }
                    let inBucket = kindSamples.filter { abs(latest.reset.timeIntervalSince($0.reset)) <= tolerance }
                    if inBucket.contains(where: { abs($0.date.timeIntervalSince(entry.date)) < 5 }) {
                        return false
                    }
                    if let next = inBucket.first(where: { $0.date >= entry.date }),
                       entry.used > next.used + Forecast.jitterTolerance {
                        return false
                    }
                    if let prev = inBucket.last(where: { $0.date <= entry.date }),
                       entry.used + Forecast.jitterTolerance < prev.used {
                        return false
                    }
                    return true
                }
                combined += matchedLogs
            }
            return combined
        }
        guard let boundary = login.modified else { return manual }
        let recent = logs.filter { $0.date >= boundary }
        guard let latest = recent.max(by: { $0.date < $1.date }) else { return manual.filter { $0.date >= boundary } }
        let snapshot = recent.filter { $0.date == latest.date }
        let kinds = Set(snapshot.map(\.kind))
        return recent.filter { kinds.contains($0.kind) } + manual.filter { $0.date >= boundary && kinds.contains($0.kind) }
    }
}

public extension WindowKind {
    static func visible(for provider: Provider, fiveHour: Forecast) -> [WindowKind] {
        provider == .codex && fiveHour.sample == nil ? [.weekly] : allCases
    }
}
