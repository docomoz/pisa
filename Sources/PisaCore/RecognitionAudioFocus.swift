import Foundation

/// Finds audio using uniquely matched surrounding words, never proportional text positions.
enum RecognitionAudioFocus {
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{M}\p{N}]+)?"#)
    private static func key(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "’", with: "'")
    }

    struct Window: Equatable {
        let target: Range<String.Index>
        let audioRange: Range<Double>
    }

    struct Probe {
        let target: Range<String.Index>
        let candidate: String?
        let revisedTarget: Bool
    }

    static func coversAll(_ targets: [Range<String.Index>], with probes: [Probe], original: String) -> Bool {
        guard !targets.isEmpty, targets.count == probes.count else { return false }
        let covered = Set(probes.compactMap { probe -> Range<String.Index>? in
            if probe.revisedTarget { return probe.target }
            guard let candidate = probe.candidate,
                  anchorsMatched(original: original, target: probe.target, in: candidate) else { return nil }
            return probe.target
        })
        return targets.allSatisfy(covered.contains)
    }

    static func ranges(original: String, targets: [Range<String.Index>], words: [RecognitionTimedWord], duration: Double) -> [Range<Double>] {
        windows(original: original, targets: targets, words: words, duration: duration).map(\.audioRange)
    }

    static func windows(original: String, targets: [Range<String.Index>], words: [RecognitionTimedWord], duration: Double) -> [Window] {
        guard duration.isFinite, duration >= 1, !words.isEmpty,
              words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start && $0.end <= duration }),
              zip(words, words.dropFirst()).allSatisfy({ $0.end <= $1.start }) else { return [] }
        let matches = pattern.matches(in: original, range: NSRange(original.startIndex..., in: original))
        let source = matches.compactMap { Range($0.range, in: original) }
        let sourceKeys = source.map { key(String(original[$0])) }
        let audioKeys = words.map { key($0.text) }
        let targetRanges = targets.map { NSRange($0, in: original) }
        guard targetRanges.allSatisfy({ $0.location != NSNotFound && $0.length > 0 }),
              !targetRanges.indices.contains(where: { i in targetRanges.indices.contains(where: { j in i < j && NSIntersectionRange(targetRanges[i], targetRanges[j]).length > 0 }) }) else { return [] }
        func occurrences(_ sequence: [String]) -> [Int] {
            guard sequence.count <= audioKeys.count else { return [] }
            return (0...(audioKeys.count - sequence.count)).filter { audioKeys[$0..<($0 + sequence.count)].elementsEqual(sequence) }
        }
        func anchor(_ preferred: [String], fallback: [String]) -> (Int, Int)? {
            if preferred.count == 3 {
                let found = occurrences(preferred)
                if found.count > 1 { return nil }
                if let index = found.first { return (index, 3) }
            }
            let found = occurrences(fallback)
            guard found.count == 1, let index = found.first else { return nil }
            return (index, 2)
        }
        var result: [Window] = []
        for (sourceTarget, target) in zip(targets, targetRanges) {
            if result.count == 3 { break }
            let selected = matches.indices.filter { NSIntersectionRange(matches[$0].range, target).length > 0 }
            guard let first = selected.first, let last = selected.last,
                  selected.count <= 3,
                  NSUnionRange(matches[first].range, matches[last].range) == target else { continue }
            // At a region edge, use its real audio boundary and three unique
            // words on the other side. Requiring two anchors on both sides
            // silently excluded the first and last words from every reread.
            // This only chooses audio; callers still require independent
            // agreement before changing any transcript text.
            if first < 2, last + 3 < source.count {
                let right = Array(sourceKeys[(last + 1)...(last + 3)])
                let found = occurrences(right)
                if found.count == 1, let index = found.first,
                   (first...(first + 4)).contains(index),
                   audioKeys.prefix(first).elementsEqual(sourceKeys.prefix(first)) {
                    let end = min(duration, words[index + 2].end + 0.5)
                    if (1...12).contains(end) { result.append(Window(target: sourceTarget, audioRange: 0..<end)) }
                }
                continue
            }
            let trailing = source.count - last - 1
            if trailing < 2, first >= 3 {
                let left = Array(sourceKeys[(first - 3)..<first])
                let found = occurrences(left)
                if found.count == 1, let index = found.first,
                   (trailing...(trailing + 4)).contains(words.count - index - 3),
                   audioKeys.suffix(trailing).elementsEqual(sourceKeys.suffix(trailing)) {
                    let start = max(0, words[index].start - 0.5)
                    if (1...12).contains(duration - start) { result.append(Window(target: sourceTarget, audioRange: start..<duration)) }
                }
                continue
            }
            guard first >= 2, last + 2 < source.count else { continue }
            // Adjacent words can share the same recognition error (a fused
            // name/preposition, for example). Search a bounded distance for
            // real, unique acoustic anchors instead of guessing timestamps.
            let left = (0...4).lazy.compactMap { gap -> (Int, Int)? in
                let end = first - gap
                guard end >= 2 else { return nil }
                return anchor(end >= 3 ? Array(sourceKeys[(end - 3)..<end]) : [],
                              fallback: Array(sourceKeys[(end - 2)..<end]))
            }.first
            let right = (0...4).lazy.compactMap { gap -> (Int, Int)? in
                let start = last + 1 + gap
                guard start + 1 < source.count else { return nil }
                return anchor(start + 2 < source.count ? Array(sourceKeys[start...(start + 2)]) : [],
                              fallback: Array(sourceKeys[start...(start + 1)]))
            }.first
            guard let left, let right else { continue }
            let gap = right.0 - (left.0 + left.1)
            guard (0...10).contains(gap) else { continue }
            let start = max(0, words[left.0].start - 0.5)
            let end = min(duration, words[right.0 + right.1 - 1].end + 0.5)
            guard end - start >= 1, end - start <= 12 else { continue }
            result.append(Window(target: sourceTarget, audioRange: start..<end))
        }
        return result
    }

    /// A crop without a revision can confirm coverage if it reproduces unique
    /// anchors around the target or its unedited edge words and opposite anchor.
    static func anchorsMatched(original: String, target: Range<String.Index>, in candidate: String,
                               normalizeOutput: (String) -> String = { $0 }) -> Bool {
        let origMatches = pattern.matches(in: original, range: NSRange(original.startIndex..., in: original))
        let targetNS = NSRange(target, in: original)
        let selected = origMatches.indices.filter { NSIntersectionRange(origMatches[$0].range, targetNS).length > 0 }
        guard let first = selected.first, let last = selected.last,
              selected.count <= 3,
              NSUnionRange(origMatches[first].range, origMatches[last].range) == targetNS else { return false }
        let origKeys = origMatches.compactMap { Range($0.range, in: original) }.map { key(String(original[$0])) }
        let candidate = normalizeOutput(candidate)
        let candMatches = pattern.matches(in: candidate, range: NSRange(candidate.startIndex..., in: candidate))
        let candKeys = candMatches.compactMap { Range($0.range, in: candidate) }.map { key(String(candidate[$0])) }
        func uniqueLocation(_ anchor: ArraySlice<String>, in keys: [String]) -> Int? {
            guard keys.count >= anchor.count else { return nil }
            let hits = (0...(keys.count - anchor.count)).filter {
                keys[$0..<($0 + anchor.count)].elementsEqual(anchor)
            }
            return hits.count == 1 ? hits.first : nil
        }
        func candidateLocation(_ anchor: ArraySlice<String>) -> Int? {
            guard uniqueLocation(anchor, in: origKeys) != nil else { return nil }
            return uniqueLocation(anchor, in: candKeys)
        }
        if first < 2 {
            guard last + 3 < origKeys.count,
                  let right = candidateLocation(origKeys[(last + 1)...(last + 3)]) else { return false }
            return (first...(last + 1 + 4)).contains(right)
                && candKeys.prefix(first).elementsEqual(origKeys.prefix(first))
        }
        let trailing = origKeys.count - last - 1
        if trailing < 2 {
            guard first >= 3, let left = candidateLocation(origKeys[(first - 3)..<first]) else { return false }
            return (trailing...(origKeys.count - first + 4)).contains(candKeys.count - left - 3)
                && candKeys.suffix(trailing).elementsEqual(origKeys.suffix(trailing))
        }
        guard let left = candidateLocation(origKeys[(first - 2)..<first]),
              let right = candidateLocation(origKeys[(last + 1)...(last + 2)]) else { return false }
        return (0...(selected.count + 4)).contains(right - left - 2)
    }

    static func revision(_ revision: String, changes target: Range<String.Index>, in original: String) -> Bool {
        let tokens = RecognitionTimedWords.tokenRanges(in: original)
        let old = tokens.map { String(original[$0]) }
        let new = RecognitionTimedWords.tokenRanges(in: revision).map { String(revision[$0]) }
        guard old != new else { return false }
        return RecognitionTimedWords.alignment(from: old, to: new).contains { source, destination in
            !source.isEmpty && !old[source].elementsEqual(new[destination])
                && tokens[source].contains(where: { $0.overlaps(target) })
        }
    }
}

/// Anchored local crop planner and splicer for long (>= 8s) first-pass Russian turns.
/// When Parakeet and GigaAM agree across most of a long utterance and disagree only
/// on up to three islands, Qwen decodes short crops around those
/// islands instead of regenerating the full 15-22s transcript, then splices the
/// confirmed span back into `original` for unchanged `RussianRecognition.revisedText`.
enum FirstPassCrop {
    static let minimumDuration = 5.0

    enum PlanSkipReason: String, Sendable, CaseIterable {
        case durationUnderMin
        case noAcousticWords
        case invalidWordTimings
        case tooFewTokens
        case noAgreeingIslands
        case tooFewMatchedAnchors
        case tooManyIslands
        case sentenceBoundsMismatch
        case noAnchors
        case singleWordKnownRussian
        case literalOverlap
        case windowBudgetExceededSingleConfig
        case windowBudgetExceeded
        case emptyWindows
    }

    struct PrimarySentenceRange: Equatable {
        let start: Double
        let end: Double
        let text: String
    }

    enum AnchorKind: Equatable {
        case internalAnchors(left: [String], right: [String])
        case leadingEdge(right: [String])
        case trailingEdge(left: [String])
    }

    struct Window: Equatable {
        let audioRange: Range<Double>
        let anchors: AnchorKind
        /// Substring range in `original` to replace with the anchored slice from Qwen's crop output.
        let sourceGapRange: Range<String.Index>
        let cropSourceText: String
        let cropHeardText: String
        let maxSpanWords: Int
        let requiresNonEmptyReplacement: Bool
        let islandStartTime: Double
        let islandEndTime: Double
    }

    private struct Token {
        let key: String
        let range: Range<String.Index>
    }

    private static let tokenPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{M}\p{N}]+)?"#)

    private static func normalize(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "’", with: "'")
    }

    private static func tokenize(_ text: String) -> [Token] {
        tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return Token(key: normalize(String(text[range])), range: range)
        }
    }

    private static func anchorPositions(_ anchor: [String], in keys: [String]) -> [Int] {
        guard !anchor.isEmpty, keys.count >= anchor.count else { return [] }
        return (0...(keys.count - anchor.count)).filter { keys[$0...].starts(with: anchor) }
    }

    private static let compoundNumericSeparators = ".,:/-‐‑–"

    private static func isDigits(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { (48...57).contains($0) }
            && (key == "0" || key.first != "0")
    }

    private static func isStandaloneNumber(_ token: Token, in text: String) -> Bool {
        guard isDigits(token.key) else { return false }
        let prefix = text[..<token.range.lowerBound]
        let beforeChar = prefix.last == "$" ? prefix.dropLast().last : prefix.last
        if let beforeChar, compoundNumericSeparators.contains(beforeChar) { return false }
        let suffix = text[token.range.upperBound...]
        let afterChar = suffix.first == "%" ? suffix.dropFirst().first : suffix.first
        if let afterChar, compoundNumericSeparators.contains(afterChar) { return false }
        return true
    }

    private static func unit(of token: Token, in text: String) -> RecognitionNumberMagnitude.SpokenUnit? {
        guard isStandaloneNumber(token, in: text) else { return nil }
        if text[token.range.upperBound...].first == "%" { return .percent }
        if text[..<token.range.lowerBound].last == "$" { return .dollar }
        return nil
    }

    private static func after(_ token: Token, in text: String) -> String.Index {
        guard let end = String.Index(token.range.upperBound, within: text) else { return token.range.upperBound }
        guard isStandaloneNumber(token, in: text),
              text[end...].first == "%",
              let next = text.index(end, offsetBy: 1, limitedBy: text.endIndex) else { return end }
        return next
    }

    private static func before(_ token: Token, in text: String) -> String.Index {
        guard let start = String.Index(token.range.lowerBound, within: text) else { return token.range.lowerBound }
        guard isStandaloneNumber(token, in: text),
              text[..<start].last == "$",
              let prev = text.index(start, offsetBy: -1, limitedBy: text.startIndex) else { return start }
        return prev
    }

    private static func alignedNumbers(_ timed: [RecognitionTimedWord], source: [Token],
                                       original: String) -> [RecognitionTimedWord] {
        let numbers = source.filter { isStandaloneNumber($0, in: original) }
        guard !numbers.isEmpty else { return timed }
        let keys = timed.map { normalize($0.text) }
        var result: [RecognitionTimedWord] = []
        var index = 0
        while index < timed.count {
            // A reading must identify exactly one source value and span. Repeated
            // occurrences of the same value are harmless; different values are not.
            var matches: [String: Set<Int>] = [:]
            for number in numbers {
                if let span = RecognitionNumberMagnitude.matchingSpokenSpan(
                    forDigits: number.key, trailingUnit: unit(of: number, in: original), in: keys, at: index) {
                    matches[number.key, default: []].insert(span)
                }
            }
            if matches.count == 1, let match = matches.first, match.value.count == 1,
               let span = match.value.first {
                result.append(.init(text: match.key, start: timed[index].start, end: timed[index + span - 1].end))
                index += span
            } else {
                result.append(timed[index])
                index += 1
            }
        }
        return result
    }

    /// Variable-width anchor matches retain candidate token indexes for both
    /// normalized and raw boundary projection. No transcript text is rewritten.
    private static func anchorSpans(_ anchor: [String], in keys: [String],
                                    original: String, fallbackScope: String? = nil) -> [Range<Int>] {
        guard !anchor.isEmpty else { return [] }
        let origHesitations = hesitationRanges(in: original)
        let source = tokenize(original).filter { token in
            !origHesitations.contains { NSIntersectionRange($0, NSRange(token.range, in: original)).length > 0 }
        }
        let positions = anchorPositions(anchor, in: source.map(\.key))
        let unitSource: [Token]
        let anchorPosition: Int
        if positions.count == 1, let pos = positions.first {
            unitSource = source
            anchorPosition = pos
        } else if let fallbackScope {
            let scopeHesitations = hesitationRanges(in: fallbackScope)
            let scopeSource = tokenize(fallbackScope).filter { token in
                !scopeHesitations.contains { NSIntersectionRange($0, NSRange(token.range, in: fallbackScope)).length > 0 }
            }
            let scopePositions = anchorPositions(anchor, in: scopeSource.map(\.key))
            guard scopePositions.count == 1, let pos = scopePositions.first else { return [] }
            unitSource = scopeSource
            anchorPosition = pos
        } else {
            return []
        }
        let unitText = unitSource.count == source.count && positions.count == 1 ? original : (fallbackScope ?? original)
        // Units belong to this occurrence, not every occurrence of the same
        // digits elsewhere in the turn (which may denote a different quantity).
        let units = anchor.indices.map { unit(of: unitSource[anchorPosition + $0], in: unitText) }
        func ends(_ a: Int, _ k: Int) -> Set<Int> {
            if a == anchor.count { return [k] }
            guard k < keys.count else { return [] }
            var result: Set<Int> = []
            if anchor[a] == keys[k] { result.formUnion(ends(a + 1, k + 1)) }
            if isDigits(anchor[a]), let span = RecognitionNumberMagnitude.matchingSpokenSpan(
                forDigits: anchor[a], trailingUnit: units[a], in: keys, at: k) {
                result.formUnion(ends(a + 1, k + span))
            }
            if isDigits(keys[k]), let span = RecognitionNumberMagnitude.matchingSpokenSpan(
                forDigits: keys[k], trailingUnit: nil, in: anchor, at: a) {
                result.formUnion(ends(a + span, k + 1))
            }
            return result
        }
        return keys.indices.flatMap { start in ends(0, start).sorted().map { start..<$0 } }
    }

    private static let hesitationTokens: Set<String> = ["а", "аа", "э", "ээ", "эм", "м", "мм"]
    private static let vocalizedHesitation = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])(?:[аэ](?:[-‐‑]?[аэ]){1,}|м(?:[-‐‑]?м){1,}|э[-‐‑]?м+)(?![\p{L}\p{N}])"#)

    private static func hesitationRanges(in text: String) -> [NSRange] {
        vocalizedHesitation.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
    }

    private struct RawIsland {
        var srcStart: Int
        var srcEnd: Int
        var audStart: Int
        var audEnd: Int
    }

    private static func disagreementIslands(sourceKeys: [String], audioKeys: [String]) -> (islands: [RawIsland], tooFewAnchors: Bool) {
        // Align source tokens to timed GigaAM words to locate disagreement islands.
        let diff = audioKeys.difference(from: sourceKeys)
        let removed = Set(diff.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
        let inserted = Set(diff.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })
        let paired = Array(zip(sourceKeys.indices.filter { !removed.contains($0) },
                               audioKeys.indices.filter { !inserted.contains($0) }))
        guard let firstPair = paired.first, let lastPair = paired.last, paired.count >= 4 else { return ([], true) }

        var islands: [RawIsland] = []
        // Leading edge disagreement (skip pure GigaAM hesitation-only prefixes).
        if firstPair.0 > 0 || firstPair.1 > 0 {
            if !(firstPair.0 == 0 && audioKeys[0..<firstPair.1].allSatisfy(hesitationTokens.contains)) {
                islands.append(RawIsland(srcStart: 0, srcEnd: firstPair.0, audStart: 0, audEnd: firstPair.1))
            }
        }
        for (left, right) in zip(paired, paired.dropFirst()) {
            let sRange = (left.0 + 1)..<right.0
            let aRange = (left.1 + 1)..<right.1
            if sRange.isEmpty && aRange.isEmpty { continue }
            // Skip pure vocalized-hesitation insertions in GigaAM (never inserted into transcript).
            if sRange.isEmpty && audioKeys[aRange].allSatisfy(hesitationTokens.contains) { continue }
            islands.append(RawIsland(srcStart: sRange.lowerBound, srcEnd: sRange.upperBound,
                                     audStart: aRange.lowerBound, audEnd: aRange.upperBound))
        }
        // Trailing edge disagreement (skip pure GigaAM hesitation-only suffixes).
        if lastPair.0 + 1 < sourceKeys.count || lastPair.1 + 1 < audioKeys.count {
            let sTail = (lastPair.0 + 1)..<sourceKeys.count
            let aTail = (lastPair.1 + 1)..<audioKeys.count
            if !(sTail.isEmpty && audioKeys[aTail].allSatisfy(hesitationTokens.contains)) {
                islands.append(RawIsland(srcStart: sTail.lowerBound, srcEnd: sTail.upperBound,
                                         audStart: aTail.lowerBound, audEnd: aTail.upperBound))
            }
        }
        return (islands, false)
    }

    private static func agreeingIslands(_ edges: [Range<String.Index>], sourceTokens: [Token]) -> [RawIsland] {
        guard !edges.isEmpty, sourceTokens.count >= 4 else { return [] }
        let exactSpans = edges.compactMap { edge -> Range<Int>? in
            guard let first = sourceTokens.firstIndex(where: { $0.range.lowerBound == edge.lowerBound }),
                  let last = sourceTokens.lastIndex(where: { $0.range.upperBound == edge.upperBound }),
                  (0...1).contains(last - first) else { return nil }
            return first..<(last + 1)
        }
        let leading = exactSpans.filter { $0.lowerBound == 0 }.max { $0.count < $1.count }
        let trailing = exactSpans.filter { $0.upperBound == sourceTokens.count }.max { $0.count < $1.count }
        return [leading, trailing].compactMap { span in
            span.map { RawIsland(srcStart: $0.lowerBound, srcEnd: $0.upperBound,
                                 audStart: $0.lowerBound, audEnd: $0.upperBound) }
        }
    }

    static func plan(original: String, canonicalAcoustic: RecognitionAcousticResult, duration: Double,
                     rawAcoustic: RecognitionAcousticResult? = nil,
                     agreeingEdges: [Range<String.Index>] = [],
                     primarySentenceBounds: [PrimarySentenceRange] = [],
                     spokenVocabulary: SpokenVocabulary? = nil) -> [Window]? {
        planWithReason(
            original: original,
            canonicalAcoustic: canonicalAcoustic,
            duration: duration,
            rawAcoustic: rawAcoustic,
            agreeingEdges: agreeingEdges,
            primarySentenceBounds: primarySentenceBounds,
            spokenVocabulary: spokenVocabulary
        ).windows
    }

    static func planWithReason(original: String, canonicalAcoustic: RecognitionAcousticResult, duration: Double,
                               rawAcoustic: RecognitionAcousticResult? = nil,
                               agreeingEdges: [Range<String.Index>] = [],
                               primarySentenceBounds: [PrimarySentenceRange] = [],
                               spokenVocabulary: SpokenVocabulary? = nil) -> (windows: [Window]?, skipReason: PlanSkipReason?) {
        let allTimed = canonicalAcoustic.words
        guard duration.isFinite, duration >= minimumDuration else { return (nil, .durationUnderMin) }
        guard !allTimed.isEmpty else { return (nil, .noAcousticWords) }
        guard allTimed.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start && $0.end <= duration + 0.05 }),
              zip(allTimed, allTimed.dropFirst()).allSatisfy({ $0.end <= $1.start + 0.01 }) else { return (nil, .invalidWordTimings) }
        let sourceHesitations = hesitationRanges(in: original)
        let sourceTokens = tokenize(original).filter { token in
            !sourceHesitations.contains { NSIntersectionRange($0, NSRange(token.range, in: original)).length > 0 }
        }
        let acousticText = canonicalAcoustic.text
        let acousticHesitations = hesitationRanges(in: acousticText)
        var timed: [RecognitionTimedWord]
        if acousticHesitations.isEmpty {
            timed = allTimed
        } else {
            let acousticTokens = tokenize(acousticText)
            if acousticTokens.map(\.key) == allTimed.map({ normalize($0.text) }) {
                timed = zip(acousticTokens, allTimed).compactMap { token, word in
                    acousticHesitations.contains { NSIntersectionRange($0, NSRange(token.range, in: acousticText)).length > 0 }
                        ? nil : word
                }
            } else {
                timed = allTimed.filter { hesitationRanges(in: $0.text).isEmpty }
            }
        }
        timed = alignedNumbers(timed, source: sourceTokens, original: original)
        let sourceKeys = sourceTokens.map(\.key)
        let audioKeys = timed.map { normalize($0.text) }
        let agrees = sourceKeys == audioKeys
        let islands: [RawIsland]
        if agrees {
            islands = agreeingIslands(agreeingEdges, sourceTokens: sourceTokens)
            guard !islands.isEmpty else { return (nil, .noAgreeingIslands) }
        } else {
            guard sourceKeys.count >= 5, audioKeys.count >= 4 else { return (nil, .tooFewTokens) }
            let result = disagreementIslands(sourceKeys: sourceKeys, audioKeys: audioKeys)
            if result.tooFewAnchors { return (nil, .tooFewMatchedAnchors) }
            islands = result.islands
            guard !islands.isEmpty else { return (nil, .emptyWindows) }
        }

        // Closely spaced disagreements need one window with shared outer anchors.
        func islandStartTime(_ island: RawIsland) -> Double {
            if island.audStart < island.audEnd {
                return timed[island.audStart].start
            }
            return island.audStart < timed.count ? timed[island.audStart].start : duration
        }
        func islandEndTime(_ island: RawIsland) -> Double {
            if island.audStart < island.audEnd {
                return timed[island.audEnd - 1].end
            }
            return island.audEnd > 0 ? timed[min(timed.count - 1, island.audEnd - 1)].end : 0.0
        }
        var merged: [RawIsland] = [islands[0]]
        for island in islands.dropFirst() {
            let prev = merged[merged.count - 1]
            let prevEndTime = islandEndTime(prev)
            let nextStartTime = islandStartTime(island)
            if nextStartTime - prevEndTime <= 2.0
                || island.srcStart - prev.srcEnd < 2 || island.audStart - prev.audEnd < 2 {
                merged[merged.count - 1].srcEnd = island.srcEnd
                merged[merged.count - 1].audEnd = island.audEnd
            } else {
                merged.append(island)
            }
        }
        if merged.count > 3 {
            // Before giving up on > 3 islands, merge adjacent islands separated
            // by a short bridge (<= 3 anchor words or <= 2.0 s) while keeping each
            // resulting window within the 8.5 s single-crop limit. Continue
            // merging down to <= 2 windows if another short-bridge merge also
            // reduces total padded crop duration (eliminating overlapping padding).
            func estimatedWindowDuration(_ island: RawIsland) -> Double {
                let estStartIdx = min(timed.count - 1, max(0, island.audStart - 1))
                let estEndIdx = min(timed.count - 1, max(0, island.audEnd))
                let estStart = island.audStart == 0 ? 0.0 : max(0.0, timed[estStartIdx].start - 0.35)
                let estEnd = island.audEnd == timed.count ? duration : min(duration, timed[estEndIdx].end + 0.35)
                return estEnd - estStart
            }
            func estimatedBaseDuration(_ island: RawIsland) -> Double {
                let estStartIdx = max(0, island.audStart - 3)
                let estEndIdx = min(timed.count - 1, island.audEnd + 2)
                let estStart = island.audStart == 0 ? 0.0 : max(0.0, timed[estStartIdx].start - 0.55)
                let estEnd = island.audEnd == timed.count ? duration : min(duration, timed[estEndIdx].end + 0.55)
                return estEnd - estStart
            }
            while merged.count > 2 {
                let mustMerge = merged.count > 3
                var bestMerge: (index: Int, wordGap: Int, timeGap: Double, estDuration: Double)?
                for idx in 0..<(merged.count - 1) {
                    let left = merged[idx]
                    let right = merged[idx + 1]
                    let srcGap = right.srcStart - left.srcEnd
                    let audGap = right.audStart - left.audEnd
                    let wordGap = max(srcGap, audGap)
                    let timeGap = islandStartTime(right) - islandEndTime(left)
                    guard (srcGap <= 3 && audGap <= 3) || timeGap <= 2.0 else { continue }
                    let combined = RawIsland(srcStart: left.srcStart, srcEnd: right.srcEnd,
                                             audStart: left.audStart, audEnd: right.audEnd)
                    let estDuration = estimatedWindowDuration(combined)
                    guard estDuration <= 8.5 else { continue }
                    if !mustMerge {
                        let baseCombined = estimatedBaseDuration(combined)
                        let baseSum = estimatedBaseDuration(left) + estimatedBaseDuration(right)
                        guard baseCombined <= 8.5, baseCombined < baseSum else { continue }
                    }
                    if let currentBest = bestMerge {
                        if wordGap < currentBest.wordGap
                            || (wordGap == currentBest.wordGap && timeGap < currentBest.timeGap)
                            || (wordGap == currentBest.wordGap && abs(timeGap - currentBest.timeGap) <= 1e-9 && estDuration < currentBest.estDuration) {
                            bestMerge = (idx, wordGap, timeGap, estDuration)
                        }
                    } else {
                        bestMerge = (idx, wordGap, timeGap, estDuration)
                    }
                }
                guard let chosen = bestMerge else { break }
                merged[chosen.index].srcEnd = merged[chosen.index + 1].srcEnd
                merged[chosen.index].audEnd = merged[chosen.index + 1].audEnd
                merged.remove(at: chosen.index + 1)
            }
        }
        guard (1...3).contains(merged.count) else { return (nil, .tooManyIslands) }

        let literals = TranscriptOrthography.literalRanges(in: original)
        var windows: [Window] = []
        var totalCropDuration = 0.0

        func islandTimeInterval(_ island: RawIsland) -> (start: Double, end: Double)? {
            let s: Double
            let e: Double
            if island.audStart < island.audEnd {
                guard island.audStart >= 0, island.audEnd <= timed.count else { return nil }
                s = timed[island.audStart].start
                e = timed[island.audEnd - 1].end
            } else {
                s = island.audStart > 0 ? timed[min(timed.count - 1, island.audStart - 1)].end : 0.0
                e = island.audEnd < timed.count ? timed[max(0, island.audEnd)].start : duration
            }
            guard s.isFinite, e.isFinite, s <= e + 0.02 else { return nil }
            return (s, max(s, e))
        }

        func respectsSentenceBounds(start: Double, end: Double) -> Bool {
            let validBounds = primarySentenceBounds.filter { $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }
            guard !validBounds.isEmpty else { return true }
            return validBounds.contains { end >= $0.start - 0.75 && start <= $0.end + 0.75 }
        }

        let defaultEdgeAnchorWidth = agrees ? 3 : 2
        for island in merged {
            guard let interval = islandTimeInterval(island) else { return (nil, .invalidWordTimings) }
            guard respectsSentenceBounds(start: interval.start, end: interval.end) else { return (nil, .sentenceBoundsMismatch) }

            let availableLeft = min(island.srcStart, island.audStart)
            let availableRight = min(sourceKeys.count - island.srcEnd, audioKeys.count - island.audEnd)
            guard availableLeft > 0 || availableRight > 0 else { return (nil, .noAnchors) }

            func alignedAnchor(width: Int, isLeft: Bool, requireGlobalUniqueness: Bool) -> [String]? {
                guard width >= 1 else { return nil }
                if isLeft {
                    guard island.srcStart >= width, island.audStart >= width else { return nil }
                    let srcAnchor = Array(sourceKeys[(island.srcStart - width)..<island.srcStart])
                    let audAnchor = Array(audioKeys[(island.audStart - width)..<island.audStart])
                    guard srcAnchor == audAnchor else { return nil }
                    if requireGlobalUniqueness {
                        guard anchorPositions(srcAnchor, in: sourceKeys).count == 1,
                              anchorPositions(srcAnchor, in: audioKeys).count == 1 else { return nil }
                    }
                    return srcAnchor
                } else {
                    guard island.srcEnd + width <= sourceKeys.count,
                          island.audEnd + width <= audioKeys.count else { return nil }
                    let srcAnchor = Array(sourceKeys[island.srcEnd..<(island.srcEnd + width)])
                    let audAnchor = Array(audioKeys[island.audEnd..<(island.audEnd + width)])
                    guard srcAnchor == audAnchor else { return nil }
                    if requireGlobalUniqueness {
                        guard anchorPositions(srcAnchor, in: sourceKeys).count == 1,
                              anchorPositions(srcAnchor, in: audioKeys).count == 1 else { return nil }
                    }
                    return srcAnchor
                }
            }

            let anchorKind: AnchorKind
            let gapStart: String.Index
            let gapEnd: String.Index
            let protectedSpan: NSRange
            let baseAudStart: Int
            let baseAudEnd: Int
            let baseSrcStart: Int
            let baseSrcEnd: Int
            let leftAnchorWidth: Int
            let rightAnchorWidth: Int
            let requiresNonEmpty: Bool
            let usedStrictStandardAnchor: Bool

            if !agrees, availableLeft >= 2, availableRight >= 2,
               let left2 = alignedAnchor(width: 2, isLeft: true, requireGlobalUniqueness: true),
               let right2 = alignedAnchor(width: 2, isLeft: false, requireGlobalUniqueness: true) {
                anchorKind = .internalAnchors(left: left2, right: right2)
                gapStart = after(sourceTokens[island.srcStart - 1], in: original)
                gapEnd = before(sourceTokens[island.srcEnd], in: original)
                protectedSpan = NSRange(sourceTokens[island.srcStart - 2].range.lowerBound..<sourceTokens[island.srcEnd + 1].range.upperBound, in: original)
                baseAudStart = max(0, island.audStart - 3)
                baseAudEnd = min(timed.count - 1, island.audEnd + 2)
                baseSrcStart = max(0, island.srcStart - 3)
                baseSrcEnd = min(sourceTokens.count - 1, island.srcEnd + 2)
                leftAnchorWidth = 2
                rightAnchorWidth = 2
                requiresNonEmpty = false
                usedStrictStandardAnchor = true
            } else if availableRight >= defaultEdgeAnchorWidth,
                      let rightAnchor = alignedAnchor(width: defaultEdgeAnchorWidth, isLeft: false, requireGlobalUniqueness: true),
                      anchorPositions(rightAnchor, in: sourceKeys) == [island.srcEnd],
                      anchorPositions(rightAnchor, in: audioKeys) == [island.audEnd],
                      (agrees || availableLeft == 0 || (availableLeft < defaultEdgeAnchorWidth && alignedAnchor(width: 1, isLeft: true, requireGlobalUniqueness: true) == nil)) {
                anchorKind = .leadingEdge(right: rightAnchor)
                gapStart = original.startIndex
                gapEnd = before(sourceTokens[island.srcEnd], in: original)
                protectedSpan = NSRange(original.startIndex..<sourceTokens[island.srcEnd + defaultEdgeAnchorWidth - 1].range.upperBound, in: original)
                baseAudStart = 0
                baseAudEnd = min(timed.count - 1, island.audEnd + max(defaultEdgeAnchorWidth - 1, 2))
                baseSrcStart = 0
                baseSrcEnd = min(sourceTokens.count - 1, island.srcEnd + max(defaultEdgeAnchorWidth - 1, 2))
                leftAnchorWidth = 0
                rightAnchorWidth = rightAnchor.count
                requiresNonEmpty = island.srcEnd > 0
                usedStrictStandardAnchor = true
            } else if availableLeft >= defaultEdgeAnchorWidth,
                      let leftAnchor = alignedAnchor(width: defaultEdgeAnchorWidth, isLeft: true, requireGlobalUniqueness: true),
                      anchorPositions(leftAnchor, in: sourceKeys) == [island.srcStart - defaultEdgeAnchorWidth],
                      anchorPositions(leftAnchor, in: audioKeys) == [island.audStart - defaultEdgeAnchorWidth],
                      (agrees || availableRight == 0 || (availableRight < defaultEdgeAnchorWidth && alignedAnchor(width: 1, isLeft: false, requireGlobalUniqueness: true) == nil)) {
                anchorKind = .trailingEdge(left: leftAnchor)
                gapStart = after(sourceTokens[island.srcStart - 1], in: original)
                gapEnd = original.endIndex
                protectedSpan = NSRange(sourceTokens[island.srcStart - defaultEdgeAnchorWidth].range.lowerBound..<original.endIndex, in: original)
                baseAudStart = max(0, island.audStart - 3)
                baseAudEnd = timed.count - 1
                baseSrcStart = max(0, island.srcStart - 3)
                baseSrcEnd = sourceTokens.count - 1
                leftAnchorWidth = leftAnchor.count
                rightAnchorWidth = 0
                requiresNonEmpty = island.srcStart < sourceKeys.count
                usedStrictStandardAnchor = true
            } else if availableLeft >= 1 && availableRight >= 1 && !agrees,
                      let leftA = alignedAnchor(width: 2, isLeft: true, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 1, isLeft: true, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 2, isLeft: true, requireGlobalUniqueness: false),
                      let rightA = alignedAnchor(width: 2, isLeft: false, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 1, isLeft: false, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 2, isLeft: false, requireGlobalUniqueness: false) {
                anchorKind = .internalAnchors(left: leftA, right: rightA)
                gapStart = after(sourceTokens[island.srcStart - 1], in: original)
                gapEnd = before(sourceTokens[island.srcEnd], in: original)
                protectedSpan = NSRange(sourceTokens[island.srcStart - leftA.count].range.lowerBound..<sourceTokens[island.srcEnd + rightA.count - 1].range.upperBound, in: original)
                baseAudStart = max(0, island.audStart - max(leftA.count, 3))
                baseAudEnd = min(timed.count - 1, island.audEnd + max(rightA.count, 3) - 1)
                baseSrcStart = max(0, island.srcStart - max(leftA.count, 3))
                baseSrcEnd = min(sourceTokens.count - 1, island.srcEnd + max(rightA.count, 3) - 1)
                leftAnchorWidth = leftA.count
                rightAnchorWidth = rightA.count
                requiresNonEmpty = false
                usedStrictStandardAnchor = false
            } else if !agrees, availableRight >= 1,
                      let rightAnchor = alignedAnchor(width: 2, isLeft: false, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 1, isLeft: false, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 2, isLeft: false, requireGlobalUniqueness: false) {
                anchorKind = .leadingEdge(right: rightAnchor)
                gapStart = original.startIndex
                gapEnd = before(sourceTokens[island.srcEnd], in: original)
                protectedSpan = NSRange(original.startIndex..<sourceTokens[island.srcEnd + rightAnchor.count - 1].range.upperBound, in: original)
                baseAudStart = 0
                baseAudEnd = min(timed.count - 1, island.audEnd + max(rightAnchor.count, 2) - 1)
                baseSrcStart = 0
                baseSrcEnd = min(sourceTokens.count - 1, island.srcEnd + max(rightAnchor.count, 2) - 1)
                leftAnchorWidth = 0
                rightAnchorWidth = rightAnchor.count
                requiresNonEmpty = island.srcEnd > 0
                usedStrictStandardAnchor = false
            } else if !agrees, availableLeft >= 1,
                      let leftAnchor = alignedAnchor(width: 2, isLeft: true, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 1, isLeft: true, requireGlobalUniqueness: true)
                          ?? alignedAnchor(width: 2, isLeft: true, requireGlobalUniqueness: false) {
                anchorKind = .trailingEdge(left: leftAnchor)
                gapStart = after(sourceTokens[island.srcStart - 1], in: original)
                gapEnd = original.endIndex
                protectedSpan = NSRange(sourceTokens[island.srcStart - leftAnchor.count].range.lowerBound..<original.endIndex, in: original)
                baseAudStart = max(0, island.audStart - max(leftAnchor.count, 2))
                baseAudEnd = timed.count - 1
                baseSrcStart = max(0, island.srcStart - max(leftAnchor.count, 2))
                baseSrcEnd = sourceTokens.count - 1
                leftAnchorWidth = leftAnchor.count
                rightAnchorWidth = 0
                requiresNonEmpty = island.srcStart < sourceKeys.count
                usedStrictStandardAnchor = false
            } else {
                return (nil, .noAnchors)
            }

            if !agrees, leftAnchorWidth == 1 || rightAnchorWidth == 1, island.srcStart < island.srcEnd {
                let islandTokens = sourceTokens[island.srcStart..<island.srcEnd]
                let allPureCommonRussian = islandTokens.allSatisfy { token in
                    token.key.unicodeScalars.allSatisfy({ (0x430...0x44f).contains($0.value) })
                        && (TranscriptTerms.isCommonRussianWord(token.key)
                            || AbbreviationFamilies.isRussianFunctionWord(token.key))
                }
                if allPureCommonRussian {
                    guard let spokenVocabulary else { return (nil, .singleWordKnownRussian) }
                    let islandRange = sourceTokens[island.srcStart].range.lowerBound..<sourceTokens[island.srcEnd - 1].range.upperBound
                    let islandText = String(original[islandRange])
                    let heardIsland = island.audStart < island.audEnd
                        ? timed[island.audStart..<island.audEnd].map(\.text).joined(separator: " ")
                        : ""
                    if spokenVocabulary.isAllKnownRussianWithoutNearMiss(in: islandText, acoustic: heardIsland) {
                        return (nil, .singleWordKnownRussian)
                    }
                }
            }

            guard gapStart <= gapEnd else { return (nil, .noAnchors) }
            guard !literals.contains(where: { NSIntersectionRange($0, protectedSpan).length > 0 }) else { return (nil, .literalOverlap) }

            let strictAudStart = leftAnchorWidth > 0 ? max(0, island.audStart - leftAnchorWidth) : 0
            let strictAudEnd = rightAnchorWidth > 0 ? min(timed.count - 1, island.audEnd + rightAnchorWidth - 1) : timed.count - 1
            let strictSrcStart = leftAnchorWidth > 0 ? max(0, island.srcStart - leftAnchorWidth) : 0
            let strictSrcEnd = rightAnchorWidth > 0 ? min(sourceTokens.count - 1, island.srcEnd + rightAnchorWidth - 1) : sourceTokens.count - 1

            let candidateConfigs: [(audStart: Int, audEnd: Int, srcStart: Int, srcEnd: Int, pad: Double)]
            if usedStrictStandardAnchor && duration >= 6.5 {
                candidateConfigs = [(baseAudStart, baseAudEnd, baseSrcStart, baseSrcEnd, 0.55)]
            } else {
                candidateConfigs = [
                    (baseAudStart, baseAudEnd, baseSrcStart, baseSrcEnd, 0.55),
                    (baseAudStart, baseAudEnd, baseSrcStart, baseSrcEnd, 0.35),
                    (strictAudStart, strictAudEnd, strictSrcStart, strictSrcEnd, 0.35)
                ]
            }

            let minCropLen = 1.4
            let maxAllowedSingle = min(8.5, duration * 0.65 - totalCropDuration)
            var chosen: (start: Double, end: Double, audStart: Int, audEnd: Int, srcStart: Int, srcEnd: Int)?
            for cfg in candidateConfigs {
                let s = leftAnchorWidth == 0 && baseAudStart == 0 && island.audStart == 0 ? 0.0 : max(0.0, timed[cfg.audStart].start - cfg.pad)
                let e = rightAnchorWidth == 0 && cfg.audEnd == timed.count - 1 ? duration : min(duration, timed[cfg.audEnd].end + cfg.pad)
                let len = e - s
                if len >= minCropLen, len <= maxAllowedSingle {
                    chosen = (s, e, cfg.audStart, cfg.audEnd, cfg.srcStart, cfg.srcEnd)
                    break
                }
            }
            guard let chosen else {
                return (nil, (usedStrictStandardAnchor && duration >= 6.5) ? .windowBudgetExceededSingleConfig : .windowBudgetExceeded)
            }
            let cropStart = chosen.start
            let cropEnd = chosen.end
            let cropLen = cropEnd - cropStart
            totalCropDuration += cropLen

            let cropSourceText = String(original[sourceTokens[chosen.srcStart].range.lowerBound..<sourceTokens[chosen.srcEnd].range.upperBound])
            let scopeSourceTokens = tokenize(cropSourceText).map(\.key)
            switch anchorKind {
            case .internalAnchors(let l, let r):
                guard anchorPositions(l, in: sourceKeys).count == 1 || anchorPositions(l, in: scopeSourceTokens).count == 1,
                      anchorPositions(r, in: sourceKeys).count == 1 || anchorPositions(r, in: scopeSourceTokens).count == 1 else { return (nil, .noAnchors) }
            case .leadingEdge(let r):
                guard anchorPositions(r, in: sourceKeys).count == 1 || anchorPositions(r, in: scopeSourceTokens).count == 1 else { return (nil, .noAnchors) }
            case .trailingEdge(let l):
                guard anchorPositions(l, in: sourceKeys).count == 1 || anchorPositions(l, in: scopeSourceTokens).count == 1 else { return (nil, .noAnchors) }
            }

            let heardWords = rawAcoustic?.words.filter {
                $0.start >= cropStart && $0.end <= cropEnd + 0.01
            } ?? Array(timed[chosen.audStart...chosen.audEnd])
            let cropHeardText = heardWords.map(\.text).joined(separator: " ")
            let maxSpan = max(island.srcEnd - island.srcStart, island.audEnd - island.audStart)
            windows.append(Window(
                audioRange: cropStart..<cropEnd,
                anchors: anchorKind,
                sourceGapRange: gapStart..<gapEnd,
                cropSourceText: cropSourceText,
                cropHeardText: cropHeardText,
                maxSpanWords: maxSpan,
                requiresNonEmptyReplacement: requiresNonEmpty,
                islandStartTime: interval.start,
                islandEndTime: interval.end
            ))
        }

        guard totalCropDuration <= duration * 0.65 else { return (nil, .windowBudgetExceeded) }
        // Guard against overlapping source replacement ranges.
        for (a, b) in zip(windows, windows.dropFirst()) {
            guard a.sourceGapRange.upperBound <= b.sourceGapRange.lowerBound else { return (nil, .noAnchors) }
        }
        guard !windows.isEmpty else { return (nil, .emptyWindows) }
        return (windows, nil)
    }

    static func covers(_ sites: [NSRange], in canonical: String, words: [RecognitionTimedWord], windows: [Window]) -> Bool {
        guard !sites.isEmpty else { return true }
        let tokens = tokenize(canonical)
        guard tokens.map(\.key) == words.map({ normalize($0.text) }) else { return false }
        return sites.allSatisfy { site in
            let matching = tokens.indices.filter {
                NSIntersectionRange(NSRange(tokens[$0].range, in: canonical), site).length > 0
            }
            guard let first = matching.first, let last = matching.last else { return false }
            return windows.contains {
                $0.audioRange.lowerBound <= words[first].start && words[last].end <= $0.audioRange.upperBound
            }
        }
    }

    static func cropConfirmsSource(cropOutput: String, sourceText: String,
                                 normalizeOutput: (String) -> String = { $0 }) -> Bool {
        let normalizedCrop = normalizeOutput(cropOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !normalizedCrop.isEmpty, !normalizedCrop.contains(where: \.isNewline) else { return false }
        func wordKeys(_ text: String) -> [String] {
            let hesitations = hesitationRanges(in: text)
            return tokenize(text).compactMap { token in
                hesitations.contains { NSIntersectionRange($0, NSRange(token.range, in: text)).length > 0 }
                    ? nil : token.key
            }
        }
        let cropKeys = wordKeys(normalizedCrop)
        let sourceKeys = wordKeys(sourceText)
        return !sourceKeys.isEmpty && cropKeys == sourceKeys
    }

    static func splice(original: String, windows: [Window], cropOutputs: [String],
                       normalizeOutput: (String) -> String = { $0 }) -> String? {
        spliceWithEvidence(original: original, windows: windows, cropOutputs: cropOutputs,
                           normalizeOutput: normalizeOutput)?.normalized
    }

    /// Canonical anchors choose the gap; the raw gap remains available to
    /// consensus rules that require the verifier's exact spelling.
    static func spliceWithEvidence(original: String, windows: [Window], cropOutputs: [String],
                                   normalizeOutput: (String) -> String) -> (normalized: String, raw: String)? {
        guard let result = spliceSingleAndCollect(
            original: original, windows: windows, cropOutputs: cropOutputs,
            normalizeOutput: normalizeOutput, requireAll: true
        ) else { return nil }
        return (result.normalized, result.raw)
    }

    static func spliceIndependentlyWithEvidence(original: String, windows: [Window], cropOutputs: [String],
                                                normalizeOutput: (String) -> String) -> (normalized: String, raw: String, acceptedIndices: [Int])? {
        spliceSingleAndCollect(
            original: original, windows: windows, cropOutputs: cropOutputs,
            normalizeOutput: normalizeOutput, requireAll: false
        )
    }

    private static func spliceSingleAndCollect(original: String, windows: [Window], cropOutputs: [String],
                                               normalizeOutput: (String) -> String, requireAll: Bool)
                                               -> (normalized: String, raw: String, acceptedIndices: [Int])? {
        guard !windows.isEmpty, windows.count == cropOutputs.count else { return nil }
        var edits: [(Range<String.Index>, String, String, Int)] = []
        edits.reserveCapacity(windows.count)
        for (idx, (window, output)) in zip(windows, cropOutputs).enumerated() {
            let raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = normalizeOutput(raw)
            guard !normalized.isEmpty, !raw.contains(where: \.isNewline),
                  !normalized.contains(where: \.isNewline) else {
                if requireAll { return nil }
                continue
            }
            let allTokens = tokenize(normalized)
            let hesitations = hesitationRanges(in: normalized)
            let indexes = allTokens.indices.filter { index in
                !hesitations.contains { NSIntersectionRange($0, NSRange(allTokens[index].range, in: normalized)).length > 0 }
            }
            let candTokens = indexes.map { allTokens[$0] }
            let candKeys = candTokens.map(\.key)
            let left: Int?
            let right: Int?
            var matchedWindow = true
            switch window.anchors {
            case .internalAnchors(let leftAnchor, let rightAnchor):
                let leftHits = anchorSpans(leftAnchor, in: candKeys, original: original, fallbackScope: window.cropSourceText)
                let rightHits = anchorSpans(rightAnchor, in: candKeys, original: original, fallbackScope: window.cropSourceText)
                guard leftHits.count == 1, rightHits.count == 1,
                      let l = leftHits.first, let r = rightHits.first,
                      l.upperBound <= r.lowerBound,
                      indexes[r.lowerBound] - indexes[l.upperBound - 1] - 1 <= window.maxSpanWords + 3 else {
                    matchedWindow = false
                    left = nil; right = nil
                    break
                }
                left = l.upperBound - 1
                right = r.lowerBound
            case .leadingEdge(let rightAnchor):
                let rightHits = anchorSpans(rightAnchor, in: candKeys, original: original, fallbackScope: window.cropSourceText)
                guard rightHits.count == 1, let r = rightHits.first,
                      indexes[r.lowerBound] <= window.maxSpanWords + 3,
                      !(window.requiresNonEmptyReplacement && r.lowerBound == 0) else {
                    matchedWindow = false
                    left = nil; right = nil
                    break
                }
                left = nil
                right = r.lowerBound
            case .trailingEdge(let leftAnchor):
                let leftHits = anchorSpans(leftAnchor, in: candKeys, original: original, fallbackScope: window.cropSourceText)
                guard leftHits.count == 1, let l = leftHits.first else {
                    matchedWindow = false
                    left = nil; right = nil
                    break
                }
                let lastAnchor = l.upperBound - 1
                let trailingWords = allTokens.count - indexes[lastAnchor] - 1
                guard trailingWords <= window.maxSpanWords + 3,
                      !(window.requiresNonEmptyReplacement && lastAnchor + 1 == candKeys.count) else {
                    matchedWindow = false
                    left = nil; right = nil
                    break
                }
                left = lastAnchor
                right = nil
            }
            guard matchedWindow else {
                if requireAll { return nil }
                continue
            }
            let start = left.map { after(candTokens[$0], in: normalized) } ?? normalized.startIndex
            let end = right.map { before(candTokens[$0], in: normalized) } ?? normalized.endIndex
            let rawTokens = tokenize(raw)
            let normalization = RecognitionTimedWords.normalizationRuns(in: raw, source: rawTokens.map(\.range),
                destination: allTokens.map(\.key), normalize: normalizeOutput)
            var rawStart = raw.startIndex
            var rawEnd = raw.endIndex
            var boundsValid = true
            if let left {
                let boundary = indexes[left] + 1
                if let run = normalization.first(where: { !$0.0.isEmpty && !$0.1.isEmpty && $0.1.upperBound == boundary }) {
                    rawStart = after(rawTokens[run.0.upperBound - 1], in: raw)
                } else {
                    boundsValid = false
                }
            }
            if let right, boundsValid {
                let boundary = indexes[right]
                if let run = normalization.first(where: { !$0.0.isEmpty && !$0.1.isEmpty && $0.1.lowerBound == boundary }) {
                    rawEnd = before(rawTokens[run.0.lowerBound], in: raw)
                } else {
                    boundsValid = false
                }
            }
            guard boundsValid, start <= end, rawStart <= rawEnd else {
                if requireAll { return nil }
                continue
            }
            func checkedGap(in text: String, range: Range<String.Index>) -> String? {
                let nsRange = NSRange(range, in: text)
                let gap = text[range]
                guard !gap.contains(where: { "«»“”‘\"`".contains($0) }),
                      !TranscriptOrthography.literalRanges(in: text).contains(where: { NSIntersectionRange($0, nsRange).length > 0 })
                else { return nil }
                return String(gap)
            }
            guard let replacement = checkedGap(in: normalized, range: start..<end),
                  let rawReplacement = checkedGap(in: raw, range: rawStart..<rawEnd) else {
                if requireAll { return nil }
                continue
            }
            edits.append((window.sourceGapRange, replacement, rawReplacement, idx))
        }
        guard !edits.isEmpty, !requireAll || edits.count == windows.count else { return nil }
        var normalized = original
        var raw = original
        for (range, replacement, rawReplacement, _) in edits.reversed() {
            normalized.replaceSubrange(range, with: replacement)
            raw.replaceSubrange(range, with: rawReplacement)
        }
        return (normalized, raw, edits.map(\.3))
    }
}
