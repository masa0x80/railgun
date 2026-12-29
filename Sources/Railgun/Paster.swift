import AppKit
import RailgunCore

/// クリップボード経由で最前面のアプリに貼り付ける。
final class Paster {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        // kAXTrustedCheckOptionPrompt は Swift 6 の並行性チェックで直接参照できない
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// クリップボードの現在の内容をそのまま貼り付ける。
    func pasteCurrent(delay: Duration = .milliseconds(120)) {
        Task {
            try? await Task.sleep(for: delay)
            press(9, flags: .maskCommand)
        }
    }

    private func press(_ keyCode: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }
}
