import AppKit
import Carbon.HIToolbox
import RailgunCore

/// 他のアプリでの入力を監視し、キーワードに続けて ⌃⏎ か ⌃⇧⏎（⌘⇧⏎ も同じ）が押されたらスニペットに置き換える。
/// 入力内容は末尾 100 文字をメモリに置くだけで、保存も送信もしない。
final class SnippetExpander {
    var snippets: () -> [Snippet] = { [] }
    var isPaused: () -> Bool = { false }
    /// submits は、貼り付けた後に Enter も入力するか（⌃⏎ なら true、⌃⇧⏎ なら false）
    var onExpand: (_ snippet: Snippet, _ submits: Bool) -> Void = { _, _ in }

    private var tracker = KeywordTracker()
    /// 展開を待っているスニペット。
    private(set) var pending: Snippet? { didSet { updateTrigger() } }
    /// 展開に使った ⏎ が、まだ押されているか
    private var isTriggerHeld = false { didSet { updateTrigger() } }
    /// ⌃⏎ と ⌃⇧⏎ を受け取り、他のアプリに渡さない。⌃⏎ は macOS の「コンテキストメニューを表示」と重なり、
    /// 通常のホットキーでは受け取れない。他のアプリのキー操作を奪わないよう、必要な間だけ有効にする
    private var triggerTap: CFMachPort?
    private var triggerSource: CFRunLoopSource?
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
        if let triggerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), triggerSource, .commonModes) }
        if let triggerTap { CFMachPortInvalidate(triggerTap) }
        source = nil
        tap = nil
        triggerSource = nil
        triggerTap = nil
        isTriggerHeld = false
        reset()
    }

    private func updateTrigger() {
        guard let triggerTap else { return }
        let isNeeded = pending != nil || isTriggerHeld
        if CGEvent.tapIsEnabled(tap: triggerTap) != isNeeded { CGEvent.tapEnable(tap: triggerTap, enable: isNeeded) }
    }

    private func reset() {
        tracker.reset()
        pending = nil
    }

    fileprivate enum Trigger: Sendable {
        case press(submits: Bool, isRepeat: Bool)
        case release
    }

    /// 他のアプリに渡さず、ここで使うなら true。
    fileprivate func handle(_ trigger: Trigger) -> Bool {
        switch trigger {
        case .press(_, isRepeat: true):
            // 押し続けたときの 2 回目以降で、メニューなどが開かないようにする
            return isTriggerHeld
        case .press(let submits, isRepeat: false):
            isTriggerHeld = false
            guard let snippet = pending, !isPaused() else { return false }
            isTriggerHeld = true
            reset()
            onExpand(snippet, submits)
            return true
        case .release:
            defer { isTriggerHeld = false }
            return isTriggerHeld
        }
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

        triggerTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue),
            callback: snippetTriggerCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let triggerTap {
            triggerSource = CFMachPortCreateRunLoopSource(nil, triggerTap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), triggerSource, .commonModes)
        }
        updateTrigger()
        return true
    }

    fileprivate enum Input: Sendable {
        case tapDisabled
        case reset
        case deleteBackward
        case text(String)
    }

    fileprivate func handle(_ input: Input) {
        switch input {
        case .tapDisabled:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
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

/// 展開のキーなら nil を返し、他のアプリやシステムに渡さない。
nonisolated func snippetTriggerCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent, context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let passthrough = Unmanaged.passUnretained(event)
    guard let context, type == .keyDown || type == .keyUp,
          event.getIntegerValueField(.eventSourceUserData) != Paster.eventMarker,
          [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.getIntegerValueField(.keyboardEventKeycode)))
    else { return passthrough }

    let trigger: SnippetExpander.Trigger
    if type == .keyUp {
        trigger = .release
    } else {
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        switch event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) {
        case .maskControl: trigger = .press(submits: true, isRepeat: isRepeat)
        case [.maskControl, .maskShift], [.maskCommand, .maskShift]: trigger = .press(submits: false, isRepeat: isRepeat)
        default: return passthrough
        }
    }
    let address = UInt(bitPattern: context)
    let isConsumed = MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
        return Unmanaged<SnippetExpander>.fromOpaque(pointer).takeUnretainedValue().handle(trigger)
    }
    return isConsumed ? nil : passthrough
}
