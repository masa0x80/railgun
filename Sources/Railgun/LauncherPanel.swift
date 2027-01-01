import AppKit
import RailgunCore
import SwiftUI

/// 他のアプリを最前面に残したまま入力を受け取るパネル。
/// 元のアプリが最前面のままなので、閉じた直後にそこへ貼り付けられる。
final class LauncherPanel: NSPanel {
    static let size = NSSize(width: 920, height: 600)

    /// 指定すると、開いている間だけ英字の入力に切り替える
    var inputSource: InputSourceSwitcher?

    /// ⌃⌘D は macOS の「調べる」と重なり、keyDown では届かない。
    /// 指定すると、一覧を表示している間だけホットキーとして受け取る
    var lookUpKey: HotkeyCenter?

    private let model: LauncherModel
    private var keyMonitor: Any?

    /// 既定の位置からのずれ。別のディスプレイへ動かしても、次はドックのあるディスプレイの似た位置に出る。
    private struct Offset: Codable {
        var x: CGFloat = 0
        var y: CGFloat = 0
    }
    private var offset: Offset
    /// 最後にプログラムから置いた位置。これと違えば利用者が動かしたとわかる
    private var placedOrigin: NSPoint?

    init(model: LauncherModel) {
        self.model = model
        offset = (try? JSONFile.read(Offset.self, from: model.paths.windowFile)) ?? Offset()
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size).insetBy(dx: -shadowMargin, dy: -shadowMargin),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = NSHostingView(rootView: LauncherView(model: model).padding(shadowMargin))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self else { return event }
            return self.handle(event) ? nil : event
        }
        observeScreen()
    }

    override var canBecomeKey: Bool { true }

    func show() {
        // すでに表示中なら、利用者が動かした位置のままにする
        let isOpening = !isVisible
        if isOpening { place() }
        makeKeyAndOrderFront(nil)
        if isOpening { inputSource?.useASCII() }
        updateLookUpKey()
        // 前回の入力を選択しておき、そのまま打てば置き換わるようにする
        if model.isList, let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            editor.selectAll(nil)
        }
    }

    private static func defaultOrigin(in area: NSRect) -> NSPoint {
        NSPoint(
            x: area.midX - size.width / 2 - shadowMargin,
            y: area.minY + (area.height - size.height) * 0.65 - shadowMargin)
    }

    private func place() {
        guard let area = NSScreen.withDock?.visibleFrame else { return }
        let base = Self.defaultOrigin(in: area)
        // 画面の大きさが変わっても、はみ出して操作できなくならないようにする
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(value, max(low, high))) }
        setFrameOrigin(NSPoint(
            x: clamp(base.x + offset.x, area.minX - shadowMargin, area.maxX + shadowMargin - frame.width),
            y: clamp(base.y + offset.y, area.minY - shadowMargin, area.maxY + shadowMargin - frame.height)))
        placedOrigin = frame.origin
    }

    func resetPosition() {
        offset = Offset()
        try? FileManager.default.removeItem(at: model.paths.windowFile)
        place()
    }

    override func orderOut(_ sender: Any?) {
        model.stopRecordingHotkey()
        if isVisible, let placedOrigin, placedOrigin != frame.origin, let area = screen?.visibleFrame {
            let base = Self.defaultOrigin(in: area)
            offset = Offset(x: frame.origin.x - base.x, y: frame.origin.y - base.y)
            self.placedOrigin = frame.origin
            try? JSONFile.write(offset, to: model.paths.windowFile)
        }
        inputSource?.restore()
        super.orderOut(sender)
        updateLookUpKey()
    }

    override func resignKey() {
        super.resignKey()
        orderOut(nil)
    }

    // MARK: - キー操作

    private func observeScreen() {
        withObservationTracking {
            _ = model.isList
        } onChange: { [weak self] in
            // 変わる直前に呼ばれるので、変わった後に確かめる
            Task { @MainActor in
                self?.updateLookUpKey()
                self?.observeScreen()
            }
        }
    }

    /// フォームなどでは「調べる」を使えるように、一覧のときだけ登録する。
    private func updateLookUpKey() {
        guard let lookUpKey, lookUpKey.isEmpty == (isVisible && model.isList) else { return }
        lookUpKey.unregisterAll()
        guard isVisible, model.isList, let hotkey = Hotkey("ctrl+cmd+d") else { return }
        _ = lookUpKey.register(hotkey) { [weak self] in self?.model.previewScroll.halfPages += 1 }
    }

    func handle(_ event: NSEvent) -> Bool {
        if model.isRecordingHotkey {
            let modifiers: [(NSEvent.ModifierFlags, UInt32)] = [
                (.command, 0x0100), (.shift, 0x0200), (.option, 0x0800), (.control, 0x1000),
            ]
            model.recordHotkey(
                keyCode: UInt32(event.keyCode),
                modifiers: modifiers.reduce(0) { event.modifierFlags.contains($1.0) ? $0 | $1.1 : $0 })
            return true
        }
        // 日本語入力の変換中は、Enter・矢印・Esc を IME に任せる
        if let editor = firstResponder as? NSTextView, editor.hasMarkedText() { return false }

        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased().first

        if let tab = Self.tabEvent(from: event, key: key, flags: flags) {
            // 自分で処理しない画面では、本物の Tab と同じように入力欄へ渡す
            if !handle(tab) { sendEvent(tab) }
            return true
        }
        if event.keyCode == 53 {
            model.escape()
            return true
        }
        if flags == .command, let key, handleCommand(key, keyCode: event.keyCode) { return true }
        if case .snippetInput = model.screen { return handleSnippetInput(event.keyCode, flags) }
        guard model.isList else { return false }

        switch (event.keyCode, flags.subtracting(.shift)) {
        case (48, []): return model.moveFocus(flags == .shift ? -1 : 1) || (flags.isEmpty && model.openNextScreen())
        case (126, []) where !model.isShowingActions && model.moveChoice(-1): break
        case (125, []) where !model.isShowingActions && model.moveChoice(1): break
        case (126, []): model.moveSelection(-1)
        case (125, []): model.moveSelection(1)
        case (36, []), (76, []): model.submit()
        case (51, []) where isInEmptyArgument: model.focusedField = .query
        case (51, []) where model.query.isEmpty && model.stack.count > 1 && !event.isARepeat: model.goBack()
        case (_, .control) where key == "p": model.moveSelection(-1)
        case (_, .control) where key == "n": model.moveSelection(1)
        case (_, .control) where key == "u": model.moveHalfPage(-1)
        case (_, .control) where key == "d": model.moveHalfPage(1)
        case (_, [.command, .control]) where key == "k": model.previewScroll.steps -= 1
        case (_, [.command, .control]) where key == "j": model.previewScroll.steps += 1
        case (_, [.command, .control]) where key == "u": model.previewScroll.halfPages -= 1
        // 「調べる」をオフにしていれば、ここに届く
        case (_, [.command, .control]) where key == "d": model.previewScroll.halfPages += 1
        default: return false
        }
        return true
    }

    /// ⌃I を Tab に、⌃O と ⌃⇧I を ⇧Tab に置き換える。それ以外のキーなら nil。
    private static func tabEvent(from event: NSEvent, key: Character?, flags: NSEvent.ModifierFlags) -> NSEvent? {
        let isBackward: Bool
        switch (key, flags) {
        case ("i", .control): isBackward = false
        case ("o", .control), ("i", [.control, .shift]): isBackward = true
        default: return nil
        }
        let characters = isBackward ? "\u{19}" : "\t"
        return NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: isBackward ? .shift : [],
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: event.isARepeat, keyCode: 48)
    }

    /// 選択式の欄は文字を受け取らないので、移動や決定のキーもここで処理する。
    private func handleSnippetInput(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        switch (keyCode, flags) {
        case (48, []): model.moveSnippetField(1)
        case (48, .shift): model.moveSnippetField(-1)
        case (126, []), (123, []): return model.moveSnippetChoice(-1)
        case (125, []), (124, []): return model.moveSnippetChoice(1)
        case (36, []) where model.focusedChoices != nil, (76, []) where model.focusedChoices != nil: model.advanceSnippetInput()
        default: return false
        }
        return true
    }

    /// 空の引数の欄で Delete を押したら検索欄に戻る。
    private var isInEmptyArgument: Bool {
        if case .argument(let index) = model.focusedField { model.argumentValue(at: index).isEmpty } else { false }
    }

    private func handleCommand(_ key: Character, keyCode: UInt16) -> Bool {
        if model.isList {
            if keyCode == 36 || keyCode == 76 {
                model.performAction(at: 1)
                return true
            }
            if key == "o" {
                model.toggleActions()
                return true
            }
            if key == "k", model.toggleKeywordFilter() { return true }
            if key == "t", model.toggleSnippetTags() { return true }
            if model.performShortcut(key) { return true }
            if key == "z", model.undoChange() { return true }
        }
        if case .scriptOutput = model.screen, key == "c", !hasSelectedText {
            model.copyScriptOutput()
            return true
        }
        // メニューバーを持たないアプリなので、編集のショートカットを自分で配送する
        let selector: Selector? = switch key {
        case "a": #selector(NSText.selectAll(_:))
        case "c": #selector(NSText.copy(_:))
        case "x": #selector(NSText.cut(_:))
        case "v": #selector(NSText.paste(_:))
        case "z": Selector(("undo:"))
        default: nil
        }
        guard let selector else { return false }
        return firstResponder?.tryToPerform(selector, with: nil) ?? false
    }

    private var hasSelectedText: Bool { ((firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0 }
}
