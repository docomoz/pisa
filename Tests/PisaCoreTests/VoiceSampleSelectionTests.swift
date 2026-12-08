import XCTest
@testable import PisaCore

final class VoiceSampleSelectionTests: XCTestCase {
    func testKeepsExplicitShortReplyAlongsideRankedPreviews() {
        let short = TranscriptSegment(start: 6, end: 7, speaker: "Анна", text: "Да")
        let early = TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Вопрос")
        let late = TranscriptSegment(start: 8, end: 16, speaker: "Анна", text: "Подробный ответ")
        let replies = [early, short, late]

        let ranked = voiceSamples(for: "Анна", in: replies)
        XCTAssertEqual(voicePreviews(ranked, including: short).map(\.id), [early.id, short.id, late.id])
        XCTAssertEqual(voicePreviews(ranked, including: nil).map(\.id), [early.id, late.id])
        XCTAssertEqual(voicePreviews(ranked, including: early).map(\.id), [early.id, late.id])
    }

    func testOpeningVoicesPrefersAutomaticSpeakerAndHonorsExplicitSpeaker() {
        let named = TranscriptSegment(start: 0, end: 8, speaker: "Анна", text: "Начинаем")
        let unidentified = TranscriptSegment(start: 8, end: 12, speaker: "Собеседники", text: "Реплика без разметки")
        let automatic = TranscriptSegment(start: 12, end: 16, speaker: "Спикер 2", text: "Предложение")
        let replies = [named, unidentified, automatic]

        XCTAssertEqual(voiceInitialSelection(for: .automatic, in: replies)?.id, automatic.id)
        XCTAssertEqual(voiceInitialSelection(for: .speaker("Анна"), in: replies)?.id, named.id)
        XCTAssertEqual(voiceInitialSelection(for: .speaker("Борис"), in: replies)?.id, automatic.id)
        XCTAssertEqual(voiceInitialSelection(for: .automatic, in: [unidentified, named])?.id, named.id)
    }

    func testOpeningExactReplyDoesNotSubstituteAnotherReplyForMissingID() {
        let short = TranscriptSegment(start: 0, end: 1, speaker: "Анна", text: "Да")
        let ranked = TranscriptSegment(start: 10, end: 18, speaker: "Анна", text: "Предложение")
        let replies = [short, ranked]

        XCTAssertEqual(voiceInitialSelection(for: .segment(short.id), in: replies)?.id, short.id)
        XCTAssertNil(voiceInitialSelection(for: .segment(UUID()), in: replies))
    }

    func testUnidentifiedSpeechDoesNotCreateAVoiceGroup() {
        let unidentified = TranscriptSegment(start: 0, end: 4, speaker: "Собеседники", text: "Обсудим сроки")
        let named = TranscriptSegment(start: 5, end: 8, speaker: "Анна", text: "Хорошо")
        let clustered = TranscriptSegment(start: 9, end: 12, speaker: "Голос 2", text: "Согласен")

        XCTAssertEqual(voiceGroupAnchors(in: [unidentified, named, clustered]).map(\.id), [named.id, clustered.id])
        XCTAssertTrue(voiceGroupAnchors(in: [unidentified]).isEmpty)
    }

    func testMeetingParticipantListExcludesFallbackButTranscriptKeepsTheLabel() {
        let unidentified = TranscriptSegment(start: 0, end: 4, speaker: "Собеседники", text: "Обсудим сроки")
        let named = TranscriptSegment(start: 5, end: 8, speaker: "Анна", text: "Хорошо")
        var meeting = Meeting(title: "Встреча", source: "Аудиофайл")
        meeting.segments = [unidentified, named]

        XCTAssertEqual(meeting.participantNames, ["Анна"])
        meeting.segments = [unidentified]
        XCTAssertTrue(meeting.participantNames.isEmpty)
        XCTAssertTrue(MarkdownExporter.render(meeting).contains("· Собеседники**\n\nОбсудим сроки"))
    }

    func testUnidentifiedSpeakerIsNotSuggestedAsAVoiceName() {
        XCTAssertEqual(
            voiceNameSuggestions(query: "со", meetingNames: ["Собеседники", "Софья"], savedNames: ["Собеседники"]),
            ["Софья"]
        )
    }

    func testRenamingAllRepliesKeepsTheVoiceGroupInPlace() {
        let first = TranscriptSegment(start: 0, end: 3, speaker: "Борис", text: "Первая реплика")
        var second = TranscriptSegment(start: 5, end: 8, speaker: "Голос 2", text: "Ответ")
        var later = TranscriptSegment(start: 10, end: 16, speaker: "Голос 2", text: "Продолжение ответа")
        let expectedIDs = [first.id, second.id]
        XCTAssertEqual(voiceGroupAnchors(in: [first, second, later]).map(\.id), expectedIDs)

        second.speaker = "Анна"
        later.speaker = "Анна"
        let renamed = voiceGroupAnchors(in: [first, second, later])
        XCTAssertEqual(renamed.map(\.id), expectedIDs)
        XCTAssertEqual(renamed.map(\.speaker), ["Борис", "Анна"])
    }

    func testSelectsOnlyTwoLongestFragmentsForTheRequestedSpeakerInTimeOrder() {
        let first = TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Первая реплика")
        let longest = TranscriptSegment(start: 30, end: 42, speaker: "Анна", text: "Длинная реплика")
        let secondLongest = TranscriptSegment(start: 10, end: 18, speaker: "Анна", text: "Другая длинная реплика")
        let otherSpeaker = TranscriptSegment(start: 50, end: 90, speaker: "Борис", text: "Другой голос")

        let selected = voiceSamples(for: "Анна", in: [first, longest, otherSpeaker, secondLongest])

        XCTAssertEqual(selected.map(\.id), [secondLongest.id, longest.id])
        XCTAssertEqual(selected, [secondLongest, longest])
    }

    func testDoesNotFillTheSecondSlotWithAShortInterjection() {
        let short = TranscriptSegment(start: 0, end: 1.9, speaker: "Анна", text: "Да")
        let usable = TranscriptSegment(start: 10, end: 12, speaker: "Анна", text: "Достаточно длинный образец")

        XCTAssertEqual(voiceSamples(for: "Анна", in: [short, usable]).map(\.id), [usable.id])
    }

    func testKeepsOneLongestFallbackWhenTheSpeakerHasOnlyShortFragments() {
        let brief = TranscriptSegment(start: 0, end: 0.4, speaker: "Анна", text: "Да")
        let longest = TranscriptSegment(start: 5, end: 6.5, speaker: "Анна", text: "Согласна")

        XCTAssertEqual(voiceSamples(for: "Анна", in: [brief, longest]).map(\.id), [longest.id])
    }

    func testEqualLengthFragmentsPreferEarlierSpeechAndKeepStableInputOrder() {
        let late = TranscriptSegment(start: 30, end: 35, speaker: "Анна", text: "Поздно")
        let early = TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Рано")
        let sameTime = TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "То же время")

        XCTAssertEqual(voiceSamples(for: "Анна", in: [late, early, sameTime]).map(\.id), [early.id, sameTime.id])
    }

    func testIgnoresInvalidTimeRangesAndHandlesMissingSpeaker() {
        let invalid = [
            TranscriptSegment(start: 1, end: 1, speaker: "Анна", text: "Пустой диапазон"),
            TranscriptSegment(start: 3, end: 2, speaker: "Анна", text: "Обратный диапазон"),
            TranscriptSegment(start: -1, end: 10, speaker: "Анна", text: "До начала записи"),
            TranscriptSegment(start: 0, end: .infinity, speaker: "Анна", text: "Некорректное время"),
            TranscriptSegment(start: .nan, end: 10, speaker: "Анна", text: "Некорректное начало")
        ]

        XCTAssertTrue(voiceSamples(for: "Анна", in: invalid).isEmpty)
        XCTAssertTrue(voiceSamples(for: "Борис", in: invalid).isEmpty)
    }
}

final class AutomaticVoiceSampleTests: XCTestCase {
    private func segment(_ start: Double, _ end: Double, speaker: String = "Анна", embedding: [Float]? = [1, 0]) -> TranscriptSegment {
        var segment = TranscriptSegment(start: start, end: end, speaker: speaker, text: "Содержательная реплика участника")
        segment.embedding = embedding
        return segment
    }
    private func meeting(_ segments: [TranscriptSegment]) -> Meeting {
        var meeting = Meeting(title: "Встреча", source: "Аудиофайл")
        meeting.audioFiles = ["speech.caf"]; meeting.segments = segments
        return meeting
    }
    func testDoesNotLearnUnselectedSpeechWhenSelectedReplyIsTooShort() {
        let clicked = segment(0, 1, embedding: nil), good = segment(10, 22)
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: meeting([clicked, good])))
    }
    func testCutsAwayOtherSpeakersAndUsesLongestRemainingInterval() throws {
        let clicked = segment(0, 14), other = segment(2, 4, speaker: "Борис")
        let result = try XCTUnwrap(automaticVoiceSample(for: clicked.id, in: meeting([clicked, other])))
        XCTAssertEqual(result.start, 4.15, accuracy: 0.001); XCTAssertEqual(result.end, 8)
    }
    func testOverlappingAndNestedInterruptionsLeaveNoUsableSample() {
        let clicked = segment(0, 10)
        let others = [segment(1, 5, speaker: "Борис"), segment(2, 3, speaker: "Вера"), segment(4, 9, speaker: "Глеб")]
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: meeting([clicked] + others)))
    }
    func testRetainsSelectedReplyWhenLongerReplyHasSameLabel() throws {
        let short = segment(0, 3), good = segment(20, 28, embedding: [0, 1])
        let other = segment(40, 60, speaker: "Борис")
        let result = try XCTUnwrap(automaticVoiceSample(for: short.id, in: meeting([short, other, good])))
        XCTAssertEqual(result.id, short.id); XCTAssertEqual(result.start, 0); XCTAssertEqual(result.end, 3)
        XCTAssertNil(result.embedding)
    }
    func testSelectionUsesFirstEightSecondsWithoutReusingOldEmbedding() throws {
        let clicked = segment(10, 22, embedding: nil)
        let result = try XCTUnwrap(automaticVoiceSample(for: clicked.id, in: meeting([clicked])))
        XCTAssertEqual(result.start, 10); XCTAssertEqual(result.end, 18)
        XCTAssertEqual(result.audioFile, "speech.caf")
        XCTAssertNil(result.embedding)
    }
    func testHonorsTrackOffsetAndRejectsUnavailableAudio() throws {
        let clicked = segment(6, 18)
        var value = meeting([clicked]); value.audioOffsets = ["speech.caf": 9]
        let result = try XCTUnwrap(automaticVoiceSample(for: clicked.id, in: value))
        XCTAssertEqual(result.start, 9); XCTAssertEqual(result.end, 14)
        value.audioOffsets = ["speech.caf": 13]
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: value))
        value.audioFiles = []
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: value))
    }
    func testRejectsMissingInvalidAndEmptySamples() {
        var empty = segment(0, 8); empty.text = " \n "
        var missingTrack = segment(10, 18); missingTrack.audioFile = "deleted.caf"
        let invalid = [empty, missingTrack, segment(-1, 10), segment(.nan, 8), segment(0, .infinity)]
        for clicked in invalid {
            XCTAssertNil(automaticVoiceSample(for: clicked.id, in: meeting([clicked])))
        }
        XCTAssertNil(automaticVoiceSample(for: UUID(), in: meeting([])))
    }
    func testUsesRealFileBoundsAndSkipsMissingFiles() throws {
        let clicked = segment(9, 40), fallback = segment(0, 3)
        var value = meeting([clicked, fallback]); value.audioOffsets = ["speech.caf": 0]
        let result = try XCTUnwrap(automaticVoiceSample(for: clicked.id, in: value, audioDurations: ["speech.caf": 11]))
        XCTAssertEqual(result.id, clicked.id)
        XCTAssertEqual(result.start, 9); XCTAssertEqual(result.end, 11)
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: value, audioDurations: ["speech.caf": 10]))
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: value, audioDurations: [:]))
        XCTAssertNil(automaticVoiceSample(for: clicked.id, in: value, audioDurations: ["speech.caf": .nan]))
    }
    func testKeepsSelectedReplyWhenBothAreExactlyTwoSeconds() throws {
        let later = segment(10, 12), earlier = segment(0, 2)
        let result = try XCTUnwrap(automaticVoiceSample(for: later.id, in: meeting([later, earlier])))
        XCTAssertEqual(result.id, later.id); XCTAssertEqual(result.start, 10); XCTAssertEqual(result.end, 12)
    }
}
