import AppKit

/// 截图入口：检查权限 → 冻结屏幕 → 打开遮罩会话
@MainActor
final class CaptureController {
    static let shared = CaptureController()

    private var session: CaptureSession?
    private var isStarting = false

    private init() {}

    var isActive: Bool { session != nil || isStarting }

    func start() {
        guard !isActive else { return }
        // 不预先用 CGPreflightScreenCaptureAccess 拦截：它在授权后到重启前可能一直返回 false。
        // 直接尝试截图，失败时再判断是否是权限问题。
        isStarting = true
        let previousApp = NSWorkspace.shared.frontmostApplication
        Task { @MainActor in
            defer { isStarting = false }
            do {
                let snapshots = try await ScreenGrabber.captureAll()
                guard !snapshots.isEmpty else { return }
                let windows = WindowList.current()
                let session = CaptureSession(snapshots: snapshots, windowRects: windows)
                session.onEnd = { [self] in
                    self.session = nil
                    if let previousApp, previousApp != NSRunningApplication.current {
                        previousApp.activate()
                    }
                }
                self.session = session
                session.begin()
            } catch {
                if !Permission.hasScreenCapture {
                    CGRequestScreenCaptureAccess()
                    Permission.showMissingAlert()
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert(error: error)
                alert.messageText = "截图失败"
                alert.runModal()
            }
        }
    }
}

/// 一次截图的生命周期：每块屏幕一个遮罩窗口，全局只允许存在一个选区
@MainActor
final class CaptureSession {
    var onEnd: (() -> Void)?

    private(set) var views: [OverlayView] = []
    private var windows: [OverlayWindow] = []
    private var ended = false

    init(snapshots: [ScreenSnapshot], windowRects: [CGRect]) {
        for snap in snapshots {
            let window = OverlayWindow(screen: snap.screen)
            let screenCG = snap.screen.cgFrame
            // 窗口矩形换算到该屏遮罩视图坐标（左上原点，y 向下），并裁到屏幕内
            let localRects = windowRects.compactMap { r -> CGRect? in
                let local = r.offsetBy(dx: -screenCG.minX, dy: -screenCG.minY)
                let clipped = local.intersection(CGRect(origin: .zero, size: screenCG.size))
                return clipped.isNull || clipped.width < 4 || clipped.height < 4 ? nil : clipped
            }
            let view = OverlayView(frame: CGRect(origin: .zero, size: snap.screen.frame.size),
                                   image: snap.image, windowRects: localRects)
            view.session = self
            window.contentView = view
            windows.append(window)
            views.append(view)
        }
    }

    func begin() {
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.orderFrontRegardless() }
        // 让鼠标所在屏幕的遮罩成为 key window，并立即显示悬停高亮
        let mouse = NSEvent.mouseLocation
        let index = windows.firstIndex { $0.frame.contains(mouse) } ?? 0
        windows[index].makeKeyAndOrderFront(nil)
        windows[index].makeFirstResponder(views[index])
        refreshHover()
    }

    var hasSelection: Bool { views.contains { $0.selection != nil } }

    /// 根据当前鼠标位置刷新所有屏幕的悬停高亮
    func refreshHover() {
        let mouse = NSEvent.mouseLocation
        for (view, window) in zip(views, windows) {
            if window.frame.contains(mouse) {
                let p = view.convert(window.convertPoint(fromScreen: mouse), from: nil)
                view.updateHover(at: p)
            } else {
                view.updateHover(at: nil)
            }
        }
    }

    func cancel() {
        end()
    }

    func finish(from view: OverlayView, rect: CGRect) {
        guard !ended else { return }
        let image = view.image
        let sx = CGFloat(image.width) / view.bounds.width
        let sy = CGFloat(image.height) / view.bounds.height
        let pixelRect = CGRect(x: rect.minX * sx, y: rect.minY * sy,
                               width: rect.width * sx, height: rect.height * sy).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let cropped = image.cropping(to: pixelRect)
        end()
        if let cropped { Clipboard.copy(cropped, pointSize: rect.size) }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        for w in windows { w.orderOut(nil); w.contentView = nil }
        windows.removeAll()
        views.removeAll()
        onEnd?()
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
