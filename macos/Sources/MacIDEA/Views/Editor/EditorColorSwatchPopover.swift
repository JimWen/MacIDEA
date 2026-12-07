import AppKit

/// Compact macOS popover color picker anchored to a gutter color swatch.
/// Rewrites the live color literal in `CodeTextView` while preserving its
/// original CSS/HTML/JS/TS format (`#rrggbb`, `rgb()`, `rgba()`, `hsl()`, `hsla()`).
@MainActor
final class EditorColorSwatchPickerController: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private weak var targetTextView: CodeTextView?
    private var activeRange: NSRange = NSRange(location: NSNotFound, length: 0)
    private var activeFormat: ColorLiteralFormat = .hex6
    private var lastAppliedLiteral: String = ""
    private weak var readoutLabel: NSTextField?
    private weak var colorWell: NSColorWell?

    func present(
        swatch: EditorColorSwatch,
        relativeTo rect: NSRect,
        of positioningView: NSView,
        textView: CodeTextView
    ) {
        dismiss()
        guard textView.isEditable else { return }
        let nsString = textView.string as NSString
        guard swatch.utf16Range.location != NSNotFound,
              NSMaxRange(swatch.utf16Range) <= nsString.length,
              nsString.substring(with: swatch.utf16Range) == swatch.rawText else {
            return
        }

        targetTextView = textView
        activeRange = swatch.utf16Range
        activeFormat = swatch.format
        lastAppliedLiteral = swatch.rawText

        let initialColor = NSColor(
            srgbRed: CGFloat(swatch.red),
            green: CGFloat(swatch.green),
            blue: CGFloat(swatch.blue),
            alpha: CGFloat(swatch.alpha)
        )

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 236, height: 156))

        let titleLabel = NSTextField(labelWithString: swatch.rawText)
        titleLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 12, y: 126, width: 150, height: 18)
        container.addSubview(titleLabel)
        readoutLabel = titleLabel

        let well = NSColorWell(frame: NSRect(x: 170, y: 122, width: 54, height: 24))
        well.color = initialColor
        well.target = self
        well.action = #selector(colorWellChanged(_:))
        container.addSubview(well)
        colorWell = well

        let presets: [String] = [
            "#ef4444", "#f97316", "#f59e0b", "#eab308", "#22c55e", "#10b981", "#06b6d4", "#3b82f6",
            "#6366f1", "#8b5cf6", "#ec4899", "#f43f5e", "#ffffff", "#d4d4d8", "#71717a", "#18181b"
        ]
        let swatchSize: CGFloat = 22
        let spacing: CGFloat = 5
        for (index, hex) in presets.enumerated() {
            let row = index / 8
            let col = index % 8
            let x = 12 + CGFloat(col) * (swatchSize + spacing)
            let y = 84 - CGFloat(row) * (swatchSize + spacing)
            let button = ColorPresetSwatchButton(hex: hex, frame: NSRect(x: x, y: y, width: swatchSize, height: swatchSize))
            button.target = self
            button.action = #selector(presetSwatchClicked(_:))
            container.addSubview(button)
        }

        let hintLabel = NSTextField(labelWithString: NSLocalizedString("Click the color well for full picker & eyedropper", comment: ""))
        hintLabel.font = NSFont.systemFont(ofSize: 10)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.frame = NSRect(x: 12, y: 12, width: 212, height: 16)
        container.addSubview(hintLabel)

        let controller = NSViewController()
        controller.view = container

        let pop = NSPopover()
        pop.contentViewController = controller
        pop.contentSize = container.frame.size
        pop.behavior = .transient
        pop.delegate = self
        pop.show(relativeTo: rect, of: positioningView, preferredEdge: .maxX)
        popover = pop
    }

    func dismiss() {
        if let well = colorWell, well.isActive {
            well.deactivate()
        }
        popover?.performClose(nil)
        popover = nil
        targetTextView = nil
        activeRange = NSRange(location: NSNotFound, length: 0)
        lastAppliedLiteral = ""
    }

    func popoverDidClose(_ notification: Notification) {
        if let well = colorWell, well.isActive {
            well.deactivate()
        }
        popover = nil
        targetTextView = nil
        activeRange = NSRange(location: NSNotFound, length: 0)
        lastAppliedLiteral = ""
    }

    @objc private func colorWellChanged(_ sender: NSColorWell) {
        applyNSColor(sender.color)
    }

    @objc private func presetSwatchClicked(_ sender: ColorPresetSwatchButton) {
        guard let parsed = EditorColorSwatchDiscovery.parseColorLiteral(sender.hex) else { return }
        let color = NSColor(
            srgbRed: CGFloat(parsed.red),
            green: CGFloat(parsed.green),
            blue: CGFloat(parsed.blue),
            alpha: CGFloat(parsed.alpha)
        )
        colorWell?.color = color
        applyNSColor(color)
    }

    private func applyNSColor(_ color: NSColor) {
        guard let textView = targetTextView,
              textView.isEditable,
              activeRange.location != NSNotFound,
              let srgb = color.usingColorSpace(.sRGB) else {
            return
        }
        let nsString = textView.string as NSString
        guard NSMaxRange(activeRange) <= nsString.length,
              nsString.substring(with: activeRange) == lastAppliedLiteral else {
            // Buffer was edited elsewhere; abort safely instead of corrupting text.
            dismiss()
            return
        }

        let formatted = EditorColorSwatchDiscovery.formatColor(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent),
            alpha: Double(srgb.alphaComponent),
            preserving: activeFormat
        )
        guard formatted != lastAppliedLiteral else { return }

        textView.replaceLiteralAtomically(in: activeRange, with: formatted)
        activeRange = NSRange(location: activeRange.location, length: (formatted as NSString).length)
        lastAppliedLiteral = formatted
        readoutLabel?.stringValue = formatted
    }
}

private final class ColorPresetSwatchButton: NSButton {
    let hex: String
    private let swatchColor: NSColor

    init(hex: String, frame: NSRect) {
        self.hex = hex
        if let parsed = EditorColorSwatchDiscovery.parseColorLiteral(hex) {
            self.swatchColor = NSColor(
                srgbRed: CGFloat(parsed.red),
                green: CGFloat(parsed.green),
                blue: CGFloat(parsed.blue),
                alpha: CGFloat(parsed.alpha)
            )
        } else {
            self.swatchColor = .clear
        }
        super.init(frame: frame)
        isBordered = false
        title = ""
        toolTip = hex
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: inset, xRadius: 4, yRadius: 4)
        swatchColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
