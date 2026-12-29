import Foundation

public enum FuzzyMatcher {
    /// 大文字小文字・全角半角・ひらがなカタカナの違いを吸収する。
    public static func fold(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.applyingTransform(.hiraganaToKatakana, reverse: false) ?? folded
    }

    /// 候補のうち最も高いスコアを返す。空白区切りの語はすべて一致する必要がある。
    public static func score(query: String, candidates: [String]) -> Int? {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(Array.init)
        if words.isEmpty { return 0 }
        return candidates.compactMap { candidate -> Int? in
            let target = Array(fold(candidate))
            var total = 0
            for word in words {
                guard let score = score(word: word, target: target) else { return nil }
                total += score
            }
            return total / words.count
        }.max()
    }

    private static func score(word: [Character], target: [Character]) -> Int? {
        guard word.count <= target.count else { return nil }
        if word == target { return 1000 }
        let lengthPenalty = min(target.count - word.count, 50)

        var substring: Int?
        for start in 0...(target.count - word.count) where target[start] == word[0] {
            guard target[start..<(start + word.count)].elementsEqual(word) else { continue }
            if start == 0 { return 900 - lengthPenalty }
            let score = (isBoundary(target, start) ? 750 : 500) - lengthPenalty
            substring = max(substring ?? 0, score)
        }
        if let substring { return substring }
        // 「vsc」→「Visual Studio Code」のような飛び飛びの一致。
        // 語頭か直前の文字の続きだけを許し、無関係な候補が並ぶのを防ぐ。
        return matchesBoundaries(word[...], target, from: 0, previous: nil) ? 300 - lengthPenalty : nil
    }

    private static func isBoundary(_ target: [Character], _ index: Int) -> Bool {
        index == 0 || !(target[index - 1].isLetter || target[index - 1].isNumber)
    }

    private static func matchesBoundaries(
        _ word: ArraySlice<Character>, _ target: [Character], from: Int, previous: Int?
    ) -> Bool {
        guard let first = word.first else { return true }
        guard from < target.count else { return false }
        for index in from..<target.count where target[index] == first {
            let follows = previous.map { index == $0 + 1 } ?? false
            guard follows || isBoundary(target, index) else { continue }
            if matchesBoundaries(word.dropFirst(), target, from: index + 1, previous: index) { return true }
        }
        return false
    }
}
