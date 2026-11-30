import Combine
import Foundation

/// Latest editor diagnostics for the open workspace. Language-server publish
/// storms stay on this object so the workbench tree does not rebuild.
@MainActor
final class EditorDiagnosticsStore: ObservableObject {
    @Published private(set) var diagnosticsByURL: [URL: [EditorDiagnostic]] = [:]

    func replace(_ diagnostics: [URL: [EditorDiagnostic]]) {
        guard diagnosticsByURL != diagnostics else { return }
        diagnosticsByURL = diagnostics
    }

    func replaceDiagnostics(for url: URL, diagnostics: [EditorDiagnostic]) {
        let normalized = url.standardizedFileURL
        var next = diagnosticsByURL
        if diagnostics.isEmpty {
            guard next[normalized] != nil else { return }
            next.removeValue(forKey: normalized)
        } else {
            guard next[normalized] != diagnostics else { return }
            next[normalized] = diagnostics
        }
        diagnosticsByURL = next
    }

    func reset() {
        replace([:])
    }

    func diagnostics(for url: URL) -> [EditorDiagnostic] {
        diagnosticsByURL[url.standardizedFileURL] ?? []
    }
}
