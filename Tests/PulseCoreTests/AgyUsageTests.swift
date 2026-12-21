import Foundation
import XCTest
@testable import PulseCore

final class AgyUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00:00Z
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    // CLI envelope and field names verified against https://github.com/pingdotgg/t3code/issues/57288
    private let fixture = """
    {"status":"SUCCESS","usage":{"input_tokens":0},"command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.91,"reset_time":"2027-01-20T11:00:00Z"},
            {"id":"gemini-5h","window":"5h","remaining_fraction":0.7312,"reset_time":"2027-01-15T09:00:00.250Z"},
            {"id":"gemini-argon-wtu-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2027-01-20T11:00:00Z"}
        ]},
        {"name":"Claude and GPT models","buckets":[
            {"id":"3p-5h","window":"5h","remaining_fraction":1},
            {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}
        ]}
    ]}}}
    """

    func testSeparateGroupsAndUnusedWindows() throws {
        let result = AgyUsage.parse(Data(fixture.utf8), now: now)
        XCTAssertEqual(Set(result.groups.keys), ["Gemini", "Claude / GPT", "Gemini Argon"])
        let gemini = try XCTUnwrap(result.groups["Gemini"])
        XCTAssertEqual(gemini.map(\.kind), [.fiveHour, .weekly])
        let sample = try XCTUnwrap(gemini.first)
        XCTAssertEqual(sample.provider, .antigravity)
        XCTAssertEqual(sample.date, now)
        XCTAssertEqual(sample.used, 26.88, accuracy: 0.00001)
        XCTAssertEqual(sample.reset, now.addingTimeInterval(3600.25))
        XCTAssertEqual(gemini.last?.used, 9)
        XCTAssertEqual(result.groups["Gemini Argon"]?.first?.used, 100)
        XCTAssertEqual(result.groups["Claude / GPT"]?.map(\.used), [0, 0])
        XCTAssertEqual(result.groups["Claude / GPT"]?.map(\.reset), [.distantFuture, .distantFuture])
    }

    func testSkipsUnavailablePercentagesDisabledAndStaleWindows() {
        let data = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[
          {"id":"gemini-weekly","window":"weekly","remaining_amount":10,"reset_time":"2027-01-18T00:00:00Z"},
          {"id":"gemini-weekly","window":"weekly","remaining_fraction":true,"reset_time":"2027-01-18T00:00:00Z"},
          {"id":"gemini-weekly","window":"weekly","remaining_fraction":null,"reset_time":"2027-01-18T00:00:00Z"},
          {"id":"gemini-weekly","window":"weekly","remaining_fraction":-1,"reset_time":"2027-01-18T00:00:00Z"},
          {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.5},
          {"id":"gemini-5h","window":"5h","remaining_fraction":0.99,"disabled":true,"reset_time":"2027-01-15T09:00:00Z"},
          {"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"2027-01-16T00:00:00Z"},
          {"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"2027-01-15T07:59:59Z"}
        ]}]}}}
        """
        XCTAssertTrue(AgyUsage.parse(Data(data.utf8), now: now).groups.isEmpty)
        XCTAssertTrue(AgyUsage.parse(Data(fixture.replacingOccurrences(of: "SUCCESS", with: "ERROR").utf8), now: now).groups.isEmpty)
    }

    func testRunsOnlyUsageOutsideTheWorkspaceAndDrainsLargeOutput() throws {
        _ = try fixtureCLI("""
            [ "$*" = "usage --json" ] || exit 1
            [ "$PWD" = "/" ] || exit 2
            [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 3
            [ -n "$SSH_TTY" ] || exit 4
            printf '%100000s' ''
            cat <<'JSON'
            \(fixture)
            JSON
            """)
        let reader = AgyUsage(home: home)
        XCTAssertEqual(reader.fetch(now: now).groups, AgyUsage.parse(Data(fixture.utf8), now: now).groups)
    }

    func testMissingCLIAndProcessFailureDoNotLeakOutput() throws {
        let reader = AgyUsage(home: home)
        let missing = reader.fetch(executable: home.appendingPathComponent("missing"), now: now)
        XCTAssertTrue(missing.groups.isEmpty)
        XCTAssertTrue(missing.note.contains("未找到"))
        let cli = try fixtureCLI("echo PRIVATE_SAMPLE; echo PRIVATE_SAMPLE >&2; exit 1")
        let failure = reader.fetch(executable: cli, now: now)
        XCTAssertTrue(failure.groups.isEmpty)
        XCTAssertFalse(failure.note.contains("PRIVATE_SAMPLE"))
    }

    func testTimeout() throws {
        let cli = try fixtureCLI("exec /bin/sleep 10")
        let start = Date()
        let result = AgyUsage(home: home, timeout: 0.1).fetch(executable: cli, now: now)
        XCTAssertTrue(result.note.contains("超时"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    private func fixtureCLI(_ body: String) throws -> URL {
        let url = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}
