import AppKit

/// 选区下方的主工具栏：标注工具 | 撤销 | 取消 / 完成
final class ToolbarView: NSView {
    var onSelectTool: ((Tool) -> Void)?
    var onUndo: (() -> Void)?
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?

    var selectedTool: Tool? { didSet { updateSelection() } }
    var canUndo = false { didSet { undoButton.isEnabled = canUndo } }

    private var toolButtons: [(Tool, ToolbarButton)] = []
    private let undoButton = ToolbarButton(symbol: "arrow.uturn.backward", tip: "撤销 (⌘Z)")

    private static let buttonSize = CGSize(width: 32, height: 28)
    private static let padding: CGFloat = 4
    private static let separatorGap: CGFloat = 9

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.97, alpha: 1).cgColor
        layer?.cornerRadius = 6
        layer?.borderColor = NSColor(white: 0, alpha: 0.15).cgColor
        layer?.borderWidth = 0.5

        var x = Self.padding
        func place(_ b: NSButton) {
            b.frame = CGRect(origin: CGPoint(x: x, y: 4), size: Self.buttonSize)
            addSubview(b)
            x += Self.buttonSize.width
        }
        func separator() {
            let line = NSView(frame: CGRect(x: x + Self.separatorGap / 2 - 0.5, y: 9, width: 1, height: 18))
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor(white: 0, alpha: 0.12).cgColor
            addSubview(line)
            x += Self.separatorGap
        }

        for tool in Tool.allCases {
            let b = ToolbarButton(symbol: tool.symbol, tip: tool.tip)
            b.target = self
            b.action = #selector(toolClicked(_:))
            place(b)
            toolButtons.append((tool, b))
        }
        separator()
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        undoButton.isEnabled = false
        place(undoButton)
        separator()
        let cancel = ToolbarButton(symbol: "xmark", tip: "取消 (Esc)", tint: .systemRed)
        cancel.target = self
        cancel.action = #selector(cancelClicked)
        place(cancel)
        let confirm = ToolbarButton(symbol: "checkmark", tip: "完成并复制 (↩)", tint: OverlayView.accent)
        confirm.target = self
        confirm.action = #selector(confirmClicked)
        place(confirm)

        setFrameSize(CGSize(width: x + Self.padding, height: 36))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func updateSelection() {
        for (tool, b) in toolButtons { b.isHighlightedTool = tool == selectedTool }
    }

    @objc private func toolClicked(_ sender: ToolbarButton) {
        guard let tool = toolButtons.first(where: { $0.1 === sender })?.0 else { return }
        onSelectTool?(tool)
    }

    @objc private func undoClicked() { onUndo?() }
    @objc private func cancelClicked() { onCancel?() }
    @objc private func confirmClicked() { onConfirm?() }
}

final class ToolbarButton: NSButton {
    private static let normalTint = NSColor(white: 0.22, alpha: 1)
    private var baseTint: NSColor = ToolbarButton.normalTint

    var isHighlightedTool = false {
        didSet {
            layer?.backgroundColor = isHighlightedTool ? OverlayView.accent.withAlphaComponent(0.16).cgColor : nil
            contentTintColor = isHighlightedTool ? OverlayView.accent : baseTint
        }
    }

    convenience init(symbol: String, tip: String, tint: NSColor? = nil) {
        self.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config)
        imagePosition = .imageOnly
        isBordered = false
        baseTint = tint ?? ToolbarButton.normalTint
        contentTintColor = baseTint
        toolTip = tip
        wantsLayer = true
        layer?.cornerRadius = 5
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 工具选项面板：三档粗细 + 颜色
final class ToolOptionsView: NSView {
    var onSize: ((ToolSize) -> Void)?
    var onColor: ((NSColor) -> Void)?

    var size: ToolSize = .medium { didSet { needsDisplay = true } }
    var color: NSColor = Palette.colors[0] { didSet { needsDisplay = true } }
    var showsColors = true { didSet { relayout() } }

    private static let height: CGFloat = 34
    private static let padding: CGFloat = 8
    private static let sizeSlot: CGFloat = 26
    private static let colorSlot: CGFloat = 24
    private static let gap: CGFloat = 10

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.97, alpha: 1).cgColor
        layer?.cornerRadius = 6
        layer?.borderColor = NSColor(white: 0, alpha: 0.15).cgColor
        layer?.borderWidth = 0.5
        relayout()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func relayout() {
        var w = Self.padding * 2 + Self.sizeSlot * CGFloat(ToolSize.allCases.count)
        if showsColors { w += Self.gap + Self.colorSlot * CGFloat(Palette.colors.count) }
        setFrameSize(CGSize(width: w, height: Self.height))
        needsDisplay = true
    }

    private func sizeRect(_ s: ToolSize) -> CGRect {
        CGRect(x: Self.padding + CGFloat(s.rawValue) * Self.sizeSlot, y: 0, width: Self.sizeSlot, height: Self.height)
    }

    private func colorRect(_ i: Int) -> CGRect {
        let x0 = Self.padding + Self.sizeSlot * CGFloat(ToolSize.allCases.count) + Self.gap
        return CGRect(x: x0 + CGFloat(i) * Self.colorSlot, y: 0, width: Self.colorSlot, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        for s in ToolSize.allCases {
            let slot = sizeRect(s)
            let d = s.dotDiameter
            let dot = CGRect(x: slot.midX - d / 2, y: slot.midY - d / 2, width: d, height: d)
            (s == size ? OverlayView.accent : NSColor(white: 0.35, alpha: 1)).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        guard showsColors else { return }

        let sepX = Self.padding + Self.sizeSlot * CGFloat(ToolSize.allCases.count) + Self.gap / 2
        NSColor(white: 0, alpha: 0.12).setFill()
        CGRect(x: sepX - 0.5, y: 8, width: 1, height: Self.height - 16).fill()

        for (i, c) in Palette.colors.enumerated() {
            let slot = colorRect(i)
            let swatch = CGRect(x: slot.midX - 8, y: slot.midY - 8, width: 16, height: 16)
            let selected = c.isEqual(color)
            if selected {
                OverlayView.accent.setStroke()
                let ring = NSBezierPath(roundedRect: swatch.insetBy(dx: -3, dy: -3), xRadius: 4, yRadius: 4)
                ring.lineWidth = 2
                ring.stroke()
            }
            c.setFill()
            NSBezierPath(roundedRect: swatch, xRadius: 3, yRadius: 3).fill()
            NSColor(white: 0, alpha: 0.2).setStroke()
            let border = NSBezierPath(roundedRect: swatch.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            border.lineWidth = 1
            border.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let s = ToolSize.allCases.first(where: { sizeRect($0).contains(p) }) {
            size = s
            onSize?(s)
            return
        }
        guard showsColors else { return }
        if let i = Palette.colors.indices.first(where: { colorRect($0).contains(p) }) {
            color = Palette.colors[i]
            onColor?(color)
        }
    }
}

/// 标注画布：在选区内绘制所有标注
final class AnnotationCanvas: NSView {
    var annotations: [Annotation] = [] { didSet { needsDisplay = true } }
    var current: Annotation? { didSet { needsDisplay = true } }
    var clipRect: CGRect? { didSet { if clipRect != oldValue { needsDisplay = true } } }
    var mosaicSource: () -> NSImage? = { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let clipRect, !(annotations.isEmpty && current == nil) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: clipRect).addClip()
        for a in annotations { a.draw(mosaicSource: mosaicSource, canvasSize: bounds.size) }
        current?.draw(mosaicSource: mosaicSource, canvasSize: bounds.size)
        NSGraphicsContext.restoreGraphicsState()
    }
}
