import Foundation

/// Ledger day boundaries. A ledger day is the half-open interval
/// [local midnight, next local midnight) in a fixed time zone (Australia/Sydney
/// by default), whatever the device's own time zone is. DST days are 23 or 25 hours.
nonisolated struct LedgerCalendar: Sendable {
    static let sydney = LedgerCalendar(timeZone: TimeZone(identifier: "Australia/Sydney")!)

    let timeZone: TimeZone
    private let calendar: Calendar

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    /// [local midnight, next local midnight) for the day containing `date`.
    func dayInterval(containing date: Date) -> DateInterval {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start)
            .map { calendar.startOfDay(for: $0) } ?? start.addingTimeInterval(86_400)
        return DateInterval(start: start, end: end)
    }

    /// Half-open check: the next midnight is not part of the day.
    /// (`DateInterval.contains` is closed at `end`, so it is not used here.)
    func contains(_ date: Date, inDayContaining reference: Date) -> Bool {
        let day = dayInterval(containing: reference)
        return date >= day.start && date < day.end
    }

    /// Summed kJ per ledger day, keyed by the day's start instant.
    func dailyTotals<S: Sequence>(_ items: S) -> [Date: Double] where S.Element: LedgerTimestamped {
        var totals: [Date: Double] = [:]
        for item in items {
            totals[dayInterval(containing: item.timestamp).start, default: 0] += item.kJ
        }
        return totals
    }
}
