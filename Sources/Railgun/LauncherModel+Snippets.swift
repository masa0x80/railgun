import AppKit
import RailgunCore
import SwiftUI

/// スニペットの検索と編集
extension LauncherModel {
    struct SnippetDraft {
        var snippet: Snippet
        var isNew: Bool
    }

    func snippetItems() -> [Item] {
        let matched = snippets
            .filter { query.isEmpty || matches(query, [$0.name, $0.keyword ?? ""]) || matchesText(query, $0.text) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(snippetItem)
        guard matched.isEmpty else { return matched }
        return [Item(
            id: "new-snippet", title: "スニペットを作成", icon: .symbol("plus", .iconViolet), opensScreen: true,
            actions: [ItemAction("作成") { [self] in editSnippet(nil) }])]
    }

    private func snippetItem(_ snippet: Snippet) -> Item {
        Item(
            id: snippet.id.uuidString, title: snippet.name, accessory: snippet.keyword ?? "",
            icon: .symbol("quote.opening", .iconViolet), section: "スニペット",
            detail: ItemDetail(text: snippet.text, isMonospaced: true),
            actions: [
                ItemAction("貼り付け") { [self] in
                    let output = render(snippet)
                    hide()
                    if !pasteSnippet(output) {
                        copy(output.text)
                        notify(Self.pasteUnavailable, false)
                    }
                },
                ItemAction("コピー") { [self] in copy(render(snippet).text) },
                ItemAction("編集", key: "e") { [self] in editSnippet(snippet) },
                ItemAction("新規作成", key: "n") { [self] in editSnippet(nil) },
                ItemAction("削除", key: "d", isDestructive: true) { [self] in
                    push(.confirmation(.init(message: "「\(snippet.name)」を削除しますか？", confirmTitle: "削除") { [self] in
                        updateSnippets { $0.removeAll { $0.id == snippet.id } }
                    }))
                },
            ])
    }

    func render(_ snippet: Snippet) -> SnippetRenderer.Output {
        // 必要なときだけクリップボードを読む（macOS が確認を出すことがあるため）
        let current = snippet.text.contains("{clipboard") ? NSPasteboard.general.string(forType: .string) : nil
        return SnippetRenderer(clipboard: current ?? "").render(snippet.text)
    }

    func editSnippet(_ snippet: Snippet?) {
        push(.snippetForm(.init(snippet: snippet ?? Snippet(name: "", text: ""), isNew: snippet == nil)))
    }

    func saveSnippet(_ draft: SnippetDraft) {
        var snippet = draft.snippet
        snippet.name = snippet.name.trimmingCharacters(in: .whitespaces)
        let keyword = snippet.keyword?.trimmingCharacters(in: .whitespaces) ?? ""
        snippet.keyword = keyword.isEmpty ? nil : keyword
        guard !snippet.name.isEmpty, !snippet.text.isEmpty else {
            notify("名前と本文を入力してください", true)
            return
        }
        if snippets.contains(where: { $0.id != snippet.id && $0.name == snippet.name }) {
            notify("「\(snippet.name)」という名前のスニペットがすでにあります", true)
            return
        }
        if let other = snippets.first(where: { $0.id != snippet.id && $0.keyword != nil && $0.keyword == snippet.keyword }) {
            notify("キーワードは「\(other.name)」で使われています", true)
            return
        }
        let saved = updateSnippets { snippets in
            if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
                snippets[index] = snippet
            } else {
                snippets.append(snippet)
            }
        }
        if saved { pop() }
    }

    /// ファイルを直接編集した内容を失わないよう、読み直してから変更する。壊れていれば書き込まない。
    @discardableResult
    private func updateSnippets(_ change: (inout [Snippet]) -> Void) -> Bool {
        do {
            snippets = try SnippetFile.update(paths.snippetsFile, current: snippets, change)
        } catch {
            notify("snippets.toml を更新できません: \(Self.describe(error))", true)
            return false
        }
        refresh()
        return true
    }
}
