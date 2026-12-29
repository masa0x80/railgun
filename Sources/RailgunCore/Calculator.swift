import Foundation

/// 四則演算・べき乗・剰余・パーセント・関数に対応した電卓。
public enum Calculator {
    /// 計算式として解釈できないとき（単なる数値や単語を含む）は nil を返す。
    public static func evaluate(_ input: String) -> Double? {
        guard input.count <= 500, let tokens = tokenize(input), isExpression(tokens) else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.parse(), value.isFinite else { return nil }
        return value
    }

    /// 浮動小数点の誤差が見えないよう有効 15 桁で整形する。
    public static func format(_ value: Double, grouping: Bool = false) -> String {
        if value == 0 { return "0" }
        let isPlain = abs(value) < 1e15 && abs(value) >= 1e-6
        guard isPlain else { return String(format: "%.15g", value) }

        let integerDigits = Int(log10(abs(value)).rounded(.down)) + 1
        var text = String(format: "%.\(max(0, 15 - integerDigits))f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        guard grouping else { return text }

        let negative = text.hasPrefix("-")
        let parts = text.drop(while: { $0 == "-" }).split(separator: ".", maxSplits: 1)
        var grouped = ""
        for (index, digit) in parts[0].enumerated() {
            if index > 0, (parts[0].count - index) % 3 == 0 { grouped.append(",") }
            grouped.append(digit)
        }
        return (negative ? "-" : "") + grouped + (parts.count > 1 ? "." + parts[1] : "")
    }

    // MARK: - 字句解析

    enum Token: Equatable {
        case number(Double)
        case name(String)
        case symbol(Character)
    }

    /// 日本語入力のまま打った全角文字や「ー」「・」も演算子として扱う。
    private static let aliases: [Character: Character] = [
        "×": "*", "÷": "/", "−": "-", "–": "-", "ー": "-", "・": "/",
    ]

    private static func tokenize(_ input: String) -> [Token]? {
        let folded = input.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
        let chars = folded.map { aliases[$0] ?? $0 }
        var tokens: [Token] = []
        var i = 0

        func isDigit(_ index: Int) -> Bool {
            index < chars.count && chars[index].isASCII && chars[index].isNumber
        }

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
            } else if isDigit(i) || (c == "." && isDigit(i + 1)) {
                var text = ""
                var seenDot = false
                while i < chars.count {
                    if isDigit(i) {
                        text.append(chars[i])
                    } else if chars[i] == ".", !seenDot {
                        seenDot = true
                        text.append(".")
                    } else if chars[i] == ",", !seenDot,
                              isDigit(i + 1), isDigit(i + 2), isDigit(i + 3), !isDigit(i + 4) {
                        // 桁区切りのカンマ
                    } else {
                        break
                    }
                    i += 1
                }
                // 指数表記（1e5, 1e-5）
                if i < chars.count, chars[i] == "e" {
                    let signed = i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-")
                    let start = i + (signed ? 2 : 1)
                    if isDigit(start) {
                        text += "e" + (signed ? String(chars[i + 1]) : "")
                        i = start
                        while isDigit(i) {
                            text.append(chars[i])
                            i += 1
                        }
                    }
                }
                guard let number = Double(text) else { return nil }
                tokens.append(.number(number))
            } else if c.isASCII, c.isLetter {
                var name = ""
                while i < chars.count, chars[i].isASCII, chars[i].isLetter || chars[i].isNumber {
                    name.append(chars[i])
                    i += 1
                }
                tokens.append(.name(name))
            } else if c == "π" {
                tokens.append(.name("pi"))
                i += 1
            } else if c == "*", i + 1 < chars.count, chars[i + 1] == "*" {
                tokens.append(.symbol("^"))
                i += 2
            } else if "+-*/%^()".contains(c) {
                tokens.append(.symbol(c))
                i += 1
            } else if c == "=", i == chars.count - 1 {
                i += 1
            } else {
                return nil
            }
        }
        return tokens
    }

    /// 「5」「-5」「e」のような計算不要の入力を除外する。
    private static func isExpression(_ tokens: [Token]) -> Bool {
        if tokens.count == 2, tokens[0] == .symbol("-") || tokens[0] == .symbol("+") { return false }
        return tokens.count >= 2
    }

    // MARK: - 構文解析

    private struct Parser {
        let tokens: [Token]
        var position = 0
        var depth = 0

        init(tokens: [Token]) { self.tokens = tokens }

        private struct Value {
            var number: Double
            var isPercent = false
        }

        private var current: Token? { position < tokens.count ? tokens[position] : nil }

        private mutating func accept(_ symbol: Character) -> Bool {
            guard current == .symbol(symbol) else { return false }
            position += 1
            return true
        }

        mutating func parse() -> Double? {
            guard let value = expression(), position == tokens.count else { return nil }
            return value.number
        }

        private mutating func expression() -> Value? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 100, var lhs = term() else { return nil }
            while true {
                let sign: Double
                if accept("+") { sign = 1 } else if accept("-") { sign = -1 } else { return lhs }
                guard let rhs = term() else { return nil }
                // 「200 + 10%」は 220 とする
                let amount = rhs.isPercent ? lhs.number * rhs.number : rhs.number
                lhs = Value(number: lhs.number + sign * amount)
            }
        }

        private mutating func term() -> Value? {
            guard var lhs = unary() else { return nil }
            while true {
                if accept("*") {
                    guard let rhs = unary() else { return nil }
                    lhs = Value(number: lhs.number * rhs.number)
                } else if accept("/") {
                    guard let rhs = unary() else { return nil }
                    lhs = Value(number: lhs.number / rhs.number)
                } else if accept("%") {
                    guard let rhs = unary() else { return nil }
                    lhs = Value(number: lhs.number.truncatingRemainder(dividingBy: rhs.number))
                } else if allowsImplicitMultiplication {
                    guard let rhs = unary() else { return nil }
                    lhs = Value(number: lhs.number * rhs.number)
                } else {
                    return lhs
                }
            }
        }

        /// 「2(3+4)」「2pi」のような乗算記号の省略
        private var allowsImplicitMultiplication: Bool {
            guard position > 0, let current else { return false }
            switch tokens[position - 1] {
            case .number, .symbol(")"): break
            default: return false
            }
            switch current {
            case .name, .symbol("("): return true
            default: return false
            }
        }

        private mutating func unary() -> Value? {
            var negative = false
            while true {
                if accept("-") { negative.toggle() } else if !accept("+") { break }
            }
            guard var value = power() else { return nil }
            if negative { value.number.negate() }
            return value
        }

        private mutating func power() -> Value? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 100, var base = primary() else { return nil }
            if current == .symbol("%"), !isOperandStart(position + 1) {
                position += 1
                base = Value(number: base.number / 100, isPercent: true)
            }
            if accept("^") {
                guard let exponent = unary() else { return nil }
                return Value(number: pow(base.number, exponent.number))
            }
            return base
        }

        /// `%` の直後に被演算子があれば剰余、なければパーセントとみなす。
        private func isOperandStart(_ index: Int) -> Bool {
            guard index < tokens.count else { return false }
            switch tokens[index] {
            case .number, .name, .symbol("("): return true
            default: return false
            }
        }

        private mutating func primary() -> Value? {
            guard let token = current else { return nil }
            position += 1
            switch token {
            case .number(let number):
                return Value(number: number)
            case .symbol("("):
                guard let value = expression(), accept(")") else { return nil }
                return Value(number: value.number)
            case .name("pi"):
                return Value(number: .pi)
            case .name("e"):
                return Value(number: M_E)
            case .name(let name):
                guard let function = Calculator.functions[name], accept("("),
                      let argument = expression(), accept(")") else { return nil }
                return Value(number: function(argument.number))
            case .symbol:
                return nil
            }
        }
    }

    /// sin(pi) などがちょうど 0 になるよう微小な誤差を丸める。
    private static func snap(_ value: Double) -> Double { abs(value) < 1e-15 ? 0 : value }

    private static let functions: [String: @Sendable (Double) -> Double] = [
        "sqrt": { $0.squareRoot() },
        "cbrt": { cbrt($0) },
        "abs": { abs($0) },
        "round": { $0.rounded() },
        "floor": { $0.rounded(.down) },
        "ceil": { $0.rounded(.up) },
        "ln": { log($0) },
        "log": { log10($0) },
        "log10": { log10($0) },
        "log2": { log2($0) },
        "exp": { exp($0) },
        "sin": { snap(sin($0)) },
        "cos": { snap(cos($0)) },
        "tan": { snap(tan($0)) },
        "asin": { asin($0) },
        "acos": { acos($0) },
        "atan": { atan($0) },
    ]
}
