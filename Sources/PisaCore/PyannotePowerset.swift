import Foundation

/// Pure-Swift powerset decoding and overlap stitching for pyannote-segmentation-3.0.
/// Converts raw 7-class powerset logits over sliding 10s chunks (2.5s step, 7.5s
/// overlap) directly into local speaker turns for `SpeakerTurnPartition`, without
/// running TitaNet inside sliding-window diarization.
struct PyannotePowerset: Sendable {
    let sampleRate: Int
    let windowSize: Int
    let stepSize: Int
    let receptiveFieldSize: Int
    let receptiveFieldShift: Int
    let minDurationOn: Double
    let minDurationOff: Double

    init(
        sampleRate: Int = 16_000,
        windowSize: Int = 160_000,
        stepSize: Int = 40_000,
        receptiveFieldSize: Int = 991,
        receptiveFieldShift: Int = 270,
        minDurationOn: Double = 0.5,
        minDurationOff: Double = 0.3
    ) {
        self.sampleRate = sampleRate
        self.windowSize = windowSize
        self.stepSize = max(1, stepSize)
        self.receptiveFieldSize = receptiveFieldSize
        self.receptiveFieldShift = max(1, receptiveFieldShift)
        self.minDurationOn = minDurationOn
        self.minDurationOff = minDurationOff
    }

    /// Generate sliding-window start offsets (in samples) covering `totalSamples`.
    func chunkStarts(totalSamples: Int) -> [Int] {
        guard totalSamples > 0 else { return [] }
        if totalSamples <= windowSize { return [0] }
        var starts: [Int] = []
        var offset = 0
        while offset < totalSamples {
            starts.append(offset)
            if offset + windowSize >= totalSamples { break }
            offset += stepSize
        }
        return starts
    }

    /// Convert 7-class powerset logits (`[numFrames * 7]`) into binary active
    /// speaker indicators for 3 local speaker slots (`[numFrames * 3]`), matching
    /// sherpa-onnx `ToMultiLabel` (argmax over powerset classes).
    /// Class layout in pyannote-segmentation-3.0:
    /// 0: ∅, 1: {0}, 2: {1}, 3: {2}, 4: {0,1}, 5: {0,2}, 6: {1,2}.
    static func marginalProbabilities(logits: UnsafeBufferPointer<Float>, numFrames: Int, numClasses: Int = 7) -> [Float] {
        guard numFrames > 0, numClasses == 7, logits.count >= numFrames * 7 else { return [] }
        var out = [Float](repeating: 0, count: numFrames * 3)
        for frame in 0..<numFrames {
            let base = frame * 7
            var bestClass = 0
            var bestVal = logits[base]
            for c in 1..<7 {
                let v = logits[base + c]
                if v > bestVal {
                    bestVal = v
                    bestClass = c
                }
            }
            guard bestVal.isFinite else { continue }
            let dst = frame * 3
            switch bestClass {
            case 1: out[dst] = 1
            case 2: out[dst + 1] = 1
            case 3: out[dst + 2] = 1
            case 4: out[dst] = 1; out[dst + 1] = 1
            case 5: out[dst] = 1; out[dst + 2] = 1
            case 6: out[dst + 1] = 1; out[dst + 2] = 1
            default: break
            }
        }
        return out
    }

    static func marginalProbabilities(logits: [Float], numFrames: Int, numClasses: Int = 7) -> [Float] {
        logits.withUnsafeBufferPointer { marginalProbabilities(logits: $0, numFrames: numFrames, numClasses: numClasses) }
    }

    /// Stitch per-chunk 3-slot marginal probabilities across 7.5s overlaps via
    /// optimal L1 slot-to-track assignment and binarize into local speaker turns.
    func aggregateChunks(
        chunkStarts: [Int],
        chunkMarginals: [[Float]],
        numFramesPerChunk: Int,
        totalSamples: Int
    ) -> [SpeakerTurnPartition.Turn] {
        guard !chunkStarts.isEmpty, chunkStarts.count == chunkMarginals.count,
              numFramesPerChunk > 0, totalSamples > 0 else { return [] }
        let halfRF = receptiveFieldSize / 2
        let maxGlobalFrames = max(1, (totalSamples - 1) / receptiveFieldShift + 2)
        var counts = [Int](repeating: 0, count: maxGlobalFrames)
        var totalActive = [Float](repeating: 0, count: maxGlobalFrames)
        var tracks: [[Float]] = []

        @inline(__always)
        func globalFrame(chunkStart: Int, localFrame: Int) -> Int {
            (chunkStart + localFrame * receptiveFieldShift + receptiveFieldShift / 2) / receptiveFieldShift
        }

        for (chunkIdx, startSample) in chunkStarts.enumerated() {
            let marginals = chunkMarginals[chunkIdx]
            guard marginals.count >= numFramesPerChunk * 3 else { continue }

            // Collect valid (non-padded) frame mappings and overlap frames.
            var validFrames: [(local: Int, global: Int)] = []
            validFrames.reserveCapacity(numFramesPerChunk)
            var overlapFrames: [(local: Int, global: Int)] = []
            overlapFrames.reserveCapacity(numFramesPerChunk)
            for lf in 0..<numFramesPerChunk {
                let sampleCenter = startSample + lf * receptiveFieldShift + halfRF
                guard sampleCenter < totalSamples else { break }
                let gf = globalFrame(chunkStart: startSample, localFrame: lf)
                guard gf >= 0, gf < maxGlobalFrames else { continue }
                validFrames.append((lf, gf))
                if counts[gf] > 0 {
                    overlapFrames.append((lf, gf))
                }
            }
            guard !validFrames.isEmpty else { continue }

            // Determine which slots have any meaningful activity in this chunk.
            var slotMax = [Float](repeating: 0, count: 3)
            var slotOverlapSum = [Float](repeating: 0, count: 3)
            for (lf, _) in validFrames {
                let base = lf * 3
                for s in 0..<3 {
                    let v = marginals[base + s]
                    if v > slotMax[s] { slotMax[s] = v }
                }
            }
            for (lf, _) in overlapFrames {
                let base = lf * 3
                for s in 0..<3 { slotOverlapSum[s] += marginals[base + s] }
            }

            // Candidate existing tracks that have non-trivial activity on the overlap.
            var activeTracks: [Int] = []
            var trackOverlapSum: [Float] = []
            if !overlapFrames.isEmpty {
                for t in tracks.indices {
                    var sum: Float = 0
                    for (_, gf) in overlapFrames {
                        sum += tracks[t][gf] / Float(counts[gf])
                    }
                    if sum > 0.05 {
                        activeTracks.append(t)
                        trackOverlapSum.append(sum)
                    }
                }
            }

            // Assign each of the 3 slots to either a distinct existing track index or -1 (new track).
            // Minimize exact global L1 distance across all matched and unmatched tracks:
            //   sum_unmatched(trackSum) + sum_{s->t} dist(s,t) + sum_{s->new} slotSum[s]
            // Equivalent up to constant sum(trackSum) to:
            //   sum_{s->t} (dist(s,t) - trackSum[t]) + sum_{s->new} slotSum[s].
            var assignment = [-1, -1, -1]
            if !overlapFrames.isEmpty && !activeTracks.isEmpty {
                let m = activeTracks.count
                var cost = [[Float]](repeating: [Float](repeating: 0, count: m + 1), count: 3)
                for s in 0..<3 {
                    cost[s][m] = slotOverlapSum[s]
                    for (optIdx, t) in activeTracks.enumerated() {
                        var dist: Float = 0
                        for (lf, gf) in overlapFrames {
                            let avg = tracks[t][gf] / Float(counts[gf])
                            dist += abs(avg - marginals[lf * 3 + s])
                        }
                        // Slight +1e-3 bias favors a fresh track on exact tie (zero overlap).
                        cost[s][optIdx] = dist - trackOverlapSum[optIdx] + 1e-3
                    }
                }
                // Exact search over injective mappings of 3 slots -> top <= 6 tracks (or m for new).
                let candIndices: [Int]
                if m <= 6 {
                    candIndices = Array(0..<m)
                } else {
                    candIndices = (0..<m).sorted { trackOverlapSum[$0] > trackOverlapSum[$1] }
                        .prefix(6).map { $0 }
                }
                let options = candIndices + [m]
                var bestCost = Float.greatestFiniteMagnitude
                var bestChoice = (m, m, m)
                for o0 in options {
                    let c0 = cost[0][o0]
                    for o1 in options where o1 == m || o1 != o0 {
                        let c01 = c0 + cost[1][o1]
                        for o2 in options where o2 == m || (o2 != o0 && o2 != o1) {
                            let total = c01 + cost[2][o2]
                            if total < bestCost {
                                bestCost = total
                                bestChoice = (o0, o1, o2)
                            }
                        }
                    }
                }
                let chosen = [bestChoice.0, bestChoice.1, bestChoice.2]
                for s in 0..<3 {
                    assignment[s] = chosen[s] < m ? activeTracks[chosen[s]] : -1
                }
            }

            // Accumulate slot probabilities onto assigned tracks (creating new tracks when active).
            for s in 0..<3 {
                guard slotMax[s] > 0.05 else { continue }
                let targetTrack: Int
                if assignment[s] >= 0 {
                    targetTrack = assignment[s]
                } else {
                    guard slotMax[s] > 0.5 else { continue }
                    targetTrack = tracks.count
                    tracks.append([Float](repeating: 0, count: maxGlobalFrames))
                }
                for (lf, gf) in validFrames {
                    tracks[targetTrack][gf] += marginals[lf * 3 + s]
                }
            }
            for (lf, gf) in validFrames {
                let base = lf * 3
                totalActive[gf] += marginals[base] + marginals[base + 1] + marginals[base + 2]
                counts[gf] += 1
            }
        }

        // Match sherpa-onnx ComputeSpeakersPerFrame + FinalizeLabels:
        // round half-up (`mean + 0.5`) so 1/2 overlapping chunks stays active at turn edges,
        // then pick the top-k active tracks for each frame.
        var activeMask: [[Bool]] = tracks.map { _ in [Bool](repeating: false, count: maxGlobalFrames) }
        for gf in 0..<maxGlobalFrames where counts[gf] > 0 {
            let k = min(tracks.count, Int((totalActive[gf] / Float(counts[gf])) + 0.5))
            guard k > 0 else { continue }
            var chosen = [Bool](repeating: false, count: tracks.count)
            for _ in 0..<k {
                var bestTrack = -1
                var bestScore: Float = 0
                for t in tracks.indices where !chosen[t] && tracks[t][gf] > bestScore {
                    bestScore = tracks[t][gf]
                    bestTrack = t
                }
                guard bestTrack >= 0 else { break }
                chosen[bestTrack] = true
                activeMask[bestTrack][gf] = true
            }
        }

        // Bridge short pauses (< minDurationOff) on the same track unless another track is active in the gap.
        let maxGapFrames = max(0, Int((minDurationOff * Double(sampleRate) / Double(receptiveFieldShift)).rounded(.down)))
        if maxGapFrames > 0 {
            for t in activeMask.indices {
                var f = 0
                while f < maxGlobalFrames {
                    if !activeMask[t][f] { f += 1; continue }
                    while f < maxGlobalFrames && activeMask[t][f] { f += 1 }
                    let gapStart = f
                    while f < maxGlobalFrames && !activeMask[t][f] { f += 1 }
                    let gapEnd = f
                    guard gapEnd < maxGlobalFrames, gapEnd - gapStart <= maxGapFrames else { continue }
                    let otherActive = activeMask.indices.contains { other in
                        other != t && (gapStart..<gapEnd).contains { activeMask[other][$0] }
                    }
                    if !otherActive {
                        for gf in gapStart..<gapEnd { activeMask[t][gf] = true }
                    }
                }
            }
        }

        // Extract sample intervals and filter out segments shorter than minDurationOn.
        let minOnSamples = max(1, Int((minDurationOn * Double(sampleRate)).rounded()))
        var turns: [SpeakerTurnPartition.Turn] = []
        for t in activeMask.indices {
            var f = 0
            while f < maxGlobalFrames {
                guard activeMask[t][f] else { f += 1; continue }
                let startFrame = f
                while f < maxGlobalFrames && activeMask[t][f] { f += 1 }
                let endFrame = f
                let lower = max(0, min(totalSamples, startFrame * receptiveFieldShift + halfRF))
                let upper = max(lower, min(totalSamples, endFrame * receptiveFieldShift + halfRF))
                if upper - lower >= minOnSamples {
                    turns.append(SpeakerTurnPartition.Turn(range: lower..<upper, speaker: t))
                }
            }
        }
        return turns.sorted {
            if $0.range.lowerBound != $1.range.lowerBound { return $0.range.lowerBound < $1.range.lowerBound }
            return $0.range.upperBound < $1.range.upperBound
        }
    }
}
