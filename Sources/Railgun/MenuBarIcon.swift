import AppKit

/// アプリのアイコン（Resources/AppIcon.icon）と同じ、虫めがねで描いた R の単色版。
enum MenuBarIcon {
    private static let stemOpacity = 0.5

    static func make(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            // SVG の座標のまま描き、高さ 550 の絵を上下 2.3pt ほど空けて収める
            let transform = NSAffineTransform()
            transform.translateX(by: size / 2, yBy: size / 2)
            transform.scale(by: (size - 2) / 660)
            transform.translateX(by: -512, yBy: -512)
            transform.concat()

            // 単色でもアプリのアイコンの 2 色が伝わるよう、縦棒だけ薄くする
            NSColor.black.withAlphaComponent(stemOpacity).set()
            NSBezierPath(
                roundedRect: NSRect(x: 220, y: 237, width: 110, height: 550), xRadius: 55, yRadius: 55
            ).fill()

            NSColor.black.set()
            let lens = NSBezierPath(ovalIn: NSRect(x: 430, y: 292, width: 280, height: 280))
            lens.lineWidth = 110
            lens.stroke()

            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: 642, y: 552))
            handle.line(to: NSPoint(x: 750, y: 732))
            handle.lineWidth = 110
            handle.lineCapStyle = .round
            handle.stroke()
            return true
        }
        // メニューバーの明るさに合わせて、白か黒で表示させる
        image.isTemplate = true
        image.accessibilityDescription = "Railgun"
        return image
    }
}
