import CoreServices
import Foundation

final class MacDirectoryWatcher: DirectoryChangeSource, @unchecked Sendable {
    private final class CallbackContext {
        weak var watcher: MacDirectoryWatcher?

        let generation: OwnedFSEventStreamBox.Generation

        init(watcher: MacDirectoryWatcher, generation: OwnedFSEventStreamBox.Generation) {
            self.generation = generation
            self.watcher = watcher
        }
    }

    private let configuration: DirectoryWatchConfiguration
    private let visibilityRules: FileVisibilityRules
    private let box = OwnedFSEventStreamBox(label: "app.macidea.file-events")
    private let lock = NSLock()
    private var currentGeneration: OwnedFSEventStreamBox.Generation?
    private let onChange: @Sendable (DirectoryChangeBatch) -> Void

    init(
        configuration: DirectoryWatchConfiguration,
        visibilityRules: FileVisibilityRules = .default,
        onChange: @escaping @Sendable (DirectoryChangeBatch) -> Void
    ) {
        self.configuration = configuration
        self.visibilityRules = visibilityRules
        self.onChange = onChange
    }

    func start() {
        // Registration runs on the stream queue. Cover changes made after start()
        // returns but before FSEventStreamStart has installed the new subscription.
        let cursor = FSEventsGetCurrentEventId()
        lock.withLock {
            currentGeneration?.cancel()
            let generation = OwnedFSEventStreamBox.Generation()
            currentGeneration = generation
            box.queue.async { [weak self, box] in
                box.stopAndRelease()
                guard !generation.isCancelled else { return }
                self?.startStream(generation: generation, since: cursor)
            }
        }
    }

    private func startStream(generation: OwnedFSEventStreamBox.Generation, since cursor: FSEventStreamEventId) {
        let callbackContext = CallbackContext(watcher: self, generation: generation)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(callbackContext).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<CallbackContext>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<CallbackContext>.fromOpaque(info).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, eventCount, eventPaths, eventFlags, _ in
            guard let info, eventCount > 0 else { return }
            let callbackContext = Unmanaged<CallbackContext>.fromOpaque(info).takeUnretainedValue()
            guard let watcher = callbackContext.watcher else { return }
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            let count = min(Int(eventCount), paths.count)
            guard count > 0 else { return }
            let flags = Array(UnsafeBufferPointer(start: eventFlags, count: count))
            let batch = watcher.classify(
                paths: Array(paths.prefix(count)),
                eventFlags: flags
            )
            guard !batch.isEmpty else { return }
            callbackContext.generation.deliver { [onChange = watcher.onChange] in onChange(batch) }
        }

        let flags = UInt32(
            kFSEventStreamCreateFlagUseCFTypes |
                kFSEventStreamCreateFlagFileEvents |
                kFSEventStreamCreateFlagWatchRoot
        )
        let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            configuration.physicalRoots.map(\.path) as CFArray,
            cursor == 0 ? FSEventStreamEventId(kFSEventStreamEventIdSinceNow) : cursor,
            0.25,
            flags
        )
        guard let stream else { return }
        box.start(stream)
    }

    func stop() {
        lock.withLock {
            currentGeneration?.cancel()
            currentGeneration = nil
            box.queue.async { [box] in box.stopAndRelease() }
        }
    }

    func stopAndDrain() async {
        stop()
        await box.drain()
    }

    func classify(
        paths: [String],
        eventFlags: [FSEventStreamEventFlags]
    ) -> DirectoryChangeBatch {
        var batch = DirectoryChangeBatch()
        let recoveryMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs |
                kFSEventStreamEventFlagEventIdsWrapped
        )
        let rootsChangedMask = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
        let rootMutationMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemRemoved |
                kFSEventStreamEventFlagItemRenamed
        )


        for flags in eventFlags {
            if flags & recoveryMask != 0 {
                batch.requiresFullRescan = true
                batch.gitStateMayHaveChanged = true
            }
            if flags & rootsChangedMask != 0 {
                batch.requiresFullRescan = true
                batch.watchRootsChanged = true
                batch.gitStateMayHaveChanged = true
            }
        }
        for (path, flags) in zip(paths, eventFlags) {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if flags & rootMutationMask != 0, configuration.isLogicalRoot(url) {
                batch.requiresFullRescan = true
                batch.watchRootsChanged = true
                batch.gitStateMayHaveChanged = true
            }
        }


        guard !batch.requiresFullRescan else { return batch }

        var workspacePaths = Set<String>()
        for (path, flags) in zip(paths, eventFlags) {
            guard flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) == 0 else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if configuration.isGitContextPointer(url) {
                batch.gitStateMayHaveChanged = true
                batch.watchRootsChanged = true
                continue
            }
            if configuration.containsGitMetadataPath(url) {
                batch.gitStateMayHaveChanged = true
                continue
            }
            if configuration.containsRepositoryPath(url) {
                batch.gitStateMayHaveChanged = true
            }
            if configuration.containsWorkspacePath(url),
               !visibilityRules.isHiddenPath(url, relativeTo: configuration.workspaceRoot) {
                workspacePaths.insert(url.path)
            }
        }
        batch.workspacePaths = workspacePaths.sorted()
        return batch
    }

    deinit {
        stop()
    }
}
