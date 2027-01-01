import Carbon.HIToolbox
import RailgunCore

/// 他のアプリが最前面でも効くショートカット。Carbon の API は特別な権限を必要としない。
final class HotkeyCenter {
    /// どの HotkeyCenter が登録したキーかを区別する
    private let signature: OSType
    private var references: [EventHotKeyRef] = []
    private var handlers: [UInt32: () -> Void] = [:]

    var isEmpty: Bool { references.isEmpty }

    init(signature: OSType = 0x5241_494C) { // "RAIL"
        self.signature = signature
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
            hotkey.keyCode, hotkey.modifiers, EventHotKeyID(signature: signature, id: id),
            GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references.append(reference)
        handlers[id] = handler
        return true
    }

    /// 自分が登録したキーでなければ false を返す。
    fileprivate func fire(_ id: UInt32, signature: OSType) -> Bool {
        guard signature == self.signature, let handler = handlers[id] else { return false }
        handler()
        return true
    }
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
    let (id, signature) = (hotkeyID.id, hotkeyID.signature)
    let address = UInt(bitPattern: context)
    // Carbon のイベントはメインスレッドで届く
    let isHandled = MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
        return Unmanaged<HotkeyCenter>.fromOpaque(pointer).takeUnretainedValue().fire(id, signature: signature)
    }
    return isHandled ? noErr : OSStatus(eventNotHandledErr)
}
