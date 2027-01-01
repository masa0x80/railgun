import AppKit
import RailgunCore
import ScreenCaptureKit

/// ブラウザーのウインドウの画像。表示中のタブしか撮れないので、撮ったものを残しておき、背後に回ったあとも使う。
/// メモリに置くだけで、保存はしない。
actor TabSnapshots {
    static let shared = TabSnapshots()
    private var limit = 16
    /// 新しいものほど後ろに置く
    private var images: [(key: String, jpeg: Data, date: Date)] = []
    /// 撮っている途中のもの
    private var running: [String: Task<CGImage, any Error>] = [:]
    /// この秒数以内に撮ったものがあれば、撮り直さない
    private static let freshness: TimeInterval = 3

    func setLimit(_ limit: Int) {
        self.limit = limit
        images.removeFirst(max(0, images.count - limit))
    }

    nonisolated static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    private static func key(_ tab: OpenTab, _ app: TabApp) -> String { app.id + " " + (tab.url ?? tab.title) }

    func saved(_ tab: OpenTab, in app: TabApp) -> CGImage? {
        let key = Self.key(tab, app)
        guard let jpeg = images.last(where: { $0.key == key })?.jpeg else { return nil }
        return NSBitmapImageRep(data: jpeg)?.cgImage
    }

    enum Problem: LocalizedError {
        case notAllowed, noAnswer, switched, noWindow(Int), failed(String)

        var errorDescription: String? {
            switch self {
            case .notAllowed: "許可がありません"
            case .noAnswer: "ブラウザーから表示中のタブを読み取れません"
            case .switched: "別のタブに切り替わりました"
            case .noWindow(let count): "\(count) 個のウインドウから見分けられません"
            case .failed(let message): message
            }
        }
    }

    /// 表示中のタブの画像。撮ったばかりのものや、撮っている途中のものがあれば、それを使う。
    /// 選択が移っても、撮り始めたものは最後まで撮って残す。
    @discardableResult
    func image(
        of tab: OpenTab, in app: TabApp,
        take: @escaping @Sendable (OpenTab, TabApp) async throws -> CGImage = {
            try await TabSnapshots.take(in: $1, windowID: $0.windowID, expected: $0).image
        }
    ) async throws -> CGImage {
        let key = Self.key(tab, app)
        if let last = images.last(where: { $0.key == key }), -last.date.timeIntervalSinceNow < Self.freshness,
           let image = saved(tab, in: app) { return image }
        // 同じページを 2 つのウインドウで開いていることもある
        let runningKey = tab.windowID + " " + key
        if let task = running[runningKey] { return try await task.value }
        let task = Task {
            defer { running[runningKey] = nil }
            let image = try await take(tab, app)
            store(image, key: key)
            return image
        }
        running[runningKey] = task
        return try await task.value
    }

    /// いちばん手前のウインドウを、題名がそのままのときだけ撮って残す。
    func captureFront(of app: TabApp, windowTitle: String) async throws {
        let (tab, image) = try await Self.take(in: app, windowTitle: windowTitle)
        store(image, key: Self.key(tab, app))
    }

    private func store(_ image: CGImage, key: String) {
        images.removeAll { $0.key == key }
        // そのままでは 1 枚で数 MB になるので、縮めて残す
        if let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
            images.append((key, jpeg, Date()))
        }
        setLimit(limit)
    }

    /// 表示中のタブを撮る。ウインドウを指定しなければ、いちばん手前のものを撮る。
    /// expected や windowTitle を指定すると、そのタブや題名のままのときだけ撮る。
    private static func take(
        in app: TabApp, windowID: String = "", expected: OpenTab? = nil, windowTitle: String? = nil
    ) async throws -> (tab: OpenTab, image: CGImage) {
        guard isAllowed else { throw Problem.notAllowed }
        // 一覧は古いことがあるので、いまの題名と位置を聞き直す
        guard let active = await TabService.activeTab(in: app, windowID: windowID) else { throw Problem.noAnswer }
        let tab = active.tab
        if let expected, !tab.isSame(as: expected) { throw Problem.switched }

        // AppleScript のウインドウの ID は画面のものと違うので、題名と位置で見分ける。取り違えそうなら撮らない
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let windows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == app.id && $0.windowLayer == 0 && $0.frame.width > 200 && $0.frame.height > 200
        }
        guard let index = TabWindow.index(
            showing: tab.title, bounds: active.bounds, in: windows.map { ($0.title, $0.frame) }, appName: app.name)
        else { throw Problem.noWindow(windows.count) }
        let window = windows[index]
        if let windowTitle, window.title != windowTitle { throw Problem.switched }

        let configuration = SCStreamConfiguration()
        let width = TabPreview.imageWidth * 2
        configuration.width = Int(width)
        configuration.height = Int(width * window.frame.height / window.frame.width)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        } catch {
            throw Problem.failed(error.localizedDescription)
        }
        // 撮る間に切り替わっていたら、別のタブの画像なので捨てる
        guard let current = await TabService.activeTab(in: app, windowID: tab.windowID) else { throw Problem.noAnswer }
        guard current.tab.isSame(as: tab) else { throw Problem.switched }
        return (tab, image)
    }
}

private extension OpenTab {
    /// Safari のタブには ID がないので、URL だけで比べる。
    nonisolated func isSame(as other: OpenTab) -> Bool {
        url == other.url && (id.isEmpty || other.id.isEmpty || id == other.id)
    }
}
