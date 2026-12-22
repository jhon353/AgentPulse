import Foundation

/// Forecasts treat the displayed percentage as an observation, never as a live clock.
/// A reset, a major drop in cumulative use, or a change of provider starts a new series.
public struct Forecast: Equatable, Sendable {
    public enum Basis: Equatable, Sendable {
        case direct
        case priorWindow
        case cycleAverage
    }

    public let sample: UsageSample?
    public let span: TimeInterval
    public let minimumSpan: TimeInterval
    public let ratePerSecond: Double?
    public let stale: Bool
    public let untilReset: TimeInterval
    public private(set) var historical = false
    public private(set) var basis: Basis?
    public var remaining: Double? { sample.map { 100 - $0.used } }

    /// Uncapped estimate. Display at most the time until refill as usable time.
    public var untilEmpty: TimeInterval? {
        guard let remaining, !stale else { return nil }
        if remaining == 0 { return 0 }
        guard let ratePerSecond, ratePerSecond > 0 else { return nil }
        return remaining / ratePerSecond
    }
    public var atRisk: Bool { untilEmpty.map { $0 < untilReset } ?? false }
    public var reduction: Int? {
        guard atRisk, let untilEmpty, untilEmpty > 0 else { return nil }
        return min(100, Int(ceil((1 - untilEmpty / untilReset) * 100)))
    }

    /// Maximum downward fluctuation (percentage points) treated as backend
    /// reconciliation or float rounding jitter within the same window.
    static let jitterTolerance: Double = 1.5

    static func resetTolerance(for kind: WindowKind) -> TimeInterval {
        kind == .fiveHour ? 180 : 600
    }

    static func minimumSpan(for kind: WindowKind) -> TimeInterval {
        kind == .fiveHour ? 8 * 60 : 60 * 60
    }

    public init(_ records: [UsageSample], provider: Provider, kind: WindowKind, now: Date) {
        let minimum = Self.minimumSpan(for: kind)
        minimumSpan = minimum
        let history = records.filter {
            $0.provider == provider && $0.kind == kind && (0...100).contains($0.used)
                && $0.date <= now && $0.reset > $0.date && ($0.reset.timeIntervalSince($0.date) <= kind.duration + 300 ||
                    ($0.reset == .distantFuture && $0.used == 0 && now.timeIntervalSince($0.date) < kind.duration))
        }.sorted { $0.date < $1.date }
        guard let last = history.last, last.reset > now else {
            sample = nil
            span = 0
            ratePerSecond = nil
            stale = false
            untilReset = 0
            basis = nil
            return
        }
        sample = last
        untilReset = last.reset.timeIntervalSince(now)
        stale = now.timeIntervalSince(last.date) > (kind == .fiveHour ? 1800 : 86400)

        // Use the time-weighted mean change, not the average per log event.
        // If logs are sparse, include the observation just outside the target span.
        // Allow small downward reconciliation / floating-point jitter (<= 1.5%)
        // using a running minimum so cumulative large drops still start a new series.
        let lookback: TimeInterval = kind == .fiveHour ? 7200 : 3 * 86400
        let resetTolerance = Self.resetTolerance(for: kind)
        let isIdleSliding = Self.isIdleSlidingWindow(last, kind: kind)
        var first = last
        var low = last.used
        for entry in history.dropLast().reversed() {
            if isIdleSliding && Self.isIdleSlidingWindow(entry, kind: kind) {
                first = entry
                if last.date.timeIntervalSince(first.date) >= lookback { break }
                continue
            }
            guard abs(entry.reset.timeIntervalSince(last.reset)) <= resetTolerance,
                  entry.used <= low + Self.jitterTolerance else { break }
            if entry.used < low { low = entry.used }
            first = entry
            if last.date.timeIntervalSince(first.date) >= lookback { break }
        }
        let currentSpan = last.date.timeIntervalSince(first.date)
        if currentSpan >= minimum {
            span = currentSpan
            ratePerSecond = max(0, last.used - first.used) / span
            basis = .direct
        } else if kind == .weekly, last.used > 0 && last.used < 100, !stale,
                  let prior = Self.recentBaseline(history, current: last, now: now) {
            span = prior.span
            ratePerSecond = prior.rate
            historical = true
            basis = .priorWindow
        } else if kind == .weekly, currentSpan >= 60, last.used >= 1 && last.used < 100,
                  !stale, last.reset != .distantFuture,
                  case let cycleElapsed = kind.duration - last.reset.timeIntervalSince(last.date),
                  cycleElapsed >= 4 * 3600 {
            span = cycleElapsed
            ratePerSecond = last.used / cycleElapsed
            historical = true
            basis = .cycleAverage
        } else {
            span = currentSpan
            ratePerSecond = nil
            basis = nil
        }
    }

    /// Unused 5h windows in some CLIs report a rolling `reset = now + 5h` while `used == 0`.
    private static func isIdleSlidingWindow(_ sample: UsageSample, kind: WindowKind) -> Bool {
        sample.used == 0 && (
            sample.reset == .distantFuture ||
            abs(sample.reset.timeIntervalSince(sample.date) - kind.duration) <= 120
        )
    }

    // A new weekly bucket can use a prior rate as a visibly labelled reference.
    // Only take differences within ONE continuous segment. Never subtract two
    // balances across refills, models, account switches or large downward corrections.
    private static func recentBaseline(_ history: [UsageSample], current: UsageSample, now: Date)
        -> (span: TimeInterval, rate: Double)? {
        let resetTolerance = Self.resetTolerance(for: .weekly)
        let minimumBaseline: TimeInterval = 6 * 3600
        var end: UsageSample?
        var low: Double?
        var baseline: (TimeInterval, Double)?
        for point in history.reversed() {
            if now.timeIntervalSince(point.date) > WindowKind.weekly.duration { break }
            if abs(current.reset.timeIntervalSince(point.reset)) <= resetTolerance || point.reset == .distantFuture {
                if baseline != nil { break }
                end = nil
                low = nil
                continue
            }
            guard let newest = end, let currentLow = low,
                  abs(point.reset.timeIntervalSince(newest.reset)) <= resetTolerance,
                  point.used <= currentLow + Self.jitterTolerance else {
                if baseline != nil { break }
                end = point
                low = point.used
                continue
            }
            if point.used < currentLow { low = point.used }
            let duration = newest.date.timeIntervalSince(point.date)
            if duration >= minimumBaseline && newest.used > point.used {
                baseline = (duration, (newest.used - point.used) / duration)
                if duration >= 3 * 86400 { break }
            }
        }
        return baseline
    }
}

public extension AgentRun {
    var completionKey: String { "\(id)@\(Int(updated.timeIntervalSince1970))" }
}

/// Keep a baseline at launch. Never turn past history into new notifications.
public struct CompletionTracker {
    private var prior: [String: AgentRun]?
    public private(set) var unread = Set<String>()
    public private(set) var dismissedWaiting = Set<String>()
    private var notifiedWaiting = Set<String>()
    private var announcedCompletions = Set<String>()
    public init() {}

    public mutating func update(_ runs: [AgentRun], now: Date) -> [AgentRun] {
        updateEvents(runs, now: now).completed
    }

    public mutating func updateEvents(_ runs: [AgentRun], now: Date) -> (completed: [AgentRun], waiting: [AgentRun]) {
        let previous = prior
        prior = Dictionary(runs.map { ($0.id, $0) }, uniquingKeysWith: { $0.updated >= $1.updated ? $0 : $1 })

        // Carry forward unread / announced keys when a completed turn's `updated`
        // timestamp nudges forward (e.g. DB summary/metadata flush 1-2s after reply).
        if let previous {
            for run in runs where run.status == .completed {
                guard let old = previous[run.id],
                      old.status == .completed,
                      old.started == run.started,
                      old.completionKey != run.completionKey else { continue }
                if unread.remove(old.completionKey) != nil {
                    unread.insert(run.completionKey)
                }
                if announcedCompletions.remove(old.completionKey) != nil {
                    announcedCompletions.insert(run.completionKey)
                }
            }
        }

        let currentCompletedKeys = Set(runs.filter { $0.status == .completed }.map(\.completionKey))
        unread.formIntersection(currentCompletedKeys)
        let currentWaitingKeys = Set(runs.filter { $0.status == .waiting }.map(\.waitingKey))
        notifiedWaiting.formIntersection(currentWaitingKeys)
        dismissedWaiting.formIntersection(currentWaitingKeys)

        guard let previous else {
            announcedCompletions = currentCompletedKeys
            return ([], [])
        }
        let liveIDs = Set(runs.map(\.id))
        announcedCompletions = announcedCompletions.filter { key in
            guard let sep = key.lastIndex(of: "@") else { return false }
            return liveIDs.contains(String(key[..<sep]))
        }

        let completed = runs.filter { run in
            guard run.status == .completed else { return false }
            let old = previous[run.id]
            let transitionedFromActive = old.map { $0.status == .running || $0.status == .waiting } ?? false
            let maxAge: TimeInterval = transitionedFromActive ? 300 : 90
            guard now.timeIntervalSince(run.updated) < maxAge else { return false }

            if let old {
                if old.status == .completed {
                    guard old.started != run.started, run.updated > old.updated else { return false }
                } else if transitionedFromActive {
                    // Transcript mtime often flushes before DB status flips RUNNING -> IDLE,
                    // leaving `updated` equal (or sub-second truncated) across the transition.
                    guard run.updated >= old.updated.addingTimeInterval(-1) else { return false }
                } else {
                    guard run.updated >= old.updated else { return false }
                }
            }
            guard announcedCompletions.insert(run.completionKey).inserted else { return false }
            return unread.insert(run.completionKey).inserted
        }
        let waiting = runs.filter { run in
            let transitionedFromOther = previous[run.id].map { $0.status != .waiting } ?? false
            let maxAge: TimeInterval = transitionedFromOther ? 1800 : 600
            guard run.status == .waiting,
                  !dismissedWaiting.contains(run.waitingKey),
                  now.timeIntervalSince(run.updated) < maxAge else { return false }
            if let old = previous[run.id], old.status == .waiting,
               old.summary == run.summary, old.detail == run.detail {
                return false
            }
            return notifiedWaiting.insert(run.waitingKey).inserted
        }
        return (completed, waiting)
    }

    public mutating func acknowledge(_ runs: [AgentRun]) {
        unread.subtract(runs.map(\.completionKey))
    }

    public mutating func dismissWaiting(_ runs: [AgentRun]) {
        dismissedWaiting.formUnion(runs.filter { $0.status == .waiting }.map(\.waitingKey))
    }
}

public extension AgentRun {
    var waitingKey: String { "\(id)@waiting@\(detail)\u{1F}\(summary)" }
}
