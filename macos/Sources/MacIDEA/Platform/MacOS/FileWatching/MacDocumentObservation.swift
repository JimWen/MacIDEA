import AppKit
import CoreServices
import Darwin
import Foundation

private struct DocumentStatFingerprint: Equatable {
    let dev: dev_t
    let ino: ino_t
    let size: off_t
    let mtimeSec: Int
    let mtimeNsec: Int
    let ctimeSec: Int
    let ctimeNsec: Int

    static func capture(for url: URL) -> DocumentStatFingerprint? {
        var info = Darwin.stat()
        guard url.path.withCString({ Darwin.fstatat(AT_FDCWD, $0, &info, 0) }) == 0 else { return nil }
        return DocumentStatFingerprint(
            dev: info.st_dev,
            ino: info.st_ino,
            size: info.st_size,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec,
            ctimeSec: info.st_ctimespec.tv_sec,
            ctimeNsec: info.st_ctimespec.tv_nsec
        )
    }
}

/// Routes native file events without reading document contents or starting a stream.
struct MacDocumentEventRouter {
    private let documents: [(url: URL, paths: Set<String>)]

    init(urls: [URL]) {
        // FSEvents reports physical paths; keep logical aliases such as /tmp too.
        documents = urls.map { url in
            (url, Set([url.standardizedFileURL.path, url.resolvingSymlinksInPath().standardizedFileURL.path]))
        }
    }

    init(precomputedDocuments: [(url: URL, paths: Set<String>)]) {
        self.documents = precomputedDocuments
    }

    func affectedDocuments(paths: [String], eventFlags: [FSEventStreamEventFlags]) -> [URL] {
        let recoveryMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
            kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped |
            kFSEventStreamEventFlagRootChanged
        )
        guard paths.count == eventFlags.count,
              !eventFlags.contains(where: { $0 & recoveryMask != 0 }) else {
            return documents.map(\.url)
        }
        let parentMutationMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved |
            kFSEventStreamEventFlagItemRenamed
        )
        let events = zip(paths, eventFlags).map { path, flags in
            (path: URL(fileURLWithPath: path).standardizedFileURL.path,
             parentChanged: flags & parentMutationMask != 0)
        }
        return documents.filter { document in
            events.contains { event in
                document.paths.contains { path in
                    path == event.path || (event.parentChanged && path.hasPrefix(event.path + "/"))
                }
            }
        }.map(\.url)
    }
}

/// Open documents, including standalone files, retain parent watches until their owner closes.
/// All filesystem probing and FSEventStream lifecycle run off the MainActor on a dedicated
/// serial queue, and opening/closing files within already-watched directories updates the
/// route table in place without restarting `FSEventStream`.
final class MacDocumentObservation: DocumentFileObservation, @unchecked Sendable {
    private final class CallbackContext {
        weak var owner: MacDocumentObservation?
        init(_ owner: MacDocumentObservation) { self.owner = owner }
    }

    private static let observationQueue = DispatchQueue(
        label: "app.macidea.document-observation",
        qos: .utility
    )

    private let lock = NSRecursiveLock()
    private var urls: [URL]
    private var eventRouter = MacDocumentEventRouter(precomputedDocuments: [])
    private var watchedRoots: [String] = []
    private let onChange: @Sendable ([URL]) -> Void
    private var stream: FSEventStreamRef?
    private var focusObserver: NSObjectProtocol?
    private var cancelled = false
    private var knownFingerprints: [String: DocumentStatFingerprint?] = [:]
    private var streamRestartCountForTesting = 0

    init(urls: [URL], onChange: @escaping @Sendable ([URL]) -> Void) {
        self.urls = urls
        self.onChange = onChange
        Self.observationQueue.async { [weak self] in
            self?.applyDocumentListOnQueue(urls, forceStreamRestart: true, emitOnlyStatChanged: true)
        }
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            Self.observationQueue.async { [weak self] in
                self?.restartOnQueue(emitOnlyStatChanged: true)
            }
        }
    }

    func update(urls nextURLs: [URL]) -> Bool {
        lock.lock()
        let isCancelled = cancelled
        lock.unlock()
        guard !isCancelled else { return false }
        Self.observationQueue.async { [weak self] in
            self?.applyDocumentListOnQueue(nextURLs, forceStreamRestart: false, emitOnlyStatChanged: false)
        }
        return true
    }

    #if DEBUG
    func waitForPendingUpdatesForTesting() {
        Self.observationQueue.sync {}
    }

    var debugStreamRestartCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return streamRestartCountForTesting
    }
    #endif

    private func applyDocumentListOnQueue(
        _ nextURLs: [URL],
        forceStreamRestart: Bool,
        emitOnlyStatChanged: Bool
    ) {
        let rootsToStart: [String]?
        let streamToStop: FSEventStreamRef?
        let changedToEmit: [URL]
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        urls = nextURLs
        let nextStandardPaths = Set(nextURLs.map { $0.standardizedFileURL.path })
        knownFingerprints = knownFingerprints.filter { nextStandardPaths.contains($0.key) }

        let nextRoots = rebuildRouterAndRootsLocked(for: nextURLs, initializeFingerprints: true)
        let rootsChanged = nextRoots != watchedRoots
        if forceStreamRestart || rootsChanged || stream == nil {
            watchedRoots = nextRoots
            streamToStop = stream
            stream = nil
            rootsToStart = nextRoots
        } else {
            streamToStop = nil
            rootsToStart = nil
        }
        changedToEmit = emitOnlyStatChanged ? collectStatChangedLocked() : []
        lock.unlock()

        Self.stopAndRelease(streamToStop)
        if let rootsToStart {
            startStreamUnlocked(roots: rootsToStart)
        }
        if !changedToEmit.isEmpty {
            onChange(changedToEmit)
        }
    }

    private func restartOnQueue(emitOnlyStatChanged: Bool) {
        let rootsToStart: [String]
        let streamToStop: FSEventStreamRef?
        let urlsToEmit: [URL]
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        rootsToStart = rebuildRouterAndRootsLocked(for: urls, initializeFingerprints: false)
        watchedRoots = rootsToStart
        streamToStop = stream
        stream = nil
        urlsToEmit = emitOnlyStatChanged ? collectStatChangedLocked() : urls
        lock.unlock()

        Self.stopAndRelease(streamToStop)
        startStreamUnlocked(roots: rootsToStart)
        if !urlsToEmit.isEmpty {
            onChange(urlsToEmit)
        }
    }

    /// Recomputes symlink targets off the MainActor on every update/restart so retargeted
    /// symlinks never stay pinned to an obsolete physical path or parent directory.
    private func rebuildRouterAndRootsLocked(
        for targetURLs: [URL],
        initializeFingerprints: Bool
    ) -> [String] {
        var routerDocs: [(url: URL, paths: Set<String>)] = []
        routerDocs.reserveCapacity(targetURLs.count)
        var rootSet: Set<String> = []
        for url in targetURLs {
            let standardized = url.standardizedFileURL
            let key = standardized.path
            let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
            let paths: Set<String> = [key, resolvedURL.path]
            if initializeFingerprints, knownFingerprints[key] == nil {
                knownFingerprints[key] = DocumentStatFingerprint.capture(for: url)
            }
            routerDocs.append((url, paths))
            rootSet.insert(standardized.deletingLastPathComponent().path)
            rootSet.insert(resolvedURL.deletingLastPathComponent().path)
        }
        eventRouter = MacDocumentEventRouter(precomputedDocuments: routerDocs)
        return rootSet.sorted()
    }

    private func startStreamUnlocked(roots: [String]) {
        guard !roots.isEmpty else { return }
        let callbackContext = CallbackContext(self)
        var context = FSEventStreamContext(version: 0,
            info: Unmanaged.passUnretained(callbackContext).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<CallbackContext>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<CallbackContext>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, context, eventCount, eventPaths, eventFlags, _ in
            guard let context, eventCount > 0 else { return }
            let callbackContext = Unmanaged<CallbackContext>.fromOpaque(context).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            let flags = Array(UnsafeBufferPointer(start: eventFlags, count: eventCount))
            callbackContext.owner?.changed(paths: paths, eventFlags: flags)
        }
        // Parent streams also see descendant build outputs. Only recovery events
        // require all owned documents; ordinary events are routed by path below.
        guard let createdStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.25,
            UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        ) else {
            NSLog("Could not create document watch; saves remain guarded")
            return
        }
        FSEventStreamSetDispatchQueue(createdStream, Self.observationQueue)
        let started = FSEventStreamStart(createdStream)
        if !started {
            NSLog("Document watch unavailable; saves remain guarded")
            FSEventStreamInvalidate(createdStream)
            FSEventStreamRelease(createdStream)
            return
        }

        let supersededStream: FSEventStreamRef?
        let shouldDiscardCreated: Bool
        lock.lock()
        if cancelled {
            supersededStream = nil
            shouldDiscardCreated = true
        } else {
            supersededStream = stream
            stream = createdStream
            streamRestartCountForTesting += 1
            shouldDiscardCreated = false
        }
        lock.unlock()

        Self.stopAndRelease(supersededStream)
        if shouldDiscardCreated {
            Self.stopAndRelease(createdStream)
        }
    }

    private func collectStatChangedLocked() -> [URL] {
        var changed: [URL] = []
        for url in urls {
            let key = url.standardizedFileURL.path
            let current = DocumentStatFingerprint.capture(for: url)
            if let previous = knownFingerprints[key] {
                if previous != current {
                    knownFingerprints[key] = current
                    changed.append(url)
                }
            } else {
                knownFingerprints[key] = current
                changed.append(url)
            }
        }
        return changed
    }

    private func changed(paths: [String], eventFlags: [FSEventStreamEventFlags]) {
        let affected: [URL]
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        affected = eventRouter.affectedDocuments(paths: paths, eventFlags: eventFlags)
        for url in affected {
            knownFingerprints[url.standardizedFileURL.path] = DocumentStatFingerprint.capture(for: url)
        }
        lock.unlock()
        if !affected.isEmpty { onChange(affected) }
    }

    private static func stopAndRelease(_ stream: FSEventStreamRef?) {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    func cancel() {
        let streamToStop: FSEventStreamRef?
        let observerToRemove: NSObjectProtocol?
        lock.lock()
        cancelled = true
        streamToStop = stream
        stream = nil
        observerToRemove = focusObserver
        focusObserver = nil
        knownFingerprints.removeAll()
        watchedRoots.removeAll()
        lock.unlock()
        // Never hold `lock` across FSEventStreamStop/Invalidate: an in-flight callback
        // on `observationQueue` acquires `lock` and would otherwise AB-BA deadlock.
        Self.stopAndRelease(streamToStop)
        if let observerToRemove {
            NotificationCenter.default.removeObserver(observerToRemove)
        }
    }

    deinit { cancel() }
}
