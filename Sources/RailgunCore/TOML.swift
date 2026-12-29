import Foundation

/// 設定ファイルで使う TOML の値。日時と、テーブルの配列（[[名前]]）は扱わない。
public enum TOMLValue: Equatable, Sendable {
    case string(String)
    case integer(Int)
    case float(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])

    subscript(path: ArraySlice<String>) -> TOMLValue? {
        guard let key = path.first else { return self }
        guard case .table(let table) = self else { return nil }
        return table[key]?[path.dropFirst()]
    }

    /// path の値を置き換える。nil なら取り除く。
    func setting(_ path: ArraySlice<String>, to value: TOMLValue?) -> TOMLValue? {
        guard let key = path.first else { return value }
        var table: [String: TOMLValue] = if case .table(let table) = self { table } else { [:] }
        table[key] = (table[key] ?? .table([:])).setting(path.dropFirst(), to: value)
        return .table(table)
    }

    /// 1 つの値としての表記。長い配列は 1 行に 1 つずつ書く。
    var text: String {
        switch self {
        case .string(let value): return value.contains("\n") ? Self.quoteLines(value) : Self.quote(value)
        case .integer(let value): return String(value)
        case .float(let value): return String(value)
        case .bool(let value): return String(value)
        case .array(let values):
            let line = inlineText
            return line.count <= 80 ? line : "[\n" + values.map { "  \($0.inlineText),\n" }.joined() + "]"
        case .table(let table):
            guard !table.isEmpty else { return "{}" }
            return "{ " + table.sorted { $0.key < $1.key }
                .map { "\(Self.key($0.key)) = \($0.value.inlineText)" }.joined(separator: ", ") + " }"
        }
    }

    /// 長い配列も 1 行にまとめた表記。インラインテーブルでは、項目の間で改行できない
    private var inlineText: String {
        guard case .array(let values) = self else { return text }
        return "[" + values.map(\.inlineText).joined(separator: ", ") + "]"
    }

    static func key(_ key: String) -> String {
        !key.isEmpty && key.unicodeScalars.allSatisfy(TOMLDocument.isBareKey) ? key : quote(key)
    }

    /// 複数行の文字列は、改行をそのまま書く。
    private static func quoteLines(_ value: String) -> String {
        var text = value.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .map { quote(String($0)).dropFirst().dropLast() }.joined(separator: "\n")
        // 終わりの """ と紛れなければ、引用符もそのまま書く
        let plain = text.replacing("\\\"", with: "\"")
        if !value.contains("\"\"\""), !value.contains("\\"), !value.hasSuffix("\"") { text = plain }
        return "\"\"\"\n" + text + "\"\"\""
    }

    private static func quote(_ value: String) -> String {
        var text = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "\n": text += "\\n"
            case "\r": text += "\\r"
            case "\t": text += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F: text += String(format: "\\u%04X", scalar.value)
            default: text.unicodeScalars.append(scalar)
            }
        }
        return text + "\""
    }
}

extension TOMLValue: Codable {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: any Decoder) throws {
        if let c = try? decoder.container(keyedBy: Key.self) {
            self = .table(try c.allKeys.reduce(into: [:]) { $0[$1.stringValue] = try c.decode(TOMLValue.self, forKey: $1) })
            return
        }
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? c.decode(Double.self) {
            self = .float(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else {
            self = .array(try c.decode([TOMLValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if case .table(let table) = self {
            var c = encoder.container(keyedBy: Key.self)
            for (key, value) in table { try c.encode(value, forKey: Key(stringValue: key)) }
            return
        }
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let value): try c.encode(value)
        case .integer(let value): try c.encode(value)
        case .float(let value): try c.encode(value)
        case .bool(let value): try c.encode(value)
        case .array(let values): try c.encode(values)
        case .table: break
        }
    }
}

public struct TOMLError: LocalizedError, Equatable {
    public let line: Int
    public let message: String
    public var errorDescription: String? { "\(line) 行目: \(message)" }
}

/// 値がどこに書かれているかも覚えておき、コメントや並びを残したまま一部だけを書き換えられる TOML。
struct TOMLDocument {
    private struct Statement {
        let path: [String]
        let key: Range<Int>
        let range: Range<Int>
        let value: Range<Int>
    }

    private struct Header {
        let path: [String]
        let range: Range<Int>
    }

    private var source: [Unicode.Scalar]
    private var position = 0
    private(set) var root = TOMLValue.table([:])
    private var statements: [Statement] = []
    private var headers: [Header] = []
    /// a.b = 1 の a のように、キーの途中で作られたテーブル
    private var dotted: Set<[String]> = []

    var text: String { String(String.UnicodeScalarView(source)) }

    /// 最上位のキー。書かれている順に並ぶ
    var keys: [String] {
        let paths = statements.map { ($0.range.lowerBound, $0.path[0]) } + headers.map { ($0.range.lowerBound, $0.path[0]) }
        var seen: Set<String> = []
        return paths.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }

    func error(at key: String, _ message: String) -> TOMLError {
        let start = (statements.filter { $0.path[0] == key }.map(\.range) + headers.filter { $0.path[0] == key }.map(\.range))
            .map(\.lowerBound).min() ?? 0
        return TOMLError(line: line(at: start), message: message)
    }

    init(_ text: String) throws {
        source = Array(text.unicodeScalars)
        if source.first == "\u{FEFF}" { source.removeFirst() }
        try parse()
    }

    /// 何もないところから作る。最上位のテーブルだけを見出しにし、その中のテーブルは 1 行で書く。
    static func text(for table: [String: TOMLValue]) -> String {
        var values = ""
        var sections: [String] = []
        for (key, value) in table.sorted(by: { $0.key < $1.key }) {
            let name = TOMLValue.key(key)
            if case .table(let table) = value {
                sections.append("[\(name)]\n" + lines(table))
            } else {
                values += "\(name) = \(value.text)\n"
            }
        }
        return ((values.isEmpty ? [] : [values]) + sections).joined(separator: "\n")
    }

    private static func lines(_ table: [String: TOMLValue]) -> String {
        table.sorted { $0.key < $1.key }.map { "\(TOMLValue.key($0.key)) = \($0.value.text)\n" }.joined()
    }

    // MARK: - 書き換え

    /// old から new への変更を反映する。
    mutating func apply(from old: TOMLValue?, to new: TOMLValue?, at path: [String] = []) throws {
        guard old != new else { return }
        if case .table(let oldTable)? = old, case .table(let newTable)? = new,
           path.count <= 1 || root[path[...]] != nil {
            for key in Set(oldTable.keys).union(newTable.keys).sorted() {
                try apply(from: oldTable[key], to: newTable[key], at: path + [key])
            }
        } else {
            try set(path, to: new)
        }
    }

    /// 最上位のキーの名前だけを、その場で変える。
    mutating func rename(_ key: String, to name: String) throws {
        if let statement = statements.first(where: { $0.path == [key] }) {
            try replace(statement.key, with: TOMLValue.key(name) + " ")
        } else if let header = headers.first(where: { $0.path == [key] }) {
            try replace(header.range, with: "[\(TOMLValue.key(name))]")
        } else {
            throw error(at: key, "\(key) の名前を変えられません")
        }
    }

    private mutating func append(_ section: String) throws {
        let gap = source.isEmpty ? "" : source.last == "\n" ? "\n" : "\n\n"
        try replace(source.count..<source.count, with: gap + section)
    }

    private mutating func set(_ path: [String], to value: TOMLValue?) throws {
        if let statement = statements.first(where: { path.starts(with: $0.path) }) {
            // 値そのものか、それを含むインラインテーブルを書き直す
            if let updated = root[statement.path[...]]?.setting(path.dropFirst(statement.path.count), to: value) {
                try replace(statement.value, with: updated.text)
            } else {
                try replace(wholeLines(statement.range), with: "")
            }
            return
        }
        // テーブルとして書かれていれば、いったん見出しごと取り除く
        while let range = statements.last(where: { $0.path.starts(with: path) })?.range
            ?? headers.last(where: { $0.path.starts(with: path) })?.range {
            try replace(wholeLines(range), with: "")
        }
        guard let value else { return }

        func line(_ keys: ArraySlice<String>) -> String {
            keys.map(TOMLValue.key).joined(separator: ".") + " = " + value.text
        }
        let header = headers.filter { path.count > $0.path.count && path.starts(with: $0.path) }
            .max { $0.path.count < $1.path.count }
        if let header {
            let end = headers.first { $0.range.lowerBound > header.range.lowerBound }?.range.lowerBound ?? source.count
            let last = statements.last { $0.range.lowerBound > header.range.lowerBound && $0.range.lowerBound < end }
            try insert(line(path[header.path.count...]), after: last?.range ?? header.range)
        } else if path.count > 1, !statements.contains(where: { $0.path.count > 1 && $0.path[0] == path[0] && isTopLevel($0) }) {
            try append("[\(TOMLValue.key(path[0]))]\n\(line(path[1...]))\n")
        } else if let last = statements.last(where: isTopLevel) {
            try insert(line(path[...]), after: last.range)
        } else if headers.isEmpty {
            try append(line(path[...]) + "\n")
        } else {
            try replace(0..<0, with: line(path[...]) + "\n\n")
        }
    }

    private func isTopLevel(_ statement: Statement) -> Bool {
        statement.range.lowerBound < headers.first?.range.lowerBound ?? source.count
    }

    /// 行末のコメントと改行まで含めた範囲
    private func wholeLines(_ range: Range<Int>) -> Range<Int> {
        let start = source[..<range.lowerBound].lastIndex(of: "\n").map { $0 + 1 } ?? 0
        let end = source[range.upperBound...].firstIndex(of: "\n").map { $0 + 1 } ?? source.count
        return start..<end
    }

    private mutating func insert(_ line: String, after range: Range<Int>) throws {
        let end = wholeLines(range).upperBound
        try replace(end..<end, with: source[end - 1] == "\n" ? line + "\n" : "\n" + line + "\n")
    }

    private mutating func replace(_ range: Range<Int>, with text: String) throws {
        source.replaceSubrange(range, with: text.unicodeScalars)
        try parse()
    }

    // MARK: - 読み取り

    static func isBareKey(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "_", "-": true
        default: false
        }
    }

    private var current: Unicode.Scalar? { position < source.count ? source[position] : nil }

    private func error(_ message: String) -> TOMLError {
        TOMLError(line: line(at: position), message: message)
    }

    private func line(at position: Int) -> Int {
        1 + source[..<min(position, source.count)].count { $0 == "\n" }
    }

    private func isNext(_ text: String) -> Bool {
        source[position...].starts(with: text.unicodeScalars)
    }

    private mutating func consume(_ text: String) -> Bool {
        guard isNext(text) else { return false }
        position += text.unicodeScalars.count
        return true
    }

    private mutating func expect(_ text: String) throws {
        if !consume(text) { throw error("\(text) が必要です") }
    }

    private mutating func skipSpaces() {
        while current == " " || current == "\t" { position += 1 }
    }

    /// 空白・改行・コメントを読み飛ばす。
    private mutating func skipBlank() {
        while let scalar = current {
            if scalar == "#" {
                while let scalar = current, scalar != "\n" { position += 1 }
            } else if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                position += 1
            } else {
                return
            }
        }
    }

    private mutating func endLine() throws {
        skipSpaces()
        guard let scalar = current, scalar != "#", scalar != "\n", !isNext("\r\n") else { return }
        throw error("1 行に書けるのは 1 つだけです")
    }

    private mutating func parse() throws {
        position = 0
        root = .table([:])
        statements = []
        headers = []
        dotted = []
        var prefix: [String] = []
        while true {
            skipBlank()
            guard current != nil else { return }
            let start = position
            if consume("[") {
                if current == "[" { throw error("テーブルの配列（[[名前]]）には対応していません") }
                prefix = try parseKey()
                try expect("]")
                try open(prefix)
                headers.append(Header(path: prefix, range: start..<position))
            } else {
                let key = try parseKey()
                let keyEnd = position
                try expect("=")
                skipSpaces()
                let valueStart = position
                let value = try parseValue()
                for count in 1..<max(1, key.count) { dotted.insert(prefix + key.prefix(count)) }
                try define(prefix + key, value)
                statements.append(Statement(
                    path: prefix + key, key: start..<keyEnd, range: start..<position, value: valueStart..<position))
            }
            try endLine()
        }
    }

    private mutating func open(_ path: [String]) throws {
        if headers.contains(where: { $0.path == path }) || dotted.contains(path) {
            throw error("[\(path.joined(separator: "."))] が重複しています")
        }
        if root[path[...]] == nil {
            try define(path, .table([:]))
        } else if statements.contains(where: { path.starts(with: $0.path) }) {
            throw error("\(path.joined(separator: ".")) が重複しています")
        }
    }

    private mutating func define(_ path: [String], _ value: TOMLValue) throws {
        // 値として書かれたもの（インラインテーブルを含む）には、後から書き足せない
        if root[path[...]] != nil || statements.contains(where: { path.starts(with: $0.path) }) {
            throw error("\(path.joined(separator: ".")) が重複しています")
        }
        root = root.setting(path[...], to: value) ?? root
    }

    private mutating func parseKey() throws -> [String] {
        var path: [String] = []
        repeat {
            skipSpaces()
            if current == "\"" || current == "'" {
                if isNext("\"\"\"") || isNext("'''") { throw error("キーは 1 行で書いてください") }
                path.append(try parseString())
            } else {
                let start = position
                while let scalar = current, Self.isBareKey(scalar) { position += 1 }
                guard position > start else {
                    throw error("キーを読み取れません（英数字と - _ 以外を含むキーは \" で囲みます）")
                }
                path.append(String(String.UnicodeScalarView(source[start..<position])))
            }
            skipSpaces()
        } while consume(".")
        return path
    }

    private mutating func parseValue() throws -> TOMLValue {
        switch current {
        case "\"", "'": return .string(try parseString())
        case "[":
            position += 1
            var values: [TOMLValue] = []
            while true {
                skipBlank()
                if consume("]") { return .array(values) }
                values.append(try parseValue())
                skipBlank()
                if !consume(",") {
                    try expect("]")
                    return .array(values)
                }
            }
        case "{":
            position += 1
            var table = TOMLValue.table([:])
            while true {
                skipBlank()
                if consume("}") { return table }
                let key = try parseKey()
                try expect("=")
                skipSpaces()
                let value = try parseValue()
                for count in 1...key.count {
                    guard let existing = table[key[..<count]] else { break }
                    if case .table = existing, count < key.count { continue }
                    throw error("\(key.joined(separator: ".")) が重複しています")
                }
                table = table.setting(key[...], to: value) ?? table
                skipBlank()
                if !consume(",") {
                    try expect("}")
                    return table
                }
            }
        default: return try parseLiteral()
        }
    }

    private mutating func parseLiteral() throws -> TOMLValue {
        let start = position
        while let scalar = current, Self.isBareKey(scalar) || "+.:".unicodeScalars.contains(scalar) { position += 1 }
        let word = String(String.UnicodeScalarView(source[start..<position]))
        if word == "true" { return .bool(true) }
        if word == "false" { return .bool(false) }
        for (prefix, radix, digits) in [("0x", 16, "[0-9a-fA-F]"), ("0o", 8, "[0-7]"), ("0b", 2, "[01]")]
        where word.wholeMatch(prefix + "\(digits)+(_\(digits)+)*") {
            if let value = Int(word.dropFirst(2).replacing("_", with: ""), radix: radix) { return .integer(value) }
        }
        let integer = "[+-]?(0|[1-9][0-9]*(_[0-9]+)*)"
        let number = word.replacing("_", with: "")
        if word.wholeMatch(integer), let value = Int(number) { return .integer(value) }
        let digits = "[0-9]+(_[0-9]+)*"
        if word.wholeMatch(integer + "(\\.\(digits))?([eE][+-]?\(digits))?"), let value = Double(number), value.isFinite {
            return .float(value)
        }
        position = start
        throw error(word.isEmpty ? "値がありません" : "値を読み取れません: \(word)（文字は \" で囲みます）")
    }

    private mutating func parseString() throws -> String {
        let quote = current == "\"" ? "\"" : "'"
        let isLiteral = quote == "'"
        let isMultiline = consume(quote + quote + quote)
        if isMultiline {
            _ = consume("\r\n") || consume("\n")
        } else {
            position += 1
        }
        let closing = isMultiline ? quote + quote + quote : quote
        var result = String.UnicodeScalarView()
        while let scalar = current {
            if isNext(closing) {
                // 終わりの引用符の直前には、同じ引用符を 2 つまで書ける
                while isMultiline, isNext(quote + closing) {
                    result.append(scalar)
                    position += 1
                }
                position += closing.unicodeScalars.count
                return String(result)
            }
            if scalar == "\n", !isMultiline { break }
            position += 1
            if scalar == "\\", !isLiteral {
                try parseEscape(into: &result, isMultiline: isMultiline)
            } else {
                result.append(scalar)
            }
        }
        throw error("文字列が \(closing) で閉じられていません")
    }

    private mutating func parseEscape(into result: inout String.UnicodeScalarView, isMultiline: Bool) throws {
        let escapes: [Unicode.Scalar: Unicode.Scalar] = [
            "b": "\u{8}", "t": "\t", "n": "\n", "f": "\u{C}", "r": "\r", "\"": "\"", "\\": "\\",
        ]
        guard let scalar = current else { return }
        if let character = escapes[scalar] {
            position += 1
            result.append(character)
        } else if scalar == "u" || scalar == "U" {
            let digits = source[(position + 1)...].prefix(scalar == "u" ? 4 : 8)
            guard digits.count == (scalar == "u" ? 4 : 8), digits.allSatisfy(\.properties.isASCIIHexDigit),
                  let code = UInt32(String(String.UnicodeScalarView(digits)), radix: 16),
                  let character = Unicode.Scalar(code) else { throw error("\\\(scalar) の文字コードが正しくありません") }
            position += 1 + digits.count
            result.append(character)
        } else {
            // 行末の \ は、次の行の先頭の空白までをつなげる
            let start = position
            skipSpaces()
            guard isMultiline, current == "\n" || isNext("\r\n") else {
                position = start
                throw error("\\\(scalar) は使えません（\\ そのものは \\\\ と書くか、' で囲みます）")
            }
            while let scalar = current, scalar.properties.isWhitespace { position += 1 }
        }
    }
}

private extension String {
    func wholeMatch(_ pattern: String) -> Bool {
        range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }
}
