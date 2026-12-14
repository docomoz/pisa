import XCTest
@testable import PisaCore

final class RecognitionCropProjectionTests: XCTestCase {
    private func acoustic(_ text: String, stride: Double = 0.5) -> RecognitionAcousticResult {
        .init(text: text, words: RecognitionTimedWords.tokenRanges(in: text).enumerated().map { index, range in
            let start = 0.2 + Double(index) * stride
            return .init(text: String(text[range]), start: start, end: start + stride * 0.8)
        })
    }

    func testSpokenNumbersAndUnitsLeaveOnlyTheLexicalCrop() throws {
        let original = "Сегодня утром команда проверила 75% результатов затем согласовала бюджет за $37 после этого обсудила 25 предложений и подробно проверила старые планы перед общей встречей всей команды разработки"
        let heard = original.replacingOccurrences(of: "75%", with: "семьдесят пять процентов")
            .replacingOccurrences(of: "$37", with: "тридцать семь долларов")
            .replacingOccurrences(of: "25", with: "двадцать пять")
            .replacingOccurrences(of: "старые", with: "новые")
        let evidence = acoustic(heard)
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: evidence, duration: 20))
        XCTAssertEqual(windows.count, 1)
        let window = try XCTUnwrap(windows.first)
        XCTAssertEqual(String(original[window.sourceGapRange]), " старые ")
        XCTAssertLessThan(window.audioRange.upperBound - window.audioRange.lowerBound, 5)
        let changed = try XCTUnwrap(evidence.words.first { $0.text == "новые" })
        XCTAssertLessThanOrEqual(window.audioRange.lowerBound, changed.start)
        XCTAssertGreaterThanOrEqual(window.audioRange.upperBound, changed.end)
        XCTAssertEqual(FirstPassCrop.splice(original: original, windows: windows,
            cropOutputs: ["и подробно проверила новые планы перед общей"]),
            original.replacingOccurrences(of: "старые", with: "новые"))
        XCTAssertNil(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic(heard.replacingOccurrences(of: "новые", with: "старые")), duration: 20))
    }

    func testDifferentNumberRemainsAnAcousticDisagreement() throws {
        let original = "Сегодня утром команда подробно проверила 15 предложений и сверила результаты перед общей встречей всей команды"
        let evidence = acoustic(original.replacingOccurrences(of: "15", with: "пятьдесят"))
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: evidence, duration: 14))
        XCTAssertEqual(windows.count, 1)
        let window = try XCTUnwrap(windows.first)
        XCTAssertEqual(String(original[window.sourceGapRange]), " 15 ")
        let number = try XCTUnwrap(evidence.words.first { $0.text == "пятьдесят" })
        XCTAssertLessThanOrEqual(window.audioRange.lowerBound, number.start)
        XCTAssertGreaterThanOrEqual(window.audioRange.upperBound, number.end)
    }

    func testSpokenSpanMatchesExactValuesCasesGendersAndUnits() {
        let cases: [(String, String)] = [
            ("0", "ноль"), ("0", "нулём"), ("1", "одной"), ("2", "две"), ("2", "двумя"),
            ("3", "трёх"), ("4", "четырьмя"), ("5", "пятью"), ("6", "шестью"),
            ("7", "семью"), ("8", "восьмью"), ("9", "девяти"), ("10", "десяти"),
            ("11", "одиннадцати"), ("20", "двадцати"), ("30", "тридцати"), ("40", "сорока"),
            ("50", "пятидесяти"), ("60", "шестидесяти"), ("70", "семидесяти"),
            ("80", "восьмидесяти"), ("90", "девяноста"), ("100", "ста"), ("100", "сто"),
            ("25", "двадцать пять"), ("25", "двадцати пяти"), ("37", "тридцати семи"),
            ("75", "семидесяти пяти"), ("2026", "две тысячи двадцать шесть")
        ]
        for (digits, reading) in cases {
            let keys = ["до"] + reading.split(separator: " ").map(String.init) + ["встречи"]
            XCTAssertEqual(RecognitionNumberMagnitude.matchingSpokenSpan(forDigits: digits,
                trailingUnit: nil, in: keys, at: 1), keys.count - 2, reading)
        }
        for (digits, unit, reading) in [
            ("75", RecognitionNumberMagnitude.SpokenUnit.percent, "семьдесят пять процентов"),
            ("37", .dollar, "тридцать семь долларов"),
            ("75", .percent, "семидесяти пяти процентам")
        ] {
            let keys = reading.split(separator: " ").map(String.init)
            XCTAssertEqual(RecognitionNumberMagnitude.matchingSpokenSpan(forDigits: digits,
                trailingUnit: unit, in: keys, at: 0), 3)
            XCTAssertEqual(RecognitionNumberMagnitude.matchingSpokenSpan(forDigits: digits,
                trailingUnit: nil, in: keys, at: 0), 2)
        }
        for (digits, keys, index) in [
            ("15", ["пятьдесят"], 0), ("20", ["двадцать", "пять"], 0),
            ("5", ["двадцать", "пять"], 1), ("05", ["пять"], 0), ("5", [], 0)
        ] {
            XCTAssertNil(RecognitionNumberMagnitude.matchingSpokenSpan(forDigits: digits,
                trailingUnit: nil, in: keys, at: index))
        }
    }

    func testNumericLeftAnchorSplicesBothSpellingsAndPreservesRawEvidence() throws {
        for (source, output) in [("2", "две"), ("две", "2")] {
            let original = "Сегодня утром мы через \(source) старые планы подробно обсудили перед общей встречей всей команды"
            let heard = original.replacingOccurrences(of: "старые", with: "новые")
            let acousticText = source == "2" ? heard.replacingOccurrences(of: "2", with: "две") : heard
            let windows = try XCTUnwrap(FirstPassCrop.plan(original: original,
                canonicalAcoustic: acoustic(acousticText), duration: 14))
            XCTAssertEqual(windows.count, 1)
            XCTAssertEqual(windows.first?.anchors, .internalAnchors(left: ["через", source], right: ["планы", "подробно"]))
            let edit = try XCTUnwrap(FirstPassCrop.spliceWithEvidence(original: original, windows: windows,
                cropOutputs: ["мы через \(output) новые планы подробно обсудили"],
                normalizeOutput: { $0.replacingOccurrences(of: "новые", with: "обновлённые") }))
            XCTAssertEqual(edit.normalized, original.replacingOccurrences(of: "старые", with: "обновлённые"))
            XCTAssertEqual(edit.raw, heard)
            XCTAssertNil(FirstPassCrop.splice(original: original, windows: windows,
                cropOutputs: ["через \(output) новые планы подробно через \(output)"]))
        }
    }

    func testNumericRightAnchorAndSymbolUnitsKeepGapBoundaries() throws {
        for (source, spoken) in [("2", "две"), ("75%", "семьдесят пять процентов"), ("$37", "тридцать семь долларов")] {
            for left in [true, false] {
                let original = left
                    ? "Сегодня утром мы на \(source) старые планы подробно обсудили перед общей встречей всей команды"
                    : "Сегодня утром мы подробно старые на \(source) планы обсудили перед общей встречей всей команды"
                let heard = original.replacingOccurrences(of: source, with: spoken)
                    .replacingOccurrences(of: "старые", with: "новые")
                let windows = try XCTUnwrap(FirstPassCrop.plan(original: original,
                    canonicalAcoustic: acoustic(heard), duration: 16), original)
                XCTAssertEqual(windows.count, 1)
                XCTAssertEqual(String(original[try XCTUnwrap(windows.first).sourceGapRange]), " старые ")
                let edit = try XCTUnwrap(FirstPassCrop.spliceWithEvidence(original: original, windows: windows,
                    cropOutputs: [heard], normalizeOutput: { $0 }))
                XCTAssertEqual(edit.normalized, original.replacingOccurrences(of: "старые", with: "новые"))
                XCTAssertEqual(edit.raw, edit.normalized)
            }
        }
    }

    func testNumericAnchorsProjectRawBoundariesAcrossNumberNormalization() throws {
        let original = "Сегодня утром мы на 75% старые планы подробно обсудили перед общей встречей всей команды"
        let heard = original.replacingOccurrences(of: "75%", with: "семьдесят пять процентов")
            .replacingOccurrences(of: "старые", with: "новые")
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic(heard), duration: 16))
        let edit = try XCTUnwrap(FirstPassCrop.spliceWithEvidence(original: original, windows: windows,
            cropOutputs: [heard], normalizeOutput: {
                $0.replacingOccurrences(of: "семьдесят пять процентов", with: "75%")
                    .replacingOccurrences(of: "новые", with: "обновлённые")
            }))
        XCTAssertEqual(edit.normalized, original.replacingOccurrences(of: "старые", with: "обновлённые"))
        XCTAssertEqual(edit.raw, original.replacingOccurrences(of: "старые", with: "новые"))
    }

    func testNumericAnchorsAlsoWorkAtCropEdges() throws {
        for (original, expectedAnchor, output) in [
            ("Старые через 2 недели команда подробно обсудила перед общей встречей всей команды",
             FirstPassCrop.AnchorKind.leadingEdge(right: ["через", "2"]),
             "Новые через две недели"),
            ("Сегодня утром команда подробно обсудила планы перед общей встречей всей команды через 2 старые",
             .trailingEdge(left: ["через", "2"]), "через две новые")
        ] {
            let heard = original.replacingOccurrences(of: "2", with: "две")
                .replacingOccurrences(of: "Старые", with: "Новые")
                .replacingOccurrences(of: "старые", with: "новые")
            let windows = try XCTUnwrap(FirstPassCrop.plan(original: original,
                canonicalAcoustic: acoustic(heard, stride: 0.7), duration: 12))
            XCTAssertEqual(windows.count, 1)
            XCTAssertEqual(windows.first?.anchors, expectedAnchor)
            let edit = try XCTUnwrap(FirstPassCrop.spliceWithEvidence(original: original, windows: windows,
                cropOutputs: [output], normalizeOutput: { $0 }))
            let expected = original.replacingOccurrences(of: "Старые", with: "Новые")
                .replacingOccurrences(of: "старые", with: "новые")
            XCTAssertEqual(edit.normalized, expected)
            XCTAssertEqual(edit.raw, expected)
        }
    }

    func testDecimalTokensAreNotSplitByNumericAnchorAlignment() throws {
        let original = "Сегодня утром мы э-э подробно проверили на 3,6% планы перед общей встречей всей команды"
        let heard = "Сегодня утром мы подробно проверили на шесть процентов планы перед общей встречей всей команды"
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: acoustic(heard), duration: 14))
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(String(original[try XCTUnwrap(windows.first).sourceGapRange]), " 3,6% ")
    }

    func testIslandsWithOnlyOneCommonWordMergeAcrossAnAudioPause() throws {
        let original = "Сегодня утром мы подробно проверили старый модуль тестового сервиса перед большой встречей нашей команды."
        let heard = "Сегодня утром мы подробно проверили новый модуль рабочего сервиса перед большой встречей нашей команды."
        let raw = acoustic(heard)
        let spoken = RecognitionAcousticResult(text: heard, words: raw.words.enumerated().map { index, word in
            let pause = index >= 7 ? 2.5 : 0
            return RecognitionTimedWord(text: word.text, start: word.start + pause, end: word.end + pause)
        })
        XCTAssertGreaterThan(spoken.words[7].start - spoken.words[5].end, 2)
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: spoken, duration: 16))
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(FirstPassCrop.splice(original: original, windows: windows,
            cropOutputs: ["подробно проверили новый модуль рабочего сервиса перед"]), heard)
    }

    func testAgreeingCrossScriptEdgesUseDistinctThreeWordAnchors() throws {
        let original = "Хелс чек сегодня снова проверили перед выкладкой результаты сверили после сборки на удалённом стенде и починили мемори лик."
        let evidence = acoustic(original, stride: 0.75)
        XCTAssertNil(FirstPassCrop.plan(original: original, canonicalAcoustic: evidence, duration: 14))
        let edges = RecognitionConsensus.unlistedCrossScriptEdges(
            original: original, corroboration: original.lowercased(), vocabulary: "")
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: evidence,
            duration: 14, agreeingEdges: edges))
        XCTAssertEqual(windows.map(\.anchors), [
            .leadingEdge(right: ["сегодня", "снова", "проверили"]),
            .trailingEdge(left: ["стенде", "и", "починили"])
        ])
        XCTAssertEqual(windows.first?.audioRange.lowerBound, 0)
        XCTAssertEqual(windows.last?.audioRange.upperBound, 14)
        XCTAssertEqual(FirstPassCrop.splice(original: original, windows: windows, cropOutputs: [
            "Health check сегодня снова проверили", "стенде и починили memory leak."
        ]), "Health check сегодня снова проверили перед выкладкой результаты сверили после сборки на удалённом стенде и починили memory leak.")
        XCTAssertNil(FirstPassCrop.splice(original: original, windows: windows, cropOutputs: [
            "Health check сегодня снова", "стенде и починили memory leak."
        ]))

        let interior = try XCTUnwrap(original.range(of: "после"))
        XCTAssertNil(FirstPassCrop.plan(original: original, canonicalAcoustic: evidence,
            duration: 14, agreeingEdges: [interior]))
    }

    func testAdjacentCanonicalTermsKeepTheirOwnAudioAndRawSpelling() throws {
        let vocabulary = SpokenVocabulary("Jira, 2ГИС, API, код-ревью")
        let raw = acoustic("Обсудили в джире два гиса и сверили апишкой результаты код ревью")
        let result = vocabulary.projectedAcoustic(raw)
        let jira = try XCTUnwrap(result.words.first { $0.text == "Jira" })
        XCTAssertEqual(jira.start, raw.words[2].start)
        XCTAssertEqual(jira.end, raw.words[2].end)
        let gis = try XCTUnwrap(result.words.first { $0.text == "2ГИС'а" })
        XCTAssertEqual(gis.start, raw.words[3].start)
        XCTAssertEqual(gis.end, raw.words[4].end)
        XCTAssertTrue(result.text.contains("код-ревью"), result.text)
        XCTAssertEqual(result.words.first { $0.text == "сверили" }, raw.words[6])
        XCTAssertTrue(zip(result.words, result.words.dropFirst()).allSatisfy { $0.end <= $1.start })
    }

    func testSplitProjectsByLengthAndKeepsAdjacentWordTimes() throws {
        let raw = acoustic("Обсудим сАнжелой итоги")
        let result = SpokenVocabulary("Анжела").projectedAcoustic(raw, canonicalText: "Обсудим с Анжелой итоги")
        XCTAssertEqual(result.words.map(\.text), ["Обсудим", "с", "Анжелой", "итоги"])
        let split = raw.words[1]
        XCTAssertEqual(result.words[1].start, split.start)
        XCTAssertEqual(result.words[1].end, split.start + (split.end - split.start) / 8, accuracy: 1e-9)
        XCTAssertEqual(result.words[2].start, result.words[1].end)
        XCTAssertEqual(result.words[2].end, split.end)
        XCTAssertEqual(result.words[3], raw.words[2])

        let mismatched = RecognitionAcousticResult(text: raw.text, words: Array(raw.words.dropFirst()))
        XCTAssertTrue(SpokenVocabulary("").projectedAcoustic(mismatched,
            canonicalText: "Обсудим с Анжелой итоги").words.isEmpty)
    }

    func testProjectionRetainsUnchangedWordsAndProtectedLiterals() {
        let source = acoustic("Обсудили с Тимом «в джире», не платили $37 и добавили 75%.")
        let projected = SpokenVocabulary("Jira, Tim").projectedAcoustic(source)
        XCTAssertEqual(projected.text, source.text)
        XCTAssertEqual(projected.words, source.words)
    }

    func testCanonicalCropUsesTechnologyAnchorsAndKeepsRawGap() throws {
        let vocabulary = SpokenVocabulary("Jira, 2ГИС, API, Kafka, код-ревью")
        let raw = acoustic("Сегодня утром мы подробно обсудили в джире кафку по апи два гиса и сверили итоговый отчёт код ревью перед встречей всей команды разработки на этой неделе")
        let original = "Сегодня утром мы подробно обсудили в Jira метрики по API 2ГИС'а и сверили итоговый отчёт код-ревью перед встречей всей команды разработки на этой неделе"
        let canonical = vocabulary.projectedAcoustic(raw)
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: canonical,
            duration: 14, rawAcoustic: raw), canonical.text)
        let window = try XCTUnwrap(windows.first)
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(window.anchors, .internalAnchors(left: ["в", "jira"], right: ["по", "api"]))
        XCTAssertTrue(window.cropHeardText.contains("джире"))
        XCTAssertEqual(window.audioRange.lowerBound, canonical.words[4].start - 0.55, accuracy: 1e-9)
        let output = "обсудили в джире кафку по апи два гиса"
        XCTAssertNil(FirstPassCrop.splice(original: original, windows: windows, cropOutputs: [output]))
        let edit = try XCTUnwrap(FirstPassCrop.spliceWithEvidence(original: original, windows: windows,
            cropOutputs: [output], normalizeOutput: vocabulary.apply(to:)))
        XCTAssertEqual(edit.normalized, original.replacingOccurrences(of: "метрики", with: "Kafka"))
        XCTAssertEqual(edit.raw, original.replacingOccurrences(of: "метрики", with: "кафку"))
        XCTAssertNil(FirstPassCrop.splice(original: original, windows: windows,
            cropOutputs: ["обсудили в джире «кафку» по апи"], normalizeOutput: vocabulary.apply(to:)))
        XCTAssertNil(FirstPassCrop.splice(original: original, windows: windows,
            cropOutputs: ["обсудили в джире https://example.com по апи"], normalizeOutput: vocabulary.apply(to:)))
        let wrongTextSite = try XCTUnwrap(original.range(of: "разработки"))
        XCTAssertFalse(FirstPassCrop.covers([NSRange(wrongTextSite, in: original)],
            in: original, words: canonical.words, windows: windows))
        let site = try XCTUnwrap(canonical.text.range(of: "Kafka"))
        XCTAssertTrue(FirstPassCrop.covers([NSRange(site, in: canonical.text)],
            in: canonical.text, words: canonical.words, windows: windows))
        let outside = try XCTUnwrap(canonical.text.range(of: "разработки"))
        XCTAssertFalse(FirstPassCrop.covers([NSRange(outside, in: canonical.text)],
            in: canonical.text, words: canonical.words, windows: windows))
    }

    func testVocalizedHesitationDoesNotCreateAnIslandOrBreakMatching() throws {
        let original = "Сегодня утром мы подробно обсудили старые планы и сверили итоговый отчёт перед встречей всей команды"
        let filler = "Сегодня утром э-э мы подробно обсудили старые планы и сверили итоговый отчёт перед встречей всей команды мм"
        XCTAssertNil(FirstPassCrop.plan(original: original, canonicalAcoustic: acoustic(filler), duration: 12))
        let raw = acoustic(filler.replacingOccurrences(of: "старые", with: "новые"))
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original, canonicalAcoustic: raw, duration: 12))
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(FirstPassCrop.splice(original: original, windows: windows,
            cropOutputs: ["подробно э-э обсудили новые планы и сверили"]),
            original.replacingOccurrences(of: "старые", with: "новые"))
        XCTAssertNil(FirstPassCrop.splice(original: original, windows: windows,
            cropOutputs: ["подробно обсудили э-э а-а мм новые планы и сверили"]))
    }

    func testCropPaddingAndDurationRespectIndividualAndTotalLimits() throws {
        let original = "Сегодня утром команда подробно обсудила старые планы и сверила итоги к встрече"
        let heard = original.replacingOccurrences(of: "старые", with: "новые")
        let nearLimit = try XCTUnwrap(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic(heard, stride: 1.08), duration: 16))
        let range = try XCTUnwrap(nearLimit.first?.audioRange)
        XCTAssertGreaterThan(range.upperBound - range.lowerBound, 8.0)
        XCTAssertLessThanOrEqual(range.upperBound - range.lowerBound, 8.5)
        XCTAssertNil(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic(heard, stride: 1.1), duration: 16))
        XCTAssertNil(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic(heard, stride: 0.9), duration: 10.3))
        XCTAssertNil(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic(heard, stride: 0.25), duration: 3.1))

        let threeIslandsOrig = "И более того точечной и не вот этой огромной тусовкой которая сейчас уже не под крылом а собирать фичи команды сегодня"
        let threeIslandsHeard = "И более того точечно и не вот этой огромной да тусовкой которая сейчас у жены под крылом а собирать фичи команды сегодня"
        XCTAssertNil(FirstPassCrop.plan(original: threeIslandsOrig,
            canonicalAcoustic: acoustic(threeIslandsHeard, stride: 0.45), duration: 12))
    }

    func testThreeFocusWindowsKeepTargetIdentityAndMergeIndependentChanges() throws {
        let original = "Квью проверили утром команда ещё подробно обсудила отчёт затем зафиксировала решение после обеда вернулась к тестам и подняла пэйлоуд"
        let tasks = try ["Квью", "отчёт", "пэйлоуд"].map { try XCTUnwrap(original.range(of: $0)) }
        let windows = RecognitionAudioFocus.windows(original: original, targets: tasks,
            words: acoustic(original, stride: 0.55).words, duration: 11)
        XCTAssertEqual(windows.map(\.target), tasks)
        XCTAssertEqual(windows.first?.audioRange.lowerBound, 0)
        XCTAssertEqual(windows.last?.audioRange.upperBound, 11)
        let partial = try XCTUnwrap(original.range(of: "отч"))
        XCTAssertEqual(RecognitionAudioFocus.windows(original: original, targets: [tasks[0], partial, tasks[2]],
            words: acoustic(original, stride: 0.55).words, duration: 11).map(\.target), [tasks[0], tasks[2]])

        let early = original.replacingOccurrences(of: "Квью", with: "Queue")
        let middle = original.replacingOccurrences(of: "отчёт", with: "результат")
        let late = original.replacingOccurrences(of: "пэйлоуд", with: "payload")
        XCTAssertTrue(RecognitionAudioFocus.revision(early, changes: tasks[0], in: original))
        XCTAssertFalse(RecognitionAudioFocus.revision(early, changes: tasks[1], in: original))
        XCTAssertFalse(RecognitionAudioFocus.revision(early, changes: tasks[2], in: original))
        XCTAssertEqual(RecognitionContext.mergeIndependentRevisions(original: original, revisions: [early, middle, late]),
            early.replacingOccurrences(of: "отчёт", with: "результат").replacingOccurrences(of: "пэйлоуд", with: "payload"))

        let probes: [RecognitionAudioFocus.Probe] = [
            .init(target: tasks[0], candidate: nil, revisedTarget: true),
            .init(target: tasks[1], candidate: "подробно обсудила отчёт затем зафиксировала", revisedTarget: false),
            .init(target: tasks[2], candidate: "тестам и подняла пэйлоуд", revisedTarget: false)
        ]
        XCTAssertTrue(RecognitionAudioFocus.coversAll(tasks, with: probes, original: original))
        XCTAssertFalse(RecognitionAudioFocus.coversAll(tasks, with: Array(probes.dropLast()), original: original))
        var incomplete = probes
        incomplete[1] = .init(target: tasks[1], candidate: nil, revisedTarget: false)
        XCTAssertFalse(RecognitionAudioFocus.coversAll(tasks, with: incomplete, original: original))
    }

    func testEdgeFocusRequiresUniqueCanonicalAnchorsAndUntouchedEdgeWords() throws {
        let vocabulary = SpokenVocabulary("Jira")
        let leading = "Сегодня термин в Jira подробно сверили утром."
        let front = try XCTUnwrap(leading.range(of: "термин"))
        XCTAssertTrue(RecognitionAudioFocus.anchorsMatched(original: leading, target: front,
            in: "Сегодня другое слово в джире подробно", normalizeOutput: vocabulary.apply(to:)))
        XCTAssertFalse(RecognitionAudioFocus.anchorsMatched(original: leading, target: front,
            in: "Вчера другое слово в джире подробно", normalizeOutput: vocabulary.apply(to:)))
        XCTAssertFalse(RecognitionAudioFocus.anchorsMatched(original: leading, target: front,
            in: "Сегодня другое слово в джире подробно в джире подробно", normalizeOutput: vocabulary.apply(to:)))
        XCTAssertFalse(RecognitionAudioFocus.anchorsMatched(original: leading, target: front,
            in: "Сегодня тут очень много слов перед этим в джире подробно", normalizeOutput: vocabulary.apply(to:)))

        let trailing = "Мы утром снова в Jira проверили термин здесь."
        let back = try XCTUnwrap(trailing.range(of: "термин"))
        XCTAssertTrue(RecognitionAudioFocus.anchorsMatched(original: trailing, target: back,
            in: "в джире проверили другое слово здесь", normalizeOutput: vocabulary.apply(to:)))
        XCTAssertFalse(RecognitionAudioFocus.anchorsMatched(original: trailing, target: back,
            in: "в джире проверили другое слово сейчас", normalizeOutput: vocabulary.apply(to:)))
        XCTAssertFalse(RecognitionAudioFocus.anchorsMatched(original: trailing, target: back,
            in: "в джире проверили в джире проверили термин здесь", normalizeOutput: vocabulary.apply(to:)))
    }

    func testShortClipFrom3Point2sRelaxedAnchorsThreeWindowsAndIndependentSplice() throws {
        // Клипы < 5.0 с и короткие фразы < 5 слов не крошатся на кропы.
        let tooShortOrig = "Мы обсудим Эгиопой завтра."
        let tooShortHeard = "мы обсудим геопий завтра"
        let tooShortTimed = RecognitionAcousticResult(text: tooShortHeard, words: [
            RecognitionTimedWord(text: "мы", start: 0.2, end: 0.5),
            RecognitionTimedWord(text: "обсудим", start: 0.7, end: 1.0),
            RecognitionTimedWord(text: "геопий", start: 1.1, end: 1.5),
            RecognitionTimedWord(text: "завтра", start: 1.6, end: 1.9)
        ])
        let tooShortBounds = [FirstPassCrop.PrimarySentenceRange(start: 0.2, end: 2.0, text: tooShortOrig)]
        XCTAssertNil(FirstPassCrop.plan(
            original: tooShortOrig, canonicalAcoustic: tooShortTimed, duration: 3.3,
            primarySentenceBounds: tooShortBounds
        ))
        XCTAssertNil(FirstPassCrop.plan(
            original: tooShortOrig, canonicalAcoustic: tooShortTimed, duration: 5.5,
            primarySentenceBounds: tooShortBounds
        ))

        // Клип >= 5.0 с, >= 5 слов, >= 4 пар и 1-словные уникальные якоря поверх OOV + проверка границ предложений.
        let shortOrig = "Сегодня коллеги обсудили Эгиопой завтра."
        let shortHeard = "сегодня коллеги обсудили геопий завтра"
        let shortTimed = RecognitionAcousticResult(text: shortHeard, words: [
            RecognitionTimedWord(text: "сегодня", start: 0.2, end: 0.7),
            RecognitionTimedWord(text: "коллеги", start: 0.8, end: 1.3),
            RecognitionTimedWord(text: "обсудили", start: 1.4, end: 1.9),
            RecognitionTimedWord(text: "геопий", start: 2.0, end: 2.5),
            RecognitionTimedWord(text: "завтра", start: 2.6, end: 3.1)
        ])
        let validBounds = [FirstPassCrop.PrimarySentenceRange(start: 0.2, end: 3.2, text: shortOrig)]
        let shortWindows = try XCTUnwrap(FirstPassCrop.plan(
            original: shortOrig, canonicalAcoustic: shortTimed, duration: 5.2,
            primarySentenceBounds: validBounds
        ))
        XCTAssertEqual(shortWindows.count, 1)
        XCTAssertEqual(shortWindows[0].anchors, .internalAnchors(left: ["коллеги", "обсудили"], right: ["завтра"]))
        let vocab = SpokenVocabulary("Геопэй, Бронегис, Mindbox, SberAds, обеления")
        let splicedShort = try XCTUnwrap(FirstPassCrop.spliceIndependentlyWithEvidence(
            original: shortOrig, windows: shortWindows,
            cropOutputs: ["сегодня коллеги обсудили Геопэй завтра"],
            normalizeOutput: vocab.apply(to:)
        ))
        XCTAssertEqual(splicedShort.normalized, "Сегодня коллеги обсудили Геопэй завтра.")

        // Если границы предложений Parakeet не пересекают остров, кроп отклоняется.
        let disjointBounds = [FirstPassCrop.PrimarySentenceRange(start: 3.6, end: 5.1, text: shortOrig)]
        XCTAssertNil(FirstPassCrop.plan(
            original: shortOrig, canonicalAcoustic: shortTimed, duration: 5.2,
            primarySentenceBounds: disjointBounds
        ))

        // Неуникальный 1-словный якорь («в ... в») и 1-якорный кроп поверх известных русских слов запрещены.
        let nonUniqueAnchorOrig = "В близлежащих в центре в"
        let nonUniqueAnchorHeard = "в бездлежащих в районе в"
        XCTAssertNil(FirstPassCrop.plan(
            original: nonUniqueAnchorOrig,
            canonicalAcoustic: acoustic(nonUniqueAnchorHeard, stride: 0.6),
            duration: 6.0,
            spokenVocabulary: vocab
        ))
        let commonRussianOneAnchorOrig = "Нам логистики мониторинг в проекте настроен давно сегодня."
        let commonRussianOneAnchorHeard = "нам фанатики будущего мониторинг в проекте настроен давно сегодня"
        XCTAssertNil(FirstPassCrop.plan(
            original: commonRussianOneAnchorOrig,
            canonicalAcoustic: acoustic(commonRussianOneAnchorHeard, stride: 0.6),
            duration: 12.0,
            spokenVocabulary: vocab
        ))

        // Три независимых острова и независимая вклейка одного при срыве другого.
        let threeOrig = "Вчера утром команда проверила Бронигис перед обедом затем после перерыва сверила Эгиопой сегодня вечером коллеги обсудили макбокс здесь"
        let threeHeard = "вчера утром команда проверила бронегис перед обедом затем после перерыва сверила геопий сегодня вечером коллеги обсудили майндбокс здесь"
        let threeWords = threeHeard.split(separator: " ").enumerated().map { idx, tok in
            RecognitionTimedWord(text: String(tok), start: Double(idx) * 0.75 + 0.1, end: Double(idx) * 0.75 + 0.5)
        }
        let threeWindows = try XCTUnwrap(FirstPassCrop.plan(
            original: threeOrig,
            canonicalAcoustic: RecognitionAcousticResult(text: threeHeard, words: threeWords),
            duration: 28.0
        ))
        XCTAssertEqual(threeWindows.count, 3)

        // Выровняем два окна на примере 2 окон >2.0 с друг от друга для проверки независимой вклейки:
        let twoOrig = "Вчера команда быстро проверила Эгиопой перед обедом а вечером после перерыва сотрудники подробно изучили макбокс здесь"
        let twoHeard = "вчера команда быстро проверила геопий перед обедом а вечером после перерыва сотрудники подробно изучили майндбокс здесь"
        let twoWords = twoHeard.split(separator: " ").enumerated().map { idx, tok in
            RecognitionTimedWord(text: String(tok), start: Double(idx) * 0.9 + 0.2, end: Double(idx) * 0.9 + 0.7)
        }
        let twoWindows = try XCTUnwrap(FirstPassCrop.plan(
            original: twoOrig,
            canonicalAcoustic: RecognitionAcousticResult(text: twoHeard, words: twoWords),
            duration: 18.0
        ))
        XCTAssertEqual(twoWindows.count, 2)
        // Первое окно вклеено чисто, второе не совпало по якорям -> первое сохраняется!
        let partialSplice = try XCTUnwrap(FirstPassCrop.spliceIndependentlyWithEvidence(
            original: twoOrig,
            windows: twoWindows,
            cropOutputs: ["быстро проверила Геопэй перед обедом", "сломанный вывод без якорей"],
            normalizeOutput: { $0 }
        ))
        XCTAssertEqual(partialSplice.acceptedIndices, [0])
        XCTAssertTrue(partialSplice.normalized.contains("проверила Геопэй перед"))
        XCTAssertTrue(partialSplice.normalized.contains("изучили макбокс здесь"))
    }
}
