//  LedgerDateBoundaryTests.swift
//  kJLogTests — @agent-qa, Sprint 1
//
//  Midnight rollover strictly in Australia/Sydney. Every instant below is a
//  literal ISO-8601 string with an explicit UTC offset (checked against tzdata),
//  so expectations are independent of the code under test and of the device zone.
//
//  2026 Sydney DST transitions:
//    • Sun 5 Apr 2026 03:00 AEDT → 02:00 AEST  (25-hour day)
//    • Sun 4 Oct 2026 02:00 AEST → 03:00 AEDT  (23-hour day)

import XCTest
@testable import kJLog

final class LedgerDateBoundaryTests: XCTestCase {

    private struct Sample: LedgerTimestamped {
        let timestamp: Date
        let kJ: Double
    }

    private let sydney = TimeZone(identifier: "Australia/Sydney")!
    private var ledger: LedgerCalendar { LedgerCalendar(timeZone: sydney) }

    private func instant(_ iso: String, file: StaticString = #filePath, line: UInt = #line) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        guard let d = f.date(from: iso) else {
            XCTFail("Bad fixture \(iso)", file: file, line: line)
            return .distantPast
        }
        return d
    }

    /// Asserts 23:59:59 and the following 00:00:00 land on different ledger days,
    /// that the day boundary is exactly `nextMidnight`, and that totals split.
    private func assertNoBleed(
        lastSecond: String, nextMidnight: String, expectedDayStart: String, expectedHours: Double,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let late = instant(lastSecond, file: file, line: line)
        let midnight = instant(nextMidnight, file: file, line: line)

        let day = ledger.dayInterval(containing: late)
        XCTAssertEqual(day.start, instant(expectedDayStart, file: file, line: line), "day start", file: file, line: line)
        XCTAssertEqual(day.end, midnight, "day end must be the next local midnight", file: file, line: line)
        XCTAssertEqual(day.duration, expectedHours * 3_600, "day length", file: file, line: line)

        XCTAssertTrue(ledger.contains(late, inDayContaining: late), file: file, line: line)
        XCTAssertFalse(ledger.contains(midnight, inDayContaining: late),
                       "00:00:00 must not bleed into the previous day (half-open interval)", file: file, line: line)
        XCTAssertFalse(ledger.contains(late, inDayContaining: midnight), file: file, line: line)
        XCTAssertEqual(ledger.dayInterval(containing: midnight).start, midnight, file: file, line: line)

        let totals = ledger.dailyTotals([Sample(timestamp: late, kJ: 500), Sample(timestamp: midnight, kJ: 700)])
        XCTAssertEqual(totals.count, 2, file: file, line: line)
        XCTAssertEqual(totals[day.start], 500, file: file, line: line)
        XCTAssertEqual(totals[midnight], 700, file: file, line: line)
    }

    // MARK: - Standard rollovers

    func testSummerAEDTMidnightDoesNotBleed() {
        assertNoBleed(
            lastSecond: "2026-01-15T23:59:59+11:00",
            nextMidnight: "2026-01-16T00:00:00+11:00",
            expectedDayStart: "2026-01-15T00:00:00+11:00",
            expectedHours: 24
        )
    }

    func testWinterAESTMidnightDoesNotBleed() {
        assertNoBleed(
            lastSecond: "2026-07-15T23:59:59+10:00",
            nextMidnight: "2026-07-16T00:00:00+10:00",
            expectedDayStart: "2026-07-15T00:00:00+10:00",
            expectedHours: 24
        )
    }

    func testNewYearRolloverDoesNotBleed() {
        assertNoBleed(
            lastSecond: "2026-12-31T23:59:59+11:00",
            nextMidnight: "2027-01-01T00:00:00+11:00",
            expectedDayStart: "2026-12-31T00:00:00+11:00",
            expectedHours: 24
        )
    }

    // MARK: - DST transition days

    func testDSTStartDayIs23HoursAndBoundsAreCorrect() {
        // Eve of DST start (AEST) → 4 Oct.
        assertNoBleed(
            lastSecond: "2026-10-03T23:59:59+10:00",
            nextMidnight: "2026-10-04T00:00:00+10:00",
            expectedDayStart: "2026-10-03T00:00:00+10:00",
            expectedHours: 24
        )
        // 4 Oct itself: starts AEST, ends AEDT → 23 h.
        assertNoBleed(
            lastSecond: "2026-10-04T23:59:59+11:00",
            nextMidnight: "2026-10-05T00:00:00+11:00",
            expectedDayStart: "2026-10-04T00:00:00+10:00",
            expectedHours: 23
        )
    }

    func testDSTEndDayIs25HoursAndBoundsAreCorrect() {
        // Eve of DST end (AEDT) → 5 Apr.
        assertNoBleed(
            lastSecond: "2026-04-04T23:59:59+11:00",
            nextMidnight: "2026-04-05T00:00:00+11:00",
            expectedDayStart: "2026-04-04T00:00:00+11:00",
            expectedHours: 24
        )
        // 5 Apr itself: starts AEDT, ends AEST → 25 h.
        assertNoBleed(
            lastSecond: "2026-04-05T23:59:59+10:00",
            nextMidnight: "2026-04-06T00:00:00+10:00",
            expectedDayStart: "2026-04-05T00:00:00+11:00",
            expectedHours: 25
        )
    }

    func testRepeatedHourOnDSTEndBothBelongToSameDay() {
        // 02:30 occurs twice on 5 Apr 2026 (AEDT then AEST).
        let first = instant("2026-04-05T02:30:00+11:00")
        let second = instant("2026-04-05T02:30:00+10:00")
        XCTAssertEqual(second.timeIntervalSince(first), 3_600)
        XCTAssertEqual(ledger.dayInterval(containing: first), ledger.dayInterval(containing: second))

        let totals = ledger.dailyTotals([Sample(timestamp: first, kJ: 100), Sample(timestamp: second, kJ: 200)])
        XCTAssertEqual(totals, [instant("2026-04-05T00:00:00+11:00"): 300])
    }

    func testSkippedHourOnDSTStartStaysOnSameDay() {
        // 01:59:59 AEST is immediately followed by 03:00:00 AEDT.
        let before = instant("2026-10-04T01:59:59+10:00")
        let after = instant("2026-10-04T03:00:00+11:00")
        XCTAssertEqual(after.timeIntervalSince(before), 1)
        XCTAssertTrue(ledger.contains(after, inDayContaining: before))
    }

    // MARK: - Precision & device-zone independence

    func testSubSecondBeforeMidnightStaysOnPreviousDay() {
        let midnight = instant("2026-01-16T00:00:00+11:00")
        let justBefore = midnight.addingTimeInterval(-0.001)
        XCTAssertFalse(ledger.contains(justBefore, inDayContaining: midnight))
        XCTAssertEqual(ledger.dayInterval(containing: justBefore).end, midnight)
    }

    func testDefaultLedgerIsSydney() {
        XCTAssertEqual(LedgerCalendar.sydney.timeZone.identifier, "Australia/Sydney")
    }

    func testBoundariesIgnoreDeviceTimeZone() {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }

        let late = instant("2026-01-15T23:59:59+11:00")   // 12:59:59Z
        let midnight = instant("2026-01-16T00:00:00+11:00") // 13:00:00Z
        let expected = ledger.dayInterval(containing: late)

        for id in ["UTC", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Auckland"] {
            NSTimeZone.default = TimeZone(identifier: id)!
            let l = LedgerCalendar.sydney
            XCTAssertEqual(l.dayInterval(containing: late), expected, "device zone \(id)")
            XCTAssertFalse(l.contains(midnight, inDayContaining: late), "device zone \(id)")
        }
    }

    func testFullDayOfSamplesAggregatesOnlyThatDay() {
        let samples = [
            Sample(timestamp: instant("2026-07-14T23:59:59+10:00"), kJ: 9_999), // previous day
            Sample(timestamp: instant("2026-07-15T00:00:00+10:00"), kJ: 1_000),
            Sample(timestamp: instant("2026-07-15T12:30:00+10:00"), kJ: 2_000),
            Sample(timestamp: instant("2026-07-15T23:59:59+10:00"), kJ: 3_000),
            Sample(timestamp: instant("2026-07-16T00:00:00+10:00"), kJ: 8_888), // next day
        ]
        let totals = ledger.dailyTotals(samples)
        XCTAssertEqual(totals[instant("2026-07-15T00:00:00+10:00")], 6_000)
        XCTAssertEqual(totals[instant("2026-07-14T00:00:00+10:00")], 9_999)
        XCTAssertEqual(totals[instant("2026-07-16T00:00:00+10:00")], 8_888)
    }
}
