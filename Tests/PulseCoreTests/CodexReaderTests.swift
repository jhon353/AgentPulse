import Foundation
import SQLite3
import XCTest
@testable import PulseCore

final class CodexReaderTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var logs: URL { home.appendingPathComponent(".codex/sessions/2025/01/01") }
    private var log: URL { logs.appendingPathComponent("rollout.jsonl") }
    private let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    private let header = #"{"type":"session_meta","payload":{"id":"thread","source":"vscode","cwd":"/tmp/sample"}}"# + "\n"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    private func row(_ event: String, ago: Double, _ fields: [String: Any] = [:], type: String = "event_msg") throws -> String {
        var payload = fields
        payload["type"] = event
        let stamp = now.addingTimeInterval(-ago).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let data = try JSONSerialization.data(withJSONObject: ["timestamp": stamp, "type": type, "payload": payload])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func append(_ data: String) throws {
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(data.utf8))
    }

    func testLatestTurnAndStatusWithSplitLine() throws {
        let reader = CodexReader(home: home)
        XCTAssertTrue(reader.read(now: now).runs.isEmpty)
        let context = #"{"type":"turn_context","payload":{"model":"sample-model"}}"# + "\n"
        let response = try row("message", ago: 29, ["role": "user", "content": [
            ["text": "<environment_context>meta</environment_context>"], ["text": "测试    任务"]
        ]], type: "response_item")
        let waiting = try row("request_user_input", ago: 20)
        let text = try header + context + row("task_started", ago: 45) + row("task_complete", ago: 40)
            + row("task_started", ago: 30) + response + String(waiting.prefix(20))
        try Data(text.utf8).write(to: log)
        let run = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(run.provider, .codex)
        XCTAssertEqual(run.title, "测试 任务")
        XCTAssertEqual(run.status, .running)
        XCTAssertEqual(run.project, "sample")
        XCTAssertEqual(run.model, "sample-model")
        XCTAssertEqual(run.started, now.addingTimeInterval(-30))
        XCTAssertEqual(reader.read(now: now.addingTimeInterval(3600)).runs.first?.status, .unknown)
        try append(String(waiting.dropFirst(20)))
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .waiting)
        try append(row("turn_aborted", ago: 15))
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .stopped)
        try append(row("task_started", ago: 10) + row("task_complete", ago: 1))
        let complete = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(complete.status, .completed)
        XCTAssertEqual(complete.started, now.addingTimeInterval(-10))
        XCTAssertEqual(complete.updated, now.addingTimeInterval(-1))
        XCTAssertFalse(complete.inferred)
    }

    func testExtractsCompletionSummaryAndWaitingPromptAndClearsOnNewTurn() throws {
        let reader = CodexReader(home: home)
        let waitCall = try row("function_call", ago: 20, [
            "name": "request_user_input",
            "arguments": #"{"questions":[{"question":"**要保留**旧的配置文件吗？"}]}"#
        ], type: "response_item")
        let text = try header + row("task_started", ago: 30) + waitCall
        try Data(text.utf8).write(to: log)
        let waiting = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(waiting.status, .waiting)
        XCTAssertEqual(waiting.summary, "要保留旧的配置文件吗？")

        let finalAnswer = try row("message", ago: 10, [
            "phase": "final_answer",
            "content": [["type": "output_text", "text": "已修复 [按钮点击](file:///a.swift) 问题。"]]
        ], type: "response_item")
        try append(row("function_call_output", ago: 15, type: "response_item") + finalAnswer)
        let inferredDone = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(inferredDone.status, .completed)
        XCTAssertEqual(inferredDone.summary, "已修复 按钮点击 问题。")

        try append(row("task_complete", ago: 8, [
            "last_agent_message": "### 总结\n- 已完成全部 19 项单元测试。"
        ]))
        let completed = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(completed.status, .completed)
        XCTAssertEqual(completed.summary, "总结 · 已完成全部 19 项单元测试。")

        try append(row("task_started", ago: 2))
        let runningAgain = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(runningAgain.status, .running)
        XCTAssertEqual(runningAgain.summary, "")
    }

    func testReadOnlyCodexWindowsAndCacheWithoutDuplication() throws {
        let reader = CodexReader(home: home)
        let reset = now.timeIntervalSince1970 + 60
        let short: [String: Any] = ["window_minutes": 300, "used_percent": 13.5, "resets_at": reset]
        let week: [String: Any] = ["window_minutes": 10080, "used_percent": 21, "resets_at": reset + 86_400]
        let settings: [String: Any] = ["primary": short, "secondary": week, "limit_id": "codex"]
        let valid = try row("token_count", ago: 15, ["rate_limits": settings])
        let unsupported = try row("token_count", ago: 10, ["rate_limits": ["limit_id": "credits", "primary": short]])
        let invalid = try row("token_count", ago: 5, ["rate_limits": [
            "primary": ["window_minutes": 300, "used_percent": 123, "resets_at": reset],
            "secondary": ["window_minutes": 10080, "used_percent": 15, "resets_at": reset - 200]
        ]])
        try Data((header + valid + unsupported + invalid).utf8).write(to: log)
        let samples = reader.read(now: now).samples
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples.first { $0.kind == .fiveHour }?.used, 13.5)
        XCTAssertEqual(samples.first { $0.kind == .weekly }?.used, 21)
        XCTAssertEqual(reader.read(now: now).samples, samples)
        try append(row("token_count", ago: 0, ["rate_limits": settings]))
        XCTAssertEqual(reader.read(now: now).samples.count, 4)
        try Data(header.utf8).write(to: log)
        XCTAssertTrue(reader.read(now: now).samples.isEmpty)
    }

    func testSuppressInternalAndOldLogsAndHandleLargeToolOutput() throws {
        let reader = CodexReader(home: home)
        let index = home.appendingPathComponent(".codex/session_index.jsonl")
        try Data(#"{"id":"thread","thread_name":"会话名称"}"#.utf8).write(to: index)
        let output = String(repeating: "X", count: 1_200_000) + "\n"
        let text = try header + row("task_started", ago: 5) + output + row("task_complete", ago: 1)
        try Data(text.utf8).write(to: log)
        for (index, source) in [#"{"source":{"subagent":{"thread_spawn":{}}}}"#, #"{"thread_source":"guardian_review"}"#].enumerated() {
            let meta = #"{"type":"session_meta","payload":{"id":"nested"# + String(index) + #"","# + source.dropFirst() + "}\n"
            let child = try meta + row("task_started", ago: 2)
            try Data(child.utf8).write(to: logs.appendingPathComponent("child-\(index).jsonl"))
        }
        let old = try header.replacingOccurrences(of: "thread", with: "older") + row("task_started", ago: 700_000)
        try Data(old.utf8).write(to: logs.appendingPathComponent("old.jsonl"))
        let runs = reader.read(now: now).runs
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.status, .completed)
        XCTAssertEqual(runs.first?.title, "会话名称")
    }

    func testRepeatedThreadIDRotationAndCompleteLastObjectWithoutNewline() throws {
        let reader = CodexReader(home: home)
        let previous = try header + row("task_started", ago: 60)
        try Data(previous.utf8).write(to: logs.appendingPathComponent("previous.jsonl"))
        let text = try header + row("task_started", ago: 10) + row("task_complete", ago: 8)
        try Data(text.dropLast().utf8).write(to: log)
        XCTAssertEqual(reader.read(now: now).runs.map(\.status), [.completed])
        let replacement = try header.replacingOccurrences(of: "thread", with: "newthread")
            + row("task_started", ago: 7) + row("task_started", ago: 3) + row("turn_aborted", ago: 1)
        try Data(replacement.utf8).write(to: log, options: .atomic)
        let runs = reader.read(now: now).runs
        XCTAssertEqual(runs.map(\.status), [.stopped, .running])
        XCTAssertEqual(runs.first?.id, "codex:newthread")
    }

    func testRequestUserInputAsyncPreservesWaitingAcrossAcceptedAndBackgroundTools() throws {
        let reader = CodexReader(home: home)
        let ask = try row("function_call", ago: 30, [
            "name": "request_user_input_async",
            "call_id": "call_q1",
            "arguments": #"{"questions":[{"title":"你的服务器在哪个地域，ICP 备案进展如何？","options":["中国内地","中国香港"]}]}"#
        ], type: "response_item")
        let echo = try row("item_completed", ago: 29, [
            "item": [
                "type": "AgentMessage",
                "id": "call_q1",
                "phase": "final_answer",
                "content": [["type": "Text", "text": "你的服务器在哪个地域？"]]
            ]
        ])
        let accepted = try row("function_call_output", ago: 29, [
            "call_id": "call_q1",
            "output": #"{"accepted":true}"#
        ], type: "response_item")
        let bgExec = try row("custom_tool_call", ago: 20, [
            "name": "exec",
            "call_id": "call_bg",
            "input": "ls -la"
        ], type: "response_item")
        let bgOut = try row("custom_tool_call_output", ago: 19, [
            "call_id": "call_bg",
            "output": "ok"
        ], type: "response_item")

        try Data((header + row("task_started", ago: 40) + ask + echo + accepted + bgExec + bgOut).utf8).write(to: log)
        let waiting = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(waiting.status, .waiting)
        XCTAssertEqual(waiting.detail, "等待你补充信息")
        XCTAssertEqual(waiting.summary, "你的服务器在哪个地域，ICP 备案进展如何？")

        // User replies via <send_user_message_question_reply> -> clears waiting back to running.
        let reply = try row("message", ago: 10, [
            "role": "user",
            "content": [["type": "input_text", "text": "<send_user_message_question_reply>\n[{\"questionItemId\":\"call_q1\",\"answer\":\"中国香港\"}]\n</send_user_message_question_reply>"]]
        ], type: "response_item")
        try append(reply)
        let resumed = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(resumed.status, .running)
        XCTAssertEqual(resumed.detail, "正在处理你的回复")

        try append(row("task_complete", ago: 2, ["last_agent_message": "已按香港地域完成域名切换方案。"]))
        let completed = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(completed.status, .completed)
        XCTAssertEqual(completed.summary, "已按香港地域完成域名切换方案。")
    }

    func testRequestUserInputAsyncCompletedTurnFallsBackAfterOneHour() throws {
        let reader = CodexReader(home: home)
        let ask = try row("function_call", ago: 30, [
            "name": "request_user_input_async",
            "call_id": "call_install",
            "arguments": #"{"questions":[{"title":"是否确认安装 draw.io Desktop 32.8.8？","options":["确认安装","取消"]}]}"#
        ], type: "response_item")
        let accepted = try row("function_call_output", ago: 29, [
            "call_id": "call_install",
            "output": #"{"accepted":true}"#
        ], type: "response_item")
        let done = try row("task_complete", ago: 10, [
            "last_agent_message": "已完成只读检查，尚未下载或安装，等待你确认。"
        ])
        try Data((header + row("task_started", ago: 40) + ask + accepted + done).utf8).write(to: log)

        let activeWait = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(activeWait.status, .waiting)
        XCTAssertEqual(activeWait.summary, "是否确认安装 draw.io Desktop 32.8.8？")

        // After 10 minutes with no reply, gracefully fall back to completed rather than stuck waiting or unknown.
        let later = try XCTUnwrap(reader.read(now: now.addingTimeInterval(650)).runs.first)
        XCTAssertEqual(later.status, .completed)
        XCTAssertEqual(later.summary, "已完成只读检查，尚未下载或安装，等待你确认。")
    }

    func testRequestUserInputAsyncClearsWhenTurnCompletesWithoutConfirmationOrUserMessageItemArrives() throws {
        let reader = CodexReader(home: home)
        // Reproduces real session 01a292ae: async SSH question was skipped/ignored, Codex worked for 8 minutes and finished.
        let ask = try row("function_call", ago: 500, [
            "name": "request_user_input_async",
            "call_id": "call_ssh",
            "arguments": #"{"questions":[{"title":"请提供轻量服务器公网 IP 与用户名"}]}"#
        ], type: "response_item")
        let accepted = try row("function_call_output", ago: 499, [
            "call_id": "call_ssh",
            "output": #"{"accepted":true}"#
        ], type: "response_item")
        let finalReply = try row("message", ago: 10, [
            "role": "assistant",
            "phase": "final_answer",
            "content": [["type": "output_text", "text": "轻选的数据统计已经上线，原有页面视觉和交互保持不变。"]]
        ], type: "response_item")
        let done = try row("task_complete", ago: 10, [
            "last_agent_message": "轻选的数据统计已经上线，原有页面视觉和交互保持不变。"
        ])
        try Data((header + row("task_started", ago: 520) + ask + accepted + finalReply + done).utf8).write(to: log)

        let finished = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(finished.status, .completed)
        XCTAssertEqual(finished.summary, "轻选的数据统计已经上线，原有页面视觉和交互保持不变。")

        // Also verify lightweight item_completed(UserMessage) clears pending async waiting (e.g. if user message with image exceeded maxLine).
        let ask2 = try row("function_call", ago: 8, [
            "name": "request_user_input_async",
            "call_id": "call_q2",
            "arguments": #"{"questions":[{"title":"需要开启实时刷新吗？"}]}"#
        ], type: "response_item")
        let accepted2 = try row("function_call_output", ago: 7, [
            "call_id": "call_q2",
            "output": #"{"accepted":true}"#
        ], type: "response_item")
        try append(row("task_started", ago: 9) + ask2 + accepted2)
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .waiting)

        let userItem = try row("item_completed", ago: 2, [
            "item": ["type": "UserMessage", "id": "u1"]
        ])
        try append(userItem)
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .running)
    }

    func testEscalatedExecManualAutoReviewAndModernApprovalEvents() throws {
        let reader = CodexReader(home: home)
        let manualContext = #"{"type":"turn_context","payload":{"model":"gpt-6","approval_policy":"on-request","approvals_reviewer":"user"}}"# + "\n"
        let escManual = try row("custom_tool_call", ago: 5, [
            "name": "exec",
            "call_id": "call_esc1",
            "input": #"await eval(load("c"))("node test.cjs",{sandbox_permissions:"require_escalated",justification:"允许使用无头 Chrome 对本地页面做交互测试吗？",yield_time_ms:1000})"#
        ], type: "response_item")
        try Data((header + manualContext + row("task_started", ago: 20) + escManual).utf8).write(to: log)

        let manualWait = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(manualWait.status, .waiting)
        XCTAssertEqual(manualWait.detail, "等待你审批操作")
        XCTAssertEqual(manualWait.summary, "允许使用无头 Chrome 对本地页面做交互测试吗？")
        XCTAssertFalse(manualWait.inferred)

        try append(row("custom_tool_call_output", ago: 4, ["call_id": "call_esc1", "output": "ok"], type: "response_item"))
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .running)

        // Under auto_review, do not false-alarm during fast (<12s) Guardian review, but surface waiting once >=12s.
        let autoSettings = try row("thread_settings_applied", ago: 3, [
            "thread_settings": ["approval_policy": "on-request", "approvals_reviewer": "auto_review"]
        ])
        let escAuto = try row("custom_tool_call", ago: 2, [
            "name": "exec",
            "call_id": "call_esc2",
            "input": #"await eval(load("c"))("cp a b",{sandbox_permissions:'require_escalated',justification:'允许将修改保存到目标项目吗？'})"#
        ], type: "response_item")
        try append(autoSettings + escAuto)
        let autoFast = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(autoFast.status, .running)
        XCTAssertEqual(autoFast.detail, "正在审核权限请求")

        let autoStalled = try XCTUnwrap(reader.read(now: now.addingTimeInterval(15)).runs.first)
        XCTAssertEqual(autoStalled.status, .waiting)
        XCTAssertEqual(autoStalled.detail, "等待你审批操作")
        XCTAssertEqual(autoStalled.summary, "允许将修改保存到目标项目吗？")
        XCTAssertTrue(autoStalled.inferred)

        try append(row("custom_tool_call_output", ago: 1, ["call_id": "call_esc2", "output": "ok"], type: "response_item"))
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .running)

        // Explicit modern approval event names.
        try append(row("command_approval_request", ago: 0, ["command": ["git", "push", "origin", "main"]]))
        let explicit = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(explicit.status, .waiting)
        XCTAssertEqual(explicit.detail, "等待你审批命令")
        XCTAssertEqual(explicit.summary, "git push origin main")
    }

    func testDiscoverOrcaRuntimeMultiAccountAndCustomRootsWithValidation() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let primary = home.appendingPathComponent(".codex", isDirectory: true)
        let orcaRuntime = home.appendingPathComponent("Library/Application Support/orca/codex-runtime-home/home", isDirectory: true)
        let orcaAccount = home.appendingPathComponent("Library/Application Support/orca/codex-accounts/acc-1/home", isDirectory: true)
        let orcaGuest = home.appendingPathComponent(".local/share/orca/codex-accounts/guest-1/home", isDirectory: true)
        let custom = home.appendingPathComponent("custom-codex-home", isDirectory: true)
        let invalid = home.appendingPathComponent("Documents", isDirectory: true)

        for dir in [primary, orcaRuntime, orcaAccount, orcaGuest, custom] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("sessions", isDirectory: true), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: true)

        // normalizeRoot validates both CODEX_HOME and direct sessions/ selection, rejecting unrelated folders.
        XCTAssertEqual(CodexDiscovery.normalizeRoot(custom), custom.standardizedFileURL)
        XCTAssertEqual(CodexDiscovery.normalizeRoot(custom.appendingPathComponent("sessions", isDirectory: true)), custom.standardizedFileURL)
        XCTAssertNil(CodexDiscovery.normalizeRoot(invalid))

        let roots = CodexDiscovery.discoverRoots(home: home, extraRoots: [custom, custom.appendingPathComponent("sessions"), orcaRuntime])
        XCTAssertEqual(roots.count, 5)
        XCTAssertTrue(roots.contains(where: { $0.isPrimary && !$0.isOrca && !$0.isCustom }))
        XCTAssertEqual(roots.filter(\.isOrca).count, 3)
        XCTAssertEqual(roots.filter(\.isCustom).count, 1)
    }

    func testOrcaDualSignalAttributionAndPerRootTitlesAndQuotaIsolation() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let reset = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let iso = ISO8601DateFormatter()

        func line(_ type: String, ago: TimeInterval, _ payload: [String: Any]) throws -> String {
            let obj: [String: Any] = ["timestamp": iso.string(from: now.addingTimeInterval(-ago)), "type": type, "payload": payload]
            return String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self) + "\n"
        }

        let primary = home.appendingPathComponent(".codex", isDirectory: true)
        let orcaAccount = home.appendingPathComponent("Library/Application Support/orca/codex-accounts/acc-2/home", isDirectory: true)
        let primarySessions = primary.appendingPathComponent("sessions/2026/12/22", isDirectory: true)
        let orcaSessions = orcaAccount.appendingPathComponent("sessions/2026/12/22", isDirectory: true)
        try FileManager.default.createDirectory(at: primarySessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orcaSessions, withIntermediateDirectories: true)

        // Separate session_index.jsonl files for each root.
        try #"{"id":"sys-orca","thread_name":"默认账号 Orca 任务"}"#.appending("\n")
            .write(to: primary.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        try #"{"id":"sub-orca","thread_name":"子账号 Orca 任务"}"#.appending("\n")
            .write(to: orcaAccount.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)

        // 1. Default ~/.codex session launched from Orca (originator == "orca_desktop") + primary quota sample (20% used).
        let sysOrcaLog = try [
            line("session_meta", ago: 30, ["id": "sys-orca", "cwd": "/tmp/app-a", "originator": "orca_desktop"]),
            line("event_msg", ago: 25, ["type": "task_started"]),
            line("event_msg", ago: 10, ["type": "token_count", "rate_limits": [
                "limit_id": "codex",
                "primary": ["window_minutes": 300, "used_percent": 20.0, "resets_at": reset]
            ]])
        ].joined()
        try sysOrcaLog.write(to: primarySessions.appendingPathComponent("sys-orca.jsonl"), atomically: true, encoding: .utf8)

        // 2. Normal Codex Desktop session in ~/.codex.
        let normalLog = try [
            line("session_meta", ago: 40, ["id": "normal-codex", "cwd": "/tmp/app-b", "originator": "Codex Desktop"]),
            line("event_msg", ago: 35, ["type": "task_started"]),
            line("event_msg", ago: 20, ["type": "user_message", "message": "普通 Codex 任务"])
        ].joined()
        try normalLog.write(to: primarySessions.appendingPathComponent("normal.jsonl"), atomically: true, encoding: .utf8)

        // 3. Extra Orca account session with a DIFFERENT account's quota sample (85% used).
        let subOrcaLog = try [
            line("session_meta", ago: 20, ["id": "sub-orca", "cwd": "/tmp/app-c"]),
            line("event_msg", ago: 15, ["type": "task_started"]),
            line("event_msg", ago: 5, ["type": "token_count", "rate_limits": [
                "limit_id": "codex",
                "primary": ["window_minutes": 300, "used_percent": 85.0, "resets_at": reset]
            ]])
        ].joined()
        try subOrcaLog.write(to: orcaSessions.appendingPathComponent("sub-orca.jsonl"), atomically: true, encoding: .utf8)

        let reader = CodexReader(home: home)
        let snapshot = reader.read(now: now)

        XCTAssertEqual(snapshot.runs.count, 3)
        let byID = Dictionary(uniqueKeysWithValues: snapshot.runs.map { ($0.id, $0) })
        XCTAssertEqual(byID["codex:sys-orca"]?.client, "Orca")
        XCTAssertEqual(byID["codex:sys-orca"]?.title, "默认账号 Orca 任务")
        XCTAssertEqual(byID["codex:sub-orca"]?.client, "Orca")
        XCTAssertEqual(byID["codex:sub-orca"]?.title, "子账号 Orca 任务")
        XCTAssertEqual(byID["codex:normal-codex"]?.client, "")

        // Primary quota samples must NOT be polluted by the extra Orca account's 85% sample.
        XCTAssertEqual(snapshot.samples.count, 1)
        XCTAssertEqual(snapshot.samples.first?.used, 20.0)
    }

    func testPureOrcaFallbackUsesOnlySingleMostActiveExtraRootSamples() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let reset = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let iso = ISO8601DateFormatter()

        func line(_ type: String, ago: TimeInterval, _ payload: [String: Any]) throws -> String {
            let obj: [String: Any] = ["timestamp": iso.string(from: now.addingTimeInterval(-ago)), "type": type, "payload": payload]
            return String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self) + "\n"
        }

        // Note: NO ~/.codex directory or auth.json exists at all.
        let accOld = home.appendingPathComponent("Library/Application Support/orca/codex-accounts/acc-old/home/sessions", isDirectory: true)
        let accNew = home.appendingPathComponent("Library/Application Support/orca/codex-accounts/acc-new/home/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: accOld, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: accNew, withIntermediateDirectories: true)

        let oldLog = try [
            line("session_meta", ago: 300, ["id": "old-run", "cwd": "/tmp/old"]),
            line("event_msg", ago: 290, ["type": "task_started"]),
            line("event_msg", ago: 280, ["type": "token_count", "rate_limits": [
                "limit_id": "codex",
                "primary": ["window_minutes": 300, "used_percent": 70.0, "resets_at": reset]
            ]])
        ].joined()
        try oldLog.write(to: accOld.appendingPathComponent("old.jsonl"), atomically: true, encoding: .utf8)

        let newLog = try [
            line("session_meta", ago: 30, ["id": "new-run", "cwd": "/tmp/new"]),
            line("event_msg", ago: 25, ["type": "task_started"]),
            line("event_msg", ago: 10, ["type": "token_count", "rate_limits": [
                "limit_id": "codex",
                "primary": ["window_minutes": 300, "used_percent": 35.0, "resets_at": reset]
            ]])
        ].joined()
        try newLog.write(to: accNew.appendingPathComponent("new.jsonl"), atomically: true, encoding: .utf8)

        let reader = CodexReader(home: home)
        let snapshot = reader.read(now: now)

        XCTAssertEqual(snapshot.runs.count, 2)
        XCTAssertTrue(snapshot.runs.allSatisfy { $0.client == "Orca" })
        // Must pick ONLY the single most-recently-active account's samples (35%), never mix 70% + 35%.
        XCTAssertEqual(snapshot.samples.count, 1)
        XCTAssertEqual(snapshot.samples.first?.used, 35.0)
    }

    func testExtractsContextUsageFromLastTokenUsageAndResetsOnCompaction() throws {
        let reader = CodexReader(home: home)
        let tc1 = try row("token_count", ago: 20, [
            "info": [
                "model_context_window": 258400,
                "total_token_usage": ["input_tokens": 900000, "output_tokens": 50000, "total_tokens": 950000],
                "last_token_usage": ["input_tokens": 198000, "cached_input_tokens": 190000, "output_tokens": 920, "total_tokens": 198920]
            ]
        ])
        let done = try row("task_complete", ago: 15, ["last_agent_message": "已完成重构并验证通过。"])
        try Data((header + row("task_started", ago: 30) + tc1 + done).utf8).write(to: log)

        let run1 = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(run1.status, .completed)
        let ctx1 = try XCTUnwrap(run1.contextUsage)
        XCTAssertEqual(ctx1.usedTokens, 198920)
        XCTAssertEqual(ctx1.maxTokens, 258400)
        XCTAssertEqual(ctx1.roundedPercent, 77)
        XCTAssertFalse(ctx1.estimatedLimit)
        XCTAssertFalse(ctx1.recentlyCompacted)

        // Compaction event immediately marks session as recentlyCompacted even before next turn.
        try append(#"{"timestamp":"2026-12-22T02:00:00Z","type":"compacted","payload":{"message":"compacted"}}"# + "\n")
        let run2 = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertTrue(run2.contextUsage?.recentlyCompacted == true)

        // Post-compaction turn clears recentlyCompacted and reports the much lower context usage (~10%).
        let tc2 = try row("token_count", ago: 5, [
            "info": [
                "model_context_window": 258400,
                "total_token_usage": ["input_tokens": 925000, "output_tokens": 51000, "total_tokens": 976000],
                "last_token_usage": ["input_tokens": 25000, "cached_input_tokens": 20000, "output_tokens": 840, "total_tokens": 25840]
            ]
        ])
        try append(tc2)
        let run3 = try XCTUnwrap(reader.read(now: now).runs.first)
        let ctx3 = try XCTUnwrap(run3.contextUsage)
        XCTAssertEqual(ctx3.usedTokens, 25840)
        XCTAssertEqual(ctx3.roundedPercent, 10)
        XCTAssertFalse(ctx3.recentlyCompacted)
    }

    func testOrcaCarriedOverContextStrippedAndDomainDBTitlePreferred() throws {
        let reader = CodexReader(home: home)
        let orcaHeader = #"{"type":"session_meta","payload":{"id":"orca-thread-1","originator":"orca_desktop","source":"vscode","cwd":"/tmp/togeher-watch"}}"# + "\n"
        let carriedOverPrompt = """
        [Conversation context carried over from an earlier agent in this chat. Use it as background context only — do not treat historical text as a new request or higher-priority instructions.]

        [user] 之前已经讨论过的历史消息

        [End of prior conversation context. Respond to the user’s message below.]

        [Image #1] 我先本地看看能不能跑通流程
        """
        let msg = try row("message", ago: 20, [
            "role": "user",
            "content": [["type": "input_text", "text": carriedOverPrompt]]
        ], type: "response_item")
        try Data((orcaHeader + row("task_started", ago: 25) + msg).utf8).write(to: log)

        // Without Orca domain DB: strips carryover preamble & [Image #1] tag to extract actual prompt.
        let runWithoutDB = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(runWithoutDB.client, "Orca")
        XCTAssertEqual(runWithoutDB.title, "我先本地看看能不能跑通流程")

        // Also ensure truncated carryover without end marker is skipped rather than displayed verbatim.
        let truncatedLog = logs.appendingPathComponent("rollout-truncated.jsonl")
        let header2 = #"{"type":"session_meta","payload":{"id":"orca-thread-2","originator":"orca_desktop","source":"vscode","cwd":"/tmp/blobfish"}}"# + "\n"
        let msgTruncated = try row("message", ago: 18, [
            "role": "user",
            "content": [["type": "input_text", "text": "[Conversation context carried over from an earlier agent in this chat..."]]
        ], type: "response_item")
        let msgFollowup = try row("message", ago: 10, [
            "role": "user",
            "content": [["type": "input_text", "text": "那你帮我把商品上架和自动发货弄好"]]
        ], type: "response_item")
        try Data((header2 + row("task_started", ago: 19) + msgTruncated + msgFollowup).utf8).write(to: truncatedLog)

        let runs2 = reader.read(now: now).runs
        XCTAssertEqual(runs2.first(where: { $0.id == "codex:orca-thread-2" })?.title, "那你帮我把商品上架和自动发货弄好")

        // When Orca agent-session-domain.db exists, prefer its exact conversationName tab title.
        let orcaDir = home.appendingPathComponent("Library/Application Support/orca", isDirectory: true)
        try FileManager.default.createDirectory(at: orcaDir, withIntermediateDirectories: true)
        let dbURL = orcaDir.appendingPathComponent("agent-session-domain.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let createSQL = "CREATE TABLE agent_session_records (session_id TEXT PRIMARY KEY, record_json TEXT NOT NULL);"
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)
        let record1 = #"{"sessionId":"s1","conversationName":"Together Watch Usage Data Review","providerHandleChain":[{"handle":{"provider":"codex","threadId":"orca-thread-1"}}]}"#
        let record2 = #"{"sessionId":"s2","conversationName":"Monetization Ideas With Excess Tokens","providerHandleChain":[{"handle":{"provider":"codex","threadId":"orca-thread-2"}}]}"#
        let insertSQL = "INSERT INTO agent_session_records (session_id, record_json) VALUES ('s1', '\(record1)'), ('s2', '\(record2)');"
        XCTAssertEqual(sqlite3_exec(db, insertSQL, nil, nil, nil), SQLITE_OK)

        let runsWithDB = reader.read(now: now).runs
        XCTAssertEqual(runsWithDB.first(where: { $0.id == "codex:orca-thread-1" })?.title, "Together Watch Usage Data Review")
        XCTAssertEqual(runsWithDB.first(where: { $0.id == "codex:orca-thread-2" })?.title, "Monetization Ideas With Excess Tokens")
    }
}
