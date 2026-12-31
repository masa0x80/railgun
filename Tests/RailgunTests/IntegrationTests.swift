import AppKit
import Carbon.HIToolbox
import RailgunCore
import Testing
@testable import Railgun

/// OS から C の関数として呼ばれる部分と、キー操作の割り当て。
@Suite(.serialized) struct IntegrationTests {
    @Test func hotkeyCallbackReachesHandler() throws {
        _ = NSApplication.shared
        let center = HotkeyCenter()
        defer { center.unregisterAll() }
        var fired = 0
        // 普段使われない組み合わせで登録する
        let hotkey = try #require(Hotkey("cmd+ctrl+option+shift+f12"))
        try #require(center.register(hotkey) { fired += 1 })

        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var id = EventHotKeyID(signature: 0x5241_494C, id: 1)
        SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(event, GetApplicationEventTarget())
        #expect(fired == 1)
    }

    @Test func keyTapExpandsKeywordAndIgnoresOwnEvents() throws {
        let expander = SnippetExpander()
        var expanded: [String] = []
        expander.snippets = { [Snippet(name: "sig", text: "x", keyword: ";s")] }
        expander.onExpand = { expanded.append($0.name + ($1 ? "⏎" : "")) }

        func send(_ text: String, keyCode: CGKeyCode = 0, flags: CGEventFlags = [], marked: Bool = false) throws {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
            event.flags = flags
            let characters = Array(text.utf16)
            event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            if marked { event.setIntegerValueField(.eventSourceUserData, value: Paster.eventMarker) }
            let proxy = try #require(OpaquePointer(bitPattern: 1))
            _ = snippetTapCallback(
                proxy, type: .keyDown, event: event, context: Unmanaged.passUnretained(expander).toOpaque())
        }
        try send(";", marked: true)
        try send("s")
        #expect(expanded.isEmpty)
        // 日本語入力がオンの環境では、仕様どおり展開されない
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)
        let isASCII = pointer.map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) } ?? true
        try send(";")
        try send("s")
        // キーワードだけでは展開せず、⌃⏎ か ⌃⇧⏎ を待つ
        #expect(expanded.isEmpty && (expander.pending != nil) == isASCII)
        // 展開のキーだけを受け取り、押し続けた分と離した分も他のアプリに渡さない
        func trigger(_ flags: CGEventFlags, isDown: Bool = true, isRepeat: Bool = false, marked: Bool = false) throws -> Bool {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: isDown))
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            if marked { event.setIntegerValueField(.eventSourceUserData, value: Paster.eventMarker) }
            let proxy = try #require(OpaquePointer(bitPattern: 1))
            return snippetTriggerCallback(
                proxy, type: isDown ? .keyDown : .keyUp, event: event,
                context: Unmanaged.passUnretained(expander).toOpaque()) == nil
        }
        #expect(try !trigger([]) && !trigger(.maskShift) && !trigger(.maskControl, marked: true))
        #expect(expanded.isEmpty)
        #expect(try trigger(.maskControl) == isASCII)
        #expect(try trigger(.maskControl, isRepeat: true) == isASCII)
        #expect(try !trigger([], marked: true))
        #expect(try trigger(.maskControl, isDown: false) == isASCII)
        // キーワードの直後でなければ、他のアプリの ⌃⏎ を奪わない
        #expect(try !trigger(.maskControl) && !trigger(.maskControl, isRepeat: true) && !trigger(.maskControl, isDown: false))
        #expect(expanded == (isASCII ? ["sig⏎"] : []) && expander.pending == nil)
        for flags in [[.maskControl, .maskShift], [.maskCommand, .maskShift]] as [CGEventFlags] {
            expanded = []
            try send(";")
            try send("s")
            #expect(try trigger(flags) == isASCII)
            #expect(expanded == (isASCII ? ["sig"] : []))
            #expect(try trigger([], isDown: false) == isASCII)
        }
        // 続けて別の文字や改行を入力したら、取りやめる
        for (text, keyCode) in [("x", 0), ("\r", 36)] as [(String, CGKeyCode)] {
            try send(";")
            try send("s")
            try send(text, keyCode: keyCode)
            #expect(expander.pending == nil)
        }
    }

    @Test func reopeningSelectsPreviousInput() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-show-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("c"), data: root.appendingPathComponent("d")))
        model.reloadFiles()
        let panel = LauncherPanel(model: model)
        defer { panel.orderOut(nil) }
        panel.show()
        try await Task.sleep(for: .milliseconds(300))
        model.query = "abc"
        try await Task.sleep(for: .milliseconds(200))
        panel.orderOut(nil)
        model.present()
        panel.show()
        try await Task.sleep(for: .milliseconds(200))
        let editor = try #require(panel.firstResponder as? NSTextView)
        #expect(editor.string == "abc")
        #expect(editor.selectedRange() == NSRange(location: 0, length: 3))
    }

    @Test func remembersMovedPosition() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("c"), data: root.appendingPathComponent("d")))
        let panel = LauncherPanel(model: model)
        panel.show()
        let initial = panel.frame.origin
        let moved = NSPoint(x: initial.x + 30, y: initial.y - 40)
        panel.setFrameOrigin(moved)
        panel.orderOut(nil)
        panel.show()
        #expect(panel.frame.origin == moved)
        panel.orderOut(nil)

        // 再起動しても覚えている
        let restarted = LauncherPanel(model: model)
        restarted.show()
        #expect(restarted.frame.origin == moved)
        restarted.resetPosition()
        #expect(restarted.frame.origin == initial)
        restarted.orderOut(nil)
    }

    @Test func findsScreenWithDock() {
        let left = NSRect(x: 0, y: 0, width: 1000, height: 800), right = NSRect(x: 1000, y: -200, width: 1600, height: 1000)
        func area(_ frame: NSRect, _ minX: CGFloat = 0, _ maxX: CGFloat = 0, _ minY: CGFloat = 0) -> (NSRect, NSRect) {
            (frame, NSRect(x: frame.minX + minX, y: frame.minY + minY,
                           width: frame.width - minX - maxX, height: frame.height - minY - 30))
        }
        #expect(NSScreen.dockIndex(areas: [area(left), area(right, 0, 0, 70)]) == 1)
        #expect(NSScreen.dockIndex(areas: [area(left, 70), area(right)]) == 0)
        #expect(NSScreen.dockIndex(areas: [area(left), area(right, 0, 70)]) == 1)
        // 自動的に隠しているとき
        #expect(NSScreen.dockIndex(areas: [area(left), area(right)]) == nil)
        #expect(NSScreen.dockIndex(displays: [left, right], dockWindows: [right]) == 1)
        #expect(NSScreen.dockIndex(displays: [left, right], dockWindows: []) == nil)
        #expect(NSScreen.withDock != nil)
    }

    /// 実際のウインドウで、Tab と文字入力が引数の欄に届くか確かめる。
    @Test func typesIntoArgumentFields() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-args-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("c"), data: root.appendingPathComponent("d")))
        model.reloadFiles()
        let script = """
            # [railgun]
            # title = "Args"
            # arguments = [{ placeholder = "Name" }, { placeholder = "Lang", choices = ["a", "b"] }]
            """
        model.scripts = [try #require(try ScriptCommand(file: root.appendingPathComponent("args.sh"), source: script))]
        let panel = LauncherPanel(model: model)
        defer { panel.orderOut(nil) }
        panel.show()
        model.query = "args"
        try await Task.sleep(for: .milliseconds(300))

        func press(_ keyCode: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = []) throws {
            #expect(panel.handle(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))))
        }
        func wait(until condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        }
        func editor() -> NSTextView? { panel.firstResponder as? NSTextView }

        try press(48)
        try await wait { editor()?.string == "" }
        try #require(editor()).insertText("世界", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { model.argumentValue(at: 0) == "世界" }
        #expect(model.argumentValue(at: 0) == "世界" && model.query == "args")

        try press(48)
        try await wait { editor() == nil }
        #expect(model.focusedField == .argument(1) && editor() == nil)
        try press(125)
        #expect(model.argumentValue(at: 1) == "b")

        try press(48)
        try await wait { editor()?.string == "args" }
        #expect(editor()?.string == "args")

        // スニペットの選択式の欄から文字の欄へ移ると、すぐに入力できる
        model.openInput(for: Snippet(name: "", text: "{?m=GET|POST} {?url}"), purpose: .copy)
        try await wait { editor() == nil }
        #expect(editor() == nil)
        try press(36)
        try await wait { editor() != nil }
        try #require(editor()).insertText("a.com", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { model.snippetValues["url"] == "a.com" }
        #expect(model.snippetValues == ["m": "GET", "url": "a.com"])

        // 予定などのフォームでも、⌃I で次の欄へ移る
        model.push(.snippetForm(.init(snippet: Snippet(name: "名前", text: "本文", keyword: ";k"), isNew: false)))
        try await wait { editor()?.string == "名前" }
        try press(34, "i", .control)
        try await wait { editor()?.string == ";k" }
        #expect(editor()?.string == ";k")
        try press(31, "o", .control)
        try await wait { editor()?.string == "名前" }
        #expect(editor()?.string == "名前")
    }

    @Test func panelHandlesKeys() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("c"), data: root.appendingPathComponent("d")))
        var hidden = false
        model.hide = { hidden = true }
        model.reloadFiles()
        let panel = LauncherPanel(model: model)

        func press(_ keyCode: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            panel.handle(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }
        #expect(try press(125, "", [.function, .numericPad]))
        #expect(model.selection == 1)
        #expect(try press(35, "p", .control))
        #expect(model.selection == 0)
        #expect(try !press(40, "k", .command) && !model.isShowingActions)
        #expect(try press(31, "o", .command))
        #expect(model.isShowingActions)
        #expect(try press(53))
        #expect(!model.isShowingActions && !hidden)
        #expect(try !press(0, "a"))
        #expect(try press(36))
        guard case .clipboard = model.screen else { Issue.record("クリップボード画面でない"); return }
        #expect(try press(51))
        #expect(model.stack.count == 1)
        #expect(try !press(17, "t", .command) && !press(40, "k", .control))
        model.present(.snippets)
        #expect(try press(17, "t", .command))
        guard case .snippetTags = model.screen else { Issue.record("タグの画面でない"); return }
        #expect(try press(17, "t", .command))
        try #"sig = { keyword = ";s", tags = ["git"], text = "x" }"#
            .write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(model.reloadFiles())
        #expect(try press(40, "k", .command) && model.showsKeywordsOnly && !model.isShowingActions)
        #expect(try press(40, "k", .command) && !model.showsKeywordsOnly)
        #expect(try press(31, "o", .command) && model.isShowingActions)
        #expect(try press(31, "o", .command) && !model.isShowingActions && !model.showsKeywordsOnly)
        model.snippetTag = "git"
        #expect(try press(51))
        #expect(model.snippetTag == nil && model.stack.count == 2)
        #expect(try press(51))
        #expect(model.stack.count == 1)

        // 一覧の ⌃I は、Tab と同じように続きの画面を開く
        model.present(.root)
        model.selection = 0
        #expect(try press(34, "i", .control))
        #expect(model.stack.count == 2)
        model.pop()

        // 選択式の欄は矢印で切り替え、⏎ と Tab で移る
        model.openInput(for: Snippet(name: "", text: "{?m=GET|POST|PUT} {?url}"), purpose: .copy)
        #expect(try press(125, "", [.function, .numericPad]))
        #expect(model.snippetValues["m"] == "POST")
        #expect(try press(126) && press(123))
        #expect(model.snippetValues["m"] == "PUT")
        #expect(try press(36))
        #expect(model.focusedPlaceholder == "url")
        #expect(try !press(125) && !press(36))
        #expect(try press(48) && model.focusedPlaceholder == "m")
        #expect(try press(48, "", .shift) && model.focusedPlaceholder == "url")
        #expect(try press(34, "i", .control) && model.focusedPlaceholder == "m")
        #expect(try press(34, "I", [.control, .shift]) && model.focusedPlaceholder == "url")
        #expect(try press(31, "o", .control) && model.focusedPlaceholder == "m")
        #expect(try press(31, "o", .control) && model.focusedPlaceholder == "url")
        model.advanceSnippetInput()
        guard case .snippetInput = model.screen else { Issue.record("空のまま確定した"); return }
        model.pop()

        #expect(try press(53))
        #expect(hidden)
    }
}
