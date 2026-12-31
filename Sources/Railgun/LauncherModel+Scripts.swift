import AppKit
import RailgunCore
import SwiftUI

/// スクリプトの実行、引数の入力、フォルダーの管理
extension LauncherModel {
    /// 設定ファイルを別の Mac と共有できるよう、ホームディレクトリーは ~ で表す。
    private static func itemID(_ script: ScriptCommand) -> String {
        "script:" + (script.id as NSString).abbreviatingWithTildeInPath
    }

    func scriptItem(_ script: ScriptCommand) -> Item {
        let inline = script.mode == .inline ? inlineResults[script.id]?.text : nil
        return Item(
            id: Self.itemID(script), title: script.title,
            keywords: "\(script.packageName ?? "") \(script.title)",
            subtitle: inline ?? script.packageName ?? script.description ?? "", accessory: "スクリプト",
            icon: scriptIcon(script), section: "スクリプト", arguments: script.arguments,
            presentation: script.mode == .fullOutput || script.needsConfirmation || !script.arguments.isEmpty ? .window : .none,
            actions: [
                ItemAction("実行") { [self] in start(script) },
                ItemAction("ファイルを開く") { [self] in open(script.file) },
                ItemAction("Finder で表示") { [self] in
                    hide()
                    NSWorkspace.shared.activateFileViewerSelecting([script.file])
                },
            ])
    }

    private func scriptIcon(_ script: ScriptCommand) -> ItemIcon {
        let fallback = ItemIcon.symbol("terminal", .iconGray)
        guard let icon = script.icon, !icon.hasPrefix("http") else { return fallback }
        let path = URL(
            fileURLWithPath: (icon as NSString).expandingTildeInPath,
            relativeTo: script.file.deletingLastPathComponent())
        if FileManager.default.fileExists(atPath: path.path) { return .image(path.absoluteURL) }
        return icon.count <= 2 ? .emoji(icon) : fallback
    }

    private func start(_ script: ScriptCommand) {
        let id = Self.itemID(script)
        let values = script.arguments.indices.map { argumentValue(for: id, script.arguments, at: $0) }
        if let missing = script.arguments.indices.first(where: { !script.arguments[$0].isOptional && values[$0].isEmpty }) {
            if focusedField == .argument(missing) {
                notify("「\(script.arguments[missing].placeholder)」を入力してください", true)
            }
            focusedField = .argument(missing)
            return
        }
        recordUsage(id)
        // パスワードは使い終えたら残さない
        for (index, argument) in script.arguments.enumerated() where argument.type == .password {
            argumentValues[id]?[index] = nil
        }
        confirmAndRun(script, arguments: values)
    }

    private func confirmAndRun(_ script: ScriptCommand, arguments: [String]) {
        guard script.needsConfirmation else {
            run(script, arguments: arguments)
            return
        }
        push(.confirmation(.init(message: "「\(script.title)」を実行しますか？", confirmTitle: "実行") { [self] in
            run(script, arguments: arguments)
        }))
    }

    private func run(_ script: ScriptCommand, arguments: [String]) {
        let execution = ScriptExecution(command: script, arguments: arguments)
        switch script.mode {
        case .fullOutput:
            cancelScript()
            scriptExecution = execution
            scriptOutput = ""
            scriptResult = nil
            push(.scriptOutput(script))
            Task {
                async let result = execution.run()
                let polling = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                        if scriptExecution === execution, scriptResult == nil { scriptOutput = execution.output }
                    }
                }
                let finished = await result
                polling.cancel()
                guard scriptExecution === execution else { return }
                scriptOutput = finished.output
                scriptResult = finished
            }
        case .inline:
            runInline(script)
        case .compact, .silent:
            hide()
            if script.mode == .compact { notify("\(script.title) を実行中…", false) }
            Task {
                let result = await execution.run()
                if result.succeeded {
                    notify(result.lastLine ?? "\(script.title) が完了しました", false)
                } else {
                    notify(result.lastLine ?? "\(script.title) が失敗しました（終了コード \(result.exitCode)）", true)
                }
            }
        }
    }

    func cancelScript() {
        if scriptResult == nil { scriptExecution?.cancel() }
        scriptExecution = nil
    }

    func copyScriptOutput() { copy(scriptOutput) }

    /// inline のスクリプトを、前回の実行から refreshTime が過ぎていれば実行する。
    func refreshInlineScripts() {
        for script in scripts where script.mode == .inline {
            let age = inlineResults[script.id].map { Date().timeIntervalSince($0.date) } ?? .infinity
            if age >= script.refreshInterval ?? .infinity { runInline(script) }
        }
    }

    private func runInline(_ script: ScriptCommand) {
        guard runningInline.insert(script.id).inserted else { return }
        Task {
            let result = await ScriptExecution(command: script, arguments: []).run()
            runningInline.remove(script.id)
            inlineResults[script.id] = (result.firstLine ?? (result.succeeded ? "" : "失敗しました"), Date())
            refresh()
        }
    }

    // MARK: - スクリプトの引数

    func resetFocusIfSelectionChanged() {
        guard selectedItem?.id != argumentOwner else { return }
        argumentOwner = selectedItem?.id
        focusedField = .query
    }

    /// 引数のある項目を自分で選んだら、すぐ入力できるようにする。検索中に候補が変わっただけのときは呼ばない。
    /// 選択肢の欄は矢印キーを使うので、そこから次の項目へ進めなくならないよう移らない。
    func focusFirstArgument() {
        if let first = selectedItem?.arguments.first, first.type != .dropdown { focusedField = .argument(0) }
    }

    private func argumentValue(for id: String, _ arguments: [ScriptCommand.Argument], at index: Int) -> String {
        if let value = argumentValues[id]?[index] { return value }
        // 必須の選択肢は、最初のものを選んだ状態にする
        let argument = arguments[index]
        return argument.type == .dropdown && !argument.isOptional ? argument.choices.first?.value ?? "" : ""
    }

    func argumentValue(at index: Int) -> String {
        guard let item = selectedItem, item.arguments.indices.contains(index) else { return "" }
        return argumentValue(for: item.id, item.arguments, at: index)
    }

    func setArgumentValue(_ value: String, at index: Int) {
        guard let item = selectedItem, item.arguments.indices.contains(index) else { return }
        argumentValues[item.id, default: [:]][index] = value
    }

    /// 検索欄と引数の欄を順に移る。引数がなければ false。
    func moveFocus(_ delta: Int) -> Bool {
        guard let count = selectedItem?.arguments.count, count > 0 else { return false }
        let current = if case .argument(let index) = focusedField { index + 1 } else { 0 }
        let next = (current + delta + count + 1) % (count + 1)
        focusedField = next == 0 ? .query : .argument(next - 1)
        return true
    }

    /// 選択肢の欄にいるとき、前後の選択肢に切り替える。
    func moveChoice(_ delta: Int) -> Bool {
        guard case .argument(let index) = focusedField, let arguments = selectedItem?.arguments,
              arguments.indices.contains(index), arguments[index].type == .dropdown else { return false }
        let values = (arguments[index].isOptional ? [""] : []) + arguments[index].choices.map(\.value)
        guard !values.isEmpty else { return true }
        let current = values.firstIndex(of: argumentValue(at: index)) ?? 0
        setArgumentValue(values[(current + delta + values.count) % values.count], at: index)
        return true
    }

    // MARK: - スクリプトのフォルダー

    func scriptFolderItems() -> [Item] {
        let add = ItemAction("フォルダーを追加", key: "n") { [self] in addScriptFolders() }
        let folders = config.scriptDirectories.enumerated().map { index, path in
            let url = Config.directoryURL(path)
            let exists = FileManager.default.fileExists(atPath: url.path)
            let count = scripts.filter { $0.folder == url }.count
            return Item(
                id: "folder:\(index):\(path)", title: path, subtitle: exists ? "" : "見つかりません",
                accessory: exists ? "\(count) 件" : "",
                icon: exists ? .symbol("folder", .iconGreen) : .symbol("exclamationmark.triangle", .iconAmber),
                section: "スクリプトのフォルダー",
                actions: [
                    ItemAction("Finder で開く") { [self] in open(url) },
                    add,
                    ItemAction("一覧から外す", key: "d", isDestructive: true) { [self] in
                        updateConfig { $0.scriptDirectories.removeAll { $0 == path } }
                    },
                ])
        }
        return folders.filter { query.isEmpty || matches(query, [$0.title]) || matchesText(query, $0.title) }
            + [Item(id: "add-folder", title: "フォルダーを追加", icon: .symbol("folder.badge.plus", .iconGreen), actions: [add])]
    }

    private func addScriptFolders() {
        Task {
            let urls = await chooseFolders()
            if !urls.isEmpty { updateConfig { config in urls.forEach { config.addScriptDirectory($0) } } }
        }
    }
}
