import AppKit
import RailgunCore
import SwiftUI
import Testing
@testable import Railgun

/// 実際の設定やクリップボードに触れないよう、一時ディレクトリーで動かす。
@Suite(.serialized) final class LauncherModelTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-ui-\(UUID().uuidString)")
    let model: LauncherModel
    var hideCount = 0
    var messages: [(text: String, isError: Bool)] = []

    init() throws {
        model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("config"), data: root.appendingPathComponent("data")))
        model.hide = { [unowned self] in hideCount += 1 }
        model.notify = { [unowned self] in messages.append(($0, $1)) }
        model.apps = [
            InstalledApp(url: URL(fileURLWithPath: "/System/Applications/Calculator.app"), name: "計算機", fileName: "Calculator"),
            InstalledApp(url: URL(fileURLWithPath: "/System/Applications/Calendar.app"), name: "カレンダー", fileName: "Calendar"),
        ]
        model.reloadFiles()
    }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    private func addScript(_ name: String, _ body: String) async throws {
        let text = "#!/bin/bash\n# [railgun]\n" + body
        try text.write(to: model.paths.scripts.appendingPathComponent(name), atomically: true, encoding: .utf8)
        await model.rescan()
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(condition())
    }

    @Test func searchesAppsAndCalculates() {
        model.query = "calculator"
        #expect(model.selectedItem?.title == "計算機")
        model.query = "カレ"
        #expect(model.selectedItem?.title == "カレンダー")
        model.query = "1200*1.1"
        #expect(model.selectedItem?.title == "1,320")
        model.query = "clipboard"
        #expect(model.selectedItem?.title == "クリップボード履歴")
    }

    @Test func findsSettingsPanesByEitherName() {
        model.settingsPanes = [SettingsPane(id: "com.apple.Displays-Settings.extension", name: "ディスプレイ", otherNames: ["Displays"])]
        for query in ["ディスプレイ", "displays"] {
            model.query = query
            #expect(model.selectedItem?.id == "settings:com.apple.Displays-Settings.extension")
        }
        #expect(model.selectedItem?.accessory == "システム設定")
        #expect(model.selectedItem?.actions.map(\.title) == ["開く", "エイリアスとホットキーを設定"])
    }

    @Test func escapeGoesBackStepByStep() {
        model.push(.clipboard)
        model.escape()
        #expect(model.stack.count == 1)
        model.query = "x"
        model.escape()
        #expect(model.query == "x" && hideCount == 1)
    }

    @Test func restoresPreviousInput() {
        model.query = "c"
        model.selection = 1
        let selected = model.selectedItem?.id
        model.escape()
        model.present()
        #expect(model.query == "c" && model.selection == 1 && model.selectedItem?.id == selected)

        model.clipboard.add(text: "abc", sourceApp: nil)
        model.present(.clipboard)
        model.query = "ab"
        model.present()
        #expect(model.stack.count == 2 && model.query == "ab")
        model.present(.clipboard)
        #expect(model.query == "ab")

        model.performAction(at: model.selectedItem!.actions.count - 1)
        guard case .confirmation = model.screen else { Issue.record("確認画面でない"); return }
        model.present()
        guard case .clipboard = model.screen else { Issue.record("確認画面が残っている"); return }
    }

    @Test func createsEditsAndDeletesSnippets() throws {
        model.push(.snippets)
        model.push(.snippetForm(.init(snippet: Snippet(name: "", text: ""), isNew: true)))
        model.saveSnippet(.init(snippet: Snippet(name: "", text: "x"), isNew: true))
        #expect(messages.last?.isError == true && model.snippets.isEmpty)

        model.saveSnippet(.init(snippet: Snippet(name: "Mail", text: "a", keyword: " ;m "), isNew: true))
        #expect(model.snippets.first?.keyword == ";m")
        #expect(model.selectedItem?.title == "Mail")
        #expect(try SnippetFile.read(from: model.paths.snippetsFile).count == 1)

        // ID はファイルに書かず、編集中に読み直しても同じ項目を更新する
        #expect(try !String(contentsOf: model.paths.snippetsFile, encoding: .utf8).contains("id"))
        var editing = model.snippets[0]
        #expect(model.reloadFiles())
        editing.text = "b"
        // 読み直す前に直接書き足した内容も残す
        let file = try String(contentsOf: model.paths.snippetsFile, encoding: .utf8)
        try ("# メモ\n" + file).write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        model.saveSnippet(.init(snippet: editing, isNew: false))
        #expect(model.snippets.map(\.text) == ["b"])
        #expect(try String(contentsOf: model.paths.snippetsFile, encoding: .utf8)
            == "# メモ\nMail = { keyword = \";m\", text = \"b\" }\n")

        model.push(.snippets)
        model.saveSnippet(.init(snippet: Snippet(name: "Other", text: "b", keyword: ";m"), isNew: true))
        #expect(model.snippets.count == 1)
        model.saveSnippet(.init(snippet: Snippet(name: " Mail", text: "c"), isNew: true))
        #expect(model.snippets.map(\.text) == ["b"] && messages.last?.text.contains("名前") == true)

        #expect(model.performShortcut("d"))
        model.submit()
        #expect(model.snippets.isEmpty)
    }

    @Test func neverOverwritesBrokenSnippetsFile() throws {
        try "[broken".write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(!model.reloadFiles())
        model.saveSnippet(.init(snippet: Snippet(name: "A", text: "a"), isNew: true))
        #expect(try String(contentsOf: model.paths.snippetsFile, encoding: .utf8) == "[broken")
    }
    @Test func managesClipboardHistory() {
        model.clipboard.add(text: "first line\nsecond", sourceApp: "Notes")
        model.clipboard.add(text: "other", sourceApp: nil)
        var copied: ClipboardItem?
        model.copyClipboardItem = { item, _ in copied = item }
        model.push(.clipboard)
        model.query = "second"
        #expect(model.items.map(\.title) == ["first line second"])
        model.submit()
        #expect(copied?.content == .text("first line\nsecond"))
        #expect(hideCount == 1)
    }

    @Test func runsScripts() async throws {
        try await addScript("full.sh", """
            # title = "Full"
            # mode = "fullOutput"
            # needsConfirmation = true
            # arguments = [{ placeholder = "Name" }]
            echo "hello $1"
            """)
        model.query = "full"
        model.submit()
        // 必須の引数が空なら、実行せずその欄へ移る
        #expect(model.focusedField == .argument(0) && messages.isEmpty)
        model.submit()
        #expect(messages.last?.isError == true)
        model.setArgumentValue("world", at: 0)
        model.submit()
        #expect(model.items.first?.title == "実行")
        model.submit()
        try await wait { model.scriptResult != nil }
        #expect(model.scriptOutput == "hello world\n")

        try await addScript("silent.sh", "# title = 'Silent'\necho done")
        model.present(.root)
        model.query = "silent"
        model.submit()
        try await wait { messages.last?.text == "done" }

        try await addScript("inline.sh", "# title = 'Inline'\n# mode = 'inline'\n# refreshTime = '1m'\necho 42")
        model.present(.root)
        try await wait { model.items.contains { $0.title == "Inline" && $0.subtitle == "42" } }

        // 書き方の間違いは一度だけ知らせる
        try await addScript("broken.sh", "# title = Broken")
        #expect(messages.last?.isError == true && messages.last?.text.contains("broken.sh を読み込めません: 3 行目") == true)
        let count = messages.count
        await model.rescan()
        #expect(messages.count == count && model.scripts.count == 3)
    }

    @Test func editsArgumentsInline() async throws {
        try await addScript("args.sh", """
            # title = "Args"
            # mode = "fullOutput"
            # arguments = [
            #   { placeholder = "Lang", choices = ["a", "b"] },
            #   { placeholder = "Token", type = "password", optional = true },
            # ]
            echo "$1:$2"
            """)
        model.query = "args"
        #expect(model.moveFocus(1) && model.focusedField == .argument(0))
        #expect(model.argumentValue(at: 0) == "a")
        #expect(model.moveChoice(1) && model.argumentValue(at: 0) == "b")
        #expect(model.moveFocus(1) && !model.moveChoice(1))
        model.setArgumentValue("secret", at: 1)

        // 一覧が更新されても入力中の欄と値を保つ
        await model.rescan()
        #expect(model.focusedField == .argument(1))
        #expect(model.moveFocus(1) && model.focusedField == .query)

        model.submit()
        try await wait { model.scriptResult != nil }
        #expect(model.scriptOutput == "b:secret\n")
        model.pop()
        model.query = "args"
        #expect(model.argumentValue(at: 0) == "b" && model.argumentValue(at: 1).isEmpty)
        model.query = "calc"
        #expect(!model.moveFocus(1))
    }

    @Test func pastesRichTextOnlyWhenAsked() throws {
        // 利用者のクリップボードに触れないよう、専用のものを使う
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(history: model.clipboard, pasteboard: pasteboard)
        model.copyClipboardItem = { monitor.copy($0, keepsFormatting: $1) }
        model.pasteCurrent = { true }

        let styled = NSAttributedString(string: "太字", attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        let rtf = try #require(styled.rtf(from: NSRange(location: 0, length: styled.length)))
        pasteboard.clearContents()
        pasteboard.setData(rtf, forType: .rtf)
        pasteboard.setData(Data("<b>太字</b>".utf8), forType: .html)
        pasteboard.setString("太字", forType: .string)
        monitor.poll()

        model.push(.clipboard)
        #expect(model.selectedItem?.actions.first?.title == "プレーンテキストで貼り付け")
        model.submit()
        #expect(pasteboard.string(forType: .string) == "太字")
        #expect(pasteboard.data(forType: .rtf) == nil && pasteboard.data(forType: .html) == nil)

        // プレーンで貼り付けたものが記録し直されても、書式は残る
        monitor.poll()
        model.refresh()
        #expect(model.items.count == 1)
        model.toggleActions()
        let index = try #require(model.selectedItem?.actions.firstIndex { $0.title == "リッチテキストのまま貼り付け" })
        model.actionSelection = index
        model.submit()
        #expect(pasteboard.data(forType: .rtf) == rtf)
        #expect(pasteboard.data(forType: .html) == Data("<b>太字</b>".utf8))
        #expect(pasteboard.string(forType: .string) == "太字")

        // 書式のないテキストには項目を出さない
        model.clipboard.add(text: "plain", sourceApp: nil)
        model.refresh()
        #expect(model.items[0].actions.first?.title == "貼り付け" && !model.performShortcut("r"))
    }

    @Test func setsAliasAndHotkey() throws {
        var suspended: [Bool] = []
        model.suspendHotkeys = { suspended.append($0) }
        model.query = "calculator"
        #expect(model.performShortcut("e"))
        guard case .shortcutForm(var draft) = model.screen else { Issue.record("設定画面でない"); return }
        draft.alias = " zz "
        model.startRecordingHotkey()
        model.recordHotkey(keyCode: 8, modifiers: 0)
        #expect(model.isRecordingHotkey && messages.last?.isError == true)
        model.recordHotkey(keyCode: 8, modifiers: 0x0900)
        #expect(!model.isRecordingHotkey && suspended == [true, false])
        model.saveShortcut(draft)
        let id = "app:/System/Applications/Calculator.app"
        #expect(try TOMLFile.read(Config.self, from: model.paths.configFile)?.shortcuts
            == [id: .init(alias: "zz", hotkey: "option+cmd+c")])
        model.query = "ZZ"
        #expect(model.selectedItem?.id == id && model.selectedItem?.hotkey?.symbol == "⌥⌘C")

        // 他の項目やランチャーとの重複は保存しない
        model.query = "calendar.app"
        model.query = "カレンダー"
        let other = try #require(model.items.first { $0.id.hasPrefix("app:") })
        #expect(other.title == "カレンダー")
        model.selection = try #require(model.items.firstIndex { $0.id == other.id })
        #expect(model.performShortcut("e"))
        model.saveShortcut(.init(id: other.id, title: "", alias: "zz"))
        #expect(messages.last?.text.contains("計算機") == true)
        model.recordHotkey(keyCode: 49, modifiers: 0x0800)
        model.saveShortcut(.init(id: other.id, title: "", alias: ""))
        #expect(messages.last?.text.contains("Railgun を開く") == true)
        #expect(model.config.shortcuts.count == 1)

        // 両方を空にすると設定ごと消える
        model.clearHotkey()
        model.saveShortcut(.init(id: id, title: "", alias: ""))
        #expect(model.config.shortcuts.isEmpty)
    }

    @Test func triggersByHotkey() async throws {
        var isVisible = false
        model.isWindowVisible = { isVisible }
        model.showWindow = { isVisible = true }
        model.hide = { isVisible = false }

        model.trigger(id: "command:clipboard")
        guard case .clipboard = model.screen else { Issue.record("クリップボード画面でない"); return }
        #expect(isVisible && model.stack.count == 2)
        model.trigger(id: "command:clipboard")
        #expect(!isVisible)

        try await addScript("quiet.sh", "# title = 'Quiet'\necho quiet")
        try await addScript("ask.sh", "# title = 'Ask'\n# arguments = [{ placeholder = 'Name' }]\necho ask")
        func id(_ title: String) throws -> String {
            "script:" + (try #require(model.scripts.first { $0.title == title }).id as NSString).abbreviatingWithTildeInPath
        }
        model.trigger(id: try id("Quiet"))
        try await wait { messages.last?.text == "quiet" }
        #expect(!isVisible)

        model.trigger(id: try id("Ask"))
        #expect(isVisible && model.selectedItem?.title == "Ask" && model.focusedField == .argument(0))

        model.trigger(id: "app:/missing.app")
        #expect(messages.last?.isError == true)
    }

    @Test func managesMultipleScriptFolders() async throws {
        try await addScript("a.sh", "# title = 'First'\ntrue")
        let extra = root.appendingPathComponent("extra")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try "# [railgun]\n# title = 'Second'"
            .write(to: extra.appendingPathComponent("b.sh"), atomically: true, encoding: .utf8)
        model.chooseFolders = { [extra] in [extra, extra] }

        model.push(.scriptFolders)
        #expect(model.performShortcut("n"))
        try await wait { model.scripts.map(\.title) == ["First", "Second"] }
        #expect(model.items.map(\.accessory) == ["1 件", "1 件", ""])
        #expect(try TOMLFile.read(Config.self, from: model.paths.configFile)?.scriptDirectories.count == 2)

        model.selection = 1
        #expect(model.performShortcut("d"))
        try await wait { model.scripts.map(\.title) == ["First"] }
        #expect(FileManager.default.fileExists(atPath: extra.path))

        model.selection = 0
        try "{broken".write(to: model.paths.configFile, atomically: true, encoding: .utf8)
        #expect(model.performShortcut("d"))
        #expect(messages.last?.isError == true)
        #expect(try String(contentsOf: model.paths.configFile, encoding: .utf8) == "{broken")
    }

    /// 全画面を描画する。RAILGUN_SNAPSHOT_DIR を指定すると PNG を書き出す。
    @Test func rendersEveryScreen() async throws {
        _ = NSApplication.shared
        model.clipboard.add(text: "見出し", rich: ["public.html": Data("<h1>見出し</h1>".utf8)], sourceApp: "Safari")
        model.clipboard.add(text: "func hello() {\n    print(\"こんにちは\")\n}", sourceApp: "Xcode")
        model.clipboard.add(text: "https://example.com", sourceApp: "Safari")
        model.saveSnippet(.init(snippet: Snippet(name: "署名", text: "お世話になっております。\n{cursor}", keyword: ";sig"), isNew: true))
        try await addScript("a.sh", """
            # title = "翻訳"
            # mode = "fullOutput"
            # icon = "🌐"
            # arguments = [{ placeholder = "テキスト" }, { placeholder = "言語", choices = ["英語"] }]
            echo "$1"
            """)
        let size = LauncherPanel.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: LauncherView(model: model)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.usesLiquidGlass, false))
        window.contentView = view

        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(150))
            view.layoutSubtreeIfNeeded()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            if let directory = ProcessInfo.processInfo.environment["RAILGUN_SNAPSHOT_DIR"] {
                try image.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
        }
        model.present()
        try await capture("root")
        for (name, appearance) in [("root-light", NSAppearance.Name.aqua), ("root-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await capture(name)
        }
        window.appearance = nil
        model.query = "clip"
        #expect(model.performShortcut("e"))
        model.recordHotkey(keyCode: 9, modifiers: 0x0300)
        try await capture("shortcut-form")
        model.saveShortcut(.init(id: "command:clipboard", title: "", alias: "cb"))
        model.query = "c"
        try await capture("alias")
        model.query = "2000*1.08"
        try await capture("calculator")
        model.present(.clipboard)
        model.moveSelection(1)
        try await capture("clipboard")
        model.toggleActions()
        try await capture("actions")
        model.toggleActions()
        model.moveSelection(1)
        model.toggleActions()
        try await capture("rich-actions")

        // テキスト以外のプレビュー
        let picture = NSImage(size: NSSize(width: 600, height: 400), flipped: false) { rect in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 30)
            return true
        }
        let png = try #require(picture.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]))
        let pngFile = root.appendingPathComponent("写真.png")
        try png.write(to: pngFile)
        let textFile = root.appendingPathComponent("memo.txt")
        try "プレビューの確認\n2 行目".write(to: textFile, atomically: true, encoding: .utf8)
        #expect(FileFacts.describe(pngFile, isStoredImage: false).contains { $0.label == "寸法" })
        model.clipboard.add(files: [pngFile.path, textFile.path, root.path, "/missing/file.pdf"], sourceApp: "Finder")
        model.present(.root)
        model.present(.clipboard)
        try await Task.sleep(for: .milliseconds(1000))
        try await capture("clipboard-files")
        model.clipboard.add(files: [textFile.path], sourceApp: "Finder")
        model.refresh()
        try await Task.sleep(for: .milliseconds(1000))
        try await capture("clipboard-file")
        model.clipboard.add(png: png, sourceApp: "Preview")
        model.refresh()
        try await capture("clipboard-image")
        model.present(.snippets)
        try await capture("snippets")
        model.push(.snippetForm(.init(snippet: model.snippets[0], isNew: false)))
        try await capture("snippet-form")
        model.present(.root)
        model.query = "翻訳"
        model.setArgumentValue("こんにちは", at: 0)
        #expect(model.moveFocus(1))
        try await capture("script-arguments")
        model.submit()
        try await wait { model.scriptResult != nil }
        try await capture("script-output")
    }
}
