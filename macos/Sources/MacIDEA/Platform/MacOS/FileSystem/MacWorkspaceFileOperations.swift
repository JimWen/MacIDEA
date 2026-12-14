import Foundation

struct MacWorkspaceFileOperations: WorkspaceFileOperations {
    private let encodingRuntime: EditorEncodingRuntime

    typealias MakeObservation = @Sendable ([URL], @escaping @Sendable ([URL]) -> Void) -> any DocumentFileObservation
    private let makeObservation: MakeObservation

    init(encodingRuntime: EditorEncodingRuntime = .shared,
         makeObservation: @escaping MakeObservation = { MacDocumentObservation(urls: $0, onChange: $1) }) {
        self.encodingRuntime = encodingRuntime
        self.makeObservation = makeObservation
    }
    func observeDocuments(at urls: [URL], onChange: @escaping @Sendable ([URL]) -> Void) -> any DocumentFileObservation {
        makeObservation(urls, onChange)
    }

    func readDocumentTextAsync(from url: URL) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            Self.documentQueue.async { continuation.resume(with: Result { try self.readDocumentText(from: url) }) }
        }
    }

    func writeDocumentTextAsync(_ text: String, to url: URL, expectedContent: String?) async throws -> DocumentWriteResult {
        try await withCheckedThrowingContinuation { continuation in
            Self.documentQueue.async { continuation.resume(with: Result { try self.writeDocumentText(text, to: url, expectedContent: expectedContent) }) }
        }
    }

    private static let documentQueue = DispatchQueue(label: "app.macidea.document-files", qos: .userInitiated)
    private static let documentWriteLock = NSLock()
    private static let maxDocumentBytes = 32 * 1024 * 1024

    private func readDocumentTextWithEncoding(from url: URL) throws -> (text: String, encoding: EditorFileEncoding)? {
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .linkCountKey]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              (values.linkCount ?? 1) == 1 else { throw CocoaError(.featureUnsupported) }
        guard (values.fileSize ?? 0) <= Self.maxDocumentBytes else { throw CocoaError(.fileReadTooLarge) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: Self.maxDocumentBytes + 1) ?? Data()
        guard bytes.count <= Self.maxDocumentBytes else { throw CocoaError(.fileReadTooLarge) }
        let fallbackEncoding = bytes.isEmpty
            ? encodingRuntime.effectiveNewFileEncoding
            : encodingRuntime.defaultEncoding
        guard let decoded = EditorFileEncoding.decode(
            bytes,
            fallback: fallbackEncoding
        ) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return decoded
    }

    func readDocumentText(from url: URL) throws -> String? {
        try readDocumentTextWithEncoding(from: url)?.text
    }

    func writeDocumentText(_ text: String, to url: URL, expectedContent: String?) throws -> DocumentWriteResult {
        try Self.documentWriteLock.withLock {
            let currentDecoded = try readDocumentTextWithEncoding(from: url)
            let current = currentDecoded?.text
            guard current.map({ Data($0.utf8) }) == expectedContent.map({ Data($0.utf8) }) else { return .conflict(current) }
            let targetEncoding = currentDecoded?.encoding ?? encodingRuntime.effectiveNewFileEncoding
            guard let data = EditorFileEncoding.encode(text, encoding: targetEncoding) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            guard data.count <= Self.maxDocumentBytes else { throw CocoaError(.fileWriteOutOfSpace) }
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".macidea-document-\(UUID().uuidString).tmp")
            defer {
                do { try FileManager.default.removeItem(at: temporary) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { }
                catch { NSLog("Could not clean document staging file: %@", error.localizedDescription) }
            }
            if current != nil {
                // Copy metadata before replacing content so permissions and extended attributes survive.
                try FileManager.default.copyItem(at: url, to: temporary)
                try data.write(to: temporary)
            } else { try data.write(to: temporary, options: .withoutOverwriting) }
            let latest = try readDocumentText(from: url)
            guard latest.map({ Data($0.utf8) }) == expectedContent.map({ Data($0.utf8) }) else { return .conflict(latest) }
            if expectedContent == nil {
                // A hard link fails if another writer created the destination after our check.
                try FileManager.default.linkItem(at: temporary, to: url)
            } else {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            }
            return .saved
        }
    }

    func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func isDirectory(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    func createFile(at url: URL) throws {
        let initialBytes: Data
        switch encodingRuntime.effectiveNewFileEncoding {
        case .utf8BOM:
            initialBytes = Data(EditorFileEncoding.utf8BOMBytes)
        case .utf16:
            initialBytes = Data(EditorFileEncoding.utf16LEBOMBytes)
        case .utf8, .isoLatin1, .gb18030:
            initialBytes = Data()
        }
        try initialBytes.write(to: url, options: .withoutOverwriting)
    }

    func createDirectory(at url: URL, withIntermediateDirectories: Bool) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: withIntermediateDirectories
        )
    }

    func copyItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
    }

    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }

    func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    func trashItem(at url: URL) throws {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
    }

    func writeText(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func readText(from url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }
}

/// Native file port for the shared edit transaction. It validates the captured
/// bytes and file identity again immediately before each atomic replacement.
struct MacWorkspaceTextEditFileOperations: WorkspaceTextEditFileOperations {
    func capture(_ paths: [String], at workspaceURL: URL) async throws -> [WorkspaceTextEditSnapshot] {
        try paths.sorted().map { path in
            let url = try targetURL(path, in: workspaceURL)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileResourceIdentifierKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
            let text = try String(contentsOf: url, encoding: .utf8)
            return WorkspaceTextEditSnapshot(path: path, text: text, identity: identity(values))
        }
    }

    func replace(_ edit: WorkspaceTextEdit, expected snapshot: WorkspaceTextEditSnapshot, at workspaceURL: URL) async throws -> WorkspaceTextEditSnapshot {
        let url = try targetURL(edit.path, in: workspaceURL)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileResourceIdentifierKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true,
              identity(values) == snapshot.identity,
              snapshot.text.utf8.elementsEqual(edit.sourceText.utf8),
              String(data: try Data(contentsOf: url), encoding: .utf8)?.utf8.elementsEqual(edit.sourceText.utf8) == true else {
            throw NSError(domain: "WorkspaceTextEdit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Workspace file changed before commit"])
        }
        let temporaryURL = url.deletingLastPathComponent().appendingPathComponent(".macidea-edit-\(UUID().uuidString)")
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        try Data(edit.replacementText.utf8).write(to: temporaryURL, options: .withoutOverwriting)
        do {
            if let permissions = attributes?[.posixPermissions] as? NSNumber {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporaryURL.path)
            }
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporaryURL)
            let installed = try url.resourceValues(forKeys: [.fileResourceIdentifierKey, .fileSizeKey, .contentModificationDateKey])
            return WorkspaceTextEditSnapshot(path: edit.path, text: edit.replacementText, identity: identity(installed))
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    func restore(_ snapshot: WorkspaceTextEditSnapshot, expected writtenSnapshot: WorkspaceTextEditSnapshot,
                 at workspaceURL: URL) async throws {
        // Atomic replacement changes the file identity. Compensation validates
        // the identity we installed, never the pre-transaction identity.
        _ = try await replace(
            WorkspaceTextEdit(path: snapshot.path, sourceText: writtenSnapshot.text,
                              replacementText: snapshot.text, sourceIdentity: writtenSnapshot.identity),
            expected: writtenSnapshot, at: workspaceURL
        )
    }

    private func targetURL(_ path: String, in workspaceURL: URL) throws -> URL {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let url = workspaceURL.appendingPathComponent(path).standardizedFileURL
        guard url.path == workspaceURL.standardizedFileURL.path || url.path.hasPrefix(workspaceURL.standardizedFileURL.path + "/") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        var cursor = workspaceURL.standardizedFileURL
        for component in path.split(separator: "/") {
            cursor.appendPathComponent(String(component))
            if try cursor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw NSError(domain: "WorkspaceTextEdit", code: 4, userInfo: [NSLocalizedDescriptionKey: "Symbolic link targets are not supported"])
            }
        }
        return url
    }

    private func identity(_ values: URLResourceValues) -> String {
        "\(String(describing: values.fileResourceIdentifier)):\(values.fileSize ?? -1):\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)"
    }
}
