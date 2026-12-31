import CoreServices
import Foundation

/// ファイルの変更を知らせる。エディターが別のファイルに置き換えて保存しても、リンク先が変わっても検知する。
final class FileWatcher {
    private let onChange: () -> Void
    private var paths: Set<String> = []
    private var stream: FSEventStreamRef?

    init(onChange: @escaping () -> Void) { self.onChange = onChange }

    isolated deinit { stop() }

    /// まだないファイルも指定できる。前に指定したものは監視しなくなる。
    func watch(_ files: [URL]) {
        // リンクそのものと、リンク先の両方を見る
        let paths = Set(files.flatMap { [$0.path, $0.resolvingSymlinksInPath().path] }.map(Self.canonical))
        guard paths != self.paths else { return }
        stop()
        self.paths = paths
        guard !paths.isEmpty else { return }
        // リンクを渡すとリンク先しか監視されないので、リンクが入っているフォルダーを見る
        let targets = Set(paths.map { path in
            (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil
                ? path : (path as NSString).deletingLastPathComponent
        })
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        // 続けて届いた変更は、0.3 秒分をまとめる
        guard let stream = FSEventStreamCreate(
            nil, fileWatcherCallback, &context, Array(targets) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    fileprivate func filesDidChange(_ changed: [String]) {
        if !paths.isDisjoint(with: changed) { onChange() }
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// 途中のフォルダーのリンクだけをたどる。最後の名前はリンクでもそのまま残す。
    private static func canonical(_ path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        guard let resolved = realpath(folder, nil) else { return path }
        defer { free(resolved) }
        return (String(cString: resolved) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }
}

private nonisolated func fileWatcherCallback(
    _: ConstFSEventStreamRef, context: UnsafeMutableRawPointer?, _: Int, eventPaths: UnsafeMutableRawPointer,
    _: UnsafePointer<FSEventStreamEventFlags>, _: UnsafePointer<FSEventStreamEventId>
) {
    let changed = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
    let address = UInt(bitPattern: context)
    // メインキューを指定しているので、メインスレッドで届く
    MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
        Unmanaged<FileWatcher>.fromOpaque(pointer).takeUnretainedValue().filesDidChange(changed)
    }
}
