import AppKit
import Carbon.HIToolbox
import RailgunCore

/// 他のアプリでの入力を監視し、キーワードに続けて ⌃⏎ が押されたらスニペットに置き換える。
/// 入力内容は末尾 100 文字をメモリに置くだけで、保存も送信もしない。
final class SnippetExpander {
    var snippets: () -> [Snippet] = { [] }
    var isPaused: () -> Bool = { false }
    var onExpand: (Snippet) -> Void = { _ in }

    private var tracker = KeywordTracker()
    private let trigger = HotkeyCenter(signature: 0x5241_4958) // "RAIX"
    /// ⌃⏎ で展開するスニペット。他のアプリの ⌃⏎ を奪わないよう、これがある間だけホットキーを登録する
    private(set) var pending: Snippet? {
        didSet {
            guard (pending == nil) != (oldValue == nil) else { return }
            trigger.unregisterAll()
            guard pending != nil else { return }
            for keyCode in [kVK_Return, kVK_ANSI_KeypadEnter] {
                guard let hotkey = Hotkey(keyCode: UInt32(keyCode), modifiers: UInt32(controlKey)) else { continue }
                _ = trigger.register(hotkey) { [weak self] in self?.expand() }
            }
        }
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            isEnabled ? start() : stop()
        }
    }

    private func start() {
        if install() { return }
        // アクセシビリティ権限は起動後に許可されることがある
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.install() else { return }
                self.retryTimer?.invalidate()
                self.retryTimer = nil
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        reset()
    }

    private func reset() {
        tracker.reset()
        pending = nil
    }

    func expand() {
        guard let snippet = pending else { return }
        reset()
        if !isPaused() { onExpand(snippet) }
    }

    private func install() -> Bool {
        guard Paster.isTrusted else { return false }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: snippetTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate enum Input: Sendable {
        case tapDisabled
        case trigger
        case reset
        case deleteBackward
        case text(String)
    }

    fileprivate func handle(_ input: Input) {
        switch input {
        case .tapDisabled:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .trigger:
            // ホットキーとして届くので、ここでは一致した状態を保つだけにする
            break
        case .reset:
            reset()
        case .deleteBackward:
            tracker.deleteBackward()
            pending = tracker.match(in: snippets())
        case .text(let text):
            guard !isPaused(), !isComposingInputMethod else {
                reset()
                return
            }
            tracker.type(text)
            pending = tracker.match(in: snippets())
        }
    }

    /// ひらがな入力中のキーは変換前のローマ字なので対象にしない。
    private var isComposingInputMethod: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return false }
        return !CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }
}

nonisolated func snippetTapCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent, context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let passthrough = Unmanaged.passUnretained(event)
    guard let context, event.getIntegerValueField(.eventSourceUserData) != Paster.eventMarker else { return passthrough }

    let input: SnippetExpander.Input
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        input = .tapDisabled
    case .keyDown where event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) == .maskControl
        && [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.getIntegerValueField(.keyboardEventKeycode))):
        input = .trigger
    case .keyDown where !event.flags.isDisjoint(with: [.maskCommand, .maskControl]):
        input = .reset
    case .keyDown:
        switch event.getIntegerValueField(.keyboardEventKeycode) {
        case 51:
            input = .deleteBackward
        case 36, 48, 53, 76, 115...117, 119, 121, 123...126:
            // 改行・Tab・Esc・カーソル移動
            input = .reset
        default:
            var length = 0
            var characters = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &characters)
            input = .text(String(decoding: characters.prefix(length), as: UTF16.self))
        }
    default:
        input = .reset
    }
    let address = UInt(bitPattern: context)
    // メインの RunLoop に登録しているのでメインスレッドで届く
    MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
        Unmanaged<SnippetExpander>.fromOpaque(pointer).takeUnretainedValue().handle(input)
    }
    return passthrough
}
