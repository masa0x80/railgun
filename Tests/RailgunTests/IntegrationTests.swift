import AppKit
import Carbon.HIToolbox
import JavaScriptCore
import RailgunCore
import Synchronization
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

    @Test func keyTapExpandsKeywordAndIgnoresOwnEvents() async throws {
        let expander = SnippetExpander()
        var expanded: [String] = []
        expander.snippets = { [Snippet(name: "sig", text: "x", keyword: ";s")] }
        expander.onExpand = { expanded.append($0.name) }
        let tap = expander.makeTap()

        // 実際と同じように、メインとは別のスレッドから続けて届ける。戻り値は、他のアプリに渡さなかったか
        func send(_ keys: Key...) async -> [Bool] {
            await Task.detached { keys.map { $0.send(to: tap) } }.value
        }
        let keyword = (Key(text: ";"), Key(text: "s"))
        let controlReturn = Key(keyCode: 36, flags: .maskControl)
        let returnUp = Key(keyCode: 36, isDown: false)
        // 日本語入力がオンの環境では、仕様どおり展開されない
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)
        let isASCII = pointer.map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) } ?? true

        // キーワードだけでは展開しない。自分で送ったキーは数えない
        #expect(await send(keyword.0, keyword.1) == [false, false] && expanded.isEmpty)
        #expect(await send(Key(keyCode: 36), Key(text: ";", isMarked: true), keyword.1, controlReturn) == [false, false, false, false])
        #expect(expanded.isEmpty)

        // 押し続けた分と離した分も、他のアプリに渡さない
        #expect(await send(
            keyword.0, keyword.1, controlReturn, Key(keyCode: 36, flags: .maskControl, isRepeat: true),
            Key(keyCode: 36, isMarked: true), returnUp) == [false, false, isASCII, isASCII, false, isASCII])
        #expect(expanded == (isASCII ? ["sig"] : []))
        // キーワードの直後でなければ、他のアプリの ⌃⏎ を奪わない
        #expect(await send(controlReturn, returnUp) == [false, false])

        // ⌃M も同じ。⇧ を付けたものは使わない
        expanded = []
        let mUp = Key(keyCode: 46, isDown: false)
        #expect(await send(keyword.0, keyword.1, Key(keyCode: 46, flags: .maskControl), mUp) == [false, false, isASCII, isASCII])
        #expect(expanded == (isASCII ? ["sig"] : []))
        #expect(await send(Key(keyCode: 46, flags: .maskControl), mUp) == [false, false])
        for keyCode in [36, 46] as [CGKeyCode] {
            for flags in [[.maskControl, .maskShift], [.maskCommand, .maskShift]] as [CGEventFlags] {
                #expect(await send(keyword.0, keyword.1, Key(keyCode: keyCode, flags: flags)).last == false)
            }
        }

        // メインスレッドが忙しい間に速く入力しても、取りこぼさない
        expanded = []
        let fast = Task.detached { [keyword.0, keyword.1, controlReturn, returnUp].map { $0.send(to: tap) } }
        usleep(200_000)
        #expect(await fast.value == [false, false, isASCII, isASCII] && expanded == (isASCII ? ["sig"] : []))

        // 続けて別の文字や改行を入力したら、取りやめる
        expanded = []
        for key in [Key(text: "x"), Key(keyCode: 36), Key(keyCode: 123)] {
            #expect(await send(keyword.0, keyword.1, key, controlReturn).allSatisfy { !$0 })
        }
        #expect(await send(keyword.0, Key(text: "x"), Key(keyCode: 51), keyword.1, controlReturn).last == isASCII)
        #expect(expanded == (isASCII ? ["sig"] : []))
    }

    @Test func watchesFilesThroughLinksAndReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-watch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (config, dotfiles) = (root.appendingPathComponent("config"), root.appendingPathComponent("dotfiles"))
        for folder in [config, dotfiles] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let (link, plain) = (config.appendingPathComponent("a.toml"), config.appendingPathComponent("b.toml"))
        let targets = ["1", "2"].map { dotfiles.appendingPathComponent($0 + ".toml") }
        for target in targets { try "x".write(to: target, atomically: true, encoding: .utf8) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: targets[0])
        try await Task.sleep(for: .milliseconds(500))

        var count = 0
        let watcher = FileWatcher { count += 1 }
        watcher.watch([link, plain])
        func expectChange(_ comment: Comment, _ change: () throws -> Void) async throws {
            try await Task.sleep(for: .milliseconds(500))
            count = 0
            try change()
            for _ in 0..<60 where count == 0 { try await Task.sleep(for: .milliseconds(50)) }
            #expect(count > 0, comment)
        }
        try await expectChange("リンク先を置き換えて保存") { try "y".write(to: targets[0], atomically: true, encoding: .utf8) }
        try await expectChange("リンク先に上書き") { try "z".write(to: targets[0], atomically: false, encoding: .utf8) }
        try await expectChange("新しく作成") { try "x".write(to: plain, atomically: true, encoding: .utf8) }
        try await expectChange("リンクの張り替え") {
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: targets[1])
        }
        try await expectChange("削除") { try FileManager.default.removeItem(at: plain) }
        // 同じフォルダーにある、関係のないファイルでは知らせない
        try await Task.sleep(for: .milliseconds(500))
        count = 0
        try "x".write(to: config.appendingPathComponent("other"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(800))
        #expect(count == 0)
    }

    /// 入力行の内容（右側があれば「左側^右側」）とキーの処理を渡し、結果の「左側^右側」を調べる。zle の動作は関数で代用する。
    @Test func zshWidgetsExpandKeywords() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-keywords-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let snippets = [
            ("gst", "git status"), ("ga", "git add {cursor}"), ("w", "x {cursor} y"), ("b", "bookmark"), ("gc!", "git commit --amend"), ("df", "df -h"),
            ("G", "| rg {cursor}"), ("N2", "2>/dev/null"), ("GH", "$(git fzf)"),
            ("br", "git switch -c {?name}"), ("off", "x {?a=1} {?b} z"),
        ].map { Snippet(name: $0.0, text: $0.1, keyword: $0.0) }
        try ShellKeywords.text(for: snippets).write(to: file, atomically: true, encoding: .utf8)
        let commonCases: [(key: String, line: String, expected: String)] = [
            ("accept-line", "gst", "git status^ RUN"), ("accept-line", "ga", "git add ^"), ("accept-line", "w", "x ^ y"),
            ("accept-line", "gc!", "git commit --amend^ RUN"), ("accept-line", "foo", "foo^ RUN"), ("accept-line", "", "^ RUN"),
            ("accept-line", "git switch b", "git switch b^ RUN"), ("accept-line", "cd x && gst", "cd x && git status^ RUN"),
            ("accept-line", "echo $(gst", "echo $(gst^ RUN"), ("accept-line", "ls N2", "ls 2>/dev/null^ RUN"),
            ("accept-line", "git show GH", "git show $(git fzf)^ RUN"), ("accept-line", "G", "G^ RUN"),
            ("accept-line", "echo \"a N2", "echo \"a N2^ RUN"), ("accept-line", "# a N2", "# a N2^ RUN"), ("accept-line", "gst ", "git status ^ RUN"),
            ("space", "gst", "git status ^"), ("space", "ga", "git add ^"), ("space", "ls G", "ls | rg ^"), ("space", "ls b", "ls b ^"),
            ("literal-space", "gst", "gst ^"), ("expand", "gst", "git status^"), ("expand", "foo", "foo^ RUN"),
            // 先に引数を入力して行頭に戻ったときなど、カーソルの右に文字がある場合
            ("space", "gst^.", "git status ^."), ("space", "ga^.", "git add ^."), ("space", "w^.", "x ^ y ."), ("space", "w^ .", "x ^ y ."),
            ("space", "ls b^.", "ls b ^."), ("accept-line", "gst^.", "gst^. RUN"), ("literal-space", "gst^.", "gst ^."),
            // カーソルから離れたキーワードも、確定するときに展開する
            ("accept-line", "gst .", "git status .^ RUN"), ("accept-line", "gst^ .", "git status^ . RUN"), ("accept-line", "^gst .", "^git status . RUN"),
            ("accept-line", "gst a^b", "git status a^b RUN"), ("accept-line", "gst . && gst x", "git status . && git status x^ RUN"),
            ("accept-line", "ga .", "git add ^."), ("accept-line", "echo gst .", "echo gst .^ RUN"), ("accept-line", "echo 'x; gst .'", "echo 'x; gst .'^ RUN"),
            ("accept-line", "gst() { x }", "gst() { x }^ RUN"), ("accept-line", "ls # gst .", "ls # gst .^ RUN"), ("expand", "gst .", "git status .^"),
            // 展開した結果や、展開しないと決めたものは、もう展開しない
            ("space+accept-line", "df", "df -h ^ RUN"), ("accept-line", "df", "df -h^ RUN"), ("accept-line", "df .", "df -h .^ RUN"),
            ("literal-space+accept-line", "gst^.", "gst ^. RUN"),
        ]
        // フォームを開けたら（ここでは br だけ）、入力行はそのまま残す。開けなければカーソルを置く
        let formCases: [(key: String, line: String, expected: String)] = [
            ("space", "br", "br^"), ("accept-line", "cd x && br", "cd x && br^"), ("expand", "br", "br^"), ("space", "ls br", "ls br ^"),
            ("space", "off", "x 1 ^ z"), ("accept-line", "off", "x 1 ^ z"),
            ("space", "br^.", "br^ ."), ("accept-line", "br .", "br^ ."), ("space", "off^.", "x 1 ^ z ."),
        ]
        let cases = commonCases + formCases
        let script = """
            source $1 || exit 1; shift
            zle() { case $1 in accept-line) run=' RUN';; self-insert) LBUFFER+=' ';; esac }
            for key line in "$@"; do
              CONTEXT=start LBUFFER=${line%%^*} RBUFFER= run=
              [[ $line == *^* ]] && RBUFFER=${line#*^}
              _railgun_reset
              for name in ${(s:+:)key}; do railgun-$name; done
              print -r -- "$LBUFFER^$RBUFFER$run"
            done
            """
        let command = file.appendingPathExtension("sh")
        defer { try? FileManager.default.removeItem(at: command) }
        try "#!/bin/sh\n[ \"$1 $2\" = '--request-input br' ]\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let widget = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/railgun.zsh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", script, "zsh", widget.standardizedFileURL.path] + cases.flatMap { [$0.key, $0.line] }
        process.environment = ["RAILGUN_KEYWORDS": file.path, "RAILGUN_COMMAND": command.path, "LANG": "ja_JP.UTF-8"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0 && lines.count == cases.count)
        for (line, test) in zip(lines, cases) { #expect(line == test.expected, "\(test.key): \(test.line)") }
    }

    @Test func inputRequestReachesListener() async {
        let name = "railgun-test-\(UUID().uuidString)"
        #expect(await !Task.detached { InputRequest.send("br", to: name) }.value)
        InputRequest.listen(on: name) { $0 == "あ!" }
        #expect(await Task.detached { InputRequest.send("あ!", to: name) }.value)
        #expect(await !Task.detached { InputRequest.send("br", to: name) }.value)
    }

    nonisolated struct Key: Sendable {
        var text = ""
        var keyCode: CGKeyCode = 0
        var flags: CGEventFlags = []
        var isDown = true
        var isRepeat = false
        var isMarked = false

        func send(to tap: KeyTap) -> Bool {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) else { return false }
            event.flags = flags
            let characters = Array(text.utf16)
            if !characters.isEmpty { event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters) }
            event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            if isMarked { event.setIntegerValueField(.eventSourceUserData, value: Paster.eventMarker) }
            return tap.handle(isDown ? .keyDown : .keyUp, event)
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

    /// ⌃⌘D は、一覧を表示している間だけ受け取る。別の HotkeyCenter のキーとは混ざらない。
    @Test func lookUpKeyIsRegisteredOnlyForLists() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-lookup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("c"), data: root.appendingPathComponent("d")))
        model.reloadFiles()
        let (other, center) = (HotkeyCenter(signature: 1), HotkeyCenter(signature: 2))
        var otherCount = 0
        #expect(other.register(try #require(Hotkey("ctrl+opt+shift+cmd+f11")), handler: { otherCount += 1 }))
        defer { other.unregisterAll() }
        let panel = LauncherPanel(model: model)
        panel.lookUpKey = center
        defer { panel.orderOut(nil) }
        func wait(until condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        }
        func send(signature: OSType) -> OSStatus {
            var event: EventRef?
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
            var id = EventHotKeyID(signature: signature, id: 1)
            SetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            return SendEventToEventTarget(event, GetApplicationEventTarget())
        }

        #expect(center.isEmpty)
        panel.show()
        #expect(!center.isEmpty)
        #expect(send(signature: 2) == noErr && model.previewScroll.halfPages == 1 && otherCount == 0)
        #expect(send(signature: 1) == noErr && model.previewScroll.halfPages == 1 && otherCount == 1)
        model.push(.snippetForm(.init(snippet: Snippet(name: "", text: ""), isNew: true)))
        try await wait { center.isEmpty }
        #expect(center.isEmpty)
        model.pop()
        try await wait { !center.isEmpty }
        #expect(!center.isEmpty)
        panel.orderOut(nil)
        #expect(center.isEmpty)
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
        // 半ページの移動は、端で止まる
        #expect(try press(2, "d", .control))
        #expect(model.selection == min(4, model.items.count - 1))
        for _ in 0..<model.items.count { #expect(try press(2, "d", .control)) }
        #expect(model.selection == model.items.count - 1)
        for _ in 0..<model.items.count { #expect(try press(32, "u", .control)) }
        #expect(model.selection == 0)
        #expect(try press(38, "j", [.command, .control]) && model.previewScroll.steps == 1)
        #expect(try press(40, "k", [.command, .control]) && model.previewScroll.steps == 0)
        #expect(try press(2, "d", [.command, .control]) && model.previewScroll.halfPages == 1)
        #expect(try press(32, "u", [.command, .control]) && model.previewScroll.halfPages == 0 && model.selection == 0)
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

    /// 実際の入力ソースは変えずに、切り替えの順番だけを確かめる。
    @Test func usesASCIIInputWhileOpen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let panel = LauncherPanel(model: LauncherModel(paths: AppPaths(config: directory, data: directory)))
        let switcher = InputSourceSwitcher()
        var current = "japanese"
        switcher.current = { current }
        switcher.ascii = { "abc" }
        switcher.select = { current = $0 }
        panel.inputSource = switcher

        panel.show()
        #expect(current == "abc")
        panel.orderOut(nil)
        #expect(current == "japanese")

        // 開いている間に自分で切り替えたら、開き直しの操作でも閉じるときも変えない
        panel.show()
        current = "japanese"
        panel.show()
        #expect(current == "japanese")
        current = "other"
        panel.orderOut(nil)
        #expect(current == "other")

        // もともと英字なら、閉じたあとも英字のまま
        current = "abc"
        panel.show()
        panel.orderOut(nil)
        #expect(current == "abc")
    }

    /// ブラウザーの代わりを用意して、一覧の取り出しと、選んだタブの切り替えを確かめる。
    @Test func browserScriptListsAndShowsTabs() throws {
        let context = try #require(JSContext())
        context.evaluateScript("""
            const activated = []
            function makeWindow(id, tabs) {
                const list = tabs.map(tab => ({ ...tab }))
                for (const key of ["id", "title", "name", "url"]) {
                    Object.defineProperty(list, key, { value: () => tabs.map(tab => tab[key] ?? null) })
                }
                const front = Object.assign(() => ({ index: () => 1 }), { id: () => tabs[0].id, title: () => tabs[0].title, url: () => tabs[0].url })
                Object.defineProperty(front, "name", { value: () => tabs[0].name })
                return { id, tabs: list, mode: () => "normal", bounds: () => ({ x: 1, y: 2, width: 3, height: 4 }), activeTabIndex: () => 1, activeTab: front, currentTab: front, miniaturized: () => true, minimized: () => true }
            }
            const windows = [
                makeWindow(10, [{ id: "a", title: "A", name: "A", url: "https://a/" }]),
                { id: 11, get tabs() { throw new Error("タブなし") } },
                makeWindow(12, [{ id: "b", title: "B", name: "B", url: "https://b/" }, { id: "c", title: "", name: "", url: "https://c/" }]),
            ]
            const Application = id => ({
                windows: { id: () => windows.map(w => w.id), byId: id => windows.find(w => w.id === id) },
                activate: () => activated.push(id),
            })
            \(TabService.browserScript)
            """)
        func run(_ arguments: String...) -> String? {
            context.exception = nil
            return context.objectForKeyedSubscript("run").call(withArguments: [arguments])?.toString()
        }
        for (app, ids) in [("com.vivaldi.Vivaldi", ["a", "b", "c"]), ("com.apple.Safari", ["0", "0", "1"])] {
            let tabs = try JSONDecoder().decode([OpenTab].self, from: Data(#require(run(app, "list")).utf8))
            #expect(tabs.map(\.id) == ids && tabs.map(\.windowID) == ["10", "12", "12"])
            #expect(tabs.map(\.title) == ["A", "B", "https://c/"])
            #expect(tabs.map(\.isActive) == [true, true, false])
        }

        // 手前のウインドウで表示中のタブ。シークレットウインドウなら返さない
        for app in ["com.vivaldi.Vivaldi", "com.apple.Safari"] {
            let tab = try JSONDecoder().decode(OpenTab?.self, from: Data(#require(run(app, "active", "")).utf8))
            #expect(tab?.title == "A" && tab?.url == "https://a/" && tab?.windowID == "10")
            let other = try JSONDecoder().decode(OpenTab?.self, from: Data(#require(run(app, "active", "12")).utf8))
            #expect(other?.url == "https://b/" && other?.id == (app == "com.apple.Safari" ? "" : "b"))
            #expect(run(app, "active", "99") == "null")
            #expect(run(app, "active", "12")?.contains("\"bounds\":[1,2,3,4]") == true)
        }
        context.evaluateScript("windows[0].mode = () => 'incognito'")
        #expect(run("com.vivaldi.Vivaldi", "active", "") == "null")
        #expect(try JSONDecoder().decode(OpenTab?.self, from: Data("null".utf8)) == nil)

        #expect(context.evaluateScript("activated.length").toInt32() == 0)
        _ = run("com.vivaldi.Vivaldi", "show", "12", "c", "")
        #expect(context.evaluateScript("[windows[2].activeTabIndex, windows[2].index, windows[2].minimized, activated].join()").toString()
            == "2,1,false,com.vivaldi.Vivaldi")
        // Safari で並び順が変わっていても、URL で探し直す
        _ = run("com.apple.Safari", "show", "12", "0", "https://c/")
        #expect(context.evaluateScript("windows[2].currentTab === windows[2].tabs[1]").toBool())
        _ = run("com.apple.Safari", "show", "12", "0", "https://closed/")
        #expect(context.exception != nil)
    }

    @Test func reducesLargeImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func write(_ name: String, width: Int, height: Int) throws -> URL {
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let url = directory.appendingPathComponent(name)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
            return url
        }
        let large = try write("large.png", width: 2000, height: 1000)
        #expect(ImageCache.image(large, size: .preview)?.size == NSSize(width: 976, height: 488))
        #expect(ImageCache.image(large, size: .icon)?.size == NSSize(width: 78, height: 39))
        #expect(ImageCache.image(try write("small.png", width: 40, height: 20), size: .icon)?.size == NSSize(width: 40, height: 20))

        let svg = directory.appendingPathComponent("icon.svg")
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
            .write(to: svg, atomically: true, encoding: .utf8)
        #expect(ImageCache.image(svg, size: .icon) != nil)
        #expect(ImageCache.image(directory.appendingPathComponent("missing.png"), size: .icon) == nil)
    }

    /// 同じタブは、撮っている途中でも、撮った直後でも、1 回しか撮らない。失敗したものは残さない。
    @Test func reusesRecentSnapshots() async throws {
        let snapshots = TabSnapshots()
        let app = TabApp(id: "b", name: "B", url: URL(fileURLWithPath: "/"), source: .browser)
        let tab = OpenTab(id: "1", windowID: "w", title: "A", url: "https://a/")
        let bitmap = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let count = Mutex(0)
        let take: @Sendable (OpenTab, TabApp) async throws -> CGImage = { tab, _ in
            count.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(100))
            if tab.id == "bad" { throw CocoaError(.featureUnsupported) }
            return bitmap
        }
        #expect(await snapshots.saved(tab, in: app) == nil)
        async let first = snapshots.image(of: tab, in: app, take: take)
        async let second = snapshots.image(of: tab, in: app, take: take)
        _ = try await (first, second)
        _ = try await snapshots.image(of: tab, in: app, take: take)
        #expect(count.withLock { $0 } == 1)
        #expect(await snapshots.saved(tab, in: app) != nil)

        let bad = OpenTab(id: "bad", windowID: "w", title: "B", url: "https://b/")
        for _ in 0..<2 {
            await #expect(throws: CocoaError.self) { _ = try await snapshots.image(of: bad, in: app, take: take) }
        }
        #expect(count.withLock { $0 } == 3)
        #expect(await snapshots.saved(bad, in: app) == nil)
    }

    @Test func stopsWaitingForUnresponsiveCommand() async throws {
        #expect(try await TabService.run(URL(fileURLWithPath: "/bin/echo"), ["a"]) == Data("a\n".utf8))
        await #expect(throws: TabError.self) {
            _ = try await TabService.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], timeout: 0.2)
        }
        // 不要になったら、終わるのを待たずに止める
        let start = Date()
        let task = Task { try await TabService.run(URL(fileURLWithPath: "/bin/sleep"), ["5"]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(start) < 2)
    }
}
