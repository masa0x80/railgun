import RailgunCore
import SwiftUI

/// ブラウザーと Rex のタブ
extension LauncherModel {
    func tabApps(_ source: TabSource) -> [TabApp] { tabApps().filter { $0.source == source } }

    /// アプリごとに並行して読み込み、終わったものから表示する。それまでは前回の一覧を出しておく。
    func reloadTabs(_ source: TabSource) {
        let openedID = selectedItem?.id
        for app in tabApps(source) where loadingTabApps.insert(app.id).inserted {
            Task {
                do {
                    tabResults[app.id] = .success(try await loadTabs(app))
                } catch {
                    tabResults[app.id] = .failure(error)
                }
                loadingTabApps.remove(app.id)
                guard case .tabs(let current) = screen else { return }
                // 前回の選択が残っていても、入力を待っているタブがあれば選ぶ。読み込み中に選択を動かしていたら、そのままにする
                let isUntouched = current == source && selectedItem?.id == openedID
                refresh()
                if isUntouched, query.isEmpty, items.first?.section == Self.waitingSection { selection = 0 }
            }
        }
    }

    private static let waitingSection = "入力待ち"

    static func status(_ status: OpenTab.Status) -> ItemStatus {
        switch status.state {
        case .blocked: ItemStatus(label: waitingSection, symbol: "exclamationmark.bubble.fill", color: .iconAmber)
        case .error: ItemStatus(label: "エラー", symbol: "xmark.octagon.fill", color: .iconRed)
        case .working: ItemStatus(label: "実行中", symbol: "circle.dotted", color: .iconBlue)
        case .done: ItemStatus(label: "完了", symbol: "checkmark.circle.fill", color: .iconGreen)
        case .idle: ItemStatus(label: "待機中", symbol: "circle", color: .iconGray)
        }
    }

    func tabItems(_ source: TabSource) -> [Item] {
        let query = query.trimmingCharacters(in: .whitespaces)
        var problems: [Item] = []
        var found: [(item: Item, score: Int)] = []
        for app in tabApps(source) {
            switch tabResults[app.id] {
            case .success(let tabs):
                for tab in tabs {
                    // タイトルに一致したものを先に、URL やアプリの名前も含めて一致したものを後に出す
                    let text = [tab.title, tab.subtitle, tab.url ?? "", app.name, tab.status.map { Self.status($0).label } ?? ""].joined(separator: " ")
                    guard let score = FuzzyMatcher.score(query: query, candidates: [tab.title])
                        ?? (matchesText(query, text) ? 0 : nil) else { continue }
                    var item = tabItem(tab, in: app)
                    let isWaiting = query.isEmpty && tab.status?.state == .blocked
                    if isWaiting { item.section = Self.waitingSection }
                    if !query.isEmpty { item.section = "検索結果" }
                    // 入力を待っているものを上に集める
                    found.append((item, isWaiting ? .max : score))
                }
            case .failure(let error) where query.isEmpty:
                problems.append(tabProblemItem(error, in: app))
            default: break
            }
        }
        // 点数が同じなら、タブの並び順を保つ
        let sorted = found.enumerated().sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }
        return sorted.map(\.element.item) + problems
    }

    private func tabItem(_ tab: OpenTab, in app: TabApp) -> Item {
        var actions = [ItemAction("表示") { [self] in
            hide()
            Task {
                do {
                    try await showTab(tab, app)
                } catch {
                    notify("\(app.name) のタブを表示できません: \(error.localizedDescription)", true)
                }
            }
        }]
        if let url = tab.url { actions.append(ItemAction("URL をコピー") { [self] in copy(url) }) }
        if app.source == .browser, !canCaptureWindows() {
            actions.append(ItemAction("ウインドウの画像を許可") { [self] in
                // 一度断っていると確認が出ないので、設定の画面も開く
                requestWindowCapture()
                open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            })
        }
        return Item(
            id: "tab:\(app.id):\(tab.windowID):\(tab.id)", title: tab.title, subtitle: tab.subtitle,
            accessory: app.source == .browser ? app.name : "", status: tab.status.map(Self.status),
            icon: .file(app.url.path), section: app.name,
            detail: ItemDetail(tab: (tab, app)), actions: actions)
    }

    private func tabProblemItem(_ error: any Error, in app: TabApp) -> Item {
        let action = if case TabError.notPermitted = error {
            ItemAction("システム設定を開く") { [self] in
                open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
            }
        } else {
            ItemAction("もう一度読み込む") { [self] in reloadTabs(app.source) }
        }
        return Item(
            id: "tab-problem:" + app.id, title: "\(app.name) のタブを読み取れません", subtitle: error.localizedDescription,
            icon: .symbol("exclamationmark.triangle", .iconAmber), section: "読み取れないアプリ", actions: [action])
    }
}
