import AppKit
import Carbon.HIToolbox
import RailgunCore

/// 他のアプリでの入力を監視し、キーワードに続けて ⌃⏎ か ⌃M が押されたらスニペットに置き換える。
/// 入力内容は末尾 100 文字をメモリに置くだけで、保存も送信もしない。
final class SnippetExpander {
    var snippets: () -> [Snippet] = { [] }
    var isPaused: () -> Bool = { false }
    var onExpand: (Snippet) -> Void = { _ in }

    private var tracker = KeywordTracker()
    private var tap: KeyTap?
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
        tap?.stop()
        tap = nil
        tracker.reset()
    }

    private func install() -> Bool {
        guard Paster.isTrusted else { return false }
        let tap = makeTap()
        guard tap.start() else { return false }
        self.tap = tap
        return true
    }

    /// 文字は待たせずに渡し、展開のキーだけは、先に届いた文字の処理が終わるのを待って判断する。
    /// どちらもメインキューに順に入るので、速く入力しても順番は入れ替わらない。
    func makeTap() -> KeyTap {
        KeyTap(
            onInput: { [weak self] input in
                DispatchQueue.main.async { self?.handle(input) }
            },
            onTrigger: { [weak self] in
                DispatchQueue.main.sync { self?.expand() ?? false }
            })
    }

    private func handle(_ input: KeyTap.Input) {
        switch input {
        case .reset:
            tracker.reset()
        case .deleteBackward:
            tracker.deleteBackward()
        case .text(let text, let time):
            guard !isPaused(), !isComposingInputMethod else {
                tracker.reset()
                return
            }
            tracker.type(text, at: time)
        }
    }

    /// キーワードの直後でなければ false を返し、キーを他のアプリに渡す。
    private func expand() -> Bool {
        defer { tracker.reset() }
        guard !isPaused(), let snippet = tracker.match(in: snippets()) else { return false }
        // キー入力を待たせないよう、貼り付けやフォームの表示は後で行う
        DispatchQueue.main.async { [weak self] in self?.onExpand(snippet) }
        return true
    }

    /// ひらがな入力中のキーは変換前のローマ字なので対象にしない。
    private var isComposingInputMethod: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return false }
        return !CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }
}

/// キー入力を、他のアプリやシステムより先に受け取る。
/// ⌃⏎ は macOS の「コンテキストメニューを表示」と重なり、通常のホットキーでは受け取れない。
/// メインスレッドが忙しくても他のアプリの入力を遅らせないよう、専用のスレッドで動かす。
/// 可変の状態は、start で始めたスレッド（テストでは呼び出し側）からだけ触る。
nonisolated final class KeyTap: @unchecked Sendable {
    enum Input: Sendable {
        case reset
        case deleteBackward
        case text(String, time: TimeInterval)
    }

    private let onInput: @Sendable (Input) -> Void
    private let onTrigger: @Sendable () -> Bool
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    /// 展開に使った ⏎ や M のうち、まだ押されているもの
    private var heldKeyCode: Int?

    init(onInput: @escaping @Sendable (Input) -> Void, onTrigger: @escaping @Sendable () -> Bool) {
        self.onInput = onInput
        self.onTrigger = onTrigger
    }

    func start() -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown]
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: types.reduce(0) { $0 | CGEventMask(1 << $1.rawValue) }, callback: keyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.port = port
        let isReady = DispatchSemaphore(value: 0)
        // コールバックに渡したポインターが無効にならないよう、スレッドが自分を保持する
        let thread = Thread { [self] in
            runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(nil, self.port, 0), .commonModes)
            isReady.signal()
            CFRunLoopRun()
        }
        thread.name = "Railgun.KeyTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        isReady.wait()
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func stop() {
        if let port { CFMachPortInvalidate(port) }
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    /// 他のアプリやシステムに渡さず、ここで使うなら true。
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // 止まっていた間の入力はわからないので、最初から数え直す
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            heldKeyCode = nil
            onInput(.reset)
            return false
        case .keyDown, .keyUp:
            guard event.getIntegerValueField(.eventSourceUserData) != Paster.eventMarker else { return false }
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if type == .keyUp {
                guard keyCode == heldKeyCode else { return false }
                heldKeyCode = nil
                return true
            }
            // 押し続けたときの 2 回目以降で、メニューなどが開かないようにする
            if keyCode == heldKeyCode, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
            heldKeyCode = nil
            return handleKeyDown(event, keyCode: keyCode)
        default:
            onInput(.reset)
            return false
        }
    }

    private func handleKeyDown(_ event: CGEvent, keyCode: Int) -> Bool {
        let flags = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let isReturn = keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter
        if flags == .maskControl, isReturn || keyCode == kVK_ANSI_M {
            guard onTrigger() else { return false }
            heldKeyCode = keyCode
            return true
        }
        guard flags.isDisjoint(with: [.maskCommand, .maskControl]) else {
            onInput(.reset)
            return false
        }
        switch keyCode {
        case 51:
            onInput(.deleteBackward)
        case kVK_Return, kVK_ANSI_KeypadEnter, 48, 53, 115...117, 119, 121, 123...126:
            // 改行・Tab・Esc・カーソル移動
            onInput(.reset)
        default:
            var length = 0
            var characters = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &characters)
            onInput(.text(
                String(decoding: characters.prefix(length), as: UTF16.self), time: ProcessInfo.processInfo.systemUptime))
        }
        return false
    }
}

private nonisolated func keyTapCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent, context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let passthrough = Unmanaged.passUnretained(event)
    guard let context else { return passthrough }
    return Unmanaged<KeyTap>.fromOpaque(context).takeUnretainedValue().handle(type, event) ? nil : passthrough
}
