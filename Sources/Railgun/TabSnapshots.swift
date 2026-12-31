import AppKit
import RailgunCore
import ScreenCaptureKit

/// ブラウザーのウインドウの画像。表示中のタブしか撮れないので、撮ったものを残しておき、背後に回ったあとも使う。
/// メモリに置くだけで、保存はしない。
actor TabSnapshots {
    static let shared = TabSnapshots()
    private var limit = 16
    /// 新しいものほど後ろに置く
    private var images: [(key: String, jpeg: Data)] = []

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

    func capture(_ tab: OpenTab, in app: TabApp) async -> CGImage? {
        guard Self.isAllowed,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return nil }
        // AppleScript のウインドウの ID は画面のものと違うので、題名で見分ける。取り違えそうなら撮らない
        let windows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == app.id && $0.windowLayer == 0 && $0.frame.width > 200 && $0.frame.height > 200
        }
        let titled = tab.title.isEmpty ? nil : windows.first { $0.title?.contains(tab.title) == true }
        guard let window = titled ?? (windows.count == 1 ? windows[0] : nil) else { return nil }

        let configuration = SCStreamConfiguration()
        let width = TabPreview.imageWidth * 2
        configuration.width = Int(width)
        configuration.height = Int(width * window.frame.height / window.frame.width)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration) else { return nil }
        let key = Self.key(tab, app)
        images.removeAll { $0.key == key }
        // そのままでは 1 枚で数 MB になるので、縮めて残す
        if let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
            images.append((key, jpeg))
        }
        setLimit(limit)
        return image
    }
}
