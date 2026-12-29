import SwiftUI

private let dateHint = "タイトルに「明日10時に歯医者」と書いて ⏎ を押すと、日時を読み取ります"

/// 左にラベル、右に入力欄を置く 1 行。
private struct FormRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            HStack(spacing: 12) { content }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct NotesEditor: View {
    @Binding var text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        TextEditor(text: $text)
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(.background.opacity(0.6), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.12)) }
            .accessibilityLabel("メモ")
    }
}

/// カレンダーを開く形の DatePicker は別ウインドウになり、ランチャーが閉じてしまうので使わない。
private struct DateField: View {
    let label: String
    @Binding var date: Date
    let hasTime: Bool

    var body: some View {
        DatePicker(label, selection: $date, displayedComponents: hasTime ? [.date, .hourAndMinute] : .date)
            .datePickerStyle(.stepperField)
            .labelsHidden()
            .fixedSize()
    }
}

private struct ChoicePicker: View {
    let label: String
    let choices: [CalendarChoice]
    @Binding var selection: String

    var body: some View {
        Picker(label, selection: $selection) {
            ForEach(choices) { Text($0.title).tag($0.id) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

struct EventFormView: View {
    let model: LauncherModel
    @State var draft: EventDraft
    @FocusState private var isTitleFocused: Bool

    /// 開始を動かしたら、長さを保って終了も動かす。
    private var start: Binding<Date> {
        Binding(get: { draft.start }, set: { newValue in
            draft.end += newValue.timeIntervalSince(draft.start)
            draft.start = newValue
        })
    }

    private var hint: String {
        guard let original = draft.original else { return dateHint }
        return original.attendees.isEmpty ? "" : "保存すると、参加者に変更が通知されることがあります"
    }

    var body: some View {
        VStack(spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 12) {
                FormRow(label: "タイトル") {
                    TextField("タイトル", text: $draft.title)
                        .focused($isTitleFocused)
                        .onSubmit { if draft.original == nil { draft = LauncherModel.readingDate(draft) } }
                }
                FormRow(label: "日時") {
                    DateField(label: "開始", date: start, hasTime: !draft.isAllDay)
                    Text("〜").foregroundStyle(.secondary)
                    DateField(label: "終了", date: $draft.end, hasTime: !draft.isAllDay)
                    Toggle("終日", isOn: $draft.isAllDay)
                }
                FormRow(label: "カレンダー") {
                    ChoicePicker(label: "カレンダー", choices: model.calendars(), selection: $draft.calendarID)
                }
                if draft.original?.isRecurring == true {
                    FormRow(label: "変更の対象") {
                        Picker("変更の対象", selection: $draft.appliesToFuture) {
                            Text("この予定のみ").tag(false)
                            Text("これ以降すべて").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                FormRow(label: "場所") { TextField("任意", text: $draft.location).accessibilityLabel("場所") }
                FormRow(label: "URL") { TextField("任意（会議のリンクなど）", text: $draft.url).accessibilityLabel("URL") }
                FormRow(label: "メモ") { NotesEditor(text: $draft.notes) }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .padding(18)
            FormFooter(hint: hint) { model.submitEvent(draft) }
        }
        .onAppear { isTitleFocused = true }
    }
}
