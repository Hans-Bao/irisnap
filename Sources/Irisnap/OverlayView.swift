import AppKit

/// 单块屏幕上的遮罩视图：显示冻结画面、处理圈选/移动/缩放。
/// 坐标系为左上原点（isFlipped），与 CGImage 像素坐标方向一致。
final class OverlayView: NSView {
    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1)
        static let right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4)
        static let bottom = Edges(rawValue: 8)
    }

    private enum Mode {
        case idle
        case pressing(start: CGPoint)
        case creating(start: CGPoint)
        case moving(origin: CGRect, start: CGPoint)
        case resizing(edges: Edges, origin: CGRect, start: CGPoint)
    }

    static let accent = NSColor(srgbRed: 0.10, green: 0.68, blue: 0.10, alpha: 1)  // 微信绿
    private static let dragThreshold: CGFloat = 3
    private static let minSelection: CGFloat = 2

    weak var session: CaptureSession?
    let image: CGImage
    private let windowRects: [CGRect]

    private(set) var selection: CGRect?
    private var hoverRect: CGRect?
    private var mode: Mode = .idle
    /// 选区是由单击（而非拖拽）产生的；紧接着的第二击视为“双击截全屏”
    private var selectedByClick = false

    private let imageView = ImageLayerView()
    private let maskView = MaskView()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let toolbar = ToolbarView()

    init(frame: CGRect, image: CGImage, windowRects: [CGRect]) {
        self.image = image
        self.windowRects = windowRects
        super.init(frame: frame)

        imageView.frame = bounds
        imageView.setImage(image)
        maskView.frame = bounds
        addSubview(imageView)
        addSubview(maskView)

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        sizeLabel.textColor = .white
        sizeLabel.drawsBackground = true
        sizeLabel.backgroundColor = NSColor(white: 0, alpha: 0.75)
        sizeLabel.isHidden = true
        addSubview(sizeLabel)

        toolbar.isHidden = true
        toolbar.onCancel = { [weak self] in self?.session?.cancel() }
        toolbar.onConfirm = { [weak self] in self?.confirm() }
        addSubview(toolbar)

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self))
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pixelScale: CGFloat { CGFloat(image.width) / max(bounds.width, 1) }

    // MARK: - 状态

    func updateHover(at p: CGPoint?) {
        guard selection == nil, case .idle = mode else { return }
        var newRect: CGRect?
        if let p, bounds.contains(p), session?.hasSelection != true {
            newRect = windowRects.first { $0.contains(p) } ?? bounds
        }
        if newRect != hoverRect {
            hoverRect = newRect
            refresh()
        }
        if let p { updateCursor(at: p) }
    }

    func clearSelection() {
        guard selection != nil else { return }
        selection = nil
        selectedByClick = false
        mode = .idle
        refresh()
    }

    func confirm() {
        guard let selection else { return }
        session?.finish(from: self, rect: selection)
    }

    /// 方向键微调：移动 1pt，按住 ⇧ 移动 10pt
    func nudge(dx: CGFloat, dy: CGFloat) {
        guard var s = selection else { return }
        s.origin.x = min(max(0, s.origin.x + dx), bounds.width - s.width)
        s.origin.y = min(max(0, s.origin.y + dy), bounds.height - s.height)
        selection = s
        selectedByClick = false
        refresh()
    }

    // MARK: - 鼠标

    private func location(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseMoved(with event: NSEvent) {
        if selection == nil, session?.hasSelection != true {
            session?.refreshHover()
        }
        updateCursor(at: location(event))
    }

    override func mouseExited(with event: NSEvent) {
        updateHover(at: nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let p = location(event)

        if event.clickCount >= 2 {
            if selectedByClick || session?.hasSelection != true {
                // 双击：截取整块屏幕
                session?.finish(from: self, rect: bounds)
            } else if let s = selection, s.contains(p) {
                // 双击选区内：完成
                session?.finish(from: self, rect: s)
            }
            return
        }

        selectedByClick = false
        if let s = selection {
            let edges = edges(at: p)
            if !edges.isEmpty {
                mode = .resizing(edges: edges, origin: s, start: p)
            } else if s.contains(p) {
                mode = .moving(origin: s, start: p)
            }
            return
        }
        // 别的屏幕已有选区时，这里不响应
        guard session?.hasSelection != true else { return }
        mode = .pressing(start: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = location(event)
        let clamped = CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))

        switch mode {
        case .idle:
            return
        case .pressing(let start):
            guard hypot(p.x - start.x, p.y - start.y) > Self.dragThreshold else { return }
            mode = .creating(start: start)
            hoverRect = nil
            selection = Self.rect(start, clamped)
            session?.refreshHover()  // 清除其它屏幕的悬停高亮
        case .creating(let start):
            selection = Self.rect(start, clamped)
        case .moving(let origin, let start):
            var r = origin
            r.origin.x = min(max(0, origin.minX + p.x - start.x), bounds.width - origin.width)
            r.origin.y = min(max(0, origin.minY + p.y - start.y), bounds.height - origin.height)
            selection = r.rounded
        case .resizing(let edges, let origin, let start):
            var minX = origin.minX, maxX = origin.maxX, minY = origin.minY, maxY = origin.maxY
            let dx = p.x - start.x, dy = p.y - start.y
            if edges.contains(.left) { minX += dx }
            if edges.contains(.right) { maxX += dx }
            if edges.contains(.top) { minY += dy }
            if edges.contains(.bottom) { maxY += dy }
            let r = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
            selection = r.intersection(bounds).rounded
        }
        refresh()
        updateCursor(at: p)
    }

    override func mouseUp(with event: NSEvent) {
        switch mode {
        case .pressing:
            // 单击：选中悬停的窗口（无窗口时为整屏）
            selection = hoverRect ?? bounds
            hoverRect = nil
            selectedByClick = true
            session?.refreshHover()
        case .creating, .resizing:
            if let s = selection, s.width < Self.minSelection || s.height < Self.minSelection {
                selection = nil
                mode = .idle
                session?.refreshHover()
            }
        default:
            break
        }
        mode = .idle
        refresh()
        updateCursor(at: location(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        // 有选区：清除选区；没有选区：退出截图
        if session?.hasSelection == true {
            session?.views.forEach { $0.clearSelection() }
            session?.refreshHover()
        } else {
            session?.cancel()
        }
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        let step: CGFloat = shift ? 10 : 1
        let selected = session?.views.first { $0.selection != nil }
        switch Int(event.keyCode) {
        case 53:  // Esc
            session?.cancel()
        case 36, 76:  // Return / Enter
            selected?.confirm()
        case 123: selected?.nudge(dx: -step, dy: 0)
        case 124: selected?.nudge(dx: step, dy: 0)
        case 125: selected?.nudge(dx: 0, dy: step)
        case 126: selected?.nudge(dx: 0, dy: -step)
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
                selected?.confirm()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            session?.views.first { $0.selection != nil }?.confirm()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - 命中测试 & 光标

    private func edges(at p: CGPoint) -> Edges {
        guard let r = selection else { return [] }
        let t: CGFloat = 6
        guard p.x >= r.minX - t, p.x <= r.maxX + t, p.y >= r.minY - t, p.y <= r.maxY + t else { return [] }
        var e: Edges = []
        if abs(p.x - r.minX) <= t { e.insert(.left) } else if abs(p.x - r.maxX) <= t { e.insert(.right) }
        if abs(p.y - r.minY) <= t { e.insert(.top) } else if abs(p.y - r.maxY) <= t { e.insert(.bottom) }
        return e
    }

    private func updateCursor(at p: CGPoint) {
        if !toolbar.isHidden, toolbar.frame.contains(p) {
            NSCursor.arrow.set()
            return
        }
        switch mode {
        case .moving:
            NSCursor.closedHand.set()
            return
        case .resizing(let edges, _, _):
            Self.resizeCursor(for: edges).set()
            return
        case .pressing, .creating:
            NSCursor.crosshair.set()
            return
        case .idle:
            break
        }
        guard let s = selection else {
            NSCursor.crosshair.set()
            return
        }
        let e = edges(at: p)
        if !e.isEmpty {
            Self.resizeCursor(for: e).set()
        } else if s.contains(p) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private static func resizeCursor(for e: Edges) -> NSCursor {
        if #available(macOS 15.0, *) {
            let pos: NSCursor.FrameResizePosition
            switch (e.contains(.left), e.contains(.right), e.contains(.top), e.contains(.bottom)) {
            case (true, _, true, _): pos = .topLeft
            case (true, _, _, true): pos = .bottomLeft
            case (_, true, true, _): pos = .topRight
            case (_, true, _, true): pos = .bottomRight
            case (true, _, _, _): pos = .left
            case (_, true, _, _): pos = .right
            case (_, _, true, _): pos = .top
            default: pos = .bottom
            }
            return NSCursor.frameResize(position: pos, directions: .all)
        }
        if e == .left || e == .right { return .resizeLeftRight }
        if e == .top || e == .bottom { return .resizeUpDown }
        return .crosshair
    }

    // MARK: - 绘制

    private var isInteracting: Bool {
        if case .idle = mode { return false }
        return true
    }

    private func refresh() {
        let rect = selection ?? hoverRect
        let showHandles: Bool = {
            guard selection != nil else { return false }
            if case .creating = mode { return false }
            return true
        }()
        maskView.update(highlight: rect, showHandles: showHandles)

        // 尺寸提示（像素）
        if let rect {
            let w = Int((rect.width * pixelScale).rounded())
            let h = Int((rect.height * pixelScale).rounded())
            sizeLabel.stringValue = " \(w) × \(h) "
            sizeLabel.sizeToFit()
            var origin = CGPoint(x: rect.minX, y: rect.minY - sizeLabel.frame.height - 4)
            if origin.y < 0 { origin.y = rect.minY + 4; origin.x = rect.minX + 4 }
            origin.x = min(max(0, origin.x), bounds.width - sizeLabel.frame.width)
            sizeLabel.setFrameOrigin(origin)
            sizeLabel.isHidden = false
        } else {
            sizeLabel.isHidden = true
        }

        // 工具栏：选区右下方，放不下则放上方，再不行放到选区内部
        if let s = selection, !isInteracting {
            let size = toolbar.frame.size
            let gap: CGFloat = 6
            var y = s.maxY + gap
            if y + size.height > bounds.height { y = s.minY - size.height - gap }
            if y < 0 { y = s.maxY - size.height - gap }
            let x = min(max(0, s.maxX - size.width), bounds.width - size.width)
            toolbar.setFrameOrigin(CGPoint(x: x, y: y))
            toolbar.isHidden = false
        } else {
            toolbar.isHidden = true
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).rounded
    }
}

private extension CGRect {
    /// 对齐到整数点，避免裁剪时出现半像素
    var rounded: CGRect {
        let x0 = minX.rounded(), y0 = minY.rounded(), x1 = maxX.rounded(), y1 = maxY.rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

// MARK: - 子视图

/// 直接用 CALayer 承载冻结画面，避免每次鼠标移动都重绘大图
private final class ImageLayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .nearest
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: CGImage) { layer?.contents = image }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 暗色遮罩 + 选区边框 + 控制点，全部用 CAShapeLayer 绘制
private final class MaskView: NSView {
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let handles = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        layer = root
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor(white: 0, alpha: 0.4).cgColor
        border.fillColor = nil
        border.strokeColor = OverlayView.accent.cgColor
        border.lineWidth = 2
        handles.fillColor = OverlayView.accent.cgColor
        handles.strokeColor = NSColor.white.cgColor
        handles.lineWidth = 1
        for l in [dim, border, handles] {
            l.frame = CGRect(origin: .zero, size: frame.size)
            root.addSublayer(l)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for l in [layer, dim, border, handles] { l?.contentsScale = scale }
    }

    /// rect 为父视图（左上原点）坐标，这里换算到图层（左下原点）坐标
    func update(highlight rect: CGRect?, showHandles: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let full = CGRect(origin: .zero, size: bounds.size)
        let dimPath = CGMutablePath()
        dimPath.addRect(full)
        guard let rect else {
            dim.path = dimPath
            border.path = nil
            handles.path = nil
            return
        }
        let r = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        dimPath.addRect(r)
        dim.path = dimPath
        border.path = CGPath(rect: r.insetBy(dx: 1, dy: 1), transform: nil)

        guard showHandles else {
            handles.path = nil
            return
        }
        let s: CGFloat = 7
        let xs = [r.minX + 1, r.midX, r.maxX - 1]
        let ys = [r.minY + 1, r.midY, r.maxY - 1]
        let hp = CGMutablePath()
        for (i, x) in xs.enumerated() {
            for (j, y) in ys.enumerated() where !(i == 1 && j == 1) {
                hp.addRect(CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s))
            }
        }
        handles.path = hp
    }
}

/// 选区下方的工具栏：取消 / 完成
final class ToolbarView: NSView {
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 84, height: 36))
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.97, alpha: 1).cgColor
        layer?.cornerRadius = 6
        layer?.borderColor = NSColor(white: 0, alpha: 0.15).cgColor
        layer?.borderWidth = 0.5

        let cancel = ToolbarButton(symbol: "xmark", tip: "取消 (Esc)", tint: .systemRed)
        cancel.target = self
        cancel.action = #selector(cancelClicked)
        let confirm = ToolbarButton(symbol: "checkmark", tip: "完成并复制 (↩ / 双击)", tint: OverlayView.accent)
        confirm.target = self
        confirm.action = #selector(confirmClicked)
        cancel.frame = CGRect(x: 6, y: 4, width: 34, height: 28)
        confirm.frame = CGRect(x: 44, y: 4, width: 34, height: 28)
        addSubview(cancel)
        addSubview(confirm)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func confirmClicked() { onConfirm?() }
}

private final class ToolbarButton: NSButton {
    convenience init(symbol: String, tip: String, tint: NSColor) {
        self.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = tint
        toolTip = tip
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
