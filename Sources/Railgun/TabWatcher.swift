import AppKit
import RailgunCore

/// ブラウザーが最前面の間だけ動き、見たタブの画像を残す。背後に回ったタブは撮れないので、表示中に撮っておく。
/// 題名だけを定期的に見て、URL の問い合わせと撮影は、タブが変わって落ち着いたときに 1 回だけ行う。
final class TabWatcher {
    private var app: TabApp?
    private var processID: pid_t = 0
    private var timer: Timer?
    private var settling = TabSettling()
    private var isCapturing = false

    var isEnabled = false {
        didSet { if isEnabled != oldValue { update(NSWorkspace.shared.frontmostApplication) } }
    }

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(NSWorkspace.shared.frontmostApplication) }
        }
    }

    private func update(_ running: NSRunningApplication?) {
        timer?.invalidate()
        timer = nil
        settling = TabSettling()
        app = nil
        guard isEnabled, TabSnapshots.isAllowed, let running,
              let app = TabService.runningApps().first(where: { $0.id == running.bundleIdentifier && $0.source == .browser })
        else { return }
        self.app = app
        processID = running.processIdentifier
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        guard !isCapturing, let app else { return }
        let title = frontWindowTitle()
        guard settling.settles(with: title), let title else { return }
        isCapturing = true
        Task {
            // 撮れなくても、次にタブが変わったときに試す
            _ = try? await TabSnapshots.shared.captureFront(of: app, windowTitle: title)
            isCapturing = false
        }
    }

    private func frontWindowTitle() -> String? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        // 手前のものから順に並んでいる。小さいものは、メニューや吹き出し
        let window = windows?.first {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == processID, $0[kCGWindowLayer as String] as? Int == 0,
                  let bounds = $0[kCGWindowBounds as String] as? [String: Double] else { return false }
            return bounds["Width"] ?? 0 > 200 && bounds["Height"] ?? 0 > 200
        }
        return window?[kCGWindowName as String] as? String
    }
}
