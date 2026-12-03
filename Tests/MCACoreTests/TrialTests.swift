import Foundation
import Testing
@testable import MCACore

struct TrialTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour
        ))!
    }

    @Test("A trial is active until three calendar months after its start")
    func activeWindow() {
        let start = date(2026, 1, 15)
        let millis = Trial.startMillis(now: start)

        #expect(Trial.isActive(millis: millis, now: date(2026, 1, 15), calendar: calendar))
        #expect(Trial.isActive(millis: millis, now: date(2026, 4, 14), calendar: calendar))
        #expect(!Trial.isActive(millis: millis, now: date(2026, 4, 15), calendar: calendar))
        #expect(Trial.daysRemaining(millis: millis, now: start, calendar: calendar) == 90)
    }

    @Test("Month-end starts clamp to the last valid day")
    func monthEnd() {
        let start = date(2026, 1, 31)
        let end = Trial.endDate(millis: Trial.startMillis(now: start), calendar: calendar)
        #expect(end == date(2026, 4, 30))
    }

    @Test("No start means no trial")
    func noStart() {
        #expect(!Trial.isActive(millis: nil, calendar: calendar))
        #expect(Trial.daysRemaining(millis: nil, calendar: calendar) == 0)
        #expect(Trial.endDate(millis: nil, calendar: calendar) == nil)
    }

    @Test("A future start is not active yet")
    func futureStart() {
        let millis = Trial.startMillis(now: date(2026, 6, 1))
        #expect(!Trial.isActive(millis: millis, now: date(2026, 5, 1), calendar: calendar))
    }

    @Test("Trial start round-trips through AppConfig")
    func configRoundTrip() throws {
        var config = AppConfig()
        config.trialStartedAt = 123_456_789
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(decoded.trialStartedAt == 123_456_789)
    }
}
