import EventKit
import Foundation
import RailgunCore

/// 画面に出すリマインダー。EventKit から切り離してテストできるようにする。
struct Reminder: Identifiable, Sendable {
    var id: String
    var title: String
    var due: Date?
    /// 期限に時刻まで指定されているか
    var hasTime = false
    var isCompleted = false
    var listName = ""
    /// 1（高）〜 9（低）。0 は指定なし
    var priority = 0
    var isRecurring = false
    /// 繰り返しの、次の回の期限。求められないときや、次の回がないときは nil
    var nextDue: Date?
    var url: URL?
    var notes = ""
    var listID = ""
    var isEditable = false

    /// 日付だけの期限は、その日が終わるまで期限切れにしない。
    func isOverdue(now: Date) -> Bool {
        guard let due, !isCompleted else { return false }
        return due < (hasTime ? now : Calendar.current.startOfDay(for: now))
    }
}

/// 登録・編集中のリマインダー。
struct ReminderDraft {
    /// 編集するリマインダー。新しく作るときは nil
    var original: Reminder?
    var title = ""
    var hasDue = false
    var hasTime = false
    var due: Date
    var listID = ""
    var priority = 0
    var notes = ""
}

final class ReminderService {
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private(set) var reminders: [Reminder] = []
    var onChange: () -> Void = {}

    var access: CalendarService.Access {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func requestAccess() async -> Bool {
        let granted = (try? await store.requestFullAccessToReminders()) ?? false
        if granted { await load() }
        return granted
    }

    /// 読み込みは非同期なので、終わったら onChange で知らせる。
    func reload() {
        Task {
            await load()
            onChange()
        }
    }

    /// 未完了のものと、間違えたときに戻せるよう今日完了したものを読み込む。
    private func load() async {
        guard access == .granted else {
            reminders = []
            return
        }
        let today = Calendar.current.startOfDay(for: Date())
        let open = await fetch(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil))
        let completed = await fetch(store.predicateForCompletedReminders(withCompletionDateStarting: today, ending: nil, calendars: nil))
        reminders = open + completed
    }

    private func fetch(_ predicate: NSPredicate) async -> [Reminder] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { @Sendable found in
                continuation.resume(returning: (found ?? []).map(Self.convert))
            }
        }
    }

    private nonisolated static func convert(_ reminder: EKReminder) -> Reminder {
        let due = reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
        return Reminder(
            id: reminder.calendarItemIdentifier,
            title: reminder.title?.isEmpty == false ? reminder.title : "（タイトルなし）",
            due: due,
            hasTime: reminder.dueDateComponents?.hour != nil,
            isCompleted: reminder.isCompleted,
            listName: reminder.calendar?.title ?? "",
            priority: reminder.priority,
            isRecurring: reminder.hasRecurrenceRules,
            nextDue: due.flatMap { due in
                daysUntilNext(reminder).flatMap { Calendar.current.date(byAdding: .day, value: $0, to: due) }
            },
            url: reminder.url,
            notes: reminder.notes ?? "",
            listID: reminder.calendar?.calendarIdentifier ?? "",
            isEditable: reminder.calendar?.allowsContentModifications == true)
    }

    struct AlreadyChanged: LocalizedError {
        var errorDescription: String? { "次の回に進んだか、すでに変更されています" }
    }

    func setCompleted(_ id: String, _ isCompleted: Bool) throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw CalendarService.SaveError.notFound
        }
        // 繰り返しは、完了にすると同じ ID のまま次の回に進むことがある
        reminder.refresh()
        guard reminder.isCompleted != isCompleted else { throw AlreadyChanged() }
        reminder.isCompleted = isCompleted
        try commit(reminder)
    }

    /// 削除する。返した処理を呼ぶと、同じ内容で作り直して元に戻す。
    func delete(_ id: String) throws -> () throws -> Void {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw CalendarService.SaveError.notFound
        }
        reminder.refresh()
        let listID = reminder.calendar?.calendarIdentifier
        let restore = Self.copier(of: reminder)
        do {
            try store.remove(reminder, commit: true)
        } catch {
            store.reset()
            throw error
        }
        reload()
        return { [self] in
            let copy = EKReminder(eventStore: store)
            restore(copy)
            copy.calendar = listID.flatMap { store.calendar(withIdentifier: $0) } ?? store.defaultCalendarForNewReminders()
            try commit(copy)
        }
    }

    /// 内容を控えておき、別のリマインダーに写す処理を返す。タグ・サブタスク・画像は EventKit では扱えない。
    static func copier(of reminder: EKReminder) -> (EKReminder) -> Void {
        let (title, notes, url, location) = (reminder.title, reminder.notes, reminder.url, reminder.location)
        let (start, due, priority) = (reminder.startDateComponents, reminder.dueDateComponents, reminder.priority)
        let completionDate = reminder.isCompleted ? reminder.completionDate ?? Date() : nil
        let alarms = (reminder.alarms ?? []).map { $0.duplicated() }
        let rules = (reminder.recurrenceRules ?? []).map { $0.duplicated() }
        return { copy in
            (copy.title, copy.notes, copy.url, copy.location) = (title, notes, url, location)
            (copy.startDateComponents, copy.dueDateComponents, copy.priority) = (start, due, priority)
            alarms.forEach(copy.addAlarm)
            rules.forEach(copy.addRecurrenceRule)
            if let completionDate { copy.completionDate = completionDate }
        }
    }

    /// 繰り返しの今の回だけをなくし、期限を次の回に進める。返した処理を呼ぶと元の回に戻す。
    func skip(_ id: String) throws -> () throws -> Void {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw CalendarService.SaveError.notFound
        }
        reminder.refresh()
        guard !reminder.isCompleted, let days = Self.daysUntilNext(reminder) else { throw AlreadyChanged() }
        Self.move(reminder, byDays: days)
        let due = reminder.dueDateComponents
        try commit(reminder)
        return { [self] in
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw CalendarService.SaveError.notFound
            }
            reminder.refresh()
            // 進めた後に別の場所で変更されていたら、上書きしない
            guard !reminder.isCompleted, Self.day(reminder.dueDateComponents) == Self.day(due) else { throw AlreadyChanged() }
            Self.move(reminder, byDays: -days)
            try commit(reminder)
        }
    }

    private static func day(_ components: DateComponents?) -> [Int?] { [components?.year, components?.month, components?.day] }

    /// 期限と通知を、時刻を保ったまま動かす。
    static func move(_ reminder: EKReminder, byDays days: Int) {
        func moved(_ components: DateComponents?) -> DateComponents? {
            guard var result = components,
                  let date = Calendar.current.date(from: result),
                  let target = Calendar.current.date(byAdding: .day, value: days, to: date) else { return components }
            let day = (result.calendar ?? .current).dateComponents(in: result.timeZone ?? .current, from: target)
            (result.year, result.month, result.day) = (day.year, day.month, day.day)
            return result
        }
        reminder.startDateComponents = moved(reminder.startDateComponents)
        reminder.dueDateComponents = moved(reminder.dueDateComponents)
        for alarm in reminder.alarms ?? [] {
            guard let date = alarm.absoluteDate,
                  let target = Calendar.current.date(byAdding: .day, value: days, to: date) else { continue }
            reminder.removeAlarm(alarm)
            reminder.addAlarm(EKAlarm(absoluteDate: target))
        }
    }

    /// 次の回までの日数。「第 2 火曜日」のような複雑な規則や、最後の回なら nil。
    nonisolated static func daysUntilNext(_ reminder: EKReminder) -> Int? {
        guard let rules = reminder.recurrenceRules, rules.count == 1, let rule = rules.first,
              let due = reminder.dueDateComponents.flatMap({ Calendar.current.date(from: $0) }),
              (rule.setPositions ?? []).isEmpty, (rule.weeksOfTheYear ?? []).isEmpty, (rule.daysOfTheYear ?? []).isEmpty,
              rule.recurrenceEnd?.occurrenceCount ?? 0 == 0
        else { return nil }
        let weekdays = rule.daysOfTheWeek ?? []
        let monthDays = (rule.daysOfTheMonth ?? []).map(\.intValue)
        let months = (rule.monthsOfTheYear ?? []).map(\.intValue)
        let frequency: Recurrence.Frequency
        switch rule.frequency {
        case .daily where weekdays.isEmpty && monthDays.isEmpty && months.isEmpty: frequency = .daily
        case .weekly where monthDays.isEmpty && months.isEmpty: frequency = .weekly
        case .monthly where weekdays.isEmpty && months.isEmpty && monthDays.allSatisfy { $0 > 0 }: frequency = .monthly
        case .yearly where weekdays.isEmpty && monthDays.isEmpty: frequency = .yearly
        default: return nil
        }
        return Recurrence(
            frequency, interval: rule.interval, weekdays: Set(weekdays.map(\.dayOfTheWeek.rawValue)),
            monthDays: Set(monthDays), months: Set(months),
            firstWeekday: rule.firstDayOfTheWeek == 0 ? 2 : rule.firstDayOfTheWeek, end: rule.recurrenceEnd?.endDate
        ).daysUntilNext(after: due)
    }

    private func commit(_ reminder: EKReminder) throws {
        do {
            try store.save(reminder, commit: true)
        } catch {
            // 保存できなかった変更が、次の保存に混ざらないようにする
            store.reset()
            throw error
        }
        reload()
    }

    /// 登録できるリスト。
    var lists: [CalendarChoice] {
        guard access == .granted else { return [] }
        let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
        return store.calendars(for: .reminder).filter(\.allowsContentModifications)
            .map { CalendarChoice(id: $0.calendarIdentifier, title: $0.title, isDefault: $0.calendarIdentifier == defaultID) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func save(_ draft: ReminderDraft) throws {
        let reminder: EKReminder
        if let original = draft.original {
            guard let found = store.calendarItem(withIdentifier: original.id) as? EKReminder else {
                throw CalendarService.SaveError.notFound
            }
            reminder = found
        } else {
            reminder = EKReminder(eventStore: store)
        }
        if let list = store.calendar(withIdentifier: draft.listID) {
            if reminder.calendar?.calendarIdentifier != draft.listID { reminder.calendar = list }
        } else if reminder.calendar == nil {
            reminder.calendar = store.defaultCalendarForNewReminders()
        }
        reminder.title = draft.title
        reminder.priority = draft.priority
        if draft.notes != draft.original?.notes ?? "" { reminder.notes = draft.notes.isEmpty ? nil : draft.notes }

        let due = draft.hasDue ? draft.due : nil
        let hasTime = draft.hasDue && draft.hasTime
        if due != draft.original?.due || hasTime != draft.original?.hasTime ?? false {
            let units: Set<Calendar.Component> = hasTime
                ? [.calendar, .timeZone, .year, .month, .day, .hour, .minute] : [.calendar, .year, .month, .day]
            reminder.dueDateComponents = due.map { Calendar.current.dateComponents(units, from: $0) }
            // 期限だけでは通知されないので、時刻に合わせて通知も付け直す。場所による通知は残す
            for alarm in reminder.alarms ?? [] where alarm.absoluteDate != nil { reminder.removeAlarm(alarm) }
            if let due, hasTime { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        try commit(reminder)
    }
}
