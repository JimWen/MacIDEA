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
        let generation: OwnedFSEventStreamBox.Generation
        init(_ owner: MacDocumentObservation, generation: OwnedFSEventStreamBox.Generation) {
            self.owner = owner
            self.generation = generation
        }
    }

    private let box = OwnedFSEventStreamBox(label: "app.macidea.document-observation")
    private let lifetime = OwnedFSEventStreamBox.Generation()
    private var generation = OwnedFSEventStreamBox.Generation()
    private var undelivered = Set<URL>()
    private var deliveryPending = false
    private var urls: [URL]
    private var eventRouter = MacDocumentEventRouter(precomputedDocuments: [])
    private var watchedRoots: [String] = []
    private let onChange: @Sendable ([URL]) -> Void
    private var knownFingerprints: [String: DocumentStatFingerprint?] = [:]
    private var streamRestartCountForTesting = 0

    init(urls: [URL], onChange: @escaping @Sendable ([URL]) -> Void) {
        self.urls = urls
        self.onChange = onChange
        box.queue.async { [weak self] in
            self?.applyDocumentListOnQueue(urls, forceStreamRestart: true, emitOnlyStatChanged: true)
        }
    }

    func refreshAfterActivation() {
        box.queue.async { [weak self] in
            guard let self else { return }
            self.applyDocumentListOnQueue(self.urls, forceStreamRestart: true, emitOnlyStatChanged: true)
        }
    }

    func update(urls nextURLs: [URL]) -> Bool {
        guard !lifetime.isCancelled else { return false }
        box.queue.async { [weak self] in
            self?.applyDocumentListOnQueue(nextURLs, forceStreamRestart: false, emitOnlyStatChanged: false)
        }
        return true
    }

    #if DEBUG
    /// Simulate a lost native stream while retaining the last observed fingerprints.
    func interruptStreamForTesting(_ completion: @escaping @Sendable () -> Void) {
        box.queue.async { [box] in
            box.stopAndRelease()
            completion()
        }
    }

    func waitForPendingUpdatesForTesting() {
        box.queue.sync {}
    }

    var debugStreamRestartCount: Int {
        box.queue.sync { streamRestartCountForTesting }
    }
    #endif

    private func applyDocumentListOnQueue(
        _ nextURLs: [URL],
        forceStreamRestart: Bool,
        emitOnlyStatChanged: Bool
    ) {
        guard !lifetime.isCancelled else { return }
        urls = nextURLs
        let nextStandardPaths = Set(nextURLs.map { $0.standardizedFileURL.path })
        knownFingerprints = knownFingerprints.filter { nextStandardPaths.contains($0.key) }

        undelivered = undelivered.filter { nextStandardPaths.contains($0.standardizedFileURL.path) }
        let nextRoots = rebuildRouterAndRoots(for: nextURLs, initializeFingerprints: true)
        if forceStreamRestart || nextRoots != watchedRoots || box.stream == nil {
            generation.cancel()
            generation = OwnedFSEventStreamBox.Generation()
            deliveryPending = false
            box.stopAndRelease()
            watchedRoots = nextRoots
            startStream(roots: nextRoots)
        }
        deliver(emitOnlyStatChanged ? collectStatChanged() : [])
    }

    private func deliver(_ urls: [URL]) {
        undelivered.formUnion(urls)
        guard !deliveryPending, !undelivered.isEmpty else { return }
        let batch = undelivered.sorted { $0.path < $1.path }
        let deliveryGeneration = generation
        deliveryPending = true
        // Keep the batch recoverable until the main queue has consumed it. Restarting
        // a stream must not discard the only notification for an observed fingerprint.
        undelivered.removeAll()
        DispatchQueue.main.async { [weak self, lifetime, onChange] in
            let current = !lifetime.isCancelled && !deliveryGeneration.isCancelled
            if current { onChange(batch) }
            self?.completeDelivery(batch, generation: deliveryGeneration, delivered: current)
        }
    }

    private func completeDelivery(_ batch: [URL], generation: OwnedFSEventStreamBox.Generation, delivered: Bool) {
        box.queue.async { [weak self] in
            guard let self, !self.lifetime.isCancelled else { return }
            if self.generation === generation { self.deliveryPending = false }
            self.deliver(delivered ? [] : batch.filter { self.urls.contains($0) })
        }
    }

    /// Recomputes symlink targets off the MainActor on every update/restart so retargeted
    /// symlinks never stay pinned to an obsolete physical path or parent directory.
    private func rebuildRouterAndRoots(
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

    private func startStream(roots: [String]) {
        guard !roots.isEmpty else { return }
        let callbackContext = CallbackContext(self, generation: generation)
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
            guard !callbackContext.generation.isCancelled else { return }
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
        if box.start(createdStream) {
            streamRestartCountForTesting += 1
        } else {
            NSLog("Document watch unavailable; saves remain guarded")
        }
    }

    private func collectStatChanged() -> [URL] {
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
        guard !lifetime.isCancelled else { return }
        let affected = eventRouter.affectedDocuments(paths: paths, eventFlags: eventFlags)
        for url in affected {
            knownFingerprints[url.standardizedFileURL.path] = DocumentStatFingerprint.capture(for: url)
        }
        deliver(affected)
    }

    func cancel() {
        lifetime.cancel()
        box.queue.async { [box] in box.stopAndRelease() }
    }

    func stopAndDrain() async {
        cancel()
        await box.drain()
    }

    deinit { cancel() }
}
