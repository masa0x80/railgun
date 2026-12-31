import AppKit
import RailgunCore
import SwiftUI

/// スニペットの検索と編集
extension LauncherModel {
    struct SnippetDraft {
        var snippet: Snippet
        var isNew: Bool
        /// 「,」で区切って入力するタグ
        var tagText: String
        /// 保存先。nil なら、いま書かれているファイルか最初のファイル
        var file: URL?

        init(snippet: Snippet, isNew: Bool) {
            self.snippet = snippet
            self.isNew = isNew
            tagText = snippet.tags.joined(separator: ", ")
        }
    }

    /// `{?名前}` の値を入力してもらうための情報
    struct SnippetInput: Identifiable {
        enum Purpose: Equatable {
            /// deleting は、貼り付ける前に消すキーワードの文字数
            case paste(deleting: Int)
            case copy
        }

        let id = UUID()
        let snippet: Snippet
        let purpose: Purpose

        /// 他のアプリでキーワードを入力して始めたもの
        var isFromKeyword: Bool { if case .paste(let deleting) = purpose { deleting > 0 } else { false } }
    }

    func snippetItems() -> [Item] {
        var found: [(snippet: Snippet, score: Int)] = []
        for snippet in snippets {
            if let snippetTag, !snippet.tags.contains(snippetTag) { continue }
            if showsKeywordsOnly, snippet.keyword == nil { continue }
            if let score = searchScore(snippet) { found.append((snippet, score)) }
        }
        func order(_ snippet: Snippet) -> String { showsKeywordsOnly ? snippet.keyword ?? "" : snippet.name }
        found.sort {
            $0.score != $1.score
                ? $0.score > $1.score
                : order($0.snippet).localizedStandardCompare(order($1.snippet)) == .orderedAscending
        }
        let matched = found.map { snippetItem($0.snippet) }
        guard matched.isEmpty else { return matched }
        return [Item(
            id: "new-snippet", title: "スニペットを作成", icon: .symbol("plus", .iconViolet), opensScreen: true,
            actions: [ItemAction("作成") { [self] in editSnippet(nil) }])]
    }

    /// 名前やキーワード、タグ、それらの組み合わせ、本文の順に優先する。一致しなければ nil。
    private func searchScore(_ snippet: Snippet) -> Int? {
        if query.isEmpty { return 0 }
        if showsKeywordsOnly, let score = FuzzyMatcher.score(query: query, candidates: [snippet.keyword ?? ""]) {
            return score + 1000
        }
        let names = [snippet.name, snippet.keyword ?? ""]
        // 画面の表示と同じ「#git」でも探せるようにする
        let tags = snippet.tags.map { "#" + $0 }
        if let score = FuzzyMatcher.score(query: query, candidates: names) { return score }
        if let score = FuzzyMatcher.score(query: query, candidates: snippet.tags + tags) { return score - 1000 }
        // 「git 取り消し」のように、タグ・名前・本文にまたがる語でも探せるようにする
        let text = (tags + names).joined(separator: "\n")
        if matchesText(query, text) { return -2000 }
        return matchesText(query, text + "\n" + snippet.text) ? -3000 : nil
    }

    private func snippetItem(_ snippet: Snippet) -> Item {
        Item(
            id: snippet.id.uuidString, title: snippet.name,
            subtitle: snippet.tags.map { "#" + $0 }.joined(separator: " "), accessory: snippet.keyword ?? "",
            icon: .symbol("quote.opening", .iconViolet), section: "スニペット",
            detail: ItemDetail(text: snippet.text, isMonospaced: true),
            actions: [
                ItemAction("貼り付け") { [self] in use(snippet, for: .paste(deleting: 0)) },
                ItemAction("コピー") { [self] in use(snippet, for: .copy) },
                ItemAction("編集", key: "e") { [self] in editSnippet(snippet) },
                ItemAction("新規作成", key: "n") { [self] in editSnippet(nil) },
                ItemAction("削除", key: "d", isDestructive: true) { [self] in
                    push(.confirmation(.init(message: "「\(snippet.name)」を削除しますか？", confirmTitle: "削除") { [self] in
                        updateSnippets(in: file(of: snippet)) { $0.removeAll { $0.id == snippet.id } }
                    }))
                },
            ])
    }

    // MARK: - タグ

    /// タグを選ぶ画面を開く。開いていれば閉じる。スニペットの画面でなければ false。
    func toggleSnippetTags() -> Bool {
        switch screen {
        case .snippets: push(.snippetTags(query: query))
        case .snippetTags: pop()
        default: return false
        }
        return true
    }

    /// 絞り込みをやめる。絞り込んでいなければ false。
    @discardableResult
    func clearSnippetTag() -> Bool {
        guard case .snippets = screen, snippetTag != nil else { return false }
        snippetTag = nil
        refresh()
        return true
    }

    func snippetTagItems() -> [Item] {
        func item(_ tag: String?, count: Int) -> Item {
            Item(
                id: tag.map { "tag:" + $0 } ?? "all-tags", title: tag ?? "すべてのスニペット", accessory: "\(count) 件",
                icon: .symbol(tag == nil ? "tag.slash" : "tag", .iconViolet), section: "タグで絞り込む", opensScreen: true,
                actions: [ItemAction("絞り込む") { [self] in
                    snippetTag = tag
                    pop()
                }])
        }
        let counts = snippets.flatMap { Set($0.tags) }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        let tags = counts.keys
            .filter { query.isEmpty || matches(query, [$0]) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { item($0, count: counts[$0] ?? 0) }
        return (snippetTag != nil && query.isEmpty ? [item(nil, count: snippets.count)] : []) + tags
    }

    // MARK: - キーワード

    /// キーワードの付いたものだけに絞り込む。もう一度呼ぶと外す。スニペットの画面でなければ false。
    func toggleKeywordFilter() -> Bool {
        guard case .snippets = screen else { return false }
        if clearKeywordFilter() { return true }
        guard snippets.contains(where: { $0.keyword != nil }) else {
            notify("キーワードの付いたスニペットはありません", true)
            return true
        }
        showsKeywordsOnly = true
        selection = 0
        refresh(keepingSelection: false)
        return true
    }

    /// キーワードでの絞り込みをやめる。絞り込んでいなければ false。
    @discardableResult
    func clearKeywordFilter() -> Bool {
        guard case .snippets = screen, showsKeywordsOnly else { return false }
        showsKeywordsOnly = false
        refresh()
        return true
    }

    // MARK: - 展開と編集

    /// 入力する値があればフォームを開き、なければそのまま貼り付けやコピーをする。
    private func use(_ snippet: Snippet, for purpose: SnippetInput.Purpose) {
        if snippet.placeholders.isEmpty {
            insert(render(snippet), for: purpose)
        } else {
            openInput(for: snippet, purpose: purpose)
        }
    }

    func openInput(for snippet: Snippet, purpose: SnippetInput.Purpose) {
        snippetValues = snippet.defaultValues
        focusedPlaceholder = snippet.placeholders.first
        push(.snippetInput(SnippetInput(snippet: snippet, purpose: purpose)))
    }

    private var currentInput: SnippetInput? {
        if case .snippetInput(let input) = screen { input } else { nil }
    }

    /// 前後の欄へ移る。
    func moveSnippetField(_ delta: Int) {
        guard let names = currentInput?.snippet.placeholders, !names.isEmpty else { return }
        let current = focusedPlaceholder.flatMap(names.firstIndex) ?? 0
        focusedPlaceholder = names[(current + delta + names.count) % names.count]
    }

    /// 次の欄へ進む。最後の欄なら確定する。
    func advanceSnippetInput() {
        if focusedPlaceholder == currentInput?.snippet.placeholders.last {
            confirmSnippetInput(allowsEmpty: false)
        } else {
            moveSnippetField(1)
        }
    }

    func confirmSnippetInput(allowsEmpty: Bool) {
        guard let currentInput else { return }
        if let missing = submitSnippetInput(currentInput, values: snippetValues, allowsEmpty: allowsEmpty) {
            focusedPlaceholder = missing
        }
    }

    /// いまの欄が選択式なら、その選択肢。
    var focusedChoices: [String]? { focusedPlaceholder.flatMap { currentInput?.snippet.choices[$0] } }

    /// 前後の選択肢に切り替える。選択式の欄でなければ false。
    func moveSnippetChoice(_ delta: Int) -> Bool {
        guard let focusedPlaceholder, let focusedChoices else { return false }
        let current = snippetValues[focusedPlaceholder].flatMap(focusedChoices.firstIndex) ?? 0
        snippetValues[focusedPlaceholder] = focusedChoices[(current + delta + focusedChoices.count) % focusedChoices.count]
        return true
    }

    /// text は、貼り付けられずにコピーだけするときの内容。省略すれば貼り付ける内容と同じ。
    private func insert(_ output: SnippetRenderer.Output, for purpose: SnippetInput.Purpose, copying text: String? = nil) {
        guard case .paste(let deleting) = purpose else { return copy(output.text) }
        hide()
        if !pasteSnippet(output, deleting) {
            copy(text ?? output.text)
            notify(Self.pasteUnavailable, false)
        }
    }

    /// 他のアプリでキーワードが入力されたとき、値の入力が必要ならフォームを開く。必要なければ false。
    func requestInput(for snippet: Snippet) -> Bool {
        guard !snippet.placeholders.isEmpty else { return false }
        present(.root)
        openInput(for: snippet, purpose: .paste(deleting: snippet.keyword?.count ?? 0))
        showWindow()
        return true
    }

    /// シェルでキーワードが入力されたときに呼ぶ。
    func requestInput(forKeyword keyword: String) -> Bool {
        guard config.snippetExpansion, let snippet = snippets.first(where: { $0.keyword == keyword }) else { return false }
        return requestInput(for: snippet)
    }

    /// 入力された値を入れて、貼り付けやコピーをする。空の値があれば、その名前を返す。
    /// allowsEmpty なら、空の値は `?名前` にして進める。貼り付けるときは、最初の 1 つを消してカーソルを置く。
    @discardableResult
    func submitSnippetInput(_ input: SnippetInput, values: [String: String], allowsEmpty: Bool = false) -> String? {
        var values = values.filter { !$0.value.isEmpty }
        let unfilled = allowsEmpty ? Set(input.snippet.placeholders.filter { values[$0] == nil }) : []
        for name in unfilled { values[name] = "?" + name }
        if let missing = input.snippet.placeholders.first(where: { values[$0] == nil }) {
            notify("「\(missing)」を入力してください", true)
            return missing
        }
        // カーソルを動かせないコピーでは、どこが空かわかるように名前を残す
        let copied = render(input.snippet, values: values)
        let pasted = render(input.snippet, values: values, unfilled: unfilled)
        pop()
        insert(input.purpose == .copy ? copied : pasted, for: input.purpose, copying: copied.text)
        return nil
    }

    func render(_ snippet: Snippet, values: [String: String] = [:], unfilled: Set<String> = []) -> SnippetRenderer.Output {
        // 必要なときだけクリップボードを読む（macOS が確認を出すことがあるため）
        let current = snippet.text.contains("{clipboard") ? NSPasteboard.general.string(forType: .string) : nil
        return SnippetRenderer(clipboard: current ?? "").render(snippet.text, values: values, unfilled: unfilled)
    }

    func editSnippet(_ snippet: Snippet?) {
        var draft = SnippetDraft(
            snippet: snippet ?? Snippet(name: "", text: "", tags: snippetTag.map { [$0] } ?? []), isNew: snippet == nil)
        // 編集中にファイルが読み直されても、元のファイルに保存する
        if let snippet { draft.file = file(of: snippet) }
        push(.snippetForm(draft))
    }

    func saveSnippet(_ draft: SnippetDraft) {
        var snippet = draft.snippet
        snippet.name = snippet.name.trimmingCharacters(in: .whitespaces)
        let keyword = snippet.keyword?.trimmingCharacters(in: .whitespaces) ?? ""
        snippet.keyword = keyword.isEmpty ? nil : keyword
        snippet.tags = Snippet.tags(from: draft.tagText)
        guard !snippet.name.isEmpty, !snippet.text.isEmpty else {
            notify("名前と本文を入力してください", true)
            return
        }
        let file = draft.file ?? file(of: snippet)
        // 名前はファイルごとに区別する。キーワードはどのファイルのものか選べないので、全体で重ならないようにする
        let siblings = snippetSources.first { $0.file == file }?.snippets ?? []
        if siblings.contains(where: { $0.id != snippet.id && $0.name == snippet.name }) {
            notify("「\(snippet.name)」という名前のスニペットがすでにあります", true)
            return
        }
        if let other = snippets.first(where: { $0.id != snippet.id && $0.keyword != nil && $0.keyword == snippet.keyword }) {
            notify("キーワードは「\(other.name)」で使われています", true)
            return
        }
        let saved = updateSnippets(in: file) { snippets in
            if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
                snippets[index] = snippet
            } else {
                snippets.append(snippet)
            }
        }
        if saved { pop() }
    }

    /// スニペットが書かれているファイル。見つからなければ最初のファイル。
    private func file(of snippet: Snippet?) -> URL {
        snippetSources.first { source in source.snippets.contains { $0.id == snippet?.id } }?.file
            ?? snippetSources.first?.file ?? paths.snippetsFile
    }

    /// 設定フォルダーの中なら名前だけ、それ以外はパスで表す。
    func snippetFileTitle(_ file: URL) -> String {
        file.deletingLastPathComponent().path == paths.config.standardizedFileURL.path
            ? file.lastPathComponent : (file.path as NSString).abbreviatingWithTildeInPath
    }

    /// 設定に書かれたファイルをすべて読み直す。読み込めないものがあっても、残りは使えるようにする。
    func reloadSnippets() -> Bool {
        var problems: [String] = []
        snippetSources = config.snippetFileURLs(in: paths).map { file in
            let previous = snippetSources.first { $0.file == file }?.snippets ?? []
            // 既定のファイルは、最初のスニペットを保存するまで存在しない
            if file.path != paths.snippetsFile.standardizedFileURL.path, !FileManager.default.fileExists(atPath: file.path) {
                problems.append("\(file.lastPathComponent) が見つかりません")
            }
            do {
                return (file, try SnippetFile.read(from: file).inheritingIDs(from: previous))
            } catch {
                problems.append("\(file.lastPathComponent) を読み込めません: \(Self.describe(error))")
                return (file, previous)
            }
        }
        guard let first = problems.first else { return true }
        notify(problems.count == 1 ? first : "\(first)（ほか \(problems.count - 1) 件）", true)
        return false
    }

    /// ファイルを直接編集した内容を失わないよう、読み直してから変更する。壊れていれば書き込まない。
    @discardableResult
    private func updateSnippets(in file: URL, _ change: (inout [Snippet]) -> Void) -> Bool {
        guard let index = snippetSources.firstIndex(where: { $0.file == file }) else { return false }
        do {
            snippetSources[index].snippets = try SnippetFile.update(file, current: snippetSources[index].snippets, change)
            loadedContents[file] = try? Data(contentsOf: file)
        } catch {
            notify("\(file.lastPathComponent) を更新できません: \(Self.describe(error))", true)
            return false
        }
        writeShellKeywords()
        refresh()
        return true
    }

    /// シェルはこのファイルを Enter のたびに読むので、Railgun が動いていなくても展開できる。
    func writeShellKeywords() {
        let data = Data(ShellKeywords.text(for: config.snippetExpansion ? snippets : []).utf8)
        let file = paths.shellKeywordsFile
        guard (try? Data(contentsOf: file)) != data else { return }
        do {
            try FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            notify("シェル用のキーワードを書き出せません: \(Self.describe(error))", true)
        }
    }
}
