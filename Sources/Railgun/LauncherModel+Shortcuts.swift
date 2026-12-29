import RailgunCore
import SwiftUI

/// エイリアスとホットキー
extension LauncherModel {
    struct ShortcutDraft {
        /// ランチャー自体のホットキーを表す ID。エイリアスは持たない
        static let launcherID = "launcher"
        var id: String
        var title: String
        var alias: String
    }

    /// ホットキーが押されたときに、一覧から選んだのと同じ操作をする。
    func trigger(id: String) {
        guard let item = launchableItems().first(where: { $0.id == id }) else {
            notify("ホットキーに割り当てた項目が見つかりません: \(id)", true)
            return
        }
        switch item.presentation {
        case .none:
            item.actions.first?.perform()
        case .screen(let screen):
            if isWindowVisible(), isShowing(screen) {
                hide()
                return
            }
            recordUsage(id)
            present(screen)
            showWindow()
        case .window:
            present(.root)
            if !item.arguments.isEmpty {
                // 引数を入力できるよう、項目を選んだ状態で開く
                query = item.title
                selection = items.firstIndex { $0.id == id } ?? 0
            }
            item.actions.first?.perform()
            showWindow()
        }
    }

    func editShortcut(id: String, title: String) {
        push(.shortcutForm(.init(id: id, title: title, alias: config.shortcuts[id]?.alias ?? "")))
        let current = id == ShortcutDraft.launcherID ? config.hotkeys.launcher : config.shortcuts[id]?.hotkey
        hotkeyDraft = current.flatMap { Hotkey($0) }
    }

    func startRecordingHotkey() {
        guard !isRecordingHotkey else { return }
        isRecordingHotkey = true
        suspendHotkeys(true)
    }

    func stopRecordingHotkey() {
        guard isRecordingHotkey else { return }
        isRecordingHotkey = false
        suspendHotkeys(false)
    }

    func clearHotkey() {
        hotkeyDraft = nil
        stopRecordingHotkey()
    }

    /// 記録中に押されたキー。Esc で取り消し、Delete で割り当てを消す。
    func recordHotkey(keyCode: UInt32, modifiers: UInt32) {
        if modifiers == 0, keyCode == 53 {
            stopRecordingHotkey()
        } else if modifiers == 0, keyCode == 51 {
            clearHotkey()
        } else if let hotkey = Hotkey(keyCode: keyCode, modifiers: modifiers) {
            hotkeyDraft = hotkey
            stopRecordingHotkey()
        } else {
            notify("⌘・⌥・⌃ のいずれかと組み合わせてください", true)
        }
    }

    func saveShortcut(_ draft: ShortcutDraft) {
        stopRecordingHotkey()
        let isLauncher = draft.id == ShortcutDraft.launcherID
        let alias = draft.alias.trimmingCharacters(in: .whitespaces)
        if !alias.isEmpty, let other = config.shortcuts.first(where: {
            $0.key != draft.id && $0.value.alias.map(FuzzyMatcher.fold) == FuzzyMatcher.fold(alias)
        }) {
            notify("エイリアス「\(alias)」は「\(title(of: other.key))」で使われています", true)
            return
        }
        if let hotkey = hotkeyDraft {
            let assigned = config.shortcuts.mapValues(\.hotkey)
                .merging([ShortcutDraft.launcherID: config.hotkeys.launcher]) { $1 }
            if let other = assigned.first(where: { $0.key != draft.id && $0.value.flatMap { Hotkey($0) } == hotkey }) {
                notify("\(hotkey.symbol) は「\(title(of: other.key))」で使われています", true)
                return
            }
        }
        let text = hotkeyDraft?.text
        let saved = updateConfig { config in
            if isLauncher {
                config.hotkeys.launcher = text
            } else {
                let isEmpty = alias.isEmpty && text == nil
                config.shortcuts[draft.id] = isEmpty ? nil : .init(alias: alias.isEmpty ? nil : alias, hotkey: text)
            }
        }
        if saved { pop() }
    }

    private func title(of id: String) -> String {
        if id == ShortcutDraft.launcherID { return "Railgun を開く" }
        return launchableItems().first { $0.id == id }?.title ?? id
    }
}
