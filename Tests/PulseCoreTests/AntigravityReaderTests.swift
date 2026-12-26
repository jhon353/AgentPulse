import Foundation
import SQLite3
import XCTest
@testable import PulseCore

final class AntigravityReaderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let id = UUID().uuidString
    private var root: URL { home.appendingPathComponent(".gemini/antigravity") }
    private var db: OpaquePointer?

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("conversation_summaries.db").path, &db), SQLITE_OK)
        execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT,
                status TEXT DEFAULT 'CASCADE_RUN_STATUS_IDLE',
                last_user_input_time DATETIME DEFAULT '2027-01-15 07:58:00.100+00:00',
                last_modified_time DATETIME DEFAULT '2027-01-15 07:59:59.123+00:00',
                step_count INTEGER DEFAULT 2, not_fully_idle INTEGER DEFAULT 0, killed INTEGER DEFAULT 0,
                nesting_depth INTEGER DEFAULT 0, parent_conversation_id TEXT DEFAULT ''
            );
            INSERT INTO conversation_summaries (conversation_id, title, workspace_uris)
            VALUES ('\(id)', '  校验   看板 ', '["file:///tmp/project%20A"]');
            """)
    }

    override func tearDownWithError() throws {
        if db != nil { sqlite3_close(db) }
        try FileManager.default.removeItem(at: home)
    }

    func testRequiresMatchingFinalReplyAndRechecksTranscript() throws {
        let reader = AntigravityReader(home: home)
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .unknown)
        try lastStep(#"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{}]}"#)
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .unknown)
        try lastStep(###"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini","content":"## 完成了修改\n\n已跑通 **全部测试** 并更新 [App](file:///app)。"}"###)
        let snapshot = reader.read(now: now)
        let run = try XCTUnwrap(snapshot.runs.first)
        XCTAssertEqual(run.provider, .antigravity)
        XCTAssertEqual(run.status, .completed)
        XCTAssertTrue(run.inferred)
        XCTAssertEqual(run.project, "project A")
        XCTAssertEqual(run.folder, "/tmp/project A")
        XCTAssertEqual(run.title, "校验 看板")
        XCTAssertEqual(run.started, now.addingTimeInterval(-120))
        XCTAssertEqual(run.updated, now.addingTimeInterval(-1))
        XCTAssertEqual(run.model, "gemini")
        XCTAssertEqual(run.summary, "完成了修改 · 已跑通 全部测试 并更新 App。")
        XCTAssertTrue(snapshot.samples.isEmpty)
        execute("UPDATE conversation_summaries SET step_count = 3;")
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .unknown)
        try lastStep(#"{"step_index":2,"type":"PLANNER_RESPONSE","status":"CANCELED"}"#)
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .stopped)
        try lastStep(#"{"step_index":3,"type":"USER_INPUT""#)
        XCTAssertEqual(reader.read(now: now).runs.first?.status, .unknown)
    }

    func testCurrentWALAndSuppressionOfOldOrNestedRuns() {
        execute("""
            INSERT INTO conversation_summaries (conversation_id, nesting_depth) VALUES ('\(UUID())', 1);
            INSERT INTO conversation_summaries (conversation_id, parent_conversation_id) VALUES ('\(UUID())', 'parent');
            INSERT INTO conversation_summaries (conversation_id, last_modified_time) VALUES ('\(UUID())', '2026-12-01');
            UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING';
            """)
        let reader = AntigravityReader(home: home)
        XCTAssertEqual(reader.read(now: now).runs.map(\.status), [.running])
        XCTAssertEqual(reader.read(now: now.addingTimeInterval(3_600)).runs.map(\.status), [.unknown])
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_WAITING_FOR_USER';")
        XCTAssertEqual(reader.read(now: now).runs.map(\.status), [.waiting])
        execute("UPDATE conversation_summaries SET killed = 1;")
        XCTAssertEqual(reader.read(now: now).runs.map(\.status), [.stopped])
    }

    func testClosedIndexReadCreatesNoSidecars() throws {
        execute("PRAGMA wal_checkpoint(TRUNCATE);")
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        db = nil
        // macOS can retain the original WAL after closing the writable connection.
        let copy = home.appendingPathComponent("closed")
        let directory = copy.appendingPathComponent(".gemini/antigravity")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = "conversation_summaries.db"
        try FileManager.default.copyItem(at: root.appendingPathComponent(index), to: directory.appendingPathComponent(index))
        let reader = AntigravityReader(home: copy)
        XCTAssertEqual(reader.read(now: now).runs.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [index])
    }

    func testDetectsWaitingStatesFromTranscriptAndDB() throws {
        let reader = AntigravityReader(home: home)

        // 1. RUNNING in DB + ask_question tool call in transcript -> waiting with question prompt.
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING', step_count=1;")
        try transcript([
            #"{"step_index":19,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4","tool_calls":[{"name":"ask_question","args":{"questions":"[{\"question\":\"你更偏好哪种顶部贴合方案？\",\"options\":[\"灵动刘海\",\"菜单栏\"]}]"}}]}"#
        ])
        let askRun = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(askRun.status, .waiting)
        XCTAssertEqual(askRun.detail, "等待你回答问题")
        XCTAssertEqual(askRun.summary, "你更偏好哪种顶部贴合方案？")
        XCTAssertFalse(askRun.inferred)

        // 2. After user answers and final reply finishes in IDLE -> completed (not waiting).
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', step_count=22;")
        try transcript([
            #"{"step_index":20,"type":"GENERIC","status":"DONE","content":"A1: 灵动刘海"}"#,
            #"{"step_index":21,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4","content":"已按灵动刘海方案完成实现。"}"#
        ])
        let doneRun = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(doneRun.status, .completed)
        XCTAssertEqual(doneRun.summary, "已按灵动刘海方案完成实现。")

        // 3. write_file with RequestFeedback=true -> waiting for plan approval.
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING', step_count=23;")
        try transcript([
            #"{"step_index":22,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"write_file","args":{"Path":"\"/tmp/plan.md\"","ArtifactMetadata":"{\"RequestFeedback\":true,\"Summary\":\"重构缓存层并新增回归测试计划\"}"}}]}"#
        ])
        let planRun = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(planRun.status, .waiting)
        XCTAssertEqual(planRun.detail, "等待你审批方案")
        XCTAssertEqual(planRun.summary, "重构缓存层并新增回归测试计划")

        // 4. run_command with SafeToAutoRun=false -> immediate waiting for command approval.
        try transcript([
            #"{"step_index":23,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"rm -rf dist\"","SafeToAutoRun":"false","toolSummary":"\"清理构建输出目录\""}}]}"#
        ])
        let explicitCmd = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(explicitCmd.status, .waiting)
        XCTAssertEqual(explicitCmd.detail, "等待你审批命令")
        XCTAssertEqual(explicitCmd.summary, "清理构建输出目录")
        XCTAssertFalse(explicitCmd.inferred)

        // 5. Normal run_command: running within 15s, inferred waiting when stalled >= 15s, running again once backgrounded.
        try transcript([
            #"{"step_index":24,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"swift test\"","toolSummary":"\"运行单元测试\""}}]}"#
        ])
        let freshCmd = try XCTUnwrap(reader.read(now: now.addingTimeInterval(4)).runs.first)
        XCTAssertEqual(freshCmd.status, .running)
        XCTAssertEqual(freshCmd.detail, "正在执行命令")
        let stalledCmd = try XCTUnwrap(reader.read(now: now.addingTimeInterval(20)).runs.first)
        XCTAssertEqual(stalledCmd.status, .waiting)
        XCTAssertEqual(stalledCmd.detail, "等待你审批命令")
        XCTAssertEqual(stalledCmd.summary, "运行单元测试")
        XCTAssertTrue(stalledCmd.inferred)

        try transcript([
            #"{"step_index":24,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"swift test\"","toolSummary":"\"运行单元测试\""}}]}"#,
            #"{"step_index":25,"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: t-25"}"#
        ])
        let bgCmd = try XCTUnwrap(reader.read(now: now.addingTimeInterval(25)).runs.first)
        XCTAssertEqual(bgCmd.status, .running)

        // 6. Variant DB waiting status + preceding PLANNER_RESPONSE tool extraction.
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_WAITING_FOR_USER_APPROVAL';")
        try transcript([
            #"{"step_index":26,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"git push origin main\"","toolSummary":"\"推送主分支代码\""}}]}"#,
            #"{"step_index":27,"type":"GENERIC","status":"PENDING_APPROVAL","content":""}"#
        ])
        let dbWait = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(dbWait.status, .waiting)
        XCTAssertEqual(dbWait.detail, "等待你审批命令")
        XCTAssertEqual(dbWait.summary, "推送主分支代码")

        // 7. IDLE + not_fully_idle=1 -> running background tasks (not unknown).
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', not_fully_idle=1, step_count=28;")
        try transcript([
            #"{"step_index":27,"type":"PLANNER_RESPONSE","status":"DONE","content":"等待子任务完成"}"#
        ])
        let busyIdle = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(busyIdle.status, .running)
        XCTAssertEqual(busyIdle.detail, "后台任务进行中")
    }

    func testExtractsContextUsageAndDetectsCheckpointCompaction() throws {
        let reader = AntigravityReader(home: home)
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', not_fully_idle=0, step_count=3;")

        // 1. Completed turn with input + cache_read + output -> 75% of Antigravity's 512K Gemini context window.
        try transcript([
            #"{"step_index":1,"type":"USER_INPUT","status":"DONE","content":"继续重构"}"#,
            #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4-neon-high","input_tokens":12000,"cache_read_tokens":369000,"output_tokens":3000,"content":"重构完成。"}"#
        ])
        let highRun = try XCTUnwrap(reader.read(now: now).runs.first)
        XCTAssertEqual(highRun.status, .completed)
        let highCtx = try XCTUnwrap(highRun.contextUsage)
        XCTAssertEqual(highCtx.usedTokens, 384_000)
        XCTAssertEqual(highCtx.maxTokens, 512_000)
        XCTAssertEqual(highCtx.roundedPercent, 75)
        XCTAssertTrue(highCtx.estimatedLimit)
        XCTAssertFalse(highCtx.recentlyCompacted)
        XCTAssertEqual(AntigravityReader.estimatedContextWindow(forModel: "gemini-helium-high", observedTokens: 357_266), 512_000)
        XCTAssertEqual(AntigravityReader.estimatedContextWindow(forModel: "gemini-4-neon-high", observedTokens: 600_000), 1_000_000)

        // 2. Trailing CHECKPOINT immediately marks session as recentlyCompacted.
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_COMPLETED', step_count=4;")
        try transcript([
            #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4-neon-high","input_tokens":12000,"cache_read_tokens":735000,"output_tokens":3000,"content":"重构完成。"}"#,
            #"{"step_index":3,"type":"CHECKPOINT","status":"DONE","input_tokens":3000,"cache_read_tokens":740000,"output_tokens":4000,"content":"summary"}"#
        ])
        let compactedRun = try XCTUnwrap(reader.read(now: now).runs.first)
        let compactedCtx = try XCTUnwrap(compactedRun.contextUsage)
        XCTAssertTrue(compactedCtx.recentlyCompacted)

        // 3. Next turn after compaction reports low post-compact context (~6% of 512K).
        execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', step_count=5;")
        try transcript([
            #"{"step_index":3,"type":"CHECKPOINT","status":"DONE","input_tokens":3000,"cache_read_tokens":369000,"output_tokens":4000,"content":"summary"}"#,
            #"{"step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4-neon-high","input_tokens":29500,"cache_read_tokens":0,"output_tokens":500,"content":"继续。"}"#
        ])
        let postRun = try XCTUnwrap(reader.read(now: now).runs.first)
        let postCtx = try XCTUnwrap(postRun.contextUsage)
        XCTAssertEqual(postCtx.usedTokens, 30_000)
        XCTAssertEqual(postCtx.roundedPercent, 6)
        XCTAssertFalse(postCtx.recentlyCompacted)
    }

    func testDiscoversOrcaAgySessionsAndAggregatesRunningSubagents() throws {
        let orcaSession = home.appendingPathComponent("Library/Application Support/orca/agy-sessions/eb4bd32b9f3f1dbd5ed28ab58d8d8785")
        try FileManager.default.createDirectory(at: orcaSession, withIntermediateDirectories: true)
        var orcaDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(orcaSession.appendingPathComponent("conversation_summaries.db").path, &orcaDB), SQLITE_OK)
        defer { if orcaDB != nil { sqlite3_close(orcaDB) } }

        let parentID = UUID().uuidString
        let childID1 = UUID().uuidString
        let childID2 = UUID().uuidString
        let seededID = UUID().uuidString
        let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT,
                status TEXT DEFAULT 'CASCADE_RUN_STATUS_IDLE',
                last_user_input_time DATETIME DEFAULT '2027-01-15 07:20:00+00:00',
                last_modified_time DATETIME DEFAULT '2027-01-15 07:25:00+00:00',
                step_count INTEGER DEFAULT 2, not_fully_idle INTEGER DEFAULT 0, killed INTEGER DEFAULT 0,
                nesting_depth INTEGER DEFAULT 0, parent_conversation_id TEXT DEFAULT ''
            );
            -- Parent has been idle for 35 min while its subagents run (age > 900s on parent alone).
            INSERT INTO conversation_summaries (conversation_id, title, workspace_uris, status, last_user_input_time, last_modified_time, step_count, not_fully_idle, killed, nesting_depth, parent_conversation_id)
            VALUES ('\(parentID)', 'Monetization Ideas With Excess Tokens', '["file:///tmp/swarm-workspace"]', 'CASCADE_RUN_STATUS_IDLE', '2027-01-15 07:20:00+00:00', '2027-01-15 07:25:00+00:00', 115, 1, 0, 0, '');
            -- Two active subagents updated just 5 seconds ago.
            INSERT INTO conversation_summaries (conversation_id, title, workspace_uris, status, last_modified_time, step_count, not_fully_idle, killed, nesting_depth, parent_conversation_id)
            VALUES ('\(childID1)', '', '[]', 'CASCADE_RUN_STATUS_RUNNING', '2027-01-15 07:59:55+00:00', 40, 1, 0, 1, '\(parentID)');
            INSERT INTO conversation_summaries (conversation_id, title, workspace_uris, status, last_modified_time, step_count, not_fully_idle, killed, nesting_depth, parent_conversation_id)
            VALUES ('\(childID2)', '', '[]', 'CASCADE_RUN_STATUS_RUNNING', '2027-01-15 07:59:50+00:00', 22, 1, 0, 1, '\(parentID)');
            -- Seeded historical row with empty status and no local brain directory must be skipped.
            INSERT INTO conversation_summaries (conversation_id, title, workspace_uris, status, last_modified_time, step_count, not_fully_idle, killed, nesting_depth, parent_conversation_id)
            VALUES ('\(seededID)', 'Seeded Old Chat', '[]', '', '2027-01-15 07:00:00+00:00', 5, 0, 0, 0, '');
            """
        XCTAssertEqual(sqlite3_exec(orcaDB, sql, nil, nil, nil), SQLITE_OK)

        let reader = AntigravityReader(home: home)
        let runs = reader.read(now: now).runs
        XCTAssertNil(runs.first(where: { $0.id == "antigravity:\(seededID)" }))
        let parentRun = try XCTUnwrap(runs.first(where: { $0.id == "antigravity:\(parentID)" }))
        XCTAssertEqual(parentRun.client, "Orca")
        XCTAssertEqual(parentRun.status, .running)
        XCTAssertEqual(parentRun.detail, "2 个子智能体执行中")
        XCTAssertEqual(parentRun.project, "swarm-workspace")
        XCTAssertEqual(parentRun.updated, now.addingTimeInterval(-5))

        // Even during a brief gap where children just flipped IDLE while parent.not_fully_idle=1,
        // recent child activity keeps the parent running rather than stale unknown.
        XCTAssertEqual(sqlite3_exec(orcaDB, "UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', not_fully_idle=0 WHERE parent_conversation_id='\(parentID)';", nil, nil, nil), SQLITE_OK)
        let gapRun = try XCTUnwrap(reader.read(now: now).runs.first(where: { $0.id == "antigravity:\(parentID)" }))
        XCTAssertEqual(gapRun.status, .running)
        XCTAssertEqual(gapRun.detail, "后台任务进行中")
    }

    private func execute(_ sql: String) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    private func lastStep(_ row: String) throws {
        try transcript(["{}", row])
    }

    private func transcript(_ rows: [String]) throws {
        let folder = root.appendingPathComponent("brain/\(id)/.system_generated/logs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((rows.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("transcript.jsonl"))
    }
}
