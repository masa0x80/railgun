import RailgunCore
import SwiftUI

/// 辞書
extension LauncherModel {
    func dictionaryItems() -> [Item] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return searchDictionary(query).map { word in
            Item(
                id: "word:" + word.title, title: word.title, icon: .symbol("character.book.closed", .iconAmber),
                detail: ItemDetail(word: word),
                actions: [
                    ItemAction("辞書アプリで開く") { [self] in
                        // 「はし【橋】」のような見出しは、【】の前の語で引く
                        let term = word.title.prefix { $0 != "【" }
                        var url = URLComponents()
                        url.scheme = "dict"
                        url.host = ""
                        url.path = "/" + term
                        if let url = url.url { open(url) }
                    },
                    ItemAction("語釈をコピー") { [self] in copy(word.text) },
                    ItemAction("見出し語をコピー") { [self] in copy(word.title) },
                ])
        }
    }
}
