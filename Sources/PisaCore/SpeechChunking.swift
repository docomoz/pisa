import Foundation

/// Bound recognition work without cutting a turn at an arbitrary sample.
/// The last four seconds before a limit are searched for a quiet 100 ms gap.
enum SpeechChunking {
    static func ranges(in samples: [Float], range: Range<Int>, sampleRate: Int = 16000,
                       maximumDuration: Double = 24) -> [Range<Int>] {
        guard sampleRate > 0, maximumDuration.isFinite, maximumDuration >= 1,
              range.lowerBound >= 0, range.upperBound <= samples.count, !range.isEmpty else { return [] }
        let limit = Int(maximumDuration * Double(sampleRate))
        var cursor = range.lowerBound
        var result: [Range<Int>] = []
        // A one-second grace keeps an almost complete utterance together. In
        // particular, splitting a trailing year/number destroys its context.
        while range.upperBound - cursor > limit + sampleRate {
            // Do not strand a tiny final fragment that loses its linguistic context.
            let latest = min(cursor + limit, range.upperBound - sampleRate)
            let earliest = max(cursor + sampleRate, latest - 4 * sampleRate)
            let cut = quietBoundary(in: samples, search: earliest..<latest, sampleRate: sampleRate)
            result.append(cursor..<cut)
            cursor = cut
        }
        if cursor < range.upperBound { result.append(cursor..<range.upperBound) }
        return result
    }

    static func quietBoundary(in samples: [Float], search: Range<Int>, sampleRate: Int) -> Int {
        let width = max(1, sampleRate / 10)
        guard search.count >= width else { return search.upperBound }
        let step = max(1, sampleRate / 100)
        var energy = samples[search.lowerBound..<(search.lowerBound + width)].reduce(0.0) { $0 + Double($1) * Double($1) }
        var bestEnergy = energy
        var best = search.lowerBound + width / 2
        var position = search.lowerBound
        for next in stride(from: search.lowerBound + step, through: search.upperBound - width, by: step) {
            for index in position..<next {
                energy -= Double(samples[index]) * Double(samples[index])
                energy += Double(samples[index + width]) * Double(samples[index + width])
            }
            position = next
            // Prefer the later cut when several positions share the same silence.
            if energy <= bestEnergy + 1e-12 {
                bestEnergy = energy; best = next + width / 2
            }
        }
        return best
    }

    /// Partition a long remote track into bounded diarization windows (~45..60s)
    /// preferring the quietest pause near the upper end of each search interval
    /// instead of cutting blindly at fixed 60-second offsets mid-word.
    static func remoteWindows(totalSamples: Int, sampleRate: Int = 16000,
                              minimumWindow: Double = 45, maximumWindow: Double = 60,
                              readSlice: (Range<Int>) -> [Float]) -> [Range<Int>] {
        guard totalSamples > 0 else { return [] }
        return remoteWindows(in: 0..<totalSamples, sampleRate: sampleRate,
                             minimumWindow: minimumWindow, maximumWindow: maximumWindow,
                             readSlice: readSlice)
    }

    /// Partition an arbitrary speech span `[lowerBound..<upperBound)` of a remote
    /// track into bounded diarization windows (~45..60s) preferring quiet pauses.
    static func remoteWindows(in span: Range<Int>, sampleRate: Int = 16000,
                              minimumWindow: Double = 45, maximumWindow: Double = 60,
                              readSlice: (Range<Int>) -> [Float]) -> [Range<Int>] {
        guard !span.isEmpty, span.lowerBound >= 0, sampleRate > 0,
              minimumWindow.isFinite, maximumWindow.isFinite,
              minimumWindow >= 1, maximumWindow >= minimumWindow else { return [] }
        let maxSamples = Int(maximumWindow * Double(sampleRate))
        let minSamples = Int(minimumWindow * Double(sampleRate))
        guard span.count > maxSamples else { return [span] }
        var cursor = span.lowerBound
        var windows: [Range<Int>] = []
        while span.upperBound - cursor > maxSamples {
            let latest = min(cursor + maxSamples, span.upperBound - sampleRate)
            let earliest = max(cursor + minSamples, latest - 12 * sampleRate)
            let cut: Int
            if latest > earliest + sampleRate / 5 {
                let slice = readSlice(earliest..<latest)
                if slice.count >= sampleRate / 5 {
                    let localCut = quietBoundary(in: slice, search: 0..<slice.count, sampleRate: sampleRate)
                    cut = min(latest, max(earliest, earliest + localCut))
                } else {
                    cut = latest
                }
            } else {
                cut = latest
            }
            windows.append(cursor..<cut)
            cursor = cut
        }
        if cursor < span.upperBound {
            windows.append(cursor..<span.upperBound)
        }
        return windows
    }

    struct CoherentTurnInput {
        var start: Double
        var end: Double
        var isMic: Bool
        var recoveredSpeech: Bool
        var speakerEvidenceIsMixed: Bool?
        var embedding: [Float]?
        var embeddingDuration: Double?
        let requiresSpeakerSimilarity: Bool

        init(start: Double, end: Double, isMic: Bool, recoveredSpeech: Bool,
             speakerEvidenceIsMixed: Bool? = nil, embedding: [Float]? = nil,
             embeddingDuration: Double? = nil, requiresSpeakerSimilarity: Bool? = nil) {
            self.start = start
            self.end = end
            self.isMic = isMic
            self.recoveredSpeech = recoveredSpeech
            self.speakerEvidenceIsMixed = speakerEvidenceIsMixed
            self.embedding = embedding
            self.embeddingDuration = embeddingDuration
            self.requiresSpeakerSimilarity = requiresSpeakerSimilarity ?? !isMic
        }
    }

    /// Group consecutive same-speaker fragments separated by a brief pause into
    /// coherent turns up to `maxDuration` seconds. Never merges across overlaps,
    /// recovered speech, mixed speaker evidence, or distinct speakers when similarity is required.
    static func coherentTurnGroups(_ turns: [CoherentTurnInput],
                                   maxPause: Double = 1.2,
                                   maxDuration: Double = 26.0,
                                   minSpeakerSimilarity: Float = 0.72) -> [[Int]] {
        guard !turns.isEmpty else { return [] }
        func hasOverlap(outside allowed: Set<Int>, start: Double, end: Double) -> Bool {
            turns.indices.contains { other in
                !allowed.contains(other) && turns[other].start < end && turns[other].end > start
            }
        }
        var groups: [[Int]] = [[0]]
        var index = 1
        while index < turns.count {
            let candidate = turns[index]
            let group = groups[groups.count - 1]
            let first = turns[group[0]]
            let previous = turns[group[group.count - 1]]
            let gap = candidate.start - previous.end
            let combinedDuration = candidate.end - first.start
            let canMergeBase = first.isMic == candidate.isMic
                && !previous.recoveredSpeech && !candidate.recoveredSpeech
                && previous.speakerEvidenceIsMixed != true && candidate.speakerEvidenceIsMixed != true
                && gap >= -0.02 && gap < maxPause
                && combinedDuration <= maxDuration
            let requiresSimilarity = first.requiresSpeakerSimilarity || candidate.requiresSpeakerSimilarity

            if !requiresSimilarity {
                if canMergeBase && !hasOverlap(outside: Set(group).union([index]), start: first.start, end: candidate.end) {
                    groups[groups.count - 1].append(index)
                } else {
                    groups.append([index])
                }
                index += 1
                continue
            }

            let groupBest = group
                .compactMap { i -> (vector: [Float], duration: Double)? in
                    guard let v = turns[i].embedding else { return nil }
                    return (v, turns[i].embeddingDuration ?? (turns[i].end - turns[i].start))
                }
                .max(by: { $0.duration < $1.duration })?.vector

            if canMergeBase,
               !hasOverlap(outside: Set(group).union([index]), start: first.start, end: candidate.end),
               let groupEmb = groupBest, let candEmb = candidate.embedding,
               VoiceMatcher.similarity(groupEmb, candEmb) >= minSpeakerSimilarity {
                groups[groups.count - 1].append(index)
                index += 1
                continue
            }

            // Absorb a short (<1.5s) unembedded bridge between two verified same-speaker anchors.
            if index + 1 < turns.count,
               candidate.embedding == nil,
               candidate.end - candidate.start < 1.5,
               !previous.recoveredSpeech && !candidate.recoveredSpeech && !turns[index + 1].recoveredSpeech,
               previous.speakerEvidenceIsMixed != true && candidate.speakerEvidenceIsMixed != true
                && turns[index + 1].speakerEvidenceIsMixed != true {
                let next = turns[index + 1]
                let gap1 = candidate.start - previous.end
                let gap2 = next.start - candidate.end
                if first.isMic == candidate.isMic && first.isMic == next.isMic,
                   gap1 >= -0.02 && gap1 <= 0.85,
                   gap2 >= -0.02 && gap2 <= 0.85,
                   (next.end - first.start) <= maxDuration,
                   !hasOverlap(outside: Set(group).union([index, index + 1]), start: first.start, end: next.end),
                   let groupEmb = groupBest, let nextEmb = next.embedding,
                   VoiceMatcher.similarity(groupEmb, nextEmb) >= max(minSpeakerSimilarity, 0.75) {
                    groups[groups.count - 1].append(index)
                    groups[groups.count - 1].append(index + 1)
                    index += 2
                    continue
                }
            }

            groups.append([index])
            index += 1
        }
        return groups
    }

    struct AcousticWindowTurn: Equatable {
        let sampleLower: Int
        let sampleUpper: Int
        let speechStart: Double
        let speechEnd: Double

        init(sampleLower: Int, sampleUpper: Int, speechStart: Double, speechEnd: Double) {
            self.sampleLower = sampleLower
            self.sampleUpper = sampleUpper
            self.speechStart = speechStart
            self.speechEnd = speechEnd
        }
    }

    struct AcousticWindowGroup: Equatable {
        let indices: Range<Int>
        let sampleLower: Int
        let sampleUpper: Int
    }

    /// Pack consecutive non-overlapping turns within one range/window into
    /// bounded 20-28s acoustic windows so Parakeet and GigaAM see full sentence
    /// context across brief pauses and tight diarization cuts.
    static func acousticWindows(
        _ turns: [AcousticWindowTurn],
        maxPause: Double = 1.2,
        maxWindowSamples: Int = Int(27.5 * 16_000)
    ) -> [AcousticWindowGroup] {
        guard !turns.isEmpty else { return [] }
        var windows: [AcousticWindowGroup] = []
        var startIndex = 0
        var winLower = turns[0].sampleLower
        var winUpper = turns[0].sampleUpper

        for index in 1..<turns.count {
            let prev = turns[index - 1]
            let next = turns[index]
            let pause = next.speechStart - prev.speechEnd
            let proposedLower = min(winLower, next.sampleLower)
            let proposedUpper = max(winUpper, next.sampleUpper)
            let canGroup = pause >= -0.0001
                && pause <= maxPause
                && next.sampleLower >= prev.sampleLower
                && proposedUpper - proposedLower <= maxWindowSamples
            if canGroup {
                winLower = proposedLower
                winUpper = proposedUpper
            } else {
                windows.append(AcousticWindowGroup(indices: startIndex..<index, sampleLower: winLower, sampleUpper: winUpper))
                startIndex = index
                winLower = next.sampleLower
                winUpper = next.sampleUpper
            }
        }
        windows.append(AcousticWindowGroup(indices: startIndex..<turns.count, sampleLower: winLower, sampleUpper: winUpper))
        return windows
    }
}
