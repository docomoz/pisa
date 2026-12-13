import Foundation

/// A replay is tied to two neighboring excerpts and to the exact samples used
/// by their recognizers. Its timing uses the track clock until final edit.
struct RecognitionBoundaryWindow {
    static let maximumShift = 0.75
    private static let rate = 16_000.0
    private static let adjoiningTolerance = 0.035
    let cut: Double
    let samples: Range<Int>
    let offset: Double
    let isRecovered: Bool
    let legacyRecoveredTextOnly: Bool
    let isRecoveredDuplicate: Bool
    let sharedAudio: Range<Double>
    var lowerBound: Double { Double(samples.lowerBound) / Self.rate }
    var upperBound: Double { Double(samples.upperBound) / Self.rate }

    init?(left: TranscriptSegment, right: TranscriptSegment, leftAudio: Range<Double>, rightAudio: Range<Double>,
          offset: Double, recovered: Bool, committableThrough: Double?, allowLegacyRecoveredTextOnly: Bool = false) {
        guard let file = left.audioFile, file == right.audioFile, left.speaker == right.speaker,
              left.speakerEvidenceIsMixed != true, right.speakerEvidenceIsMixed != true,
              left.start.isFinite, left.end.isFinite, right.start.isFinite, right.end.isFinite, offset.isFinite,
              left.start < left.end, right.start < right.end,
              right.start >= left.end - 1 / Self.rate,
              right.start - left.end <= Self.adjoiningTolerance,
              right.end <= (committableThrough ?? .infinity),
              let a = left.embedding, let b = right.embedding,
              let leftDuration = left.embeddingDuration, let rightDuration = right.embeddingDuration,
              leftDuration.isFinite, rightDuration.isFinite, leftDuration >= 1, rightDuration >= 1 else { return nil }
        let similarity = VoiceMatcher.similarity(a, b)
        guard similarity.isFinite else { return nil }
        // The text-only fallback uses the same similarity as adjacent-turn
        // grouping and the minimum independent duration from speaker recovery.
        // It never qualifies an ordinary cut or moves its timestamps.
        let legacyRecoveredTextOnly = similarity < 0.85
        if legacyRecoveredTextOnly {
            guard allowLegacyRecoveredTextOnly, recovered, similarity >= 0.72,
                  leftDuration >= 3, rightDuration >= 3,
                  abs(right.start - left.end) <= 1 / Self.rate else { return nil }
        }
        let cut = left.end - offset + (right.start - left.end) / 2
        let lower = max(leftAudio.lowerBound, cut - 2)
        let upper = min(rightAudio.upperBound, cut + 2)
        guard lower.isFinite, upper.isFinite, lower >= 0, upper <= Double(Int.max / 32_000),
              lower < cut - 0.35, upper > cut + 0.35 else { return nil }
        let samples = Int((lower * Self.rate).rounded())..<Int((upper * Self.rate).rounded())
        let overlapLower = max(leftAudio.lowerBound, rightAudio.lowerBound, Double(samples.lowerBound) / Self.rate)
        let overlapUpper = min(leftAudio.upperBound, rightAudio.upperBound, Double(samples.upperBound) / Self.rate)
        if recovered {
            guard overlapLower < cut, overlapUpper > cut else { return nil }
            sharedAudio = overlapLower..<overlapUpper
        } else {
            // A recheck is for a cut between excerpts. Large preroll or a
            // separate unrecognized span between them is different evidence.
            guard abs(leftAudio.upperBound - cut) <= 0.12,
                  abs(rightAudio.lowerBound - cut) <= 0.12 else { return nil }
            sharedAudio = (Double(samples.lowerBound) / Self.rate)..<(Double(samples.upperBound) / Self.rate)
        }
        self.cut = cut
        self.samples = samples
        self.offset = offset
        self.isRecovered = recovered
        self.legacyRecoveredTextOnly = legacyRecoveredTextOnly
        isRecoveredDuplicate = false
    }

    /// Only call for adjoining pieces of the same recovered gap. Use both
    /// original input bounds, so timing can establish which clip saw an edge
    /// of the word that the other clip could not have heard.
    init?(duplicateLeft left: TranscriptSegment, right: TranscriptSegment,
          leftAudio: Range<Double>, rightAudio: Range<Double>, offset: Double) {
        guard let file = left.audioFile, file == right.audioFile,
              left.speakerEvidenceIsMixed != true, right.speakerEvidenceIsMixed != true,
              left.start.isFinite, left.end.isFinite, right.start.isFinite, right.end.isFinite, offset.isFinite,
              left.start < left.end, right.start < right.end,
              abs(right.start - left.end) <= 1 / Self.rate else { return nil }
        let cut = left.end - offset + (right.start - left.end) / 2
        guard leftAudio.lowerBound.isFinite, rightAudio.upperBound.isFinite,
              leftAudio.lowerBound >= 0, rightAudio.upperBound <= Double(Int.max / 32_000),
              leftAudio.lowerBound < rightAudio.lowerBound, rightAudio.lowerBound < cut,
              cut < leftAudio.upperBound, leftAudio.upperBound < rightAudio.upperBound,
              rightAudio.upperBound - leftAudio.lowerBound <= 12 else { return nil }
        self.cut = cut
        self.offset = offset
        samples = Int((leftAudio.lowerBound * Self.rate).rounded())..<Int((rightAudio.upperBound * Self.rate).rounded())
        sharedAudio = rightAudio.lowerBound..<leftAudio.upperBound
        isRecovered = true
        legacyRecoveredTextOnly = false
        isRecoveredDuplicate = true
    }

    func isIsolated(left: Int, right: Int, in segments: [TranscriptSegment], intervals: RecognitionTurnIntervals,
                    evidence: Range<Double>? = nil) -> Bool {
        let lower = max(lowerBound, evidence?.lowerBound ?? lowerBound) + offset
        let upper = min(upperBound, evidence?.upperBound ?? upperBound) + offset
        return !intervals.intersecting(lower, upper).contains { i in
            i != left && i != right && segments[i].start < upper && segments[i].end > lower
        }
    }

    func shouldReplay(preparing: Bool, hasBoundaryEvidence: Bool) -> Bool {
        // A corroborated recovered cut has shared physical audio. Its tokens
        // can still change in deferred verification, so precompute its replay
        // while the acoustic model is resident. Applying an edit always
        // requires matching the final tokens.
        hasBoundaryEvidence || (preparing && isRecovered && !legacyRecoveredTextOnly)
    }

    /// Energy is only a cheap veto for silence when neither excerpt supplied
    /// a fragment. Word identity still comes from the two independent decodes.
    func hasActiveSound(in gap: Range<Double>, clip: [Float]) -> Bool {
        guard clip.count == samples.count else { return false }
        let frame = 160
        let center = Int(((cut - lowerBound) * Self.rate).rounded())
        let first = max(0, center - 8_000)
        let last = min(clip.count, center + 8_000)
        let frames = stride(from: first, to: max(first, last - frame + 1), by: frame).map { start in
            clip[start..<(start + frame)].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(frame)
        }
        guard !frames.isEmpty else { return false }
        let ordered = frames.sorted()
        let threshold = max(1e-8, ordered[ordered.count * 3 / 4] / 12)
        var consecutive = 0
        for (i, power) in frames.enumerated() {
            let begin = lowerBound + Double(first + i * frame) / Self.rate
            let end = begin + Double(frame) / Self.rate
            if gap.contains(begin), end <= gap.upperBound, power > threshold {
                consecutive += 1
                if consecutive >= 4 { return true }
            } else {
                consecutive = 0
            }
        }
        return false
    }

    func retimedCut(_ trackCut: Double, left: TranscriptSegment, right: TranscriptSegment) -> Double? {
        let meetingCut = trackCut + offset
        guard !legacyRecoveredTextOnly, !isRecoveredDuplicate,
              trackCut.isFinite, abs(trackCut - cut) <= Self.maximumShift,
              trackCut > lowerBound, trackCut < upperBound,
              meetingCut - left.start >= 0.35, right.end - meetingCut >= 0.35 else { return nil }
        return meetingCut
    }
}

/// Remove shared decoding context only when independently timed audio proves
/// that two boundary tokens refer to one physical word crossing the same cut.
enum RecognitionBoundaryOverlap {
    struct RecoveredDuplicateRemoval {
        enum Side: Equatable { case left, right }
        let side: Side
        let text: String
        let evidence: Range<Double>
    }

    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{M}\p{N}]+)?"#)

    private static func matches(_ text: String) -> [NSTextCheckingResult] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
    private static func canonical(_ word: String) -> String {
        word.precomposedStringWithCanonicalMapping.lowercased()
    }
    private static func token(_ match: NSTextCheckingResult, in text: String) -> String {
        canonical((text as NSString).substring(with: match.range))
    }
    // Acoustic decoding can omit ё before final transcript spelling is applied.
    // Only dictionary forms without a competing е spelling are interchangeable.
    private static func sameAcousticWord(_ lhs: String, _ rhs: String) -> Bool {
        let a = canonical(lhs), b = canonical(rhs)
        if a == b { return true }
        guard a.contains("ё") || b.contains("ё"),
              a.replacingOccurrences(of: "ё", with: "е") == b.replacingOccurrences(of: "ё", with: "е") else { return false }
        let firstSpelling = TranscriptOrthography.yoSpelling(for: a[...]) ?? a
        let secondSpelling = TranscriptOrthography.yoSpelling(for: b[...]) ?? b
        return firstSpelling == secondSpelling
    }

    static func candidate(left: String, right: String) -> String? {
        let a = matches(left), b = matches(right)
        guard a.count >= 2, b.count >= 2, let last = a.last, let first = b.first else { return nil }
        let word = token(last, in: left)
        // A wider decode can collapse repeated negation, confirmations, or stutters.
        guard word.count >= 4, word.allSatisfy(\.isLetter), token(first, in: right) == word,
              !RecognitionNumeral.isProtected(word), !RecognitionNegation.isRussian(word), !RecognitionNegation.isEnglish(word),
              let leftRange = Range(last.range, in: left), let rightRange = Range(first.range, in: right),
              let secondRange = Range(b[1].range, in: right) else { return nil }
        let dashes: Set<Character> = ["-", "‐", "‑", "‒", "–", "—"]
        func touchesCompound(_ range: Range<String.Index>, in text: String) -> Bool {
            (range.lowerBound > text.startIndex && dashes.contains(text[text.index(before: range.lowerBound)])) ||
            (range.upperBound < text.endIndex && dashes.contains(text[range.upperBound]))
        }
        guard !touchesCompound(leftRange, in: left), !touchesCompound(rightRange, in: right) else { return nil }
        // Removing a word must not leave the rest of a quotation or parenthesis
        // without its opening delimiter. A fully quoted single token is safe.
        let prefix = right[..<rightRange.lowerBound]
        let following = right[rightRange.upperBound..<secondRange.lowerBound]
        let pairs: [(Character, Character)] = [("«", "»"), ("“", "”"), ("\"", "\""), ("(", ")"), ("[", "]"), ("{", "}")]
        guard pairs.allSatisfy({ prefix.contains($0.0) == following.contains($0.1) }) else { return nil }
        return word
    }

    private static func overlaps(_ token: RecognitionTimedWord, _ range: Range<Double>) -> Bool {
        token.start.isFinite && token.end.isFinite && token.end > token.start &&
        token.start < range.upperBound && token.end > range.lowerBound
    }

    private static func duplicateWord(left: String, right: String, leftWords: [RecognitionTimedWord],
                                      rightWords: [RecognitionTimedWord], cut: Double, sharedAudio: Range<Double>) -> String? {
        guard let word = candidate(left: left, right: right), cut.isFinite,
              sharedAudio.lowerBound.isFinite, sharedAudio.upperBound.isFinite,
              sharedAudio.lowerBound < cut, sharedAudio.upperBound > cut,
              leftWords.count >= 2, rightWords.count >= 2,
              let a = leftWords.last, let b = rightWords.first,
              sameAcousticWord(a.text, word), sameAcousticWord(b.text, word),
              overlaps(a, sharedAudio), overlaps(b, sharedAudio) else { return nil }
        return word
    }

    static func canRereadDuplicate(left: String, right: String, leftWords: [RecognitionTimedWord],
                                   rightWords: [RecognitionTimedWord], cut: Double, sharedAudio: Range<Double>) -> Bool {
        duplicateWord(left: left, right: right, leftWords: leftWords, rightWords: rightWords,
                      cut: cut, sharedAudio: sharedAudio) != nil
    }

    private static func jointDuplicateIndex(word: String, leftWords: [RecognitionTimedWord],
                                            rightWords: [RecognitionTimedWord], unionWords: [RecognitionTimedWord],
                                            cut: Double) -> Int? {
        guard let a = leftWords.last, let b = rightWords.first else { return nil }
        let neighborhood = min(a.start, b.start)..<max(a.end, b.end)
        let occurrences = unionWords.indices.filter {
            overlaps(unionWords[$0], neighborhood) && sameAcousticWord(unionWords[$0].text, word)
        }
        guard occurrences.count == 1, let index = occurrences.first,
              index > 0, index + 1 < unionWords.count else { return nil }
        let actual = unionWords[index]
        guard actual.start < cut, actual.end > cut,
              overlaps(a, actual.start..<actual.end), overlaps(b, actual.start..<actual.end),
              sameAcousticWord(unionWords[index - 1].text, leftWords[leftWords.count - 2].text),
              sameAcousticWord(unionWords[index + 1].text, rightWords[1].text) else { return nil }
        return index
    }

    static func revisedRight(left: String, right: String, leftWords: [RecognitionTimedWord],
                             rightWords: [RecognitionTimedWord], unionWords: [RecognitionTimedWord],
                             cut: Double, sharedAudio: Range<Double>) -> String? {
        guard let word = duplicateWord(left: left, right: right, leftWords: leftWords, rightWords: rightWords,
                                       cut: cut, sharedAudio: sharedAudio),
              jointDuplicateIndex(word: word, leftWords: leftWords, rightWords: rightWords,
                                  unionWords: unionWords, cut: cut) != nil else { return nil }
        guard let first = matches(right).first, let range = Range(first.range, in: right) else { return nil }
        var suffix = right[range.upperBound...]
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:.!?—–-»”\")]}"))
        while let scalar = suffix.unicodeScalars.first, separators.contains(scalar) {
            suffix = suffix.dropFirst()
        }
        return suffix.isEmpty ? nil : String(suffix)
    }

    private static func recoveredDuplicateWord(left: String, right: String, leftWords: [RecognitionTimedWord],
                                              rightWords: [RecognitionTimedWord], cut: Double, sharedAudio: Range<Double>,
                                              protectsToken: (String) -> Bool) -> String? {
        guard let word = duplicateWord(left: left, right: right, leftWords: leftWords, rightWords: rightWords,
                                       cut: cut, sharedAudio: sharedAudio),
              !protectsToken(word), let a = leftWords.last, let b = rightWords.first,
              min(a.end, b.end, sharedAudio.upperBound) - max(a.start, b.start, sharedAudio.lowerBound) >= 0.04
        else { return nil }
        return word
    }

    static func canRereadRecoveredDuplicate(left: String, right: String, leftWords: [RecognitionTimedWord],
                                            rightWords: [RecognitionTimedWord], cut: Double, sharedAudio: Range<Double>,
                                            protectsToken: (String) -> Bool = { _ in false }) -> Bool {
        recoveredDuplicateWord(left: left, right: right, leftWords: leftWords, rightWords: rightWords,
                               cut: cut, sharedAudio: sharedAudio, protectsToken: protectsToken) != nil
    }

    static func recoveredDuplicate(left: String, right: String, leftWords: [RecognitionTimedWord],
                                   rightWords: [RecognitionTimedWord], unionWords: [RecognitionTimedWord], reread: String,
                                   cut: Double, sharedAudio: Range<Double>,
                                   protectsToken: (String) -> Bool = { _ in false }) -> RecoveredDuplicateRemoval? {
        guard let word = recoveredDuplicateWord(left: left, right: right, leftWords: leftWords, rightWords: rightWords,
                                               cut: cut, sharedAudio: sharedAudio, protectsToken: protectsToken),
              let index = jointDuplicateIndex(word: word, leftWords: leftWords, rightWords: rightWords,
                                              unionWords: unionWords, cut: cut),
              let a = leftWords.last, let b = rightWords.first else { return nil }
        let actual = unionWords[index]
        let before = unionWords[index - 1], after = unionWords[index + 1]
        let duration = actual.end - actual.start
        guard before.start.isFinite, after.end.isFinite, before.start < before.end, after.start < after.end,
              before.end <= actual.start, actual.end <= after.start,
              [a, b].allSatisfy({ min($0.end, actual.end) - max($0.start, actual.start) >= ($0.end - $0.start) / 2 })
        else { return nil }

        func uniqueIndex(of target: String, in words: [String]) -> Int? {
            let hits = words.indices.filter { sameAcousticWord(words[$0], target) }
            return hits.count == 1 ? hits[0] : nil
        }
        let acoustic = unionWords.map(\.text)
        let primary = matches(reread).map { token($0, in: reread) }
        guard uniqueIndex(of: before.text, in: acoustic) == index - 1,
              uniqueIndex(of: after.text, in: acoustic) == index + 1,
              let first = uniqueIndex(of: before.text, in: primary),
              let last = uniqueIndex(of: after.text, in: primary),
              last == first + 2, sameAcousticWord(primary[first + 1], word) else { return nil }

        // Keep the existing copy whose excerpt independently contains
        // the dominant part and one acoustic edge outside the other input.
        let minimumCore = duration * (2.0 / 3)
        let side: RecoveredDuplicateRemoval.Side
        let source: String
        if cut - actual.start >= minimumCore, actual.start <= sharedAudio.lowerBound - 0.04,
           a.start <= sharedAudio.lowerBound - 0.04, abs(a.start - actual.start) <= 0.12 {
            side = .right
            source = right
        } else if actual.end - cut >= minimumCore, actual.end >= sharedAudio.upperBound + 0.04,
                  b.end >= sharedAudio.upperBound + 0.04, abs(b.end - actual.end) <= 0.12 {
            side = .left
            source = left
        } else { return nil }
        guard let text = removingUnpunctuatedCopy(from: source, side: side) else { return nil }
        let evidenceStart = min(before.start, sharedAudio.lowerBound) - 0.12
        let evidenceEnd = max(after.end, sharedAudio.upperBound) + 0.12
        return RecoveredDuplicateRemoval(side: side, text: text, evidence: evidenceStart..<evidenceEnd)
    }

    private static func removingUnpunctuatedCopy(from text: String, side: RecoveredDuplicateRemoval.Side) -> String? {
        let words = matches(text)
        guard words.count >= 2 else { return nil }
        if side == .right {
            guard let duplicate = Range(words[0].range, in: text), let neighbor = Range(words[1].range, in: text),
                  text[..<duplicate.lowerBound].allSatisfy(\.isWhitespace),
                  text[duplicate.upperBound..<neighbor.lowerBound].allSatisfy(\.isWhitespace) else { return nil }
            return String(text[neighbor.lowerBound...])
        }
        guard let duplicate = Range(words[words.count - 1].range, in: text),
              let neighbor = Range(words[words.count - 2].range, in: text),
              text[neighbor.upperBound..<duplicate.lowerBound].allSatisfy(\.isWhitespace),
              text[duplicate.upperBound...].allSatisfy({ $0.isWhitespace || ".!?…".contains($0) }) else { return nil }
        return String(text[..<neighbor.upperBound]) + text[duplicate.upperBound...]
    }
}
