import Foundation

/// 予定の URL・場所・メモから見つけた会議のリンク。
public struct MeetingLink: Equatable, Sendable {
    public enum Service: String, Sendable {
        case zoom = "Zoom"
        case googleMeet = "Google Meet"
    }

    public let service: Service
    public let url: URL

    private init(service: Service, url: URL) {
        self.service = service
        self.url = url
    }

    /// 先に渡したテキストを優先して探す。
    public static func detect(in texts: [String?]) -> MeetingLink? {
        for text in texts.compactMap({ $0 }) {
            for match in text.matches(of: /https?:\/\/[A-Za-z0-9\-._~:\/?#@!$&()*+,;=%]+/.ignoresCase()) {
                if let link = MeetingLink(string: String(match.output)) { return link }
            }
        }
        return nil
    }

    init?(string: String) {
        var text = string.replacingOccurrences(of: "&amp;", with: "&")
        while let last = text.last, ".,;:!)(".contains(last) { text.removeLast() }
        guard var components = URLComponents(string: text), let host = components.host?.lowercased() else {
            return nil
        }

        // Google カレンダーのリダイレクト URL
        if host == "www.google.com", components.path == "/url" {
            guard let target = components.queryItems?.first(where: { $0.name == "q" })?.value,
                  !target.contains("google.com/url") else { return nil }
            self.init(string: target)
            return
        }

        // 予定は他人から届くため、ホストは完全一致かサブドメインのみ認める
        let path = components.path
        let service: Service
        if Self.host(host, belongsTo: "zoom.us") || Self.host(host, belongsTo: "zoomgov.com") {
            guard path.wholeMatch(of: /\/(j|w|s|my|wc\/join)\/[^\/]+\/?/) != nil else { return nil }
            service = .zoom
        } else if host == "meet.google.com" {
            guard path.wholeMatch(of: /\/([a-z]{3}-?[a-z]{4}-?[a-z]{3}|lookup\/[^\/]+)\/?/) != nil else {
                return nil
            }
            service = .googleMeet
        } else {
            return nil
        }
        components.scheme = "https"
        guard let url = components.url else { return nil }
        self = MeetingLink(service: service, url: url)
    }

    private static func host(_ host: String, belongsTo domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    /// Zoom アプリで直接開くための URL。ミーティング番号がないリンクでは nil。
    public var zoomAppURL: URL? {
        guard service == .zoom,
              let match = url.path.wholeMatch(of: /\/(?:j|wc\/join)\/(\d+)\/?/),
              let source = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var components = URLComponents()
        components.scheme = "zoommtg"
        components.host = source.host
        components.path = "/join"
        components.queryItems = [
            URLQueryItem(name: "action", value: "join"),
            URLQueryItem(name: "confno", value: String(match.1)),
        ] + (source.queryItems ?? []).filter { ["pwd", "tk"].contains($0.name) }
        return components.url
    }
}
