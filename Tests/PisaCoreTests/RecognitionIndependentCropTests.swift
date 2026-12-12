import XCTest
@testable import PisaCore

final class RecognitionIndependentCropTests: XCTestCase {
    func testOOVCropKeepsConfirmedCityWhenOtherCropFailsInEitherOrder() throws {
        let original = "Утром мы приехали в Навасибирск на конференцию."
        let range = try XCTUnwrap(original.range(of: "Навасибирск"))
        let edit = FirstPassCrop.Edit(range: range, normalized: "Новосибирск", raw: "Новосибирск")
        for edits: [FirstPassCrop.Edit?] in [[edit, nil], [nil, edit]] {
            let outcome = FirstPassCrop.revise(original: original, edits: edits) { candidate, _, _ in
                RecognitionConsensus.revisedText(original: original, candidate: candidate,
                    corroboration: original.lowercased(), vocabulary: "")
            }
            XCTAssertEqual(outcome.revision, "Утром мы приехали в Новосибирск на конференцию.")
            XCTAssertEqual(outcome.accepted, 1)
            XCTAssertEqual(outcome.unresolved, 1)
        }
        let protected = FirstPassCrop.revise(original: original, edits: [edit, nil]) { candidate, _, _ in
            RecognitionConsensus.revisedText(original: original, candidate: candidate,
                corroboration: original.lowercased(), vocabulary: "Навасибирск")
        }
        XCTAssertNil(protected.revision)
        XCTAssertEqual(protected.accepted, 0)
        XCTAssertEqual(protected.unresolved, 2)
    }

    func testPromptedCropKeepsIndependentEdgeWhenOtherAnchorsFailOrConsensusRejects() throws {
        let original = "Хелс чек сегодня снова проверили перед выкладкой результаты сверили после сборки на удалённом стенде и починили мемори лик."
        let words = RecognitionTimedWords.tokenRanges(in: original).enumerated().map { index, range in
            RecognitionTimedWord(text: String(original[range]), start: 0.2 + Double(index) * 0.75, end: 0.8 + Double(index) * 0.75)
        }
        let acoustic = RecognitionAcousticResult(text: original, words: words)
        let edges = RecognitionConsensus.unlistedCrossScriptEdges(original: original,
            corroboration: original.lowercased(), vocabulary: "")
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic, duration: 14, agreeingEdges: edges))
        XCTAssertEqual(windows.count, 2)
        for outputs in [
            ["Health check сегодня снова проверили", "недостаточно якорей"],
            ["Health check сегодня снова проверили", "стенде и починили unrelated phrase."],
            ["недостаточно якорей", "стенде и починили memory leak."]
        ] {
            let edits = zip(windows, outputs).map { FirstPassCrop.edit(original: original, window: $0, output: $1) }
            let outcome = FirstPassCrop.revise(original: original, edits: edits) { candidate, raw, _ in
                RussianRecognition.revisedText(original: original, candidate: candidate,
                    corroboration: original.lowercased(), hypothesis: original.lowercased(), vocabulary: "",
                    usesCyrillicHints: false, dictionaryCorroboration: original.lowercased(), rawCandidate: raw)
            }
            let expected = outputs[0].hasPrefix("Health")
                ? original.replacingOccurrences(of: "Хелс чек", with: "Health check")
                : original.replacingOccurrences(of: "мемори лик", with: "memory leak")
            XCTAssertEqual(outcome.revision, expected, outputs.description)
            XCTAssertEqual(outcome.accepted, 1)
            XCTAssertEqual(outcome.unresolved, 1)
        }
    }

    func testSingleWindowRejectionAndNoOpKeepZeroAccepted() throws {
        let original = "one bad end"
        let range = try XCTUnwrap(original.range(of: "bad"))
        let rejected = FirstPassCrop.revise(original: original, edits: [
            .init(range: range, normalized: "good", raw: "good")
        ]) { _, _, _ in nil }
        XCTAssertNil(rejected.revision)
        XCTAssertEqual(rejected.accepted, 0)
        XCTAssertEqual(rejected.unresolved, 1)
        XCTAssertTrue(rejected.allSpliced)
        let unchanged = FirstPassCrop.revise(original: original, edits: [
            .init(range: range, normalized: "bad", raw: "bad")
        ]) { _, _, _ in XCTFail("No-op must not require consensus"); return nil }
        XCTAssertNil(unchanged.revision)
        XCTAssertEqual(unchanged.accepted, 0)
        XCTAssertEqual(unchanged.unresolved, 0)
        XCTAssertTrue(unchanged.allSpliced)
    }

    func testIndependentValidationUsesFrozenSourceAndPreservesRawEvidence() throws {
        let original = "one bad middle wrong end"
        let first = try XCTUnwrap(original.range(of: "bad"))
        let second = try XCTUnwrap(original.range(of: "wrong"))
        var candidates: [String] = []
        var rawCandidates: [String] = []
        let outcome = FirstPassCrop.revise(original: original, edits: [
            .init(range: first, normalized: "good", raw: "raw-first"),
            .init(range: second, normalized: "right", raw: "raw-second")
        ]) { candidate, raw, _ in
            candidates.append(candidate)
            rawCandidates.append(raw)
            return candidate
        }
        XCTAssertEqual(candidates, ["one good middle wrong end", "one bad middle right end"])
        XCTAssertEqual(rawCandidates, ["one raw-first middle wrong end", "one bad middle raw-second end"])
        XCTAssertEqual(outcome.revision, "one good middle right end")
        XCTAssertEqual(outcome.accepted, 2)
        XCTAssertTrue(outcome.allSpliced)
        XCTAssertEqual(outcome.unresolved, 0)
    }

    func testNoOpRejectedAndOutOfWindowChangesDoNotCountAsAccepted() throws {
        let original = "one bad middle wrong end"
        let first = try XCTUnwrap(original.range(of: "bad"))
        let second = try XCTUnwrap(original.range(of: "wrong"))
        let outcome = FirstPassCrop.revise(original: original, edits: [
            .init(range: first, normalized: "bad", raw: "bad"),
            .init(range: second, normalized: "right", raw: "right")
        ]) { _, _, _ in "changed outside the window" }
        XCTAssertNil(outcome.revision)
        XCTAssertEqual(outcome.accepted, 0)
        XCTAssertEqual(outcome.unresolved, 1)
        let rejected = FirstPassCrop.revise(original: original, edits: [
            .init(range: first, normalized: "good", raw: "good"), nil
        ]) { _, _, _ in nil }
        XCTAssertNil(rejected.revision)
        XCTAssertEqual(rejected.accepted, 0)
        XCTAssertEqual(rejected.unresolved, 2)
        XCTAssertFalse(rejected.allSpliced)
        let overlap = FirstPassCrop.revise(original: original, edits: [
            .init(range: first, normalized: "good", raw: "good"),
            .init(range: first, normalized: "other", raw: "other")
        ]) { candidate, _, _ in candidate }
        XCTAssertNil(overlap.revision)
        XCTAssertEqual(overlap.accepted, 0)
        XCTAssertEqual(overlap.unresolved, 2)
        XCTAssertFalse(overlap.allSpliced)
        XCTAssertFalse(overlap.accepted > 0 || overlap.allSpliced)
    }

    func testFixedCropOutputsMeasureRetainedEditsAgainstAllOrNothingSplice() throws {
        let original = "Хелс чек сегодня снова проверили перед выкладкой результаты сверили после сборки на удалённом стенде и починили мемори лик."
        let words = RecognitionTimedWords.tokenRanges(in: original).enumerated().map { index, range in
            RecognitionTimedWord(text: String(original[range]), start: 0.2 + Double(index) * 0.75, end: 0.8 + Double(index) * 0.75)
        }
        let acoustic = RecognitionAcousticResult(text: original, words: words)
        let edges = RecognitionConsensus.unlistedCrossScriptEdges(original: original,
            corroboration: original.lowercased(), vocabulary: "")
        let windows = try XCTUnwrap(FirstPassCrop.plan(original: original,
            canonicalAcoustic: acoustic, duration: 14, agreeingEdges: edges))
        XCTAssertEqual(windows.count, 2)
        var beforeRetained = 0, afterRetained = 0
        for outputs in [["Health check сегодня снова проверили", "недостаточно якорей"],
                        ["недостаточно якорей", "стенде и починили memory leak."]] {
            // The previous path required every window to splice before consensus.
            let before = FirstPassCrop.splice(original: original, windows: windows, cropOutputs: outputs)
            XCTAssertNil(before)
            beforeRetained += before == nil ? 0 : 1
            let edits = zip(windows, outputs).map { FirstPassCrop.edit(original: original, window: $0, output: $1) }
            let after = FirstPassCrop.revise(original: original, edits: edits) { candidate, raw, _ in
                RussianRecognition.revisedText(original: original, candidate: candidate,
                    corroboration: original.lowercased(), hypothesis: original.lowercased(), vocabulary: "",
                    usesCyrillicHints: false, dictionaryCorroboration: original.lowercased(), rawCandidate: raw)
            }
            let expected = outputs[0].hasPrefix("Health")
                ? original.replacingOccurrences(of: "Хелс чек", with: "Health check")
                : original.replacingOccurrences(of: "мемори лик", with: "memory leak")
            XCTAssertEqual(after.revision, expected)
            XCTAssertEqual(after.accepted, 1)
            XCTAssertEqual(after.unresolved, 1)
            afterRetained += after.accepted
        }
        XCTAssertEqual(beforeRetained, 0)
        XCTAssertEqual(afterRetained, 2)
        print("CROP_FIXED_OUTPUTS fixtures=2 retainedIndependentEditsBefore=\(beforeRetained) retainedIndependentEditsAfter=\(afterRetained)")
    }
}
