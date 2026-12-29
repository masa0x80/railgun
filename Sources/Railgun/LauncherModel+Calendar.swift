import RailgunCore
import SwiftUI

/// 予定の表示・登録・編集・削除
extension LauncherModel {
    func calendarItems() -> [Item] {
        switch calendarAccess() {
        case .notDetermined:
            return [Item(
                id: "calendar-permission", title: "カレンダーへのアクセスを許可",
                icon: .symbol("calendar.badge.exclamationmark", .iconBlue),
                actions: [ItemAction("許可する") { [self] in
                    Task {
                        let granted = await requestCalendarAccess()
                        if !granted { notify("カレンダーへのアクセスが許可されていません", true) }
                        refresh()
                    }
                }])]
        case .denied:
            return [Item(
                id: "calendar-permission", title: "カレンダーへのアクセスが許可されていません",
                subtitle: "システム設定で許可してください", icon: .symbol("exclamationmark.triangle", .iconAmber),
                actions: [ItemAction("システム設定を開く") { [self] in
                    open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }])]
        case .granted:
            let now = Date()
            return calendarEvents()
                .filter { query.isEmpty || matches(query, [$0.title]) || matchesText(query, $0.attendees.joined(separator: " ")) }
                .map { eventItem($0, section: Self.dayTitle(max($0.start, Calendar.current.startOfDay(for: now))), now: now) }
                + [Item(
                    id: "new-event", title: query.isEmpty ? "予定を作成" : "「\(query)」を登録",
                    icon: .symbol("calendar.badge.plus", .iconBlue), section: "新規", opensScreen: true,
                    actions: [ItemAction("作成") { [self] in createEvent(from: query) }])]
        }
    }

    // MARK: 予定の登録と編集

    /// 文章に日時が含まれていれば、それを入れた状態でフォームを開く。
    func createEvent(from text: String = "") {
        guard calendarAccess() == .granted else { return push(.calendar) }
        let nextHour = Calendar.current.nextDate(
            after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
        var draft = EventDraft(start: nextHour, end: nextHour.addingTimeInterval(3600))
        draft.title = text.trimmingCharacters(in: .whitespaces)
        draft.calendarID = (calendars().first(where: \.isDefault) ?? calendars().first)?.id ?? ""
        push(.eventForm(Self.readingDate(draft)))
    }

    /// タイトルに書かれた日時を、開始と終了に移す。
    static func readingDate(_ draft: EventDraft) -> EventDraft {
        guard let parsed = DateText.parse(draft.title) else { return draft }
        var draft = draft
        draft.title = parsed.title
        draft.isAllDay = !parsed.hasTime
        draft.start = parsed.start
        draft.end = parsed.end ?? parsed.start.addingTimeInterval(parsed.hasTime ? 3600 : 0)
        return draft
    }

    private func editEvent(_ event: CalendarEvent) {
        push(.eventForm(EventDraft(
            original: event, title: event.title, isAllDay: event.isAllDay, start: event.start, end: event.end,
            calendarID: event.calendarID, location: event.location ?? "", url: event.url?.absoluteString ?? "",
            notes: event.notes ?? "")))
    }

    private func confirmDeletion(of event: CalendarEvent, includingFuture: Bool) {
        let day = Self.dayTitle(event.start)
        let target = includingFuture ? "\(day) 以降の「\(event.title)」をすべて" : "\(day) の「\(event.title)」を"
        // 完全には戻せないものは、消す前に知らせる
        var notices: [String] = []
        if event.isRecurring, !includingFuture { notices.append("⌘Z で戻すと、繰り返しとは別の予定になります") }
        if !event.attendees.isEmpty { notices.append("参加者に通知されることがあり、⌘Z で戻しても参加者は戻りません") }
        push(.confirmation(.init(
            message: "\(target)削除しますか？" + notices.joined(separator: "。"), confirmTitle: "削除"
        ) { [self] in
            do {
                let undo = try deleteEvent(event, includingFuture)
                eventUndos.append(ChangeUndo(message: "「\(event.title)」を元に戻しました", perform: undo))
                refresh()
                notify("予定を削除しました（⌘Z で戻せます）", false)
            } catch {
                notify("予定を削除できません: \(error.localizedDescription)", true)
            }
        }))
    }

    func submitEvent(_ draft: EventDraft) {
        var draft = draft
        draft.title = draft.title.trimmingCharacters(in: .whitespaces)
        draft.url = draft.url.trimmingCharacters(in: .whitespaces)
        guard !draft.title.isEmpty else { return notify("タイトルを入力してください", true) }
        guard draft.url.isEmpty || URL(string: draft.url)?.scheme != nil else { return notify("URL の形式が正しくありません", true) }
        if draft.isAllDay {
            let calendar = Calendar.current
            draft.start = calendar.startOfDay(for: draft.start)
            // 終日の予定は、最後の日の終わりまでとする
            let lastDay = calendar.startOfDay(for: draft.end)
            guard lastDay >= draft.start else { return notify("終了日は開始日以降にしてください", true) }
            draft.end = (calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay).addingTimeInterval(-1)
        } else {
            guard draft.end > draft.start else { return notify("終了は開始より後にしてください", true) }
        }
        do {
            try saveEvent(draft)
        } catch {
            return notify("予定を保存できません: \(error.localizedDescription)", true)
        }
        pop()
        // 一覧は 7 日分なので、先の予定でも登録できたとわかるよう日時を出す
        let day = Self.dayTitle(draft.start)
        let time = draft.isAllDay ? "" : " " + draft.start.formatted(date: .omitted, time: .shortened)
        notify("\(day)\(time) の予定を\(draft.original == nil ? "登録" : "変更")しました", false)
    }

    /// 最初に選ぶ予定。進行中（重なっていれば後から始まったもの）、次に始まるもの、終日の順に優先する。
    func currentEventIndex() -> Int {
        let now = Date()
        let shown = Set(items.map(\.id))
        let remaining = calendarEvents().filter { $0.end > now && shown.contains(Self.itemID($0)) }
        let timed = remaining.filter { !$0.isAllDay }
        let event = timed.filter { $0.start <= now }.max { $0.start < $1.start }
            ?? timed.min { $0.start < $1.start }
            ?? remaining.first
        return event.flatMap { event in items.firstIndex { $0.id == Self.itemID(event) } } ?? 0
    }

    private static func itemID(_ event: CalendarEvent) -> String { "event:" + event.id }

    static func dayTitle(_ date: Date) -> String {
        let day = date.formatted(.dateTime.month().day().weekday())
        if Calendar.current.isDateInToday(date) { return "今日 \(day)" }
        if Calendar.current.isDateInTomorrow(date) { return "明日 \(day)" }
        return day
    }

    func eventItem(_ event: CalendarEvent, section: String, now: Date) -> Item {
        let time = event.isAllDay
            ? "終日"
            : "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
        let isPast = event.end <= now
        var status = isPast ? "終了" : ""
        if !event.isAllDay {
            let minutes = max(1, Int((event.start.timeIntervalSince(now) / 60).rounded()))
            if event.start <= now, event.end > now {
                status = "進行中"
            } else if event.start > now, minutes <= 60 {
                status = "\(minutes) 分後"
            }
        }

        var metadata = [
            ("日時", event.isAllDay
                ? event.start.formatted(date: .long, time: .omitted) + "（終日）"
                : (event.start..<event.end).formatted(date: .long, time: .shortened)),
            ("カレンダー", event.calendarName),
        ]
        if let meeting = event.meeting { metadata.append(("会議", "\(meeting.service.rawValue)\n\(meeting.url.absoluteString)")) }
        if let location = event.location, !location.isEmpty { metadata.append(("場所", location)) }
        if let organizer = event.organizer { metadata.append(("主催者", organizer)) }
        if !event.attendees.isEmpty { metadata.append(("参加者", event.attendees.joined(separator: "\n"))) }

        var actions: [ItemAction] = []
        if let meeting = event.meeting {
            actions.append(ItemAction("\(meeting.service.rawValue) に参加") { [self] in
                hide()
                CalendarService.join(meeting)
            })
        }
        actions.append(ItemAction("カレンダーで開く") { [self] in
            open(event.calendarAppURL ?? URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        })
        if event.isEditable {
            actions.append(ItemAction("予定を編集", key: "e") { [self] in editEvent(event) })
        }
        actions.append(ItemAction("予定を作成", key: "n") { [self] in createEvent() })
        if let meeting = event.meeting {
            actions.append(ItemAction("会議のリンクをコピー", key: "l") { [self] in copy(meeting.url.absoluteString) })
        }
        if event.isEditable {
            actions.append(ItemAction(event.isRecurring ? "この予定だけを削除" : "予定を削除", key: "d", isDestructive: true) { [self] in
                confirmDeletion(of: event, includingFuture: false)
            })
            if event.canDeleteFuture {
                actions.append(ItemAction("これ以降の予定をすべて削除", isDestructive: true) { [self] in
                    confirmDeletion(of: event, includingFuture: true)
                })
            }
        }
        return Item(
            id: Self.itemID(event), title: event.title,
            subtitle: time, accessory: [status, event.meeting?.service.rawValue ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
            icon: .symbol(event.meeting == nil ? "calendar" : "video", event.meeting == nil ? .iconBlue : .iconGreen),
            section: section, isDimmed: isPast,
            detail: ItemDetail(text: Self.plainText(event.notes ?? ""), metadata: metadata),
            actions: actions)
    }

    /// Google カレンダー由来のメモに含まれる HTML タグを取り除く。
    static func plainText(_ notes: String) -> String {
        guard notes.contains(/<(br|p|a|div|span|b|ul|li|html)[\s>\/]/.ignoresCase()) else { return notes }
        return notes
            .replacing(/<(br|\/p|\/div|\/li)\s*\/?>/.ignoresCase(), with: "\n")
            .replacing(/<[^>]+>/, with: "")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
