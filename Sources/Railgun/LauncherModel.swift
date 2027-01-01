import AppKit
import Observation
import RailgunCore
import SwiftUI

/// ランチャーの状態と操作。画面（View）はこれを表示するだけにする。
@Observable
final class LauncherModel {
    enum Screen {
        case root, clipboard, snippets, calendar, reminders, dictionary, scriptFolders
        case tabs(TabSource)
        case scriptOutput(ScriptCommand)
        /// 絞り込むタグを選ぶ画面。戻ったときのために、スニペットの検索欄の内容を持つ
        case snippetTags(query: String)
        case snippetForm(SnippetDraft)
        case snippetInput(SnippetInput)
        case shortcutForm(ShortcutDraft)
        case eventForm(EventDraft)
        case reminderForm(ReminderDraft)
        case confirmation(Confirmation)
    }

    /// ⌘Z で元に戻す操作
    struct ChangeUndo {
        /// 完了にしたリマインダーの ID。削除なら nil
        var completedID: String?
        var message: String
        var perform: () throws -> Void
    }

    struct Confirmation {
        var message: String
        var confirmTitle: String
        var perform: () -> Void
    }

    /// 入力を受け取っている欄。引数の番号は選択中のスクリプトのもの
    enum Field: Hashable {
        case query
        case argument(Int)
    }

    // MARK: - 画面の状態

    private(set) var stack: [Screen] = [.root]
    private(set) var items: [Item] = []
    var query = "" { didSet { if query != oldValue { selection = 0; refresh(keepingSelection: false) } } }
    var selection = 0 { didSet { resetFocusIfSelectionChanged() } }
    var isShowingActions = false
    /// プレビューをスクロールさせた回数。下へ動かすと増え、上へ動かすと減る
    struct PreviewScroll: Equatable {
        var steps = 0
        var halfPages = 0
    }
    var previewScroll = PreviewScroll()
    var actionSelection = 0
    /// 表示のたびに変わる。検索欄にフォーカスを戻す合図にする
    private(set) var focusToken = 0

    var focusedField = Field.query
    /// 項目の ID → 引数の番号 → 入力値
    var argumentValues: [String: [Int: String]] = [:]
    @ObservationIgnored var argumentOwner: String?

    /// スニペットを絞り込んでいるタグ。nil ならすべてから探す
    var snippetTag: String?
    /// キーワードの付いたスニペットだけに絞り込んでいるか
    var showsKeywordsOnly = false

    /// スニペットの `{?名前}` に入れる値と、入力中の名前
    var snippetValues: [String: String] = [:]
    var focusedPlaceholder: String?

    /// 設定中のホットキーと、キー入力を待っているか
    var hotkeyDraft: Hotkey?
    var isRecordingHotkey = false

    var scriptOutput = ""
    var scriptResult: ScriptExecution.Result?
    var scriptExecution: ScriptExecution?

    var screen: Screen { stack.last ?? .root }
    var selectedItem: Item? { items.indices.contains(selection) ? items[selection] : nil }

    var isList: Bool {
        switch screen {
        case .root, .clipboard, .snippets, .tabs, .calendar, .reminders, .dictionary, .scriptFolders, .snippetTags, .confirmation: true
        case .scriptOutput, .snippetForm, .snippetInput, .shortcutForm, .eventForm, .reminderForm: false
        }
    }

    // MARK: - データと外部への依存

    @ObservationIgnored let paths: AppPaths
    @ObservationIgnored private(set) var config = Config()
    /// スニペットのファイルと、その中身
    @ObservationIgnored var snippetSources: [(file: URL, snippets: [Snippet])] = [] {
        didSet {
            if let snippetTag, !snippets.contains(where: { $0.tags.contains(snippetTag) }) { self.snippetTag = nil }
            if !snippets.contains(where: { $0.keyword != nil }) { showsKeywordsOnly = false }
        }
    }
    var snippets: [Snippet] { snippetSources.flatMap(\.snippets) }
    /// 最後に読み込んだときの、設定とスニペットのファイルの中身
    @ObservationIgnored var loadedContents: [URL: Data] = [:]
    /// 読み込めなかったスクリプトと、その理由
    @ObservationIgnored private var scriptProblems: [String] = []
    @ObservationIgnored private var usage: Usage
    @ObservationIgnored var apps: [InstalledApp] = []
    @ObservationIgnored var settingsPanes: [SettingsPane] = []
    @ObservationIgnored var scripts: [ScriptCommand] = []
    @ObservationIgnored var inlineResults: [String: (text: String, date: Date)] = [:]
    @ObservationIgnored var runningInline: Set<String> = []

    @ObservationIgnored let clipboard: ClipboardHistory
    @ObservationIgnored var calendarAccess: () -> CalendarService.Access = { .denied }
    @ObservationIgnored var calendarEvents: () -> [CalendarEvent] = { [] }
    @ObservationIgnored var requestCalendarAccess: () async -> Bool = { false }

    @ObservationIgnored var reminderAccess: () -> CalendarService.Access = { .denied }
    @ObservationIgnored var reminders: () -> [Reminder] = { [] }
    @ObservationIgnored var requestReminderAccess: () async -> Bool = { false }
    /// リマインダーの完了と削除。⌘Z で新しいものから順に戻す
    @ObservationIgnored var reminderUndos: [ChangeUndo] = []
    /// 予定の削除
    @ObservationIgnored var eventUndos: [ChangeUndo] = []
    @ObservationIgnored var setReminderCompleted: (_ id: String, _ isCompleted: Bool) throws -> Void = { _, _ in }
    @ObservationIgnored var calendars: () -> [CalendarChoice] = { [] }
    @ObservationIgnored var saveEvent: (EventDraft) throws -> Void = { _ in }
    /// 削除して、元に戻す処理を返す
    @ObservationIgnored var deleteEvent: (_ event: CalendarEvent, _ includingFuture: Bool) throws -> () throws -> Void = { _, _ in {} }
    @ObservationIgnored var reminderLists: () -> [CalendarChoice] = { [] }
    @ObservationIgnored var saveReminder: (ReminderDraft) throws -> Void = { _ in }
    /// 削除と、繰り返しのこの回だけの削除。どちらも元に戻す処理を返す
    @ObservationIgnored var deleteReminder: (_ id: String) throws -> () throws -> Void = { _ in {} }
    @ObservationIgnored var skipReminder: (_ id: String) throws -> () throws -> Void = { _ in {} }
    @ObservationIgnored var searchDictionary: (String) -> [DictionaryWord] = { _ in [] }
    @ObservationIgnored var isInDictionary: (String) -> Bool = { _ in false }

    /// タブを読み取れる、起動中のアプリ
    @ObservationIgnored var tabApps: () -> [TabApp] = { [] }
    @ObservationIgnored var loadTabs: (TabApp) async throws -> [OpenTab] = { _ in [] }
    @ObservationIgnored var showTab: (OpenTab, TabApp) async throws -> Void = { _, _ in }
    @ObservationIgnored var savedTabPreview: (OpenTab, TabApp) async -> TabPreview? = { _, _ in nil }
    @ObservationIgnored var previewTab: (OpenTab, TabApp) async throws -> TabPreview = { _, _ in TabPreview() }
    /// ウインドウの画像を撮る許可があるか
    @ObservationIgnored var canCaptureWindows: () -> Bool = { true }
    @ObservationIgnored var requestWindowCapture: () -> Void = {}
    /// 最後に読み込んだタブと、読み込み中のアプリ。どちらもバンドル ID で表す
    @ObservationIgnored var tabResults: [String: Result<[OpenTab], any Error>] = [:]
    @ObservationIgnored var loadingTabApps: Set<String> = []

    /// フォルダーの選択画面を出す。キャンセルなら空を返す
    @ObservationIgnored var chooseFolders: () async -> [URL] = { [] }
    @ObservationIgnored var hide: () -> Void = {}
    @ObservationIgnored var notify: (_ message: String, _ isError: Bool) -> Void = { _, _ in }
    /// ランチャーを表示する（画面の内容は変えない）
    @ObservationIgnored var showWindow: () -> Void = {}
    @ObservationIgnored var isWindowVisible: () -> Bool = { false }
    /// 記録中は、登録済みのホットキーが反応しないようにする
    @ObservationIgnored var suspendHotkeys: (Bool) -> Void = { _ in }
    @ObservationIgnored var resetWindowPosition: () -> Void = {}
    @ObservationIgnored var copyClipboardItem: (_ item: ClipboardItem, _ keepsFormatting: Bool) -> Void = { _, _ in }
    /// クリップボードの内容を最前面のアプリに貼り付ける。権限がなければ false
    @ObservationIgnored var pasteCurrent: () -> Bool = { false }
    /// deleting は、貼り付ける前に消す文字数（入力されたキーワードの長さ）
    @ObservationIgnored var pasteSnippet: (_ output: SnippetRenderer.Output, _ deleting: Int) -> Bool = { _, _ in false }
    @ObservationIgnored var configDidChange: (Config) -> Void = { _ in }

    init(paths: AppPaths) {
        self.paths = paths
        usage = (try? JSONFile.read(Usage.self, from: paths.usageFile)) ?? Usage()
        clipboard = ClipboardHistory(directory: paths.clipboard)
    }

    // MARK: - 設定とデータの読み込み

    /// 設定・スニペットを読み直す。壊れたファイルは上書きせず、問題を知らせる。
    @discardableResult
    func reloadFiles() -> Bool {
        var succeeded = true
        do {
            if let loaded = try TOMLFile.read(Config.self, from: paths.configFile) {
                config = loaded
            } else {
                config = Config()
                config.scriptDirectories = [(paths.scripts.path as NSString).abbreviatingWithTildeInPath]
                config.snippetFiles = [(paths.snippetsFile.path as NSString).abbreviatingWithTildeInPath]
                try TOMLFile.write(config, to: paths.configFile)
                try FileManager.default.createDirectory(at: paths.scripts, withIntermediateDirectories: true)
            }
        } catch {
            succeeded = false
            notify("config.toml を読み込めません: \(Self.describe(error))", true)
        }
        if !reloadSnippets() { succeeded = false }
        clipboard.maxItems = config.clipboard.maxItems
        clipboard.maxAge = TimeInterval(config.clipboard.maxDays) * 86400
        clipboard.prune()
        loadedContents = currentContents()
        writeShellKeywords()
        configDidChange(config)
        refresh()
        return succeeded
    }

    /// 変更されたら読み直すファイル
    var watchedFiles: [URL] { [paths.configFile] + snippetSources.map(\.file) }

    func currentContents() -> [URL: Data] {
        watchedFiles.reduce(into: [:]) { $0[$1] = try? Data(contentsOf: $1) }
    }

    /// ファイルが保存されたときに呼ぶ。自分で書き込んだときなど、中身が同じなら何もしない。
    func reloadIfChanged() {
        guard currentContents() != loadedContents else { return }
        let directories = config.scriptDirectories
        reloadFiles()
        if config.scriptDirectories != directories { Task { await rescan() } }
    }

    static func describe(_ error: any Error) -> String {
        if case DecodingError.dataCorrupted(let context) = error { return context.debugDescription }
        if case DecodingError.typeMismatch(_, let context) = error { return context.debugDescription }
        if case DecodingError.keyNotFound(let key, _) = error { return "\(key.stringValue) がありません" }
        return error.localizedDescription
    }

    /// ファイルを直接編集した内容を失わないよう、読み直してから変更する。壊れていれば書き込まない。
    @discardableResult
    func updateConfig(_ change: (inout Config) -> Void) -> Bool {
        do {
            try TOMLFile.update(paths.configFile, fallback: config, change)
        } catch {
            notify("config.toml を更新できません: \(Self.describe(error))", true)
            return false
        }
        reloadFiles()
        Task { await rescan() }
        return true
    }

    /// アプリ・システム設定・スクリプトの一覧をバックグラウンドで更新する。
    func rescan() async {
        let directories = config.scriptDirectoryURLs
        let (apps, settingsPanes, scripts) = await Task.detached {
            (InstalledApp.scan(), SettingsPane.scan(), ScriptCommand.scan(directories: directories))
        }.value
        self.apps = apps
        self.settingsPanes = settingsPanes
        self.scripts = scripts.commands
        let problems = scripts.errors.map { "\($0.file.lastPathComponent) を読み込めません: \(Self.describe($0.error))" }
        // 同じ問題を、更新のたびに繰り返し知らせない
        if let first = problems.first, problems != scriptProblems {
            notify(problems.count == 1 ? first : "\(first)（ほか \(problems.count - 1) 件）", true)
        }
        scriptProblems = problems
        refresh()
        refreshInlineScripts()
    }

    // MARK: - 画面遷移

    /// ランチャーを開くときに呼ぶ。画面を指定しなければ、前回閉じたときの画面と入力内容を復元する。
    func present(_ screen: Screen? = nil) {
        focusToken += 1
        // スニペットは、いつもすべてから探せる状態で開く
        (snippetTag, showsKeywordsOnly) = (nil, false)
        if case .snippetTags = self.screen { pop() }
        // 別の場所でキーワードの分の文字を消してしまわないよう、途中だった入力は取りやめる
        if case .snippetInput(let input) = self.screen, input.isFromKeyword { pop() }
        guard let screen, !isShowing(screen) else {
            isShowingActions = false
            focusedField = .query
            if case .tabs(let source) = self.screen { reloadTabs(source) }
            // 開いてすぐの Enter で、前回の確認をうっかり承認しないようにする
            if case .confirmation = self.screen { pop() }
            // 予定は時間とともに変わるので、検索中でなければ今の予定を選び直す
            if case .calendar = self.screen, query.isEmpty { refresh(keepingSelection: false) } else { refresh() }
            return
        }
        cancelScript()
        if case .root = screen { stack = [.root] } else { stack = [.root, screen] }
        resetInput()
    }

    func isShowing(_ screen: Screen) -> Bool {
        switch (screen, self.screen) {
        case (.clipboard, .clipboard), (.snippets, .snippets), (.calendar, .calendar),
             (.reminders, .reminders), (.dictionary, .dictionary),
             (.scriptFolders, .scriptFolders): true
        case (.tabs(let requested), .tabs(let current)): requested == current
        default: false
        }
    }

    func push(_ screen: Screen) {
        stack.append(screen)
        resetInput()
    }

    func pop() {
        guard stack.count > 1 else { return }
        var restoredQuery = ""
        switch screen {
        case .scriptOutput: cancelScript()
        case .snippets: (snippetTag, showsKeywordsOnly) = (nil, false)
        case .snippetTags(let query): restoredQuery = query
        default: break
        }
        stack.removeLast()
        resetInput()
        query = restoredQuery
    }

    /// Esc や Delete で 1 段階戻る。スニペットを絞り込んでいれば、先にそれを外す。
    func goBack() {
        if !clearKeywordFilter(), !clearSnippetTag() { pop() }
    }

    private func resetInput() {
        stopRecordingHotkey()
        isShowingActions = false
        focusedField = .query
        query = ""
        selection = 0
        if case .tabs(let source) = screen { reloadTabs(source) }
        refresh(keepingSelection: false)
    }

    func escape() {
        if isShowingActions {
            isShowingActions = false
        } else if case .snippetInput(let input) = screen, input.isFromKeyword {
            pop()
            hide()
        } else if stack.count > 1 {
            goBack()
        } else {
            // 入力内容は次に開いたときのために残す
            hide()
        }
    }

    // MARK: - 選択と実行

    func moveSelection(_ delta: Int) {
        if isShowingActions {
            let count = selectedItem?.actions.count ?? 0
            if count > 0 { actionSelection = (actionSelection + delta + count) % count }
        } else if !items.isEmpty {
            select((selection + delta + items.count) % items.count)
        }
    }

    /// 一覧に見えている 9 行ほどの半分だけ動かす。端では折り返さずに止まる。
    func moveHalfPage(_ direction: Int) {
        func moved(_ index: Int, count: Int) -> Int { max(0, min(count - 1, index + direction * 4)) }
        if isShowingActions {
            let count = selectedItem?.actions.count ?? 0
            if count > 0 { actionSelection = moved(actionSelection, count: count) }
        } else if !items.isEmpty {
            select(moved(selection, count: items.count))
        }
    }

    /// 矢印キーやクリックで項目を選ぶ。
    func select(_ index: Int) {
        selection = index
        focusFirstArgument()
    }

    /// 続きの画面がある項目なら進む。アプリやスクリプトは、うっかり起動しないよう対象にしない。
    func openNextScreen() -> Bool {
        guard !isShowingActions, focusedField == .query, selectedItem?.opensScreen == true else { return false }
        performAction(at: 0)
        return true
    }

    func toggleActions() {
        guard selectedItem?.actions.isEmpty == false else { return }
        actionSelection = 0
        isShowingActions.toggle()
    }

    func performAction(at index: Int) {
        guard let actions = selectedItem?.actions, actions.indices.contains(index) else { return }
        isShowingActions = false
        actions[index].perform()
    }

    func submit() { performAction(at: isShowingActions ? actionSelection : 0) }

    /// ⌘ とキーの組み合わせ。該当する操作がなければ false。
    func performShortcut(_ key: Character) -> Bool {
        guard let index = selectedItem?.actions.firstIndex(where: { $0.key == key }) else { return false }
        performAction(at: index)
        return true
    }

    // MARK: - 一覧の組み立て

    /// 一覧を作り直す。既定では選択中の項目を保つ。
    func refresh(keepingSelection: Bool = true) {
        let selectedID = keepingSelection ? selectedItem?.id : nil
        items = switch screen {
        case .root: rootItems()
        case .clipboard: clipboardItems()
        case .snippets: snippetItems()
        case .snippetTags: snippetTagItems()
        case .tabs(let source): tabItems(source)
        case .calendar: calendarItems()
        case .reminders: reminderItems()
        case .dictionary: dictionaryItems()
        case .scriptFolders: scriptFolderItems()
        case .confirmation(let confirmation): confirmationItems(confirmation)
        case .scriptOutput, .snippetForm, .snippetInput, .shortcutForm, .eventForm, .reminderForm: []
        }
        if case .calendar = screen {
            selection = items.firstIndex { $0.id == selectedID } ?? currentEventIndex()
        } else if selection != 0, let index = items.firstIndex(where: { $0.id == selectedID }) {
            selection = index
        } else {
            selection = min(selection, max(0, items.count - 1))
        }
        resetFocusIfSelectionChanged()
    }

    var emptyMessage: String {
        if case .dictionary = screen, query.trimmingCharacters(in: .whitespaces).isEmpty { return "調べたい言葉を入力してください" }
        if case .tabs(let source) = screen {
            let apps = tabApps(source)
            if apps.isEmpty { return source == .rex ? "Rex が起動していません" : "対応しているブラウザーが起動していません" }
            if apps.contains(where: { loadingTabApps.contains($0.id) }) { return "タブを読み込んでいます…" }
        }
        if !query.isEmpty { return "「\(query)」に一致するものはありません" }
        return switch screen {
        case .clipboard: config.clipboard.enabled ? "コピーした内容がここに並びます" : "履歴は config.toml で無効になっています"
        case .snippetTags: "タグの付いたスニペットはありません"
        case .tabs: "開いているタブはありません"
        case .reminders: "リマインダーはありません"
        case .calendar: "7 日以内の予定はありません"
        default: "項目がありません"
        }
    }

    func matches(_ query: String, _ texts: [String]) -> Bool {
        FuzzyMatcher.score(query: query, candidates: texts) != nil
    }

    /// 長い本文には、あいまい検索ではなく部分一致を使う。
    func matchesText(_ query: String, _ text: String) -> Bool {
        let target = FuzzyMatcher.fold(text)
        return FuzzyMatcher.fold(query).split(separator: " ").allSatisfy { target.contains($0) }
    }

    private func rootItems() -> [Item] {
        let now = Date()
        let query = query.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            let meetings = calendarEvents()
                .filter { !$0.isAllDay && $0.end > now && $0.start < now.addingTimeInterval(3600) }
                .prefix(3)
                .map { eventItem($0, section: "まもなくの予定", now: now) }
            let rest = launchableItems()
            let recent = rest
                .map { ($0, usage.bonus($0.id, now: now)) }
                .filter { $0.1 > 0 }
                .sorted { $0.1 > $1.1 }
                .prefix(6)
                .map { pair in
                    var item = pair.0
                    item.section = "よく使う項目"
                    return item
                }
            let shown = Set(recent.map(\.id))
            return meetings + recent + rest.filter { !shown.contains($0.id) }
        }

        var results: [Item] = []
        if let value = Calculator.evaluate(query) { results.append(calculatorItem(query, value)) }

        var scored: [(item: Item, score: Int)] = []
        func add(_ item: Item, _ candidates: [String]) {
            if let score = FuzzyMatcher.score(query: query, candidates: candidates) {
                scored.append((item, score + usage.bonus(item.id, now: now)))
            }
        }
        for item in launchableItems() {
            if let alias = item.alias, FuzzyMatcher.fold(alias) == FuzzyMatcher.fold(query) {
                // エイリアスの完全一致は、使用回数にかかわらず先頭に出す
                scored.append((item, 10000))
            } else {
                add(item, [item.title, item.keywords, item.alias ?? ""])
            }
        }
        for event in calendarEvents() where event.end > now && Calendar.current.isDateInToday(event.start) {
            add(eventItem(event, section: "", now: now), [event.title])
        }
        let sorted = scored.sorted {
            $0.score != $1.score
                ? $0.score > $1.score
                : $0.item.title.localizedStandardCompare($1.item.title) == .orderedAscending
        }
        results += sorted.prefix(50).map { result in
            var item = result.item
            item.section = "検索結果"
            return item
        }
        if isInDictionary(query) {
            results.append(Item(
                id: "define", title: "「\(query)」を辞書で調べる", accessory: "辞書",
                icon: .symbol("character.book.closed", .iconAmber), section: "辞書", opensScreen: true,
                actions: [ItemAction("調べる") { [self] in
                    push(.dictionary)
                    self.query = query
                }]))
        }
        return results
    }

    /// エイリアスやホットキーを設定できる項目。
    func launchableItems() -> [Item] {
        (commandItems() + scripts.map(scriptItem) + apps.map(appItem) + settingsPanes.map(settingsItem)).map { item in
            var item = item
            let shortcut = config.shortcuts[item.id]
            item.alias = shortcut?.alias
            item.hotkey = shortcut?.hotkey.flatMap { Hotkey($0) }
            let (id, title) = (item.id, item.title)
            item.actions.append(ItemAction("エイリアスとホットキーを設定", key: "e") { [self] in editShortcut(id: id, title: title) })
            return item
        }
    }

    func recordUsage(_ id: String) {
        usage.record(id)
        try? JSONFile.write(usage, to: paths.usageFile)
    }

    private func settingsItem(_ pane: SettingsPane) -> Item {
        let id = "settings:" + pane.id
        return Item(
            id: id, title: pane.name, keywords: pane.otherNames.joined(separator: " "),
            subtitle: pane.otherNames.first ?? "",
            accessory: "システム設定", icon: pane.iconPath.map { .file($0) } ?? .symbol("battery.100percent", .iconGreen),
            section: "システム設定",
            actions: [ItemAction("開く") { [self] in
                recordUsage(id)
                open(pane.url)
            }])
    }

    private func appItem(_ app: InstalledApp) -> Item {
        let id = "app:" + (app.id as NSString).abbreviatingWithTildeInPath
        return Item(
            id: id, title: app.name, keywords: app.fileName,
            subtitle: FuzzyMatcher.fold(app.name) == FuzzyMatcher.fold(app.fileName) ? "" : app.fileName,
            accessory: "アプリ", icon: .file(app.url.path), section: "アプリケーション",
            actions: [
                ItemAction("開く") { [self] in
                    recordUsage(id)
                    hide()
                    Task {
                        do {
                            _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
                        } catch {
                            notify(error.localizedDescription, true)
                        }
                    }
                },
                ItemAction("Finder で表示") { [self] in
                    hide()
                    NSWorkspace.shared.activateFileViewerSelecting([app.url])
                },
                ItemAction("パスをコピー") { [self] in copy(app.url.path) },
            ])
    }

    private func calculatorItem(_ expression: String, _ value: Double) -> Item {
        let result = Calculator.format(value)
        return Item(
            id: "calculator", title: Calculator.format(value, grouping: true), subtitle: "\(expression) =",
            accessory: "電卓", icon: .symbol("equal", .iconAmber), section: "電卓",
            actions: [
                ItemAction("結果をコピー") { [self] in copy(result) },
                ItemAction("式と結果をコピー") { [self] in copy("\(expression) = \(result)") },
            ])
    }

    private func commandItems() -> [Item] {
        func command(
            _ id: String, _ title: String, _ symbol: String, _ color: Color, keywords: String,
            presentation: Presentation = .none,
            _ perform: @escaping () -> Void
        ) -> Item {
            let opensScreen = if case .none = presentation { false } else { true }
            return Item(
                 id: "command:" + id, title: title, keywords: keywords, accessory: "コマンド", icon: .symbol(symbol, color),
                 section: "コマンド", presentation: presentation, opensScreen: opensScreen,
                 actions: [ItemAction("開く") { [self] in
                     recordUsage("command:" + id)
                     perform()
                 }])
        }
        return [
            command("clipboard", "クリップボード履歴", "list.clipboard", .iconRed,
                    keywords: "clipboard history", presentation: .screen(.clipboard)) { [self] in push(.clipboard) },
            command("snippets", "スニペットを検索", "quote.opening", .iconViolet,
                    keywords: "snippets search", presentation: .screen(.snippets)) { [self] in push(.snippets) },
            command("new-snippet", "スニペットを作成", "plus", .iconViolet,
                    keywords: "create new snippet", presentation: .window) { [self] in editSnippet(nil) },
            command("browser-tabs", "ブラウザーのタブを検索", "square.on.square", .iconBlue,
                    keywords: "browser tabs search", presentation: .screen(.tabs(.browser))) { [self] in push(.tabs(.browser)) },
            command("rex-tabs", "Rex のタブを検索", "terminal", .iconViolet,
                    keywords: "rex tabs search terminal ターミナル", presentation: .screen(.tabs(.rex))) { [self] in push(.tabs(.rex)) },
            command("calendar", "予定を表示", "calendar", .iconBlue,
                    keywords: "calendar schedule meeting カレンダー 会議", presentation: .screen(.calendar)) { [self] in push(.calendar) },
            command("new-event", "予定を作成", "calendar.badge.plus", .iconBlue,
                    keywords: "create new event calendar 登録 追加 カレンダー", presentation: .window) { [self] in createEvent() },
            command("reminders", "リマインダーを表示", "checklist", .iconGreen,
                    keywords: "reminders todo task タスク やること", presentation: .screen(.reminders)) { [self] in push(.reminders) },
            command("new-reminder", "リマインダーを作成", "plus", .iconGreen,
                    keywords: "create new reminder todo task 登録 追加 タスク", presentation: .window) { [self] in createReminder() },
            command("dictionary", "辞書で調べる", "character.book.closed", .iconAmber,
                    keywords: "dictionary define word 辞書 英和 和英 国語", presentation: .screen(.dictionary)) { [self] in push(.dictionary) },
            command("config", "設定ファイルを開く", "slider.horizontal.3", .iconGray,
                    keywords: "settings config preferences 環境設定") { [self] in open(paths.configFile) },
            command("scripts", "スクリプトのフォルダーを管理", "folder", .iconGreen,
                    keywords: "script commands folder directory 追加", presentation: .screen(.scriptFolders)) { [self] in push(.scriptFolders) },
            command("reload", "設定とスクリプトを再読み込み", "arrow.clockwise", .iconGray,
                    keywords: "reload refresh") { [self] in
                let succeeded = reloadFiles()
                scriptProblems = []
                Task {
                    await rescan()
                    if succeeded, scriptProblems.isEmpty { notify("再読み込みしました", false) }
                }
                hide()
            },
            command("launcher-hotkey", "Railgun を開くホットキーを変更", "command", .iconGray,
                    keywords: "launcher hotkey shortcut", presentation: .window) { [self] in
                editShortcut(id: ShortcutDraft.launcherID, title: "Railgun を開く")
            },
            command("reset-position", "ウインドウの位置を元に戻す", "macwindow", .iconGray,
                    keywords: "reset window position") { [self] in resetWindowPosition() },
            command("accessibility", "アクセシビリティ権限を確認", "accessibility", .iconBlue,
                    keywords: "accessibility permission") { [self] in
                hide()
                if Paster.isTrusted { notify("アクセシビリティ権限は許可されています", false) } else { Paster.requestTrust() }
            },
            command("quit", "Railgun を終了", "power", .iconGray,
                    keywords: "quit exit") { NSApp.terminate(nil) },
        ]
    }

    private func confirmationItems(_ confirmation: Confirmation) -> [Item] {
        [
            Item(id: "confirm", title: confirmation.confirmTitle, icon: .symbol("checkmark", .iconAmber),
                 section: confirmation.message,
                 actions: [ItemAction(confirmation.confirmTitle) { [self] in
                     pop()
                     confirmation.perform()
                 }]),
            Item(id: "cancel", title: "キャンセル", icon: .symbol("xmark", .iconGray),
                 section: confirmation.message,
                 actions: [ItemAction("キャンセル") { [self] in pop() }]),
        ]
    }

    // MARK: - 共通の操作

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        hide()
        notify("コピーしました", false)
    }

    func open(_ url: URL) {
        hide()
        if !NSWorkspace.shared.open(url) { notify("\(url.lastPathComponent) を開けませんでした", true) }
    }

    static let pasteUnavailable = "コピーしました（自動貼り付けにはアクセシビリティ権限が必要です）"

    /// 表示中の予定やリマインダーの画面で、直前の完了や削除を元に戻す。戻すものがなければ false。
    func undoChange() -> Bool {
        let undos: ReferenceWritableKeyPath<LauncherModel, [ChangeUndo]>
        switch screen {
        case .calendar: undos = \.eventUndos
        case .reminders: undos = \.reminderUndos
        default: return false
        }
        guard let undo = self[keyPath: undos].popLast() else { return false }
        do {
            try undo.perform()
            refresh()
            notify(undo.message, false)
        } catch {
            // 削除は控えが他にないので、もう一度試せるように残す
            if undo.completedID == nil { self[keyPath: undos].append(undo) }
            notify("元に戻せません: \(error.localizedDescription)", true)
        }
        return true
    }
}
