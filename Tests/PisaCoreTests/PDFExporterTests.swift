import CoreGraphics
import PDFKit
import PisaCore
import XCTest

final class PDFExporterTests: XCTestCase {
    private let ruLocale = Locale(identifier: "ru_RU")

    private func makeFixedCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = ruLocale
        calendar.timeZone = TimeZone(secondsFromGMT: 3 * 3600) ?? .current
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func normalizedText(_ page: PDFPage) -> String {
        (page.string ?? "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private func normalizedDocumentText(_ document: PDFDocument) -> String {
        (0..<document.pageCount)
            .compactMap { document.page(at: $0) }
            .map(normalizedText)
            .joined(separator: "\n")
    }

    func testRenderSinglePageContainsHeaderTitleMetadataDialogueAndFooter() throws {
        let calendar = makeFixedCalendar()
        var meeting = Meeting(title: "Синхронизация по архитектуре поиска", source: "Zoom")
        meeting.date = makeDate(year: 2026, month: 4, day: 15, hour: 14, minute: 30, calendar: calendar)
        meeting.duration = 3960 // 1 ч 6 мин
        meeting.segments = [
            TranscriptSegment(
                start: 0,
                end: 18,
                speaker: "Я",
                text: "давайте начнём с разбора индексации документов и сроков релиза"
            ),
            TranscriptSegment(
                start: 68,
                end: 95,
                speaker: "Артём",
                text: "по текущим замерам на 75% сценариев задержка не превышает 40 мс"
            ),
            TranscriptSegment(
                start: 3912,
                end: 3945,
                speaker: "Мария",
                text: "тогда фиксируем план на следующую неделю и готовим релизную сборку"
            ),
        ]

        let data = PDFExporter.render(meeting, calendar: calendar, locale: ruLocale)
        let document = try XCTUnwrap(PDFDocument(data: data))

        XCTAssertEqual(document.pageCount, 1)

        let page = try XCTUnwrap(document.page(at: 0))
        let bounds = page.bounds(for: .mediaBox)
        XCTAssertEqual(bounds.width, 595.28, accuracy: 0.5)
        XCTAssertEqual(bounds.height, 841.89, accuracy: 0.5)

        let attributes = try XCTUnwrap(document.documentAttributes)
        XCTAssertEqual(attributes[PDFDocumentAttribute.creatorAttribute] as? String, "Pisa")
        XCTAssertEqual(attributes[PDFDocumentAttribute.titleAttribute] as? String, meeting.title)
        XCTAssertNil(attributes[PDFDocumentAttribute.authorAttribute])

        let text = normalizedText(page)
        XCTAssertTrue(text.contains("Pisa"))
        XCTAssertTrue(text.contains("Расшифровка встречи"))
        XCTAssertTrue(text.contains("Синхронизация по архитектуре поиска"))
        XCTAssertTrue(text.contains("15 апреля 2026, 14:30"))
        XCTAssertTrue(text.contains("1 ч 6 мин"))
        XCTAssertTrue(text.contains("3 участника"))
        XCTAssertTrue(text.contains("Я"))
        XCTAssertTrue(text.contains("Артём"))
        XCTAssertTrue(text.contains("Мария"))
        XCTAssertTrue(text.contains("00:00"))
        XCTAssertTrue(text.contains("01:08"))
        XCTAssertTrue(text.contains("1:05:12"))
        XCTAssertTrue(text.contains("Давайте начнём с разбора индексации документов"))
        XCTAssertTrue(text.contains("По текущим замерам на 75% сценариев"))
        XCTAssertTrue(text.contains("Тогда фиксируем план на следующую неделю"))
        XCTAssertTrue(text.contains("1 / 1"))
    }

    func testRenderMultiPagePaginationAndContinuationHeader() throws {
        let calendar = makeFixedCalendar()
        var meeting = Meeting(title: "Квартальный обзор релизов платформы", source: "Google Meet")
        meeting.date = makeDate(year: 2026, month: 5, day: 20, hour: 11, minute: 0, calendar: calendar)
        meeting.duration = 2700

        let speakers = ["Я", "Елена", "Дмитрий"]
        meeting.segments = (1...45).map { index in
            let marker = String(format: "МАРКЕР%02d", index)
            let start = Double((index - 1) * 45)
            return TranscriptSegment(
                start: start,
                end: start + 40,
                speaker: speakers[(index - 1) % speakers.count],
                text: "\(marker): обсудили детали реализации модуля экспорта, проверили стабильность работы на длинных сессиях и уточнили требования к форматированию документов."
            )
        }

        let data = PDFExporter.render(meeting, calendar: calendar, locale: ruLocale)
        let document = try XCTUnwrap(PDFDocument(data: data))

        XCTAssertGreaterThanOrEqual(document.pageCount, 2)

        let page1 = try XCTUnwrap(document.page(at: 0))
        let page1Text = normalizedText(page1)
        XCTAssertTrue(page1Text.contains("Расшифровка встречи"))
        XCTAssertTrue(page1Text.contains("1 / \(document.pageCount)"))

        let page2 = try XCTUnwrap(document.page(at: 1))
        let page2Text = normalizedText(page2)
        XCTAssertTrue(page2Text.contains("Квартальный обзор релизов платформы"))
        XCTAssertTrue(page2Text.contains("2 / \(document.pageCount)"))

        let fullText = normalizedDocumentText(document)
        for index in 1...45 {
            let marker = String(format: "МАРКЕР%02d", index)
            XCTAssertTrue(fullText.contains(marker), "Missing segment marker \(marker) in PDF output")
        }
    }

    func testRenderVeryLongSingleSegmentSplitsAcrossPages() throws {
        let calendar = makeFixedCalendar()
        var meeting = Meeting(title: "Длинный монолог архитектора", source: "Микрофон")
        meeting.date = makeDate(year: 2026, month: 6, day: 3, hour: 16, minute: 15, calendar: calendar)
        meeting.duration = 1200

        let repeatedBody = Array(
            repeating: "Мы последовательно проверили конвейер распознавания, оценили нагрузку на память и зафиксировали параметры разбивки длинных реплик.",
            count: 60
        ).joined(separator: " ")
        let openingPhrase = "ОТКРЫТИЕМОНОЛОГА"
        let closingPhrase = "ЗАВЕРШЕНИЕМОНОЛОГА"

        meeting.segments = [
            TranscriptSegment(
                start: 12,
                end: 900,
                speaker: "Артём",
                text: "\(openingPhrase) \(repeatedBody) \(closingPhrase)"
            )
        ]

        let data = PDFExporter.render(meeting, calendar: calendar, locale: ruLocale)
        let document = try XCTUnwrap(PDFDocument(data: data))

        XCTAssertGreaterThanOrEqual(document.pageCount, 2)

        let firstPage = try XCTUnwrap(document.page(at: 0))
        let lastPage = try XCTUnwrap(document.page(at: document.pageCount - 1))
        let secondPage = try XCTUnwrap(document.page(at: 1))

        XCTAssertTrue(normalizedText(firstPage).contains(openingPhrase))
        XCTAssertTrue(normalizedText(lastPage).contains(closingPhrase))
        XCTAssertTrue(normalizedText(secondPage).contains("Артём"))
        XCTAssertTrue(normalizedText(lastPage).contains("\(document.pageCount) / \(document.pageCount)"))
    }

    func testRenderEmptyMeetingProducesValidSinglePage() throws {
        let calendar = makeFixedCalendar()
        var meeting = Meeting(title: "Пустая встреча", source: "Запись")
        meeting.date = makeDate(year: 2026, month: 7, day: 1, hour: 9, minute: 5, calendar: calendar)
        meeting.duration = 0
        meeting.segments = []

        let data = PDFExporter.render(meeting, calendar: calendar, locale: ruLocale)
        let document = try XCTUnwrap(PDFDocument(data: data))

        XCTAssertEqual(document.pageCount, 1)

        let page = try XCTUnwrap(document.page(at: 0))
        let text = normalizedText(page)
        XCTAssertTrue(text.contains("Pisa"))
        XCTAssertTrue(text.contains("Пустая встреча"))
        XCTAssertTrue(text.contains("1 / 1"))
    }
}
