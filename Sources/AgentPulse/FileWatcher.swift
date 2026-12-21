import CoreServices
import Foundation
import PulseCore

/// Watches local Codex and Antigravity log directories using macOS FSEvents.
/// High-noise sibling files (caches, debug logs, images) are dropped on a
/// background queue before waking the main actor, and dirty providers are
/// coalesced so a change in one tool never rescans the other.
@MainActor
final class FileWatcher {
    private let queue = DispatchQueue(label: "local.agentpulse.fsevents", qos: .utility)
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var stream: FSEventStreamRef?
    private var watchedPaths: [String] = []
    private var debounceWork: DispatchWorkItem?
    private var pendingProviders = Set<Provider>()
    private var callback: ((Set<Provider>) -> Void)?

    private final class CallbackBox {
        let codexRoot: String
        let antigravityRoot: String
        let onRelevantChange: (Set<Provider>) -> Void

        init(codexRoot: String, antigravityRoot: String, onRelevantChange: @escaping (Set<Provider>) -> Void) {
            self.codexRoot = codexRoot
            self.antigravityRoot = antigravityRoot
            self.onRelevantChange = onRelevantChange
        }

        func relevantProvider(for path: String) -> Provider? {
            if path.hasPrefix(codexRoot) {
                let relative = String(path.dropFirst(codexRoot.count))
                if relative == "/auth.json" || relative == "/session_index.jsonl" { return .codex }
                if relative.hasPrefix("/sessions/") && (relative.hasSuffix(".jsonl") || !relative.contains(".")) {
                    return .codex
                }
                return nil
            }
            if path.hasPrefix(antigravityRoot) {
                let relative = String(path.dropFirst(antigravityRoot.count))
                if relative.hasPrefix("/conversation_summaries.db") { return .antigravity }
                if relative.hasPrefix("/brain/") && relative.hasSuffix("/transcript.jsonl") { return .antigravity }
                return nil
            }
            return nil
        }
    }

    var isWatching: Bool { stream != nil && !watchedPaths.isEmpty }

    var activeLabels: [String] {
        var labels: [String] = []
        let codexPath = home.appendingPathComponent(".codex").standardizedFileURL.path
        let agPath = home.appendingPathComponent(".gemini/antigravity").standardizedFileURL.path
        if watchedPaths.contains(codexPath) { labels.append("Codex") }
        if watchedPaths.contains(agPath) { labels.append("Antigravity") }
        return labels
    }

    func start(onChange: @escaping (Set<Provider>) -> Void) {
        callback = onChange
        rebuildStreamIfNeeded()
    }

    /// Re-checks target directories (e.g. if one didn't exist when the app launched).
    func rebuildStreamIfNeeded() {
        let candidates = [
            home.appendingPathComponent(".codex").standardizedFileURL.path,
            home.appendingPathComponent(".gemini/antigravity").standardizedFileURL.path
        ].filter { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
        guard candidates != watchedPaths else { return }
        stopStream()
        watchedPaths = candidates
        guard !candidates.isEmpty else { return }

        let codexRoot = home.appendingPathComponent(".codex").standardizedFileURL.path
        let agRoot = home.appendingPathComponent(".gemini/antigravity").standardizedFileURL.path
        let box = CallbackBox(codexRoot: codexRoot, antigravityRoot: agRoot) { [weak self] providers in
            DispatchQueue.main.async {
                self?.scheduleDebounced(providers)
            }
        }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil,
            release: { pointer in
                guard let pointer else { return }
                Unmanaged<CallbackBox>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )
        let eventCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            var dirty = Set<Provider>()
            for index in 0..<min(numEvents, paths.count) {
                if let provider = box.relevantProvider(for: paths[index]) {
                    dirty.insert(provider)
                    if dirty.count == Provider.allCases.count { break }
                }
            }
            if !dirty.isEmpty {
                box.onRelevantChange(dirty)
            }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            eventCallback,
            &context,
            candidates as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.35,
            flags
        ) else {
            if let info = context.info {
                Unmanaged<CallbackBox>.fromOpaque(info).release()
            }
            watchedPaths = []
            return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        if FSEventStreamStart(created) {
            stream = created
        } else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            watchedPaths = []
        }
    }

    func stop() {
        debounceWork?.cancel()
        debounceWork = nil
        pendingProviders.removeAll()
        callback = nil
        stopStream()
        watchedPaths = []
    }

    private func stopStream() {
        guard let existing = stream else { return }
        stream = nil
        FSEventStreamStop(existing)
        FSEventStreamInvalidate(existing)
        FSEventStreamRelease(existing)
    }

    private func scheduleDebounced(_ providers: Set<Provider>) {
        pendingProviders.formUnion(providers)
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let batch = self.pendingProviders
            self.pendingProviders.removeAll()
            guard !batch.isEmpty else { return }
            self.callback?(batch)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    deinit {
        if let existing = stream {
            FSEventStreamStop(existing)
            FSEventStreamInvalidate(existing)
            FSEventStreamRelease(existing)
        }
    }
}
