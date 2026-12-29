import Foundation

/// 繰り返しの規則。次の回の日付を求めるために使う。
public struct Recurrence: Equatable, Sendable {
    public enum Frequency: Sendable { case daily, weekly, monthly, yearly }

    public var frequency: Frequency
    public var interval: Int
    /// 1（日曜）〜 7（土曜）。毎週の繰り返しで使う。空なら元の日付と同じ曜日
    public var weekdays: Set<Int>
    /// 毎月の繰り返しで使う日。空なら元の日付と同じ日
    public var monthDays: Set<Int>
    /// 毎年の繰り返しで使う月。空なら元の日付と同じ月
    public var months: Set<Int>
    /// 週の始まりの曜日。隔週などの数え方に使う
    public var firstWeekday: Int
    public var end: Date?

    public init(
        _ frequency: Frequency, interval: Int = 1, weekdays: Set<Int> = [], monthDays: Set<Int> = [],
        months: Set<Int> = [], firstWeekday: Int = 2, end: Date? = nil
    ) {
        self.frequency = frequency
        self.interval = max(1, interval)
        self.weekdays = weekdays
        self.monthDays = monthDays
        self.months = months
        self.firstWeekday = firstWeekday
        self.end = end
    }

    /// 次の回までの日数。繰り返しが終わるなら nil。
    /// 31 日のない月のように、該当する日がない回は飛ばす。
    public func daysUntilNext(after date: Date, calendar: Calendar = .current) -> Int? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        gregorian.firstWeekday = firstWeekday
        // 夏時間の切り替えで日付がずれないよう、正午で数える
        guard let start = gregorian.date(bySettingHour: 12, minute: 0, second: 0, of: date),
              let startWeek = gregorian.dateInterval(of: .weekOfYear, for: start)?.start else { return nil }
        let units: Set<Calendar.Component> = [.year, .month, .day, .weekday]
        let from = gregorian.dateComponents(units, from: start)

        // うるう日の繰り返しは最長 8 年空く
        for days in 1...(366 * 8 * interval) {
            guard let day = gregorian.date(byAdding: .day, value: days, to: start) else { return nil }
            if let end, gregorian.startOfDay(for: day) > end { return nil }
            let to = gregorian.dateComponents(units, from: day)
            let years = to.year! - from.year!
            let matches = switch frequency {
            case .daily: days % interval == 0
            case .weekly:
                (weekdays.isEmpty ? to.weekday == from.weekday : weekdays.contains(to.weekday!))
                    && gregorian.dateComponents([.day], from: startWeek, to: day).day! / 7 % interval == 0
            case .monthly:
                (monthDays.isEmpty ? to.day == from.day : monthDays.contains(to.day!))
                    && (years * 12 + to.month! - from.month!) % interval == 0
            case .yearly:
                to.day == from.day && (months.isEmpty ? to.month == from.month : months.contains(to.month!))
                    && years % interval == 0
            }
            if matches { return days }
        }
        return nil
    }
}
