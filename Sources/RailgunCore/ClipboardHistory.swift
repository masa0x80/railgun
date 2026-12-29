import CryptoKit
import Foundation

public struct ClipboardItem: Identifiable, Equatable, Sendable, Codable {
    public enum Content: Equatable, Sendable, Codable {
        case text(String)
        /// 画像は別ファイルに保存し、ファイル名（内容のハッシュ）だけを持つ
        case image(fileName: String)
        case files([String])
    }

    public let id: UUID
    public let content: Content
    public var date: Date
    public var sourceApp: String?
    public var isPinned: Bool
    /// 書式付きのデータ（RTF や HTML）を保存したファイルの名前
    public var richFileName: String?

    public var searchText: String {
        switch content {
        case .text(let text): String(text.prefix(5000))
        case .image: "画像 image"
        case .files(let paths): paths.joined(separator: "\n")
        }
    }
}

/// クリップボードの履歴。新しい順に保持し、変更のたびに保存する。
public final class ClipboardHistory {
    public static let maxTextLength = 1_000_000
    /// 書式付きデータがこれより大きければ、プレーンテキストだけを残す
    public static let maxRichBytes = 10_000_000

    public private(set) var items: [ClipboardItem] = []
    public var maxItems: Int
    public var maxAge: TimeInterval

    private let directory: URL
    private var indexFile: URL { directory.appendingPathComponent("history.json") }
    private var imageDirectory: URL { directory.appendingPathComponent("images", isDirectory: true) }
    private var richDirectory: URL { directory.appendingPathComponent("rich", isDirectory: true) }

    public init(directory: URL, maxItems: Int = 500, maxAge: TimeInterval = 30 * 86400) {
        self.directory = directory
        self.maxItems = maxItems
        self.maxAge = maxAge
        // 機密情報を含みうるので本人だけが読めるようにする
        for url in [imageDirectory, richDirectory] {
            try? FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if let data = try? Data(contentsOf: indexFile) {
            items = (try? JSONDecoder().decode([ClipboardItem].self, from: data)) ?? []
        }
    }

    public func imageURL(fileName: String) -> URL { imageDirectory.appendingPathComponent(fileName) }

    /// `rich` はクリップボードの型の名前をキーとする、書式付きのデータ。
    public func add(text: String, rich: [String: Data] = [:], sourceApp: String?, now: Date = Date()) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= Self.maxTextLength else { return }
        insert(.text(text), richFileName: saveRich(rich), sourceApp: sourceApp, now: now)
    }

    private func saveRich(_ rich: [String: Data]) -> String? {
        guard !rich.isEmpty, rich.values.reduce(0, { $0 + $1.count }) <= Self.maxRichBytes,
              let data = try? PropertyListSerialization.data(fromPropertyList: rich, format: .binary, options: 0)
        else { return nil }
        let fileName = UUID().uuidString + ".plist"
        do {
            try data.write(to: richDirectory.appendingPathComponent(fileName), options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    /// 書式付きのデータ。なければ空。
    public func richData(for item: ClipboardItem) -> [String: Data] {
        guard let fileName = item.richFileName,
              let data = try? Data(contentsOf: richDirectory.appendingPathComponent(fileName)),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [:] }
        return list as? [String: Data] ?? [:]
    }

    public func add(files: [String], sourceApp: String?, now: Date = Date()) {
        guard !files.isEmpty else { return }
        insert(.files(files), sourceApp: sourceApp, now: now)
    }

    public func add(png: Data, sourceApp: String?, now: Date = Date()) {
        let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let fileName = hash + ".png"
        let url = imageURL(fileName: fileName)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard (try? png.write(to: url, options: .atomic)) != nil else { return }
        }
        insert(.image(fileName: fileName), sourceApp: sourceApp, now: now)
    }

    private func insert(
        _ content: ClipboardItem.Content, richFileName: String? = nil, sourceApp: String?, now: Date
    ) {
        // 同じ内容は先頭へ移し、ピン留めは引き継ぐ。
        // 履歴からプレーンで貼り付けた後も書式を失わないよう、新しい書式がなければ前のものを残す
        let existing = items.first { $0.content == content }
        items.removeAll { $0.content == content }
        items.insert(
            ClipboardItem(
                id: existing?.id ?? UUID(), content: content, date: now,
                sourceApp: sourceApp ?? existing?.sourceApp, isPinned: existing?.isPinned ?? false,
                richFileName: richFileName ?? existing?.richFileName),
            at: 0)
        prune(now: now)
    }

    /// 上限と期限を超えたものを消す。ピン留めは残す。
    public func prune(now: Date = Date()) {
        var remaining = maxItems
        items = items.filter { item in
            if item.isPinned { return true }
            guard remaining > 0, now.timeIntervalSince(item.date) <= maxAge else { return false }
            remaining -= 1
            return true
        }
        save()
    }

    public func delete(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    public func togglePin(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isPinned.toggle()
        save()
    }

    public func removeAllUnpinned() {
        items.removeAll { !$0.isPinned }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexFile.path)
        }
        removeUnused(in: imageDirectory, suffix: ".png", used: items.compactMap { item in
            if case .image(let fileName) = item.content { fileName } else { nil }
        })
        removeUnused(in: richDirectory, suffix: ".plist", used: items.compactMap(\.richFileName))
    }

    /// 履歴から参照されなくなったファイルを片付ける。
    private func removeUnused(in directory: URL, suffix: String, used: [String]) {
        let used = Set(used)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasSuffix(suffix) && !used.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
