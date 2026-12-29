import RailgunCore
import SwiftUI

/// リマインダーの表示・登録・編集・削除
extension LauncherModel {
    func reminderItems() -> [Item] {
        switch reminderAccess() {
        case .notDetermined:
            return [Item(
                id: "reminder-permission", title: "リマインダーへのアクセスを許可", icon: .symbol("checklist", .iconGreen),
                actions: [ItemAction("許可する") { [self] in
                    Task {
                        let granted = await requestReminderAccess()
                        if !granted { notify("リマインダーへのアクセスが許可されていません", true) }
                        refresh()
                    }
                }])]
        case .denied:
            return [Item(
                id: "reminder-permission", title: "リマインダーへのアクセスが許可されていません",
                subtitle: "システム設定で許可してください", icon: .symbol("exclamationmark.triangle", .iconAmber),
                actions: [ItemAction("システム設定を開く") { [self] in
                    open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                }])]
        case .granted:
            let now = Date()
            // 期限の早い順。期限のないものは後ろ、完了したものは最後に置く
            func order(_ reminder: Reminder) -> (Int, Date) { (reminder.isCompleted ? 1 : 0, reminder.due ?? .distantFuture) }
            return reminders()
                .filter { query.isEmpty || matches(query, [$0.title, $0.listName]) || matchesText(query, $0.notes) }
                .sorted {
                    order($0) != order($1) ? order($0) < order($1) : $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
                .map { reminderItem($0, now: now) }
                + [Item(
                    id: "new-reminder", title: query.isEmpty ? "リマインダーを作成" : "「\(query)」を登録",
                    icon: .symbol("plus", .iconGreen), section: "新規", opensScreen: true,
                    actions: [ItemAction("作成") { [self] in createReminder(from: query) }])]
        }
    }

    /// 文章に日時が含まれていれば、それを期限にした状態でフォームを開く。
    func createReminder(from text: String = "") {
        guard reminderAccess() == .granted else { return push(.reminders) }
        let nextHour = Calendar.current.nextDate(
            after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
        var draft = ReminderDraft(due: nextHour)
        draft.title = text.trimmingCharacters(in: .whitespaces)
        draft.listID = (reminderLists().first(where: \.isDefault) ?? reminderLists().first)?.id ?? ""
        push(.reminderForm(Self.readingDate(draft)))
    }

    /// タイトルに書かれた日時を、期限に移す。
    static func readingDate(_ draft: ReminderDraft) -> ReminderDraft {
        guard let parsed = DateText.parse(draft.title) else { return draft }
        var draft = draft
        draft.title = parsed.title
        draft.hasDue = true
        draft.hasTime = parsed.hasTime
        draft.due = parsed.start
        return draft
    }

    private func editReminder(_ reminder: Reminder) {
        push(.reminderForm(ReminderDraft(
            original: reminder, title: reminder.title, hasDue: reminder.due != nil, hasTime: reminder.hasTime,
            due: reminder.due ?? Date(), listID: reminder.listID, priority: reminder.priority, notes: reminder.notes)))
    }

    private func setCompleted(_ reminder: Reminder, _ isCompleted: Bool) {
        reminderUndos.removeAll { $0.completedID == reminder.id }
        do {
            try setReminderCompleted(reminder.id, isCompleted)
            if isCompleted {
                reminderUndos.append(ChangeUndo(
                    completedID: reminder.id, message: "「\(reminder.title)」を未完了に戻しました"
                ) { [self] in try setReminderCompleted(reminder.id, false) })
            }
            notify(isCompleted ? "完了にしました（⌘Z で戻せます）" : "「\(reminder.title)」を未完了に戻しました", false)
        } catch {
            notify("リマインダーを更新できません: \(error.localizedDescription)", true)
        }
    }

    /// 繰り返しの、この回だけを削除する。
    private func confirmSkip(_ reminder: Reminder, to next: Date) {
        let next = next.formatted(.dateTime.month().day().weekday())
        push(.confirmation(.init(
            message: "「\(reminder.title)」のこの回だけを削除しますか？次は \(next) です", confirmTitle: "この回だけを削除"
        ) { [self] in
            do {
                let undo = try skipReminder(reminder.id)
                reminderUndos.append(ChangeUndo(message: "「\(reminder.title)」を元の回に戻しました", perform: undo))
                notify("この回だけを削除しました（⌘Z で戻せます）", false)
            } catch {
                notify("リマインダーを削除できません: \(error.localizedDescription)", true)
            }
        }))
    }

    private func confirmDeletion(of reminder: Reminder) {
        let target = reminder.isRecurring ? "の繰り返しをすべて" : "を"
        push(.confirmation(.init(
            message: "「\(reminder.title)」\(target)削除しますか？⌘Z で戻せますが、タグ・サブタスク・画像は戻りません",
            confirmTitle: reminder.isRecurring ? "繰り返しをすべて削除" : "削除"
        ) { [self] in
            do {
                let undo = try deleteReminder(reminder.id)
                reminderUndos.append(ChangeUndo(message: "「\(reminder.title)」を元に戻しました", perform: undo))
                notify("リマインダーを削除しました（⌘Z で戻せます）", false)
            } catch {
                notify("リマインダーを削除できません: \(error.localizedDescription)", true)
            }
        }))
    }

    func submitReminder(_ draft: ReminderDraft) {
        var draft = draft
        draft.title = draft.title.trimmingCharacters(in: .whitespaces)
        guard !draft.title.isEmpty else { return notify("タイトルを入力してください", true) }
        guard draft.hasDue || draft.original?.isRecurring != true else {
            return notify("繰り返しのリマインダーには期限が必要です", true)
        }
        do {
            try saveReminder(draft)
        } catch {
            return notify("リマインダーを保存できません: \(error.localizedDescription)", true)
        }
        pop()
        notify(draft.original == nil ? "リマインダーを登録しました" : "リマインダーを変更しました", false)
    }

    private func reminderItem(_ reminder: Reminder, now: Date) -> Item {
        let isOverdue = reminder.isOverdue(now: now)
        let section = if reminder.isCompleted { "今日完了" }
            else if isOverdue { "期限切れ" }
            else if let due = reminder.due { Self.dayTitle(due) }
            else { "期限なし" }
        let time = reminder.hasTime ? reminder.due?.formatted(date: .omitted, time: .shortened) ?? "" : ""
        // 日付は見出しに出るので、見出しだけではわからないときに付ける
        let day = isOverdue || reminder.isCompleted ? reminder.due?.formatted(.dateTime.month().day()) ?? "" : ""
        let priority = switch reminder.priority {
        case 1...4: "高"
        case 5: "中"
        case 6...9: "低"
        default: ""
        }

        var metadata: [(String, String)] = []
        if let due = reminder.due {
            metadata.append(("期限", due.formatted(date: .long, time: reminder.hasTime ? .shortened : .omitted)))
        }
        metadata.append(("リスト", reminder.listName))
        if !priority.isEmpty { metadata.append(("優先順位", priority)) }
        if reminder.isRecurring { metadata.append(("繰り返し", "あり")) }
        if let url = reminder.url { metadata.append(("URL", url.absoluteString)) }

        var actions = [
            ItemAction(reminder.isCompleted ? "未完了に戻す" : "完了にする") { [self] in
                setCompleted(reminder, !reminder.isCompleted)
            },
            ItemAction("リマインダーで開く") { [self] in
                open(URL(string: "x-apple-reminderkit://REMCDReminder/\(reminder.id)")
                    ?? URL(fileURLWithPath: "/System/Applications/Reminders.app"))
            },
        ]
        if let url = reminder.url { actions.append(ItemAction("リンクを開く", key: "l") { [self] in open(url) }) }
        if reminder.isEditable {
            actions.append(ItemAction("リマインダーを編集", key: "e") { [self] in editReminder(reminder) })
        }
        actions.append(ItemAction("リマインダーを作成", key: "n") { [self] in createReminder() })
        actions.append(ItemAction("タイトルをコピー") { [self] in copy(reminder.title) })
        if reminder.isEditable {
            // 繰り返しは、⌘D で全体を消してしまわないようにする
            if let next = reminder.nextDue, !reminder.isCompleted {
                actions.append(ItemAction("この回だけを削除", key: "d", isDestructive: true) { [self] in confirmSkip(reminder, to: next) })
            }
            actions.append(ItemAction(
                reminder.isRecurring ? "繰り返しをすべて削除" : "リマインダーを削除",
                key: reminder.isRecurring ? nil : "d", isDestructive: true
            ) { [self] in confirmDeletion(of: reminder) })
        }
        return Item(
            id: "reminder:" + reminder.id, title: reminder.title,
            subtitle: [day, time].filter { !$0.isEmpty }.joined(separator: " "),
            accessory: [priority.isEmpty ? "" : "優先度 " + priority, reminder.listName].filter { !$0.isEmpty }.joined(separator: " · "),
            icon: .symbol(reminder.isCompleted ? "checkmark.circle" : "circle", isOverdue ? .iconRed : .iconGreen),
            section: section, isDimmed: reminder.isCompleted,
            detail: ItemDetail(text: reminder.notes, metadata: metadata),
            actions: actions)
    }
}
