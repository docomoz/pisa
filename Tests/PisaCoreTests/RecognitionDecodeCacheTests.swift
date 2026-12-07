import XCTest
@testable import PisaCore

final class RecognitionDecodeCacheTests: XCTestCase {
    func testOversizeClipArchivesTextWithoutEvictingReusableShortInput() {
        let cache = RecognitionDecodeCache<Int, String>(clipLimit: 1, sampleBudget: 16_000,
                                                        retainEvictedResults: true)
        let short: [Float] = [1, 2, 3]
        let oversize = Array(repeating: Float(0.25), count: 16_001)
        var preparations = 0
        var generations = 0

        func decode(_ samples: [Float], context: String = "") -> (output: String, cacheHit: Bool) {
            cache.valueWithHit(samples: samples, context: context, language: "Russian", maxTokens: 64,
                               prepare: { preparations += 1; return preparations },
                               generate: { input in generations += 1; return "input-\(input),gen-\(generations)" },
                               completedTokens: { _ in 8 })
        }

        XCTAssertFalse(decode(short).cacheHit)
        let first = decode(oversize)
        XCTAssertFalse(first.cacheHit)
        let archived = decode(oversize)
        XCTAssertTrue(archived.cacheHit)
        XCTAssertEqual(archived.output, first.output)
        XCTAssertFalse(decode(oversize, context: "different prompt").cacheHit)

        let active = decode(short)
        XCTAssertEqual(active.output, "input-1,gen-1")
        XCTAssertTrue(active.cacheHit)
        let freshPrompt = decode(short, context: "different prompt")
        XCTAssertEqual(freshPrompt.output, "input-1,gen-4")
        XCTAssertFalse(freshPrompt.cacheHit)
        XCTAssertEqual(preparations, 3)
        XCTAssertEqual(generations, 4)
        XCTAssertEqual(cache.hitCount, 2)
    }

    func testReleaseInputsDeallocatesReusableInputsAndPreservesArchivedHits() {
        final class Input {}

        let cache = RecognitionDecodeCache<Input, String>(clipLimit: 1, sampleBudget: 16_000,
                                                          retainEvictedResults: true)
        let evicted: [Float] = [1, 2, 3]
        let active: [Float] = [2, 3, 4]
        let oversize = Array(repeating: Float(0.25), count: 16_001)
        weak var lastInput: Input?
        var preparations = 0
        var generations = 0

        func decode(_ samples: [Float], context: String = "") -> (output: String, cacheHit: Bool) {
            cache.valueWithHit(samples: samples, context: context, language: nil, maxTokens: 64,
                               prepare: {
                                   preparations += 1
                                   let input = Input()
                                   lastInput = input
                                   return input
                               },
                               generate: { _ in generations += 1; return "gen-\(generations)" },
                               completedTokens: { _ in 8 })
        }

        XCTAssertFalse(decode(oversize).cacheHit)
        XCTAssertNil(lastInput, "An oversize clip should keep only the output")
        XCTAssertFalse(decode(evicted).cacheHit)
        XCTAssertFalse(decode(active).cacheHit)
        XCTAssertNotNil(lastInput)
        cache.releaseInputs()
        XCTAssertNil(lastInput)

        let archivedOversize = decode(oversize)
        let archivedEviction = decode(evicted)
        XCTAssertTrue(archivedOversize.cacheHit)
        XCTAssertTrue(archivedEviction.cacheHit)
        XCTAssertEqual(archivedOversize.output, "gen-1")
        XCTAssertEqual(archivedEviction.output, "gen-2")
        XCTAssertEqual(preparations, 3)
        XCTAssertEqual(generations, 3)
        XCTAssertEqual(cache.hitCount, 2)

        XCTAssertFalse(decode(active).cacheHit)
        XCTAssertEqual(preparations, 4)
        XCTAssertEqual(generations, 4)
    }

    func testRestoredClipDoesNotDuplicateArchivedOrderOrEvictFreshClipEarly() {
        let cache = RecognitionDecodeCache<Int, String>(
            clipLimit: 1,
            sampleBudget: 16_000,
            resultLimit: 8,
            retainEvictedResults: true,
            archivedClipLimit: 64
        )
        var preparations = 0
        var generations = 0

        func decode(_ samples: [Float], context: String) -> String {
            cache.value(
                samples: samples,
                context: context,
                language: "Russian",
                maxTokens: 64,
                prepare: {
                    preparations += 1
                    return preparations
                },
                generate: { _ in
                    generations += 1
                    return "gen-\(generations)"
                },
                completedTokens: { _ in 8 }
            )
        }

        func clip(_ id: Int) -> [Float] {
            [Float(id), 1, 2]
        }

        // Archive clip 0, restore it with new parameters, and re-evict it multiple times.
        let c0p1 = decode(clip(0), context: "p1")
        _ = decode(clip(1), context: "p1") // archives clip 0 -> [0]
        let c0p2 = decode(clip(0), context: "p2") // restores clip 0, archives clip 1 -> [1]
        XCTAssertEqual(decode(clip(1), context: "p1"), "gen-2")

        _ = decode(clip(2), context: "p1") // archives clip 0 -> [1, 0]
        let c0p3 = decode(clip(0), context: "p3") // restores clip 0, archives clip 2 -> [1, 2]
        _ = decode(clip(3), context: "p1") // archives clip 0 -> [1, 2, 0]

        // Fill the archive to its 64-clip capacity (clips 1, 2, 0, 3...63 archived; clip 64 active).
        for id in 4...64 {
            _ = decode(clip(id), context: "p1")
        }

        let generationsBeforeLookup = generations
        let preparationsBeforeLookup = preparations

        // Neither clip 1 nor restored clip 0 may be evicted before exceeding 64 distinct archived clips.
        XCTAssertEqual(decode(clip(1), context: "p1"), "gen-2")
        XCTAssertEqual(decode(clip(0), context: "p1"), c0p1)
        XCTAssertEqual(decode(clip(0), context: "p2"), c0p2)
        XCTAssertEqual(decode(clip(0), context: "p3"), c0p3)
        XCTAssertEqual(decode(clip(63), context: "p1"), "gen-\(generationsBeforeLookup - 1)")
        XCTAssertEqual(generations, generationsBeforeLookup)
        XCTAssertEqual(preparations, preparationsBeforeLookup)

        // Adding clip 65 evicts clip 64 into the archive (65th entry), evicting only the oldest clip (clip 1).
        _ = decode(clip(65), context: "p1")
        let generationsAfterOverflow = generations
        XCTAssertEqual(decode(clip(2), context: "p1"), "gen-4")
        XCTAssertEqual(decode(clip(0), context: "p2"), c0p2)
        XCTAssertEqual(generations, generationsAfterOverflow)

        _ = decode(clip(1), context: "p1")
        XCTAssertEqual(generations, generationsAfterOverflow + 1)
    }
}
