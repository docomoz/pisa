import Foundation
import XCTest
@testable import PisaCore

final class SidebarDateGroupingTests: XCTestCase {
    private func makeCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ru_RU")
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Moscow"))
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12,
                      _ minute: Int = 0, calendar: Calendar) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                          hour: hour, minute: minute)))
    }

    private func meeting(_ title: String, on date: Date) -> Meeting {
        var meeting = Meeting(title: title, source: "Тест")
        meeting.date = date
        return meeting
    }

    func testGroupsMeetingsIntoRelativeAndLocalizedMonthBucketsPreservingInputOrder() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 11, 12, 16, 0, calendar: calendar)
        let meetings = [
            meeting("Сегодня поздно", on: try date(2026, 11, 12, 15, 0, calendar: calendar)),
            meeting("Сегодня рано", on: try date(2026, 11, 12, 9, 0, calendar: calendar)),
            meeting("Вчера", on: try date(2026, 11, 11, calendar: calendar)),
            meeting("Эта неделя", on: try date(2026, 11, 10, calendar: calendar)),
            meeting("Этот месяц", on: try date(2026, 11, 5, calendar: calendar)),
            meeting("Октябрь", on: try date(2026, 10, 31, calendar: calendar)),
            meeting("Сентябрь 2025", on: try date(2025, 9, 1, calendar: calendar)),
        ]

        let sections = SidebarDateGrouping.sections(for: meetings, now: now, calendar: calendar)

        XCTAssertEqual(sections.map(\.title), ["СЕГОДНЯ", "ВЧЕРА", "НА ЭТОЙ НЕДЕЛЕ", "В ЭТОМ МЕСЯЦЕ", "ОКТЯБРЬ", "СЕНТЯБРЬ 2025"])
        XCTAssertEqual(sections.map { $0.meetings.map(\.title) }, [["Сегодня поздно", "Сегодня рано"], ["Вчера"], ["Эта неделя"], ["Этот месяц"], ["Октябрь"], ["Сентябрь 2025"]])
    }

    func testWeekBoundaryUsesCalendarWeekAndMonthBoundaryUsesCalendarMonth() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 11, 11, 12, 0, calendar: calendar) // Wednesday
        let beforeWeek = meeting("Sunday", on: try date(2026, 11, 8, 23, 59, calendar: calendar))
        let beforeMonth = meeting("October", on: try date(2026, 10, 31, 23, 59, calendar: calendar))
        let atWeekStart = meeting("Monday", on: try date(2026, 11, 9, 0, 0, calendar: calendar))

        let sections = SidebarDateGrouping.sections(for: [beforeWeek, beforeMonth, atWeekStart], now: now, calendar: calendar)

        XCTAssertEqual(sections.map(\.title), ["В ЭТОМ МЕСЯЦЕ", "ОКТЯБРЬ", "НА ЭТОЙ НЕДЕЛЕ"])
        XCTAssertEqual(sections.flatMap(\.meetings).map(\.title), ["Sunday", "October", "Monday"])
    }

    func testYearBoundaryLabelsPreviousMonthWithYearButNotCurrentYearMonth() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 1, 1, 0, 5, calendar: calendar)
        let meetings = [
            meeting("Yesterday", on: try date(2025, 12, 31, 23, 55, calendar: calendar)),
            meeting("Older December", on: try date(2025, 12, 20, calendar: calendar)),
            meeting("January", on: try date(2026, 1, 1, 0, 1, calendar: calendar)),
        ]

        let sections = SidebarDateGrouping.sections(for: meetings, now: now, calendar: calendar)

        XCTAssertEqual(sections.map(\.title), ["ВЧЕРА", "ДЕКАБРЬ 2025", "СЕГОДНЯ"])
        XCTAssertEqual(sections.map(\.isCollapsible), [false, true, false])
    }

    func testOnlyOlderMonthSectionsAreCollapsible() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 11, 12, calendar: calendar)
        let dates = [
            try date(2026, 11, 12, calendar: calendar),
            try date(2026, 11, 11, calendar: calendar),
            try date(2026, 11, 10, calendar: calendar),
            try date(2026, 11, 2, calendar: calendar),
            try date(2026, 10, 31, calendar: calendar),
        ]

        let sections = SidebarDateGrouping.sections(for: dates.enumerated().map { meeting("#\($0.offset)", on: $0.element) }, now: now, calendar: calendar)

        XCTAssertEqual(sections.map(\.isCollapsible), [false, false, false, false, true])
    }

    func testRowDateForTodayAndYesterdayContainsOnlyTime() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 11, 12, 16, 30, calendar: calendar)
        let today = meeting("Сегодня", on: try date(2026, 11, 12, 9, 7, calendar: calendar))
        let yesterday = meeting("Вчера", on: try date(2026, 11, 11, 8, 4, calendar: calendar))
        let todaySection = try XCTUnwrap(SidebarDateGrouping.sections(for: [today], now: now, calendar: calendar).first)
        let yesterdaySection = try XCTUnwrap(SidebarDateGrouping.sections(for: [yesterday], now: now, calendar: calendar).first)

        XCTAssertEqual(SidebarDateGrouping.rowDateLabel(for: today, in: todaySection, now: now, calendar: calendar), "09:07")
        XCTAssertEqual(SidebarDateGrouping.rowDateLabel(for: yesterday, in: yesterdaySection, now: now, calendar: calendar), "08:04")
        XCTAssertEqual(SidebarDateGrouping.rowDateLabel(for: today, in: todaySection, now: now, calendar: calendar, compact: true), "09:07")
    }

    func testOtherBucketsUseExistingFullAndCompactDateFormatting() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 11, 12, 16, 30, calendar: calendar)
        let meeting = meeting("Ранее", on: try date(2026, 11, 10, 9, 7, calendar: calendar))
        let section = try XCTUnwrap(SidebarDateGrouping.sections(for: [meeting], now: now, calendar: calendar).first)

        XCTAssertEqual(SidebarDateGrouping.rowDateLabel(for: meeting, in: section, now: now, calendar: calendar),
                       meetingDateLabel(meeting.date, now: now, calendar: calendar))
        XCTAssertEqual(SidebarDateGrouping.rowDateLabel(for: meeting, in: section, now: now, calendar: calendar, compact: true),
                       meetingDateLabel(meeting.date, now: now, calendar: calendar, compact: true))
    }
}
