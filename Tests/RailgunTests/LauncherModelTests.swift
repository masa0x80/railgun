import AppKit
import EventKit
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

    private func sampleEvents() -> [CalendarEvent] {
        let now = Date()
        return [
            CalendarEvent(
                id: "1", title: "週次定例", start: now.addingTimeInterval(600), end: now.addingTimeInterval(4200),
                calendarName: "仕事", location: "会議室A", organizer: "Sato",
                attendees: ["Sato（参加）", "Suzuki"], notes: "<b>議題</b><br>進捗の共有",
                meeting: MeetingLink.detect(in: ["https://zoom.us/j/123456789?pwd=abc"])),
            CalendarEvent(
                id: "2", title: "1on1", start: now.addingTimeInterval(7200), end: now.addingTimeInterval(9000),
                calendarName: "仕事", meeting: MeetingLink.detect(in: ["https://meet.google.com/abc-defg-hij"])),
            CalendarEvent(id: "3", title: "締め切り", start: now, end: now.addingTimeInterval(86400), isAllDay: true),
        ]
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

    @Test func searchesTabsAcrossApps() async throws {
        let apps = ["Safari", "Vivaldi", "Edge", "Rex"].map {
            TabApp(id: $0, name: $0, url: URL(fileURLWithPath: "/Applications/\($0).app"), source: $0 == "Rex" ? .rex : .browser)
        }
        model.tabApps = { apps }
        model.loadTabs = { app in
            switch app.id {
            case "Safari": [OpenTab(id: "0", windowID: "1", title: "天気予報", url: "https://example.com/railgun")]
            case "Vivaldi": [OpenTab(id: "7", windowID: "2", title: "Railgun の README", url: "https://github.com/")]
            case "Edge": throw TabError.notPermitted
            default: [OpenTab(id: "w", windowID: "s", title: "dotfiles", detail: "main")]
            }
        }
        var shown: [String] = []
        model.showTab = { tab, app in
            shown.append(app.id + ":" + tab.id)
            if app.id == "Rex" { throw TabError.noResponse }
        }
        model.present(.tabs(.browser))
        #expect(model.items.isEmpty && model.emptyMessage == "タブを読み込んでいます…")
        try await wait { model.loadingTabApps.isEmpty }
        #expect(model.items.map(\.title) == ["天気予報", "Railgun の README", "Edge のタブを読み取れません"])
        #expect(model.items.map(\.section) == ["Safari", "Vivaldi", "読み取れないアプリ"])
        #expect(model.items[0].actions.map(\.title) == ["表示", "URL をコピー"])
        model.canCaptureWindows = { false }
        model.refresh()
        #expect(model.items[0].actions.last?.title == "ウインドウの画像を許可")

        // タイトルに一致したものを、URL だけに一致したものより先に出す
        model.query = "railgun"
        #expect(model.items.map(\.title) == ["Railgun の README", "天気予報"])
        // アプリをまたいで、別々の項目に含まれる言葉でも絞り込める
        model.query = "vivaldi github"
        #expect(model.items.map(\.title) == ["Railgun の README"])
        model.submit()
        try await wait { shown == ["Vivaldi:7"] }
        #expect(hideCount == 1 && messages.isEmpty)

        // Rex のタブは別の画面に出し、開いたときに読み込む
        #expect(model.tabResults["Rex"] == nil)
        model.present(.tabs(.rex))
        try await wait { model.loadingTabApps.isEmpty }
        #expect(model.items.map(\.title) == ["dotfiles"])
        model.query = "main"
        model.submit()
        try await wait { messages.last?.isError == true }

        // 開き直すと読み込み直す
        model.loadTabs = { _ in [] }
        model.present()
        try await wait { model.loadingTabApps.isEmpty }
        model.query = ""
        #expect(model.items.isEmpty && model.emptyMessage == "開いているタブはありません")
    }

    @Test func selectsTabWaitingForInput() async throws {
        model.tabApps = { [TabApp(id: "Rex", name: "Rex", url: URL(fileURLWithPath: "/Applications/Rex.app"), source: .rex)] }
        var states: [OpenTab.Status.State?] = [nil, .working, .done]
        model.loadTabs = { _ in
            states.enumerated().map { index, state in
                var tab = OpenTab(id: "\(index)", windowID: "s", title: "tab\(index)")
                tab.status = state.map { .init(state: $0) }
                return tab
            }
        }
        model.present(.tabs(.rex))
        try await wait { model.loadingTabApps.isEmpty }
        #expect(model.items.map(\.title) == ["tab0", "tab1", "tab2"] && model.selection == 0)
        #expect(model.items.map { $0.status?.label } == [nil, "実行中", "完了"])

        // 開き直したとき、前回の選択が残っていても、入力待ちのタブを選ぶ
        model.selection = 1
        states[2] = .blocked
        model.present()
        try await wait { model.loadingTabApps.isEmpty }
        #expect(model.items.map(\.title) == ["tab2", "tab0", "tab1"] && model.items.map(\.section) == ["入力待ち", "Rex", "Rex"])
        #expect(model.selectedItem?.title == "tab2")

        // 読み込み中に選択を動かしたら、そのままにする
        model.present()
        model.selection = 2
        try await wait { model.loadingTabApps.isEmpty }
        #expect(model.selectedItem?.title == "tab1")

        model.query = "入力待ち"
        #expect(model.items.map(\.title) == ["tab2"])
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
        model.query = "カ"
        model.selection = 1
        let selected = model.selectedItem?.id
        model.escape()
        model.present()
        #expect(model.query == "カ" && model.selection == 1 && model.selectedItem?.id == selected)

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

    @Test func focusesFirstArgumentOfChosenScript() async throws {
        try await addScript("a.sh", "# title = \"zz1\"\n# arguments = [{ placeholder = \"A\" }, { placeholder = \"B\" }]\n")
        try await addScript("b.sh", "# title = \"zz2\"\n# arguments = [{ placeholder = \"A\", choices = [\"x\", \"y\"] }]\n")
        try await addScript("c.sh", "# title = \"zz3\"\n")
        // 検索の途中で候補になっただけなら、検索欄のまま
        model.query = "zz"
        #expect(model.items.map(\.title) == ["zz1", "zz2", "zz3"] && model.focusedField == .query)
        model.moveSelection(1)
        #expect(model.selection == 1 && model.focusedField == .query)
        model.moveSelection(1)
        #expect(model.selection == 2 && model.focusedField == .query)
        model.moveSelection(1)
        #expect(model.selection == 0 && model.focusedField == .argument(0))
        model.refresh()
        #expect(model.focusedField == .argument(0))
        model.query = "zz1"
        model.select(0)
        #expect(model.focusedField == .argument(0))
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

    @Test func filtersSnippetsByTag() throws {
        try """
        "Show status" = { tags = ["git"], text = "git status -sb" }
        Push = { tags = ["git", "remote"], text = "git push" }
        Prune = { tags = ["docker"], text = "docker system prune" }
        Mail = "push the button"
        """.write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(!model.toggleSnippetTags())
        #expect(model.reloadFiles())
        model.present(.snippets)
        var titles: [String] { model.items.map(\.title) }
        #expect(titles == ["Mail", "Prune", "Push", "Show status"])
        // 名前に一致したものを、本文だけのものより先に出す
        model.query = "push"
        #expect(titles == ["Push", "Mail"])
        model.query = "docker prune"
        #expect(titles == ["Prune"])

        // タグだけに一致したものは、名前より後、本文より先に出す
        try """
        "git の使い方" = "help"
        Status = { tags = ["git"], text = "st" }
        Alias = "git config"
        """.write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        let original = model.snippets
        #expect(model.reloadFiles())
        model.query = "git"
        #expect(titles == ["git の使い方", "Status", "Alias"])
        for query in ["#git", "＃GIT", "#git stat", "stat #gi"] {
            model.query = query
            #expect(titles == ["Status"])
        }
        try original.map { snippet in
            "\"\(snippet.name)\" = { tags = [\(snippet.tags.map { "\"\($0)\"" }.joined(separator: ","))], text = \"\(snippet.text)\" }\n"
        }.joined().write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(model.reloadFiles())

        // タグを選んでも、入力していた語は残る
        model.query = "push"
        #expect(model.toggleSnippetTags())
        #expect(titles == ["docker", "git", "remote"] && model.items.map(\.accessory) == ["1 件", "2 件", "1 件"])
        model.query = "git"
        model.submit()
        #expect(model.snippetTag == "git" && model.query == "push" && titles == ["Push"])
        model.query = ""
        #expect(titles == ["Push", "Show status"])

        // 開き直すと、すべてから探せる状態に戻る
        model.present(.snippets)
        #expect(model.snippetTag == nil && titles.count == 4)
        #expect(model.toggleSnippetTags())
        model.present()
        guard case .snippets = model.screen else { Issue.record("タグの画面が残っている"); return }

        // 絞り込み中に作ると、そのタグが付く。Esc は先に絞り込みを外す
        model.snippetTag = "docker"
        model.refresh()
        #expect(model.performShortcut("n"))
        guard case .snippetForm(var draft) = model.screen else { Issue.record("フォームでない"); return }
        #expect(draft.tagText == "docker")
        (draft.snippet.name, draft.snippet.text, draft.tagText) = ("Images", "docker images", "docker, 一覧")
        model.saveSnippet(draft)
        #expect(titles == ["Images", "Prune"] && model.items[0].subtitle == "#docker #一覧")
        #expect(try SnippetFile.read(from: model.paths.snippetsFile).last?.tags == ["docker", "一覧"])
        #expect(model.toggleSnippetTags() && titles.first == "すべてのスニペット")
        model.escape()
        #expect(model.snippetTag == "docker")
        model.escape()
        #expect(model.snippetTag == nil && titles.count == 5)
        model.escape()
        #expect(model.stack.count == 1)

        // 絞り込んでいたタグがなくなったら、絞り込みも外す
        model.present(.snippets)
        model.snippetTag = "remote"
        try "a = 'b'".write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(model.reloadFiles() && model.snippetTag == nil && titles == ["a"])
    }

    @Test func searchesAndFiltersByKeyword() throws {
        #expect(!model.toggleKeywordFilter())
        model.present(.snippets)
        #expect(model.toggleKeywordFilter() && !model.showsKeywordsOnly && messages.last?.isError == true)
        try """
        Zeta = { keyword = ";ad", tags = ["work"], text = "z" }
        Address = { keyword = ";home", text = "a" }
        "ad text" = "plain"
        """.write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(model.reloadFiles())
        var titles: [String] { model.items.map(\.title) }
        for query in [";ad", "work ;ad"] {
            model.query = query
            #expect(titles == ["Zeta"])
        }

        // 絞り込むとキーワードの順に並び、キーワードの一致を優先する。入力していた語は残る
        model.query = "ad"
        #expect(model.toggleKeywordFilter() && titles == ["Zeta", "Address"] && model.query == "ad")
        model.query = ""
        #expect(titles == ["Zeta", "Address"])
        // タグと組み合わせられ、Esc で 1 つずつ外れる
        model.snippetTag = "work"
        model.refresh()
        #expect(titles == ["Zeta"])
        model.escape()
        #expect(!model.showsKeywordsOnly && model.snippetTag == "work")
        model.escape()
        #expect(model.snippetTag == nil && titles.count == 3 && model.stack.count == 2)
        #expect(model.toggleKeywordFilter() && model.toggleKeywordFilter() && !model.showsKeywordsOnly)
        // 開き直すと、すべてから探せる状態に戻る
        #expect(model.toggleKeywordFilter())
        model.present(.snippets)
        #expect(!model.showsKeywordsOnly && titles.count == 3)
    }

    @Test func asksForPlaceholderValues() throws {
        try """
        switch = { keyword = ";sw", text = "git switch {?BRANCH} # {?BRANCH} {?memo}" }
        status = "git status"
        """.write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(model.reloadFiles())
        var pasted: [(text: String, deleting: Int)] = []
        var cursorOffset = 0
        model.pasteSnippet = {
            pasted.append(($0.text, $1))
            cursorOffset = $0.cursorOffsetFromEnd
            return true
        }
        var shownCount = 0
        model.showWindow = { shownCount += 1 }
        func input() throws -> LauncherModel.SnippetInput {
            guard case .snippetInput(let input) = model.screen else { throw CancellationError() }
            return input
        }

        // 値が不要なら、すぐに貼り付ける
        model.present(.snippets)
        model.submit()
        #expect(pasted.map(\.text) == ["git status"] && hideCount == 1)

        model.moveSelection(1)
        model.submit()
        #expect(pasted.count == 1 && hideCount == 1)
        #expect(model.submitSnippetInput(try input(), values: ["BRANCH": "main"]) == "memo")
        #expect(messages.last?.isError == true && pasted.count == 1)
        #expect(model.submitSnippetInput(try input(), values: ["BRANCH": "main", "memo": "x"]) == nil)
        #expect(pasted.last?.text == "git switch main # main x" && pasted.last?.deleting == 0 && hideCount == 2)
        guard case .snippets = model.screen else { Issue.record("一覧に戻っていない"); return }

        // 空のまま確定すると、名前を残す
        model.present(.snippets)
        model.selection = 1
        model.submit()
        #expect(model.submitSnippetInput(try input(), values: ["BRANCH": "", "memo": "x"], allowsEmpty: true) == nil)
        #expect(pasted.popLast()?.text == "git switch  # ?BRANCH x" && cursorOffset == " # ?BRANCH x".count)
        hideCount -= 1

        // キーワードからなら、確定したときにキーワードの分を消す
        let snippet = try #require(model.snippets.first { $0.keyword != nil })
        #expect(!model.requestInput(for: model.snippets[1]) && model.requestInput(for: snippet) && shownCount == 1)
        model.submitSnippetInput(try input(), values: ["BRANCH": "a", "memo": "b"])
        #expect(pasted.last?.deleting == 3 && model.stack.count == 1)

        // シェルからは、キーワードを渡して開く
        #expect(!model.requestInput(forKeyword: "ない") && model.requestInput(forKeyword: snippet.keyword!) && shownCount == 2)
        model.escape()
        #expect(model.stack.count == 1)

        // やめたときや、閉じて開き直したときは、何も消さない
        #expect(model.requestInput(for: snippet))
        model.escape()
        #expect(model.stack.count == 1 && hideCount == 5 && pasted.count == 3)
        #expect(model.requestInput(for: snippet))
        model.present()
        #expect(model.stack.count == 1)
    }

    @Test func usesMultipleSnippetFiles() throws {
        let files = ["snippets.toml", "work.toml"].map { model.paths.config.appendingPathComponent($0) }
        func write(_ text: String, to index: Int) throws { try text.write(to: files[index], atomically: true, encoding: .utf8) }
        func read(_ index: Int) throws -> String { try String(contentsOf: files[index], encoding: .utf8) }
        try write("a = '1'\nk1 = { keyword = 'k', text = 'first' }\n", to: 0)
        try write("# 仕事\nb = '2'\nk2 = { keyword = 'k', text = 'second' }\n", to: 1)
        #expect(model.reloadFiles() && model.snippets.map(\.name) == ["a", "k1"])
        // 最初に作る設定には、既定のファイルのパスを書いておく
        #expect(model.config.snippetFiles == [files[0].path])
        model.updateConfig { $0.snippetFiles?.append(files[1].path) }
        #expect(model.snippets.map(\.name) == ["a", "k1", "b", "k2"] && messages.isEmpty)
        #expect(model.snippetSources.map { model.snippetFileTitle($0.file) } == ["snippets.toml", "work.toml"])
        #expect(model.snippetFileTitle(URL(fileURLWithPath: NSHomeDirectory() + "/w/a.toml")) == "~/w/a.toml")
        // 同じキーワードなら、先に書いたファイルを優先する
        var tracker = KeywordTracker()
        tracker.type("k", at: 0)
        #expect(tracker.match(in: model.snippets)?.name == "k1")

        // 編集と削除は、書かれているファイルだけに反映する
        var edited = model.snippets[2]
        edited.text = "3"
        model.saveSnippet(.init(snippet: edited, isNew: false))
        #expect(try read(1).hasPrefix("# 仕事\nb = \"3\"\n") && read(0).hasPrefix("a = '1'\n"))
        // 新しく作るときは最初のファイルに保存し、選べばほかのファイルにも保存できる。名前はファイルごとに区別する
        model.saveSnippet(.init(snippet: Snippet(name: "c", text: "4"), isNew: true))
        var draft = LauncherModel.SnippetDraft(snippet: Snippet(name: "a", text: "5"), isNew: true)
        model.saveSnippet(draft)
        #expect(messages.popLast()?.isError == true)
        draft.file = files[1]
        model.saveSnippet(draft)
        #expect(try read(0).hasSuffix("c = \"4\"\n") && read(1).hasSuffix("a = \"5\"\n") && messages.isEmpty)
        model.present(.snippets)
        model.query = "k2"
        model.performAction(at: model.selectedItem!.actions.count - 1)
        model.submit()
        #expect(try !read(1).contains("k2") && read(0).contains("k1") && model.snippets.count == 5)

        // 1 つが壊れていても残りは使え、壊れたファイルには書き込まない
        try write("[broken", to: 1)
        try write("z = '1'\n", to: 0)
        #expect(!model.reloadFiles() && messages.popLast()?.text.hasPrefix("work.toml") == true)
        #expect(model.snippets.map(\.name) == ["z", "b", "a"])
        model.saveSnippet(draft)
        #expect(try read(1) == "[broken")
        try FileManager.default.removeItem(at: files[1])
        messages = []
        #expect(!model.reloadFiles() && messages.map(\.text) == ["work.toml が見つかりません"] && model.snippets.map(\.name) == ["z"])
        // 既定のファイルは、最初のスニペットを保存するまでなくてもよい。省略しても既定のファイルを使う
        try FileManager.default.removeItem(at: files[0])
        messages = []
        model.updateConfig { $0.snippetFiles = nil }
        #expect(messages.isEmpty && model.snippetSources.map(\.file.lastPathComponent) == ["snippets.toml"])
    }

    @Test func reloadsOnlyWhenContentsChange() throws {
        let files = ["snippets.toml", "work.toml"].map { model.paths.config.appendingPathComponent($0) }
        try "a = '1'\n".write(to: files[0], atomically: true, encoding: .utf8)
        try "b = '2'\n".write(to: files[1], atomically: true, encoding: .utf8)
        var loadCount = 0
        model.configDidChange = { _ in loadCount += 1 }
        model.reloadIfChanged()
        #expect(loadCount == 1 && model.snippets.map(\.name) == ["a"])
        model.reloadIfChanged()
        #expect(loadCount == 1)
        // 自分で保存したときは読み直さない
        model.saveSnippet(.init(snippet: Snippet(name: "c", text: "3"), isNew: true))
        model.reloadIfChanged()
        #expect(loadCount == 1 && model.snippets.count == 2)

        // 設定が変わると、増えたファイルも監視の対象になる
        let config = try String(contentsOf: model.paths.configFile, encoding: .utf8)
            .replacing("snippets.toml\",", with: "snippets.toml\", \"work.toml\",")
        try config.write(to: model.paths.configFile, atomically: true, encoding: .utf8)
        model.reloadIfChanged()
        try #require(loadCount == 2 && model.snippets.map(\.name) == ["a", "c", "b"] && model.watchedFiles.count == 3)

        // 編集中に外で書き換えられても、別のファイルに保存しない
        model.present(.snippets)
        model.editSnippet(model.snippets[2])
        guard case .snippetForm(var draft) = model.screen else { Issue.record("編集画面でない"); return }
        try "b = 'changed'\n".write(to: files[1], atomically: true, encoding: .utf8)
        model.reloadIfChanged()
        guard case .snippetForm = model.screen else { Issue.record("編集画面が閉じた"); return }
        draft.snippet.name = "b2"
        model.saveSnippet(draft)
        #expect(try String(contentsOf: files[0], encoding: .utf8).contains("b2") == false)
        #expect(try String(contentsOf: files[1], encoding: .utf8) == "b = 'changed'\nb2 = \"2\"\n")

        // 書きかけで壊れている間は前の内容を使い、直れば読み直す
        try "[broken".write(to: files[1], atomically: true, encoding: .utf8)
        model.reloadIfChanged()
        #expect(messages.popLast()?.isError == true && model.snippets.count == 4)
        try "d = '1'\n".write(to: files[1], atomically: true, encoding: .utf8)
        model.reloadIfChanged()
        #expect(messages.isEmpty && model.snippets.map(\.name) == ["a", "c", "d"])
    }

    @Test func writesKeywordsForShell() throws {
        func keywords() throws -> String { try String(contentsOf: model.paths.shellKeywordsFile, encoding: .utf8) }
        model.saveSnippet(.init(snippet: Snippet(name: "k", text: "git status", keyword: "gst"), isNew: true))
        #expect(try keywords() == "gst\u{0}1\u{0}git status\u{0}\u{0}")
        try "k = { keyword = 'gd', text = 'git diff' }\n".write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        model.reloadIfChanged()
        #expect(try keywords().hasPrefix("gd\u{0}"))
        // 展開しない設定なら空にする
        model.updateConfig { $0.snippetExpansion = false }
        #expect(try keywords().isEmpty)
        model.updateConfig { $0.snippetExpansion = true }
        #expect(try !keywords().isEmpty)
    }

    @Test func neverOverwritesBrokenSnippetsFile() throws {
        try "[broken".write(to: model.paths.snippetsFile, atomically: true, encoding: .utf8)
        #expect(!model.reloadFiles())
        model.saveSnippet(.init(snippet: Snippet(name: "A", text: "a"), isNew: true))
        #expect(try String(contentsOf: model.paths.snippetsFile, encoding: .utf8) == "[broken")
    }

    @Test func showsMeetings() {
        #expect(!model.items.contains { $0.section == "まもなくの予定" })
        model.calendarAccess = { .granted }
        model.calendarEvents = sampleEvents
        model.present()
        #expect(model.items.first?.title == "週次定例")
        #expect(model.items.first?.actions.first?.title == "Zoom に参加")
        model.push(.calendar)
        #expect(model.items.count == 4)
        #expect(model.items[0].detail?.text == "議題\n進捗の共有")
        #expect(model.items[1].actions.first?.title == "Google Meet に参加")
        #expect(model.items[2].actions.first?.title == "カレンダーで開く")
    }

    @Test func selectsCurrentEvent() {
        let now = Date()
        func event(_ id: String, _ from: Double, _ to: Double, isAllDay: Bool = false) -> CalendarEvent {
            CalendarEvent(id: id, title: id, start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval(to * 60), isAllDay: isAllDay)
        }
        let allDay = event("終日", -600, 600, isAllDay: true)
        let past = event("朝会", -120, -60)
        let long = event("作業", -90, 60)
        let ongoing = event("定例", -10, 50)
        let next = event("面談", 30, 60)
        var events = [allDay, past, long, ongoing, next]
        model.calendarAccess = { .granted }
        model.calendarEvents = { events }

        // 終わった予定も暗くして残し、後から始まった進行中の予定を選ぶ
        model.present(.calendar)
        #expect(model.items.map(\.title) == ["終日", "朝会", "作業", "定例", "面談", "予定を作成"])
        #expect(model.items.map(\.isDimmed) == [false, true, false, false, false, false])
        #expect(model.items[1].accessory == "終了")
        #expect(model.selectedItem?.title == "定例")

        // 予定が更新されても、自分で選んだ項目（先頭を含む）は変えない
        model.selection = 0
        model.refresh()
        #expect(model.selectedItem?.title == "終日")

        // 開き直すと、そのときの予定を選び直す。進行中がなければ次の予定
        events = [allDay, past, next]
        model.present()
        #expect(model.selectedItem?.title == "面談")

        // 時刻のある予定が残っていなければ終日の予定
        events = [past, allDay]
        model.present(.calendar)
        #expect(model.selectedItem?.title == "終日")

        // 検索中の選択は、開き直しても保つ
        events = [allDay, past, next]
        model.query = "朝会"
        #expect(model.selectedItem?.title == "朝会")
        model.present()
        #expect(model.selectedItem?.title == "朝会")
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

    @Test func opensNextScreenWithTab() {
        model.query = "予定を表示"
        #expect(model.openNextScreen())
        guard case .calendar = model.screen else { Issue.record("画面が開かない"); return }
        model.pop()
        // アプリや、画面のないコマンドは Tab では実行しない
        model.query = "calculator"
        #expect(!model.openNextScreen())
        model.query = "ウインドウの位置"
        #expect(model.selectedItem?.id == "command:reset-position" && !model.openNextScreen())
        // 操作の一覧を出している間は進まない
        model.query = "スニペットを検索"
        model.toggleActions()
        #expect(!model.openNextScreen())
    }

    private func sampleReminders() -> [Reminder] {
        let now = Date(), today = Calendar.current.startOfDay(for: now)
        return [
            Reminder(id: "none", title: "本を読む", listName: "個人"),
            Reminder(id: "done", title: "ゴミ出し", due: today, isCompleted: true, listName: "個人"),
            Reminder(id: "today", title: "請求書を送る", due: today, listName: "仕事", priority: 1, notes: "PDF にして添付"),
            Reminder(id: "late", title: "経費の申請", due: now.addingTimeInterval(-3 * 86400), hasTime: true, listName: "仕事",
                     url: URL(string: "https://example.com")),
            Reminder(id: "later", title: "歯医者の予約", due: today.addingTimeInterval(3 * 86400 + 36000), hasTime: true, listName: "個人"),
        ]
    }

    @Test func listsReminders() {
        var completed: [(String, Bool)] = []
        model.reminders = sampleReminders
        model.setReminderCompleted = { completed.append(($0, $1)) }
        model.reminderAccess = { .notDetermined }
        model.present(.reminders)
        #expect(model.items.map(\.id) == ["reminder-permission"])

        model.reminderAccess = { .granted }
        model.refresh()
        #expect(model.items.map(\.title) == ["経費の申請", "請求書を送る", "歯医者の予約", "本を読む", "ゴミ出し", "リマインダーを作成"])
        // 日付だけの期限は、当日のうちは期限切れにしない
        #expect(model.items[0].section == "期限切れ" && model.items[1].section.hasPrefix("今日"))
        #expect(model.items[3].section == "期限なし" && model.items[4].section == "今日完了")
        #expect(model.items.map(\.isDimmed) == [false, false, false, false, true, false])

        model.submit()
        model.selection = 4
        model.submit()
        #expect(completed.map(\.0) == ["late", "done"] && completed.map(\.1) == [true, false])
        model.query = "添付"
        #expect(model.items.map(\.title) == ["請求書を送る", "「添付」を登録"])
    }

    @Test func undoesReminderCompletion() {
        struct Failure: Error {}
        var list = [Reminder(id: "a", title: "一つ目"), Reminder(id: "b", title: "二つ目")]
        model.reminderAccess = { .granted }
        model.reminders = { list }
        model.setReminderCompleted = { id, isCompleted in
            list[list.firstIndex { $0.id == id }!].isCompleted = isCompleted
        }
        func complete(_ id: String) {
            model.refresh()
            model.selection = model.items.firstIndex { $0.id == "reminder:" + id }!
            model.submit()
        }
        model.present(.reminders)
        #expect(!model.undoChange())

        // 新しいものから順に戻す
        complete("a")
        complete("b")
        #expect(list.map(\.isCompleted) == [true, true])
        #expect(model.undoChange() && list.map(\.isCompleted) == [true, false])
        #expect(model.undoChange() && list.map(\.isCompleted) == [false, false])
        #expect(!model.undoChange())

        // 自分で未完了に戻したものは対象にせず、他の画面では働かない
        complete("a")
        complete("a")
        #expect(!list[0].isCompleted && !model.undoChange())
        complete("a")
        model.present(.root)
        #expect(!model.undoChange() && list[0].isCompleted)

        model.present(.reminders)
        model.setReminderCompleted = { _, _ in throw Failure() }
        #expect(model.undoChange() && messages.last?.isError == true)
    }

    @Test func createsAndEditsReminders() {
        var saved: [ReminderDraft] = []
        model.reminderAccess = { .granted }
        model.reminderLists = { [.init(id: "a", title: "仕事"), .init(id: "b", title: "個人", isDefault: true)] }
        model.reminders = { [Reminder(id: "x", title: "元", listID: "a", isEditable: true), Reminder(id: "y", title: "共有")] }
        model.saveReminder = { saved.append($0) }

        // 検索欄に書いた文章から作る
        model.present(.reminders)
        model.query = "明日10時に歯医者"
        #expect(model.openNextScreen())
        guard case .reminderForm(var draft) = model.screen else { Issue.record("フォームが開かない"); return }
        #expect(draft.title == "歯医者" && draft.hasDue && draft.hasTime && draft.listID == "b")
        #expect(Calendar.current.isDateInTomorrow(draft.due) && Calendar.current.component(.hour, from: draft.due) == 10)

        // タイトルが空なら保存しない
        draft.title = " "
        model.submitReminder(draft)
        #expect(saved.isEmpty && messages.last?.isError == true && !model.isList)
        draft.title = "歯医者"
        model.submitReminder(draft)
        #expect(saved.count == 1 && model.isList)

        // 編集。変更できないものには操作を出さない
        #expect(model.performShortcut("e"))
        guard case .reminderForm(let editing) = model.screen else { Issue.record("フォームが開かない"); return }
        #expect(editing.original?.id == "x" && editing.title == "元" && !editing.hasDue && editing.listID == "a")
        model.pop()
        model.selection = 1
        #expect(model.selectedItem?.title == "共有" && !model.performShortcut("e"))
        #expect(model.performShortcut("n"))

        // 許可がなければ、許可を求める画面を開く
        model.reminderAccess = { .notDetermined }
        model.createReminder()
        #expect(model.items.map(\.id) == ["reminder-permission"])
    }

    @Test func deletesEventsAfterConfirmation() throws {
        let now = Date()
        var events = [
            CalendarEvent(id: "a", title: "単発", start: now, end: now.addingTimeInterval(60), isEditable: true),
            CalendarEvent(id: "b", title: "毎週", start: now.addingTimeInterval(600), end: now.addingTimeInterval(900),
                          attendees: ["Sato"], isRecurring: true, canDeleteFuture: true, isEditable: true),
            CalendarEvent(id: "c", title: "招待", start: now.addingTimeInterval(1200), end: now.addingTimeInterval(1500)),
        ]
        var deleted: [String] = []
        model.calendarAccess = { .granted }
        model.calendarEvents = { events }
        model.deleteEvent = { event, includingFuture in
            deleted.append(event.id + (includingFuture ? "+" : ""))
            events.removeAll { $0.id == event.id }
            return { events.insert(event, at: 0) }
        }
        model.present(.calendar)

        // 確認で取り消せば消さない
        model.selection = 0
        #expect(model.performShortcut("d"))
        #expect(deleted.isEmpty && model.items.map(\.title) == ["削除", "キャンセル"])
        model.selection = 1
        model.submit()
        #expect(deleted.isEmpty)
        model.selection = 0
        #expect(model.performShortcut("d"))
        model.submit()
        #expect(deleted == ["a"] && model.items.first?.title == "毎週")
        // リマインダーの画面では、予定の削除を戻さない
        model.present(.reminders)
        #expect(!model.undoChange())
        model.present(.calendar)
        #expect(model.undoChange() && events.map(\.id) == ["a", "b", "c"] && model.items.first?.title == "単発")
        #expect(!model.undoChange())
        events.removeFirst()
        model.refresh()

        // 繰り返しは、この回だけか以降すべてかを選べる
        model.selection = 0
        let index = try #require(model.selectedItem?.actions.firstIndex { $0.title == "これ以降の予定をすべて削除" })
        model.performAction(at: index)
        #expect(model.items.first?.section.contains("以降") == true && model.items.first?.section.contains("参加者") == true)
        model.submit()
        #expect(deleted == ["a", "b+"])

        // 変更できない予定には出さない
        model.selection = 0
        #expect(model.selectedItem?.title == "招待" && !model.performShortcut("d"))
    }

    @Test func deletesAndRestoresReminders() {
        struct Failure: Error {}
        let next = Date().addingTimeInterval(86400)
        var log: [String] = []
        var canRestore = false
        model.reminderAccess = { .granted }
        model.deleteReminder = { id in
            log.append("delete " + id)
            return { if canRestore { log.append("restore " + id) } else { throw Failure() } }
        }
        model.skipReminder = { id in log.append("skip " + id); return { log.append("back " + id) } }
        func show(_ reminder: Reminder) {
            model.reminders = { [reminder] }
            model.present(.root)
            model.present(.reminders)
        }

        show(Reminder(id: "x", title: "一度", isEditable: true))
        #expect(model.performShortcut("d") && log.isEmpty)
        model.submit()
        #expect(log == ["delete x"])
        // 戻せなかった削除は、もう一度試せる
        #expect(model.undoChange() && messages.last?.isError == true)
        canRestore = true
        #expect(model.undoChange() && log.last == "restore x" && messages.last?.isError == false)
        #expect(!model.undoChange())

        // 繰り返しの ⌘D は、この回だけを消す
        show(Reminder(id: "r", title: "毎日", isRecurring: true, nextDue: next, isEditable: true))
        #expect(model.performShortcut("d") && model.items.first?.title == "この回だけを削除")
        model.submit()
        #expect(log.last == "skip r")
        #expect(model.undoChange() && log.last == "back r")

        // 次の回を求められないときや完了済みでも、⌘D で全体を消さない
        show(Reminder(id: "c", title: "複雑", isRecurring: true, isEditable: true))
        #expect(!model.performShortcut("d"))
        #expect(model.selectedItem?.actions.contains { $0.title == "繰り返しをすべて削除" } == true)
        show(Reminder(id: "d", title: "済み", isCompleted: true, isRecurring: true, nextDue: next, isEditable: true))
        #expect(!model.performShortcut("d"))
    }

    @Test func copiesDeletedEvents() {
        let store = EKEventStore()
        let original = EKEvent(eventStore: store)
        let start = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 9))!
        original.title = "定例"
        original.location = "会議室"
        original.notes = "メモ"
        original.url = URL(string: "https://example.com")
        original.startDate = start
        original.endDate = start.addingTimeInterval(1800)
        original.addAlarm(EKAlarm(relativeOffset: -600))
        original.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 2, end: EKRecurrenceEnd(occurrenceCount: 10)))

        // これ以降の削除は、残りの回数の繰り返しとして戻す
        let series = EKEvent(eventStore: store)
        CalendarService.copier(of: original, includingFuture: true, remaining: 4)(series)
        #expect(series.title == "定例" && series.location == "会議室" && series.notes == "メモ" && series.url == original.url)
        #expect(series.startDate == start && series.endDate == original.endDate && !series.isAllDay)
        #expect(series.alarms?.map(\.relativeOffset) == [-600])
        #expect(series.recurrenceRules?.first?.interval == 2 && series.recurrenceRules?.first?.recurrenceEnd?.occurrenceCount == 4)

        // 1 回だけの削除は、単独の予定として戻す
        let single = EKEvent(eventStore: store)
        CalendarService.copier(of: original, includingFuture: false)(single)
        #expect(single.startDate == start && !single.hasRecurrenceRules)

        let allDay = EKEvent(eventStore: store)
        allDay.isAllDay = true
        allDay.startDate = start
        allDay.endDate = start
        let copy = EKEvent(eventStore: store)
        CalendarService.copier(of: allDay, includingFuture: false)(copy)
        #expect(copy.isAllDay && Calendar.current.isDate(copy.startDate, inSameDayAs: start)
            && Calendar.current.isDate(copy.endDate, inSameDayAs: start))
    }

    @Test func movesAndCopiesRecurringReminders() throws {
        let store = EKEventStore()
        let original = EKReminder(eventStore: store)
        let date = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 9))!
        original.title = "ゴミ出し"
        original.notes = "メモ"
        original.priority = 1
        original.dueDateComponents = Calendar.current.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: date)
        original.addAlarm(EKAlarm(absoluteDate: date))
        original.addRecurrenceRule(EKRecurrenceRule(
            recurrenceWith: .weekly, interval: 1, daysOfTheWeek: [.init(.monday), .init(.thursday)], daysOfTheMonth: nil,
            monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil))

        #expect(ReminderService.daysUntilNext(original) == 3)
        let copy = EKReminder(eventStore: store)
        ReminderService.copier(of: original)(copy)
        #expect(copy.title == "ゴミ出し" && copy.notes == "メモ" && copy.priority == 1)
        #expect(copy.alarms?.first?.absoluteDate == date && ReminderService.daysUntilNext(copy) == 3)

        ReminderService.move(copy, byDays: 3)
        #expect(copy.dueDateComponents?.day == 7 && copy.dueDateComponents?.hour == 9)
        #expect(copy.alarms?.map(\.absoluteDate) == [Calendar.current.date(byAdding: .day, value: 3, to: date)])
        ReminderService.move(copy, byDays: -3)
        #expect(copy.dueDateComponents?.day == 4 && copy.alarms?.first?.absoluteDate == date)
        #expect(original.dueDateComponents?.day == 4)
    }

    @Test func createsAndEditsEvents() {
        struct Failure: Error {}
        var saved: [EventDraft] = []
        model.calendarAccess = { .granted }
        model.saveEvent = { saved.append($0) }
        model.present(.calendar)
        model.query = "明日 14:00-15:30 打ち合わせ"
        model.submit()
        guard case .eventForm(var draft) = model.screen else { Issue.record("フォームが開かない"); return }
        #expect(draft.title == "打ち合わせ" && !draft.isAllDay && draft.end.timeIntervalSince(draft.start) == 5400)

        let end = draft.end
        draft.end = draft.start
        model.submitEvent(draft)
        draft.end = end
        draft.url = "これは URL ではない"
        model.submitEvent(draft)
        #expect(saved.isEmpty && messages.count == 2)

        // 終日は、最初の日の始まりから最後の日の終わりまで
        draft.url = ""
        draft.isAllDay = true
        model.submitEvent(draft)
        let day = Calendar.current.startOfDay(for: draft.start)
        #expect(saved.first?.start == day)
        #expect(saved.first.map { Calendar.current.isDate($0.end, inSameDayAs: day) } == true)

        // 保存に失敗したら、入力を残したままにする
        model.saveEvent = { _ in throw Failure() }
        model.createEvent(from: "会議")
        guard case .eventForm(let failing) = model.screen else { Issue.record("フォームが開かない"); return }
        model.submitEvent(failing)
        #expect(!model.isList && messages.last?.isError == true)
    }

    @Test func looksUpDictionary() {
        model.isInDictionary = { $0 == "橋" }
        model.searchDictionary = { query in
            guard query == "橋" else { return [] }
            return [DictionaryWord(title: "はし【橋】") {
                [.init(dictionary: "国語", paragraphs: [
                    .init(indent: 0, runs: [.init(text: "はし", style: .headword)]),
                    .init(indent: 1, runs: [.init(text: "川に架ける。", style: .body)]),
                ])]
            }]
        }
        model.query = "橋"
        #expect(model.items.last?.id == "define")
        model.selection = model.items.count - 1
        model.submit()
        #expect(model.query == "橋")
        #expect(model.items.map(\.title) == ["はし【橋】"])
        #expect(model.selectedItem?.detail?.word?.text == "国語\nはし\n  川に架ける。")
        model.query = "ない語"
        #expect(model.items.isEmpty)
        model.pop()
        model.query = "ない語"
        #expect(!model.items.contains { $0.id == "define" })
    }

    /// 全画面を描画する。RAILGUN_SNAPSHOT_DIR を指定すると PNG を書き出す。
    @Test func rendersEveryScreen() async throws {
        _ = NSApplication.shared
        model.calendarAccess = { .granted }
        model.calendarEvents = sampleEvents
        model.clipboard.add(text: "見出し", rich: ["public.html": Data("<h1>見出し</h1>".utf8)], sourceApp: "Safari")
        model.clipboard.add(text: "func hello() {\n    print(\"こんにちは\")\n}", sourceApp: "Xcode")
        model.clipboard.add(text: "https://example.com", sourceApp: "Safari")
        model.saveSnippet(.init(snippet: Snippet(name: "署名", text: "お世話になっております。\n{cursor}", keyword: ";sig", tags: ["仕事", "メール"]), isNew: true))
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
        let now = Date()
        model.calendarEvents = { [self] in
            // 進行中の予定まで自動でスクロールすることも確かめられるよう、終わった予定を多めに置く
            [CalendarEvent(id: "all", title: "締め切り", start: now.addingTimeInterval(-36000), end: now.addingTimeInterval(36000), isAllDay: true)]
                + (0..<12).map { index in
                    let start = now.addingTimeInterval(Double(index - 14) * 1800)
                    return CalendarEvent(id: "past\(index)", title: "終わった予定 \(index + 1)", start: start, end: start.addingTimeInterval(1500))
                }
                + [CalendarEvent(id: "now", title: "進行中の会議", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(1800))]
                + sampleEvents().filter { !$0.isAllDay }
        }
        model.present(.calendar)
        try await capture("calendar")
        model.calendars = { [.init(id: "c", title: "仕事", isDefault: true), .init(id: "d", title: "個人")] }
        model.reminderLists = { [.init(id: "a", title: "仕事"), .init(id: "b", title: "個人", isDefault: true)] }
        model.reminderAccess = { .granted }
        model.createReminder(from: "明日10時に歯医者")
        try await capture("reminder-form")
        model.present(.calendar)
        model.query = "明日 14:00-15:30 打ち合わせ"
        try await capture("calendar-query")
        var event = sampleEvents()[0]
        (event.isRecurring, event.calendarID) = (true, "c")
        model.push(.eventForm(EventDraft(original: event, title: event.title, start: event.start, end: event.end, calendarID: "c", location: "会議室A", notes: "進捗の共有")))
        try await capture("event-form")
        model.searchDictionary = DictionaryService.search
        model.isInDictionary = DictionaryService.contains
        model.reminderAccess = { .granted }
        model.reminders = sampleReminders
        model.present(.reminders)
        model.moveSelection(1)
        try await capture("reminders")
        model.present(.dictionary)
        for query in ["はし", "running", "seren", "勉強しました", "zzqx"] {
            model.query = query
            try await capture("dictionary-" + query)
        }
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
        #expect(model.toggleSnippetTags())
        try await capture("snippet-tags")
        model.submit()
        #expect(model.toggleKeywordFilter())
        try await capture("snippets-tagged")
        model.push(.snippetForm(.init(snippet: model.snippets[0], isNew: false)))
        try await capture("snippet-form")
        model.pop()
        try await capture("snippets")
        model.snippetSources.append((URL(fileURLWithPath: NSHomeDirectory() + "/work/snippets.toml"), []))
        model.push(.snippetForm(.init(snippet: Snippet(name: "", text: ""), isNew: true)))
        try await capture("snippet-form-new")
        model.snippetSources.removeLast()
        model.openInput(
            for: Snippet(name: "リモートを追加", text: "git remote add {?remote_name=origin} {?remote_url}"), purpose: .paste(deleting: 0))
        try await capture("snippet-input")
        model.openInput(
            for: Snippet(name: "bearer token", text: "http {?method=GET|POST|PUT|DELETE|PATCH} '{?url}'"), purpose: .paste(deleting: 0))
        #expect(model.moveSnippetChoice(1))
        try await capture("snippet-choices")
        model.tabApps = {
            ["Safari", "Rex"].map {
                TabApp(id: $0, name: $0, url: URL(fileURLWithPath: "/Applications/\($0).app"), source: $0 == "Rex" ? .rex : .browser)
            }
        }
        model.loadTabs = { app in
            if app.id == "Rex" {
                return zip(["railgun ‹ masa0x80", "dotfiles ‹ masa0x80", "arep ‹ masa0x80", "mp ‹ masa0x80", "memo", "api"],
                           [.working, .blocked, .done, .idle, nil, .error] as [OpenTab.Status.State?]).map { title, state in
                    var tab = OpenTab(id: title, windowID: "s", title: title, detail: "main · テストの実行")
                    tab.status = state.map { .init(state: $0, message: "Claude needs your permission to use Bash") }
                    return tab
                }
            }
            return [
                OpenTab(id: "0", windowID: "1", title: "Swift.org - Welcome to Swift.org", url: "https://www.swift.org/"),
                OpenTab(id: "1", windowID: "1", title: "とても長いタイトルのページは、途中で切れて表示されます。そのときも右端のアプリの名前は残ります", url: "https://example.com/a/long/path"),
            ]
        }
        model.previewTab = { tab, app in
            if app.source == .browser {
                if tab.id == "1" { return TabPreview(note: "ウインドウの画像を表示するには、⌘O から「ウインドウの画像を許可」を選んでください") }
                let image = NSImage(size: NSSize(width: 976, height: 620), flipped: false) { rect in
                    NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 30)
                    return true
                }
                return TabPreview(image: image.cgImage(forProposedRect: nil, context: nil, hints: nil), note: "前に表示していたときの画像")
            }
            let row = "\u{1B}[0;1;34mrailgun\u{1B}[0m \u{1B}[32mmain\u{1B}[0m $ swift test 日本語 \u{1B}[7m反転\u{1B}[0m " + String(repeating: "0123456789", count: 6)
            let screen = TerminalScreen(Array(repeating: row, count: 60).joined(separator: "\n"), lines: 80)
            return TabPreview(panes: ["shell", "テストの実行"].map { .init(label: $0, screen: screen) })
        }
        model.present(.tabs(.browser))
        try await wait { model.items.count == 2 }
        try await Task.sleep(for: .milliseconds(300))
        try await capture("tabs-browser")
        model.moveSelection(1)
        try await Task.sleep(for: .milliseconds(300))
        try await capture("tabs-browser-not-allowed")
        model.present(.tabs(.rex))
        try await wait { model.items.count == 6 }
        try await Task.sleep(for: .milliseconds(300))
        try await capture("tabs-rex")
        // プレビューのスクロールで、表示が実際に動く
        func offsets() -> [CGFloat] {
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return all(view).compactMap { ($0 as? NSScrollView)?.contentView.bounds.minY }
        }
        let before = offsets()
        model.previewScroll.steps -= 2
        try await capture("tabs-rex-scrolled")
        let scrolled = offsets()
        let distances: [CGFloat] = zip(before, scrolled).map { $0.0 - $0.1 }
        #expect(distances.filter { $0 == 120 }.count == 2, "\(before) → \(scrolled)")
        model.previewScroll.halfPages -= 1
        try await capture("tabs-rex-half-page")
        let halfPage: [CGFloat] = zip(scrolled, offsets()).map { $0.0 - $0.1 }
        #expect(halfPage.filter { $0 == 70 }.count == 2, "\(halfPage)")
        model.previewScroll.steps += 50
        try await capture("tabs-rex-bottom")
        #expect(offsets() == before)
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
