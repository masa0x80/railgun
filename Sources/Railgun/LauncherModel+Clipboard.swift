import RailgunCore
import SwiftUI

/// クリップボードの履歴
extension LauncherModel {
    func clipboardItems() -> [Item] {
        var notices: [Item] = []
        if config.clipboard.enabled, query.isEmpty, ClipboardMonitor.isBlockedByPrivacySetting {
            notices.append(Item(
                id: "clipboard-permission", title: "クリップボードの読み取りを常に許可してください",
                subtitle: "現在は記録を停止しています", icon: .symbol("exclamationmark.triangle", .iconAmber),
                section: "権限",
                actions: [ItemAction("システム設定を開く") { [self] in
                    open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!)
                }]))
        }
        let sorted = clipboard.items.filter(\.isPinned) + clipboard.items.filter { !$0.isPinned }
        return notices + sorted.filter { query.isEmpty || matchesText(query, $0.searchText) }.map(clipboardItem)
    }

    private func clipboardItem(_ item: ClipboardItem) -> Item {
        var detail = ItemDetail(metadata: [
            ("コピー元", item.sourceApp ?? "不明"),
            ("日時", item.date.formatted(date: .abbreviated, time: .shortened)),
        ])
        let title: String
        let icon: ItemIcon
        var extra: [ItemAction] = []
        switch item.content {
        case .text(let text):
            title = String(text.prefix(300)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            icon = .symbol("text.alignleft", .iconGray)
            detail.text = String(text.prefix(20000))
            detail.isMonospaced = true
            detail.metadata.append(("文字数", text.count.formatted()))
            extra.append(ItemAction("スニペットとして保存", key: "s") { [self] in
                push(.snippetForm(.init(snippet: Snippet(name: "", text: text), isNew: true)))
            })
        case .image(let fileName):
            title = "画像"
            icon = .image(clipboard.imageURL(fileName: fileName))
            detail.imageURL = clipboard.imageURL(fileName: fileName)
        case .files(let paths):
            title = paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            icon = .file(paths[0])
            detail.text = paths.joined(separator: "\n")
            detail.files = paths.map { URL(fileURLWithPath: $0) }
        }
        func paste(keepsFormatting: Bool) {
            copyClipboardItem(item, keepsFormatting)
            hide()
            if !pasteCurrent() { notify(Self.pasteUnavailable, false) }
        }
        let isRich = item.richFileName != nil
        if isRich {
            detail.metadata.append(("書式", "あり（⌘R で書式ごと貼り付け）"))
            extra.insert(ItemAction("リッチテキストのまま貼り付け", key: "r") { paste(keepsFormatting: true) }, at: 0)
        }
        return Item(
            id: item.id.uuidString, title: title, icon: icon,
            section: item.isPinned ? "ピン留め" : "履歴", detail: detail,
            actions: [
                ItemAction(isRich ? "プレーンテキストで貼り付け" : "貼り付け") { paste(keepsFormatting: false) },
                ItemAction("コピー") { [self] in
                    copyClipboardItem(item, false)
                    hide()
                    notify("コピーしました", false)
                },
            ] + extra + [
                ItemAction(item.isPinned ? "ピン留めを外す" : "ピン留め", key: "p") { [self] in
                    clipboard.togglePin(id: item.id)
                    refresh()
                },
                ItemAction("削除", key: "d", isDestructive: true) { [self] in
                    clipboard.delete(id: item.id)
                    refresh()
                },
                ItemAction("ピン留め以外をすべて削除", isDestructive: true) { [self] in
                    push(.confirmation(.init(message: "ピン留め以外の履歴をすべて削除しますか？", confirmTitle: "すべて削除") { [self] in
                        clipboard.removeAllUnpinned()
                        refresh()
                    }))
                },
            ])
    }
}
