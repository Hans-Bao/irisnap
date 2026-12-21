import AppKit
import CoreImage

/// 标注工具
enum Tool: CaseIterable {
    case rectangle, ellipse, arrow, pen, mosaic, text

    var symbol: String {
        switch self {
        case .rectangle: "square"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .pen: "scribble"
        case .mosaic: "checkerboard.rectangle"
        case .text: "textformat"
        }
    }

    var tip: String {
        switch self {
        case .rectangle: "矩形"
        case .ellipse: "椭圆"
        case .arrow: "箭头"
        case .pen: "画笔"
        case .mosaic: "马赛克"
        case .text: "文字"
        }
    }

    var usesColor: Bool { self != .mosaic }
}

/// 三档粗细，不同工具对应不同的实际尺寸
enum ToolSize: Int, CaseIterable {
    case small, medium, large

    var lineWidth: CGFloat { [2, 4, 7][rawValue] }
    var mosaicWidth: CGFloat { [14, 24, 40][rawValue] }
    var fontSize: CGFloat { [16, 22, 32][rawValue] }
    /// 选项面板里的圆点直径
    var dotDiameter: CGFloat { [6, 10, 14][rawValue] }
}

enum Palette {
    static let colors: [NSColor] = [
        NSColor(srgbRed: 0.93, green: 0.20, blue: 0.20, alpha: 1),  // 红
        NSColor(srgbRed: 1.00, green: 0.78, blue: 0.10, alpha: 1),  // 黄
        NSColor(srgbRed: 0.10, green: 0.68, blue: 0.10, alpha: 1),  // 绿
        NSColor(srgbRed: 0.16, green: 0.50, blue: 0.96, alpha: 1),  // 蓝
        NSColor.white,
        NSColor.black,
    ]
}

/// 一条标注。坐标为遮罩视图坐标（点，左上原点）
enum Annotation {
    case rectangle(CGRect, NSColor, CGFloat)
    case ellipse(CGRect, NSColor, CGFloat)
    case arrow(CGPoint, CGPoint, NSColor, CGFloat)
    case pen([CGPoint], NSColor, CGFloat)
    case mosaic([CGPoint], CGFloat)
    case text(String, CGPoint, NSColor, CGFloat)

    static func textFont(size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .medium) }

    static func textAttributes(color: NSColor, size: CGFloat) -> [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        let lightText = color.usingColorSpace(.sRGB).map { $0.brightnessComponent > 0.6 } ?? false
        shadow.shadowColor = (lightText ? NSColor.black : NSColor.white).withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        return [.font: textFont(size: size), .foregroundColor: color, .shadow: shadow]
    }

    /// 在当前 NSGraphicsContext 中绘制（要求上下文为 flipped，即 y 向下）
    func draw(mosaicSource: () -> NSImage?, canvasSize: CGSize) {
        switch self {
        case let .rectangle(r, color, w):
            color.setStroke()
            let p = NSBezierPath(rect: r)
            p.lineWidth = w
            p.lineJoinStyle = .miter
            p.stroke()

        case let .ellipse(r, color, w):
            color.setStroke()
            let p = NSBezierPath(ovalIn: r)
            p.lineWidth = w
            p.stroke()

        case let .arrow(from, to, color, w):
            Annotation.drawArrow(from: from, to: to, color: color, width: w)

        case let .pen(points, color, w):
            guard let first = points.first else { return }
            color.setStroke()
            color.setFill()
            if points.count == 1 {
                NSBezierPath(ovalIn: CGRect(x: first.x - w / 2, y: first.y - w / 2, width: w, height: w)).fill()
                return
            }
            let p = NSBezierPath()
            p.move(to: first)
            for pt in points.dropFirst() { p.line(to: pt) }
            p.lineWidth = w
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.stroke()

        case let .mosaic(points, w):
            guard let first = points.first, let source = mosaicSource(),
                  let ctx = NSGraphicsContext.current?.cgContext else { return }
            let path = CGMutablePath()
            path.move(to: first)
            for pt in points.dropFirst() { path.addLine(to: pt) }
            if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
            let outline = path.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10)
            ctx.saveGState()
            ctx.addPath(outline)
            ctx.clip()
            source.draw(in: CGRect(origin: .zero, size: canvasSize), from: .zero,
                        operation: .copy, fraction: 1, respectFlipped: true,
                        hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
            ctx.restoreGState()

        case let .text(string, origin, color, size):
            NSAttributedString(string: string, attributes: Annotation.textAttributes(color: color, size: size))
                .draw(at: origin)
        }
    }

    private static func drawArrow(from: CGPoint, to: CGPoint, color: NSColor, width w: CGFloat) {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let ux = dx / length, uy = dy / length
        let headLength = min(max(12, w * 4.5), length)
        let headHalfWidth = headLength * 0.45
        let base = CGPoint(x: to.x - ux * headLength, y: to.y - uy * headLength)

        color.setStroke()
        color.setFill()
        let shaft = NSBezierPath()
        shaft.move(to: from)
        shaft.line(to: CGPoint(x: base.x + ux * headLength * 0.2, y: base.y + uy * headLength * 0.2))
        shaft.lineWidth = w
        shaft.lineCapStyle = .round
        shaft.stroke()

        let head = NSBezierPath()
        head.move(to: to)
        head.line(to: CGPoint(x: base.x - uy * headHalfWidth, y: base.y + ux * headHalfWidth))
        head.line(to: CGPoint(x: base.x + uy * headHalfWidth, y: base.y - ux * headHalfWidth))
        head.close()
        head.lineJoinStyle = .round
        head.fill()
    }
}

enum Pixelator {
    private static let context = CIContext()

    /// 整屏马赛克底图：像素块约 10pt
    static func pixelate(_ image: CGImage, blockPixels: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(max(blockPixels, 2), forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return context.createCGImage(output, from: input.extent)
    }
}
