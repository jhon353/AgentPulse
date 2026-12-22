import XCTest
@testable import PulseCore

final class ForecastTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func measure(_ used: Double, _ ago: Double, _ reset: Double = 2, _ kind: WindowKind = .fiveHour,
                 _ provider: Provider = .codex) -> UsageSample {
        UsageSample(provider: provider, kind: kind, date: now.addingTimeInterval(-ago * 3600),
                    used: used, reset: now.addingTimeInterval(reset * 3600))
    }
    func evaluate(_ samples: [UsageSample], _ kind: WindowKind = .fiveHour) -> Forecast {
        Forecast(samples, provider: .codex, kind: kind, now: now)
    }
    func testDifferentWindowsAndSourcesNeverMix() {
        let value = evaluate([measure(20, 2, 1), measure(40, 1, 2, .fiveHour, .antigravity), measure(80, 0)])
        XCTAssertNil(value.untilEmpty)
        XCTAssertEqual(value.remaining, 20)
    }
    func testHoursAndRecommendedChange() {
        let value = evaluate([measure(80, 0), measure(40, 2), measure(41, 1.9), measure(48, 1.5)])
        XCTAssertEqual(value.untilEmpty, 3600)
        XCTAssertEqual(value.reduction, 50)
        XCTAssertTrue(value.atRisk)
    }
    func testWeekly() {
        let value = evaluate([measure(25, 72, 24, .weekly), measure(70, 0, 24, .weekly)], .weekly)
        XCTAssertEqual(value.untilEmpty!, 2 * 86400, accuracy: 1)
        XCTAssertFalse(value.atRisk)
    }
    func testNewWeekUsesOneHistoricalRateAndTheCurrentBalance() {
        let history = [measure(10, 120, -12, .weekly), measure(55, 48, -12, .weekly)]
        let value = evaluate(history + [measure(70, 0, 100, .weekly)], .weekly)
        XCTAssertTrue(value.historical)
        XCTAssertEqual(value.untilEmpty!, 2 * 86400, accuracy: 1)
        XCTAssertTrue(value.atRisk)
        let fresh = evaluate(history + [measure(35, 8, 100, .weekly), measure(60, 0, 100, .weekly)], .weekly)
        XCTAssertFalse(fresh.historical)
        XCTAssertEqual(fresh.span, 8 * 3600)
    }
    func testInvalidBaselinesAndExpiredLastWindow() {
        let history = [measure(10, 110, -12, .weekly), measure(60, 48, -24, .weekly)]
        XCTAssertNil(evaluate(history + [measure(70, 0, 100, .weekly)], .weekly).untilEmpty)
        XCTAssertNil(evaluate([measure(20, 2, 1), measure(40, 1, -0.1)]).remaining)
        let unused = UsageSample(provider: .antigravity, kind: .weekly, date: now, used: 0, reset: .distantFuture)
        let forecast = Forecast([unused], provider: .antigravity, kind: .weekly, now: now)
        XCTAssertEqual(forecast.remaining, 100)
        XCTAssertNil(forecast.untilEmpty)
    }
    func testUnknownStaleExpiredAndExhausted() {
        XCTAssertNil(evaluate([measure(2, 0.1), measure(90, 0)]).untilEmpty)
        XCTAssertTrue(evaluate([measure(45, 2), measure(90, 1)]).stale)
        XCTAssertNil(evaluate([measure(45, 2), measure(90, 1)]).untilEmpty)
        XCTAssertNil(evaluate([measure(30, 1, -0.1)]).remaining)
        XCTAssertNil(evaluate([measure(90, 2), measure(80, 0)]).untilEmpty)
        XCTAssertNil(evaluate([measure(20, 1), measure(20, 0)]).untilEmpty)
        XCTAssertEqual(evaluate([measure(100, 0)]).untilEmpty, 0)
    }
    func testCompletionsAreAnnouncedOnce() {
        var tracker = CompletionTracker()
        var run = AgentRun(id: "1", provider: .codex, title: "", project: "", status: .completed,
                           detail: "", started: now.addingTimeInterval(-30), updated: now.addingTimeInterval(-10))
        XCTAssertTrue(tracker.update([run], now: now).isEmpty)
        run.status = .running
        _ = tracker.update([run], now: now)
        run.status = .completed
        run.updated = now
        XCTAssertEqual(tracker.update([run], now: now).count, 1)
        XCTAssertTrue(tracker.update([run], now: now).isEmpty)
        XCTAssertEqual(tracker.unread.count, 1)
        tracker.acknowledge([run])
        XCTAssertTrue(tracker.unread.isEmpty)
    }

    func testCompletionWithSameUpdatedTimestampAndPostCompletionMetadataNudge() {
        var tracker = CompletionTracker()
        // 1. Running session whose transcript mtime already equals the final reply timestamp.
        var run = AgentRun(id: "antigravity:shark", provider: .antigravity, title: "Install Sharkode Now",
                           project: "Antigravity", status: .running, detail: "正在执行任务",
                           started: now.addingTimeInterval(-10), updated: now.addingTimeInterval(-2))
        _ = tracker.updateEvents([run], now: now)
        XCTAssertTrue(tracker.unread.isEmpty)

        // 2. DB flips RUNNING -> IDLE/completed with the exact same `updated` timestamp.
        run.status = .completed
        run.detail = "本轮已回复"
        let finished = tracker.updateEvents([run], now: now)
        XCTAssertEqual(finished.completed.map(\.id), ["antigravity:shark"])
        XCTAssertEqual(tracker.unread, [run.completionKey])

        // 3. DB flushes metadata 2 seconds later (`updated` bumps, same `started`): must NOT vanish from unread, must NOT re-alert.
        run.updated = now
        let nudged = tracker.updateEvents([run], now: now.addingTimeInterval(2))
        XCTAssertTrue(nudged.completed.isEmpty)
        XCTAssertEqual(tracker.unread, [run.completionKey])

        // 4. After user acknowledges, another metadata nudge must stay acknowledged.
        tracker.acknowledge([run])
        XCTAssertTrue(tracker.unread.isEmpty)
        run.updated = now.addingTimeInterval(1)
        let postAck = tracker.updateEvents([run], now: now.addingTimeInterval(3))
        XCTAssertTrue(postAck.completed.isEmpty)
        XCTAssertTrue(tracker.unread.isEmpty)

        // 5. Brief flicker completed -> unknown -> completed on an already-announced turn must not re-alert.
        run.status = .unknown
        _ = tracker.updateEvents([run], now: now.addingTimeInterval(4))
        run.status = .completed
        let flickered = tracker.updateEvents([run], now: now.addingTimeInterval(5))
        XCTAssertTrue(flickered.completed.isEmpty)
        XCTAssertTrue(tracker.unread.isEmpty)
    }

    func testWaitingEventsAndSummaryExcerpt() {
        var tracker = CompletionTracker()
        var run = AgentRun(id: "w1", provider: .codex, title: "任务", project: "demo", status: .waiting,
                           detail: "等待确认", started: now.addingTimeInterval(-60), updated: now.addingTimeInterval(-5),
                           summary: "是否继续？")
        // Initial baseline must not alert on pre-existing waiting tasks.
        let initial = tracker.updateEvents([run], now: now)
        XCTAssertTrue(initial.waiting.isEmpty)
        XCTAssertTrue(initial.completed.isEmpty)
        // Same waiting prompt must not repeat.
        XCTAssertTrue(tracker.updateEvents([run], now: now).waiting.isEmpty)
        // Changing prompt text while still waiting should alert once.
        run.summary = "是否允许执行测试？"
        run.updated = now.addingTimeInterval(-2)
        XCTAssertEqual(tracker.updateEvents([run], now: now).waiting.count, 1)
        XCTAssertTrue(tracker.updateEvents([run], now: now).waiting.isEmpty)
        // Leaving waiting and returning later should alert again.
        run.status = .running
        run.updated = now.addingTimeInterval(-1)
        XCTAssertTrue(tracker.updateEvents([run], now: now).waiting.isEmpty)
        run.status = .waiting
        run.updated = now
        XCTAssertEqual(tracker.updateEvents([run], now: now).waiting.count, 1)

        // Prompt change within the exact same second must not collide on waitingKey.
        run.summary = "是否允许执行 rm -rf？"
        XCTAssertEqual(tracker.updateEvents([run], now: now).waiting.count, 1)
        XCTAssertTrue(tracker.updateEvents([run], now: now).waiting.isEmpty)

        // Transitioning from running -> waiting after a delay (> 180s, < 1800s) must still alert.
        var delayed = AgentRun(id: "w2", provider: .antigravity, title: "部署", project: "demo", status: .running,
                               detail: "正在执行命令", started: now.addingTimeInterval(-600), updated: now.addingTimeInterval(-400))
        _ = tracker.updateEvents([run, delayed], now: now)
        delayed.status = .waiting
        delayed.detail = "等待命令审批"
        delayed.summary = "npm run deploy"
        XCTAssertEqual(tracker.updateEvents([run, delayed], now: now).waiting.count, 1)

        // SummaryText edge cases
        XCTAssertEqual(SummaryText.excerpt(#"{"risk_level":"low","outcome":"allow"}"#), "")
        XCTAssertEqual(SummaryText.excerpt("```bash\necho hi\n```\n\n---\n已修复 **Bug** 并通过 [CI](https://example.com)。"), "已修复 Bug 并通过 CI。")
        let long = String(repeating: "测", count: 120)
        let clipped = SummaryText.excerpt(long, limit: 20)
        XCTAssertEqual(clipped.count, 20)
        XCTAssertTrue(clipped.hasSuffix("…"))
    }

    func testSmallDownwardJitterAndReconciliationDoesNotBreakSeries() {
        // Real agy.json pattern: tiny float oscillation (-0.00033%) + pre-reservation settlement refund (-0.41%, -0.97%).
        let weeklySamples = [
            measure(0.0, 22, 146, .weekly, .antigravity),
            measure(1.43970, 21, 146, .weekly, .antigravity),
            measure(0.47025, 10, 146, .weekly, .antigravity),      // -0.969% settlement refund
            measure(1.47091, 9, 146, .weekly, .antigravity),
            measure(1.47058, 8.9, 146, .weekly, .antigravity),     // -0.00033% float jitter
            measure(6.16965, 0.1, 146, .weekly, .antigravity),
            measure(5.75829, 0, 146, .weekly, .antigravity)        // -0.411% settlement refund at tip
        ]
        let weekly = Forecast(weeklySamples, provider: .antigravity, kind: .weekly, now: now)
        XCTAssertEqual(weekly.basis, .direct)
        XCTAssertFalse(weekly.historical)
        XCTAssertEqual(weekly.span, 22 * 3600, accuracy: 1)
        XCTAssertNotNil(weekly.untilEmpty)
        XCTAssertFalse(weekly.atRisk)

        // Cumulative staircase drop > jitterTolerance (10 -> 9 -> 8 -> 7) must still break the series.
        let staircaseDrop = [
            measure(10, 3, 2),
            measure(9, 2, 2),
            measure(8, 1, 2),
            measure(7, 0, 2)
        ]
        let broken = evaluate(staircaseDrop)
        // Running min stays 7, so 8 (<= 8.5) is included (1h span), 9 (> 8.5) breaks, delta clamped to 0.
        XCTAssertEqual(broken.span, 3600, accuracy: 1)
        XCTAssertEqual(broken.ratePerSecond, 0)
        XCTAssertNil(broken.untilEmpty)
    }

    func testResetDriftWithinToleranceAndIdleSlidingWindow() {
        // Minor reset drift: 120s for 5h (<= 180s), 420s for weekly (<= 600s).
        let fiveHour = evaluate([
            UsageSample(provider: .codex, kind: .fiveHour, date: now.addingTimeInterval(-3600),
                        used: 10, reset: now.addingTimeInterval(2 * 3600 - 120)),
            UsageSample(provider: .codex, kind: .fiveHour, date: now,
                        used: 30, reset: now.addingTimeInterval(2 * 3600))
        ])
        XCTAssertEqual(fiveHour.basis, .direct)
        XCTAssertEqual(fiveHour.span, 3600, accuracy: 1)
        XCTAssertEqual(fiveHour.untilEmpty!, 3.5 * 3600, accuracy: 1)

        let weekly = evaluate([
            UsageSample(provider: .codex, kind: .weekly, date: now.addingTimeInterval(-2 * 3600),
                        used: 10, reset: now.addingTimeInterval(5 * 86400 + 420)),
            UsageSample(provider: .codex, kind: .weekly, date: now,
                        used: 12, reset: now.addingTimeInterval(5 * 86400))
        ], .weekly)
        XCTAssertEqual(weekly.basis, .direct)
        XCTAssertEqual(weekly.span, 2 * 3600, accuracy: 1)

        // Idle sliding 5h window: used == 0, reset rolls forward as date + 5h on each poll.
        let idleSamples = (0...4).map { i -> UsageSample in
            let t = now.addingTimeInterval(Double(-20 + i * 5) * 60)
            return UsageSample(provider: .antigravity, kind: .fiveHour, date: t,
                               used: 0, reset: t.addingTimeInterval(WindowKind.fiveHour.duration + 5))
        }
        let idle = Forecast(idleSamples, provider: .antigravity, kind: .fiveHour, now: now)
        XCTAssertEqual(idle.basis, .direct)
        XCTAssertEqual(idle.ratePerSecond, 0)
        XCTAssertNil(idle.untilEmpty)
    }

    func testWeeklyShorterMinimumAndCycleAverageFallback() {
        // Direct weekly measurement starts at 1 hour (down from 6 hours).
        let oneHour = evaluate([
            measure(10, 1.0, 120, .weekly),
            measure(11, 0, 120, .weekly)
        ], .weekly)
        XCTAssertEqual(oneHour.basis, .direct)
        XCTAssertFalse(oneHour.historical)
        XCTAssertEqual(oneHour.span, 3600, accuracy: 1)
        XCTAssertEqual(oneHour.untilEmpty!, 89 * 3600, accuracy: 1)

        // Cold start: 2 consistent samples 2 minutes apart, 24h elapsed in weekly cycle, 12% used -> cycleAverage fallback.
        let coldStart = evaluate([
            measure(12, 2.0 / 60.0, 144, .weekly),
            measure(12, 0, 144, .weekly)
        ], .weekly)
        XCTAssertEqual(coldStart.basis, .cycleAverage)
        XCTAssertTrue(coldStart.historical)
        XCTAssertEqual(coldStart.span, 24 * 3600, accuracy: 1)
        // 12% in 24h = 0.5%/h -> 88% remaining = 176h usable (> 144h until reset -> not at risk).
        XCTAssertEqual(coldStart.untilEmpty!, 176 * 3600, accuracy: 1)
        XCTAssertFalse(coldStart.atRisk)

        // Prior week with 8h segment and minor jitter still provides priorWindow baseline (higher priority than cycleAverage).
        let priorWeek = [
            measure(20, 30, -12, .weekly, .antigravity),
            measure(22.4, 24, -12, .weekly, .antigravity),
            measure(22.0, 23.5, -12, .weekly, .antigravity), // -0.4% jitter inside prior week
            measure(28, 20, -12, .weekly, .antigravity)
        ]
        let newWeek = [
            measure(5, 2.0 / 60.0, 144, .weekly, .antigravity),
            measure(5, 0, 144, .weekly, .antigravity)
        ]
        let fromPrior = Forecast(priorWeek + newWeek, provider: .antigravity, kind: .weekly, now: now)
        XCTAssertEqual(fromPrior.basis, .priorWindow)
        XCTAssertTrue(fromPrior.historical)
        XCTAssertEqual(fromPrior.span, 10 * 3600, accuracy: 1)
    }

    func testDismissWaitingSuppressesAlertsAndResetsOnExitOrNewPrompt() {
        var tracker = CompletionTracker()
        var w1 = AgentRun(id: "dw1", provider: .codex, title: "任务1", project: "demo", status: .waiting,
                          detail: "等待确认", started: now.addingTimeInterval(-60), updated: now.addingTimeInterval(-5),
                          summary: "是否继续？")
        var w2 = AgentRun(id: "dw2", provider: .antigravity, title: "任务2", project: "demo", status: .waiting,
                          detail: "等待审批", started: now.addingTimeInterval(-50), updated: now.addingTimeInterval(-4),
                          summary: "执行构建？")
        let running = AgentRun(id: "r1", provider: .codex, title: "运行中", project: "demo", status: .running,
                               detail: "执行中", started: now.addingTimeInterval(-30), updated: now)

        // Baseline establish
        _ = tracker.updateEvents([w1, w2, running], now: now)
        XCTAssertTrue(tracker.dismissedWaiting.isEmpty)

        // Dismiss single waiting item (ignores non-waiting items safely).
        tracker.dismissWaiting([w1, running])
        XCTAssertEqual(tracker.dismissedWaiting, [w1.waitingKey])

        // Re-running updateEvents keeps w1 dismissed and emits no duplicate alert.
        XCTAssertTrue(tracker.updateEvents([w1, w2, running], now: now).waiting.isEmpty)
        XCTAssertEqual(tracker.dismissedWaiting, [w1.waitingKey])

        // Batch dismiss remaining waiting item.
        tracker.dismissWaiting([w1, w2])
        XCTAssertEqual(tracker.dismissedWaiting, [w1.waitingKey, w2.waitingKey])

        // Changing prompt on w1 invalidates old dismissed key and triggers a new alert.
        w1.summary = "是否允许推送？"
        w1.updated = now.addingTimeInterval(1)
        let promptUpdate = tracker.updateEvents([w1, w2, running], now: now.addingTimeInterval(1))
        XCTAssertEqual(promptUpdate.waiting.map(\.id), ["dw1"])
        XCTAssertFalse(tracker.dismissedWaiting.contains(w1.waitingKey))
        XCTAssertTrue(tracker.dismissedWaiting.contains(w2.waitingKey))

        // Exiting waiting clears dismissed state for w2; re-entering waiting triggers a fresh alert.
        w2.status = .running
        w2.updated = now.addingTimeInterval(2)
        _ = tracker.updateEvents([w1, w2, running], now: now.addingTimeInterval(2))
        XCTAssertTrue(tracker.dismissedWaiting.isEmpty)

        w2.status = .waiting
        w2.updated = now.addingTimeInterval(3)
        let reentered = tracker.updateEvents([w1, w2, running], now: now.addingTimeInterval(3))
        XCTAssertEqual(reentered.waiting.map(\.id), ["dw2"])
    }
}
