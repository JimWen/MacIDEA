import AppKit

extension MacPerfBenchDriver {
    private enum Operation: Int, CaseIterable {
        case warm, regular, fastNative, virtualized, preview, project
    }

    func latency() async throws -> [String: Any] {
        for _ in config.projects { try await openNextProject() }
        let (warmModel, warmWindow) = try workspace(0)
        let (model, window) = try workspace(1)
        try await focus(0)
        for url in [config.warmGo, config.warmMarkdown] { try await open(url, in: warmModel, window: warmWindow) }
        var samples: [String: [Double]] = [:]
        var worstBlock = 0.0
        var mermaidChanges = 0
        var patchChanges = 0
        var widthSupported = false
        for round in 0..<(config.warmup + config.iterations) {
            func record(_ name: String, _ value: Double) {
                if round >= config.warmup { samples[name, default: []].append(value) }
            }
            // Rotate the starting operation each round so a single predecessor never dominates setup.
            for offset in Operation.allCases.indices {
                let operation = Operation.allCases[(round + offset) % Operation.allCases.count]
                switch operation {
                case .warm:
                    try await focus(0)
                    let url = warmModel.activeDocument?.url == config.warmGo ? config.warmMarkdown : config.warmGo
                    guard let doc = warmModel.openDocuments.first(where: { $0.url == url }) else {
                        throw Failure("Warm document was evicted")
                    }
                    record("warm_tab_switch", try await measure("warm_tab_switch") {
                        warmModel.selectEditorDocument(doc)
                        try await waitForEditor(url, in: warmModel, window: warmWindow)
                    })
                case .regular, .fastNative, .virtualized:
                    try await focus(1)
                    let url: URL
                    let name: String
                    switch operation {
                    case .regular: (url, name) = (config.regular[round % config.regular.count], "cold_open_regular")
                    case .fastNative: (url, name) = (config.fastNative, "cold_open_fast_native")
                    default: (url, name) = (config.virtualized, "cold_open_virtualized")
                    }
                    record(name, try await coldOpen(url, name: name, model: model, window: window))
                case .preview:
                    try await focus(1)
                    try await open(config.richMarkdown, in: model, window: window)
                    let start = ContinuousClock.now
                    var splitTime = 0.0
                    let split = try await measure("markdown_split") {
                        try await switchMode(.split, model: model, window: window) {
                            let duration = start.duration(to: .now).components
                            splitTime = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
                        }
                    }
                    record("h1_markdown_split_rebuild_ms", splitTime)
                    let preview = try await measure("markdown_preview") {
                        try await switchMode(.preview, model: model, window: window)
                    }
                    let view = try await readyPreview(window)
                    widthSupported = try await widthCapability(view)
                    if widthSupported {
                        for narrow in [true, false] {
                            let (ms, mermaid, patches) = try await widthTransition(narrow: narrow, in: view)
                            record("markdown_width_mode_switch", ms)
                            if round >= config.warmup {
                                mermaidChanges += abs(mermaid)
                                patchChanges += abs(patches)
                            }
                        }
                    }
                    let editor = try await measure("markdown_editor") {
                        try await switchMode(.editor, model: model, window: window)
                    }
                    // One observation per round, balanced across all three actual transitions.
                    record("markdown_preview_mode_switch", [split, preview, editor][round % 3])
                case .project:
                    try await focus(0)
                    let heartbeat = MainThreadHeartbeat()
                    heartbeat.start()
                    let marker = config.burstDirectory.appendingPathComponent("event-\(round)-31.txt")
                    let directory = config.burstDirectory
                    do {
                        try await Self.writeWatcherBurst(in: directory, round: round)
                        record("multi_project_switch", try await measure("multi_project_switch") { try await focus(1) })
                        // Keep probing through FSEvents delivery and the resulting workspace refresh.
                        try await wait("watcher refresh for \(marker.lastPathComponent)", interval: .milliseconds(20)) {
                            !model.isRefreshingWorkspace && model.projectFiles.contains(marker)
                        }
                    } catch {
                        _ = await heartbeat.finish()
                        throw error
                    }
                    let block = await heartbeat.finish()
                    if round >= config.warmup { worstBlock = max(worstBlock, block) }
                }
            }
        }
        return ["samples": samples, "maxMainThreadBlockMs": worstBlock, "fastNativeUndoVerified": true,
                "virtualizedFirstPageLines": 60, "widthSupported": widthSupported,
                "mermaidRenderCountDelta": mermaidChanges, "domPatchCountDelta": patchChanges]
    }

    private nonisolated static func writeWatcherBurst(in directory: URL, round: Int) async throws {
        for n in 0..<32 {
            try Data("benchmark\n".utf8).write(to: directory.appendingPathComponent("event-\(round)-\(n).txt"))
        }
    }

    private func coldOpen(_ url: URL, name: String, model: AppModel, window: NSWindow) async throws -> Double {
        guard !model.openDocuments.contains(where: { $0.url == url }) else { throw Failure("Cold tab already open") }
        let duration = try await measure(name) {
            model.openFile(url)
            if url == config.virtualized {
                try await wait("first virtualized page") {
                    guard let doc = model.activeDocument, doc.url == url,
                          let handle = doc.documentTier.virtualHandle else { return false }
                    return self.visibleView(VirtualizedDocumentNSView.self, in: window.contentView) {
                        $0.hasFirstPage(handle: handle, minimumLines: 60)
                    } != nil
                }
                commitFrame(window)
            } else {
                try await waitForEditor(url, in: model, window: window, highlighted: url != config.fastNative)
            }
        }
        guard let document = model.activeDocument, document.url == url else { throw Failure("Lost cold document") }
        if url == config.fastNative {
            guard case .fastNative = document.documentTier, let view = editor(window, document: document)
            else { throw Failure("Missing editable fast-native buffer") }
            let original = view.string
            view.insertText("x", replacementRange: NSRange(location: 0, length: 0))
            guard view.string == "x" + original else { throw Failure("Fast-native insert failed") }
            view.breakUndoCoalescing()
            view.doCommand(by: NSSelectorFromString("undo:"))
            try await wait("fast-native Undo restoring the buffer") { view.string == original && !document.isDirty }
        }
        model.requestCloseDocument(document)
        try await wait("closed cold document") { !model.openDocuments.contains(where: { $0.id == document.id }) }
        return duration
    }
}
