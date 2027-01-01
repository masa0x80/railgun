import AppKit
import RailgunCore
import SwiftUI

/// 外側ほど大きくし、内側の角と平行に見えるようにする。
private enum Radius {
    static let window: CGFloat = 22
    static let popover: CGFloat = 16
    static let row: CGFloat = 11
}

struct LauncherView: View {
    @Bindable var model: LauncherModel

    var body: some View {
        VStack(spacing: 0) {
            switch model.screen {
            case .scriptOutput(let script):
                FormHeader(title: script.title, back: model.pop)
                Divider()
                ScriptOutputView(model: model)
            case .snippetForm(let draft):
                FormHeader(title: draft.isNew ? "スニペットを作成" : "スニペットを編集", back: model.pop)
                Divider()
                SnippetFormView(model: model, draft: draft)
            case .snippetInput(let input):
                FormHeader(title: input.snippet.name, back: model.escape)
                Divider()
                SnippetInputView(model: model, input: input).id(input.id)
            case .shortcutForm(let draft):
                FormHeader(title: draft.title, back: model.pop)
                Divider()
                ShortcutFormView(model: model, draft: draft)
            case .eventForm(let draft):
                FormHeader(title: draft.original == nil ? "予定を作成" : "予定を編集", back: model.pop)
                Divider()
                EventFormView(model: model, draft: draft)
            case .reminderForm(let draft):
                FormHeader(title: draft.original == nil ? "リマインダーを作成" : "リマインダーを編集", back: model.pop)
                Divider()
                ReminderFormView(model: model, draft: draft)
            default:
                SearchField(model: model)
                Divider()
                ItemListView(model: model)
                Divider()
                Footer(model: model)
            }
        }
        .frame(width: LauncherPanel.size.width, height: LauncherPanel.size.height)
        .overlay(alignment: .bottomTrailing) {
            if model.isShowingActions, let item = model.selectedItem {
                ActionsView(model: model, item: item)
            }
        }
        // 文字の入力欄とボタン以外なら、どこをつかんでも動かせる
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .modifier(GlassBackground(shape: RoundedRectangle(cornerRadius: Radius.window, style: .continuous)))
    }
}

private struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .frame(width: 26, height: 26)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("戻る")
    }
}

/// 検索欄の左に出す、絞り込みの条件。押すと外れる。
private struct FilterChip: View {
    let title: String
    let label: String
    let clear: () -> Void

    var body: some View {
        Button(action: clear) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 14))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Color.iconViolet.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 240)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("\(label)の絞り込みをやめる")
    }
}

private struct SearchField: View {
    @Bindable var model: LauncherModel
    @FocusState private var focus: LauncherModel.Field?

    private var prompt: String {
        switch model.screen {
        case .clipboard: "クリップボードの履歴を検索…"
        case .snippets: "スニペットを検索…"
        case .snippetTags: "タグを検索…"
        case .tabs(.browser): "ブラウザーのタブを検索…"
        case .tabs(.rex): "Rex のタブを検索…"
        case .calendar: "予定を検索…"
        case .reminders: "リマインダーを検索…"
        case .dictionary: "調べたい言葉を入力…"
        case .scriptFolders: "フォルダーを検索…"
        case .confirmation: "確認"
        default: "アプリやコマンドを検索、または計算式を入力…"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if model.stack.count > 1 { BackButton(action: model.pop) }
            if case .snippets = model.screen {
                if let tag = model.snippetTag {
                    FilterChip(title: "#" + tag, label: "タグ \(tag) ") { model.clearSnippetTag() }
                }
                if model.showsKeywordsOnly {
                    FilterChip(title: "キーワード付き", label: "キーワード付き") { model.clearKeywordFilter() }
                }
            }
            TextField(prompt, text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 20))
                .autocorrectionDisabled()
                .focused($focus, equals: .query)
            if let arguments = model.selectedItem?.arguments {
                ForEach(Array(arguments.enumerated()), id: \.offset) { index, argument in
                    ArgumentField(model: model, index: index, argument: argument, focus: $focus)
                }
                .id(model.selectedItem?.id)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
        .onAppear { applyFocus() }
        .onChange(of: model.focusToken) { applyFocus() }
        .onChange(of: model.focusedField) { applyFocus() }
        .onChange(of: focus) { if let focus { model.focusedField = focus } }
    }

    private func applyFocus() {
        if case .argument(let index) = model.focusedField,
           let arguments = model.selectedItem?.arguments, arguments.indices.contains(index),
           arguments[index].type == .dropdown {
            // 選択肢は文字を受け取らないので、キーは LauncherPanel が直接処理する
            focus = nil
        } else {
            focus = model.focusedField
        }
    }
}

/// 検索欄の右に並ぶ、スクリプトの引数の入力欄。
private struct ArgumentField: View {
    let model: LauncherModel
    let index: Int
    let argument: ScriptCommand.Argument
    let focus: FocusState<LauncherModel.Field?>.Binding

    private var isFocused: Bool { model.focusedField == .argument(index) }

    private var value: Binding<String> {
        Binding(get: { model.argumentValue(at: index) }, set: { model.setArgumentValue($0, at: index) })
    }

    var body: some View {
        Group {
            switch argument.type {
            case .text:
                TextField(argument.placeholder, text: value).focused(focus, equals: .argument(index))
            case .password:
                SecureField(argument.placeholder, text: value).focused(focus, equals: .argument(index))
            case .dropdown:
                Menu {
                    if argument.isOptional { Button("指定しない") { value.wrappedValue = "" } }
                    ForEach(argument.choices, id: \.value) { choice in
                        Button(choice.title) { value.wrappedValue = choice.value }
                    }
                } label: {
                    let title = argument.choices.first { $0.value == value.wrappedValue }?.title
                    Text(title ?? argument.placeholder)
                        .foregroundStyle(title == nil ? Color.secondary : Color.primary)
                }
                .menuStyle(.borderlessButton)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .padding(.horizontal, 10)
        .frame(width: 140, height: 32)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isFocused ? Color.accentColor : .primary.opacity(0.12), lineWidth: isFocused ? 2 : 1)
        }
        .help(argument.placeholder + (argument.isOptional ? "（任意）" : "（必須）"))
        .accessibilityLabel(argument.placeholder)
    }
}

// MARK: - 一覧

private struct ItemListView: View {
    let model: LauncherModel

    private var showsDetail: Bool {
        switch model.screen {
        case .clipboard, .snippets, .tabs, .calendar, .reminders, .dictionary: model.selectedItem?.detail != nil
        default: false
        }
    }

    var body: some View {
        if model.items.isEmpty {
            Text(model.emptyMessage)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                list
                if showsDetail, let item = model.selectedItem, let detail = item.detail {
                    Divider()
                    Group {
                        if let word = detail.word {
                            DictionaryView(model: model, word: word)
                        } else if let target = detail.tab {
                            TabPreviewView(model: model, tab: target.tab, app: target.app)
                        } else {
                            DetailView(model: model, title: item.title, detail: detail)
                        }
                    }
                    .id(item.id)
                    .frame(width: 520)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        if !item.section.isEmpty, index == 0 || model.items[index - 1].section != item.section {
                            Text(item.section)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, index == 0 ? 2 : 10)
                                .padding(.bottom, 2)
                        }
                        ItemRow(item: item, isSelected: index == model.selection, isCompact: showsDetail)
                            .onTapGesture(count: 2) {
                                model.selection = index
                                model.performAction(at: 0)
                            }
                            .simultaneousGesture(TapGesture().onEnded { model.select(index) })
                    }
                }
                .padding(8)
            }
            .onChange(of: model.selection) { scroll(proxy) }
            .onChange(of: model.query) { scroll(proxy) }
            // 画面を開いたときは、選択中の項目の前後も見えるように中央へ寄せる
            .onChange(of: [model.focusToken, model.stack.count]) { scroll(proxy, isOpening: true) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, isOpening: Bool = false) {
        guard let id = model.selectedItem?.id else { return }
        // 先頭では見出しも見えるように上端へ寄せる
        proxy.scrollTo(id, anchor: model.selection == 0 ? .bottom : isOpening ? .center : nil)
    }
}

private struct ItemRow: View {
    let item: Item
    let isSelected: Bool
    let isCompact: Bool

    var body: some View {
        HStack(spacing: 10) {
            ItemIconView(icon: item.icon)
            if isCompact {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else {
                Text(item.title).lineLimit(1).layoutPriority(1)
                Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1)
            }
            if let alias = item.alias { KeyCap(text: alias) }
            Spacer(minLength: 8)
            if let hotkey = item.hotkey { KeyCap(text: hotkey.symbol) }
            if let status = item.status { StatusLabel(status: status) }
            Text(item.accessory).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        .opacity(item.isDimmed ? 0.4 : 1)
        .padding(.horizontal, 10)
        .frame(height: 51)
        .background(.primary.opacity(isSelected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct StatusLabel: View {
    let status: ItemStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol)
            Text(status.label)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(status.color)
        .fixedSize()
    }
}

private struct ItemIconView: View {
    let icon: ItemIcon

    var body: some View {
        Group {
            switch icon {
            case .symbol(let name, let color):
                // 落ち着いた色の絵柄。地は、ダークモードではアプリのアイコンと同じ黒、ライトモードでは白にする
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                Image(systemName: name)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 34, height: 34)
                    .background(
                        LinearGradient(
                            colors: [.iconBackgroundTop, .iconBackgroundBottom], startPoint: .top, endPoint: .bottom),
                        in: shape)
                    .overlay { shape.strokeBorder(Color.iconBorder, lineWidth: 0.5) }
            case .file(let path):
                Image(nsImage: ImageCache.icon(path)).resizable().scaledToFit()
            case .emoji(let text):
                Text(text).font(.system(size: 27))
            case .image(let url):
                if let image = ImageCache.image(url) {
                    Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    Image(systemName: "photo")
                }
            }
        }
        .frame(width: 39, height: 39)
        .accessibilityHidden(true)
    }
}

private enum ImageCache {
    private static let icons = NSCache<NSString, NSImage>()
    private static let images: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 50
        return cache
    }()

    static func icon(_ path: String) -> NSImage {
        if let cached = icons.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(icon, forKey: path as NSString)
        return icon
    }

    static func image(_ url: URL) -> NSImage? {
        if let cached = images.object(forKey: url as NSURL) { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// ⌃⌘J と ⌃⌘K で少しずつ、⌃⌘D と ⌃⌘U で半ページずつスクロールできるようにする。
private struct PreviewScrolling: ViewModifier {
    private struct Metrics: Equatable {
        var offset: CGFloat = 0
        var limit: CGFloat = 0
        var height: CGFloat = 0
    }
    private static let step: CGFloat = 60

    let model: LauncherModel
    @State private var position = ScrollPosition()
    @State private var metrics = Metrics()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Metrics.self) {
                Metrics(
                    offset: $0.contentOffset.y, limit: max(0, $0.contentSize.height - $0.containerSize.height),
                    height: $0.containerSize.height)
            } action: { metrics = $1 }
            .onChange(of: model.previewScroll) { old, new in
                let distance = CGFloat(new.steps - old.steps) * Self.step
                    + CGFloat(new.halfPages - old.halfPages) * metrics.height / 2
                position.scrollTo(y: max(0, min(metrics.limit, metrics.offset + distance)))
            }
    }
}

private struct DetailView: View {
    let model: LauncherModel
    let title: String
    let detail: ItemDetail
    @State private var facts: [(label: String, value: String)] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let url = detail.imageURL, let image = ImageCache.image(url) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 360)
                } else if !detail.files.isEmpty {
                    FilePreview(files: detail.files)
                    Text(title).font(.title3.weight(.semibold))
                } else if !detail.isMonospaced {
                    Text(title).font(.title3.weight(.semibold))
                }
                if detail.isMonospaced { text }
                let metadata = facts + detail.metadata
                if !metadata.isEmpty {
                    Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 7) {
                        ForEach(metadata, id: \.label) { entry in
                            GridRow {
                                Text(entry.label).foregroundStyle(.secondary).gridColumnAlignment(.leading)
                                Text(entry.value).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .font(.callout)
                }
                if !detail.isMonospaced, !detail.text.isEmpty {
                    Divider()
                    text
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(PreviewScrolling(model: model))
        .onAppear {
            if let url = detail.imageURL {
                facts = FileFacts.describe(url, isStoredImage: true)
            } else if detail.files.count == 1 {
                facts = FileFacts.describe(detail.files[0], isStoredImage: false)
            }
        }
    }

    private var text: some View {
        Text(detail.text)
            .font(detail.isMonospaced ? .system(size: 12, design: .monospaced) : .callout)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// ターミナルの画面を、実際の配色で縮小して表示する。
private struct TerminalScreenView: View {
    let model: LauncherModel
    let screen: TerminalScreen
    /// この高さに収め、最後の行が見える位置から始める
    let height: CGFloat
    private static let width: CGFloat = 472

    var body: some View {
        // 横幅に合わせて縮める。小さすぎて読めなくなるときは、右側を切る
        let size = min(10, max(6, Self.width / (CGFloat(max(1, screen.columns)) * 0.61)))
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        ScrollView {
            Text(text)
                .font(Font(font))
                .foregroundStyle(Color(screen.foreground))
                .fixedSize()
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
        }
        .defaultScrollAnchor(.bottom)
        .modifier(PreviewScrolling(model: model))
        // 行が途中で切れないよう、行の高さの整数倍にする
        .frame(height: lineHeight * min((height / lineHeight).rounded(.down), CGFloat(max(1, screen.lines.count))))
        .padding(.vertical, 8)
            .background(Color(screen.background))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var text: AttributedString {
        var result = AttributedString()
        for (index, line) in screen.lines.enumerated() {
            if index > 0 { result += AttributedString("\n") }
            for run in line {
                var part = AttributedString(run.text)
                let foreground = Color(run.foreground ?? screen.foreground)
                part.foregroundColor = run.isDim ? foreground.opacity(0.6) : foreground
                if let background = run.background { part.backgroundColor = Color(background) }
                if run.isBold { part.inlinePresentationIntent = .stronglyEmphasized }
                if run.isItalic { part.inlinePresentationIntent = [part.inlinePresentationIntent ?? [], .emphasized] }
                result += part
            }
        }
        return result
    }
}

private extension Color {
    init(_ rgb: UInt32) {
        self.init(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// 選んでいるタブの中身。ターミナルは画面の最後の部分、ブラウザーはウインドウの画像を表示する。
private struct TabPreviewView: View {
    let model: LauncherModel
    let tab: OpenTab
    let app: TabApp
    @State private var preview: TabPreview?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(tab.title).font(.title3.weight(.semibold))
                if !tab.subtitle.isEmpty {
                    Text(tab.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                if let status = tab.status {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StatusLabel(status: LauncherModel.status(status))
                        Text(status.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Divider()
                if let preview {
                    if let note = preview.note { Text(note).font(.callout).foregroundStyle(.secondary) }
                    if let image = preview.image {
                        Image(decorative: image, scale: 2).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    ForEach(Array(preview.panes.enumerated()), id: \.offset) { _, pane in
                        if !pane.label.isEmpty { Text(pane.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                        TerminalScreenView(model: model, screen: pane.screen, height: 396 / CGFloat(preview.panes.count) - (preview.panes.count > 1 ? 52 : 26))
                    }
                } else {
                    Text(problem ?? "読み込んでいます…").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(PreviewScrolling(model: model))
        // ランチャーを開き直したときと、一覧を読み直して表示中かどうかが変わったときも、読み込み直す
        .task(id: "\(model.focusToken) \(tab.isActive == true)") {
            // 前に撮った画像があれば、読み込みを待たずに出しておく
            if preview == nil, let saved = await model.savedTabPreview(tab, app), !Task.isCancelled { preview = saved }
            do {
                // 続けて選択を動かしている間は読み込まない
                try await Task.sleep(for: .milliseconds(120))
                let loaded = try await model.previewTab(tab, app)
                if !Task.isCancelled { (preview, problem) = (loaded, nil) }
            } catch {
                if !Task.isCancelled { (preview, problem) = (nil, error.localizedDescription) }
            }
        }
    }
}

/// 辞書ごとに語釈を並べる。長い項目もあるので、見えている段落だけを組み立てる。
private struct DictionaryView: View {
    private enum Row {
        case dictionary(String)
        case paragraph(DictionaryMarkup.Paragraph)
    }

    let model: LauncherModel
    let word: DictionaryWord

    /// 遅延表示では入れ子の ForEach の ID が重なると段落が消えるため、1 列に並べる
    private var rows: [Row] {
        word.sections.flatMap { [.dictionary($0.dictionary)] + $0.paragraphs.map(Row.paragraph) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    switch row {
                    case .dictionary(let name):
                        if index > 0 { Divider().padding(.vertical, 8) }
                        Text(name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    case .paragraph(let paragraph):
                        Text(Self.styled(paragraph))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .padding(.leading, CGFloat(max(0, paragraph.indent - 1)) * 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(16)
        }
        .modifier(PreviewScrolling(model: model))
    }

    private static func styled(_ paragraph: DictionaryMarkup.Paragraph) -> AttributedString {
        paragraph.runs.reduce(into: AttributedString()) { result, run in
            var text = AttributedString(run.text)
            switch run.style {
            case .body: text.font = .system(size: 13)
            case .headword: text.font = .system(size: 18, weight: .semibold)
            case .label: text.font = .system(size: 13, weight: .semibold)
            case .example:
                text.font = .system(size: 13)
                text.foregroundColor = .secondary
            }
            result += text
        }
    }
}

// MARK: - 操作

private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct Footer: View {
    let model: LauncherModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Railgun").foregroundStyle(.secondary)
            Spacer()
            if case .snippets = model.screen {
                Button { _ = model.toggleSnippetTags() } label: {
                    Text("タグ")
                    KeyCap(text: "⌘T")
                }
                Button { _ = model.toggleKeywordFilter() } label: {
                    Text("キーワード")
                    KeyCap(text: "⌘K")
                }
                Divider().frame(height: 14)
            }
            if let action = model.selectedItem?.actions.first {
                Button(action: model.submit) {
                    Text(action.title)
                    KeyCap(text: "⏎")
                }
                Divider().frame(height: 14)
                Button(action: model.toggleActions) {
                    Text("操作")
                    KeyCap(text: "⌘O")
                }
            }
        }
        .buttonStyle(.plain)
        .font(.callout)
        .padding(.horizontal, 20)
        .frame(height: 42)
    }
}

private struct ActionsView: View {
    let model: LauncherModel
    let item: Item

    private func shortcut(_ index: Int, _ action: ItemAction) -> String? {
        switch index {
        case 0: "⏎"
        case 1: "⌘⏎"
        default: action.key.map { "⌘" + $0.uppercased() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(item.actions.enumerated()), id: \.offset) { index, action in
                Button { model.performAction(at: index) } label: {
                    HStack {
                        Text(action.title).foregroundStyle(action.isDestructive ? Color.red : Color.primary)
                        Spacer()
                        if let shortcut = shortcut(index, action) { KeyCap(text: shortcut) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        .primary.opacity(index == model.actionSelection ? 0.1 : 0),
                        in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(width: 300)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: Radius.popover, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.popover, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
        .shadow(radius: 12, y: 4)
        .padding(.trailing, 10)
        .padding(.bottom, 50)
    }
}

// MARK: - フォーム

private struct FormHeader: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            BackButton(action: back)
            Text(title).font(.title3.weight(.semibold)).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }
}

/// 一覧の Footer と同じ見た目で、保存などの操作を 1 つだけ置く。
struct FormFooter: View {
    var hint = ""
    var title = "保存"
    let save: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(action: save) {
                    Text(title)
                    KeyCap(text: "⌘⏎")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(title)
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .frame(height: 42)
        }
    }
}

private struct ScriptOutputView: View {
    let model: LauncherModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(model.scriptOutput)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack {
                if let result = model.scriptResult {
                    Label(
                        result.succeeded ? "完了" : "失敗（終了コード \(result.exitCode)）",
                        systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(result.succeeded ? Color.green : Color.red)
                } else {
                    ProgressView().controlSize(.small)
                    Text("実行中…（Esc で中止）").foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: model.copyScriptOutput) {
                    Text("出力をコピー")
                    KeyCap(text: "⌘C")
                }
                .buttonStyle(.plain)
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .frame(height: 38)
        }
    }
}

private struct ShortcutFormView: View {
    let model: LauncherModel
    @State var draft: LauncherModel.ShortcutDraft
    @FocusState private var isAliasFocused: Bool

    private var hotkeyLabel: String {
        if model.isRecordingHotkey { return "キーを押してください…（Esc で取り消し）" }
        return model.hotkeyDraft?.symbol ?? "クリックして記録"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                if draft.id != LauncherModel.ShortcutDraft.launcherID {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("エイリアス").foregroundStyle(.secondary)
                        TextField("例: cb", text: $draft.alias)
                            .textFieldStyle(.roundedBorder)
                            .focused($isAliasFocused)
                            .onSubmit { model.saveShortcut(draft) }
                        Text("検索欄に入力すると、この項目が先頭に出ます").font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("ホットキー").foregroundStyle(.secondary)
                    HStack {
                        Button {
                            model.isRecordingHotkey ? model.stopRecordingHotkey() : model.startRecordingHotkey()
                        } label: {
                            Text(hotkeyLabel).frame(width: 280)
                        }
                        if model.hotkeyDraft != nil, !model.isRecordingHotkey {
                            Button("消去", action: model.clearHotkey)
                        }
                    }
                    Text("どのアプリを使っているときでも効きます").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .controlSize(.large)
            .padding(20)
            FormFooter { model.saveShortcut(draft) }
        }
        .onAppear { isAliasFocused = true }
    }
}

private struct SnippetFormView: View {
    let model: LauncherModel
    @State var draft: LauncherModel.SnippetDraft
    @FocusState private var isNameFocused: Bool

    private var keyword: Binding<String> {
        Binding(get: { draft.snippet.keyword ?? "" }, set: { draft.snippet.keyword = $0 })
    }

    private var file: Binding<URL> {
        Binding(get: { draft.file ?? model.snippetSources[0].file }, set: { draft.file = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    TextField("名前", text: $draft.snippet.name).focused($isNameFocused)
                    TextField("キーワード（任意、⌃⏎ で展開）", text: keyword).frame(width: 260)
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                HStack(spacing: 12) {
                    TextField("タグ（任意、「,」区切り。例: git, 作業）", text: $draft.tagText)
                        .textFieldStyle(.roundedBorder)
                    if draft.isNew, model.snippetSources.count > 1 {
                        Picker("保存先", selection: file) {
                            ForEach(model.snippetSources.map(\.file), id: \.self) { file in
                                Text(model.snippetFileTitle(file)).tag(file)
                            }
                        }
                        .frame(width: 260)
                    }
                }
                .controlSize(.large)
                TextEditor(text: $draft.snippet.text)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
                    .accessibilityLabel("本文")
            }
            .padding(18)
            FormFooter(hint: "{?名前} {?名前=初期値} {?名前=A|B} は貼り付けるときに入力。{clipboard} {date} {time} {datetime} {day} {uuid} {cursor} も可。{ と } そのものは \\{ と \\}") {
                model.saveSnippet(draft)
            }
        }
        .onAppear { isNameFocused = true }
    }
}

/// `{?名前}` に入れる値を入力する画面。
private struct SnippetInputView: View {
    @Bindable var model: LauncherModel
    let input: LauncherModel.SnippetInput
    @FocusState private var focus: String?

    private var preview: AttributedString {
        Snippet.parts(of: input.snippet.text).reduce(into: AttributedString()) { result, part in
            var text = AttributedString(Snippet.unescaped(part.text))
            if let name = part.placeholder {
                let value = model.snippetValues[name] ?? ""
                text = AttributedString(value.isEmpty ? "?" + name : value)
                text.foregroundColor = .iconViolet
                text.font = .system(size: 13, weight: .semibold, design: .monospaced)
            }
            result += text
        }
    }

    /// 選択式の欄は文字を受け取らないので、キーは LauncherPanel が直接処理する。
    private func applyFocus() {
        focus = model.focusedChoices == nil ? model.focusedPlaceholder : nil
    }

    var body: some View {
        let choices = input.snippet.choices
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(preview)
                            .font(.system(size: 13, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                            .accessibilityLabel("貼り付ける内容")
                        ForEach(input.snippet.placeholders, id: \.self) { name in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(name).foregroundStyle(.secondary)
                                if let choices = choices[name] {
                                    ChoiceField(model: model, name: name, choices: choices)
                                } else {
                                    TextField("", text: Binding(
                                        get: { model.snippetValues[name] ?? "" }, set: { model.snippetValues[name] = $0 }))
                                        .textFieldStyle(.roundedBorder)
                                        .autocorrectionDisabled()
                                        .focused($focus, equals: name)
                                        .onSubmit(model.advanceSnippetInput)
                                        .accessibilityLabel(name)
                                }
                            }
                            .id(name)
                        }
                    }
                    .controlSize(.large)
                    .padding(20)
                }
                .onChange(of: model.focusedPlaceholder) {
                    applyFocus()
                    if let name = model.focusedPlaceholder { proxy.scrollTo(name) }
                }
            }
            FormFooter(
                hint: "⏎ で次の欄へ進み、最後の欄で確定します。⌘⏎ なら、空の欄があっても確定します",
                title: input.purpose == .copy ? "コピー" : "貼り付け") { model.confirmSnippetInput(allowsEmpty: true) }
        }
        .onAppear { applyFocus() }
        .onChange(of: model.focusToken) { applyFocus() }
        .onChange(of: focus) { if let focus { model.focusedPlaceholder = focus } }
    }
}

/// 値を選択肢から選ぶ欄。
private struct ChoiceField: View {
    let model: LauncherModel
    let name: String
    let choices: [String]

    private var isFocused: Bool { model.focusedPlaceholder == name }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(choices, id: \.self) { choice in
                            let isSelected = model.snippetValues[name] == choice
                            Button {
                                model.focusedPlaceholder = name
                                model.snippetValues[name] = choice
                            } label: {
                                Text(choice)
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .frame(height: 28)
                                    .background(isSelected ? Color.iconViolet.opacity(0.28) : .primary.opacity(0.07), in: shape)
                                    .overlay {
                                        if isSelected { shape.strokeBorder(Color.iconViolet, lineWidth: isFocused ? 2 : 0) }
                                    }
                                    .contentShape(shape)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: model.snippetValues[name]) { if let value = model.snippetValues[name] { proxy.scrollTo(value) } }
            }
            if isFocused { KeyCap(text: "↑↓") }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}
