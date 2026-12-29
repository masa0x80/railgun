import Foundation

public struct Snippet: Identifiable, Equatable, Sendable {
    /// 起動中に項目を見分けるためだけの値。ファイルには書かない
    public let id: UUID
    public var name: String
    public var text: String
    public var keyword: String?

    public init(id: UUID = UUID(), name: String, text: String, keyword: String? = nil) {
        self.id = id
        self.name = name
        self.text = text
        self.keyword = keyword
    }
}

/// snippets.toml の読み書き。1 件を「名前 = 本文」と書き、キーワードがあれば
/// 「名前 = { keyword = キーワード, text = 本文 }」と書く。
public enum SnippetFile {
    /// ファイルがなければ空、壊れていれば例外を投げる。
    public static func read(from url: URL) throws -> [Snippet] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try decode(String(contentsOf: url, encoding: .utf8))
    }

    /// 変わった項目だけを書き換え、手で書いたコメントや並びを残す。
    /// current は読み込み済みの内容で、ID を引き継ぐために使う。ファイルがなければ、これを元に作る。
    public static func update(
        _ url: URL, current: [Snippet], _ change: (inout [Snippet]) -> Void
    ) throws -> [Snippet] {
        let exists = FileManager.default.fileExists(atPath: url.path)
        let text = exists ? try String(contentsOf: url, encoding: .utf8) : self.text(for: current)
        let old = try decode(text).inheritingIDs(from: current)
        var new = old
        change(&new)
        let updated = try updated(text, from: old, to: new)
        if updated != text || !exists { try Data(updated.utf8).writeFollowingSymlinks(to: url) }
        return try decode(updated).inheritingIDs(from: new)
    }

    static func decode(_ text: String) throws -> [Snippet] {
        let document = try TOMLDocument(text)
        return try document.keys.map { name in
            let value = document.root[[name]]
            if case .string(let text)? = value { return Snippet(name: name, text: text) }
            guard case .string(let text)? = value?[["text"]] else {
                throw document.error(at: name, "「\(name)」の本文（text）を文字列で書いてください")
            }
            switch value?[["keyword"]] {
            case nil: return Snippet(name: name, text: text)
            case .string(let keyword)?: return Snippet(name: name, text: text, keyword: keyword)
            default: throw document.error(at: name, "「\(name)」の keyword を文字列で書いてください")
            }
        }
    }

    static func updated(_ text: String, from old: [Snippet], to new: [Snippet]) throws -> String {
        if let name = Dictionary(grouping: new, by: \.name).first(where: { $0.value.count > 1 })?.key {
            throw try TOMLDocument(text).error(at: name, "「\(name)」という名前がすでにあります")
        }
        if var document = try? TOMLDocument(text), (try? apply(from: old, to: new, in: &document)) != nil,
           let result = try? decode(document.text), table(result) == table(new) { return document.text }
        // 部分的に書き換えられない書き方なら、全体を書き直す
        return self.text(for: new)
    }

    private static func apply(from old: [Snippet], to new: [Snippet], in document: inout TOMLDocument) throws {
        var old = old
        for index in old.indices {
            guard let name = new.first(where: { $0.id == old[index].id })?.name, name != old[index].name else { continue }
            try document.rename(old[index].name, to: name)
            old[index].name = name
        }
        try document.apply(from: table(old), to: table(new))
    }

    static func text(for snippets: [Snippet]) -> String {
        snippets.map { "\(TOMLValue.key($0.name)) = \(value($0).text)\n" }.joined()
    }

    private static func table(_ snippets: [Snippet]) -> TOMLValue {
        .table(Dictionary(snippets.map { ($0.name, value($0)) }) { $1 })
    }

    private static func value(_ snippet: Snippet) -> TOMLValue {
        guard let keyword = snippet.keyword else { return .string(snippet.text) }
        return .table(["keyword": .string(keyword), "text": .string(snippet.text)])
    }
}

extension [Snippet] {
    /// 読み直したとき、内容が同じものは前の ID を引き継ぐ。編集中や選択中の項目を見失わないようにする。
    public func inheritingIDs(from previous: [Snippet]) -> [Snippet] {
        var candidates = previous
        return map { snippet in
            guard let index = candidates.firstIndex(where: {
                $0.name == snippet.name && $0.text == snippet.text && $0.keyword == snippet.keyword
            }) else { return snippet }
            return candidates.remove(at: index)
        }
    }
}

/// スニペット内の `{date}` などを展開する。
public struct SnippetRenderer {
    public struct Output: Equatable {
        public let text: String
        /// `{cursor}` の位置に戻すため、貼り付け後に左へ動かす文字数
        public let cursorOffsetFromEnd: Int
    }

    public var clipboard: String
    public var now: Date
    public var locale: Locale
    public var timeZone: TimeZone

    public init(clipboard: String, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current) {
        self.clipboard = clipboard
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
    }

    public func render(_ template: String) -> Output {
        // 1 回の走査で置き換えるので、クリップボードの中身が再展開されることはない
        let pattern = /\{(clipboard|datetime|date|time|day|uuid|cursor)((?:\s+[a-z]+="[^"]*")*)\s*\}/
        var result = ""
        var cursor: Int?
        var rest = template[...]
        while let match = rest.firstMatch(of: pattern) {
            result += rest[..<match.range.lowerBound]
            rest = rest[match.range.upperBound...]

            var attributes: [String: String] = [:]
            for attribute in match.2.matches(of: /([a-z]+)="([^"]*)"/) {
                attributes[String(attribute.1)] = String(attribute.2)
            }
            switch match.1 {
            case "clipboard": result += clipboard
            case "uuid": result += UUID().uuidString
            case "cursor": cursor = cursor ?? result.count
            case let kind: result += date(kind: String(kind), attributes: attributes)
            }
        }
        result += rest
        return Output(text: result, cursorOffsetFromEnd: cursor.map { max(0, result.count - $0) } ?? 0)
    }

    private func date(kind: String, attributes: [String: String]) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var date = now
        for match in (attributes["offset"] ?? "").matches(of: /([+-]?\d+)([mhdMy])/) {
            guard let value = Int(match.1) else { continue }
            let component: Calendar.Component = switch match.2 {
            case "m": .minute
            case "h": .hour
            case "d": .day
            case "M": .month
            default: .year
            }
            date = calendar.date(byAdding: component, value: value, to: date) ?? date
        }

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        if let format = attributes["format"] {
            formatter.dateFormat = format
        } else if kind == "day" {
            formatter.dateFormat = "EEEE"
        } else {
            formatter.dateStyle = kind == "time" ? .none : .medium
            formatter.timeStyle = kind == "date" ? .none : .short
        }
        return formatter.string(from: date)
    }
}

/// 入力された文字列の末尾がスニペットのキーワードと一致したかを調べる。
public struct KeywordTracker {
    private var buffer = ""
    private static let capacity = 100

    public init() {}

    public mutating func reset() { buffer = "" }

    public mutating func deleteBackward() { if !buffer.isEmpty { buffer.removeLast() } }

    public mutating func type(_ text: String, snippets: [Snippet]) -> Snippet? {
        buffer += text
        if buffer.count > Self.capacity { buffer = String(buffer.suffix(Self.capacity)) }
        let match = snippets
            .filter { snippet in
                guard let keyword = snippet.keyword, !keyword.isEmpty, buffer.hasSuffix(keyword) else {
                    return false
                }
                // 英数字で始まるキーワードは、単語の途中では展開しない
                guard keyword.first!.isLetter || keyword.first!.isNumber else { return true }
                guard let previous = buffer.dropLast(keyword.count).last else { return true }
                return !(previous.isLetter || previous.isNumber)
            }
            .max { ($0.keyword?.count ?? 0) < ($1.keyword?.count ?? 0) }
        if match != nil { reset() }
        return match
    }
}
