import EventKit

// 削除した予定やリマインダーを作り直すための複製。

extension EKAlarm {
    func duplicated() -> EKAlarm {
        let copy = absoluteDate.map { EKAlarm(absoluteDate: $0) } ?? EKAlarm(relativeOffset: relativeOffset)
        if let structuredLocation {
            copy.structuredLocation = structuredLocation.copy() as? EKStructuredLocation
            copy.proximity = proximity
        }
        if let soundName { copy.soundName = soundName }
        if let emailAddress { copy.emailAddress = emailAddress }
        return copy
    }
}

extension EKRecurrenceRule {
    /// 回数で終わる繰り返しを途中から作り直すときは、残りの回数を渡す。
    func duplicated(remaining: Int? = nil) -> EKRecurrenceRule {
        let end = recurrenceEnd.map { end in
            end.endDate.map { EKRecurrenceEnd(end: $0) }
                ?? EKRecurrenceEnd(occurrenceCount: max(1, remaining ?? end.occurrenceCount))
        }
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: interval, daysOfTheWeek: daysOfTheWeek, daysOfTheMonth: daysOfTheMonth,
            monthsOfTheYear: monthsOfTheYear, weeksOfTheYear: weeksOfTheYear, daysOfTheYear: daysOfTheYear,
            setPositions: setPositions, end: end)
    }
}
