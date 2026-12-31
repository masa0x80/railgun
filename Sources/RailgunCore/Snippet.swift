import Foundation

public struct Snippet: Identifiable, Equatable, Sendable {
    /// 起動中に項目を見分けるためだけの値。ファイルには書かない
    public let id: UUID
    public var name: String
    public var text: String
    public var keyword: String?
    public var tags: [String]

    public init(id: UUID = UUID(), name: String, text: String, keyword: String? = nil, tags: [String] = []) {
        self.id = id
        self.name = name
        self.text = text
        self.keyword = keyword
        self.tags = tags
    }

    /// 「git, 作業」のような入力をタグに分ける。空のものと重複は除く。
    public static func tags(from text: String) -> [String] {
        var seen: Set<String> = []
        return text.split { ",、，".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// snippets.toml の読み書き。1 件を「名前 = 本文」と書き、キーワードやタグがあれば
/// 「名前 = { keyword = キーワード, tags = [タグ], text = 本文 }」と書く。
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
            var snippet = Snippet(name: name, text: text)
            switch value?[["keyword"]] {
            case nil: break
            case .string(let keyword)?: snippet.keyword = keyword
            default: throw document.error(at: name, "「\(name)」の keyword を文字列で書いてください")
            }
            let tagsError = document.error(at: name, "「\(name)」の tags を文字列の配列で書いてください")
            switch value?[["tags"]] {
            case nil: break
            case .array(let tags)?:
                snippet.tags = try tags.map { tag in
                    guard case .string(let tag) = tag else { throw tagsError }
                    return tag
                }
            default: throw tagsError
            }
            return snippet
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
        guard snippet.keyword != nil || !snippet.tags.isEmpty else { return .string(snippet.text) }
        var table = ["text": TOMLValue.string(snippet.text)]
        table["keyword"] = snippet.keyword.map { .string($0) }
        if !snippet.tags.isEmpty { table["tags"] = .array(snippet.tags.map { .string($0) }) }
        return .table(table)
    }
}

extension [Snippet] {
    /// 読み直したとき、内容が同じものは前の ID を引き継ぐ。編集中や選択中の項目を見失わないようにする。
    public func inheritingIDs(from previous: [Snippet]) -> [Snippet] {
        var candidates = previous
        return map { snippet in
            guard let index = candidates.firstIndex(where: {
                $0.name == snippet.name && $0.text == snippet.text && $0.keyword == snippet.keyword
                    && $0.tags == snippet.tags
            }) else { return snippet }
            return candidates.remove(at: index)
        }
    }
}

/// 本文を `{?名前}` `{?名前=初期値}` `{?名前=選択肢|選択肢}` の前後で分けたもの。
public struct SnippetPart: Equatable, Sendable {
    public let text: String
    /// 貼り付けるときに入力する値の名前。普通の文字なら nil
    public let placeholder: String?
    /// 入力欄に最初から入れておく値
    public var defaultValue: String?
    /// 2 つ以上の値から選ぶもの。先頭が初期値になる
    public var choices: [String] = []
}

extension Snippet {
    /// 貼り付けるときに入力する値の名前。出てくる順に並べ、同じ名前は 1 つにまとめる
    public var placeholders: [String] {
        var seen: Set<String> = []
        return Self.parts(of: text).compactMap(\.placeholder).filter { seen.insert($0).inserted }
    }

    /// 名前ごとの初期値。同じ名前に複数あれば、最初のものを使う
    public var defaultValues: [String: String] {
        Self.parts(of: text).reduce(into: [:]) { result, part in
            if let name = part.placeholder, result[name] == nil { result[name] = part.defaultValue }
        }
    }

    /// 名前ごとの選択肢。自由に入力するものは含まない
    public var choices: [String: [String]] {
        Self.parts(of: text).reduce(into: [:]) { result, part in
            if let name = part.placeholder, result[name] == nil, !part.choices.isEmpty { result[name] = part.choices }
        }
    }

    /// `\{` と `\}` は波かっこそのものなので、区切りとして扱わない。`${?}` のように名前のないものは普通の文字とみなす。
    public static func parts(of text: String) -> [SnippetPart] {
        var parts: [SnippetPart] = []
        var end = text.startIndex
        for match in text.matches(of: /\\[{}]|\{\?((?:\\[{}]|\\(?![{}])|[^{}\\\n])+)\}/) {
            guard let content = match.1 else { continue }
            let fields = content.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = unescaped(String(fields[0])).trimmingCharacters(in: .whitespaces)
            if name.isEmpty { continue }
            let values = fields.count > 1 ? self.values(in: String(fields[1])) : []
            if end < match.range.lowerBound {
                parts.append(SnippetPart(text: String(text[end..<match.range.lowerBound]), placeholder: nil))
            }
            parts.append(SnippetPart(
                text: String(match.0), placeholder: name, defaultValue: values.first,
                choices: values.count > 1 ? values : []))
            end = match.range.upperBound
        }
        if end < text.endIndex { parts.append(SnippetPart(text: String(text[end...]), placeholder: nil)) }
        return parts
    }

    /// `|` で区切られた値。`\|` は区切りにしない。空のものと重複は除く。
    private static func values(in text: String) -> [String] {
        var values = [""]
        for match in text.matches(of: /\\\||\||[^\\|]+|\\/) {
            switch match.0 {
            case "|": values.append("")
            case #"\|"#: values[values.count - 1] += "|"
            default: values[values.count - 1] += match.0
            }
        }
        var seen: Set<String> = []
        return values.map { unescaped($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// `\{` と `\}` を `{` と `}` に直す。
    public static func unescaped(_ text: String) -> String { text.replacing(/\\([{}])/) { $0.1 } }
}

/// スニペット内の `{date}` や `{?名前}` を展開する。
public struct SnippetRenderer {
    public struct Output: Equatable {
        public let text: String
        /// `{cursor}` や未入力の値の位置に戻すため、貼り付け後に左へ動かす文字数
        public let cursorOffsetFromEnd: Int
        /// カーソルの位置が決められているか。末尾のこともある
        public let placesCursor: Bool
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

    /// values は `{?名前}` に入れる値。値がないものはそのまま残す。
    /// unfilled があれば、`{cursor}` よりも優先して、最初に出てくるその値を取り除いて、そこにカーソルを置く。
    public func render(_ template: String, values: [String: String] = [:], unfilled: Set<String> = []) -> Output {
        var result = ""
        var cursor: Int?
        var unfilledPosition: Int?
        for part in Snippet.parts(of: template) {
            if let placeholder = part.placeholder {
                // 入力された値の中の {date} などは展開しない
                if unfilledPosition == nil, unfilled.contains(placeholder) {
                    unfilledPosition = result.count
                } else {
                    result += values[placeholder] ?? part.text
                }
            } else {
                expand(part.text, into: &result, cursor: &cursor)
            }
        }
        let position = unfilledPosition ?? cursor
        return Output(
            text: result, cursorOffsetFromEnd: position.map { result.count - $0 } ?? 0, placesCursor: position != nil)
    }

    private func expand(_ template: String, into result: inout String, cursor: inout Int?) {
        // 1 回の走査で置き換えるので、クリップボードの中身が再展開されることはない
        let pattern = /\\([{}])|\{(clipboard|datetime|date|time|day|uuid|cursor)((?:\s+[a-z]+="[^"]*")*)\s*\}/
        var rest = template[...]
        while let match = rest.firstMatch(of: pattern) {
            result += rest[..<match.range.lowerBound]
            rest = rest[match.range.upperBound...]

            if let brace = match.1 {
                result += brace
                continue
            }
            guard let kind = match.2 else { continue }
            var attributes: [String: String] = [:]
            for attribute in (match.3 ?? "").matches(of: /([a-z]+)="([^"]*)"/) {
                attributes[String(attribute.1)] = String(attribute.2)
            }
            switch kind {
            case "clipboard": result += clipboard
            case "uuid": result += UUID().uuidString
            case "cursor": cursor = cursor ?? result.count
            default: result += date(kind: String(kind), attributes: attributes)
            }
        }
        result += rest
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

/// シェルの入力行でキーワードを展開するための一覧。
/// 1 件は「キーワード・種類・カーソルの左側・右側」の 4 つで、それぞれの後に NUL を置く。
/// 種類は、すぐ実行するなら 1、値の入力が必要なら ?、それ以外は空。
public enum ShellKeywords {
    public static func text(for snippets: [Snippet]) -> String {
        let renderer = SnippetRenderer(clipboard: "")
        var seen: Set<String> = []
        return snippets.compactMap { snippet -> String? in
            guard let keyword = snippet.keyword, !keyword.isEmpty, !dependsOnTime(snippet.text),
                  seen.insert(keyword).inserted else { return nil }
            // 初期値のない値は、貼り付けるときと同じように、最初の 1 つを消してカーソルを置く
            var values = snippet.defaultValues
            let unfilled = Set(snippet.placeholders.filter { values[$0] == nil })
            for name in unfilled { values[name] = "?" + name }
            let output = renderer.render(snippet.text, values: values, unfilled: unfilled)
            let kind = !snippet.placeholders.isEmpty ? "?" : output.placesCursor ? "" : "1"
            return [
                keyword, kind, String(output.text.dropLast(output.cursorOffsetFromEnd)),
                String(output.text.suffix(output.cursorOffsetFromEnd)),
            ].map { $0 + "\0" }.joined()
        }.joined()
    }

    /// 日付やクリップボードなど、使うときまで決まらないものは、前もって書き出せない。
    private static func dependsOnTime(_ text: String) -> Bool {
        text.contains(/\{(clipboard|datetime|date|time|day|uuid)[\s}]/)
    }
}

/// 入力された文字列の末尾がスニペットのキーワードと一致したかを調べる。
public struct KeywordTracker {
    private var typed: [(character: Character, time: TimeInterval)] = []
    private static let capacity = 100
    /// これ以上あいていれば、続けて入力した単語とはみなさない（秒）
    private static let wordGap: TimeInterval = 0.3

    public init() {}

    public mutating func reset() { typed = [] }

    public mutating func deleteBackward() { _ = typed.popLast() }

    /// time は入力した時刻。間隔だけを使うので、基準はどこでもよい。
    public mutating func type(_ text: String, at time: TimeInterval) {
        typed += text.map { ($0, time) }
        typed.removeFirst(max(0, typed.count - Self.capacity))
    }

    /// 末尾がキーワードと一致するスニペット。複数あれば、キーワードの長いものを選ぶ。
    public func match(in snippets: [Snippet]) -> Snippet? {
        snippets
            .filter { $0.keyword.map(endsWith) ?? false }
            .max { ($0.keyword?.count ?? 0) < ($1.keyword?.count ?? 0) }
    }

    private func endsWith(_ keyword: String) -> Bool {
        guard let first = keyword.first, typed.suffix(keyword.count).map(\.character) == Array(keyword) else { return false }
        // 英数字で始まるキーワードは、単語の途中では展開しない
        guard first.isLetter || first.isNumber else { return true }
        let start = typed.count - keyword.count
        guard start > 0 else { return true }
        let previous = typed[start - 1]
        // ページャーを閉じる q のように、文字として残らない操作のキーも届くので、間があいていれば無関係とみなす
        return !(previous.character.isLetter || previous.character.isNumber)
            || typed[start].time - previous.time >= Self.wordGap
    }
}
