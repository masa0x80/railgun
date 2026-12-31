import Foundation

public struct AppPaths: Sendable {
    /// config.toml / snippets.toml / scripts。dotfiles で管理しやすい場所に置く。
    public let config: URL
    /// クリップボード履歴や利用回数など、端末固有のデータ
    public let data: URL

    public init(config: URL, data: URL) {
        self.config = config
        self.data = data
    }

    /// 開発時は環境変数 RAILGUN_HOME で保存先を切り替えられる。
    public static var standard: AppPaths {
        if let root = ProcessInfo.processInfo.environment["RAILGUN_HOME"], !root.isEmpty {
            let url = URL(fileURLWithPath: root, isDirectory: true)
            return AppPaths(config: url.appendingPathComponent("config"), data: url.appendingPathComponent("data"))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AppPaths(
            config: home.appendingPathComponent(".config/railgun", isDirectory: true),
            data: home.appendingPathComponent("Library/Application Support/Railgun", isDirectory: true))
    }

    public var configFile: URL { config.appendingPathComponent("config.toml") }
    public var snippetsFile: URL { config.appendingPathComponent("snippets.toml") }
    public var scripts: URL { config.appendingPathComponent("scripts", isDirectory: true) }
    public var usageFile: URL { data.appendingPathComponent("usage.json") }
    public var windowFile: URL { data.appendingPathComponent("window.json") }
    /// zsh で、キーワードに続けて Enter を押したときに使う一覧
    public var shellKeywordsFile: URL { data.appendingPathComponent("shell-keywords") }
    /// Rex に表示させるタブ。railgun.lua が読む
    public var rexTabFile: URL { data.appendingPathComponent("rex-tab") }
    public var clipboard: URL { data.appendingPathComponent("clipboard", isDirectory: true) }
}

public enum JSONFile {
    /// ファイルがなければ nil、壊れていれば例外を投げる。
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    public static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).writeFollowingSymlinks(to: url)
    }
}

public enum TOMLFile {
    /// ファイルがなければ nil、壊れていれば例外を投げる。
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try decode(type, from: String(contentsOf: url, encoding: .utf8))
    }

    public static func write(_ value: some Encodable, to url: URL) throws {
        try Data(text(for: value).utf8).writeFollowingSymlinks(to: url)
    }

    /// 変わった値だけを書き換え、手で書いたコメントや並びを残す。ファイルがなければ fallback を元に作る。
    @discardableResult
    public static func update<T: Codable>(_ url: URL, fallback: T, _ change: (inout T) -> Void) throws -> T {
        guard FileManager.default.fileExists(atPath: url.path) else {
            var value = fallback
            change(&value)
            try write(value, to: url)
            return value
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        let old = try decode(T.self, from: text)
        var new = old
        change(&new)
        let updated = try updated(text, from: old, to: new)
        if updated != text { try Data(updated.utf8).writeFollowingSymlinks(to: url) }
        return new
    }

    static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(TOMLDocument(text).root))
    }

    static func updated<T: Codable>(_ text: String, from old: T, to new: T) throws -> String {
        let (old, value) = (try self.value(old), try self.value(new))
        if old == value { return text }
        if var document = try? TOMLDocument(text),
           (try? document.apply(from: old, to: value)) != nil,
           (try? self.value(decode(T.self, from: document.text))) == value { return document.text }
        // 部分的に書き換えられない書き方なら、全体を書き直す
        return try self.text(for: new)
    }

    static func text(for value: some Encodable) throws -> String {
        guard case .table(let table) = try self.value(value) else { return "" }
        return TOMLDocument.text(for: table)
    }

    private static func value(_ value: some Encodable) throws -> TOMLValue {
        try JSONDecoder().decode(TOMLValue.self, from: JSONEncoder().encode(value))
    }
}

extension Data {
    /// シンボリックリンク（dotfiles）を実ファイルで置き換えないよう、リンク先に書く。
    func writeFollowingSymlinks(to url: URL) throws {
        let target = url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(to: target, options: .atomic)
    }
}

public struct Config: Equatable, Sendable, Codable {
    public struct Hotkeys: Equatable, Sendable, Codable {
        public var launcher: String? = "option+space"
        public init() {}

        private enum CodingKeys: String, CodingKey { case launcher }

        /// 省略したときは既定値、空文字列は「割り当てない」として区別する。
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let text = try c.decodeIfPresent(String.self, forKey: .launcher) { launcher = text.isEmpty ? nil : text }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(launcher ?? "", forKey: .launcher)
        }
    }

    /// コマンド・アプリ・スクリプトに付ける別名と、どこからでも効くホットキー
    public struct Shortcut: Equatable, Sendable, Codable {
        public var alias: String?
        public var hotkey: String?

        public init(alias: String? = nil, hotkey: String? = nil) {
            self.alias = alias
            self.hotkey = hotkey
        }
    }

    public struct Clipboard: Equatable, Sendable, Codable {
        public var enabled = true
        public var maxItems = 500
        public var maxDays = 30
        /// このアプリが最前面のときのコピーは記録しない
        public var excludedBundleIDs = [
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.bitwarden.desktop",
            "com.apple.Passwords",
            "com.apple.keychainaccess",
        ]

        public init() {}

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
            maxItems = max(1, try c.decodeIfPresent(Int.self, forKey: .maxItems) ?? maxItems)
            maxDays = max(1, try c.decodeIfPresent(Int.self, forKey: .maxDays) ?? maxDays)
            excludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? excludedBundleIDs
        }
    }

    public struct Tabs: Equatable, Sendable, Codable {
        /// ブラウザーのタブの画像を、メモリに残しておく枚数
        public var maxImages = 16

        public init() {}

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            maxImages = max(0, try c.decodeIfPresent(Int.self, forKey: .maxImages) ?? maxImages)
        }
    }

    public var hotkeys = Hotkeys()
    /// 項目の ID（例: command:clipboard、app:/Applications/Safari.app）ごとの設定
    public var shortcuts: [String: Shortcut] = [:]
    public var scriptDirectories = ["~/.config/railgun/scripts"]
    /// スニペットを読み込むファイル。先に書いたものを優先する。nil なら snippets.toml だけを使う
    public var snippetFiles: [String]?
    public var clipboard = Clipboard()
    public var tabs = Tabs()
    /// キーワードに続けて ⌃⏎ などを押したときに展開するか
    public var snippetExpansion = true

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hotkeys = try c.decodeIfPresent(Hotkeys.self, forKey: .hotkeys) ?? hotkeys
        shortcuts = try c.decodeIfPresent([String: Shortcut].self, forKey: .shortcuts) ?? shortcuts
        scriptDirectories = try c.decodeIfPresent([String].self, forKey: .scriptDirectories) ?? scriptDirectories
        snippetFiles = try c.decodeIfPresent([String].self, forKey: .snippetFiles)
        clipboard = try c.decodeIfPresent(Clipboard.self, forKey: .clipboard) ?? clipboard
        tabs = try c.decodeIfPresent(Tabs.self, forKey: .tabs) ?? tabs
        snippetExpansion = try c.decodeIfPresent(Bool.self, forKey: .snippetExpansion) ?? snippetExpansion
    }

    public var scriptDirectoryURLs: [URL] { scriptDirectories.map(Self.directoryURL) }

    public static func directoryURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    /// 相対パスは設定フォルダーから探す。同じファイルを二重に読まないよう、リンク先が同じものは 1 つにまとめる。
    public func snippetFileURLs(in paths: AppPaths) -> [URL] {
        guard let snippetFiles, !snippetFiles.isEmpty else { return [paths.snippetsFile] }
        let base = URL(fileURLWithPath: paths.config.path, isDirectory: true)
        var seen: Set<String> = []
        return snippetFiles
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: base).standardizedFileURL }
            .filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }
    }

    /// 登録済みのフォルダーは重複させない。
    public mutating func addScriptDirectory(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !scriptDirectoryURLs.contains(where: { $0.path == path }) else { return }
        scriptDirectories.append((path as NSString).abbreviatingWithTildeInPath)
    }
}

/// よく使う・最近使ったものを上位に出すための記録。
public struct Usage: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var count = 0
        var last = Date.distantPast
    }
    var entries: [String: Entry] = [:]

    public init() {}

    public mutating func record(_ id: String, now: Date = Date()) {
        var entry = entries[id] ?? Entry()
        entry.count += 1
        entry.last = now
        entries[id] = entry
    }

    /// 0〜200。使わない日が続くと下がる（1 週間で半減）。
    public func bonus(_ id: String, now: Date = Date()) -> Int {
        guard let entry = entries[id] else { return 0 }
        let weeks = max(0, now.timeIntervalSince(entry.last)) / (7 * 86400)
        return Int(min(200, 40 * log2(Double(entry.count) + 1)) * pow(0.5, weeks))
    }
}
