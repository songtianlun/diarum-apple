import Foundation

/// A calendar day, the way entries are keyed ("2026-12-27").
struct Day: Hashable, Comparable, Identifiable {
    let key: String
    var id: String { key }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }()

    init(_ key: String) { self.key = key }

    init(_ date: Date) {
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: date)
        key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static var today: Day { Day(Date()) }
    static func < (a: Day, b: Day) -> Bool { a.key < b.key }

    /// Noon, so that no daylight-saving change moves it to another day.
    var date: Date {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return .distantPast }
        return Self.calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) ?? .distantPast
    }

    var number: Int { Int(key.suffix(2)) ?? 0 }
    /// "2026-12"
    var month: String { String(key.prefix(7)) }

    func adding(days: Int) -> Day { Day(Self.calendar.date(byAdding: .day, value: days, to: date)!) }

    var weekday: String { date.formatted(.dateTime.weekday(.abbreviated)) }
    var monthAndDay: String { date.formatted(.dateTime.month(.wide).day()) }
    var monthTitle: String { date.formatted(.dateTime.year().month(.wide)) }
    var long: String { date.formatted(.dateTime.year().month(.wide).day()) }
}
