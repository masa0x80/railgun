import Foundation

/// 「明日10時に歯医者」のような文章を、日時と残りの文章に分ける。
public struct DateText: Equatable, Sendable {
    public var title: String
    public var start: Date
    /// 「14:00-15:30」のように終わりまで書かれているとき
    public var end: Date?
    public var hasTime: Bool

    /// 日時が含まれていなければ nil。
    public static func parse(_ text: String, now: Date = Date()) -> DateText? {
        func title(removing range: Range<String.Index>) -> String {
            let rest = text.replacingCharacters(in: range, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return rest.isEmpty ? text : rest
        }

        // 「30分後」は NSDataDetector が読み取れない
        if let match = text.firstMatch(of: /([0-9]{1,4})(分|時間|日)後に?/), let amount = Int(match.1) {
            let unit: Calendar.Component = match.2 == "分" ? .minute : match.2 == "時間" ? .hour : .day
            guard let date = Calendar.current.date(byAdding: unit, value: amount, to: now) else { return nil }
            return DateText(title: title(removing: match.range), start: date, hasTime: unit != .day)
        }

        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let date = match.date, let range = Range(match.range, in: text) else { return nil }
        // 日付だけのときは正午が返るので、時刻が書かれているかを文字で見分ける
        let hasTime = text[range].contains(/[0-9０-９一二三四五六七八九十](?::|：|時|\s*[ap]\.?m)|正午|noon/.ignoresCase())
        return DateText(
            title: title(removing: range), start: date,
            end: hasTime && match.duration > 0 ? date.addingTimeInterval(match.duration) : nil, hasTime: hasTime)
    }
}
