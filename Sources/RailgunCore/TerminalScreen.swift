import Foundation

/// 色の付いたターミナルの画面。`rex capture --format=vt` の結果を読み取る。
public struct TerminalScreen: Equatable, Sendable {
    /// 同じ書式が続く部分。色は 0xRRGGBB で、nil なら画面の既定の色
    public struct Run: Equatable, Sendable {
        public var text = ""
        public var foreground: UInt32?
        public var background: UInt32?
        public var isBold = false
        public var isDim = false
        public var isItalic = false

        public init(text: String = "", foreground: UInt32? = nil, background: UInt32? = nil, isBold: Bool = false) {
            self.text = text
            self.foreground = foreground
            self.background = background
            self.isBold = isBold
        }
    }

    public var lines: [[Run]]
    public var foreground: UInt32
    public var background: UInt32

    /// 最も長い行の桁数。全角は 2 桁と数える
    public var columns: Int {
        lines.map { $0.reduce(0) { $0 + $1.text.unicodeScalars.reduce(0) { $0 + Self.width($1) } } }.max() ?? 0
    }

    /// 最後の lines 行を読み取る。palette は `OSC 4` の並びで、足りない色は標準のものを使う。
    public init(_ text: String, palette: String = "", lines count: Int) {
        let colors = Self.palette(palette)
        // 16 番と 231 番は色の立方体の両端で、Rex ではテーマの背景と文字の色になる
        (background, foreground) = (colors[16], colors[231])

        // 履歴は長いことがあるので、書式の引き継ぎに少し余裕を持たせて、最後のほうだけを読む
        var rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).suffix(count + 200)
        while let last = rows.last, Self.isBlank(last) { rows.removeLast() }

        var style = Style()
        var result: [[Run]] = []
        for row in rows { result.append(Self.parse(row, &style, colors, (foreground, background))) }
        lines = result.suffix(count)
    }

    private struct Style {
        var run = Run()
        var isInverse = false
    }

    private static func isBlank(_ row: Substring) -> Bool {
        row.replacing(/\u{1B}\[[0-9;:]*m/, with: "").allSatisfy(\.isWhitespace)
    }

    private static func parse(
        _ row: Substring, _ style: inout Style, _ colors: [UInt32], _ base: (foreground: UInt32, background: UInt32)
    ) -> [Run] {
        var runs: [Run] = []
        var text = String.UnicodeScalarView()
        func flush() {
            guard !text.isEmpty else { return }
            var run = style.run
            run.text = String(text)
            if style.isInverse {
                (run.foreground, run.background) = (run.background ?? base.background, run.foreground ?? base.foreground)
            }
            runs.append(run)
            text.removeAll()
        }
        let scalars = Array(row.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            guard scalar == "\u{1B}" else {
                // 桁がずれないよう、ほかのフォントにないアイコンは空白に置き換える
                if scalar.value >= 0x20 { text.append(scalar.properties.generalCategory == .privateUse ? " " : scalar) }
                continue
            }
            guard index < scalars.count else { break }
            let kind = scalars[index]
            index += 1
            if kind == "[" {
                let start = index
                while index < scalars.count, !(0x40...0x7E).contains(scalars[index].value) { index += 1 }
                guard index < scalars.count else { break }
                if scalars[index] == "m" {
                    flush()
                    apply(String(String.UnicodeScalarView(scalars[start..<index])), to: &style, colors)
                }
                index += 1
            } else if kind == "]" {
                // リンクなど。BEL か ST で終わる
                while index < scalars.count, scalars[index] != "\u{07}", scalars[index] != "\u{1B}" { index += 1 }
                index += index < scalars.count && scalars[index] == "\u{1B}" ? 2 : 1
            } else if "()*+".unicodeScalars.contains(kind) {
                index += 1
            }
        }
        flush()
        return runs
    }

    private static func apply(_ parameters: String, to style: inout Style, _ colors: [UInt32]) {
        let groups = parameters.split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.split(separator: ":").map { Int($0) ?? 0 } }
        var index = 0
        while index < groups.count {
            var group = groups[index]
            index += 1
            let code = group.first ?? 0
            // 38;5;n のように ; で区切った色も、38:5:n と同じ形にそろえる
            if [38, 48, 58].contains(code), group.count == 1, index < groups.count {
                let length = groups[index].first == 5 ? 2 : 4
                group += groups[index..<min(index + length, groups.count)].map { $0.first ?? 0 }
                index += length
            }
            switch code {
            case 0: style = Style()
            case 1: style.run.isBold = true
            case 2: style.run.isDim = true
            case 3: style.run.isItalic = true
            case 7: style.isInverse = true
            case 22: (style.run.isBold, style.run.isDim) = (false, false)
            case 23: style.run.isItalic = false
            case 27: style.isInverse = false
            case 30...37: style.run.foreground = colors[code - 30]
            case 38: style.run.foreground = color(group, colors)
            case 39: style.run.foreground = nil
            case 40...47: style.run.background = colors[code - 40]
            case 48: style.run.background = color(group, colors)
            case 49: style.run.background = nil
            case 90...97: style.run.foreground = colors[code - 82]
            case 100...107: style.run.background = colors[code - 92]
            default: break
            }
        }
    }

    private static func color(_ group: [Int], _ colors: [UInt32]) -> UInt32? {
        if group.count >= 3, group[1] == 5 { return colors.indices.contains(group[2]) ? colors[group[2]] : nil }
        guard group.count >= 5, group[1] == 2 else { return nil }
        return group.suffix(3).reduce(0) { $0 << 8 | UInt32(min(max($1, 0), 255)) }
    }

    private static func palette(_ text: String) -> [UInt32] {
        var colors: [UInt32] = [
            0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
            0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF,
        ]
        let levels: [UInt32] = [0, 95, 135, 175, 215, 255]
        for red in levels { for green in levels { for blue in levels { colors.append(red << 16 | green << 8 | blue) } } }
        for step in 0..<24 { colors.append(UInt32(8 + step * 10) * 0x010101) }
        for match in text.matches(of: /\]4;(\d+);rgb:([0-9a-fA-F]{2})[0-9a-fA-F]*\/([0-9a-fA-F]{2})[0-9a-fA-F]*\/([0-9a-fA-F]{2})/) {
            guard let index = Int(match.1), colors.indices.contains(index),
                  let value = UInt32(match.2 + match.3 + match.4, radix: 16) else { continue }
            colors[index] = value
        }
        return colors
    }

    private static func width(_ scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 0x0300...0x036F, 0x200B...0x200F, 0xFE00...0xFE0F: 0
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1FAFF, 0x20000...0x3FFFD: 2
        default: 1
        }
    }
}
