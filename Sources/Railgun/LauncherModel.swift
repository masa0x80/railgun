import AppKit
import Observation
import RailgunCore
import SwiftUI

/// ランチャーの状態と操作。画面（View）はこれを表示するだけにする。
@Observable
final class LauncherModel {
    enum Screen {
        case root
        case shortcutForm(ShortcutDraft)
    }

    /// 入力を受け取っている欄
    enum Field: Hashable {
        case query
    }

    // MARK: - 画面の状態

    private(set) var stack: [Screen] = [.root]
    private(set) var items: [Item] = []
    var query = "" { didSet { if query != oldValue { selection = 0; refresh(keepingSelection: false) } } }
    var selection = 0
    var isShowingActions = false
    var actionSelection = 0
    /// 表示のたびに変わる。検索欄にフォーカスを戻す合図にする
    private(set) var focusToken = 0

    var focusedField = Field.query

    /// 設定中のホットキーと、キー入力を待っているか
    var hotkeyDraft: Hotkey?
    var isRecordingHotkey = false

    var screen: Screen { stack.last ?? .root }
    var selectedItem: Item? { items.indices.contains(selection) ? items[selection] : nil }

    var isList: Bool {
        switch screen {
        case .root: true
        case .shortcutForm: false
        }
    }

    // MARK: - データと外部への依存

    @ObservationIgnored let paths: AppPaths
    @ObservationIgnored private(set) var config = Config()
    @ObservationIgnored private var usage: Usage
    @ObservationIgnored var apps: [InstalledApp] = []
    @ObservationIgnored var settingsPanes: [SettingsPane] = []

    @ObservationIgnored var hide: () -> Void = {}
    @ObservationIgnored var notify: (_ message: String, _ isError: Bool) -> Void = { _, _ in }
    /// ランチャーを表示する（画面の内容は変えない）
    @ObservationIgnored var showWindow: () -> Void = {}
    @ObservationIgnored var isWindowVisible: () -> Bool = { false }
    /// 記録中は、登録済みのホットキーが反応しないようにする
    @ObservationIgnored var suspendHotkeys: (Bool) -> Void = { _ in }
    @ObservationIgnored var resetWindowPosition: () -> Void = {}
    @ObservationIgnored var configDidChange: (Config) -> Void = { _ in }

    init(paths: AppPaths) {
        self.paths = paths
        usage = (try? JSONFile.read(Usage.self, from: paths.usageFile)) ?? Usage()
    }

    // MARK: - 設定とデータの読み込み

    /// 設定を読み直す。壊れたファイルは上書きせず、問題を知らせる。
    @discardableResult
    func reloadFiles() -> Bool {
        var succeeded = true
        do {
            if let loaded = try TOMLFile.read(Config.self, from: paths.configFile) {
                config = loaded
            } else {
                config = Config()
                try TOMLFile.write(config, to: paths.configFile)
            }
        } catch {
            succeeded = false
            notify("config.toml を読み込めません: \(Self.describe(error))", true)
        }
        configDidChange(config)
        refresh()
        return succeeded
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

    /// アプリとシステム設定の一覧をバックグラウンドで更新する。
    func rescan() async {
        (apps, settingsPanes) = await Task.detached { (InstalledApp.scan(), SettingsPane.scan()) }.value
        refresh()
    }

    // MARK: - 画面遷移

    /// ランチャーを開くときに呼ぶ。画面を指定しなければ、前回閉じたときの画面と入力内容を復元する。
    func present(_ screen: Screen? = nil) {
        focusToken += 1
        guard let screen else {
            isShowingActions = false
            focusedField = .query
            refresh()
            return
        }
        if case .root = screen { stack = [.root] } else { stack = [.root, screen] }
        resetInput()
    }

    func push(_ screen: Screen) {
        stack.append(screen)
        resetInput()
    }

    func pop() {
        guard stack.count > 1 else { return }
        stack.removeLast()
        resetInput()
    }

    private func resetInput() {
        stopRecordingHotkey()
        isShowingActions = false
        focusedField = .query
        query = ""
        selection = 0
        refresh(keepingSelection: false)
    }

    func escape() {
        if isShowingActions {
            isShowingActions = false
        } else if stack.count > 1 {
            pop()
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
            selection = (selection + delta + items.count) % items.count
        }
    }

    /// 続きの画面がある項目なら進む。アプリは、うっかり起動しないよう対象にしない。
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
        case .shortcutForm: []
        }
        if selection != 0, let index = items.firstIndex(where: { $0.id == selectedID }) {
            selection = index
        } else {
            selection = min(selection, max(0, items.count - 1))
        }
    }

    var emptyMessage: String {
        if !query.isEmpty { return "「\(query)」に一致するものはありません" }
        return "項目がありません"
    }

    private func rootItems() -> [Item] {
        let now = Date()
        let query = query.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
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
            return recent + rest.filter { !shown.contains($0.id) }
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
        return results
    }

    /// エイリアスやホットキーを設定できる項目。
    func launchableItems() -> [Item] {
        (commandItems() + apps.map(appItem) + settingsPanes.map(settingsItem)).map { item in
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
            command("config", "設定ファイルを開く", "slider.horizontal.3", .iconGray,
                    keywords: "settings config preferences 環境設定") { [self] in open(paths.configFile) },
            command("reload", "設定を再読み込み", "arrow.clockwise", .iconGray,
                    keywords: "reload refresh") { [self] in
                let succeeded = reloadFiles()
                Task {
                    await rescan()
                    if succeeded { notify("再読み込みしました", false) }
                }
                hide()
            },
            command("launcher-hotkey", "Railgun を開くホットキーを変更", "command", .iconGray,
                    keywords: "launcher hotkey shortcut", presentation: .window) { [self] in
                editShortcut(id: ShortcutDraft.launcherID, title: "Railgun を開く")
            },
            command("reset-position", "ウインドウの位置を元に戻す", "macwindow", .iconGray,
                    keywords: "reset window position") { [self] in resetWindowPosition() },
            command("quit", "Railgun を終了", "power", .iconGray,
                    keywords: "quit exit") { NSApp.terminate(nil) },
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
}
