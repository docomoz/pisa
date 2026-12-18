import XCTest
import PDFKit
@testable import PisaCore

final class LocalizationTests: XCTestCase {
    func testSystemLanguageResolution() {
        XCTAssertEqual(AppInterfaceLanguage.system.resolved(preferredLanguages: ["ru-RU", "en-US"]), .russian)
        XCTAssertEqual(AppInterfaceLanguage.system.resolved(preferredLanguages: ["ru"]), .russian)
        XCTAssertEqual(AppInterfaceLanguage.system.resolved(preferredLanguages: ["en-US", "ru-RU"]), .english)
        XCTAssertEqual(AppInterfaceLanguage.system.resolved(preferredLanguages: ["de-DE", "en-GB"]), .english)
        XCTAssertEqual(AppInterfaceLanguage.system.resolved(preferredLanguages: []), .english)

        XCTAssertEqual(AppInterfaceLanguage.russian.resolved(preferredLanguages: ["en-US"]), .russian)
        XCTAssertEqual(AppInterfaceLanguage.english.resolved(preferredLanguages: ["ru-RU"]), .english)

        XCTAssertEqual(ResolvedInterfaceLanguage.russian.defaultMeetingLanguage, .russian)
        XCTAssertEqual(ResolvedInterfaceLanguage.english.defaultMeetingLanguage, .english)
    }

    func testLocalizedBundlesLoadAndTranslateCoreStrings() {
        XCTAssertNotNil(PisaL10n.lprojBundle(for: .russian), "ru.lproj bundle must load")
        XCTAssertNotNil(PisaL10n.lprojBundle(for: .english), "en.lproj bundle must load")

        XCTAssertEqual(PisaL10n.tr("Системный", language: .russian), "Системный")
        XCTAssertEqual(PisaL10n.tr("Системный", language: .english), "System")
        XCTAssertEqual(PisaL10n.tr("Русский", language: .english), "Russian")
        XCTAssertEqual(PisaL10n.tr("Английский", language: .english), "English")
        XCTAssertEqual(PisaL10n.tr("Расшифровываю аудио", language: .english), "Transcribing audio")

        XCTAssertEqual(
            PisaL10n.fmt("Файл %@ загрузился с ошибкой. Повторите загрузку.", language: .english, "model.bin"),
            "Failed to download model.bin. Please try again."
        )
    }

    func testSpeakerAndSourceDisplayLocalizationPreservesCanonicalStorage() {
        XCTAssertEqual(PisaL10n.displaySpeakerName("Я", language: .russian), "Я")
        XCTAssertEqual(PisaL10n.displaySpeakerName("Я", language: .english), "Me")
        XCTAssertEqual(PisaL10n.displaySpeakerName("Собеседники", language: .english), "Participants")
        XCTAssertEqual(PisaL10n.displaySpeakerName("Спикер 3", language: .english), "Speaker 3")
        XCTAssertEqual(PisaL10n.displaySpeakerName("Alex", language: .english), "Alex")
        XCTAssertEqual(PisaL10n.displaySpeakerName("Максим", language: .english), "Максим")

        XCTAssertEqual(PisaL10n.displaySource("Системный звук", language: .english), "System audio")
        XCTAssertEqual(PisaL10n.displaySource("Аудиофайл", language: .english), "Audio file")
        XCTAssertEqual(PisaL10n.displaySource("Zoom", language: .english), "Zoom")
    }

    func testEnglishFormattersPluralsAndDateGrouping() {
        PisaL10n.withLanguage(.english) {
            XCTAssertEqual(sidebarDuration(0), "0\u{00A0}min")
            XCTAssertEqual(sidebarDuration(3660), "1\u{00A0}hr\u{00A0}1\u{00A0}min")
            XCTAssertEqual(voiceMeetingCount(1), "1\u{00a0}meeting")
            XCTAssertEqual(voiceMeetingCount(3), "3\u{00a0}meetings")
            XCTAssertEqual(voiceSampleCount(0, capitalizedWhenEmpty: true), "No voice samples")
            XCTAssertEqual(voiceSampleCount(1), "1\u{00a0}voice sample")
            XCTAssertEqual(voiceSampleCount(2), "2\u{00a0}voice samples")
            XCTAssertEqual(PisaL10n.participantCount(1), "1\u{00a0}participant")
            XCTAssertEqual(PisaL10n.participantCount(3), "3\u{00a0}participants")
            XCTAssertEqual(meetingAudioSizeLabel(1_500_000_000), "1.5\u{00a0}GB")
            XCTAssertEqual(meetingAudioSizeLabel(42_000_000), "42\u{00a0}MB")

            let talk = SpeakerTalkTime(speaker: "Я", seconds: 42, segmentCount: 1, share: 0.5)
            XCTAssertEqual(talk.durationLabel, "42\u{00A0}s")

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let now = calendar.date(from: DateComponents(year: 2026, month: 4, day: 15, hour: 15, minute: 0))!
            var todayMeeting = Meeting(title: "Sync", source: "Zoom")
            todayMeeting.date = now
            let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
            var yesterdayMeeting = Meeting(title: "Retro", source: "Zoom")
            yesterdayMeeting.date = yesterday
            let older = calendar.date(from: DateComponents(year: 2025, month: 12, day: 5, hour: 10, minute: 0))!
            var olderMeeting = Meeting(title: "Old", source: "Zoom")
            olderMeeting.date = older

            let sections = SidebarDateGrouping.sections(
                for: [todayMeeting, yesterdayMeeting, olderMeeting],
                now: now,
                calendar: calendar
            )
            XCTAssertEqual(sections.map(\.title), ["TODAY", "YESTERDAY", "DECEMBER 2025"])
            XCTAssertTrue(meetingDateLabel(now, now: now, calendar: calendar).hasPrefix("Today at "))
            XCTAssertTrue(meetingDateLabel(yesterday, now: now, calendar: calendar).hasPrefix("Yesterday at "))

            let update = AppUpdatePresentation(phase: .downloading(version: "1.2.0"), isReady: true, canCheck: false, canInstallUpdate: false)
            XCTAssertEqual(update.settingsButtonTitle, "Downloading 1.2.0…")
            XCTAssertEqual(update.menuItemTitle, "Downloading Update 1.2.0…")

            XCTAssertEqual(TranscriptionStatus.title(fraction: 0.01), "Starting transcription")
            XCTAssertEqual(TranscriptionStatus.title(fraction: 0.5), "Transcribing audio")
            XCTAssertEqual(TranscriptionStatus.title(fraction: 0.9), "Finishing transcription")

            let mood = BrandMoodCatalog.mood(context: .ordinary, choose: { $0.first })
            XCTAssertEqual(mood.phrase, "feeling upbeat")

            XCTAssertEqual(VocabularyDictionary.Failure.empty.errorDescription, "Enter a word or name")
            XCTAssertEqual(
                ModelInstallError.http(503).errorDescription,
                "The model server returned error 503. Please try again later."
            )
        }
    }

    func testEnglishMarkdownAndPDFExports() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 4, day: 15, hour: 14, minute: 30))!
        var meeting = Meeting(title: "Product Review", source: "Системный звук")
        meeting.date = date
        meeting.duration = 3960
        meeting.notes = "Follow up on release"
        meeting.segments = [
            TranscriptSegment(start: 0, end: 10, speaker: "Я", text: "Let's check the metrics."),
            TranscriptSegment(start: 10, end: 20, speaker: "Спикер 1", text: "Looks solid."),
            TranscriptSegment(start: 20, end: 30, speaker: "Alex", text: "Ready to ship.")
        ]

        let markdown = MarkdownExporter.render(meeting, language: .english)
        XCTAssertTrue(markdown.contains("source: 'System audio'"))
        XCTAssertTrue(markdown.contains("  - 'Me'\n"))
        XCTAssertTrue(markdown.contains("  - 'Speaker 1'\n"))
        XCTAssertTrue(markdown.contains("Source: System audio · Duration: 1:06:00"))
        XCTAssertTrue(markdown.contains("## Notes"))
        XCTAssertTrue(markdown.contains("## Transcript"))
        XCTAssertTrue(markdown.contains("**00:00 · Me**"))
        XCTAssertTrue(markdown.contains("**00:10 · Speaker 1**"))

        let pdfData = PDFExporter.render(meeting, calendar: calendar, locale: Locale(identifier: "en_US"))
        let document = try XCTUnwrap(PDFDocument(data: pdfData))
        let pdfText = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(pdfText.contains("Meeting transcript"), "Expected English PDF header, got: \(pdfText)")
        XCTAssertTrue(pdfText.contains("April 15, 2026, 14:30"), "Expected English PDF date, got: \(pdfText)")
        XCTAssertTrue(pdfText.contains("1\u{00A0}hr\u{00A0}6\u{00A0}min") || pdfText.contains("1 hr 6 min"), "Expected English PDF duration, got: \(pdfText)")
        XCTAssertTrue(pdfText.contains("3\u{00A0}participants") || pdfText.contains("3 participants"), "Expected English participant count, got: \(pdfText)")
        XCTAssertTrue(pdfText.contains("Me"), "Expected localized speaker 'Me', got: \(pdfText)")
        XCTAssertTrue(pdfText.contains("Speaker 1"), "Expected localized speaker 'Speaker 1', got: \(pdfText)")
    }

    func testAutomaticTitleRecognitionWorksAcrossRussianAndEnglish() {
        let now = Date(timeIntervalSince1970: 1_776_263_400)
        PisaL10n.withLanguage(.english) {
            var meeting = Meeting(title: "", source: "Zoom")
            meeting.date = now
            meeting.title = meeting.defaultTitle
            XCTAssertTrue(meeting.title.hasPrefix("Call · "))
            XCTAssertTrue(meeting.hasAutomaticTitle)
        }
    }
}
