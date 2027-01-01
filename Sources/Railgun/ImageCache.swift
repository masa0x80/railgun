import AppKit
import ImageIO

/// 一覧とプレビューに出す画像。元の大きさのまま展開すると 1 枚で数十 MB になることがあるので、表示に足りる大きさに縮めて読み込む。
enum ImageCache {
    /// 表示する大きさ。Retina に合わせて、ポイントの 2 倍のピクセルにする
    enum Size: Int {
        case icon = 78
        case preview = 976
    }

    private static let icons = NSCache<NSString, NSImage>()
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 32_000_000
        return cache
    }()

    static func icon(_ path: String) -> NSImage {
        if let cached = icons.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(icon, forKey: path as NSString)
        return icon
    }

    static func image(_ url: URL, size: Size) -> NSImage? {
        let key = "\(size.rawValue) \(url.absoluteString)" as NSString
        if let cached = images.object(forKey: key) { return cached }
        if let reduced = reduced(url, maxPixels: size.rawValue) {
            let image = NSImage(cgImage: reduced, size: .zero)
            images.setObject(image, forKey: key, cost: reduced.bytesPerRow * reduced.height)
            return image
        }
        // SVG や、複数の大きさを含むアイコンは、そのまま読み込む
        guard let image = NSImage(contentsOf: url) else { return nil }
        images.setObject(image, forKey: key)
        return image
    }

    /// 元の画像のほうが小さければ、元の大きさのまま返す。
    private static func reduced(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }
}
