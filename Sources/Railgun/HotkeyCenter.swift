import Carbon.HIToolbox
import RailgunCore

/// 他のアプリが最前面でも効くショートカット。Carbon の API は特別な権限を必要としない。
final class HotkeyCenter {
    private static let signature: OSType = 0x5241_494C // "RAIL"
    private var references: [EventHotKeyRef] = []
    private var handlers: [UInt32: () -> Void] = [:]

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotkeyCallback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    func unregisterAll() {
        references.forEach { UnregisterEventHotKey($0) }
        references = []
        handlers = [:]
    }

    /// 他のアプリと衝突しているなど、登録できなければ false を返す。
    func register(_ hotkey: Hotkey, handler: @escaping () -> Void) -> Bool {
        let id = UInt32(handlers.count + 1)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotkey.keyCode, hotkey.modifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references.append(reference)
        handlers[id] = handler
        return true
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }
}

private nonisolated func hotkeyCallback(
    _: EventHandlerCallRef?, event: EventRef?, context: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var hotkeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID)
    guard status == noErr else { return status }
    let id = hotkeyID.id
    let address = UInt(bitPattern: context)
    // Carbon のイベントはメインスレッドで届く
    MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
        Unmanaged<HotkeyCenter>.fromOpaque(pointer).takeUnretainedValue().fire(id)
    }
    return noErr
}
