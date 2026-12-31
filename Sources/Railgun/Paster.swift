import AppKit
import RailgunCore

/// クリップボード経由で最前面のアプリに貼り付ける。
final class Paster {
    /// 自分で送ったキー入力をスニペットの監視から除外するための目印
    nonisolated static let eventMarker: Int64 = 0x5241_494C
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// 自分で書き換えた内容を履歴に残さないための通知
    var onPasteboardWrite: () -> Void = {}
    private var pendingRestore: Task<Void, Never>?

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        // kAXTrustedCheckOptionPrompt は Swift 6 の並行性チェックで直接参照できない
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// スニペットを貼り付け、終わったら元のクリップボードに戻す。
    /// `deleting` は先に消す文字数（入力されたキーワードの長さ）。
    /// `submits` なら、貼り付けた後に Enter も入力する。
    func pasteTemporarily(
        _ output: SnippetRenderer.Output, deleting: Int = 0, submits: Bool = false, delay: Duration = .milliseconds(120)
    ) {
        Task {
            // 連続して展開したとき、前回の復元前の内容を「元の内容」と誤認しないよう待つ
            await pendingRestore?.value
            try? await Task.sleep(for: delay)
            let pasteboard = NSPasteboard.general
            let saved = snapshot(pasteboard)
            pasteboard.clearContents()
            pasteboard.setString(output.text, forType: .string)
            pasteboard.setData(Data(), forType: Self.transientType)
            onPasteboardWrite()
            let changeCount = pasteboard.changeCount

            for _ in 0..<deleting { press(51) }
            press(9, flags: .maskCommand)
            pendingRestore = Task {
                // 貼り付け先がクリップボードを読み終えるまで待つ
                try? await Task.sleep(for: .milliseconds(200))
                for _ in 0..<min(output.cursorOffsetFromEnd, 5000) { press(123) }
                if submits { press(36) }
                try? await Task.sleep(for: .milliseconds(400))
                guard pasteboard.changeCount == changeCount else { return }
                pasteboard.clearContents()
                pasteboard.writeObjects(saved)
                onPasteboardWrite()
            }
        }
    }

    /// クリップボードの現在の内容をそのまま貼り付ける。
    func pasteCurrent(delay: Duration = .milliseconds(120)) {
        Task {
            try? await Task.sleep(for: delay)
            press(9, flags: .maskCommand)
        }
    }

    private func snapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    private func press(_ keyCode: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventMarker)
            event.post(tap: .cghidEventTap)
        }
    }
}
