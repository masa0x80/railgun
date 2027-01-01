import AppKit
import RailgunCore

/// タブの種類。検索する画面を分ける
nonisolated enum TabSource { case browser, rex }

/// タブを読み取れるアプリ
nonisolated struct TabApp: Equatable, Sendable {
    /// バンドル ID
    var id: String
    var name: String
    var url: URL
    var source = TabSource.browser
}

/// 選択中のタブの中身
nonisolated struct TabPreview: Sendable {
    struct Pane: Sendable {
        var label = ""
        var screen: TerminalScreen
    }

    /// 画像を表示する幅（ポイント）
    static let imageWidth: CGFloat = 488

    var panes: [Pane] = []
    var image: CGImage?
    var note: String?
}

nonisolated enum TabError: LocalizedError {
    case notPermitted, noResponse, failed(String)

    var errorDescription: String? {
        switch self {
        case .notPermitted: "オートメーションが許可されていません"
        case .noResponse: "応答がありません"
        case .failed(let message): message
        }
    }
}

/// 起動中のブラウザーと Rex のタブを読み取り、選んだものを前面に出す。
nonisolated enum TabService {
    private static let rexID = "com.superlogical.rex"
    /// Firefox は、タブを読み取る手段を用意していない
    private static let bundleIDs = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        rexID,
    ]

    /// 起動していないアプリに問い合わせると起動してしまうので、起動中のものだけを返す。
    static func runningApps() -> [TabApp] {
        // NSRunningApplication.runningApplications(withBundleIdentifier:) は、ほかのアプリが起動や終了をした瞬間に空を返すことがある
        let running = NSWorkspace.shared.runningApplications
        return bundleIDs.compactMap { id in
            guard let app = running.first(where: { $0.bundleIdentifier == id }),
                  let url = app.bundleURL else { return nil }
            return TabApp(id: id, name: app.localizedName ?? id, url: url, source: id == rexID ? .rex : .browser)
        }
    }

    static func load(_ app: TabApp) async throws -> [OpenTab] {
        if app.source == .rex {
            let sessions = try OpenTab.rexSessionIDs(await rex(app, ["ls", "--json"]))
            var tabs: [OpenTab] = []
            for session in sessions {
                let found = try OpenTab.rexTabs(await rex(app, ["window", "ls", "-s", session, "--json"]))
                // 状態が分からなくても、一覧は出せる
                let status = try? await rex(app, ["do", "-s", session, "-e", OpenTab.rexStatusScript, "--json"])
                tabs += status.flatMap { try? OpenTab.addingRexStatus($0, to: found) } ?? found
            }
            return tabs
        }
        try await requestPermission(app)
        let tabs = try JSONDecoder().decode([OpenTab].self, from: await script(browserScript, [app.id, "list"]))
        // 表示中のタブを撮っておき、背後に回ったあとのプレビューに使う
        Task {
            for tab in tabs where tab.isActive == true {
                _ = try? await TabSnapshots.shared.image(of: tab, in: app)
            }
        }
        return tabs
    }

    /// ウインドウで表示中のタブ。指定しなければ、いちばん手前のウインドウを調べる。
    /// 許可がまだなら、確認の画面は出さずに nil を返す。
    static func activeTab(in app: TabApp, windowID: String = "") async -> (tab: OpenTab, bounds: CGRect?)? {
        struct Window: Decodable { var bounds: [CGFloat]? }
        guard await permission(app, asks: false) == noErr,
              let data = try? await script(browserScript, [app.id, "active", windowID]) else { return nil }
        guard let tab = try? JSONDecoder().decode(OpenTab.self, from: data) else { return nil }
        let bounds = (try? JSONDecoder().decode(Window.self, from: data))?.bounds
        return (tab, bounds.flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil })
    }

    static func show(_ tab: OpenTab, in app: TabApp) async throws {
        if app.source == .rex {
            // Rex は、ほかのアプリからの操作では前面に出てこないことがある
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
            try await requestPermission(app)
            // どのタブを表示するかはアプリ側が決めるので、railgun.lua のアクションに任せる
            try Data("\(tab.windowID) \(tab.id)\n".utf8).write(to: AppPaths.standard.rexTabFile, options: .atomic)
            let result = try await script(rexScript, [app.id, tab.windowID])
            // railgun.lua を読み込んでいなければ、できる範囲で切り替える
            let refusal = String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if refusal != "performed" {
                _ = try await rex(app, ["focus", "-s", tab.windowID, tab.id])
                throw TabError.failed("Rex が railgun_show_tab を実行できませんでした（\(refusal)）")
            }
        } else {
            try await requestPermission(app)
            _ = try await script(browserScript, [app.id, "show", tab.windowID, tab.id, tab.url ?? ""])
        }
    }

    /// 新しく撮らずに、すぐ出せるもの。
    static func savedPreview(_ tab: OpenTab, in app: TabApp) async -> TabPreview? {
        guard app.source == .browser, let image = await TabSnapshots.shared.saved(tab, in: app) else { return nil }
        // 表示中なら、撮れしだい差し替わる
        return TabPreview(image: image, note: tab.isActive == true ? nil : savedNote)
    }

    private static let savedNote = "前に表示していたときの画像"

    static func preview(_ tab: OpenTab, in app: TabApp) async throws -> TabPreview {
        if app.source == .rex {
            struct Format: Decodable { var content: String }
            let panes = (tab.panes ?? []).prefix(3)
            var preview = TabPreview()
            for pane in panes {
                let target = ["-s", tab.windowID, "-b", pane.id]
                // 色の一覧は先頭に入る。読めなければ標準の色で表示する
                let options = #"{"format":"vt","extra_palette":true,"max_bytes":20000}"#
                let palette = try? JSONDecoder().decode(Format.self, from: await rex(app, ["block", "call"] + target + ["format", options]))
                let text = String(decoding: try await rex(app, ["capture"] + target + ["--trim", "--format=vt"]), as: UTF8.self)
                preview.panes.append(.init(
                    label: panes.count > 1 ? pane.label : "",
                    screen: TerminalScreen(text, palette: palette?.content ?? "", lines: 80)))
            }
            return preview
        }
        var preview = TabPreview()
        var problem: String?
        if !TabSnapshots.isAllowed {
            preview.note = "ウインドウの画像を表示するには、⌘O から「ウインドウの画像を許可」を選んでください"
        } else if tab.isActive == true {
            do {
                preview.image = try await TabSnapshots.shared.image(of: tab, in: app)
            } catch {
                problem = "ウインドウの画像を撮れませんでした（\(error.localizedDescription)）"
            }
        }
        if preview.image == nil, let image = await TabSnapshots.shared.saved(tab, in: app) {
            (preview.image, preview.note) = (image, savedNote)
        }
        if preview.image == nil, preview.note == nil {
            preview.note = problem ?? "まだ画像がありません。ブラウザーで数秒表示すると、次から画像が出ます"
        }
        return preview
    }

    /// 初めてのアプリなら、許可を求める画面が出る。答えるまで待つ。
    private static func requestPermission(_ app: TabApp) async throws {
        if await permission(app, asks: true) == OSStatus(errAEEventNotPermitted) { throw TabError.notPermitted }
    }

    private static func permission(_ app: TabApp, asks: Bool) async -> OSStatus {
        await inBackground {
            let target = NSAppleEventDescriptor(bundleIdentifier: app.id)
            return withExtendedLifetime(target) {
                AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, asks)
            }
        }
    }

    // MARK: - コマンドの実行

    private static func rex(_ app: TabApp, _ arguments: [String]) async throws -> Data {
        let command = app.url.appendingPathComponent("Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
        return try await run(command, arguments + ["--autostart=false"])
    }

    private static func script(_ source: String, _ arguments: [String]) async throws -> Data {
        try await run(URL(fileURLWithPath: "/usr/bin/osascript"), ["-l", "JavaScript", "-e", source] + arguments)
    }

    static func run(_ command: URL, _ arguments: [String], timeout: TimeInterval = 10) async throws -> Data {
        let running = RunningProcess()
        return try await withTaskCancellationHandler {
            try await run(command, arguments, timeout: timeout, in: running)
        } onCancel: {
            running.stop()
        }
    }

    /// 選択が移るなどして不要になったら、途中で止める。
    private final class RunningProcess: @unchecked Sendable {
        let process = Process()
        private let lock = NSLock()
        private var isStopped = false

        func start() throws {
            try lock.withLock {
                if isStopped { throw CancellationError() }
                try process.run()
            }
        }

        func stop() {
            lock.withLock {
                isStopped = true
                if process.isRunning { process.terminate() }
            }
        }
    }

    private static func run(
        _ command: URL, _ arguments: [String], timeout: TimeInterval, in running: RunningProcess
    ) async throws -> Data {
        try await inBackground {
            Result {
                let process = running.process
                let (output, errors) = (Pipe(), Pipe())
                process.executableURL = command
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = errors
                try running.start()
                // 固まったアプリを、いつまでも待たない
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler { running.stop() }
                timer.resume()
                defer { timer.cancel() }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                if process.terminationReason == .uncaughtSignal { throw TabError.noResponse }
                guard process.terminationStatus == 0 else {
                    if message.contains("(-1743)") { throw TabError.notPermitted }
                    throw TabError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                return data
            }
        }.get()
    }

    /// 待っている間、ほかの処理を止めないようにする。
    private static func inBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    // MARK: - スクリプト

    /// Safari のタブには ID がないので、並び順を使い、選ぶときに URL で確かめる。
    static let browserScript = """
        function run([bundleID, command, windowID, tabID, url]) {
            const app = Application(bundleID)
            const isSafari = bundleID.startsWith("com.apple.")
            const windowIDs = app.windows.id()
            if (command === "list") {
                const result = []
                for (const id of windowIDs) {
                    try {
                        const window = app.windows.byId(id)
                        const tabs = window.tabs
                        const titles = isSafari ? tabs.name() : tabs.title()
                        const urls = tabs.url()
                        let active = -1
                        try {
                            active = isSafari ? window.currentTab().index() - 1 : tabs.id().indexOf(window.activeTab.id())
                        } catch (error) {
                            // 表示中のタブが分からなくても、一覧は出せる
                        }
                        const ids = isSafari ? titles.map((_, index) => index) : tabs.id()
                        titles.forEach((title, index) => result.push({
                            id: String(ids[index]), windowID: String(id), title: title || urls[index] || "", url: urls[index] || null,
                            isActive: index === active,
                        }))
                    } catch (error) {
                        // 設定画面など、タブのないウインドウ
                    }
                }
                return JSON.stringify(result)
            }

            if (command === "active") {
                const id = windowID ? windowIDs.find(id => String(id) === windowID) : windowIDs[0]
                if (id === undefined) return "null"
                const window = app.windows.byId(id)
                // 自動で撮るときは、シークレットウインドウを除く。Safari のプライベートウインドウは、見分ける手段がない
                if (!windowID && !isSafari && window.mode() !== "normal") return "null"
                const tab = isSafari ? window.currentTab : window.activeTab
                const url = tab.url() || null
                let bounds = null
                try {
                    const { x, y, width, height } = window.bounds()
                    bounds = [x, y, width, height]
                } catch (error) {
                    // 位置が分からなくても、題名で見分けられる
                }
                return JSON.stringify({
                    id: isSafari ? "" : String(tab.id()), windowID: String(id), title: (isSafari ? tab.name() : tab.title()) || url || "", url, isActive: true, bounds,
                })
            }

            const id = windowIDs.find(id => String(id) === windowID)
            if (id === undefined) throw new Error("ウインドウが見つかりません")
            const window = app.windows.byId(id)
            let index
            if (isSafari) {
                const urls = window.tabs.url().map(value => value || "")
                index = urls[Number(tabID)] === url ? Number(tabID) : urls.indexOf(url)
            } else {
                index = window.tabs.id().findIndex(id => String(id) === tabID)
            }
            if (index < 0) throw new Error("タブが見つかりません")
            if (isSafari) {
                window.currentTab = window.tabs[index]
                if (window.miniaturized()) window.miniaturized = false
            } else {
                window.activeTabIndex = index + 1
                if (window.minimized()) window.minimized = false
            }
            window.index = 1
            app.activate()
        }
        """

    static let rexScript = """
        function run([bundleID, sessionID]) {
            const app = Application(bundleID)
            let refusal
            const perform = () => {
                try {
                    // 一覧での名前は、init.lua に書いたものと同じとは限らない
                    const ids = app.actions.id()
                    const id = ids.find(id => id.endsWith("railgun_show_tab"))
                    if (id === undefined) {
                        const custom = ids.filter(id => !id.includes(".")).slice(0, 3)
                        refusal = `Rex の一覧にありません。全 ${ids.length} 件、init.lua のもの: ${custom.join(", ") || "なし"}`
                        return false
                    }
                    app.perform(app.actions.byId(id))
                    return true
                } catch (error) {
                    refusal = String(error)
                    return false
                }
            }
            if (perform()) return "performed"
            // アプリが持つ一覧が古いままのことがあるので、読み直させる
            try { app.perform("client.config.reload") } catch (error) {}
            for (let i = 0; i < 5; i++) {
                delay(0.2)
                if (perform()) return "performed"
            }
            const id = app.sessions.id().find(id => id.endsWith(sessionID.split(":").pop()))
            if (id === undefined) app.activate()
            else app.show(app.sessions.byId(id))
            return refusal
        }
        """
}
