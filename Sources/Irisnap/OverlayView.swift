import AppKit

/// 单块屏幕上的遮罩视图：显示冻结画面、处理圈选/移动/缩放与标注。
/// 坐标系为左上原点（isFlipped），与 CGImage 像素坐标方向一致。
final class OverlayView: NSView, NSTextFieldDelegate {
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
        case drawing(tool: Tool, start: CGPoint)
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

    // 标注状态
    private var activeTool: Tool?
    private var toolSize: ToolSize = .medium
    private var toolColor: NSColor = Palette.colors[0]
    private var strokePoints: [CGPoint] = []
    private var textField: NSTextField?
    private lazy var mosaicImage: NSImage? = {
        guard let pixelated = Pixelator.pixelate(image, blockPixels: 10 * pixelScale) else { return nil }
        return NSImage(cgImage: pixelated, size: bounds.size)
    }()

    private let imageView = ImageLayerView()
    private let canvas = AnnotationCanvas()
    private let maskView = MaskView()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let toolbar = ToolbarView()
    private let options = ToolOptionsView()

    init(frame: CGRect, image: CGImage, windowRects: [CGRect]) {
        self.image = image
        self.windowRects = windowRects
        super.init(frame: frame)

        imageView.frame = bounds
        imageView.setImage(image)
        canvas.frame = bounds
        canvas.mosaicSource = { [weak self] in self?.mosaicImage }
        maskView.frame = bounds
        addSubview(imageView)
        addSubview(canvas)
        addSubview(maskView)

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        sizeLabel.textColor = .white
        sizeLabel.drawsBackground = true
        sizeLabel.backgroundColor = NSColor(white: 0, alpha: 0.75)
        sizeLabel.isHidden = true
        addSubview(sizeLabel)

        toolbar.isHidden = true
        toolbar.onSelectTool = { [weak self] tool in self?.toggleTool(tool) }
        toolbar.onUndo = { [weak self] in self?.undo() }
        toolbar.onCancel = { [weak self] in self?.session?.cancel() }
        toolbar.onConfirm = { [weak self] in self?.confirm() }
        addSubview(toolbar)

        options.isHidden = true
        options.size = toolSize
        options.color = toolColor
        options.onSize = { [weak self] s in self?.toolSize = s; self?.styleTextField() }
        options.onColor = { [weak self] c in self?.toolColor = c; self?.styleTextField() }
        addSubview(options)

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
        endTextEditing(commit: false)
        selection = nil
        selectedByClick = false
        activeTool = nil
        canvas.annotations = []
        canvas.current = nil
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

    private func toggleTool(_ tool: Tool) {
        endTextEditing(commit: true)
        activeTool = activeTool == tool ? nil : tool
        selectedByClick = false
        refresh()
    }

    private func undo() {
        if textField != nil {
            endTextEditing(commit: false)
        } else if !canvas.annotations.isEmpty {
            canvas.annotations.removeLast()
        }
        refresh()
    }

    // MARK: - 导出

    /// 裁剪冻结画面并合成标注，返回最终图片
    func renderResult(rect: CGRect) -> CGImage? {
        endTextEditing(commit: true)
        let scale = pixelScale
        let pixelRect = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                               width: rect.width * scale, height: rect.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: pixelRect) else { return nil }
        guard !canvas.annotations.isEmpty else { return cropped }

        let w = cropped.width, h = cropped.height
        let space = cropped.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cropped }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        // 切换到视图坐标：y 向下、单位为点、原点为选区左上角
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -pixelRect.minX / scale, y: -pixelRect.minY / scale)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for a in canvas.annotations {
            a.draw(mosaicSource: { [weak self] in self?.mosaicImage }, canvasSize: bounds.size)
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage() ?? cropped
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
        let p = location(event)
        let wasEditingText = textField != nil
        endTextEditing(commit: true)
        window?.makeFirstResponder(self)

        // 标注：工具激活时，在选区内按下即开始绘制
        if let tool = activeTool, let s = selection, s.contains(p) {
            if tool == .text {
                if !wasEditingText { beginTextEditing(at: p) }
                return
            }
            mode = .drawing(tool: tool, start: p)
            strokePoints = [p]
            canvas.current = makeAnnotation(tool: tool, start: p, end: p)
            return
        }

        if event.clickCount >= 2, activeTool == nil {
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
            } else if s.contains(p), activeTool == nil {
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
        case .drawing(let tool, let start):
            guard let s = selection else { return }
            let q = CGPoint(x: min(max(p.x, s.minX), s.maxX), y: min(max(p.y, s.minY), s.maxY))
            if tool == .pen || tool == .mosaic { strokePoints.append(q) }
            canvas.current = makeAnnotation(tool: tool, start: start, end: q)
            return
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
        case .drawing:
            if let a = canvas.current, Self.isMeaningful(a) { canvas.annotations.append(a) }
            canvas.current = nil
            strokePoints = []
        default:
            break
        }
        mode = .idle
        refresh()
        updateCursor(at: location(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        // 编辑文字 → 结束编辑；有工具 → 取消工具；有选区 → 清除选区；否则退出截图
        if textField != nil {
            endTextEditing(commit: true)
            return
        }
        if activeTool != nil {
            activeTool = nil
            refresh()
            return
        }
        if session?.hasSelection == true {
            session?.views.forEach { $0.clearSelection() }
            session?.refreshHover()
        } else {
            session?.cancel()
        }
    }

    // MARK: - 标注

    private func makeAnnotation(tool: Tool, start: CGPoint, end: CGPoint) -> Annotation? {
        switch tool {
        case .rectangle: return .rectangle(Self.rect(start, end), toolColor, toolSize.lineWidth)
        case .ellipse: return .ellipse(Self.rect(start, end), toolColor, toolSize.lineWidth)
        case .arrow: return .arrow(start, end, toolColor, toolSize.lineWidth)
        case .pen: return .pen(strokePoints, toolColor, toolSize.lineWidth)
        case .mosaic: return .mosaic(strokePoints, toolSize.mosaicWidth)
        case .text: return nil
        }
    }

    private static func isMeaningful(_ a: Annotation) -> Bool {
        switch a {
        case let .rectangle(r, _, _), let .ellipse(r, _, _): return r.width >= 3 && r.height >= 3
        case let .arrow(a, b, _, _): return hypot(b.x - a.x, b.y - a.y) >= 4
        case .pen, .mosaic, .text: return true
        }
    }

    private func beginTextEditing(at p: CGPoint) {
        guard let s = selection else { return }
        let field = NSTextField(string: "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        field.target = self
        field.action = #selector(textFieldEntered)
        field.wantsLayer = true
        field.layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        field.layer?.borderWidth = 1
        textField = field
        styleTextField()
        let h = field.frame.height
        let origin = CGPoint(x: min(p.x, s.maxX - 40), y: min(max(s.minY, p.y - h / 2), s.maxY - h))
        field.setFrameOrigin(origin)
        addSubview(field, positioned: .below, relativeTo: sizeLabel)
        window?.makeFirstResponder(field)
    }

    /// 根据当前颜色 / 字号更新编辑中的文字框
    private func styleTextField() {
        guard let field = textField else { return }
        let font = Annotation.textFont(size: toolSize.fontSize)
        field.font = font
        field.textColor = toolColor
        (field.currentEditor() as? NSTextView)?.insertionPointColor = toolColor
        resizeTextField()
    }

    private func resizeTextField() {
        guard let field = textField else { return }
        let font = field.font ?? Annotation.textFont(size: toolSize.fontSize)
        let text = field.stringValue.isEmpty ? " " : field.stringValue
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        let height = ceil(font.ascender - font.descender + font.leading) + 4
        var width = max(60, ceil(textWidth) + 16)
        if let s = selection { width = min(width, max(40, s.maxX - field.frame.minX)) }
        field.setFrameSize(CGSize(width: width, height: height))
    }

    func controlTextDidChange(_ obj: Notification) { resizeTextField() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {  // Esc：结束编辑
            endTextEditing(commit: true)
            return true
        }
        return false
    }

    @objc private func textFieldEntered() { endTextEditing(commit: true) }

    private func endTextEditing(commit: Bool) {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue
        let origin = CGPoint(x: field.frame.minX + 2, y: field.frame.minY + 1)
        field.delegate = nil
        field.removeFromSuperview()
        if window?.firstResponder == nil || window?.firstResponder is NSTextView {
            window?.makeFirstResponder(self)
        }
        if commit, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            canvas.annotations.append(.text(text, origin, toolColor, toolSize.fontSize))
        }
        refresh()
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
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 编辑文字时把 ⌘C / ⌘Z 等交给文字框
        guard textField == nil, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        let selected = session?.views.first { $0.selection != nil }
        switch event.charactersIgnoringModifiers {
        case "c":
            selected?.confirm()
            return true
        case "z":
            selected?.undo()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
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
        if (!toolbar.isHidden && toolbar.frame.contains(p)) || (!options.isHidden && options.frame.contains(p)) {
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
        case .pressing, .creating, .drawing:
            NSCursor.crosshair.set()
            return
        case .idle:
            break
        }
        guard let s = selection else {
            NSCursor.crosshair.set()
            return
        }
        if let tool = activeTool, s.contains(p) {
            (tool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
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

    /// 调整选区时隐藏工具栏（绘制标注时保持显示）
    private var hidesToolbar: Bool {
        switch mode {
        case .pressing, .creating, .moving, .resizing: return true
        case .idle, .drawing: return false
        }
    }

    private func refresh() {
        let rect = selection ?? hoverRect
        let showHandles: Bool = {
            guard selection != nil else { return false }
            if case .creating = mode { return false }
            return true
        }()
        maskView.update(highlight: rect, showHandles: showHandles)
        canvas.clipRect = selection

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

        toolbar.selectedTool = activeTool
        toolbar.canUndo = !canvas.annotations.isEmpty || textField != nil

        // 工具栏：选区右下方，放不下则放上方，再不行放到选区内部
        guard let s = selection, !hidesToolbar else {
            toolbar.isHidden = true
            options.isHidden = true
            return
        }
        let gap: CGFloat = 6
        let size = toolbar.frame.size
        var y = s.maxY + gap
        let below = y + size.height <= bounds.height
        if !below { y = s.minY - size.height - gap }
        if y < 0 { y = s.maxY - size.height - gap }
        let x = min(max(0, s.maxX - size.width), bounds.width - size.width)
        toolbar.setFrameOrigin(CGPoint(x: x, y: y))
        toolbar.isHidden = false

        // 选项面板：紧贴工具栏，优先在其下方
        guard let tool = activeTool else {
            options.isHidden = true
            return
        }
        options.showsColors = tool.usesColor
        options.size = toolSize
        options.color = toolColor
        let oh = options.frame.height
        var oy = toolbar.frame.maxY + 4
        if !below || oy + oh > bounds.height { oy = toolbar.frame.minY - oh - 4 }
        if oy < 0 { oy = toolbar.frame.maxY + 4 }
        let ox = min(max(0, toolbar.frame.minX), bounds.width - options.frame.width)
        options.setFrameOrigin(CGPoint(x: ox, y: oy))
        options.isHidden = false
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
