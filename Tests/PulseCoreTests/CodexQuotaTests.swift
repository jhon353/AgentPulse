import XCTest
@testable import PulseCore

final class CodexQuotaTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    typealias Object = [String: Any]

    private func window(_ minutes: Int, _ used: Any, expires: Double = 3600) -> Object {
        ["windowDurationMins": minutes, "usedPercent": used,
         "resetsAt": now.timeIntervalSince1970 + expires]
    }

    private func snapshot(_ id: String, _ primary: Object, _ secondary: Object? = nil,
                          at time: Date? = nil) throws -> CodexQuota {
        let limits: Object = ["limitId": "codex", "planType": "pro", "primary": primary,
                              "secondary": secondary as Any? ?? NSNull()]
        let payload: Object = ["accountId": id, "rateLimitsByLimitId": ["codex": limits],
                               "rateLimits": ["limitId": "other", "primary": window(300, 70)]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try XCTUnwrap(CodexQuota.parse(try JSONSerialization.jsonObject(with: data) as! Object, now: time ?? now))
    }

    private func visible(_ samples: [UsageSample], _ provider: Provider = .codex) -> [WindowKind] {
        WindowKind.visible(for: provider, fiveHour: Forecast(samples, provider: provider, kind: .fiveHour, now: now))
    }

    func testSwitchWhileFetchingClearsBalanceAndRejectsLateReply() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("auth.json")
        try Data().write(to: file)
        let initial = CodexLogin(home: home)
        var state = CodexUsageState(login: initial)
        let previous = try snapshot("first", window(300, 81), window(10080, 52), at: now.addingTimeInterval(-60))
        state.accept(previous, requested: initial, now: now)
        XCTAssertEqual(Forecast(state.samples, provider: .codex, kind: .weekly, now: now).remaining, 48)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        let next = CodexLogin(home: home)
        XCTAssertTrue(state.observe(next))
        XCTAssertFalse(state.synced)
        XCTAssertNil(state.accountKey)
        XCTAssertTrue(state.readings(logs: previous.samples, manual: previous.samples).isEmpty)
        XCTAssertFalse(state.accept(previous, requested: initial, now: now))
        let current = try snapshot("second", window(10080, 3))
        XCTAssertTrue(state.accept(current, requested: next, now: now))
        let records = state.readings(logs: previous.samples, manual: [])
        XCTAssertEqual(Forecast(records, provider: .codex, kind: .weekly, now: now).remaining, 97)
        XCTAssertEqual(visible(records), [.weekly])
    }

    func testIdentityChangesWithoutFileEventAndAfterRestart() throws {
        let login = CodexLogin(home: FileManager.default.temporaryDirectory)
        var state = CodexUsageState(login: login)
        let first = try snapshot("first-account", window(10080, 2), at: now.addingTimeInterval(-8 * 3600))
        let second = try snapshot("second-account", window(10080, 4))
        state.accept(first, requested: login, now: now)
        state.accept(second, requested: login, now: now)
        XCTAssertEqual(state.samples, second.samples)
        XCTAssertNil(Forecast(state.samples, provider: .codex, kind: .weekly, now: now).ratePerSecond)
        let saved = try XCTUnwrap(state.saved)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("first-account"))
        var restarted = CodexUsageState(login: login, saved: saved)
        XCTAssertTrue(restarted.samples.isEmpty)
        restarted.accept(try snapshot("first-account", window(10080, 6)), requested: login, now: now)
        XCTAssertEqual(restarted.samples.map(\.used), [2, 6])
    }

    func testMissingWindowRemovesPreviousFiveHourEvenForSameAccount() throws {
        var state = CodexUsageState(login: CodexLogin(home: FileManager.default.temporaryDirectory))
        let dual = try snapshot("account", window(10080, 4), window(300, 0))
        state.accept(dual, requested: state.login, now: now)
        XCTAssertEqual(visible(state.samples), [.fiveHour, .weekly])
        XCTAssertEqual(Forecast(state.samples, provider: .codex, kind: .fiveHour, now: now).remaining, 100)
        state.accept(try snapshot("account", window(10080, 5)), requested: state.login, now: now)
        let records = state.readings(logs: dual.samples, manual: dual.samples)
        XCTAssertEqual(visible(records), [.weekly])
        XCTAssertEqual(visible([], .antigravity), [.fiveHour, .weekly])
        XCTAssertEqual(records.map(\.used), [4, 5])
    }

    func testExpiredInvalidAndOtherLimitsAreNotDisplayed() throws {
        for unavailable in [window(300, 40, expires: -1), window(300, false), window(300, 101), window(60, 12)] {
            XCTAssertEqual(visible(try snapshot("account", unavailable, window(10080, 8)).samples), [.weekly])
        }
        XCTAssertNil(CodexQuota.parse(["rateLimits": ["limitId": "review", "primary": window(300, 1)]], now: now))
        let legacy = try XCTUnwrap(CodexQuota.parse(["rateLimits": ["secondary": window(10080, 10)]], now: now))
        XCTAssertEqual(legacy.samples.map(\.kind), [.weekly])
    }

    func testSyncedStateSafelyMergesPostLoginSameBucketLogs() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("auth.json")
        try Data().write(to: file)
        let loginTime = now.addingTimeInterval(-10 * 3600)
        try FileManager.default.setAttributes([.modificationDate: loginTime], ofItemAtPath: file.path)

        let login = CodexLogin(home: home)
        var state = CodexUsageState(login: login)
        // Fresh app launch: only 1 synced weekly snapshot at `now` (used=20%, resets in 120h).
        let live = try snapshot("acct-a", window(10080, 20, expires: 120 * 3600), at: now)
        XCTAssertTrue(state.accept(live, requested: login, now: now))

        let reset = now.addingTimeInterval(120 * 3600)
        let logs: [UsageSample] = [
            // Pre-login log (must be excluded)
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-12 * 3600), used: 1, reset: reset),
            // Different reset bucket (must be excluded)
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-5 * 3600), used: 2, reset: reset.addingTimeInterval(7200)),
            // Absent 5h window (must be excluded)
            UsageSample(provider: .codex, kind: .fiveHour, date: now.addingTimeInterval(-2 * 3600), used: 10, reset: now.addingTimeInterval(3600)),
            // Inconsistent higher usage from another account (must be excluded)
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-4 * 3600), used: 45, reset: reset),
            // Valid post-login same-bucket logs
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-6 * 3600), used: 8, reset: reset),
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-3 * 3600), used: 14, reset: reset)
        ]

        let merged = state.readings(logs: logs, manual: [])
        XCTAssertEqual(visible(merged), [.weekly])
        let forecast = Forecast(merged, provider: .codex, kind: .weekly, now: now)
        XCTAssertEqual(forecast.basis, .direct)
        XCTAssertEqual(forecast.span, 6 * 3600, accuracy: 1)
        // 8% -> 20% over 6h = 2%/h -> 80% remaining = 40h usable.
        XCTAssertEqual(forecast.untilEmpty!, 40 * 3600, accuracy: 1)

        // If identity silently changes without auth.json mtime change, unattributed logs must NOT be merged.
        let other = try snapshot("acct-b", window(10080, 25, expires: 120 * 3600), at: now)
        XCTAssertTrue(state.accept(other, requested: login, now: now))
        let afterSwitch = state.readings(logs: logs, manual: [])
        XCTAssertEqual(afterSwitch.count, 1)
        XCTAssertNil(Forecast(afterSwitch, provider: .codex, kind: .weekly, now: now).ratePerSecond)
    }

    func testUnsyncedFallbackKeepsMultiSampleHistoryForActiveWindowsOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("auth.json")
        try Data().write(to: file)
        let loginTime = now.addingTimeInterval(-8 * 3600)
        try FileManager.default.setAttributes([.modificationDate: loginTime], ofItemAtPath: file.path)

        let state = CodexUsageState(login: CodexLogin(home: home))
        let reset = now.addingTimeInterval(100 * 3600)
        let logs = [
            // Older event had 5h, latest event only has weekly -> 5h must not be carried forward.
            UsageSample(provider: .codex, kind: .fiveHour, date: now.addingTimeInterval(-3 * 3600), used: 20, reset: now.addingTimeInterval(3600)),
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-3 * 3600), used: 10, reset: reset),
            UsageSample(provider: .codex, kind: .weekly, date: now, used: 16, reset: reset)
        ]
        let records = state.readings(logs: logs, manual: [])
        XCTAssertEqual(visible(records), [.weekly])
        let forecast = Forecast(records, provider: .codex, kind: .weekly, now: now)
        XCTAssertEqual(forecast.basis, .direct)
        XCTAssertEqual(forecast.span, 3 * 3600, accuracy: 1)
        XCTAssertEqual(forecast.untilEmpty!, 42 * 3600, accuracy: 1)
    }
}
