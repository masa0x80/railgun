import Foundation

/// ブラウザーか Rex で開いているタブ。
public struct OpenTab: Codable, Equatable, Sendable {
    public var id: String
    /// タブのあるウインドウ。Rex ではセッション
    public var windowID: String
    public var title: String
    public var url: String?
    /// Rex のセッション名と、ペインの名前
    public var detail: String?
    /// Rex のペイン
    public var panes: [Pane]?
    /// ブラウザーのウインドウで表示中のタブか
    public var isActive: Bool?

    public struct Pane: Codable, Equatable, Sendable {
        public var id: String
        public var label: String

        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    public init(id: String, windowID: String, title: String, url: String? = nil, detail: String? = nil, panes: [Pane]? = nil) {
        self.id = id
        self.windowID = windowID
        self.title = title
        self.url = url
        self.detail = detail
        self.panes = panes
    }

    /// 画面に出す補足。URL は読みやすいよう、https:// を省いて日本語などを元の文字に戻す
    public var subtitle: String {
        if let detail { return detail }
        guard let url else { return "" }
        let text = url.removingPercentEncoding ?? url
        return text.replacing(/^https?:\/\/(www\.)?/, with: "").replacing(/\/$/, with: "")
    }

    // MARK: - Rex

    /// `rex ls --json` の結果からセッションの ID を取り出す。
    public static func rexSessionIDs(_ data: Data) throws -> [String] {
        struct List: Decodable {
            struct Session: Decodable { var session_id: String }
            var sessions: [Session]?
        }
        return try JSONDecoder().decode(List.self, from: data).sessions?.map(\.session_id) ?? []
    }

    /// `rex window ls --json` の結果を読み取る。
    public static func rexTabs(_ data: Data) throws -> [OpenTab] {
        struct Session: Decodable {
            struct Window: Decodable {
                var window_id: String
                var label: String?
                var layers: [Layer]?
            }
            struct Layer: Decodable { var blocks: [Block]? }
            struct Block: Decodable {
                var block_id: String
                var label: String?
            }
            var session_id: String
            var label: String?
            var windows: [Window]?
        }
        let session = try JSONDecoder().decode(Session.self, from: data)
        return (session.windows ?? []).map { window in
            let panes = (window.layers ?? []).flatMap { $0.blocks ?? [] }
                .map { Pane(id: $0.block_id, label: withoutIcons($0.label ?? "")) }
            let names = panes.map(\.label)
            let label = withoutIcons(window.label ?? "")
            let title = label.isEmpty ? names.first { !$0.isEmpty } ?? "タブ" : label
            var details = [session.label ?? ""]
            // 名前を付けていないペインは、どれも shell になる
            for name in names where name != "shell" && name != title && !details.contains(name) { details.append(name) }
            return OpenTab(
                id: window.window_id, windowID: session.session_id, title: title,
                detail: details.filter { !$0.isEmpty }.joined(separator: " · "), panes: panes)
        }
    }

    /// Nerd Fonts のアイコンは、ほかのフォントでは表示できないので取り除く。
    private static func withoutIcons(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .privateUse }))
            .trimmingCharacters(in: .whitespaces)
    }
}
