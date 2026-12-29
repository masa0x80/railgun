import Foundation

public struct InstalledApp: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let url: URL
    /// システムの言語での表示名（例: 計算機）
    public let name: String
    /// ファイル名（例: Calculator）。表示名と両方で検索できるようにする
    public let fileName: String

    public init(url: URL, name: String, fileName: String) {
        self.url = url
        self.name = name
        self.fileName = fileName
    }

    public static var standardDirectories: [URL] {
        [
            "/Applications", "/System/Applications", "/System/Library/CoreServices/Applications",
            "/System/Cryptexes/App/System/Applications",
        ].map { URL(fileURLWithPath: $0, isDirectory: true) }
            + [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    public static func scan(
        directories: [URL] = standardDirectories,
        extra: [URL] = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
    ) -> [InstalledApp] {
        var apps: [String: InstalledApp] = [:]
        func add(_ url: URL) {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            apps[url.path] = InstalledApp(
                url: url, name: name, fileName: url.deletingPathExtension().lastPathComponent)
        }
        // Utilities やベンダー別のフォルダーに入っているものも拾う
        func visit(_ directory: URL, depth: Int) {
            let children = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            for child in children {
                if child.pathExtension == "app" {
                    add(child)
                } else if depth > 0, child.resolvingSymlinksInPath().hasDirectoryPath || child.hasDirectoryPath {
                    visit(child, depth: depth - 1)
                }
            }
        }
        directories.forEach { visit($0, depth: 2) }
        extra.forEach(add)
        return apps.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
