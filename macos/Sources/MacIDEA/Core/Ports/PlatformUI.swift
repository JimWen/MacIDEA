import Foundation

/// A web browser application installed on the host machine.
struct InstalledWebBrowser: Identifiable, Equatable, Hashable, Sendable {
    let bundleIdentifier: String
    let displayName: String
    let applicationURL: URL
    let isDefault: Bool

    var id: String { bundleIdentifier }
}

enum FocusHandoffTarget: Equatable, Sendable {
    case terminal
    case searchEverywhere
    case recentFiles
    case quickSwitchScheme
    case fileStructure
}

/// Small platform-facing UI capabilities used by application orchestration.
/// Implementations may use AppKit, Qt, or another native UI toolkit.
@MainActor
protocol PlatformUI: AnyObject {
    func activateApplication()
    func beginFocusHandoff(to target: FocusHandoffTarget)
    func cancelFocusHandoff(for target: FocusHandoffTarget)
    func chooseDirectory(title: String, prompt: String) -> URL?
    func chooseFile(title: String, prompt: String) -> URL?
    func revealInFileBrowser(_ url: URL)
    func open(_ url: URL)
    /// Opens a URL in the system default web browser, regardless of its file association.
    func openInBrowser(_ url: URL)
    /// Returns installed web browsers discovered on the host machine (default browser marked).
    func installedWebBrowsers() -> [InstalledWebBrowser]
    /// Opens a URL in a specific installed browser by bundle identifier, falling back to default browser.
    func openInBrowser(_ url: URL, bundleIdentifier: String?)
    func copyToClipboard(_ value: String)
    func readClipboardString() -> String?
    func markdownImageFromClipboard() -> MarkdownImageSource?
    func presentCommandFailure(_ message: String)
}

extension PlatformUI {
    func activateApplication() {}
    func beginFocusHandoff(to target: FocusHandoffTarget) {}
    func cancelFocusHandoff(for target: FocusHandoffTarget) {}
    func installedWebBrowsers() -> [InstalledWebBrowser] { [] }
    func openInBrowser(_ url: URL, bundleIdentifier: String?) { openInBrowser(url) }
    func readClipboardString() -> String? { nil }
    func startAccessingProject(_ url: URL) -> Bool { false }
    func stopAccessingProject(_ url: URL) {}
}

protocol ShortcutDetector: AnyObject {
    func start()
    func stop()
    func update(registrations: [KeyboardShortcutRegistration])
    func setSuspended(_ suspended: Bool)
    func setCommandEligibility(
        _ permits: @escaping @MainActor (String) -> Bool,
        generation: @escaping @MainActor () -> Int
    )
}

extension ShortcutDetector {
    func setCommandEligibility(
        _ permits: @escaping @MainActor (String) -> Bool,
        generation: @escaping @MainActor () -> Int
    ) {}
}

@MainActor
protocol ShortcutDetectorFactory {
    func make(onCommand: @escaping @MainActor (String) -> Void) -> any ShortcutDetector
}
