import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var captureItem: NSMenuItem!
    private var settingsController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()

        HotKeyManager.shared.onTrigger = { CaptureController.shared.start() }
        let shortcut = Shortcut.load()
        if !HotKeyManager.shared.register(shortcut) {
            showHotKeyConflict(shortcut)
        }

        // 首次运行时触发系统的屏幕录制授权提示
        if !Permission.hasScreenCapture {
            CGRequestScreenCaptureAccess()
        }

        // 调试用：启动后立即截图
        if CommandLine.arguments.contains("--capture-now") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { CaptureController.shared.start() }
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Irisnap")
        statusItem.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self
        captureItem = NSMenuItem(title: "截图", action: #selector(captureFromMenu), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Irisnap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let s = HotKeyManager.shared.current {
            captureItem.title = "截图\t\(s.displayString)"
        } else {
            captureItem.title = "截图"
        }
    }

    @objc private func captureFromMenu() {
        // 等菜单完全收起后再冻结屏幕
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { CaptureController.shared.start() }
    }

    @objc func openSettings() {
        if settingsController == nil { settingsController = SettingsWindowController() }
        settingsController?.show()
    }

    private func showHotKeyConflict(_ s: Shortcut) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "快捷键 \(s.displayString) 注册失败"
        alert.informativeText = "它可能已被其它应用占用，请在设置中更换。"
        alert.addButton(withTitle: "打开设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn { openSettings() }
    }
}
