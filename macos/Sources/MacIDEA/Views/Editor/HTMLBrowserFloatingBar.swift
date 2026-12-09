import AppKit
import MacIDEACoreContracts
import SwiftUI

/// Caches pixel-exact browser icons keyed by `(bundleIdentifier, path, pointSize, scale)`.
/// Known browsers render from bundled flat vector SVGs (`BrowserIcons/*.svg`) at the exact
/// physical pixel dimensions of the current display scale; unknown browsers extract a
/// high-resolution `NSWorkspace` icon, trim outer squircle shadow padding (`alpha > 16`),
/// and downsample with `.high` interpolation directly into an exact `CGImage`.
@MainActor
enum WebBrowserIconCache {
    static let bundledIconNames: [String] = [
        "chrome",
        "safari",
        "edge",
        "firefox",
        "arc",
        "brave",
        "opera",
        "vivaldi"
    ]

    private struct CacheKey: Hashable {
        let bundleIdentifier: String
        let path: String
        let pointSize: Int
        let scale: Int
    }

    private static var imagesByKey: [CacheKey: CGImage] = [:]

    static func bundledIconName(forBundleIdentifier bundleIdentifier: String) -> String? {
        switch bundleIdentifier.lowercased() {
        case "com.google.chrome",
             "com.google.chrome.canary",
             "com.google.chrome.beta",
             "com.google.chrome.dev",
             "org.chromium.chromium":
            return "chrome"
        case "com.apple.safari",
             "com.apple.safaritechnologypreview":
            return "safari"
        case "com.microsoft.edgemac",
             "com.microsoft.edgemac.beta",
             "com.microsoft.edgemac.dev",
             "com.microsoft.edgemac.canary":
            return "edge"
        case "org.mozilla.firefox",
             "org.mozilla.firefoxdeveloperedition",
             "org.mozilla.nightly":
            return "firefox"
        case "company.thebrowser.browser":
            return "arc"
        case "com.brave.browser",
             "com.brave.browser.beta",
             "com.brave.browser.nightly":
            return "brave"
        case "com.operasoftware.opera",
             "com.operasoftware.operagx":
            return "opera"
        case "com.vivaldi.vivaldi":
            return "vivaldi"
        default:
            return nil
        }
    }

    static func iconCGImage(
        for browser: InstalledWebBrowser,
        pointSize: Int,
        scale: Int,
        resourceDirectoryURL: URL? = nil
    ) -> CGImage? {
        let clampedPointSize = max(1, pointSize)
        let clampedScale = max(1, scale)
        let canonicalPath = browser.applicationURL.standardizedFileURL.path
        let key = CacheKey(
            bundleIdentifier: browser.bundleIdentifier.lowercased(),
            path: canonicalPath,
            pointSize: clampedPointSize,
            scale: clampedScale
        )
        if resourceDirectoryURL == nil, let cached = imagesByKey[key] {
            return cached
        }

        if let iconName = bundledIconName(forBundleIdentifier: browser.bundleIdentifier),
           let svgURL = resolveBundledSVGURL(named: iconName, in: resourceDirectoryURL),
           let rasterized = rasterizeVectorSVG(
               at: svgURL,
               pointSize: clampedPointSize,
               scale: clampedScale
           ) {
            if resourceDirectoryURL == nil {
                imagesByKey[key] = rasterized
            }
            return rasterized
        }

        let workspaceIcon = NSWorkspace.shared.icon(forFile: canonicalPath)
        guard let sourceCGImage = extractHighResolutionCGImage(from: workspaceIcon),
              let trimmed = trimAndDownsample(
                  sourceCGImage,
                  pointSize: clampedPointSize,
                  scale: clampedScale
              ) else {
            return nil
        }
        if resourceDirectoryURL == nil {
            imagesByKey[key] = trimmed
        }
        return trimmed
    }

    static func rasterizeVectorSVG(
        at url: URL,
        pointSize: Int,
        scale: Int
    ) -> CGImage? {
        guard let image = NSImage(contentsOf: url) else {
            return nil
        }
        let clampedPointSize = max(1, pointSize)
        let clampedScale = max(1, scale)
        let pixelSize = clampedPointSize * clampedScale
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let context = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)
        context.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))

        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let targetRect = aspectFitRect(
            for: image.size,
            in: CGSize(width: pixelSize, height: pixelSize)
        )
        image.draw(
            in: targetRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: false,
            hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)]
        )
        return context.makeImage()
    }

    static func trimAndDownsample(
        _ sourceImage: CGImage,
        pointSize: Int,
        scale: Int
    ) -> CGImage? {
        let width = sourceImage.width
        let height = sourceImage.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        var croppedImage = sourceImage
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let alphaThreshold: UInt8 = 16

        let drawn: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let scanContext = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            scanContext.draw(sourceImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        if drawn {
            var minX = width
            var maxX = -1
            var minY = height
            var maxY = -1
            for y in 0..<height {
                let rowOffset = y * bytesPerRow
                for x in 0..<width {
                    if pixels[rowOffset + x * 4 + 3] > alphaThreshold {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            if maxX >= minX, maxY >= minY {
                let insetMinX = max(0, minX - 1)
                let insetMinY = max(0, minY - 1)
                let insetMaxX = min(width - 1, maxX + 1)
                let insetMaxY = min(height - 1, maxY + 1)
                let cropRect = CGRect(
                    x: insetMinX,
                    y: insetMinY,
                    width: insetMaxX - insetMinX + 1,
                    height: insetMaxY - insetMinY + 1
                )
                if let trimmed = sourceImage.cropping(to: cropRect) {
                    croppedImage = trimmed
                }
            }
        }

        let clampedPointSize = max(1, pointSize)
        let clampedScale = max(1, scale)
        let pixelSize = clampedPointSize * clampedScale
        guard let outContext = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }

        outContext.interpolationQuality = .high
        outContext.setShouldAntialias(true)
        outContext.setAllowsAntialiasing(true)
        outContext.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))

        let destRect = aspectFitRect(
            for: CGSize(width: croppedImage.width, height: croppedImage.height),
            in: CGSize(width: pixelSize, height: pixelSize)
        )
        outContext.draw(croppedImage, in: destRect)
        return outContext.makeImage()
    }

    private static func resolveBundledSVGURL(
        named name: String,
        in resourceDirectoryURL: URL?
    ) -> URL? {
        if let resourceDirectoryURL {
            let candidate = resourceDirectoryURL.appendingPathComponent("\(name).svg")
            return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
        }
        return Bundle.main.url(
            forResource: name,
            withExtension: "svg",
            subdirectory: "BrowserIcons"
        )
    }

    private static func extractHighResolutionCGImage(from icon: NSImage) -> CGImage? {
        let hints: [NSImageRep.HintKey: Any] = [
            .interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)
        ]
        var rect128 = NSRect(x: 0, y: 0, width: 128, height: 128)
        if let image = icon.cgImage(forProposedRect: &rect128, context: nil, hints: hints) {
            return image
        }
        var rect64 = NSRect(x: 0, y: 0, width: 64, height: 64)
        return icon.cgImage(forProposedRect: &rect64, context: nil, hints: hints)
    }

    private static func aspectFitRect(for sourceSize: CGSize, in canvasSize: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0 else {
            return CGRect(origin: .zero, size: canvasSize)
        }
        let scaleFactor = min(canvasSize.width / sourceSize.width, canvasSize.height / sourceSize.height)
        let fittedWidth = sourceSize.width * scaleFactor
        let fittedHeight = sourceSize.height * scaleFactor
        let originX = (canvasSize.width - fittedWidth) * 0.5
        let originY = (canvasSize.height - fittedHeight) * 0.5
        return CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
    }
}

/// Renders a crisp, display-scale-exact browser icon shared by `HTMLBrowserFloatingBar`
/// and `HTMLPreviewView`.
struct WebBrowserIconView: View {
    let browser: InstalledWebBrowser
    let pointSize: Int
    var resourceDirectoryURL: URL? = nil

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let resolvedScale = max(1, Int(displayScale.rounded()))
        Group {
            if let cgImage = WebBrowserIconCache.iconCGImage(
                for: browser,
                pointSize: pointSize,
                scale: resolvedScale,
                resourceDirectoryURL: resourceDirectoryURL
            ) {
                Image(decorative: cgImage, scale: CGFloat(resolvedScale))
                    .interpolation(.high)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: CGFloat(max(12, pointSize - 3)), weight: .medium))
                    .foregroundStyle(MacIDEATheme.primaryText)
            }
        }
        .frame(width: CGFloat(pointSize), height: CGFloat(pointSize))
        .accessibilityHidden(true)
    }
}

/// Coordinates pointer ownership between the floating bar container and its buttons so
/// `CodeTextView`'s `I-beam` never leaks into padding or gaps, moving across buttons stays
/// flicker-free, and exiting directly from a button or hiding the bar restores the prior cursor.
@MainActor
final class HTMLFloatingBarCursorCoordinator {
    enum CursorEvent: Equatable {
        case pushArrow
        case pushPointingHand
        case setArrow
        case setPointingHand
        case pop
    }

    private var hoveredButtonIDs: Set<String> = []
    private var isContainerHovered = false
    private(set) var isCursorPushed = false
    private let onCursorEvent: (CursorEvent) -> Void

    init(onCursorEvent: ((CursorEvent) -> Void)? = nil) {
        self.onCursorEvent = onCursorEvent ?? { event in
            switch event {
            case .pushArrow:
                NSCursor.arrow.push()
            case .pushPointingHand:
                NSCursor.pointingHand.push()
            case .setArrow:
                NSCursor.arrow.set()
            case .setPointingHand:
                NSCursor.pointingHand.set()
            case .pop:
                NSCursor.pop()
            }
        }
    }

    func containerHoverChanged(_ active: Bool) {
        isContainerHovered = active
        if active {
            applyCursor(pointingHand: !hoveredButtonIDs.isEmpty)
        } else {
            hoveredButtonIDs.removeAll()
            restoreCursorIfNeeded()
        }
    }

    func buttonHoverChanged(id: String, active: Bool) {
        if active {
            hoveredButtonIDs.insert(id)
            applyCursor(pointingHand: true)
        } else {
            hoveredButtonIDs.remove(id)
            if !hoveredButtonIDs.isEmpty {
                applyCursor(pointingHand: true)
            } else if isContainerHovered {
                applyCursor(pointingHand: false)
            } else {
                restoreCursorIfNeeded()
            }
        }
    }

    func reset() {
        isContainerHovered = false
        hoveredButtonIDs.removeAll()
        restoreCursorIfNeeded()
    }

    private func applyCursor(pointingHand: Bool) {
        if !isCursorPushed {
            isCursorPushed = true
            onCursorEvent(pointingHand ? .pushPointingHand : .pushArrow)
        } else {
            onCursorEvent(pointingHand ? .setPointingHand : .setArrow)
        }
    }

    private func restoreCursorIfNeeded() {
        guard isCursorPushed else { return }
        isCursorPushed = false
        onCursorEvent(.pop)
    }
}

/// GoLand / WebStorm-grade floating bar button style with integer geometry, clear hover
/// pill contrast, active accent framing, tactile press feedback, and isolated cursor ownership.
struct HTMLFloatingBarButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var isHighlighted: Bool = false
    var isBrandIcon: Bool = false
    var buttonSize: CGFloat = 26
    var cornerRadius: CGFloat = 5
    var activeColor: Color = MacIDEATheme.accent
    var idleForegroundColor: Color = MacIDEATheme.secondaryText
    var hoverForegroundColor: Color = MacIDEATheme.primaryText
    var activeForegroundColor: Color? = nil
    var cursorID: String = ""
    var cursorCoordinator: HTMLFloatingBarCursorCoordinator? = nil

    func makeBody(configuration: Configuration) -> some View {
        HTMLFloatingBarButtonBody(
            configuration: configuration,
            isActive: isActive,
            isHighlighted: isHighlighted,
            isBrandIcon: isBrandIcon,
            buttonSize: buttonSize,
            cornerRadius: cornerRadius,
            activeColor: activeColor,
            idleForegroundColor: idleForegroundColor,
            hoverForegroundColor: hoverForegroundColor,
            activeForegroundColor: activeForegroundColor,
            cursorID: cursorID,
            cursorCoordinator: cursorCoordinator
        )
    }
}

private struct HTMLFloatingBarButtonBody: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    let configuration: ButtonStyleConfiguration
    let isActive: Bool
    let isHighlighted: Bool
    let isBrandIcon: Bool
    let buttonSize: CGFloat
    let cornerRadius: CGFloat
    let activeColor: Color
    let idleForegroundColor: Color
    let hoverForegroundColor: Color
    let activeForegroundColor: Color?
    let cursorID: String
    let cursorCoordinator: HTMLFloatingBarCursorCoordinator?

    private var fillColor: Color {
        if configuration.isPressed {
            return colorScheme == .dark
                ? Color.white.opacity(0.22)
                : Color.black.opacity(0.14)
        }
        if isHighlighted {
            return activeColor.opacity(colorScheme == .dark ? 0.28 : 0.20)
        }
        if isActive {
            return activeColor.opacity(isHovered ? 0.26 : 0.20)
        }
        if isHovered {
            return colorScheme == .dark
                ? Color.white.opacity(0.14)
                : Color.black.opacity(0.08)
        }
        return Color.clear
    }

    private var foregroundColor: Color {
        if isHighlighted || isActive, let activeForegroundColor {
            return activeForegroundColor
        }
        return isHovered ? hoverForegroundColor : idleForegroundColor
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .foregroundStyle(foregroundColor)
            .scaleEffect(isBrandIcon && isHovered && !configuration.isPressed ? 1.06 : 1.0)
            .frame(width: buttonSize, height: buttonSize)
            .background(shape.fill(fillColor))
            .overlay {
                if isActive || isHighlighted {
                    shape
                        .strokeBorder(
                            activeColor.opacity(isHighlighted ? 0.70 : 0.55),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .contentShape(shape)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHighlighted)
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if !isHovered {
                        isHovered = true
                    }
                    if let cursorCoordinator {
                        cursorCoordinator.buttonHoverChanged(id: cursorID, active: true)
                    } else {
                        NSCursor.pointingHand.set()
                    }
                case .ended:
                    if isHovered {
                        isHovered = false
                    }
                    if let cursorCoordinator {
                        cursorCoordinator.buttonHoverChanged(id: cursorID, active: false)
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .onDisappear {
                if isHovered {
                    isHovered = false
                }
                cursorCoordinator?.buttonHoverChanged(id: cursorID, active: false)
            }
    }
}

/// GoLand / WebStorm-style floating browser popup anchored at the top-right corner
/// of HTML editors whenever the Web Support or HTML Support plugin is enabled.
/// Offers one-click launch into any installed macOS browser (via the local live
/// HTTP preview server), a Built-in Live Preview split toggle, and Copy Local URL.
struct HTMLBrowserFloatingBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var chrome: EditorChromeModel
    @Environment(\.colorScheme) private var colorScheme

    let document: EditorDocument
    let previewMode: DocumentPreviewMode
    @ObservedObject var inlineAIEditFeature: InlineAIEditFeatureModel
    let onToggleBuiltInPreview: () -> Void

    @State private var isBarHovered = false
    @State private var copiedURLFeedback = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var launchingBrowserID: String?
    @State private var launchPulseTask: Task<Void, Never>?
    @State private var cachedBrowsers: [InstalledWebBrowser] = []
    @State private var cursorCoordinator = HTMLFloatingBarCursorCoordinator()

    static func shouldShowBar(
        isFindBarVisible: Bool,
        isInlineAIEditPresented: Bool,
        isWebPreviewEnabled: Bool,
        showHTMLBrowserPopupInEditor: Bool,
        documentURL: URL
    ) -> Bool {
        !isFindBarVisible
            && !isInlineAIEditPresented
            && isWebPreviewEnabled
            && showHTMLBrowserPopupInEditor
            && WebLanguageScope.isHTMLPreviewable(documentURL)
    }

    static func browserTooltip(for browser: InstalledWebBrowser) -> String {
        if browser.isDefault {
            return L10n.format("Open in %@ (Default)", browser.displayName)
        }
        return L10n.format("Open in %@", browser.displayName)
    }

    private var isVisible: Bool {
        Self.shouldShowBar(
            isFindBarVisible: chrome.isFindBarVisible,
            isInlineAIEditPresented: inlineAIEditFeature.isPresented,
            isWebPreviewEnabled: model.isWebPreviewEnabled,
            showHTMLBrowserPopupInEditor: settings.showHTMLBrowserPopupInEditor,
            documentURL: document.url
        )
    }

    var body: some View {
        if isVisible {
            barContent
                .animation(.easeOut(duration: 0.15), value: isBarHovered)
                .onAppear {
                    refreshBrowsersIfNeeded()
                }
                .onChange(of: document.id) { _ in
                    resetTransientFeedback()
                }
                .onDisappear {
                    resetTransientFeedback()
                    isBarHovered = false
                    cursorCoordinator.reset()
                }
        }
    }

    private var barContent: some View {
        let pillShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 2) {
            if cachedBrowsers.isEmpty {
                browserFallbackButton
            } else {
                ForEach(cachedBrowsers.prefix(6)) { browser in
                    browserButton(browser)
                }
            }

            // Even 6pt slot width keeps all following icons aligned on `.0 pt` coordinates.
            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(width: 1, height: 14)
                .frame(width: 6, height: 14)
                .allowsHitTesting(false)

            builtInPreviewButton
            copyPreviewURLButton
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background {
            ZStack {
                pillShape.fill(.regularMaterial)
                pillShape.fill(
                    MacIDEATheme.popupBackground.opacity(
                        colorScheme == .dark
                            ? (isBarHovered ? 0.94 : 0.90)
                            : (isBarHovered ? 0.99 : 0.96)
                    )
                )
                if colorScheme == .dark {
                    pillShape.fill(Color.white.opacity(isBarHovered ? 0.08 : 0.05))
                }
            }
        }
        .clipShape(pillShape)
        .overlay {
            ZStack {
                pillShape.strokeBorder(
                    MacIDEATheme.panelBorder.opacity(isBarHovered ? 1.0 : 0.90),
                    lineWidth: 1
                )
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isBarHovered ? 0.12 : 0.07),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                        .padding(1)
                }
            }
            .allowsHitTesting(false)
        }
        .shadow(
            color: MacIDEATheme.popupShadow.opacity(isBarHovered ? 0.90 : 0.62),
            radius: isBarHovered ? 12 : 8,
            x: 0,
            y: isBarHovered ? 5 : 3
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.50 : 0.12),
            radius: 2,
            x: 0,
            y: 1
        )
        .contentShape(pillShape)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                if !isBarHovered {
                    isBarHovered = true
                }
                cursorCoordinator.containerHoverChanged(true)
            case .ended:
                if isBarHovered {
                    isBarHovered = false
                }
                cursorCoordinator.containerHoverChanged(false)
            }
        }
        .macideaContextMenu {
            [
                .action(
                    L10n.string("Auto-reload HTML preview on edit"),
                    systemImage: settings.htmlPreviewLiveReloadEnabled ? "checkmark" : nil
                ) {
                    settings.htmlPreviewLiveReloadEnabled.toggle()
                },
                .separator,
                .action(
                    L10n.string("Hide floating browser popup"),
                    systemImage: "eye.slash"
                ) {
                    settings.showHTMLBrowserPopupInEditor = false
                }
            ]
        }
    }

    private func browserButton(_ browser: InstalledWebBrowser) -> some View {
        let itemID = "browser:\(browser.bundleIdentifier)"
        let tooltip = Self.browserTooltip(for: browser)
        return Button {
            triggerBrowserLaunch(id: itemID, bundleIdentifier: browser.bundleIdentifier)
        } label: {
            WebBrowserIconView(browser: browser, pointSize: 16)
        }
        .buttonStyle(
            HTMLFloatingBarButtonStyle(
                isHighlighted: launchingBrowserID == itemID,
                isBrandIcon: true,
                buttonSize: 26,
                cornerRadius: 5,
                cursorID: itemID,
                cursorCoordinator: cursorCoordinator
            )
        )
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    private var browserFallbackButton: some View {
        let itemID = "browser:default"
        let tooltip = L10n.string("Open in Browser")
        return Button {
            triggerBrowserLaunch(id: itemID, bundleIdentifier: nil)
        } label: {
            Image(systemName: "globe")
                .font(.system(size: 13, weight: .medium))
        }
        .buttonStyle(
            HTMLFloatingBarButtonStyle(
                isHighlighted: launchingBrowserID == itemID,
                buttonSize: 26,
                cornerRadius: 5,
                activeForegroundColor: MacIDEATheme.accent,
                cursorID: itemID,
                cursorCoordinator: cursorCoordinator
            )
        )
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    private var builtInPreviewButton: some View {
        let itemID = "builtin-preview"
        let isPreviewOpen = previewMode != .editor
        let tooltip = L10n.string(
            isPreviewOpen ? "Hide Built-in HTML Preview" : "Open Built-in HTML Preview"
        )
        return Button {
            onToggleBuiltInPreview()
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 13, weight: .medium))
        }
        .buttonStyle(
            HTMLFloatingBarButtonStyle(
                isActive: isPreviewOpen,
                buttonSize: 26,
                cornerRadius: 5,
                activeForegroundColor: MacIDEATheme.accent,
                cursorID: itemID,
                cursorCoordinator: cursorCoordinator
            )
        )
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .accessibilityAddTraits(isPreviewOpen ? .isSelected : [])
    }

    private var copyPreviewURLButton: some View {
        let itemID = "copy-url"
        let tooltip = L10n.string("Copy Local Preview URL")
        return Button {
            triggerCopyPreviewURL()
        } label: {
            Image(systemName: copiedURLFeedback ? "checkmark" : "link")
                .font(.system(size: 13, weight: .medium))
        }
        .buttonStyle(
            HTMLFloatingBarButtonStyle(
                isHighlighted: copiedURLFeedback,
                buttonSize: 26,
                cornerRadius: 5,
                activeColor: Color.green,
                activeForegroundColor: Color.green,
                cursorID: itemID,
                cursorCoordinator: cursorCoordinator
            )
        )
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    private func triggerBrowserLaunch(id: String, bundleIdentifier: String?) {
        model.openDocumentInWebBrowser(document, bundleIdentifier: bundleIdentifier)
        launchPulseTask?.cancel()
        launchingBrowserID = id
        launchPulseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            if launchingBrowserID == id {
                launchingBrowserID = nil
            }
        }
    }

    private func triggerCopyPreviewURL() {
        model.copyWebPreviewURL(for: document)
        copyFeedbackTask?.cancel()
        copiedURLFeedback = true
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            copiedURLFeedback = false
        }
    }

    private func resetTransientFeedback() {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        copiedURLFeedback = false
        launchPulseTask?.cancel()
        launchPulseTask = nil
        launchingBrowserID = nil
    }

    private func refreshBrowsersIfNeeded() {
        if cachedBrowsers.isEmpty {
            cachedBrowsers = model.installedWebBrowsers
        }
    }
}
