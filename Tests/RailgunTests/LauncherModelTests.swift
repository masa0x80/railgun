import AppKit
import RailgunCore
import SwiftUI
import Testing
@testable import Railgun

/// 実際の設定やクリップボードに触れないよう、一時ディレクトリーで動かす。
@Suite(.serialized) final class LauncherModelTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-ui-\(UUID().uuidString)")
    let model: LauncherModel
    var hideCount = 0
    var messages: [(text: String, isError: Bool)] = []

    init() throws {
        model = LauncherModel(paths: AppPaths(config: root.appendingPathComponent("config"), data: root.appendingPathComponent("data")))
        model.hide = { [unowned self] in hideCount += 1 }
        model.notify = { [unowned self] in messages.append(($0, $1)) }
        model.apps = [
            InstalledApp(url: URL(fileURLWithPath: "/System/Applications/Calculator.app"), name: "計算機", fileName: "Calculator"),
            InstalledApp(url: URL(fileURLWithPath: "/System/Applications/Calendar.app"), name: "カレンダー", fileName: "Calendar"),
        ]
        model.reloadFiles()
    }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    @Test func searchesAppsAndCalculates() {
        model.query = "calculator"
        #expect(model.selectedItem?.title == "計算機")
        model.query = "カレ"
        #expect(model.selectedItem?.title == "カレンダー")
        model.query = "1200*1.1"
        #expect(model.selectedItem?.title == "1,320")
    }

    @Test func findsSettingsPanesByEitherName() {
        model.settingsPanes = [SettingsPane(id: "com.apple.Displays-Settings.extension", name: "ディスプレイ", otherNames: ["Displays"])]
        for query in ["ディスプレイ", "displays"] {
            model.query = query
            #expect(model.selectedItem?.id == "settings:com.apple.Displays-Settings.extension")
        }
        #expect(model.selectedItem?.accessory == "システム設定")
        #expect(model.selectedItem?.actions.map(\.title) == ["開く", "エイリアスとホットキーを設定"])
    }

    @Test func escapeGoesBackStepByStep() {
        model.query = "x"
        model.escape()
        #expect(model.query == "x" && hideCount == 1)
    }

    @Test func restoresPreviousInput() {
        model.query = "c"
        model.selection = 1
        let selected = model.selectedItem?.id
        model.escape()
        model.present()
        #expect(model.query == "c" && model.selection == 1 && model.selectedItem?.id == selected)
    }
    @Test func setsAliasAndHotkey() throws {
        var suspended: [Bool] = []
        model.suspendHotkeys = { suspended.append($0) }
        model.query = "calculator"
        #expect(model.performShortcut("e"))
        guard case .shortcutForm(var draft) = model.screen else { Issue.record("設定画面でない"); return }
        draft.alias = " zz "
        model.startRecordingHotkey()
        model.recordHotkey(keyCode: 8, modifiers: 0)
        #expect(model.isRecordingHotkey && messages.last?.isError == true)
        model.recordHotkey(keyCode: 8, modifiers: 0x0900)
        #expect(!model.isRecordingHotkey && suspended == [true, false])
        model.saveShortcut(draft)
        let id = "app:/System/Applications/Calculator.app"
        #expect(try TOMLFile.read(Config.self, from: model.paths.configFile)?.shortcuts
            == [id: .init(alias: "zz", hotkey: "option+cmd+c")])
        model.query = "ZZ"
        #expect(model.selectedItem?.id == id && model.selectedItem?.hotkey?.symbol == "⌥⌘C")

        // 他の項目やランチャーとの重複は保存しない
        model.query = "calendar.app"
        model.query = "カレンダー"
        let other = try #require(model.items.first { $0.id.hasPrefix("app:") })
        #expect(other.title == "カレンダー")
        model.selection = try #require(model.items.firstIndex { $0.id == other.id })
        #expect(model.performShortcut("e"))
        model.saveShortcut(.init(id: other.id, title: "", alias: "zz"))
        #expect(messages.last?.text.contains("計算機") == true)
        model.recordHotkey(keyCode: 49, modifiers: 0x0800)
        model.saveShortcut(.init(id: other.id, title: "", alias: ""))
        #expect(messages.last?.text.contains("Railgun を開く") == true)
        #expect(model.config.shortcuts.count == 1)

        // 両方を空にすると設定ごと消える
        model.clearHotkey()
        model.saveShortcut(.init(id: id, title: "", alias: ""))
        #expect(model.config.shortcuts.isEmpty)
    }

    /// 全画面を描画する。RAILGUN_SNAPSHOT_DIR を指定すると PNG を書き出す。
    @Test func rendersEveryScreen() async throws {
        _ = NSApplication.shared
        let size = LauncherPanel.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: LauncherView(model: model)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.usesLiquidGlass, false))
        window.contentView = view

        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(150))
            view.layoutSubtreeIfNeeded()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            if let directory = ProcessInfo.processInfo.environment["RAILGUN_SNAPSHOT_DIR"] {
                try image.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
        }
        model.present()
        try await capture("root")
        for (name, appearance) in [("root-light", NSAppearance.Name.aqua), ("root-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await capture(name)
        }
        window.appearance = nil
        model.query = "2000*1.08"
        try await capture("calculator")
    }
}
