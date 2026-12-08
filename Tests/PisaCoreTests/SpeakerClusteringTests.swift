import XCTest
@testable import PisaCore

final class SpeakerClusteringTests: XCTestCase {
    func testLongMixedTurnDoesNotMergeDistinctVoices() {
        let turns = [
            turn(start: 0, duration: 3, embedding: [1, 0]),
            turn(start: 4, duration: 10, embedding: [1, 1]),
            turn(start: 15, duration: 3, embedding: [0, 1]),
            turn(start: 19, duration: 2, embedding: [1, 0]),
            turn(start: 22, duration: 2, embedding: [0, 1]),
            turn(start: 25, duration: 3, embedding: [0.03, 1])
        ]

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertEqual(assigned[0].speaker, "Спикер 1")
        XCTAssertEqual(assigned[2].speaker, "Спикер 2")
        XCTAssertEqual(assigned[3].speaker, assigned[0].speaker)
        XCTAssertEqual(assigned[4].speaker, assigned[2].speaker)
    }

    func testFinalLabelsDoNotMoveAnAnchorOntoAnIncompatibleVoice() {
        let angles = [22.71, -37.58, 28.63, -36.35, 6.78, 68.08, 19.45, -40.01]
        let durations = [6.402, 5.753, 9.631, 4.656, 4.791, 7.356, 3.403, 6.957]
        let turns = zip(angles, durations).enumerated().map { index, pair in
            let radians = pair.0 * Double.pi / 180
            return turn(start: Double(index * 12), duration: pair.1,
                embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertNotEqual(assigned[4].speaker, assigned[5].speaker)
    }

    func testShortVariableTurnDoesNotSplitCoherentLongVoice() {
        let angles = [-20.0, 20.0, 45.0]
        let durations = [10.0, 8.0, 3.0]
        let turns = angles.indices.map { index in
            let radians = angles[index] * .pi / 180
            return turn(start: Double(index * 12), duration: durations[index],
                embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertNotEqual(assigned[0].speaker, TranscriptSegment.unidentifiedSpeaker)
        XCTAssertEqual(assigned[0].speaker, assigned[1].speaker)
        XCTAssertEqual(assigned[0].speaker, assigned[2].speaker)
    }

    func testLongDistinctVoicesKeepTheirStrongerContradictionGuard() {
        let angles = [30.0, 0.0, 60.0, 58.0]
        let durations = [10.0, 8.0, 7.0, 6.0]
        let turns = angles.indices.map { index in
            let radians = angles[index] * .pi / 180
            return turn(start: Double(index * 12), duration: durations[index],
                embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertNotEqual(assigned[1].speaker, TranscriptSegment.unidentifiedSpeaker)
        XCTAssertNotEqual(assigned[2].speaker, TranscriptSegment.unidentifiedSpeaker)
        XCTAssertNotEqual(assigned[1].speaker, assigned[2].speaker)
    }

    func testRepeatedRecognizedTurnsNameTheirCoherentWeakerTurn() {
        let turns = [
            turn(start: 0, duration: 5, embedding: [1, 0]),
            turn(start: 6, duration: 5, embedding: [0.98, 0.2]),
            turn(start: 12, duration: 3, embedding: [0.7, 0.714])
        ]
        let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
        XCTAssertEqual(result.map(\.speaker), ["Анна", "Анна", "Анна"])
    }

    func testOneRecognizedTurnCannotNameAnEntireCluster() {
        let turns = [turn(start: 0, duration: 5, embedding: [1, 0]),
                     turn(start: 6, duration: 3, embedding: [0.7, 0.714])]
        let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
        XCTAssertEqual(result[0].speaker, "Анна")
        XCTAssertNotEqual(result[1].speaker, "Анна")
    }

    func testOverlappingOrDuplicatedEvidenceCannotPropagateAName() {
        for second in [turn(start: 1, duration: 5, embedding: [0.98, 0.2]),
                       turn(start: 6, duration: 5, embedding: [1, 0])] {
            let result = SpeakerClustering.assign([
                turn(start: 0, duration: 5, embedding: [1, 0]), second,
                turn(start: 12, duration: 3, embedding: [0.7, 0.714])
            ], profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
            XCTAssertNotEqual(result[2].speaker, "Анна")
        }
    }

    func testDifferentRecognizedPeopleCannotShareAnAnonymousCluster() {
        let a: [Float] = [1, 0, 0], b: [Float] = [0.65, 0.76, 0]
        let turns = [turn(start: 0, duration: 8, embedding: a),
                     turn(start: 9, duration: 7, embedding: b),
                     turn(start: 17, duration: 3, embedding: [0.8, 0.4, 0.45])]
        let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [a]),
                                                              VoiceProfile(name: "Борис", samples: [b])])
        XCTAssertEqual(result[0].speaker, "Анна")
        XCTAssertEqual(result[1].speaker, "Борис")
        XCTAssertNotEqual(result[2].speaker, "Анна")
        XCTAssertNotEqual(result[2].speaker, "Борис")
    }

    func testShortCleanExcerptCannotSeedALongTurnCluster() {
        var segment = turn(start: 0, duration: 20, embedding: [1, 0])
        segment.embeddingDuration = 1.5
        XCTAssertEqual(SpeakerClustering.assign([segment], profiles: [])[0].speaker, TranscriptSegment.unidentifiedSpeaker)
        segment.embeddingDuration = nil
        XCTAssertEqual(SpeakerClustering.assign([segment], profiles: [])[0].speaker, "Спикер 1")
    }

    func testRejectedInheritedNameDoesNotInventAnotherVoiceInsideNamedCluster() {
        let weak: [Float] = [0.682, 0.731, 0]
        var mixed = turn(start: 23, duration: 3, embedding: weak)
        mixed.speakerEvidenceIsMixed = true
        let turns = [turn(start: 0, duration: 5, embedding: [1, 0, 0]),
                     turn(start: 6, duration: 5, embedding: [0.985, 0.174, 0]),
                     turn(start: 12, duration: 2, embedding: weak),
                     turn(start: 15, duration: 2, embedding: [0.669, 0.743, 0]),
                     turn(start: 18, duration: 4, embedding: [0, 0, 1]), mixed,
                     turn(start: 27, duration: 3, embedding: [0.04, 0, 0.999])]
        let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [[1, 0, 0]]),
                                                              VoiceProfile(name: "Борис", samples: [[0, 1, 0]])])
        XCTAssertEqual(result.map(\.speaker), ["Анна", "Анна", TranscriptSegment.unidentifiedSpeaker,
                                               TranscriptSegment.unidentifiedSpeaker, "Спикер 1",
                                               TranscriptSegment.unidentifiedSpeaker, "Спикер 1"])
    }

    func testTwoConfidentClustersOfOneNameDoNotCompeteForThatIdentity() {
        let (turns, profiles) = sameIdentityClusters()
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: profiles).last?.speaker, "Анна")
    }

    func testSameNameAlternativesStillCheckLaterAnonymousCompetitor() {
        let fixture = sameIdentityClusters()
        var turns = fixture.0
        let profiles = fixture.1
        turns.insert(turn(start: 24, duration: 4, embedding: [0.3, 0, 0.9539392]), at: 4)
        XCTAssertTrue(VoiceMatcher(profiles: profiles).supportsInheritedName("Анна", embedding: turns.last!.embedding!))
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: profiles).last?.speaker,
                       TranscriptSegment.unidentifiedSpeaker)
    }

    func testSameNameAlternativesStillCheckLaterDifferentNamedCompetitor() {
        var (turns, profiles) = sameIdentityClusters()
        let other: [Float] = [0.3, 0, 0.9539392]
        turns.insert(turn(start: 24, duration: 4, embedding: other), at: 4)
        turns.insert(turn(start: 29, duration: 4, embedding: [0.305, 0, 0.9523529]), at: 5)
        profiles.append(VoiceProfile(name: "Борис", samples: [[0.2, 0, 0.9797959]]))
        XCTAssertTrue(VoiceMatcher(profiles: profiles).supportsInheritedName("Анна", embedding: turns.last!.embedding!))
        let result = SpeakerClustering.assign(turns, profiles: profiles)
        XCTAssertEqual(result[4].speaker, "Борис")
        XCTAssertEqual(result[5].speaker, "Борис")
        XCTAssertEqual(result.last?.speaker, TranscriptSegment.unidentifiedSpeaker)
    }

    func testSharedNamedIdentityStillRequiresTheTurnToSupportItsSavedName() {
        let fixture = sameIdentityClusters()
        let turns = fixture.0
        var profiles = fixture.1
        profiles.append(VoiceProfile(name: "Борис", samples: [[0.4, 0, 0.9165151]]))
        let matcher = VoiceMatcher(profiles: profiles)
        XCTAssertNil(matcher.identify(turns.last!.embedding!))
        XCTAssertFalse(matcher.supportsInheritedName("Анна", embedding: turns.last!.embedding!))
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: profiles).last?.speaker,
                       TranscriptSegment.unidentifiedSpeaker)
    }

    func testUnnamedClustersDoNotShareAnIdentityForMarginPurposes() {
        let (turns, _) = sameIdentityClusters()
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: []).last?.speaker,
                       TranscriptSegment.unidentifiedSpeaker)
    }

    func testSharedNamedIdentityCannotLabelMixedEvidence() {
        var (turns, profiles) = sameIdentityClusters()
        turns[turns.count - 1].speakerEvidenceIsMixed = true
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: profiles).last?.speaker,
                       TranscriptSegment.unidentifiedSpeaker)
    }

    /// Two separate acoustic clusters, each independently directly recognized
    /// as the same saved voice; a short central turn supports both equally.
    private func sameIdentityClusters() -> ([TranscriptSegment], [VoiceProfile]) {
        func vector(_ angle: Double) -> [Float] {
            let radians = angle * .pi / 180
            return [Float(cos(radians)), Float(sin(radians)), 0]
        }
        let turns = [-52.0, -48, 48, 52].enumerated().map { index, angle in
            turn(start: Double(index * 6), duration: 4, embedding: vector(angle))
        } + [turn(start: 36, duration: 2, embedding: [0.95, 0, 0.3122499])]
        return (turns, [VoiceProfile(name: "Анна", samples: [vector(-50), vector(50)])])
    }

    func testAnonymousSingletonDoesNotInventANewIdentityAlongsideRecognizedSpeech() {
        let turns = [turn(start: 0, duration: 2, embedding: [1, 0]),
                     turn(start: 3, duration: 4, embedding: [0, 1])]
        let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
        XCTAssertEqual(result.map(\.speaker), ["Анна", TranscriptSegment.unidentifiedSpeaker])
        XCTAssertEqual(result.map(\.text), turns.map(\.text))
        XCTAssertEqual(result.map(\.start), turns.map(\.start))
        XCTAssertEqual(result.map(\.end), turns.map(\.end))
    }

    func testSingleClearUnidentifiedVoiceKeepsItsAnonymousIdentity() {
        let turns = [turn(start: 0, duration: 4, embedding: [0, 1])]
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: []).map(\.speaker), ["Спикер 1"])
    }

    func testSeveralIsolatedUnidentifiedFragmentsCannotInventSeveralIdentities() {
        let turns = [turn(start: 0, duration: 4, embedding: [1, 0, 0]),
                     turn(start: 5, duration: 4, embedding: [0, 1, 0]),
                     turn(start: 10, duration: 4, embedding: [0, 0, 1])]
        XCTAssertEqual(SpeakerClustering.assign(turns, profiles: []).map(\.speaker),
                       Array(repeating: TranscriptSegment.unidentifiedSpeaker, count: 3))
    }

    func testIndependentReliableTurnsCorroborateOneAnonymousIdentity() {
        let turns = [turn(start: 0, duration: 4, embedding: [1, 0]),
                     turn(start: 5, duration: 3, embedding: [0, 1]),
                     turn(start: 9, duration: 3, embedding: [0.05, 0.999])]
        let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
        XCTAssertEqual(result.map(\.speaker), ["Анна", "Спикер 1", "Спикер 1"])
    }

    func testDuplicatedOverlappingMixedOrInsufficientEvidenceCannotCorroborateAnonymousIdentity() {
        let first = turn(start: 5, duration: 3, embedding: [0, 1])
        var mixed = turn(start: 9, duration: 6, embedding: [0.05, 0.999])
        mixed.speakerEvidenceIsMixed = true
        var unreliable = turn(start: 9, duration: 6, embedding: [0.05, 0.999])
        unreliable.embeddingDuration = 1.5
        let alternatives = [turn(start: 9, duration: 3, embedding: [0, 1]),
                            turn(start: 6, duration: 3, embedding: [0.05, 0.999]),
                            turn(start: 9, duration: 2.5, embedding: [0.05, 0.999]), mixed, unreliable]
        for second in alternatives {
            let turns = [turn(start: 0, duration: 4, embedding: [1, 0]), first, second]
            let result = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
            XCTAssertEqual(result.map(\.speaker), ["Анна", TranscriptSegment.unidentifiedSpeaker,
                                                  TranscriptSegment.unidentifiedSpeaker])
        }
    }

    func testMatureClusterCannotAbsorbAnUnsupportedSingleVoice() {
        let angles = [0.0, 60, 7, 10, 13, 16, 19]
        let turns = angles.enumerated().map { index, angle in
            let radians = angle * .pi / 180
            return turn(start: Double(index * 12), duration: 8 - Double(index) * 0.4,
                        embedding: [Float(cos(radians)), Float(sin(radians))])
        }
        let result = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertNotEqual(result[0].speaker, result[1].speaker)
    }

    func testAnonymousNamesCannotCollideWithSavedProfileNames() {
        let result = SpeakerClustering.assign([turn(start: 0, duration: 5, embedding: [0, 1])],
                                              profiles: [VoiceProfile(name: "Спикер 1", samples: [[1, 0]])])
        XCTAssertEqual(result[0].speaker, "Спикер 2")
    }

    func testMixedTurnCannotBecomeAnAnchorOrInheritADirectName() {
        var mixed = turn(start: 0, duration: 20, embedding: [1, 0])
        mixed.speakerEvidenceIsMixed = true
        let result = SpeakerClustering.assign([mixed, turn(start: 21, duration: 1, embedding: [1, 0])],
                                              profiles: [VoiceProfile(name: "Анна", samples: [[1, 0]])])
        XCTAssertEqual(result[0].speaker, TranscriptSegment.unidentifiedSpeaker)
        let anonymous = SpeakerClustering.assign([mixed, turn(start: 21, duration: 1, embedding: [1, 0])], profiles: [])
        XCTAssertEqual(anonymous.map(\.speaker), [TranscriptSegment.unidentifiedSpeaker, TranscriptSegment.unidentifiedSpeaker])
    }

    func testOverlappingVariantsCannotUnlockMatureClusterRelaxation() {
        func angled(_ angle: Double, start: Double, duration: Double) -> TranscriptSegment {
            let radians = angle * .pi / 180
            return turn(start: start, duration: duration, embedding: [Float(cos(radians)), Float(sin(radians))])
        }
        let turns = [angled(0, start: 0, duration: 10)] + (0..<6).map {
            angled(10 + Double($0), start: 12, duration: 8 - Double($0) * 0.1)
        } + [angled(60, start: 24, duration: 5)]
        let result = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertNotEqual(result[0].speaker, result.last?.speaker)
    }

    func testOrderIndependentSpectralCutPreventsLongBridgeFromMisgroupingSpeaker() {
        let specs: [(angle: Double, duration: Double, start: Double)] = [
            (-20.0, 4.0, 0.0),
            (-8.0, 4.0, 5.0),
            (4.0, 4.0, 10.0),
            (18.0, 4.0, 15.0),
            (26.0, 9.0, 20.0),
            (62.0, 4.3, 30.0),
            (64.0, 4.2, 35.0)
        ]
        let turns = specs.map { spec in
            let radians = spec.angle * .pi / 180
            return turn(start: spec.start, duration: spec.duration,
                        embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertEqual(assigned.map(\.speaker), [
            "Спикер 1", "Спикер 1", "Спикер 1", "Спикер 1", "Спикер 1", "Спикер 2", "Спикер 2"
        ])
    }

    func testFewerThanSixFragmentsMergeWithoutArtificialAnchorBarrier() {
        let specs: [(angle: Double, duration: Double, start: Double)] = [
            (0.0, 4.0, 0.0),
            (60.0, 4.0, 5.0),
            (29.0, 3.5, 10.0),
            (31.0, 3.5, 15.0)
        ]
        let turns = specs.map { spec in
            let radians = spec.angle * .pi / 180
            return turn(start: spec.start, duration: spec.duration,
                        embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertEqual(assigned.map(\.speaker), Array(repeating: "Спикер 1", count: 4))
    }

    func testTwoTightSpeakersAboveBaseThresholdStillSeparateSpectrally() {
        let angles = [0.0, 2.0, 4.0, 5.0, 44.0, 46.0, 48.0, 49.0]
        let turns = angles.enumerated().map { index, angle in
            let radians = angle * .pi / 180
            return turn(start: Double(index * 5), duration: 4.0,
                        embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertEqual(
            assigned.map(\.speaker),
            Array(repeating: "Спикер 1", count: 4) + Array(repeating: "Спикер 2", count: 4)
        )
    }

    func testSmoothlyDriftingVoiceStaysCoherent() {
        let angles = [0.0, 11.0, 22.0, 33.0, 44.0]
        let turns = angles.enumerated().map { index, angle in
            let radians = angle * .pi / 180
            return turn(start: Double(index * 6), duration: 5.0,
                        embedding: [Float(cos(radians)), Float(sin(radians))])
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertEqual(assigned.map(\.speaker), Array(repeating: "Спикер 1", count: 5))
    }

    func testDeterministicAssignmentAcrossRepeatedRuns() {
        let profiles = [VoiceProfile(name: "Анна", samples: [[1, 0, 0, 0]])]
        let turns = [
            turn(start: 0.0, duration: 4.5, embedding: [0.99, 0.08, 0.02, 0.0]),
            turn(start: 5.0, duration: 4.0, embedding: [0.02, 0.99, 0.05, 0.0]),
            turn(start: 10.0, duration: 1.8, embedding: [0.97, 0.12, 0.0, 0.05]),
            turn(start: 13.0, duration: 4.2, embedding: [0.0, 0.04, 0.99, 0.06]),
            turn(start: 18.0, duration: 2.0, embedding: [0.06, 0.96, 0.04, 0.02]),
            turn(start: 21.0, duration: 4.8, embedding: [0.98, 0.05, 0.03, 0.01]),
            turn(start: 27.0, duration: 1.7, embedding: [0.03, 0.05, 0.97, 0.04]),
            turn(start: 30.0, duration: 4.0, embedding: [0.04, 0.98, 0.02, 0.03]),
            turn(start: 35.0, duration: 4.3, embedding: [0.01, 0.02, 0.98, 0.05]),
            turn(start: 40.0, duration: 2.1, embedding: [0.60, 0.60, 0.52, 0.0])
        ]

        let runs = (0..<5).map { _ in
            SpeakerClustering.assign(turns, profiles: profiles).map(\.speaker)
        }

        XCTAssertTrue(runs[0].contains("Анна"))
        for run in runs.dropFirst() {
            XCTAssertEqual(run, runs[0])
        }
    }

    func testSuperNodeCompressionHandlesLarge192DMeetingQuicklyAndAccurately() {
        let dimension = 192
        let blockSize = dimension / 4
        let baseWeight = 1.0 / Float(blockSize).squareRoot()
        let anchorCount = 700
        let shortCount = 100
        let totalCount = anchorCount + shortCount
        var turns: [TranscriptSegment] = []
        turns.reserveCapacity(totalCount)
        var cursor = 0.0
        for index in 0..<totalCount {
            let speaker = index % 4
            let duration = index < anchorCount ? 3.5 : 1.8
            var vector = [Float](repeating: 0, count: dimension)
            let blockStart = speaker * blockSize
            for d in 0..<dimension {
                if d >= blockStart && d < blockStart + blockSize {
                    vector[d] = baseWeight
                }
                vector[d] += 0.02 * Float(sin(Double(index) * 0.73 + Double(d) * 1.19))
            }
            turns.append(turn(start: cursor, duration: duration, embedding: vector))
            cursor += duration + 0.5
        }

        let start = ContinuousClock.now
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        let elapsed = start.duration(to: .now)

        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertFalse(assigned.contains { $0.speaker == TranscriptSegment.unidentifiedSpeaker })
        for index in assigned.indices {
            XCTAssertEqual(assigned[index].speaker, "Спикер \((index % 4) + 1)")
        }
    }

    func testVectorizedMatrixPathSeparatesMultiple192DSpeakers() {
        let dimension = 192
        let blockSize = dimension / 4
        let baseWeight = 1.0 / Float(blockSize).squareRoot()
        let totalCount = 24
        var turns: [TranscriptSegment] = []
        turns.reserveCapacity(totalCount)
        for index in 0..<totalCount {
            let speaker = index % 4
            var vector = [Float](repeating: 0, count: dimension)
            let blockStart = speaker * blockSize
            for d in 0..<dimension {
                if d >= blockStart && d < blockStart + blockSize {
                    vector[d] = baseWeight
                }
                vector[d] += 0.02 * Float(sin(Double(index) * 0.73 + Double(d) * 1.19))
            }
            turns.append(turn(start: Double(index * 5), duration: 4.0, embedding: vector))
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        XCTAssertFalse(assigned.contains { $0.speaker == TranscriptSegment.unidentifiedSpeaker })
        for index in assigned.indices {
            XCTAssertEqual(assigned[index].speaker, "Спикер \((index % 4) + 1)")
        }
    }

    func testDegenerateInputsNaNInfiniteTimestampsAndMixedDimensionsStaySafe() {
        XCTAssertTrue(SpeakerClustering.assign([], profiles: []).isEmpty)

        var infiniteEnd = turn(start: 30.0, duration: 4.0, embedding: [1.0, 0.0])
        infiniteEnd.end = .infinity

        let turns: [TranscriptSegment] = [
            turn(start: 0.0, duration: 4.0, embedding: [.nan, 1.0]),
            turn(start: 5.0, duration: 4.0, embedding: [.infinity, 0.0]),
            turn(start: 10.0, duration: 4.0, embedding: [-.infinity, 0.5]),
            turn(start: 15.0, duration: 4.0, embedding: [0.0, 0.0]),
            turn(start: 20.0, duration: 4.0, embedding: []),
            turn(start: 25.0, duration: 4.0, embedding: [1.0, 0.0]),
            infiniteEnd,
            turn(start: 40.0, duration: 4.0, embedding: [0.0, 0.0, 1.0, 0.0]),
            turn(start: 45.0, duration: 4.0, embedding: [0.0, 0.0, 0.99, 0.14])
        ]

        let defaultResult = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertEqual(defaultResult.count, turns.count)
        XCTAssertEqual(defaultResult.map(\.text), turns.map(\.text))
        XCTAssertTrue(defaultResult.allSatisfy { !$0.speaker.isEmpty })

        let negativeThresholdResult = SpeakerClustering.assign(turns, profiles: [], threshold: -1.5)
        XCTAssertEqual(negativeThresholdResult.count, turns.count)
        XCTAssertEqual(negativeThresholdResult.map(\.text), turns.map(\.text))
        XCTAssertTrue(negativeThresholdResult.allSatisfy { !$0.speaker.isEmpty })
    }

    func testUncompressedOver512NodesSeparatesThreeSpeakersQuicklyAndAccurately() {
        let totalCount = 1200
        let speakerCount = 3
        var turns: [TranscriptSegment] = []
        turns.reserveCapacity(totalCount)
        var cursor = 0.0
        for index in 0..<totalCount {
            let speaker = index % speakerCount
            let vector = syntheticEmbedding(
                speaker: speaker,
                index: index,
                dimension: 192,
                centroidWeight: 0.84
            )
            turns.append(turn(start: cursor, duration: 3.5, embedding: vector))
            cursor += 4.0
        }

        let start = ContinuousClock.now
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        let elapsed = start.duration(to: .now)

        XCTAssertLessThan(elapsed, .seconds(3))
        XCTAssertFalse(assigned.contains { $0.speaker == TranscriptSegment.unidentifiedSpeaker })
        for index in assigned.indices {
            XCTAssertEqual(assigned[index].speaker, "Спикер \((index % speakerCount) + 1)")
        }
    }

    func testLargeCompressedGroupUsesTiledInternalValidityAndSeparatesSpeakers() {
        let totalCount = 1600
        let speakerCount = 2
        var turns: [TranscriptSegment] = []
        turns.reserveCapacity(totalCount)
        var cursor = 0.0
        for index in 0..<totalCount {
            let speaker = index % speakerCount
            // High intra-speaker similarity (>= 0.90) compresses into <= 512 SuperNodes
            // while each speaker component retains G = 800 > 256 anchors in isGroupInternallyValid.
            let vector = syntheticEmbedding(
                speaker: speaker,
                index: index,
                dimension: 192,
                centroidWeight: 0.96
            )
            turns.append(turn(start: cursor, duration: 4.0, embedding: vector))
            cursor += 4.5
        }

        let start = ContinuousClock.now
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        let elapsed = start.duration(to: .now)

        XCTAssertLessThan(elapsed, .seconds(3))
        XCTAssertFalse(assigned.contains { $0.speaker == TranscriptSegment.unidentifiedSpeaker })
        for index in assigned.indices {
            XCTAssertEqual(assigned[index].speaker, "Спикер \((index % speakerCount) + 1)")
        }
    }

    func testTiledInternalValidityMatchesDensePathForValidAndIncompatibleGroups() {
        let groupCount = 320
        XCTAssertGreaterThan(groupCount, SpeakerClustering.internalValidityTileThreshold)

        let coherentTurns = (0..<groupCount).map { index in
            turn(
                start: Double(index) * 4.0,
                duration: 3.5,
                embedding: syntheticEmbedding(speaker: 0, index: index, dimension: 192, centroidWeight: 0.96)
            )
        }
        XCTAssertTrue(SpeakerClustering.isGroupInternallyValidForTesting(
            coherentTurns,
            tiledThreshold: Int.max
        ))
        XCTAssertTrue(SpeakerClustering.isGroupInternallyValidForTesting(
            coherentTurns,
            tiledThreshold: SpeakerClustering.internalValidityTileThreshold
        ))

        // Negative control 1: single orthogonal/veto anchor added to large coherent group.
        var vetoTurns = coherentTurns
        vetoTurns.append(turn(
            start: Double(groupCount) * 4.0,
            duration: 5.0,
            embedding: syntheticEmbedding(speaker: 2, index: 9999, dimension: 192, centroidWeight: 0.98)
        ))
        XCTAssertFalse(SpeakerClustering.isGroupInternallyValidForTesting(
            vetoTurns,
            tiledThreshold: Int.max
        ))
        XCTAssertFalse(SpeakerClustering.isGroupInternallyValidForTesting(
            vetoTurns,
            tiledThreshold: SpeakerClustering.internalValidityTileThreshold
        ))

        // Negative control 2: two distinct speakers forced together into one >256 group.
        let mixedSpeakerTurns = (0..<groupCount).map { index in
            turn(
                start: Double(index) * 4.0,
                duration: 4.5,
                embedding: syntheticEmbedding(speaker: index % 2, index: index, dimension: 192, centroidWeight: 0.96)
            )
        }
        XCTAssertFalse(SpeakerClustering.isGroupInternallyValidForTesting(
            mixedSpeakerTurns,
            tiledThreshold: Int.max
        ))
        XCTAssertFalse(SpeakerClustering.isGroupInternallyValidForTesting(
            mixedSpeakerTurns,
            tiledThreshold: SpeakerClustering.internalValidityTileThreshold
        ))

        // Negative control 3: low-dimensional (dim < 8) tiled fallback matches dense path.
        let lowDimValid = (0..<groupCount).map { index in
            let angle = Double(index % 5) * 2.0 * .pi / 180.0
            return turn(start: Double(index) * 4.0, duration: 4.5, embedding: [Float(cos(angle)), Float(sin(angle)), 0])
        }
        XCTAssertTrue(SpeakerClustering.isGroupInternallyValidForTesting(
            lowDimValid,
            tiledThreshold: Int.max
        ))
        XCTAssertTrue(SpeakerClustering.isGroupInternallyValidForTesting(
            lowDimValid,
            tiledThreshold: SpeakerClustering.internalValidityTileThreshold
        ))

        var lowDimVeto = lowDimValid
        lowDimVeto.append(turn(start: Double(groupCount) * 4.0, duration: 5.0, embedding: [0, 0, 1]))
        XCTAssertFalse(SpeakerClustering.isGroupInternallyValidForTesting(
            lowDimVeto,
            tiledThreshold: Int.max
        ))
        XCTAssertFalse(SpeakerClustering.isGroupInternallyValidForTesting(
            lowDimVeto,
            tiledThreshold: SpeakerClustering.internalValidityTileThreshold
        ))

        // End-to-end assign rejects the incompatible anchor from the large speaker cluster.
        let assigned = SpeakerClustering.assign(vetoTurns, profiles: [])
        XCTAssertEqual(Set(assigned.prefix(groupCount).map(\.speaker)).count, 1)
        XCTAssertNotEqual(assigned.last?.speaker, assigned[0].speaker)
    }

    func testSpectralCapPreservesKnownSpeakerAndGroupsOverflowOnlySpeaker() {
        var turns: [TranscriptSegment] = []
        var cursor = 0.0

        // 520 long uncompressed turns for unknown Speaker A (saturates the 512 cap if unprioritized).
        for i in 0..<520 {
            let v = syntheticEmbedding(speaker: 0, index: i, dimension: 192, centroidWeight: 0.84)
            turns.append(turn(start: cursor, duration: 8.0, embedding: v))
            cursor += 8.5
        }

        // 10 short uncompressed turns for known speaker "Анна".
        let annaStart = turns.count
        for i in 0..<10 {
            let v = syntheticEmbedding(speaker: 1, index: 1000 + i, dimension: 192, centroidWeight: 0.84)
            turns.append(turn(start: cursor, duration: 3.0, embedding: v))
            cursor += 3.5
        }

        // 120 short uncompressed turns for unknown Speaker B (all fall into overflowNodes).
        let overflowSpeakerStart = turns.count
        for i in 0..<120 {
            let v = syntheticEmbedding(speaker: 2, index: 2000 + i, dimension: 192, centroidWeight: 0.84)
            turns.append(turn(start: cursor, duration: 3.0, embedding: v))
            cursor += 3.5
        }

        var annaSample = [Float](repeating: 0, count: 192)
        let blockStart = 16
        let cw = Float(1.0 / Double(16).squareRoot())
        for d in blockStart..<(blockStart + 16) { annaSample[d] = cw }
        let profiles = [VoiceProfile(name: "Анна", samples: [annaSample])]

        let assigned = SpeakerClustering.assign(turns, profiles: profiles)

        XCTAssertFalse(assigned.contains { $0.speaker == TranscriptSegment.unidentifiedSpeaker })
        let speakerA = assigned[0].speaker
        let annaLabels = Set(assigned[annaStart..<overflowSpeakerStart].map(\.speaker))
        let speakerBLabels = Set(assigned[overflowSpeakerStart...].map(\.speaker))

        XCTAssertEqual(Set(assigned[0..<annaStart].map(\.speaker)), [speakerA])
        XCTAssertEqual(annaLabels, ["Анна"])
        XCTAssertEqual(speakerBLabels.count, 1)
        let speakerB = speakerBLabels.first!
        XCTAssertNotEqual(speakerB, speakerA)
        XCTAssertNotEqual(speakerB, "Анна")
    }

    func testLargeClusterRejectsDilutingMergeAboveSixtyFourAnchorsWithoutDroppingBoundaryAnchor() {
        let dim = 18
        let delta: Float = 0.01
        let scale = (1.0 - delta * delta).squareRoot()

        func makeVector(_ x: Float, _ y: Float, _ z: Float = 0, uniqueIndex: Int? = nil) -> [Float] {
            var v = [Float](repeating: 0, count: dim)
            if let uniqueIndex {
                let angle = Double(uniqueIndex) * (2.0 * .pi / 100.0)
                v[0] = x * scale
                v[1] = y * scale
                v[3] = delta * Float(cos(angle))
                v[16] = delta * Float(sin(angle))
            } else {
                v[0] = x
                v[1] = y
                v[2] = z
            }
            return v
        }

        let cos3 = Float(cos(3.0 * .pi / 180.0))
        let sin3 = Float(sin(3.0 * .pi / 180.0))
        let cos22 = Float(cos(22.0 * .pi / 180.0))
        let sin22 = Float(sin(22.0 * .pi / 180.0))

        let boundaryVec = makeVector(0.552, 0.25, (1.0 - 0.552 * 0.552 - 0.25 * 0.25).squareRoot())

        var turns: [TranscriptSegment] = []
        var nextStart = 0.0
        func appendTurn(duration: Double, embedding: [Float]) {
            turns.append(turn(start: nextStart, duration: duration, embedding: embedding))
            nextStart += duration + 2.0
        }

        // 1 boundary anchor + 39 core + 26 edge = 66 unique anchors (boundary has 39/65 = 60.0% support),
        // then 4 tail-edge unique anchors push the 70-anchor group below 60% support for the boundary
        // anchor while keeping it >= 0.55 to the merged centroid.
        appendTurn(duration: 10.0, embedding: boundaryVec)
        var uniqueIdx = 0
        for _ in 0..<39 {
            appendTurn(duration: 8.0, embedding: makeVector(cos3, sin3, uniqueIndex: uniqueIdx))
            uniqueIdx += 1
        }
        for _ in 0..<26 {
            appendTurn(duration: 6.0, embedding: makeVector(cos3, -sin3, uniqueIndex: uniqueIdx))
            uniqueIdx += 1
        }
        for _ in 0..<4 {
            appendTurn(duration: 5.5, embedding: makeVector(cos22, -sin22, uniqueIndex: uniqueIdx))
            uniqueIdx += 1
        }

        // 12 weakly-connected short satellites force spectral k-means (k <= 12) into greedyFallback
        // on the 70-anchor body without diluting its centroid.
        for m in 0..<12 {
            var sat = [Float](repeating: 0, count: dim)
            sat[0] = 0.36
            sat[4 + m] = (1.0 - 0.36 * 0.36).squareRoot()
            appendTurn(duration: 3.0, embedding: sat)
        }

        let assigned = SpeakerClustering.assign(turns, profiles: [])

        let boundarySpeaker = assigned[0].speaker
        XCTAssertNotEqual(boundarySpeaker, TranscriptSegment.unidentifiedSpeaker)
        XCTAssertEqual(Set(assigned[0..<66].map(\.speaker)), [boundarySpeaker])
        XCTAssertEqual(Set(assigned[66..<70].map(\.speaker)).count, 1)
        XCTAssertNotEqual(assigned[66].speaker, boundarySpeaker)
        XCTAssertNotEqual(assigned[66].speaker, TranscriptSegment.unidentifiedSpeaker)

        let bySpeaker = Dictionary(grouping: assigned.filter { $0.speaker != TranscriptSegment.unidentifiedSpeaker }, by: \.speaker)
        for (_, group) in bySpeaker where group.count > 1 {
            XCTAssertTrue(SpeakerClustering.isGroupInternallyValidForTesting(group))
        }
    }

    /// Generates unit-length embeddings with controlled intra-speaker cosine similarity
    /// (`centroidWeight^2`) and near-orthogonal inter-speaker baselines across up to 3 speakers.
    private func syntheticEmbedding(
        speaker: Int,
        index: Int,
        dimension: Int,
        centroidWeight: Float
    ) -> [Float] {
        let centroidBlock = 16
        let noiseStart = centroidBlock * 3
        precondition(dimension > noiseStart && speaker >= 0 && speaker < 3)
        var vector = [Float](repeating: 0, count: dimension)
        let cw = centroidWeight / Float(centroidBlock).squareRoot()
        let blockStart = speaker * centroidBlock
        for d in blockStart..<(blockStart + centroidBlock) {
            vector[d] = cw
        }

        let noiseWeight = (max(0, 1 - centroidWeight * centroidWeight)).squareRoot()
        var noise = [Float](repeating: 0, count: dimension - noiseStart)
        var normSq: Float = 0
        for k in noise.indices {
            let d = noiseStart + k
            var x = UInt64(index + 1) &* 0x9E3779B97F4A7C15 &+ UInt64(d + 1) &* 0xBF58476D1CE4E5B9
            x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
            x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
            x = x ^ (x >> 31)
            let value = Float(Double(x & 0xFFFFFFFF) / 2147483647.5 - 1.0)
            noise[k] = value
            normSq += value * value
        }
        let invNorm = noiseWeight / max(1e-6, normSq.squareRoot())
        for k in noise.indices {
            vector[noiseStart + k] = noise[k] * invNorm
        }
        return vector
    }

    private func turn(start: Double, duration: Double, embedding: [Float]) -> TranscriptSegment {
        var segment = TranscriptSegment(start: start, end: start + duration, speaker: "Собеседники", text: "Реплика")
        segment.embedding = embedding
        return segment
    }

    private func micTurn(start: Double, duration: Double, embedding: [Float]? = nil,
                         speaker: String = "Я", mixed: Bool? = nil) -> TranscriptSegment {
        var segment = TranscriptSegment(start: start, end: start + duration, speaker: speaker, text: "Реплика")
        segment.audioFile = "meeting-mic.caf"
        segment.embedding = embedding
        segment.speakerEvidenceIsMixed = mixed
        return segment
    }

    private func remoteTurn(start: Double, duration: Double, embedding: [Float]? = nil,
                            speaker: String = "Собеседники", mixed: Bool? = nil) -> TranscriptSegment {
        var segment = TranscriptSegment(start: start, end: start + duration, speaker: speaker, text: "Реплика")
        segment.audioFile = "meeting-remote.caf"
        segment.embedding = embedding
        segment.speakerEvidenceIsMixed = mixed
        return segment
    }

    func testSingleVoiceMicrophoneWithoutSelfProfileRemainsSelfAndLeavesRemoteNumberingAtOne() {
        let turns = [
            micTurn(start: 0, duration: 3.0, embedding: [1, 0, 0]),
            micTurn(start: 4, duration: 1.0, embedding: nil),
            remoteTurn(start: 6, duration: 4.0, embedding: [0, 1, 0]),
            remoteTurn(start: 11, duration: 4.0, embedding: [0.05, 0.999, 0])
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertEqual(assigned.map(\.speaker), ["Я", "Я", "Спикер 1", "Спикер 1"])

        // Even a single remote anchor alongside single-voice mic still receives "Спикер 1".
        let singleRemote = [
            micTurn(start: 0, duration: 3.0, embedding: [1, 0, 0]),
            remoteTurn(start: 6, duration: 4.0, embedding: [0, 1, 0])
        ]
        XCTAssertEqual(SpeakerClustering.assign(singleRemote, profiles: []).map(\.speaker), ["Я", "Спикер 1"])
    }

    func testTwoVoicesOnMicrophoneWithoutSelfProfileSeparateIntoNumberedSpeakersAndShortBecomesUnidentified() {
        let turns = [
            micTurn(start: 0, duration: 4.0, embedding: [1, 0, 0]),
            micTurn(start: 5, duration: 4.0, embedding: [0.99, 0.1, 0]),
            micTurn(start: 10, duration: 4.0, embedding: [0, 1, 0]),
            micTurn(start: 15, duration: 4.0, embedding: [0.05, 0.999, 0]),
            micTurn(start: 20, duration: 1.0, embedding: nil)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertEqual(assigned.map(\.speaker), [
            "Спикер 1", "Спикер 1", "Спикер 2", "Спикер 2", TranscriptSegment.unidentifiedSpeaker
        ])
    }

    func testTwoVoicesOnMicrophoneWithKnownProfilesSeparateByProfileAndShortBecomesUnidentified() {
        let profiles = [
            VoiceProfile(name: "Я", samples: [[1, 0, 0]]),
            VoiceProfile(name: "Вадим Петров", samples: [[0, 1, 0]])
        ]
        let turns = [
            micTurn(start: 0, duration: 4.0, embedding: [1, 0, 0]),
            micTurn(start: 5, duration: 4.0, embedding: [0.99, 0.1, 0]),
            micTurn(start: 10, duration: 4.0, embedding: [0, 1, 0]),
            micTurn(start: 15, duration: 4.0, embedding: [0.05, 0.999, 0]),
            micTurn(start: 20, duration: 1.0, embedding: nil)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: profiles)
        XCTAssertEqual(assigned.map(\.speaker), [
            "Я", "Я", "Вадим Петров", "Вадим Петров", TranscriptSegment.unidentifiedSpeaker
        ])
    }

    func testSingleVoiceMicrophoneMatchingSelfProfileIncludesShortTurnsAsSelf() {
        let profiles = [VoiceProfile(name: "Я", samples: [[1, 0, 0]])]
        let turns = [
            micTurn(start: 0, duration: 4.0, embedding: [1, 0, 0]),
            micTurn(start: 5, duration: 1.0, embedding: nil)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: profiles)
        XCTAssertEqual(assigned.map(\.speaker), ["Я", "Я"])
    }

    func testSingleForeignVoiceOnMicrophoneWithSelfProfileDoesNotClaimSelf() {
        let profiles = [VoiceProfile(name: "Я", samples: [[1, 0, 0]])]
        let turns = [
            micTurn(start: 0, duration: 4.0, embedding: [0, 1, 0]),
            micTurn(start: 5, duration: 4.0, embedding: [0.05, 0.999, 0]),
            micTurn(start: 10, duration: 1.0, embedding: nil)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: profiles)
        XCTAssertEqual(assigned.map(\.speaker), [
            "Спикер 1", "Спикер 1", TranscriptSegment.unidentifiedSpeaker
        ])
    }

    func testSingleVoiceMicrophoneMatchingForeignProfileWithoutSelfProfileUsesForeignName() {
        let profiles = [VoiceProfile(name: "Вадим Петров", samples: [[0, 1, 0]])]
        let turns = [
            micTurn(start: 0, duration: 4.0, embedding: [0, 1, 0]),
            micTurn(start: 5, duration: 4.0, embedding: [0.05, 0.999, 0]),
            micTurn(start: 10, duration: 1.0, embedding: nil)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: profiles)
        XCTAssertEqual(assigned.map(\.speaker), [
            "Вадим Петров", "Вадим Петров", TranscriptSegment.unidentifiedSpeaker
        ])
    }

    func testSingleVoiceMicrophoneMatchingRemoteClusterSharesRemoteClusterLabelInsteadOfSelf() {
        let turns = [
            remoteTurn(start: 0, duration: 4.0, embedding: [0, 1, 0]),
            remoteTurn(start: 5, duration: 4.0, embedding: [0.04, 0.999, 0]),
            micTurn(start: 10, duration: 4.0, embedding: [0.02, 0.999, 0]),
            micTurn(start: 15, duration: 1.0, embedding: nil)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertEqual(assigned.map(\.speaker), [
            "Спикер 1", "Спикер 1", "Спикер 1", TranscriptSegment.unidentifiedSpeaker
        ])
    }

    func testMicrophoneWithoutAnyEmbeddingsRemainsSelfUnlessMixed() {
        let turns = [
            micTurn(start: 0, duration: 1.0, embedding: nil),
            micTurn(start: 2, duration: 1.2, embedding: nil),
            micTurn(start: 4, duration: 1.0, embedding: nil, mixed: true)
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: [VoiceProfile(name: "Я", samples: [[1, 0, 0]])])
        XCTAssertEqual(assigned.map(\.speaker), [
            "Я", "Я", TranscriptSegment.unidentifiedSpeaker
        ])
    }

    func testDistinctUnclusteredShortVoiceOnMicrophonePreventsBlindSelfFallback() {
        let turns = [
            micTurn(start: 0, duration: 4.0, embedding: [1, 0, 0]),
            micTurn(start: 5, duration: 4.0, embedding: [0.99, 0.1, 0]),
            micTurn(start: 10, duration: 2.0, embedding: [0, 1, 0])
        ]
        let assigned = SpeakerClustering.assign(turns, profiles: [])
        XCTAssertEqual(assigned.map(\.speaker), [
            "Спикер 1", "Спикер 1", TranscriptSegment.unidentifiedSpeaker
        ])

        let matcherWithActiveSelf = VoiceMatcher(profiles: [VoiceProfile(name: "Я", samples: [[1, 0, 0]])])
        XCTAssertTrue(matcherWithActiveSelf.hasProfile(named: "Я"))
        XCTAssertFalse(matcherWithActiveSelf.hasProfile(named: "Вадим Петров"))
        let matcherWithZeroSelf = VoiceMatcher(profiles: [VoiceProfile(name: "Я", samples: [[0, 0, 0]])])
        XCTAssertFalse(matcherWithZeroSelf.hasProfile(named: "Я"))
    }
}

final class SpeakerSampleQualityTests: XCTestCase {
    func testMissingSegmentationDoesNotInventCompetingVoices() {
        XCTAssertFalse(SpeakerSampleQuality.hasSustainedConflict([]))
    }
    func testBriefInterferenceDoesNotDisableTheDominantVoice() {
        XCTAssertFalse(SpeakerSampleQuality.hasSustainedConflict([
            (1, 0.03, 7.74), (2, 6.05, 6.80)
        ]))
    }
    func testSustainedOverlapAndSequentialVoicesAreRejected() {
        XCTAssertTrue(SpeakerSampleQuality.hasSustainedConflict([(1, 0.03, 7.91), (2, 0.03, 7.45)]))
        XCTAssertTrue(SpeakerSampleQuality.hasSustainedConflict([(1, 0, 4), (2, 4, 8)]))
        XCTAssertTrue(SpeakerSampleQuality.hasSustainedConflict([(1, 0, 1), (2, 1, 2)]))
    }
    func testRepeatedRegionsDoNotDoubleCountCompetingSpeech() {
        XCTAssertFalse(SpeakerSampleQuality.hasSustainedConflict([(1, 0, 8), (2, 2, 3), (2, 2.2, 2.8)]))
    }
}
