import AppKit
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// 主屏高度，用于 Cocoa（左下原点）与 CG（左上原点）全局坐标互转
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// 本屏在 CG 全局坐标系（左上原点，y 向下）中的矩形
    var cgFrame: CGRect {
        CGRect(x: frame.minX, y: NSScreen.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}

struct ScreenSnapshot {
    let screen: NSScreen
    let image: CGImage
}

enum ScreenGrabber {
    /// 冻结所有屏幕：每块屏按其自身像素倍率截一张图
    @MainActor
    static func captureAll() async throws -> [ScreenSnapshot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var result: [ScreenSnapshot] = []
        for screen in NSScreen.screens {
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = Int((screen.frame.width * scale).rounded())
            config.height = Int((screen.frame.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            result.append(ScreenSnapshot(screen: screen, image: image))
        }
        return result
    }
}

enum WindowList {
    /// 屏幕上普通窗口的矩形（CG 全局坐标），按从前到后排序
    static func current() -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return info.compactMap { w -> CGRect? in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width >= 20, rect.height >= 20
            else { return nil }
            return rect
        }
    }
}

enum Permission {
    static var hasScreenCapture: Bool { CGPreflightScreenCaptureAccess() }

    static func openScreenCaptureSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func showMissingAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = "请在「系统设置 › 隐私与安全性 › 屏幕与系统录音」中允许 Irisnap。\n授权后需要重新启动应用才能生效。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "重新启动应用")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn: openScreenCaptureSettings()
        case .alertSecondButtonReturn: relaunch()
        default: break
        }
    }

    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

enum Clipboard {
    static func copy(_ image: CGImage, pointSize: NSSize) {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize  // 让粘贴结果保持正确的逻辑尺寸（Retina 为 144 DPI）
        let item = NSPasteboardItem()
        if let png = rep.representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }
        if let tiff = rep.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
    }
}
