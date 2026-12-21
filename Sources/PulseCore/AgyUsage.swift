import Darwin
import Foundation
import Security

public struct AgyResult: Sendable {
    public var groups: [String: [UsageSample]]
    public var note: String

    public init(groups: [String: [UsageSample]] = [:], note: String = "") {
        self.groups = groups
        self.note = note
    }
}

/// Run on a background queue. The CLI handles Google authentication itself.
/// https://antigravity.google/docs/cli/commands/usage/
public final class AgyUsage {
    private let home: URL
    private let timeout: TimeInterval

    public convenience init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(home: home, timeout: 25)
    }

    init(home: URL, timeout: TimeInterval) {
        self.home = home
        self.timeout = timeout
    }

    public func fetch(executable: URL? = nil, now: Date = Date()) -> AgyResult {
        let locations = [
            home.appendingPathComponent(".local/bin/agy"),
            home.appendingPathComponent(".gemini/bin/agy"),
            home.appendingPathComponent(".agy/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy")
        ]
        var candidates = executable.map { [$0] } ?? locations
        // A development build can live beside a verified local copy of Google's CLI.
        // Never execute an arbitrary program just because it is next to the bundle.
        if executable == nil && home == FileManager.default.homeDirectoryForCurrentUser {
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agy")
            if Self.isGoogleCLI(bundled) { candidates.append(bundled) }
            let local = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("AgentPulse/.tools/agy")
            if Self.isGoogleCLI(local) { candidates.append(local) }
        }
        guard let url = candidates.first(where: {
            $0.isFileURL && FileManager.default.isExecutableFile(atPath: $0.path)
                && (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }) else {
            return AgyResult(note: "未找到 agy，自动读取额度需要 Antigravity CLI 1.5.22 或更高版本")
        }
        let process = Process()
        process.executableURL = url
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        let inherited = ["USER", "LOGNAME", "LANG", "TMPDIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY"]
        var environment = ProcessInfo.processInfo.environment.filter { inherited.contains($0.key.uppercased()) }
        environment["HOME"] = home.path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        // Select agy's headless sign-in behavior, even when launched from the desktop.
        environment["SSH_TTY"] = "/dev/null"
        environment["BROWSER"] = "/usr/bin/false"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let fd = output.fileHandleForReading.fileDescriptor
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, (try? process.run()) != nil else {
            return AgyResult(note: "无法启动 agy")
        }
        defer {
            if process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            try? output.fileHandleForReading.close()
        }

        // Drain stdout while waiting so a full pipe cannot stall the child.
        // Avoid blocking on EOF if another process inherits the write descriptor.
        let deadline = DispatchTime.now() + timeout
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var exited = false
        while DispatchTime.now() < deadline {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard bytes.count + count <= 512 * 1024 else { return AgyResult(note: "agy 返回数据过大") }
                bytes.append(buffer, count: count)
                continue
            }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno != EAGAIN { return AgyResult(note: "无法读取 agy 返回的数据") }
            if exited {
                guard process.terminationStatus == 0 else {
                    return AgyResult(note: "读取失败，请检查 agy 登录状态、网络和版本（需 1.5.22+）")
                }
                return Self.parse(bytes, now: now)
            }
            exited = done.wait(timeout: min(deadline, .now() + 0.04)) == .success
        }
        return AgyResult(note: "读取 agy 额度超时")
    }

    private static func isGoogleCLI(_ url: URL) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return false }
        let flags = SecCSFlags()
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV" and identifier "cli""#
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    static func parse(_ data: Data, now: Date) -> AgyResult {
        typealias Object = [String: Any]
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              root["status"] as? String == "SUCCESS",
              let command = root["command"] as? Object, command["name"] as? String == "usage",
              let payload = command["data"] as? Object, let groups = payload["groups"] as? [Object] else {
            return AgyResult(note: "agy 未返回有效的额度信息")
        }
        let date = ISO8601DateFormatter()
        let fractionalDate = ISO8601DateFormatter()
        fractionalDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var readings: [String: [WindowKind: UsageSample]] = [:]
        for group in groups {
            guard let buckets = group["buckets"] as? [Object] else { continue }
            for bucket in buckets {
                guard bucket["disabled"] as? Bool != true,
                      let number = bucket["remaining_fraction"] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(), (0...1).contains(number.doubleValue),
                      let window = bucket["window"] as? String, window == "5h" || window == "weekly" else { continue }
                let kind: WindowKind = window == "5h" ? .fiveHour : .weekly
                let label: String
                switch bucket["id"] as? String {
                case "gemini-5h", "gemini-weekly": label = "Gemini"
                case "gemini-argon-wtu-5h", "gemini-argon-wtu-weekly": label = "Gemini Argon"
                case "3p-5h", "3p-weekly": label = "Claude / GPT"
                default:
                    guard let name = group["name"] as? String, !name.isEmpty, name.count <= 40,
                          name.allSatisfy({ $0.isLetter || $0.isNumber || " /-+&.".contains($0) }) else { continue }
                    label = name
                }
                let resetText = bucket["reset_time"] as? String ?? ""
                let timestamp = date.date(from: resetText) ?? fractionalDate.date(from: resetText)
                let reset: Date
                if number.doubleValue == 1 && (resetText.isEmpty || timestamp?.timeIntervalSince1970 == 0) {
                    // An unused bucket has no refill clock until its first use.
                    reset = .distantFuture
                } else if let timestamp, timestamp > now, timestamp.timeIntervalSince(now) <= kind.duration + 300 {
                    reset = timestamp
                } else {
                    continue
                }
                readings[label, default: [:]][kind] = UsageSample(
                    provider: .antigravity, kind: kind, date: now,
                    used: 100 - number.doubleValue * 100, reset: reset
                )
            }
        }
        let samples = readings.mapValues { group in WindowKind.allCases.compactMap { group[$0] } }
        return AgyResult(groups: samples, note: samples.isEmpty ? "agy 未提供可用的百分比额度" : "已通过 agy 同步额度")
    }
}
