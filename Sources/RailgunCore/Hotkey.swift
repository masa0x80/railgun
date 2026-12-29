/// 「option+space」のような文字列で表すショートカット。
public struct Hotkey: Equatable, Sendable {
    public let keyCode: UInt32
    /// Carbon の修飾キーのビット
    public let modifiers: UInt32

    public init?(_ text: String) {
        var modifiers: UInt32 = 0
        var keyCode: UInt32?
        for part in text.lowercased().split(separator: "+").map({ $0.filter { !$0.isWhitespace } }) {
            switch part {
            case "cmd", "command": modifiers |= 0x0100
            case "shift": modifiers |= 0x0200
            case "opt", "option", "alt": modifiers |= 0x0800
            case "ctrl", "control": modifiers |= 0x1000
            default:
                guard keyCode == nil, let code = Self.keyCodes[part] else { return nil }
                keyCode = code
            }
        }
        // 修飾キーなし・Shift だけでは通常の文字入力を奪ってしまう（F キーは除く）
        guard let keyCode, modifiers & ~0x0200 != 0 || Self.functionKeys.contains(keyCode) else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 押されたキーから作る。使えない組み合わせなら nil。
    public init?(keyCode: UInt32, modifiers: UInt32) {
        guard let name = Self.keyNames[keyCode] else { return nil }
        self.init((Self.modifierNames.filter { modifiers & $0.bit != 0 }.map(\.name) + [name]).joined(separator: "+"))
    }

    /// 設定ファイルに書く形（例: cmd+shift+v）
    public var text: String {
        (Self.modifierNames.filter { modifiers & $0.bit != 0 }.map(\.name) + [Self.keyNames[keyCode] ?? ""])
            .joined(separator: "+")
    }

    /// 画面に出す形（例: ⇧⌘V）
    public var symbol: String {
        let key = Self.keyNames[keyCode] ?? ""
        let symbols = ["return": "⏎", "tab": "⇥", "space": "Space", "left": "←", "right": "→", "down": "↓", "up": "↑"]
        return Self.modifierNames.filter { modifiers & $0.bit != 0 }.map(\.symbol).joined()
            + (symbols[key] ?? key.uppercased())
    }

    private static let modifierNames: [(bit: UInt32, name: String, symbol: String)] = [
        (0x1000, "ctrl", "⌃"), (0x0800, "option", "⌥"), (0x0200, "shift", "⇧"), (0x0100, "cmd", "⌘"),
    ]

    private static let keyNames = Dictionary(uniqueKeysWithValues: keyCodes.map { ($1, $0) })

    private static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    private static let keyCodes: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35,
        "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "return": 36, "tab": 48, "space": 49,
        "-": 27, "=": 24, "[": 33, "]": 30, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44, "`": 50, "\\": 42,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]
}
