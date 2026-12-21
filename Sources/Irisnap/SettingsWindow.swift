import AppKit
import ServiceManagement

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let recorder = ShortcutRecorder()
    private let launchCheckbox = NSButton(checkboxWithTitle: "登录时自动启动", target: nil, action: nil)
    private let permissionLabel = NSTextField(labelWithString: "")
    private let permissionButton = NSButton(title: "打开系统设置", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Irisnap 设置"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    func windowWillClose(_ notification: Notification) { recorder.stopRecording() }

    private func buildUI() {
        recorder.shortcut = HotKeyManager.shared.current ?? Shortcut.load()
        recorder.onChange = { [weak self] s in self?.apply(s) }

        launchCheckbox.target = self
        launchCheckbox.action = #selector(toggleLaunchAtLogin)
        permissionButton.target = self
        permissionButton.action = #selector(openPermission)
        permissionButton.bezelStyle = .rounded

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 11)

        let tips = NSTextField(wrappingLabelWithString:
            "拖拽圈选区域，单击选中窗口，双击截取整个屏幕。\n回车 / 双击选区 / ⌘C 完成并复制；Esc 或右键取消。")
        tips.textColor = .secondaryLabelColor
        tips.font = .systemFont(ofSize: 11)

        let permissionRow = NSStackView(views: [permissionLabel, permissionButton])
        permissionRow.spacing = 8

        let grid = NSGridView(views: [
            [label("截图快捷键："), recorder],
            [NSGridCell.emptyContentView, statusLabel],
            [label("启动："), launchCheckbox],
            [label("屏幕录制权限："), permissionRow],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        recorder.widthAnchor.constraint(equalToConstant: 160).isActive = true

        let stack = NSStackView(views: [grid, tips])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tips.widthAnchor.constraint(equalToConstant: 380),
        ])
        window?.contentView = content
    }

    private func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }

    private func refresh() {
        launchCheckbox.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let granted = Permission.hasScreenCapture
        permissionLabel.stringValue = granted ? "✅ 已授权" : "⚠️ 未授权"
        permissionButton.isHidden = granted
        if let current = HotKeyManager.shared.current, !recorder.isRecording {
            recorder.shortcut = current
        }
    }

    private func apply(_ s: Shortcut) {
        let previous = HotKeyManager.shared.current
        if HotKeyManager.shared.register(s) {
            s.save()
            statusLabel.stringValue = "已设置为 \(s.displayString)"
            statusLabel.textColor = .secondaryLabelColor
        } else {
            if let previous { HotKeyManager.shared.register(previous) }
            recorder.shortcut = previous ?? s
            statusLabel.stringValue = "\(s.displayString) 已被占用，请换一个"
            statusLabel.textColor = .systemRed
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if launchCheckbox.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "设置开机启动失败"
            alert.runModal()
        }
        refresh()
    }

    @objc private func openPermission() {
        CGRequestScreenCaptureAccess()
        Permission.openScreenCaptureSettings()
    }
}

/// 点击后进入录制状态，按下组合键即完成设置；Esc 取消录制
final class ShortcutRecorder: NSButton {
    var shortcut: Shortcut? { didSet { updateTitle() } }
    var onChange: ((Shortcut) -> Void)?
    private(set) var isRecording = false

    convenience init() {
        self.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(clicked)
        updateTitle()
    }

    override var acceptsFirstResponder: Bool { true }

    @objc private func clicked() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        isRecording = true
        MainActor.assumeIsolated { HotKeyManager.shared.pause() }
        window?.makeFirstResponder(self)
        title = "请按下快捷键…"
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        MainActor.assumeIsolated { HotKeyManager.shared.resume() }
        updateTitle()
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    private func updateTitle() {
        title = shortcut?.displayString ?? "点击设置"
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return super.flagsChanged(with: event) }
        let symbols = Shortcut.modifierSymbols(event.modifierFlags.intersection(Shortcut.relevantModifiers))
        title = symbols.isEmpty ? "请按下快捷键…" : symbols + "…"
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return super.keyDown(with: event) }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection(Shortcut.relevantModifiers)
        if event.keyCode == 53 && mods.isEmpty {  // Esc 取消
            stopRecording()
            return
        }
        let s = Shortcut(keyCode: UInt32(event.keyCode), modifiers: mods)
        guard s.isValid else {
            NSSound.beep()
            return
        }
        // 先恢复旧快捷键的状态，再交给上层注册新快捷键
        isRecording = false
        MainActor.assumeIsolated { HotKeyManager.shared.resume() }
        shortcut = s
        onChange?(s)
    }
}
