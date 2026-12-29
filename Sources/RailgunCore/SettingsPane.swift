import Foundation

/// 「システム設定」の画面。サイドバーと「一般」の中にあるものを、macOS から読み取る。
public struct SettingsPane: Identifiable, Equatable, Sendable {
    /// 画面の Bundle ID（例: com.apple.Displays-Settings.extension）
    public let id: String
    /// 最も優先する言語での表示名（例: ディスプレイ）
    public let name: String
    /// 優先する他の言語と英語での名前（例: Displays）。表示名と両方で検索できるようにする
    public let otherNames: [String]
    /// アイコンを持つファイル。専用のアイコンがなければ nil
    public let iconPath: String?

    public init(id: String, name: String, otherNames: [String], iconPath: String? = nil) {
        self.id = id
        self.name = name
        self.otherNames = otherNames
        self.iconPath = iconPath
    }

    public var url: URL { URL(string: "x-apple.systempreferences:" + id)! }

    private static let battery = "com.apple.Battery-Settings.extension"

    /// 対応する機器などがあるときだけ現れる画面。開けないことが多いので載せない
    private static let conditional: Set = [
        "com.apple.CD-DVD-Settings.extension", "com.apple.ClassKit-Settings.extension",
        "com.apple.Classroom-Settings.extension", "com.apple.FollowUpSettings.FollowUpSettingsExtension",
        "com.apple.Game-Controller-Settings.extension", "com.apple.HeadphoneSettings",
    ]

    public static func scan(
        directory: URL = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions", isDirectory: true),
        languages: [String] = Locale.preferredLanguages
    ) -> [SettingsPane] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { pane(at: $0, languages: languages) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func pane(at url: URL, languages: [String]) -> SettingsPane? {
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let id = info["CFBundleIdentifier"] as? String, !conditional.contains(id),
              let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
              attributes["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui",
              let settings = attributes["SettingsExtensionAttributes"] as? [String: Any],
              settings["allowsXAppleSystemPreferencesURLScheme"] as? Bool == true
        else { return nil }

        // バッテリーだけは、名前が別の表にあり、アイコンのファイルもない
        let isBattery = id == battery
        let table = NSDictionary(contentsOf: url.appendingPathComponent(
            "Contents/Resources/\(isBattery ? "Localizable" : "InfoPlist").loctable")) as? [String: Any] ?? [:]
        let keys = isBattery ? ["BATTERY_PREF_TITLE"] : ["CFBundleDisplayName", "CFBundleName"]
        func name(in language: String) -> String? {
            let strings = table[language] as? [String: Any]
            // Wi‑Fi などの改行しないハイフンや空白は、入力できる文字に直す
            return keys.lazy.compactMap { strings?[$0] as? String }.first?
                .replacingOccurrences(of: "\u{2011}", with: "-").replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let fallback = isBattery ? "Battery" : info["CFBundleDisplayName"] as? String ?? url.deletingPathExtension().lastPathComponent
        var names: [String] = []
        for language in languages + ["en"] {
            // 英語の名前は表になく、Info.plist にだけあることがある
            let isEnglish = Locale.Language(identifier: language).languageCode == .english
            let found = Bundle.preferredLocalizations(from: Array(table.keys), forPreferences: [language]).first
            guard let name = found.flatMap(name) ?? (isEnglish ? name(in: "en") ?? fallback : nil) else { continue }
            if !names.contains(name) { names.append(name) }
        }
        return SettingsPane(id: id, name: names[0], otherNames: Array(names.dropFirst()), iconPath: isBattery ? nil : url.path)
    }
}
