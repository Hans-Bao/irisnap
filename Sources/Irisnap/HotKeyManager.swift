import AppKit
import Carbon.HIToolbox

/// 基于 Carbon RegisterEventHotKey 的全局快捷键，无需辅助功能权限。
@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()

    var onTrigger: (() -> Void)?
    private(set) var current: Shortcut?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerInstalled = false

    private init() {}

    /// 注册快捷键，成功返回 true。失败时不会保留旧的注册。
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        unregister()
        installHandlerIfNeeded()
        let id = EventHotKeyID(signature: OSType(0x4952_4953) /* 'IRIS' */, id: 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKeyRef = ref
        current = shortcut
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        current = nil
    }

    /// 录制新快捷键时临时暂停，避免当前快捷键被全局拦截
    private var pausedShortcut: Shortcut?
    func pause() {
        guard hotKeyRef != nil else { return }
        pausedShortcut = current
        unregister()
    }

    func resume() {
        if let s = pausedShortcut { register(s) }
        pausedShortcut = nil
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyEventHandler, 1, &spec, nil, nil)
        handlerInstalled = true
    }

    fileprivate func fire() { onTrigger?() }
}

private func hotKeyEventHandler(
    _ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    Task { @MainActor in HotKeyManager.shared.fire() }
    return noErr
}
