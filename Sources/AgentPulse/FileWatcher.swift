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
    private var extraCodexRoots: [URL] = []
    private var watchedCodexRoots: [CodexRoot] = []
    private var debounceWork: DispatchWorkItem?
    private var pendingProviders = Set<Provider>()
    private var callback: ((Set<Provider>) -> Void)?

    private final class CallbackBox {
        let codexRoots: [String]
        let orcaAccountParents: [String]
        let antigravityRoot: String
        let onRelevantChange: (Set<Provider>) -> Void

        init(codexRoots: [String], orcaAccountParents: [String], antigravityRoot: String, onRelevantChange: @escaping (Set<Provider>) -> Void) {
            self.codexRoots = codexRoots
            self.orcaAccountParents = orcaAccountParents
            self.antigravityRoot = antigravityRoot
            self.onRelevantChange = onRelevantChange
        }

        func relevantProvider(for path: String) -> Provider? {
            for root in codexRoots {
                guard path == root || path.hasPrefix(root + "/") else { continue }
                let relative = String(path.dropFirst(root.count))
                if relative == "/auth.json" || relative == "/session_index.jsonl" { return .codex }
                if relative.hasPrefix("/sessions/") && (relative.hasSuffix(".jsonl") || !relative.contains(".")) {
                    return .codex
                }
                return nil
            }
            for parent in orcaAccountParents {
                guard path.hasPrefix(parent + "/") else { continue }
                if path.contains("/home/sessions/") && (path.hasSuffix(".jsonl") || !URL(fileURLWithPath: path).lastPathComponent.contains(".")) {
                    return .codex
                }
                if path.hasSuffix("/home/session_index.jsonl") {
                    return .codex
                }
            }
            if path == antigravityRoot || path.hasPrefix(antigravityRoot + "/") {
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
        let agPath = home.appendingPathComponent(".gemini/antigravity").standardizedFileURL.path
        if watchedCodexRoots.contains(where: { !$0.isOrca }) { labels.append("Codex") }
        if watchedCodexRoots.contains(where: { $0.isOrca }) { labels.append("Orca") }
        if watchedPaths.contains(agPath) { labels.append("Antigravity") }
        return labels
    }

    func updateExtraCodexRoots(_ roots: [URL]) {
        extraCodexRoots = roots
        rebuildStreamIfNeeded()
    }

    func start(onChange: @escaping (Set<Provider>) -> Void) {
        callback = onChange
        rebuildStreamIfNeeded()
    }

    /// Re-checks target directories (e.g. if one didn't exist when the app launched,
    /// or when Orca creates a new managed account home).
    func rebuildStreamIfNeeded() {
        let discoveredCodex = CodexDiscovery.discoverRoots(
            home: home,
            extraRoots: extraCodexRoots,
            envCodexHome: ProcessInfo.processInfo.environment["CODEX_HOME"],
            includePrimaryWithoutSessions: true
        )
        let codexPaths = discoveredCodex.map { $0.url.standardizedFileURL.path }

        let orcaAccountParents = [
            home.appendingPathComponent("Library/Application Support/orca/codex-accounts").standardizedFileURL.path,
            home.appendingPathComponent(".local/share/orca/codex-accounts").standardizedFileURL.path
        ].filter { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }

        let agPath = home.appendingPathComponent(".gemini/antigravity").standardizedFileURL.path
        var candidates: [String] = []
        var seen = Set<String>()
        func addCandidate(_ path: String) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
            if seen.insert(path).inserted { candidates.append(path) }
        }
        // Watch parent codex-accounts dirs directly instead of duplicating every child inside them
        for parent in orcaAccountParents { addCandidate(parent) }
        for path in codexPaths {
            if orcaAccountParents.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            addCandidate(path)
        }
        addCandidate(agPath)

        watchedCodexRoots = discoveredCodex
        guard candidates != watchedPaths else { return }
        stopStream()
        watchedPaths = candidates
        guard !candidates.isEmpty else { return }

        let box = CallbackBox(codexRoots: codexPaths, orcaAccountParents: orcaAccountParents, antigravityRoot: agPath) { [weak self] providers in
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
