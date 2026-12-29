import AppKit
import EventKit
import RailgunCore

/// 画面に出す予定。EventKit から切り離してテストできるようにする。
struct CalendarEvent: Identifiable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay = false
    var calendarName = ""
    var location: String?
    var organizer: String?
    var attendees: [String] = []
    var notes: String?
    var meeting: MeetingLink?
    var calendarAppURL: URL?
    var itemIdentifier = ""
    var calendarID = ""
    var url: URL?
    var isRecurring = false
    /// これ以降をまとめて削除できるか。個別に変更した回は、繰り返しの規則を持たない
    var canDeleteFuture = false
    /// 読み取り専用のカレンダーや、他の人が主催する予定は変更できない
    var isEditable = false
}

/// 登録先に選べるカレンダーやリスト。
struct CalendarChoice: Identifiable, Equatable {
    var id: String
    var title: String
    var isDefault = false
}

/// 登録・編集中の予定。
struct EventDraft {
    /// 編集する予定。新しく作るときは nil
    var original: CalendarEvent?
    var title = ""
    var isAllDay = false
    var start: Date
    var end: Date
    var calendarID = ""
    var location = ""
    var url = ""
    var notes = ""
    /// 繰り返しの予定で、これ以降もまとめて変更するか
    var appliesToFuture = false
}

final class CalendarService {
    enum Access { case notDetermined, granted, denied }

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private(set) var events: [CalendarEvent] = []
    var onChange: () -> Void = {}

    var access: Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reload()
                self?.onChange()
            }
        }
    }

    func requestAccess() async -> Bool {
        let granted = (try? await store.requestFullAccessToEvents()) ?? false
        if granted { reload() }
        return granted
    }

    /// 今日から 7 日分を読み込む。
    func reload(now: Date = Date()) {
        guard access == .granted else {
            events = []
            return
        }
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? now
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        events = store.events(matching: predicate)
            .filter { event in
                event.status != .canceled
                    && event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
            }
            .sorted { ($0.startDate, $1.isAllDay ? 1 : 0) < ($1.startDate, $0.isAllDay ? 1 : 0) }
            .map(Self.convert)
    }

    /// 登録できるカレンダー。
    var calendars: [CalendarChoice] {
        guard access == .granted else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).filter(\.allowsContentModifications)
            .map { CalendarChoice(id: $0.calendarIdentifier, title: $0.title, isDefault: $0.calendarIdentifier == defaultID) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func save(_ draft: EventDraft) throws {
        let event: EKEvent
        if let original = draft.original {
            event = try find(original)
        } else {
            event = EKEvent(eventStore: store)
        }
        if let calendar = store.calendar(withIdentifier: draft.calendarID) {
            if event.calendar?.calendarIdentifier != draft.calendarID { event.calendar = calendar }
        } else if event.calendar == nil {
            event.calendar = store.defaultCalendarForNewEvents
        }
        event.title = draft.title
        event.isAllDay = draft.isAllDay
        event.startDate = draft.start
        event.endDate = draft.end
        // 触れていない項目は、元の値のまま残す
        if draft.location != draft.original?.location ?? "" { event.location = draft.location.isEmpty ? nil : draft.location }
        if draft.url != draft.original?.url?.absoluteString ?? "" { event.url = URL(string: draft.url) }
        if draft.notes != draft.original?.notes ?? "" { event.notes = draft.notes.isEmpty ? nil : draft.notes }
        do {
            try store.save(event, span: draft.appliesToFuture ? .futureEvents : .thisEvent, commit: true)
        } catch {
            store.reset()
            throw error
        }
        reload()
    }

    /// 削除する。返した処理を呼ぶと、同じ内容で作り直して元に戻す。
    func delete(_ event: CalendarEvent, includingFuture: Bool) throws -> () throws -> Void {
        let found = try find(event)
        let calendarID = found.calendar?.calendarIdentifier
        let restore = Self.copier(of: found, includingFuture: includingFuture, remaining: includingFuture ? remainingCount(found) : nil)
        do {
            try store.remove(found, span: includingFuture ? .futureEvents : .thisEvent, commit: true)
        } catch {
            store.reset()
            throw error
        }
        reload()
        return { [self] in
            let copy = EKEvent(eventStore: store)
            restore(copy)
            copy.calendar = calendarID.flatMap { store.calendar(withIdentifier: $0) } ?? store.defaultCalendarForNewEvents
            do {
                try store.save(copy, span: includingFuture ? .futureEvents : .thisEvent, commit: true)
            } catch {
                store.reset()
                throw error
            }
            reload()
        }
    }

    /// 内容を控えておき、別の予定に写す処理を返す。参加者と添付ファイルは EventKit では作れない。
    /// 繰り返しのうち 1 回だけのときは、元の繰り返しには戻せないので単独の予定にする。
    static func copier(of event: EKEvent, includingFuture: Bool, remaining: Int? = nil) -> (EKEvent) -> Void {
        let (title, notes, url, location) = (event.title, event.notes, event.url, event.location)
        let place = event.structuredLocation?.copy() as? EKStructuredLocation
        let (start, end, isAllDay) = (event.startDate, event.endDate, event.isAllDay)
        let (timeZone, availability) = (event.timeZone, event.availability)
        let alarms = (event.alarms ?? []).map { $0.duplicated() }
        let rules = includingFuture ? (event.recurrenceRules ?? []).map { $0.duplicated(remaining: remaining) } : []
        return { copy in
            (copy.title, copy.notes, copy.url, copy.location) = (title, notes, url, location)
            if let place { copy.structuredLocation = place }
            copy.timeZone = timeZone
            copy.isAllDay = isAllDay
            (copy.startDate, copy.endDate) = (start, end)
            if availability != .notSupported { copy.availability = availability }
            alarms.forEach(copy.addAlarm)
            rules.forEach(copy.addRecurrenceRule)
        }
    }

    /// 回数で終わる繰り返しの、この回を含めた残りの回数。
    private func remainingCount(_ event: EKEvent) -> Int? {
        guard let total = event.recurrenceRules?.first?.recurrenceEnd?.occurrenceCount, total > 0 else { return nil }
        var found: Set<Date> = []
        var start: Date = event.startDate
        // 1 回の検索は 4 年分までなので、見つからなくなるまで区切って数える
        while found.count < total, let end = Calendar.current.date(byAdding: .year, value: 3, to: start) {
            let dates = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
                .filter { $0.calendarItemIdentifier == event.calendarItemIdentifier && $0.startDate >= event.startDate }
                .compactMap(\.startDate)
            let before = found.count
            found.formUnion(dates)
            if found.count == before { break }
            start = end
        }
        return found.count
    }

    /// 繰り返しの予定は identifier が共通なので、開始日時も合うものを探す。
    private func find(_ event: CalendarEvent) throws -> EKEvent {
        let predicate = store.predicateForEvents(
            withStart: event.start.addingTimeInterval(-1), end: event.start.addingTimeInterval(1), calendars: nil)
        guard let found = store.events(matching: predicate).first(where: {
            $0.calendarItemIdentifier == event.itemIdentifier && $0.startDate == event.start
        }) else { throw SaveError.notFound }
        return found
    }

    enum SaveError: LocalizedError {
        case notFound
        var errorDescription: String? { "元の項目が見つかりません。他のアプリで変更された可能性があります" }
    }

    private static func convert(_ event: EKEvent) -> CalendarEvent {
        CalendarEvent(
            // 繰り返しの予定は identifier が共通なので開始日時も含める
            id: "\(event.calendarItemIdentifier)@\(event.startDate.timeIntervalSince1970)",
            title: event.title?.isEmpty == false ? event.title : "（タイトルなし）",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarName: event.calendar?.title ?? "",
            location: event.location,
            organizer: event.organizer.map(name),
            attendees: (event.attendees ?? []).map { attendee in
                switch attendee.participantStatus {
                case .accepted: name(attendee) + "（参加）"
                case .declined: name(attendee) + "（不参加）"
                case .tentative: name(attendee) + "（未定）"
                default: name(attendee)
                }
            },
            notes: event.notes,
            meeting: MeetingLink.detect(in: [event.url?.absoluteString, event.location, event.notes]),
            calendarAppURL: calendarAppURL(for: event),
            itemIdentifier: event.calendarItemIdentifier,
            calendarID: event.calendar?.calendarIdentifier ?? "",
            url: event.url,
            isRecurring: event.hasRecurrenceRules || event.isDetached,
            canDeleteFuture: event.hasRecurrenceRules,
            isEditable: event.calendar?.allowsContentModifications == true && event.organizer?.isCurrentUser != false)
    }

    private static func name(_ participant: EKParticipant) -> String {
        participant.name ?? participant.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
    }

    private static func calendarAppURL(for event: EKEvent) -> URL? {
        guard let id = event.calendarItemIdentifier.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            return nil
        }
        var occurrence = ""
        if event.hasRecurrenceRules {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .gmt
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            occurrence = formatter.string(from: event.startDate) + "/"
        }
        return URL(string: "ical://ekevent/\(occurrence)\(id)?method=show&options=more")
    }

    /// Zoom はアプリがあれば直接開き、それ以外はブラウザーで開く。
    static func join(_ meeting: MeetingLink) {
        if let url = meeting.zoomAppURL, NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(meeting.url)
        }
    }
}
