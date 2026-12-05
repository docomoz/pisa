import XCTest
@testable import PisaCore

final class RecognitionDecodeCacheTests: XCTestCase {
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
