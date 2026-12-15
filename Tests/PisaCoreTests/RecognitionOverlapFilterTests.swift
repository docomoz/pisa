import Darwin
import Foundation
import XCTest
@testable import PisaCore

final class RecognitionOverlapFilterTests: XCTestCase {
    private func makeSegment(
        start: Double,
        end: Double,
        speaker: String = TranscriptSegment.unidentifiedSpeaker,
        text: String,
        audioFile: String? = "meeting-remote.wav",
        mixed: Bool? = nil,
        embedding: [Float]? = nil
    ) -> TranscriptSegment {
        var segment = TranscriptSegment(start: start, end: end, speaker: speaker, text: text)
        segment.audioFile = audioFile
        segment.speakerEvidenceIsMixed = mixed
        segment.embedding = embedding
        return segment
    }

    func testDropsNestedUnclearAndEllipsisPlaceholdersOnSameTrack() {
        let parent = makeSegment(
            start: 10.0,
            end: 20.0,
            speaker: "Спикер 1",
            text: "Мы сегодня обсудили архитектуру нового сервиса и сроки запуска.",
            embedding: [0.1, 0.2]
        )
        let unclearChild = makeSegment(
            start: 12.0,
            end: 12.8,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Неразборчиво",
            mixed: true
        )
        let lowercaseUnclear = makeSegment(
            start: 14.0,
            end: 14.9,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "неразборчиво.",
            mixed: true
        )
        let ellipsisChild = makeSegment(
            start: 16.0,
            end: 17.0,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "…",
            mixed: true
        )

        let filtered = RecognitionOverlapFilter.filter([parent, unclearChild, lowercaseUnclear, ellipsisChild])
        XCTAssertEqual(filtered.map(\.id), [parent.id])
    }

    func testDropsNestedLexicalDuplicatesOnSameTrack() {
        let parent = makeSegment(
            start: 0.0,
            end: 18.0,
            speaker: "Спикер 1",
            text: "Когда ты про перестройку по эффективности говоришь, то есть это другая интерпретация, идейно, смотрите тут. Я был уверен, что ты сказал, Макс, про отчёты.",
            embedding: [0.1, 0.2]
        )
        let dup1 = makeSegment(start: 1.5, end: 2.3, text: "Про эффективность.", mixed: true)
        let dup2 = makeSegment(start: 4.0, end: 5.0, text: "Друга интерпретация.", mixed: true)
        let dup3 = makeSegment(start: 6.5, end: 7.2, text: "идейно", mixed: true)
        let dup4 = makeSegment(start: 8.5, end: 9.3, text: "Смотрите тут.", mixed: true)
        let dup5 = makeSegment(start: 10.0, end: 11.8, text: "Я был уверен, что ты сказал, Макс.", mixed: true)
        let dupYoAndTypo = makeSegment(start: 13.0, end: 14.0, text: "Отчеты перестройки", mixed: true)

        let filtered = RecognitionOverlapFilter.filter([parent, dup1, dup2, dup3, dup4, dup5, dupYoAndTypo])
        XCTAssertEqual(filtered.map(\.id), [parent.id])
    }

    func testPreservesRealSecondSpeakerBackchannelsAndSubstantiveInterjections() {
        let parent = makeSegment(
            start: 0.0,
            end: 14.0,
            speaker: "Спикер 1",
            text: "Ну это не так просто сделать, согласен ли ты с этим подходом?",
            embedding: [0.1, 0.2]
        )
        let agree = makeSegment(start: 2.0, end: 2.7, text: "Согласен", mixed: true)
        let yes = makeSegment(start: 4.0, end: 4.5, text: "Да", mixed: true)
        let uhHuh = makeSegment(start: 6.0, end: 6.6, text: "Угу", mixed: true)
        let substantive = makeSegment(start: 8.0, end: 9.4, text: "Подожди, это не так", mixed: true)

        let filtered = RecognitionOverlapFilter.filter([parent, agree, yes, uhHuh, substantive])
        XCTAssertEqual(filtered.map(\.id), [parent.id, agree.id, yes.id, uhHuh.id, substantive.id])
    }

    func testPreservesUnclearWhenDifferentTrackOrNotNestedOrConfirmedSpeaker() {
        let remoteParent = makeSegment(
            start: 10.0,
            end: 20.0,
            speaker: "Спикер 1",
            text: "Подробно разбираем квартальный отчёт.",
            audioFile: "meeting-remote.wav",
            embedding: [0.1, 0.2]
        )
        let micUnclear = makeSegment(
            start: 12.0,
            end: 12.9,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Неразборчиво",
            audioFile: "meeting-mic.wav",
            mixed: true
        )
        let otherImportedUnclear = makeSegment(
            start: 13.0,
            end: 13.8,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Неразборчиво",
            audioFile: "other-import.m4a",
            mixed: true
        )
        let partialOverlapUnclear = makeSegment(
            start: 19.5,
            end: 21.0,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Неразборчиво",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let confirmedSpeakerDuplicate = makeSegment(
            start: 14.0,
            end: 15.0,
            speaker: "Анна",
            text: "Квартальный отчёт",
            audioFile: "meeting-remote.wav",
            mixed: false,
            embedding: [0.3, 0.4]
        )

        let filtered = RecognitionOverlapFilter.filter([
            remoteParent,
            micUnclear,
            otherImportedUnclear,
            partialOverlapUnclear,
            confirmedSpeakerDuplicate,
        ])
        XCTAssertEqual(
            filtered.map(\.id),
            [remoteParent.id, micUnclear.id, otherImportedUnclear.id, partialOverlapUnclear.id, confirmedSpeakerDuplicate.id]
        )
    }

    func testPreservesUnclearWhenParentIsAlsoPlaceholder() {
        let unclearParent = makeSegment(
            start: 10.0,
            end: 18.0,
            speaker: "Собеседники",
            text: "Неразборчиво",
            audioFile: "meeting-remote.wav"
        )
        let unclearChild = makeSegment(
            start: 12.0,
            end: 12.8,
            speaker: "Собеседники",
            text: "Неразборчиво",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let filtered = RecognitionOverlapFilter.filter([unclearParent, unclearChild])
        XCTAssertEqual(filtered.map(\.id), [unclearParent.id, unclearChild.id])
    }

    func testDropsCrossTrackNetworkEchoAndPreservesRemoteReplies() {
        let micTurn = makeSegment(
            start: 747.44,
            end: 760.88,
            speaker: "Я",
            text: "Можем ли мы как-то посчитать на горизонте трёх лет",
            audioFile: "meeting-mic.wav"
        )
        let echoScrap = makeSegment(
            start: 747.92,
            end: 748.65,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Мо можем ли мы как?",
            audioFile: "meeting-remote.wav"
        )
        let laggedEndEcho = makeSegment(
            start: 760.30,
            end: 761.50,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "на горизонте трех лет",
            audioFile: "meeting-remote.wav"
        )
        let remoteReply1 = makeSegment(
            start: 750.0,
            end: 751.2,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Да, согласен",
            audioFile: "meeting-remote.wav"
        )
        let remoteReply2 = makeSegment(
            start: 753.0,
            end: 754.0,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Угу, понял",
            audioFile: "meeting-remote.wav"
        )
        let remoteDisagreement = makeSegment(
            start: 755.0,
            end: 756.4,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Подожди, это не так",
            audioFile: "meeting-remote.wav"
        )

        let filtered = RecognitionOverlapFilter.filter([
            micTurn,
            echoScrap,
            laggedEndEcho,
            remoteReply1,
            remoteReply2,
            remoteDisagreement,
        ])
        XCTAssertEqual(
            filtered.map(\.id),
            [micTurn.id, remoteReply1.id, remoteReply2.id, remoteDisagreement.id]
        )
    }

    func testEchoMatchesAgainstPrecedingLiveWindowSegments() {
        let precedingMic = makeSegment(
            start: 100.0,
            end: 106.0,
            speaker: "Я",
            text: "Мы хотим презентовать новый модуль на следующей неделе",
            audioFile: "orig-mic.wav"
        )
        let precedingRemoteParent = makeSegment(
            start: 98.0,
            end: 105.0,
            speaker: "Спикер 1",
            text: "Давайте посмотрим график релизов и нагрузки.",
            audioFile: "orig-remote.wav",
            embedding: [0.1, 0.2]
        )
        let currentEcho = makeSegment(
            start: 105.5,
            end: 106.7,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Пр презентовать",
            audioFile: "window-2-remote.caf"
        )
        let currentNestedUnclear = makeSegment(
            start: 102.0,
            end: 102.9,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Неразборчиво",
            audioFile: "window-2-remote.caf",
            mixed: true
        )
        let currentRealReply = makeSegment(
            start: 107.2,
            end: 108.5,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Хорошо, договорились",
            audioFile: "window-2-remote.caf"
        )

        let filtered = RecognitionOverlapFilter.filter(
            [currentEcho, currentNestedUnclear, currentRealReply],
            preceding: [precedingMic, precedingRemoteParent]
        )
        XCTAssertEqual(filtered.map(\.id), [currentRealReply.id])
    }

    func testPreservesLiveReplySharingWidelySeparatedWordsWithLongMicTurn() {
        let micTurn = makeSegment(
            start: 10.0,
            end: 25.0,
            speaker: "Я",
            text: "Давай сначала проверим метрики в отчёте, а потом уже сделаем выводы",
            audioFile: "meeting-mic.wav"
        )
        let remoteReply = makeSegment(
            start: 15.0,
            end: 16.1,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Давай сделаем.",
            audioFile: "meeting-remote.wav"
        )
        let fuzzyFirstWordReply = makeSegment(
            start: 18.0,
            end: 19.0,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Проверил метр",
            audioFile: "meeting-remote.wav"
        )

        let filtered = RecognitionOverlapFilter.filter([micTurn, remoteReply, fuzzyFirstWordReply])
        XCTAssertEqual(filtered.map(\.id), [micTurn.id, remoteReply.id, fuzzyFirstWordReply.id])
    }

    func testPreservesFunctionWordHeavyRepliesWithDifferentContentVerbAndDropsTruncatedEcho() {
        let micTurn1 = makeSegment(
            start: 10.0,
            end: 20.0,
            speaker: "Я",
            text: "Не, я вообще ничего не сниму с этого счёта сегодня",
            audioFile: "meeting-mic.wav"
        )
        let remoteReply1 = makeSegment(
            start: 11.0,
            end: 12.2,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Не, я вообще не знаю.",
            audioFile: "meeting-remote.wav"
        )
        let micTurn2 = makeSegment(
            start: 30.0,
            end: 36.0,
            speaker: "Я",
            text: "Мы туда также ездили на прошлой неделе",
            audioFile: "meeting-mic.wav"
        )
        let remoteReply2 = makeSegment(
            start: 31.0,
            end: 31.9,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Также есть.",
            audioFile: "meeting-remote.wav"
        )
        let micTurn3 = makeSegment(
            start: 50.0,
            end: 58.0,
            speaker: "Я",
            text: "Ну, во-первых, это надо проверить до релиза",
            audioFile: "meeting-mic.wav"
        )
        let truncatedEcho = makeSegment(
            start: 50.5,
            end: 51.6,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Ну, во-первых, это на.",
            audioFile: "meeting-remote.wav"
        )
        let micTurn4 = makeSegment(
            start: 70.0,
            end: 78.0,
            speaker: "Я",
            text: "Можем ли мы как-то посчитать бюджет заранее",
            audioFile: "meeting-mic.wav"
        )
        let stutterEcho = makeSegment(
            start: 70.6,
            end: 71.4,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Мо можем ли мы как?",
            audioFile: "meeting-remote.wav"
        )

        let filtered = RecognitionOverlapFilter.filter([
            micTurn1, remoteReply1,
            micTurn2, remoteReply2,
            micTurn3, truncatedEcho,
            micTurn4, stutterEcho,
        ])
        XCTAssertEqual(
            filtered.map(\.id),
            [micTurn1.id, remoteReply1.id, micTurn2.id, remoteReply2.id, micTurn3.id, micTurn4.id]
        )
    }

    func testPhaseBPhantomSegmentIDsSkipsMixedNestedScrapsOnly() {
        let cleanParent = makeSegment(
            start: 10.0,
            end: 20.0,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Мы перестраиваем процесс по эффективности в команде.",
            audioFile: "meeting-remote.wav",
            mixed: false,
            embedding: [0.2, 0.3]
        )
        let foreignScrap = makeSegment(
            start: 11.0,
            end: 11.8,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "α",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let longerForeignMixed = makeSegment(
            start: 12.0,
            end: 13.4,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Привет α как дела",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let duplicateScrap = makeSegment(
            start: 13.5,
            end: 14.5,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "По эффективности",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let backchannel = makeSegment(
            start: 15.0,
            end: 15.6,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Согласен",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let standaloneForeign = makeSegment(
            start: 25.0,
            end: 26.2,
            speaker: TranscriptSegment.unidentifiedSpeaker,
            text: "Привет α как дела",
            audioFile: "meeting-remote.wav",
            mixed: false
        )

        let droppedIDs = RecognitionOverlapFilter.phaseBPhantomSegmentIDs(in: [
            cleanParent, foreignScrap, longerForeignMixed, duplicateScrap, backchannel, standaloneForeign
        ])
        XCTAssertEqual(droppedIDs, Set([foreignScrap.id, duplicateScrap.id]))
    }

    func testMatchesDecomposedNFDAndPrecomposedNFCCyrillicEqually() {
        let nfcParent = makeSegment(
            start: 0.0,
            end: 12.0,
            speaker: "Спикер 1",
            text: "Обсудили майский расчёт и серьёзный бюджет команды.",
            audioFile: "meeting-remote.wav",
            embedding: [0.1, 0.2]
        )
        let nfdChild = makeSegment(
            start: 2.0,
            end: 3.1,
            text: "Маи\u{0306}скии\u{0306} расче\u{0308}т",
            audioFile: "meeting-remote.wav",
            mixed: true
        )
        let nfdParent = makeSegment(
            start: 20.0,
            end: 32.0,
            speaker: "Я",
            text: "И\u{0306}од и е\u{0308}лка на Маи\u{0306}скои\u{0306} площади в Москве",
            audioFile: "meeting-mic.wav"
        )
        let nfcEcho = makeSegment(
            start: 21.0,
            end: 22.0,
            text: "Майской площади",
            audioFile: "meeting-remote.wav"
        )
        let nfdUppercaseEcho = makeSegment(
            start: 24.0,
            end: 25.2,
            text: "И\u{0306}од и Е\u{0308}лка",
            audioFile: "meeting-remote.wav"
        )

        let filtered = RecognitionOverlapFilter.filter([
            nfcParent, nfdChild,
            nfdParent, nfcEcho, nfdUppercaseEcho,
        ])
        XCTAssertEqual(filtered.map(\.id), [nfcParent.id, nfdParent.id])
    }

    func testLinearScalingOnTwoThousandSegments() {
        let smallSegments = makeScalingSegments(pairCount: 250)
        let largeSegments = makeScalingSegments(pairCount: 1_000)
        XCTAssertEqual(smallSegments.count, 500)
        XCTAssertEqual(largeSegments.count, 2_000)

        var smallFilteredCount = 0
        var largeFilteredCount = 0
        let small = measureCPU {
            smallFilteredCount = RecognitionOverlapFilter.filter(smallSegments).count
        }
        let large = measureCPU {
            largeFilteredCount = RecognitionOverlapFilter.filter(largeSegments).count
        }
        XCTAssertEqual(smallFilteredCount, 250)
        XCTAssertEqual(largeFilteredCount, 1_000)

        // With 4x input growth, a linear O(S log S) sweep scales roughly 4x,
        // whereas an O(S^2) regression scales ~16x. Allow headroom for Debug CI hosts.
        let ratio = large / max(small, 0.001)
        let ratioLimit = 9.0
        let cpuLimit = 0.5
        let summary = String(
            format: "RecognitionOverlapFilter scaling CPU: 500 = %.6f s, 2000 = %.6f s, ratio = %.3fx (limits: %.2f s, %.1fx)",
            small, large, ratio, cpuLimit, ratioLimit
        )
        print(summary)
        XCTAssertLessThan(large, cpuLimit, summary)
        XCTAssertLessThanOrEqual(ratio, ratioLimit, summary)
    }

    private func makeScalingSegments(pairCount: Int) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        segments.reserveCapacity(pairCount * 2)
        for index in 0..<pairCount {
            let base = Double(index) * 7.2
            segments.append(makeSegment(
                start: base,
                end: base + 6.0,
                speaker: "Спикер 1",
                text: "Обсуждаем квартальный отчёт по эффективности новой команды разработки номер \(index).",
                audioFile: "meeting-remote.wav",
                embedding: [0.1, 0.2]
            ))
            let phantomText = index.isMultiple(of: 2) ? "Неразборчиво" : "По эффективности."
            segments.append(makeSegment(
                start: base + 1.5,
                end: base + 2.3,
                speaker: TranscriptSegment.unidentifiedSpeaker,
                text: phantomText,
                audioFile: "meeting-remote.wav",
                mixed: true
            ))
        }
        return segments
    }

    private func measureCPU(_ work: () -> Void) -> Double {
        work()
        let start = processCPUTime()
        work()
        return processCPUTime() - start
    }

    private func processCPUTime() -> Double {
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
}
