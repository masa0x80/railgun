import AppKit

extension NSScreen {
    /// ドックのあるディスプレイ。わからなければ主ディスプレイ
    static var withDock: NSScreen? {
        let screens = screens
        guard screens.count > 1 else { return screens.first }
        let index = dockIndex(areas: screens.map { ($0.frame, $0.visibleFrame) })
            ?? dockIndex(displays: screens.map(\.displayBounds), dockWindows: dockWindows())
        return index.map { screens[$0] } ?? screens.first
    }

    /// 常に表示しているドックは、左右か下の使える領域を狭める。
    static func dockIndex(areas: [(frame: NSRect, visible: NSRect)]) -> Int? {
        areas.firstIndex { frame, visible in
            visible.minX > frame.minX || visible.maxX < frame.maxX || visible.minY > frame.minY
        }
    }

    /// 自動的に隠すドックも、ディスプレイ全体を覆う見えないウインドウを、ドックのあるディスプレイに持っている。
    static func dockIndex(displays: [CGRect], dockWindows: [CGRect]) -> Int? {
        dockWindows.lazy.compactMap { window in
            displays.firstIndex { $0.contains(CGPoint(x: window.midX, y: window.midY)) }
        }.first
    }

    /// 位置と大きさだけなら、画面収録の権限がなくても読める。
    private static func dockWindows() -> [CGRect] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[CFString: Any]]
        else { return [] }
        return windows.compactMap { window in
            guard window[kCGWindowOwnerPID] as? pid_t == dock.processIdentifier,
                  window[kCGWindowLayer] as? Int == Int(CGWindowLevelForKey(.dockWindow)),
                  let bounds = window[kCGWindowBounds] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    /// 左上を原点とする、ウインドウの一覧と同じ座標での範囲
    private var displayBounds: CGRect {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (deviceDescription[key] as? CGDirectDisplayID).map(CGDisplayBounds) ?? .null
    }
}
