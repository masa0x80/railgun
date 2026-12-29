import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// コピーしたファイルの中身のサムネイル。画像・PDF・動画など、Finder で見られる形式に対応する。
struct FilePreview: View {
    private static let maxCount = 12
    let files: [URL]

    var body: some View {
        if files.count == 1 {
            FileThumbnail(url: files[0], size: CGSize(width: 488, height: 320))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10, alignment: .top)], spacing: 12) {
                ForEach(Array(files.prefix(Self.maxCount).enumerated()), id: \.offset) { _, url in
                    VStack(spacing: 4) {
                        FileThumbnail(url: url, size: CGSize(width: 120, height: 90))
                        Text(url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            if files.count > Self.maxCount {
                Text("ほか \(files.count - Self.maxCount) 件").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct FileThumbnail: View {
    let url: URL
    let size: CGSize
    @State private var image: NSImage?
    @State private var isMissing = false

    var body: some View {
        Group {
            if isMissing {
                Label("ファイルが見つかりません", systemImage: "questionmark.folder")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: size.height)
        .task(id: url) { await load() }
    }

    private func load() async {
        guard FileManager.default.fileExists(atPath: url.path) else {
            isMissing = true
            return
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: size, scale: 2, representationTypes: .thumbnail)
        let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        guard !Task.isCancelled else { return }
        // サムネイルを作れない形式やフォルダーは、アイコンを表示する
        image = thumbnail?.nsImage ?? NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// 選択したときにだけ調べる、ファイルの補足情報。
enum FileFacts {
    static func describe(_ url: URL, isStoredImage: Bool) -> [(label: String, value: String)] {
        guard let values = try? url.resourceValues(forKeys: [
            .localizedTypeDescriptionKey, .fileSizeKey, .contentModificationDateKey, .contentTypeKey,
        ]) else { return [] }
        var facts: [(label: String, value: String)] = []
        if !isStoredImage, let type = values.localizedTypeDescription { facts.append(("種類", type)) }
        if values.contentType?.conforms(to: .image) == true, let size = pixelSize(url) {
            facts.append(("寸法", "\(size.width) × \(size.height)"))
        }
        if let size = values.fileSize { facts.append(("サイズ", Int64(size).formatted(.byteCount(style: .file)))) }
        if !isStoredImage, let date = values.contentModificationDate {
            facts.append(("変更日", date.formatted(date: .abbreviated, time: .shortened)))
        }
        return facts
    }

    /// 画像全体を展開せず、見出しだけを読む。
    private static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }
}
