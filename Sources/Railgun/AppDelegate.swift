import AppKit
import RailgunCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = LauncherModel(paths: .standard)
    private let hud = HUD()
    private let paster = Paster()
    private let hotkeys = HotkeyCenter()
    private let calendar = CalendarService()
    private let reminders = ReminderService()
    private let expander = SnippetExpander()
    private let tabWatcher = TabWatcher()
    private lazy var monitor = ClipboardMonitor(history: model.clipboard)
    private lazy var panel = LauncherPanel(model: model)
    private lazy var watcher = FileWatcher { [weak self] in self?.model.reloadIfChanged() }
    private var statusItem: NSStatusItem?
    private let loginItem = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLoginItem), keyEquivalent: "")

    func applicationDidFinishLaunching(_: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }
        connect()
        setUpStatusItem()
        calendar.reload()
        reminders.reload()
        model.reloadFiles()
        Task { await model.rescan() }
        InputRequest.listen { [weak self] keyword in
            guard let self, !self.panel.isKeyWindow else { return false }
            return self.model.requestInput(forKeyword: keyword)
        }

        // 開いている間だけ、残り時間の表示と inline スクリプトを更新する
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.model.refresh()
                self.model.refreshInlineScripts()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        show()
        return false
    }

    /// モデルと OS の機能をつなぐ。
    private func connect() {
        panel.inputSource = InputSourceSwitcher()
        panel.lookUpKey = HotkeyCenter(signature: 0x5241_4C55) // "RALU"
        model.hide = { [weak self] in self?.panel.orderOut(nil) }
        model.notify = { [weak self] in self?.hud.show($0, isError: $1) }
        model.calendarAccess = { [calendar] in calendar.access }
        model.calendarEvents = { [calendar] in calendar.events }
        model.requestCalendarAccess = { [calendar] in await calendar.requestAccess() }
        model.searchDictionary = DictionaryService.search
        model.isInDictionary = DictionaryService.contains
        model.tabApps = TabService.runningApps
        model.loadTabs = TabService.load
        model.savedTabPreview = { await TabService.savedPreview($0, in: $1) }
        model.previewTab = { try await TabService.preview($0, in: $1) }
        model.canCaptureWindows = { TabSnapshots.isAllowed }
        model.requestWindowCapture = { _ = CGRequestScreenCaptureAccess() }
        model.showTab = { try await TabService.show($0, in: $1) }
        model.chooseFolders = { [weak self] in self?.chooseFolders() ?? [] }
        model.isWindowVisible = { [weak self] in self?.panel.isVisible ?? false }
        model.showWindow = { [weak self] in self?.showPanel() }
        model.suspendHotkeys = { [weak self] isSuspended in
            guard let self else { return }
            if isSuspended { self.hotkeys.unregisterAll() } else { self.registerHotkeys(self.model.config) }
        }
        model.resetWindowPosition = { [weak self] in self?.panel.resetPosition() }
        model.copyClipboardItem = { [weak self] in self?.monitor.copy($0, keepsFormatting: $1) }
        model.pasteCurrent = { [paster] in
            guard Self.ensureTrusted() else { return false }
            paster.pasteCurrent()
            return true
        }
        model.pasteSnippet = { [paster] output, deleting in
            guard Self.ensureTrusted() else { return false }
            paster.pasteTemporarily(output, deleting: deleting)
            return true
        }
        model.configDidChange = { [weak self] in self?.apply($0) }
        model.reminderAccess = { [reminders] in reminders.access }
        model.reminders = { [reminders] in reminders.reminders }
        model.requestReminderAccess = { [reminders] in await reminders.requestAccess() }
        model.setReminderCompleted = { [reminders] in try reminders.setCompleted($0, $1) }
        model.calendars = { [calendar] in calendar.calendars }
        model.saveEvent = { [calendar] in try calendar.save($0) }
        model.deleteEvent = { [calendar] in try calendar.delete($0, includingFuture: $1) }
        model.reminderLists = { [reminders] in reminders.lists }
        model.saveReminder = { [reminders] in try reminders.save($0) }
        model.deleteReminder = { [reminders] in try reminders.delete($0) }
        model.skipReminder = { [reminders] in try reminders.skip($0) }
        reminders.onChange = { [weak self] in self?.model.refresh() }
        calendar.onChange = { [weak self] in self?.model.refresh() }
        monitor.onChange = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.model.refresh()
        }
        paster.onPasteboardWrite = { [weak self] in self?.monitor.ignoreCurrentContents() }
        expander.snippets = { [weak self] in self?.model.snippets ?? [] }
        expander.isPaused = { [weak self] in self?.panel.isKeyWindow ?? true }
        expander.onExpand = { [weak self] snippet in
            guard let self, !self.model.requestInput(for: snippet) else { return }
            self.paster.pasteTemporarily(
                self.model.render(snippet), deleting: snippet.keyword?.count ?? 0, delay: .milliseconds(50))
        }
    }

    /// 選択画面を出している間はランチャーが閉じるので、終わったら開き直す。
    private func chooseFolders() -> [URL] {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.canCreateDirectories = true
        dialog.allowsMultipleSelection = true
        dialog.prompt = "追加"
        dialog.message = "スクリプトを置いたフォルダーを選んでください"
        NSApp.activate()
        let response = dialog.runModal()
        panel.show()
        return response == .OK ? dialog.urls : []
    }

    private static func ensureTrusted() -> Bool {
        if Paster.isTrusted { return true }
        Paster.requestTrust()
        return false
    }

    private func apply(_ config: Config) {
        Task { await TabSnapshots.shared.setLimit(config.tabs.maxImages) }
        tabWatcher.isEnabled = config.tabs.maxImages > 0
        monitor.excludedBundleIDs = Set(config.clipboard.excludedBundleIDs)
        config.clipboard.enabled ? monitor.start() : monitor.stop()
        expander.isEnabled = config.snippetExpansion
        watcher.watch(model.watchedFiles)
        // ホットキーの設定中なら、終わったときに登録し直す
        if !model.isRecordingHotkey { registerHotkeys(config) }
    }

    private func registerHotkeys(_ config: Config) {
        hotkeys.unregisterAll()
        var assignments: [(String?, () -> Void)] = [(config.hotkeys.launcher, { [weak self] in self?.toggle() })]
        for (id, shortcut) in config.shortcuts {
            assignments.append((shortcut.hotkey, { [weak self] in self?.model.trigger(id: id) }))
        }
        for case (let text?, let handler) in assignments {
            guard let hotkey = Hotkey(text), hotkeys.register(hotkey, handler: handler) else {
                hud.show("ショートカット「\(text)」を登録できません", isError: true)
                continue
            }
        }
    }

    private func toggle() {
        if panel.isVisible { panel.orderOut(nil) } else { show() }
    }

    private func show() {
        model.present()
        showPanel()
    }

    private func showPanel() {
        calendar.reload()
        reminders.reload()
        model.refresh()
        panel.show()
        Task { await model.rescan() }
    }

    // MARK: - メニューバー

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.make()
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Railgun を開く", action: #selector(openLauncher), keyEquivalent: "").target = self
        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func openLauncher() { show() }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            hud.show("ログイン項目を変更できません: \(error.localizedDescription)", isError: true)
        }
    }
}
