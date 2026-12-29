import Foundation

/// 先頭のコメントに、TOML で [railgun] と書いたスクリプト。
///
///     # [railgun]
///     # title = "翻訳"
///     # arguments = [{ placeholder = "テキスト" }]
public struct ScriptCommand: Identifiable, Equatable, Sendable {
    public enum Mode: String, Sendable, Decodable {
        case fullOutput, compact, silent, inline
    }

    public struct Argument: Equatable, Sendable, Decodable {
        public enum Kind: String, Sendable, Decodable {
            case text, password, dropdown
        }
        /// 「"英語"」か「{ title = "英語", value = "en" }」と書く。
        public struct Choice: Equatable, Sendable, Decodable {
            public let title: String
            public let value: String

            private enum CodingKeys: String, CodingKey { case title, value }

            public init(from decoder: any Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    (title, value) = (text, text)
                } else {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    title = try c.decode(String.self, forKey: .title)
                    value = try c.decode(String.self, forKey: .value)
                }
            }
        }

        public let type: Kind
        public let placeholder: String
        public let isOptional: Bool
        public let percentEncoded: Bool
        public let choices: [Choice]

        enum CodingKeys: String, CodingKey {
            case type, placeholder, percentEncoded, choices
            case isOptional = "optional"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            choices = try c.decodeIfPresent([Choice].self, forKey: .choices) ?? []
            type = try c.decodeIfPresent(Kind.self, forKey: .type) ?? (choices.isEmpty ? .text : .dropdown)
            placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder) ?? ""
            isOptional = try c.decodeIfPresent(Bool.self, forKey: .isOptional) ?? false
            percentEncoded = try c.decodeIfPresent(Bool.self, forKey: .percentEncoded) ?? false
        }
    }

    public var id: String { file.path }
    public let file: URL
    /// 見つかった元の登録フォルダー
    public private(set) var folder: URL?
    public let title: String
    public let mode: Mode
    public let packageName: String?
    public let icon: String?
    public let description: String?
    public let needsConfirmation: Bool
    public let refreshInterval: TimeInterval?
    public let workingDirectory: URL
    public let arguments: [Argument]

    private struct Header: Decodable {
        struct Metadata: Decodable {
            let title: String
            let mode: Mode?
            let packageName, icon, description, refreshTime, currentDirectoryPath: String?
            let needsConfirmation: Bool?
            let arguments: [Argument]?
        }
        let railgun: Metadata
    }

    public struct InvalidMetadata: LocalizedError {
        let message: String
        public var errorDescription: String? { message }
    }

    /// [railgun] がなければ nil、書き方が正しくなければ例外を投げる。
    public init?(file: URL, source: String) throws {
        guard let header = Self.header(in: source) else { return nil }
        let metadata = try TOMLFile.decode(Header.self, from: header).railgun

        self.file = file
        title = metadata.title
        refreshInterval = try metadata.refreshTime.map { text in
            guard let interval = Self.parseInterval(text) else {
                throw InvalidMetadata(message: "refreshTime は \"10s\" \"5m\" \"1h\" \"1d\" のように書いてください")
            }
            return interval
        }
        // 更新する間隔のない inline は compact として扱う
        mode = metadata.mode == .inline && refreshInterval == nil ? .compact : metadata.mode ?? .silent
        packageName = metadata.packageName
        icon = metadata.icon
        description = metadata.description
        needsConfirmation = metadata.needsConfirmation ?? false

        let base = file.deletingLastPathComponent()
        workingDirectory = metadata.currentDirectoryPath.map { path in
            let expanded = (path as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true, relativeTo: base).standardizedFileURL
        } ?? base

        arguments = metadata.arguments ?? []
        // 入力欄を検索欄の横に並べるため
        if arguments.count > 3 { throw InvalidMetadata(message: "arguments は 3 つまでです") }
        if arguments.contains(where: { ($0.type == .dropdown) == $0.choices.isEmpty }) {
            throw InvalidMetadata(message: "choices は type が dropdown の引数だけに、1 つ以上書いてください")
        }
    }

    /// 「# [railgun]」から、同じ記号のコメントが続くところまでを TOML として取り出す。
    /// エラーの行番号がファイルと合うよう、手前の行は空行にする。
    private static func header(in source: String) -> String? {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let pattern = /\s*(#+|\/\/+|--+|;+|%+)\s*\[railgun\]\s*/
        for (index, line) in lines.enumerated() {
            guard let mark = line.wholeMatch(of: pattern)?.1 else { continue }
            let block = lines[index...].lazy.map { $0.drop(while: \.isWhitespace) }
                .prefix { $0.hasPrefix(mark) }.map { $0.dropFirst(mark.count) }
            return String(repeating: "\n", count: index) + block.joined(separator: "\n")
        }
        return nil
    }

    /// 「10s」「1m」「12h」「1d」形式。短すぎる間隔は 10 秒に丸める。
    static func parseInterval(_ text: String) -> TimeInterval? {
        guard let match = text.wholeMatch(of: /(\d+)\s*([smhd])/), let value = Double(match.1) else {
            return nil
        }
        let unit: Double = switch match.2 {
        case "s": 1
        case "m": 60
        case "h": 3600
        default: 86400
        }
        return max(10, value * unit)
    }

    /// 書き方が正しくないスクリプトは、理由と一緒に errors で返す。
    public static func scan(
        directories: [URL]
    ) -> (commands: [ScriptCommand], errors: [(file: URL, error: any Error)]) {
        var seen = Set<String>()
        var commands: [ScriptCommand] = []
        var errors: [(file: URL, error: any Error)] = []
        for directory in directories {
            guard let enumerator = FileManager.default.enumerator(
                at: directory.resolvingSymlinksInPath(),
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator {
                if url.lastPathComponent == "node_modules" {
                    enumerator.skipDescendants()
                    continue
                }
                let file = url.resolvingSymlinksInPath()
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      seen.insert(url.path).inserted,
                      let handle = try? FileHandle(forReadingFrom: file) else { continue }
                defer { try? handle.close() }
                guard let head = try? handle.read(upToCount: 16 * 1024) else { continue }
                do {
                    if var command = try ScriptCommand(file: url, source: String(decoding: head, as: UTF8.self)) {
                        command.folder = directory
                        commands.append(command)
                    }
                } catch {
                    errors.append((url, error))
                }
            }
        }
        commands.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return (commands, errors)
    }
}
