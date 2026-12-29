import CoreServices
import Foundation
import RailgunCore

/// 辞書の見出し語。語釈は長いことがあるので、表示するときに読み込む。
final class DictionaryWord {
    struct Section {
        var dictionary: String
        var paragraphs: [DictionaryMarkup.Paragraph]
    }

    let title: String
    private let load: () -> [Section]
    private(set) lazy var sections = load()

    init(title: String, load: @escaping () -> [Section]) {
        self.title = title
        self.load = load
    }

    var text: String {
        sections.map { section in
            section.dictionary + "\n" + section.paragraphs.map { String(repeating: "  ", count: $0.indent) + $0.text }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// macOS に入っている辞書を引く。対象と順番は「辞書」アプリの設定に従う。
/// 辞書ごとの検索や同音語の一覧は公開 API にないため、非公開の関数を実行時に探して使う。
/// 見つからない環境では、検索結果が空になる。
enum DictionaryService {
    private typealias CopyRecords = @convention(c) (AnyObject, CFString, Int, Int) -> Unmanaged<CFArray>?
    private typealias CopyData = @convention(c) (AnyObject, Int) -> Unmanaged<CFString>?
    private typealias GetString = @convention(c) (AnyObject) -> Unmanaged<CFString>?
    private typealias GetDictionaries = @convention(c) () -> Unmanaged<CFArray>?

    private struct Functions {
        var dictionaries: GetDictionaries
        var name: GetString
        var records: CopyRecords
        var headword: GetString
        var data: CopyData
    }

    private static let functions: Functions? = {
        let path = "/System/Library/Frameworks/CoreServices.framework/Frameworks/DictionaryServices.framework/DictionaryServices"
        guard let library = dlopen(path, RTLD_LAZY),
              let dictionaries = dlsym(library, "DCSGetActiveDictionaries"),
              let name = dlsym(library, "DCSDictionaryGetName"),
              let records = dlsym(library, "DCSCopyRecordsForSearchString"),
              let headword = dlsym(library, "DCSRecordGetHeadword"),
              let data = dlsym(library, "DCSRecordCopyData") else { return nil }
        return Functions(
            dictionaries: unsafeBitCast(dictionaries, to: GetDictionaries.self),
            name: unsafeBitCast(name, to: GetString.self),
            records: unsafeBitCast(records, to: CopyRecords.self),
            headword: unsafeBitCast(headword, to: GetString.self),
            data: unsafeBitCast(data, to: CopyData.self))
    }()

    private enum Method: Int { case exact = 0, prefix = 1 }

    /// 一致する見出し語、続いて入力で始まる見出し語を返す。
    static func search(_ query: String) -> [DictionaryWord] {
        let found = words(query, .exact, limit: 20)
        let titles = Set(found.map(\.title))
        let candidates = words(query, .prefix, limit: 60).filter { !titles.contains($0.title) }
        if !found.isEmpty || !candidates.isEmpty { return Array((found + candidates).prefix(40)) }
        // 「勉強しました」のような入力は、先頭の語で引き直す
        let range = DCSGetTermRangeInString(nil, query as CFString, 0)
        guard range.location == 0, range.length > 0, range.length < query.utf16.count else { return [] }
        return words((query as NSString).substring(to: range.length), .exact, limit: 20)
    }

    static func contains(_ query: String) -> Bool { !words(query, .exact, limit: 1).isEmpty }

    private static func words(_ query: String, _ method: Method, limit: Int) -> [DictionaryWord] {
        guard let functions, let dictionaries = functions.dictionaries()?.takeUnretainedValue() as? [AnyObject] else { return [] }
        var order: [String] = []
        var groups: [String: [(dictionary: String, records: [AnyObject])]] = [:]
        for dictionary in dictionaries {
            let name = functions.name(dictionary)?.takeUnretainedValue() as String? ?? ""
            let records = functions.records(dictionary, query as CFString, method.rawValue, limit)?.takeRetainedValue() as? [AnyObject]
            for record in records ?? [] {
                guard let title = functions.headword(record)?.takeUnretainedValue() as String?, !title.isEmpty else { continue }
                if groups[title] == nil { order.append(title) }
                if groups[title]?.last?.dictionary == name {
                    groups[title]![groups[title]!.count - 1].records.append(record)
                } else {
                    groups[title, default: []].append((name, [record]))
                }
            }
        }
        // 多くの辞書に載っている語ほど、よく使う語とみなす
        order = order.enumerated().sorted {
            let (left, right) = (groups[$0.element]!.count, groups[$1.element]!.count)
            return left != right ? left > right : $0.offset < $1.offset
        }.map(\.element)
        // 「running」で「run」も見つかるので、入力どおりの語を先にする
        order = order.filter { $0.caseInsensitiveCompare(query) == .orderedSame }
            + order.filter { $0.caseInsensitiveCompare(query) != .orderedSame }
        return order.map { title in
            let entries = groups[title]!
            return DictionaryWord(title: title) {
                entries.map { entry in
                    var seen: Set<String> = []
                    let paragraphs = entry.records
                        .compactMap { functions.data($0, 0)?.takeRetainedValue() as String? }
                        .filter { seen.insert($0).inserted }
                        .flatMap { DictionaryMarkup.parse($0) ?? [] }
                    return .init(dictionary: entry.dictionary, paragraphs: paragraphs)
                }.filter { !$0.paragraphs.isEmpty }
            }
        }
    }
}
