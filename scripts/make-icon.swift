// 生成应用图标：镜头快门（光圈叶片）+ 渐变底板
// 用法：swift scripts/make-icon.swift <输出 1024px PNG 路径>
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func makeContext() -> CGContext {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    return ctx
}

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let full = CGRect(x: 0, y: 0, width: S, height: S)
let center = CGPoint(x: S / 2, y: S / 2)

// macOS 图标网格：824×824 圆角矩形，四周留白
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

// 1. 背景：清晰的对角渐变（紫 → 蓝 → 绿）
let background: CGImage = {
    let bg = makeContext()
    bg.drawLinearGradient(
        CGGradient(colorsSpace: space,
                   colors: [color(0x7C4DFF), color(0x2E6BE6), color(0x0FA37F)] as CFArray,
                   locations: [0, 0.5, 1])!,
        start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
    return bg.makeImage()!
}()

// 2. 主画布：投影 + 圆角底板
let ctx = makeContext()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: color(0x000000, 0.45))
ctx.addPath(tilePath)
ctx.setFillColor(color(0x0B0D1E))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
ctx.draw(background, in: full)

// 3. 快门：半透明深色圆盘
let R: CGFloat = 300
let disk = CGRect(x: center.x - R, y: center.y - R, width: R * 2, height: R * 2)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 40, color: color(0x000000, 0.4))
ctx.setFillColor(color(0x0B0D1E, 0.35))
ctx.fillEllipse(in: disk)
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: disk)
ctx.clip()

// 光圈叶片：中心六边形开口，每条边延长到外圆，切出 6 片叶片
let n = 6
let r0: CGFloat = 112
let rot: CGFloat = .pi / 12
let hex = (0..<n).map { i -> CGPoint in
    let a = rot + CGFloat(i) * 2 * .pi / CGFloat(n)
    return CGPoint(x: center.x + r0 * cos(a), y: center.y + r0 * sin(a))
}
/// 从 p 沿方向 d 射出与外圆的交点
func hitCircle(_ p: CGPoint, _ d: CGPoint) -> CGPoint {
    let len = hypot(d.x, d.y)
    let u = CGPoint(x: d.x / len, y: d.y / len)
    let f = CGPoint(x: p.x - center.x, y: p.y - center.y)
    let b = f.x * u.x + f.y * u.y
    let c = f.x * f.x + f.y * f.y - (R + 4) * (R + 4)
    let t = -b + sqrt(b * b - c)
    return CGPoint(x: p.x + u.x * t, y: p.y + u.y * t)
}
func angle(_ p: CGPoint) -> CGFloat { atan2(p.y - center.y, p.x - center.x) }

let bladeAlphas: [CGFloat] = [0.34, 0.24, 0.16, 0.10, 0.16, 0.26]
for i in 0..<n {
    let a = hex[i], b = hex[(i + 1) % n], prev = hex[(i + n - 1) % n]
    let qEnd = hitCircle(b, CGPoint(x: b.x - a.x, y: b.y - a.y))     // 本边延长线
    let qStart = hitCircle(a, CGPoint(x: a.x - prev.x, y: a.y - prev.y))  // 上一条边延长线
    let path = CGMutablePath()
    path.move(to: a)
    path.addLine(to: b)
    path.addLine(to: qEnd)
    var delta = angle(qStart) - angle(qEnd)
    while delta <= -.pi { delta += 2 * .pi }
    while delta > .pi { delta -= 2 * .pi }
    path.addArc(center: center, radius: R + 4, startAngle: angle(qEnd), endAngle: angle(qStart), clockwise: delta < 0)
    path.closeSubpath()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let alpha = bladeAlphas[i]
    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    ctx.drawLinearGradient(
        CGGradient(colorsSpace: space,
                   colors: [color(0xFFFFFF, alpha + 0.12), color(0xFFFFFF, alpha * 0.4)] as CFArray,
                   locations: [0, 1])!,
        start: mid, end: qEnd, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // 叶片间的高光细线
    ctx.setStrokeColor(color(0xFFFFFF, 0.55))
    ctx.setLineWidth(3)
    ctx.setLineCap(.round)
    ctx.move(to: b)
    ctx.addLine(to: qEnd)
    ctx.strokePath()
}

// 中心开口：发光镜片
let hexPath = CGMutablePath()
hexPath.addLines(between: hex)
hexPath.closeSubpath()
ctx.saveGState()
ctx.addPath(hexPath)
ctx.clip()
ctx.drawRadialGradient(
    CGGradient(colorsSpace: space,
               colors: [color(0xB8FFF1), color(0x2EE6A8), color(0x0E6B4F)] as CFArray,
               locations: [0, 0.45, 1])!,
    startCenter: CGPoint(x: center.x - 30, y: center.y + 30), startRadius: 0,
    endCenter: center, endRadius: r0 * 1.1, options: [.drawsAfterEndLocation])
ctx.restoreGState()
ctx.addPath(hexPath)
ctx.setStrokeColor(color(0xFFFFFF, 0.7))
ctx.setLineWidth(3)
ctx.setLineJoin(.round)
ctx.strokePath()
ctx.restoreGState()  // 结束圆盘裁剪

// 镜片高光
ctx.setFillColor(color(0xFFFFFF, 0.85))
ctx.fillEllipse(in: CGRect(x: center.x - 52, y: center.y + 26, width: 34, height: 22))

// 外圈金属/玻璃边框
ctx.setLineWidth(10)
ctx.setStrokeColor(color(0xFFFFFF, 0.22))
ctx.strokeEllipse(in: disk.insetBy(dx: -5, dy: -5))
ctx.setLineWidth(2.5)
ctx.setStrokeColor(color(0xFFFFFF, 0.75))
ctx.strokeEllipse(in: disk.insetBy(dx: -1, dy: -1))

// 4. 底板顶部的玻璃反光 + 描边
ctx.drawLinearGradient(
    CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.16), color(0xFFFFFF, 0)] as CFArray,
               locations: [0, 1])!,
    start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.midY + 60), options: [])
ctx.restoreGState()  // 结束底板裁剪
ctx.addPath(tilePath)
ctx.setStrokeColor(color(0xFFFFFF, 0.14))
ctx.setLineWidth(2)
ctx.strokePath()

// 输出
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
