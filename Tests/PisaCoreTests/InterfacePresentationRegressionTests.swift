import Foundation
import XCTest
@testable import PisaCore

// These are presentation *behaviour* checks, not proof of rendered layout.
// The native controls probe and the UI matrix still own clipping, focus and input.
final class InterfaceDateRegressionTests: XCTestCase {
    private func makeCalendar(_ timeZone: String = "Europe/Moscow") throws -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = try XCTUnwrap(TimeZone(identifier: timeZone))
        return value
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
                      in calendar: Calendar) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    func testSameRecordingChangesFromTodayToYesterdayToAbsoluteDate() throws {
        let calendar = try makeCalendar()
        let recorded = try date(2026, 11, 12, 23, 50, in: calendar)
        let beforeMidnight = try date(2026, 11, 12, 23, 55, in: calendar)
        let afterMidnight = try date(2026, 11, 13, 0, 1, in: calendar)
        let twoDaysLater = try date(2026, 11, 14, 0, 1, in: calendar)

        for compact in [false, true] {
            XCTAssertEqual(meetingDateLabel(recorded, now: beforeMidnight, calendar: calendar, compact: compact),
                           "Сегодня в\u{00a0}23:50")
            XCTAssertEqual(meetingDateLabel(recorded, now: afterMidnight, calendar: calendar, compact: compact),
                           "Вчера в\u{00a0}23:50")
        }
        XCTAssertEqual(meetingDateLabel(recorded, now: twoDaysLater, calendar: calendar),
                       "12\u{00a0}ноября в\u{00a0}23:50")
        XCTAssertEqual(meetingDateLabel(recorded, now: twoDaysLater, calendar: calendar, compact: true),
                       "12.11, 23:50")
    }

    func testMeetingDateUsesLocalCalendarDayAcrossNewYearMidnight() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 1, 1, 0, 5, in: calendar)
        let yesterday = try date(2025, 12, 31, 23, 55, in: calendar)
        let older = try date(2025, 12, 30, 23, 55, in: calendar)

        XCTAssertEqual(meetingDateLabel(now, now: now, calendar: calendar), "Сегодня в\u{00a0}00:05")
        XCTAssertEqual(meetingDateLabel(yesterday, now: now, calendar: calendar), "Вчера в\u{00a0}23:55")
        XCTAssertEqual(meetingDateLabel(older, now: now, calendar: calendar), "30\u{00a0}декабря в\u{00a0}23:55")
        XCTAssertEqual(meetingDateLabel(yesterday, now: now, calendar: calendar, showsRelativeDay: false),
                       "31\u{00a0}декабря в\u{00a0}23:55")
    }

    func testYesterdayUsesCalendarDaysAcrossTheAutumnClockChange() throws {
        let calendar = try makeCalendar("America/New_York")
        let recorded = try date(2026, 10, 31, 23, 30, in: calendar)
        let now = try date(2026, 11, 1, 23, 0, in: calendar)
        // The previous local day can be more than 24 hours ago.
        XCTAssertGreaterThan(now.timeIntervalSince(recorded), 24 * 60 * 60)
        for compact in [false, true] {
            XCTAssertEqual(meetingDateLabel(recorded, now: now, calendar: calendar, compact: compact),
                           "Вчера в\u{00a0}23:30")
        }
    }

    func testChangingTimeZoneUpdatesBothTheRelativeDayAndTheClock() throws {
        let parser = ISO8601DateFormatter()
        let recorded = try XCTUnwrap(parser.date(from: "2026-11-11T22:30:00Z"))
        let now = try XCTUnwrap(parser.date(from: "2026-11-12T08:00:00Z"))
        let moscow = try makeCalendar("Europe/Moscow")
        let newYork = try makeCalendar("America/New_York")

        XCTAssertEqual(meetingDateLabel(recorded, now: now, calendar: moscow), "Сегодня в\u{00a0}01:30")
        XCTAssertEqual(meetingDateLabel(recorded, now: now, calendar: newYork), "Вчера в\u{00a0}17:30")
        XCTAssertEqual(meetingDateLabel(recorded, now: now, calendar: moscow, showsRelativeDay: false, compact: true),
                       "12.11, 01:30")
        XCTAssertEqual(meetingDateLabel(recorded, now: now, calendar: newYork, showsRelativeDay: false, compact: true),
                       "11.11, 17:30")
    }

    func testAbsoluteLabelsStayStableAcrossMidnight() throws {
        let calendar = try makeCalendar()
        let recorded = try date(2026, 11, 12, 23, 50, in: calendar)
        let referenceDates = [recorded, try date(2026, 11, 13, 0, 1, in: calendar)]
        for now in referenceDates {
            XCTAssertEqual(meetingDateLabel(recorded, now: now, calendar: calendar, showsRelativeDay: false),
                           "12\u{00a0}ноября в\u{00a0}23:50")
        }
    }

    func testDateYearAppearsAtCalendarAnniversaryInFullAndCompactFormats() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let novNow = try date(2026, 11, 3, 12, 0, in: calendar)
        XCTAssertFalse(meetingDateLabel(try date(2026, 11, 3, 12, 0, in: calendar), now: novNow, calendar: calendar).contains("2026"))
        XCTAssertFalse(meetingDateLabel(try date(2025, 11, 4, 12, 0, in: calendar), now: novNow, calendar: calendar).contains("2025"))
        XCTAssertTrue(meetingDateLabel(try date(2025, 11, 3, 12, 0, in: calendar), now: novNow, calendar: calendar).contains("2025"))
        XCTAssertTrue(meetingDateLabel(try date(2024, 2, 29, 12, 0, in: calendar),
                                      now: try date(2025, 2, 28, 12, 0, in: calendar), calendar: calendar).contains("2024"))
        XCTAssertFalse(meetingDateLabel(try date(2027, 1, 1, 12, 0, in: calendar), now: novNow, calendar: calendar).contains("2027"))

        let octNow = try date(2026, 10, 8, 12, 7, in: calendar)
        XCTAssertEqual(meetingDateLabel(try date(2025, 10, 8, 12, 7, in: calendar), now: octNow, calendar: calendar, compact: true),
                       "08.10.2025, 12:07")
        XCTAssertEqual(meetingDateLabel(try date(2025, 10, 9, 12, 7, in: calendar), now: octNow, calendar: calendar, compact: true),
                       "09.10, 12:07")
        XCTAssertEqual(meetingDateLabel(octNow, now: octNow, calendar: calendar, compact: true), "Сегодня в\u{00a0}12:07")
        XCTAssertEqual(meetingDateLabel(try date(2026, 10, 7, 12, 7, in: calendar), now: octNow, calendar: calendar, compact: true),
                       "Вчера в\u{00a0}12:07")
    }

    func testSavedMinutesRoundUpWhileLiveAndTranscriptClocksKeepSeconds() {
        let cases: [(Double, String, String, String)] = [
            (0.0, "0\u{00a0}мин", "00:00", "00:00"),
            (0.1, "1\u{00a0}мин", "00:00", "00:00"),
            (9.0, "1\u{00a0}мин", "00:09", "00:09"),
            (11.0, "1\u{00a0}мин", "00:11", "00:11"),
            (59.999, "1\u{00a0}мин", "00:59", "00:59"),
            (60.0, "1\u{00a0}мин", "01:00", "01:00"),
            (60.001, "2\u{00a0}мин", "01:00", "01:00"),
            (118.0, "2\u{00a0}мин", "01:58", "01:58"),
            (3_599.999, "1\u{00a0}ч", "59:59", "59:59"),
            (3_600.0, "1\u{00a0}ч", "01:00:00", "1:00:00"),
            (3_600.001, "1\u{00a0}ч\u{00a0}1\u{00a0}мин", "01:00:00", "1:00:00"),
            (6_000.0, "1\u{00a0}ч\u{00a0}40\u{00a0}мин", "01:40:00", "1:40:00"),
            (7_199.0, "2\u{00a0}ч", "01:59:59", "1:59:59"),
            (45_296.0, "12\u{00a0}ч\u{00a0}35\u{00a0}мин", "12:34:56", "12:34:56"),
            (27 * 3_600 + 3 * 60 + 1, "27\u{00a0}ч\u{00a0}4\u{00a0}мин", "27:03:01", "27:03:01")
        ]
        for (seconds, saved, live, transcript) in cases {
            XCTAssertEqual(sidebarDuration(seconds), saved, "duration: \(seconds)")
            XCTAssertEqual(recordingTimecode(seconds), live, "duration: \(seconds)")
            XCTAssertEqual(timecode(seconds), transcript, "duration: \(seconds)")
        }
        XCTAssertEqual(sidebarDuration(-1), "0\u{00a0}мин")
        for nonFinite in [-Double.infinity, .infinity, .nan, .greatestFiniteMagnitude] {
            XCTAssertEqual(sidebarDuration(nonFinite), "—")
        }
    }

    func testMissingClockMeasurementsDoNotBecomeNegativeOrInvalidLiveLabels() {
        for seconds in [-1.0, -.infinity, .infinity, .nan] {
            XCTAssertEqual(recordingTimecode(seconds), "00:00")
        }
    }

    func testAudioSizeLabelRoundsAndUsesSuitableUnits() {
        XCTAssertEqual(meetingAudioSizeLabel(400_000), "0,4\u{00a0}МБ")
        XCTAssertEqual(meetingAudioSizeLabel(87_400_000), "87\u{00a0}МБ")
        XCTAssertEqual(meetingAudioSizeLabel(1_500_000_000), "1,5\u{00a0}ГБ")
    }

    func testVoiceStatsUseFullRussianDeclensionsWithoutAbbreviations() {
        let meetingCases: [(Int, String)] = [
            (0, "0\u{00a0}встреч"),
            (1, "1\u{00a0}встреча"),
            (2, "2\u{00a0}встречи"),
            (4, "4\u{00a0}встречи"),
            (5, "5\u{00a0}встреч"),
            (11, "11\u{00a0}встреч"),
            (14, "14\u{00a0}встреч"),
            (21, "21\u{00a0}встреча"),
            (22, "22\u{00a0}встречи"),
            (25, "25\u{00a0}встреч"),
        ]
        for (count, expected) in meetingCases {
            let actual = voiceMeetingCount(count)
            XCTAssertEqual(actual, expected)
            XCTAssertFalse(actual.contains("встр."))
        }

        let sampleCases: [(Int, String)] = [
            (0, "без образцов голоса"),
            (1, "1\u{00a0}образец голоса"),
            (2, "2\u{00a0}образца голоса"),
            (4, "4\u{00a0}образца голоса"),
            (5, "5\u{00a0}образцов голоса"),
            (11, "11\u{00a0}образцов голоса"),
            (14, "14\u{00a0}образцов голоса"),
            (21, "21\u{00a0}образец голоса"),
            (22, "22\u{00a0}образца голоса"),
            (25, "25\u{00a0}образцов голоса"),
        ]
        for (count, expected) in sampleCases {
            let actual = voiceSampleCount(count)
            XCTAssertEqual(actual, expected)
            XCTAssertFalse(actual.contains("обр."))
        }
        XCTAssertEqual(voiceSampleCount(0, capitalizedWhenEmpty: true), "Без образцов голоса")
        XCTAssertEqual(voiceProfileStatsSubtitle(meetings: 5, sampleCount: 4), "5\u{00a0}встреч\u{00a0}· 4\u{00a0}образца голоса")
        XCTAssertEqual(voiceProfileStatsSubtitle(meetings: 2, sampleCount: 0), "2\u{00a0}встречи\u{00a0}· без образцов голоса")
        XCTAssertEqual(voiceProfileStatsSubtitle(meetings: 0, sampleCount: 4), "4\u{00a0}образца голоса")
        XCTAssertEqual(voiceProfileStatsSubtitle(meetings: 0, sampleCount: 0), "Без образцов голоса")
    }

    func testVoiceSampleDateFormatMatchesSidebarRelativeAndLongMonthLabels() throws {
        let calendar = try makeCalendar()
        let now = try date(2026, 11, 12, 18, 0, in: calendar)
        let today = try date(2026, 11, 12, 14, 30, in: calendar)
        let yesterday = try date(2026, 11, 11, 14, 30, in: calendar)
        let earlierThisYear = try date(2026, 11, 5, 14, 30, in: calendar)
        let lastYear = try date(2025, 11, 5, 14, 30, in: calendar)

        XCTAssertEqual(meetingDateLabel(today, now: now, calendar: calendar), "Сегодня в\u{00a0}14:30")
        XCTAssertEqual(meetingDateLabel(yesterday, now: now, calendar: calendar), "Вчера в\u{00a0}14:30")
        XCTAssertEqual(meetingDateLabel(earlierThisYear, now: now, calendar: calendar), "5\u{00a0}ноября в\u{00a0}14:30")
        XCTAssertEqual(meetingDateLabel(lastYear, now: now, calendar: calendar), "5\u{00a0}ноября 2025\u{202f}г. в\u{00a0}14:30")
    }
}

final class InterfaceTypographyRegressionTests: XCTestCase {
    func testScreenTypographyBindsShortWordsDatesAndUnitsWithoutChangingCode() {
        XCTAssertEqual(typographicText("В папку отправляется текст для встречи"),
                       "В\u{00a0}папку отправляется текст для\u{00a0}встречи")
        XCTAssertEqual(typographicText("3 ноября · 45 секунд · 16 кГц · 25%"),
                       "3\u{00a0}ноября · 45\u{00a0}секунд · 16\u{00a0}кГц · 25%")
        XCTAssertEqual(typographicText("команда\nи результат"), "команда\nи\u{00a0}результат")
        XCTAssertEqual(typographicText("https://example.com/a/b?x=1"), "https://example.com/a/b?x=1")
        XCTAssertEqual(typographicText("https://example.com/a?x=25%20"), "https://example.com/a?x=25%20")
        let text = "А в папку для записи — через 45 секунд"
        XCTAssertEqual(typographicText(typographicText(text)), typographicText(text))
    }

    func testTypographyBindsShortWordsWithoutBreakingParagraphs() {
        XCTAssertEqual(typographicText("а в четверг"), "а\u{00a0}в\u{00a0}четверг")
        XCTAssertEqual(typographicText("Привет.\nСледующая строка"), "Привет.\nСледующая строка")
    }

    func testScreenTypographyKeepsPercentagesCompactWithoutChangingCurrency() {
        let text = "75% · 75 % · 75\u{00a0}% · 75\u{202f}% · 12,5 % · 12.5\u{202f}% · 50 ₽"
        XCTAssertEqual(typographicText(text), "75% · 75% · 75% · 75% · 12,5% · 12.5% · 50\u{00a0}₽")
    }

    func testScreenTypographySeparatesAWordFromADollarPrice() {
        XCTAssertEqual(typographicText("Купили за$37, позже за$12.50."),
                       "Купили за\u{00a0}$37, позже за\u{00a0}$12.50.")
        XCTAssertEqual(typographicText("От$5 до$20, по$7 за штуку."),
                       "От\u{00a0}$5 до\u{00a0}$20, по\u{00a0}$7 за\u{00a0}штуку.")
        XCTAssertEqual(typographicText("«За$37»"), "«За\u{00a0}$37»")
        XCTAssertEqual(typographicText("Купили за\u{00a0}$37."), "Купили за\u{00a0}$37.")
    }

    func testScreenTypographyLeavesDollarSignsInPathsURLsAndCode() {
        for value in ["/tmp/за$37", "за$37.txt", "https://example.com/за$37?q=37",
                      "https://example.com/?q=за$37", "цена$37", "`echo за$37 test`"] {
            XCTAssertEqual(typographicText(value), value)
        }
    }

    func testDisplayCapitalizesFirstLetterWithoutChangingTheRest() {
        let examples = [
            ("онлайн транспорт то никакая", "Онлайн транспорт то никакая"),
            ("  «сразу же» iPhone", "  «Сразу же» iPhone"),
            ("123 test", "123 Test"),
            ("Уже готово", "Уже готово"),
            ("...", "..."),
            ("", "")
        ]
        for (original, expected) in examples {
            let segment = TranscriptSegment(start: 0, end: 1, speaker: "Я", text: original)
            XCTAssertEqual(segment.displayText, expected)
            XCTAssertEqual(segment.text, original)
        }
    }
}

final class InterfaceSearchRegressionTests: XCTestCase {
    private func highlightedParts(in value: String, query: String,
                                  file: StaticString = #filePath, line: UInt = #line) -> [String] {
        let ranges = transcriptSearchRanges(in: value, query: query)
        let attributed = AttributedString(value)
        var previousEnd = 0
        var parts: [String] = []
        for range in ranges {
            XCTAssertGreaterThan(range.length, 0, file: file, line: line)
            XCTAssertGreaterThanOrEqual(range.location, previousEnd, file: file, line: line)
            XCTAssertLessThanOrEqual(NSMaxRange(range), (value as NSString).length, file: file, line: line)
            // ScreenTypography converts these exact UTF-16 ranges to attributed runs.
            if let textRange = Range(range, in: value) {
                XCTAssertNotNil(Range(textRange, in: attributed), file: file, line: line)
                parts.append(String(value[textRange]))
            } else {
                XCTFail("Search range splits a displayed character: \(range)", file: file, line: line)
            }
            previousEnd = NSMaxRange(range)
        }
        return parts
    }

    func testDictionaryHighlightsKeepUnicodeOffsetsAndAbbreviationEndings() {
        let text = "👩🏽‍💻 ЛПР'ов, лпр'ом и ЛПР'ы"
        XCTAssertEqual(highlightedParts(in: text, query: "лпр"), ["ЛПР", "лпр", "ЛПР"])
        XCTAssertEqual(highlightedParts(in: text, query: "ЛПР'ом"), ["лпр'ом"])
        XCTAssertEqual(transcriptSearchRanges(in: text, query: "лпр").first?.location,
                       ("👩🏽‍💻 " as NSString).length)
    }

    func testTechnicalDictionaryQueriesAreLiteralRatherThanRegularExpressions() {
        let text = "C++, c++, .NET, xNET, API [v2], API v2, A.B"
        XCTAssertEqual(highlightedParts(in: text, query: "C++"), ["C++", "c++"])
        XCTAssertEqual(highlightedParts(in: text, query: ".NET"), [".NET"])
        XCTAssertEqual(highlightedParts(in: text, query: "API [v2]"), ["API [v2]"])
        XCTAssertTrue(highlightedParts(in: text, query: "A.*B").isEmpty)
    }

    func testHighlightsUseDisplayedOffsetsAfterTypographyChangesTheLength() {
        let raw = "👩🏽‍💻 75 % API и API"
        let displayed = typographicText(raw)
        XCTAssertNotEqual((raw as NSString).length, (displayed as NSString).length)
        XCTAssertEqual(highlightedParts(in: displayed, query: "api"), ["API", "API"])
        XCTAssertEqual(highlightedParts(in: displayed, query: "и API"), ["и\u{00a0}API"])
        XCTAssertEqual(transcriptSearchRanges(in: displayed, query: "API").first?.location,
                       ("👩🏽‍💻 75% " as NSString).length)

        let moscow = typographicText("Я в Москве, а в Москве ещё снег")
        XCTAssertEqual(highlightedParts(in: moscow, query: "в Москве"), ["в\u{00a0}Москве", "в\u{00a0}Москве"])
        XCTAssertEqual(highlightedParts(in: "Я в Москве", query: "в\u{00a0}Москве"), ["в Москве"])
    }

    func testTranscriptSearchMatchesAcrossTypographicSpacesAndEmojiOffsets() {
        let emojiText = "😀 Смерцы, СМЕРЦЫ и смерцы"
        XCTAssertEqual(highlightedParts(in: emojiText, query: "смер"), ["Смер", "СМЕР", "смер"])
        XCTAssertEqual(transcriptSearchRanges(in: emojiText, query: "смер").first?.location, 3)
        XCTAssertEqual(transcriptSearchRanges(in: "Я в Москве", query: "в\u{00a0}Москве").count, 1)
        XCTAssertEqual(transcriptSearchRanges(in: "Спикер 1", query: "СПИКЕР"), [NSRange(location: 0, length: 6)])
    }

    func testAdjacentMatchesRemainSeparateAndEmptyOrMissingQueriesReturnNoRanges() {
        let text = "APIAPI API"
        XCTAssertEqual(highlightedParts(in: text, query: "API"), ["API", "API", "API"])
        XCTAssertTrue(highlightedParts(in: text, query: "не найдено").isEmpty)
        XCTAssertTrue(highlightedParts(in: text, query: "").isEmpty)
        XCTAssertEqual(highlightedParts(in: text, query: "apiapi"), ["APIAPI"])
    }
}

final class InterfaceVoiceDraftRegressionTests: XCTestCase {
    func testReloadedSelectedFragmentRetainsEvenAnEmptyUnsavedName() throws {
        var selected = TranscriptSegment(start: 0, end: 4, speaker: "Голос 1", text: "Тестовая реплика")
        // A background update/reload can replace the struct while playback reselects its ID.
        selected.speaker = "Анна"
        let reloaded = try JSONDecoder().decode(TranscriptSegment.self, from: JSONEncoder().encode(selected))
        for draft in ["", "  ", "Анна Петрова", "Новое имя 👩🏽‍💻"] {
            XCTAssertEqual(voiceNameForSelection(currentSpeaker: selected.speaker, currentName: draft, segment: reloaded), draft)
        }
    }

    func testChoosingAnotherFragmentOfTheSameSpeakerRetainsUnappliedNameAndSwitchesForDifferentSpeaker() {
        let first = TranscriptSegment(start: 0, end: 4, speaker: "Голос 1", text: "Первая реплика")
        let second = TranscriptSegment(start: 8, end: 12, speaker: "Голос 1", text: "Другая реплика")
        let other = TranscriptSegment(start: 14, end: 18, speaker: "Спикер 2", text: "Чужая реплика")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(voiceNameForSelection(currentSpeaker: first.speaker, currentName: "Черновик имени", segment: second),
                       "Черновик имени")
        XCTAssertEqual(voiceNameForSelection(currentSpeaker: first.speaker, currentName: "Черновик имени", segment: other),
                       "Спикер 2")
        XCTAssertEqual(voiceNameForSelection(currentSpeaker: nil, currentName: "", segment: first),
                       "Голос 1")
    }

    func testRenamingToAnExistingParticipantMergesGroupsAtTheEarliestFragment() throws {
        var first = TranscriptSegment(start: 0, end: 4, speaker: "Голос 1", text: "Первая реплика")
        let other = TranscriptSegment(start: 5, end: 9, speaker: "Борис", text: "Ответ")
        let existing = TranscriptSegment(start: 10, end: 14, speaker: "Анна", text: "Продолжение")
        var later = TranscriptSegment(start: 15, end: 19, speaker: "Голос 1", text: "Ещё реплика")
        first.speaker = "Анна"
        later.speaker = "Анна"
        let reloaded = try JSONDecoder().decode([TranscriptSegment].self,
                                               from: JSONEncoder().encode([first, other, existing, later]))
        let anchors = voiceGroupAnchors(in: reloaded)
        XCTAssertEqual(anchors.map(\.id), [first.id, other.id])
        XCTAssertEqual(anchors.map(\.speaker), ["Анна", "Борис"])
        XCTAssertEqual(voiceSamples(for: "Анна", in: reloaded).map(\.id), [first.id, existing.id])
    }

    func testVoiceNameSuggestionsCombineSavedAndMeetingNamesWithoutCaseDuplicates() {
        XCTAssertEqual(
            voiceNameSuggestions(query: "артем",
                                 meetingNames: ["артём Смирнов", "Артём Петров", "Спикер 1"],
                                 savedNames: ["Артём Смирнов", "МАРТА"]),
            ["Артём Смирнов", "Артём Петров"]
        )
        XCTAssertEqual(
            voiceNameSuggestions(query: " СМИР", meetingNames: [], savedNames: ["Артём Смирнов", "Анна"]),
            ["Артём Смирнов"]
        )
        XCTAssertTrue(voiceNameSuggestions(query: "  ", meetingNames: ["Артём"], savedNames: []).isEmpty)
        XCTAssertTrue(voiceNameSuggestions(query: "Артём", meetingNames: [], savedNames: ["Артём"]).isEmpty)
    }

    func testVoiceNameSuggestionsMatchPrefixesOfAnyNameWord() {
        let savedNames = ["Денис Петров", "Наталья Иванова"]
        let meetingNames = ["Лидия Смирнова", "Анна-Мария Петровна"]
        XCTAssertEqual(voiceNameSuggestions(query: "И", meetingNames: meetingNames, savedNames: savedNames),
                       ["Наталья Иванова"])
        XCTAssertEqual(voiceNameSuggestions(query: "ива нат", meetingNames: meetingNames, savedNames: savedNames),
                       ["Наталья Иванова"])
        XCTAssertEqual(voiceNameSuggestions(query: "мар петр", meetingNames: meetingNames, savedNames: savedNames),
                       ["Анна-Мария Петровна"])
        XCTAssertTrue(voiceNameSuggestions(query: "нат ван", meetingNames: meetingNames, savedNames: savedNames).isEmpty)
    }
}

// REC-01/02 and DATA-04: these are the decisions used by MeetingView itself.
// They do not assert that a referenced file exists or that a player can decode it.
final class MeetingPresentationRegressionTests: XCTestCase {
    private func makeMeeting(status: MeetingStatus, hasText: Bool = false) -> Meeting {
        var meeting = Meeting(title: "Синтетическая встреча", source: "Тестовое аудио")
        meeting.status = status
        meeting.audioFiles = ["test-mic.caf"]
        if hasText {
            meeting.segments = [TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Проверка интерфейса")]
        }
        return meeting
    }

    func testSavedMeetingStatesExposeOnlyTheirApplicableControls() {
        typealias Scenario = (name: String, status: MeetingStatus, hasText: Bool, queued: Bool,
                              processing: Bool, tools: Bool, automaticPlayer: Bool, statusVisible: Bool)
        let cases: [Scenario] = [
            ("recorded, no text", .recorded, false, false, false, false, true, false),
            ("recorded, draft", .recorded, true, false, false, false, false, false),
            ("failed, no text", .failed, false, false, false, false, true, false),
            ("failed, draft", .failed, true, false, false, false, false, true),
            ("queued, no text", .recorded, false, true, false, false, true, true),
            ("queued, old ready text", .ready, true, true, false, false, false, true),
            ("processing, no text", .processing, false, false, true, false, true, true),
            ("processing, draft", .processing, true, false, true, false, false, true),
            ("ready, no text", .ready, false, false, false, true, false, false),
            ("ready, text", .ready, true, false, false, true, false, false)
        ]
        for scenario in cases {
            let meeting = makeMeeting(status: scenario.status, hasText: scenario.hasText)
            let presentation = MeetingPresentation(
                meeting: meeting, recordingID: nil, savingID: nil,
                processingID: scenario.processing ? meeting.id : nil, isQueued: scenario.queued)
            XCTAssertFalse(presentation.isRecording, scenario.name)
            XCTAssertFalse(presentation.isSaving, scenario.name)
            XCTAssertEqual(presentation.isQueued, scenario.queued, scenario.name)
            XCTAssertEqual(presentation.isTranscribing, scenario.processing, scenario.name)
            XCTAssertEqual(presentation.showsTranscriptTools, scenario.tools, scenario.name)
            XCTAssertEqual(presentation.showsAutomaticPlayer, scenario.automaticPlayer, scenario.name)
            XCTAssertEqual(presentation.showsTranscriptStatus, scenario.statusVisible, scenario.name)
            XCTAssertTrue(presentation.allowsSavedAudio, scenario.name)
        }
    }

    func testRecordingAndSavingHideSavedAudioAndToolsEvenIfTheOldStatusWasReady() {
        for status in [MeetingStatus.recorded, .processing, .ready, .failed] {
            for hasText in [false, true] {
                let meeting = makeMeeting(status: status, hasText: hasText)
                let recording = MeetingPresentation(meeting: meeting, recordingID: meeting.id,
                                                    savingID: nil, processingID: nil, isQueued: false)
                XCTAssertTrue(recording.isRecording)
                XCTAssertFalse(recording.allowsSavedAudio, "recording \(status), text: \(hasText)")
                XCTAssertFalse(recording.showsTranscriptTools, "recording \(status), text: \(hasText)")

                let saving = MeetingPresentation(meeting: meeting, recordingID: nil,
                                                 savingID: meeting.id, processingID: nil, isQueued: false)
                XCTAssertTrue(saving.isSaving)
                XCTAssertFalse(saving.allowsSavedAudio, "saving \(status), text: \(hasText)")
                XCTAssertFalse(saving.showsTranscriptTools, "saving \(status), text: \(hasText)")
                XCTAssertTrue(saving.showsTranscriptStatus, "saving \(status), text: \(hasText)")
            }
        }
    }

    func testWorkOnAnotherRecordingDoesNotHideTheSelectedMeetingControls() {
        let otherID = UUID()
        for status in [MeetingStatus.recorded, .processing, .ready, .failed] {
            let meeting = makeMeeting(status: status, hasText: true)
            let idle = MeetingPresentation(meeting: meeting, recordingID: nil, savingID: nil,
                                           processingID: nil, isQueued: false)
            let otherWork = MeetingPresentation(meeting: meeting, recordingID: otherID, savingID: otherID,
                                                processingID: otherID, isQueued: false)
            XCTAssertEqual(otherWork, idle, "Selected meeting status: \(status)")
            XCTAssertTrue(otherWork.allowsSavedAudio)
            XCTAssertFalse(otherWork.isTranscribing)
        }
    }

    func testRecordingSavingQueueProcessingAndReadyTransition() {
        var meeting = makeMeeting(status: .recorded)
        var recordingID: UUID? = meeting.id
        var savingID: UUID? = nil
        var processingID: UUID? = nil
        var queued = false
        func current() -> MeetingPresentation {
            MeetingPresentation(meeting: meeting, recordingID: recordingID, savingID: savingID,
                                processingID: processingID, isQueued: queued)
        }

        XCTAssertTrue(current().isRecording)
        XCTAssertFalse(current().showsTranscriptTools)
        XCTAssertFalse(current().allowsSavedAudio)

        recordingID = nil
        savingID = meeting.id
        XCTAssertTrue(current().isSaving)
        XCTAssertTrue(current().showsTranscriptStatus)
        XCTAssertFalse(current().showsTranscriptTools)
        XCTAssertFalse(current().allowsSavedAudio)

        savingID = nil
        queued = true
        XCTAssertTrue(current().isQueued)
        XCTAssertTrue(current().showsTranscriptStatus)
        XCTAssertTrue(current().allowsSavedAudio)
        XCTAssertFalse(current().showsTranscriptTools)

        queued = false
        processingID = meeting.id
        meeting.status = .processing
        XCTAssertTrue(current().isTranscribing)
        XCTAssertTrue(current().showsTranscriptStatus)
        XCTAssertTrue(current().allowsSavedAudio)
        XCTAssertFalse(current().showsTranscriptTools)

        processingID = nil
        meeting.status = .ready
        meeting.segments = [TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Готовый результат")]
        XCTAssertTrue(current().showsTranscriptTools)
        XCTAssertTrue(current().allowsSavedAudio)
        XCTAssertFalse(current().showsAutomaticPlayer)
        XCTAssertFalse(current().showsTranscriptStatus)
    }

    func testInterruptionKeepsSavedAudioReachableWithAndWithoutADraft() {
        for hasText in [false, true] {
            var meeting = makeMeeting(status: .processing, hasText: hasText)
            let active = MeetingPresentation(meeting: meeting, recordingID: nil, savingID: nil,
                                             processingID: meeting.id, isQueued: false)
            XCTAssertTrue(active.isTranscribing)

            meeting.status = .failed
            meeting.error = "Обработка остановлена. Аудио сохранено."
            let interrupted = MeetingPresentation(meeting: meeting, recordingID: nil, savingID: nil,
                                                  processingID: nil, isQueued: false)
            XCTAssertFalse(interrupted.isTranscribing)
            XCTAssertFalse(interrupted.showsTranscriptTools)
            XCTAssertTrue(interrupted.allowsSavedAudio)
            XCTAssertEqual(interrupted.showsAutomaticPlayer, !hasText)
            XCTAssertEqual(interrupted.showsTranscriptStatus, hasText)
        }
    }

    func testProcessingIdentityAloneDoesNotMakeACompletedMeetingLookBusy() {
        let meeting = makeMeeting(status: .ready, hasText: true)
        let presentation = MeetingPresentation(meeting: meeting, recordingID: nil, savingID: nil,
                                               processingID: meeting.id, isQueued: false)
        XCTAssertFalse(presentation.isTranscribing)
        XCTAssertFalse(presentation.showsTranscriptStatus)
        XCTAssertTrue(presentation.showsTranscriptTools)
        XCTAssertTrue(presentation.allowsSavedAudio)
    }

    func testPausedLiveRecordingPreservesStatusWhenAnotherMeetingProcesses() {
        let active = makeMeeting(status: .processing, hasText: false)
        let other = makeMeeting(status: .processing, hasText: true)

        for processingID in [active.id, nil, other.id] as [UUID?] {
            let presentation = MeetingPresentation(
                meeting: active,
                recordingID: active.id,
                savingID: nil,
                processingID: processingID,
                isQueued: false,
                isLivePaused: true
            )
            XCTAssertTrue(presentation.isLivePaused)
            XCTAssertTrue(presentation.showsTranscriptStatus)
            XCTAssertFalse(presentation.showsTranscriptTools)
            XCTAssertFalse(presentation.allowsSavedAudio)
        }

        let queuedWhilePaused = MeetingPresentation(
            meeting: active,
            recordingID: active.id,
            savingID: nil,
            processingID: other.id,
            isQueued: true,
            isLivePaused: true
        )
        XCTAssertTrue(queuedWhilePaused.isQueued)
        XCTAssertFalse(queuedWhilePaused.isLivePaused)
        XCTAssertTrue(queuedWhilePaused.showsTranscriptStatus)

        let otherPresentation = MeetingPresentation(
            meeting: other,
            recordingID: active.id,
            savingID: nil,
            processingID: other.id,
            isQueued: false,
            isLivePaused: true
        )
        XCTAssertFalse(otherPresentation.isLivePaused)
        XCTAssertTrue(otherPresentation.isTranscribing)
        XCTAssertTrue(otherPresentation.showsTranscriptStatus)
    }
}

final class QuitBlockerTests: XCTestCase {
    func testEvaluateHandlesIdleRecordingSavingProcessingAndStaleReadyStates() {
        let recordingID = UUID()
        let savingID = UUID()
        let processingID = UUID()
        let missingID = UUID()

        let titles: [UUID: String] = [
            recordingID: "Текущая запись",
            savingID: "Сохранённая запись",
            processingID: "Планы на неделю"
        ]
        var statuses: [UUID: MeetingStatus] = [
            recordingID: .recorded,
            savingID: .recorded,
            processingID: .processing
        ]

        XCTAssertNil(QuitBlocker.evaluate(
            recording: false,
            starting: false,
            recordingMeetingID: nil,
            savingMeetingID: nil,
            processingID: nil,
            isStoppingProcessing: false,
            meetingTitle: { titles[$0] },
            meetingStatus: { statuses[$0] }
        ))

        XCTAssertEqual(
            QuitBlocker.evaluate(
                recording: true,
                starting: true,
                recordingMeetingID: recordingID,
                savingMeetingID: savingID,
                processingID: processingID,
                isStoppingProcessing: false,
                meetingTitle: { titles[$0] },
                meetingStatus: { statuses[$0] }
            ),
            .recording(meetingID: recordingID, title: "Текущая запись")
        )

        XCTAssertEqual(
            QuitBlocker.evaluate(
                recording: false,
                starting: true,
                recordingMeetingID: recordingID,
                savingMeetingID: savingID,
                processingID: processingID,
                isStoppingProcessing: false,
                meetingTitle: { titles[$0] },
                meetingStatus: { statuses[$0] }
            ),
            .saving(meetingID: savingID, title: "Сохранённая запись")
        )

        XCTAssertEqual(
            QuitBlocker.evaluate(
                recording: false,
                starting: true,
                recordingMeetingID: recordingID,
                savingMeetingID: nil,
                processingID: nil,
                isStoppingProcessing: false,
                meetingTitle: { titles[$0] },
                meetingStatus: { statuses[$0] }
            ),
            .saving(meetingID: recordingID, title: "Текущая запись")
        )

        XCTAssertEqual(
            QuitBlocker.evaluate(
                recording: false,
                starting: false,
                recordingMeetingID: nil,
                savingMeetingID: nil,
                processingID: processingID,
                isStoppingProcessing: false,
                meetingTitle: { titles[$0] },
                meetingStatus: { statuses[$0] }
            ),
            .processing(meetingID: processingID, title: "Планы на неделю", isStopping: false)
        )

        XCTAssertEqual(
            QuitBlocker.evaluate(
                recording: false,
                starting: false,
                recordingMeetingID: nil,
                savingMeetingID: nil,
                processingID: processingID,
                isStoppingProcessing: true,
                meetingTitle: { titles[$0] },
                meetingStatus: { statuses[$0] }
            ),
            .processing(meetingID: processingID, title: "Планы на неделю", isStopping: true)
        )

        // Never trap the user on quit when the meeting is already finalized or missing.
        statuses[processingID] = .ready
        XCTAssertNil(QuitBlocker.evaluate(
            recording: false,
            starting: false,
            recordingMeetingID: nil,
            savingMeetingID: nil,
            processingID: processingID,
            isStoppingProcessing: false,
            meetingTitle: { titles[$0] },
            meetingStatus: { statuses[$0] }
        ))

        XCTAssertNil(QuitBlocker.evaluate(
            recording: false,
            starting: false,
            recordingMeetingID: nil,
            savingMeetingID: nil,
            processingID: missingID,
            isStoppingProcessing: false,
            meetingTitle: { titles[$0] },
            meetingStatus: { statuses[$0] }
        ))
    }

    func testMessagesMatchCopyAndSentencePunctuationRules() {
        let id = UUID()

        let recording = QuitBlocker.recording(meetingID: id, title: "Встреча").message
        XCTAssertEqual(recording, "Сначала завершите запись, чтобы сохранить аудио")
        XCTAssertFalse(recording.hasSuffix("."))

        let saving = QuitBlocker.saving(meetingID: id, title: "Встреча").message
        XCTAssertEqual(saving, "Подождите немного: запись ещё сохраняется")
        XCTAssertFalse(saving.hasSuffix("."))

        let namedProcessing = QuitBlocker.processing(meetingID: id, title: "  Планы на неделю  ", isStopping: false).message
        XCTAssertEqual(namedProcessing, "Сейчас расшифровывается «Планы на неделю». Остановите обработку, чтобы выйти без потери результата.")
        XCTAssertTrue(namedProcessing.hasSuffix("."))

        for emptyTitle in [nil, "", "   "] {
            let genericProcessing = QuitBlocker.processing(meetingID: id, title: emptyTitle, isStopping: false).message
            XCTAssertEqual(genericProcessing, "Сейчас идёт расшифровка встречи. Остановите обработку, чтобы выйти без потери результата.")
            XCTAssertTrue(genericProcessing.hasSuffix("."))
        }

        let namedStopping = QuitBlocker.processing(meetingID: id, title: "Планы на неделю", isStopping: true).message
        XCTAssertEqual(namedStopping, "Обработка «Планы на неделю» ещё останавливается. Можно подождать или закрыть Pisa сейчас — аудио сохранено.")
        XCTAssertTrue(namedStopping.hasSuffix("."))

        for emptyTitle in [nil, "", "   "] {
            let genericStopping = QuitBlocker.processing(meetingID: id, title: emptyTitle, isStopping: true).message
            XCTAssertEqual(genericStopping, "Обработка ещё останавливается. Можно подождать или закрыть Pisa сейчас — аудио сохранено.")
            XCTAssertTrue(genericStopping.hasSuffix("."))
        }
    }
}
