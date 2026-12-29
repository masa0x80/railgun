import Foundation

/// macOS の辞書の項目（XHTML）を、段落に分けた文章に変換する。
public enum DictionaryMarkup {
    public enum Style: Sendable { case body, headword, label, example }

    public struct Run: Equatable, Sendable {
        public var text: String
        public var style: Style

        public init(text: String, style: Style) {
            self.text = text
            self.style = style
        }
    }

    public struct Paragraph: Equatable, Sendable {
        public var indent: Int
        public var runs: [Run]
        public var text: String { runs.map(\.text).joined() }

        public init(indent: Int, runs: [Run]) {
            self.indent = indent
            self.runs = runs
        }
    }

    /// 解析できないときは nil。
    public static func parse(_ xhtml: String) -> [Paragraph]? {
        let builder = Builder()
        let parser = XMLParser(data: Data(xhtml.utf8))
        parser.delegate = builder
        guard parser.parse() else { return nil }
        builder.finishParagraph()
        let paragraphs = joiningMarkers(builder.paragraphs)
        return paragraphs.isEmpty ? nil : paragraphs
    }

    /// 「1」「①」「•」だけの段落は、続く段落の先頭に付ける。
    private static func joiningMarkers(_ paragraphs: [Paragraph]) -> [Paragraph] {
        var result: [Paragraph] = []
        var marker: Paragraph?
        for var paragraph in paragraphs {
            if let pending = marker {
                paragraph.runs.insert(Run(text: pending.text + " ", style: .label), at: 0)
                paragraph.indent = pending.indent
                marker = nil
            }
            let text = paragraph.text
            // 正規表現は遅いので、短い段落だけを調べる
            if text.utf16.count <= 3, text.wholeMatch(of: /(?:[0-9]{1,2}|[a-z]|[\u{2460}-\u{2473}\u{32D0}-\u{32FE}•])[.]?/) != nil {
                marker = paragraph
            } else {
                result.append(paragraph)
            }
        }
        if let marker { result.append(marker) }
        return result
    }

    private final class Builder: NSObject, XMLParserDelegate {
        private struct Element {
            var style: Style
            var indent: Int
            var isBlock: Bool
            var isHidden: Bool
        }

        var paragraphs: [Paragraph] = []
        private var runs: [Run] = []
        private var indent: Int?
        private var elements = [Element(style: .body, indent: 0, isBlock: false, isHidden: false)]
        private static let blockTags: Set = ["p", "div", "li", "tr", "br", "h1", "h2", "h3", "h4"]

        func parser(
            _: XMLParser, didStartElement name: String, namespaceURI _: String?, qualifiedName _: String?,
            attributes: [String: String]
        ) {
            let classes = Set((attributes["class"] ?? "").split(separator: " ").map(String.init))
            var element = elements[elements.count - 1]
            // x_xd0〜 は、どの辞書でも字下げの深さを表す
            let depth = classes.compactMap { name in
                name.hasPrefix("x_xd") ? name.dropFirst(4).first?.wholeNumberValue : nil
            }.max()
            element.isBlock = depth != nil || classes.contains("x_xh0") || classes.contains("x_xo0")
                || classes.contains("x_xoh") || Self.blockTags.contains(name)
            if let depth { element.indent = depth }
            element.isHidden = element.isHidden || ["head", "style", "script"].contains(name)
            if classes.contains("hw") {
                element.style = .headword
            } else if !classes.isDisjoint(with: ["eg", "ex", "exg"]) {
                element.style = .example
            } else if element.style == .body, !classes.isDisjoint(with: ["pos", "posg", "gr", "x_xoh"]) {
                element.style = .label
            }
            if element.isBlock { finishParagraph() }
            elements.append(element)
        }

        func parser(_: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?) {
            if elements.count > 1, elements.removeLast().isBlock { finishParagraph() }
        }

        func parser(_: XMLParser, foundCharacters string: String) {
            guard let element = elements.last, !element.isHidden else { return }
            var text = ""
            for character in string where !(character.isWhitespace && text.last == " ") {
                text.append(character.isWhitespace ? " " : character)
            }
            if runs.last?.text.last == " " { text = String(text.drop { $0 == " " }) }
            // 発音記号の前で区切りの縦線が重なることがある
            if runs.last?.text.hasSuffix("| ") == true, text.hasPrefix("| ") { text.removeFirst(2) }
            guard !text.isEmpty else { return }
            if runs.last?.style == element.style {
                runs[runs.count - 1].text += text
            } else {
                runs.append(Run(text: text, style: element.style))
            }
            indent = indent ?? element.indent
        }

        func finishParagraph() {
            defer { runs = []; indent = nil }
            while let first = runs.first {
                runs[0].text = String(first.text.drop { $0 == " " })
                if runs[0].text.isEmpty { runs.removeFirst() } else { break }
            }
            while let last = runs.last {
                runs[runs.count - 1].text = String(last.text.reversed().drop { $0 == " " }.reversed())
                if runs[runs.count - 1].text.isEmpty { runs.removeLast() } else { break }
            }
            if !runs.isEmpty { paragraphs.append(Paragraph(indent: indent ?? 0, runs: runs)) }
        }
    }
}
