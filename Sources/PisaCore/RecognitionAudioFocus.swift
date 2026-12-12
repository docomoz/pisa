import Foundation

/// Finds audio using uniquely matched surrounding words, never proportional text positions.
enum RecognitionAudioFocus {
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)?"#)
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
    static let minimumDuration = 6.5

    struct Edit {
        let range: Range<String.Index>
        let normalized: String
        let raw: String
    }

    struct Outcome {
        let revision: String?
        let accepted: Int
        let unresolved: Int
        let allSpliced: Bool
    }

    /// Validate each proposed replacement against the same frozen source.
    /// A rejected window never becomes evidence for the next window.
    static func revise(original: String, edits: [Edit?], accept: (String, String, Int) -> String?) -> Outcome {
        let ordered = edits.compactMap { $0 }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.range.upperBound <= $1.range.lowerBound }) else {
            return Outcome(revision: nil, accepted: 0, unresolved: edits.count, allSpliced: false)
        }
        var accepted: [(Range<String.Index>, String)] = []
        var resolved = 0
        for (index, edit) in edits.enumerated() {
            guard let edit else { continue }
            if edit.normalized == original[edit.range], edit.raw == original[edit.range] {
                resolved += 1
                continue
            }
            var candidate = original
            var rawCandidate = original
            candidate.replaceSubrange(edit.range, with: edit.normalized)
            rawCandidate.replaceSubrange(edit.range, with: edit.raw)
            guard let revision = accept(candidate, rawCandidate, index), revision != original else { continue }
            let prefix = original[..<edit.range.lowerBound]
            let suffix = original[edit.range.upperBound...]
            guard revision.count >= prefix.count + suffix.count,
                  revision.prefix(prefix.count) == prefix, revision.suffix(suffix.count) == suffix else { continue }
            accepted.append((edit.range, String(revision.dropFirst(prefix.count).dropLast(suffix.count))))
            resolved += 1
        }
        var revision = original
        for (range, replacement) in accepted.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            revision.replaceSubrange(range, with: replacement)
        }
        return Outcome(revision: revision == original ? nil : revision, accepted: accepted.count,
                       unresolved: edits.count - resolved, allSpliced: !edits.isEmpty && ordered.count == edits.count)
    }

    /// Extract only the anchored replacement; keep raw spelling for consensus.
    static func edit(original: String, window: Window, output: String,
                     normalizeOutput: (String) -> String = { $0 }) -> Edit? {
        guard let spliced = spliceWithEvidence(original: original, windows: [window],
            cropOutputs: [output], normalizeOutput: normalizeOutput) else { return nil }
        let prefix = original[..<window.sourceGapRange.lowerBound].count
        let suffix = original[window.sourceGapRange.upperBound...].count
        return Edit(range: window.sourceGapRange,
                    normalized: String(spliced.normalized.dropFirst(prefix).dropLast(suffix)),
                    raw: String(spliced.raw.dropFirst(prefix).dropLast(suffix)))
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
    }

    private struct Token {
        let key: String
        let range: Range<String.Index>
    }

    private static let tokenPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)?"#)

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
        let end = token.range.upperBound
        return isStandaloneNumber(token, in: text) && text[end...].first == "%" ? text.index(after: end) : end
    }

    private static func before(_ token: Token, in text: String) -> String.Index {
        let start = token.range.lowerBound
        return isStandaloneNumber(token, in: text) && text[..<start].last == "$" ? text.index(before: start) : start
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
                                    original: String) -> [Range<Int>] {
        guard !anchor.isEmpty else { return [] }
        let origHesitations = hesitationRanges(in: original)
        let source = tokenize(original).filter { token in
            !origHesitations.contains { NSIntersectionRange($0, NSRange(token.range, in: original)).length > 0 }
        }
        let positions = anchorPositions(anchor, in: source.map(\.key))
        guard positions.count == 1, let position = positions.first else { return [] }
        // Units belong to this occurrence, not every occurrence of the same
        // digits elsewhere in the turn (which may denote a different quantity).
        let units = anchor.indices.map { unit(of: source[position + $0], in: original) }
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

    private static func disagreementIslands(sourceKeys: [String], audioKeys: [String]) -> [RawIsland] {
        // Align source tokens to timed GigaAM words to locate disagreement islands.
        let diff = audioKeys.difference(from: sourceKeys)
        let removed = Set(diff.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
        let inserted = Set(diff.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })
        let paired = Array(zip(sourceKeys.indices.filter { !removed.contains($0) },
                               audioKeys.indices.filter { !inserted.contains($0) }))
        guard let firstPair = paired.first, let lastPair = paired.last, paired.count >= 4 else { return [] }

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
        return islands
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
                     agreeingEdges: [Range<String.Index>] = []) -> [Window]? {
        let allTimed = canonicalAcoustic.words
        guard duration.isFinite, duration >= minimumDuration, !allTimed.isEmpty,
              allTimed.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start && $0.end <= duration + 0.05 }),
              zip(allTimed, allTimed.dropFirst()).allSatisfy({ $0.end <= $1.start + 0.01 }) else { return nil }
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
        } else {
            guard sourceKeys.count >= 6, audioKeys.count >= 6 else { return nil }
            islands = disagreementIslands(sourceKeys: sourceKeys, audioKeys: audioKeys)
        }
        guard !islands.isEmpty else { return nil }

        // Closely spaced disagreements need one window with shared outer anchors.
        var merged: [RawIsland] = [islands[0]]
        for island in islands.dropFirst() {
            let prev = merged[merged.count - 1]
            let prevEndTime = timed[min(timed.count - 1, max(0, prev.audEnd - 1))].end
            let nextStartTime = timed[min(timed.count - 1, max(0, island.audStart))].start
            if nextStartTime - prevEndTime <= 2.0
                || island.srcStart - prev.srcEnd < 2 || island.audStart - prev.audEnd < 2 {
                merged[merged.count - 1].srcEnd = island.srcEnd
                merged[merged.count - 1].audEnd = island.audEnd
            } else {
                merged.append(island)
            }
        }
        guard (1...2).contains(merged.count) else { return nil }

        let literals = TranscriptOrthography.literalRanges(in: original)
        var windows: [Window] = []
        var totalCropDuration = 0.0

        let edgeAnchorWidth = agrees ? 3 : 2
        for island in merged {
            let hasLeftAnchor = island.srcStart >= edgeAnchorWidth && island.audStart >= edgeAnchorWidth
            let hasRightAnchor = island.srcEnd + edgeAnchorWidth <= sourceKeys.count
                && island.audEnd + edgeAnchorWidth <= audioKeys.count
            // A single merged island touching both ends covers the whole clip -> fall back to full decode.
            guard hasLeftAnchor || hasRightAnchor else { return nil }

            let anchorKind: AnchorKind
            let gapStart: String.Index
            let gapEnd: String.Index
            let protectedSpan: NSRange
            let cropStart: Double
            let cropEnd: Double
            let srcOuterStart: Int
            let srcOuterEnd: Int
            let audOuterStart: Int
            let audOuterEnd: Int
            let requiresNonEmpty: Bool

            if hasLeftAnchor && hasRightAnchor {
                let leftAnchor = [sourceKeys[island.srcStart - 2], sourceKeys[island.srcStart - 1]]
                let rightAnchor = [sourceKeys[island.srcEnd], sourceKeys[island.srcEnd + 1]]
                guard audioKeys[island.audStart - 2] == leftAnchor[0],
                      audioKeys[island.audStart - 1] == leftAnchor[1],
                      audioKeys[island.audEnd] == rightAnchor[0],
                      audioKeys[island.audEnd + 1] == rightAnchor[1],
                      anchorPositions(leftAnchor, in: sourceKeys).count == 1,
                      anchorPositions(rightAnchor, in: sourceKeys).count == 1,
                      anchorPositions(leftAnchor, in: audioKeys).count == 1,
                      anchorPositions(rightAnchor, in: audioKeys).count == 1 else { return nil }
                anchorKind = .internalAnchors(left: leftAnchor, right: rightAnchor)
                gapStart = after(sourceTokens[island.srcStart - 1], in: original)
                gapEnd = before(sourceTokens[island.srcEnd], in: original)
                protectedSpan = NSRange(sourceTokens[island.srcStart - 2].range.lowerBound..<sourceTokens[island.srcEnd + 1].range.upperBound, in: original)
                audOuterStart = max(0, island.audStart - 3)
                audOuterEnd = min(timed.count - 1, island.audEnd + 2)
                cropStart = max(0.0, timed[audOuterStart].start - 0.55)
                cropEnd = min(duration, timed[audOuterEnd].end + 0.55)
                srcOuterStart = max(0, island.srcStart - 3)
                srcOuterEnd = min(sourceTokens.count - 1, island.srcEnd + 2)
                requiresNonEmpty = false
            } else if hasRightAnchor {
                let rightAnchor = Array(sourceKeys[island.srcEnd..<(island.srcEnd + edgeAnchorWidth)])
                guard anchorPositions(rightAnchor, in: sourceKeys) == [island.srcEnd],
                      anchorPositions(rightAnchor, in: audioKeys) == [island.audEnd] else { return nil }
                anchorKind = .leadingEdge(right: rightAnchor)
                gapStart = original.startIndex
                gapEnd = before(sourceTokens[island.srcEnd], in: original)
                protectedSpan = NSRange(original.startIndex..<sourceTokens[island.srcEnd + edgeAnchorWidth - 1].range.upperBound, in: original)
                audOuterStart = 0
                audOuterEnd = min(timed.count - 1, island.audEnd + 2)
                cropStart = 0.0
                cropEnd = min(duration, timed[audOuterEnd].end + 0.55)
                srcOuterStart = 0
                srcOuterEnd = min(sourceTokens.count - 1, island.srcEnd + 2)
                requiresNonEmpty = island.srcEnd > 0
            } else {
                let leftAnchor = Array(sourceKeys[(island.srcStart - edgeAnchorWidth)..<island.srcStart])
                guard anchorPositions(leftAnchor, in: sourceKeys) == [island.srcStart - edgeAnchorWidth],
                      anchorPositions(leftAnchor, in: audioKeys) == [island.audStart - edgeAnchorWidth] else { return nil }
                anchorKind = .trailingEdge(left: leftAnchor)
                gapStart = after(sourceTokens[island.srcStart - 1], in: original)
                gapEnd = original.endIndex
                protectedSpan = NSRange(sourceTokens[island.srcStart - edgeAnchorWidth].range.lowerBound..<original.endIndex, in: original)
                audOuterStart = max(0, island.audStart - 3)
                audOuterEnd = timed.count - 1
                cropStart = max(0.0, timed[audOuterStart].start - 0.55)
                cropEnd = duration
                srcOuterStart = max(0, island.srcStart - 3)
                srcOuterEnd = sourceTokens.count - 1
                requiresNonEmpty = island.srcStart < sourceKeys.count
            }

            guard gapStart <= gapEnd,
                  !literals.contains(where: { NSIntersectionRange($0, protectedSpan).length > 0 }) else { return nil }
            let cropLen = cropEnd - cropStart
            guard cropLen >= 1.4, cropLen <= 8.5 else { return nil }
            totalCropDuration += cropLen

            let cropSourceText = String(original[sourceTokens[srcOuterStart].range.lowerBound..<sourceTokens[srcOuterEnd].range.upperBound])
            let heardWords = rawAcoustic?.words.filter {
                $0.start >= cropStart && $0.end <= cropEnd + 0.01
            } ?? Array(timed[audOuterStart...audOuterEnd])
            let cropHeardText = heardWords.map(\.text).joined(separator: " ")
            let maxSpan = max(island.srcEnd - island.srcStart, island.audEnd - island.audStart)
            windows.append(Window(
                audioRange: cropStart..<cropEnd,
                anchors: anchorKind,
                sourceGapRange: gapStart..<gapEnd,
                cropSourceText: cropSourceText,
                cropHeardText: cropHeardText,
                maxSpanWords: maxSpan,
                requiresNonEmptyReplacement: requiresNonEmpty
            ))
        }

        guard totalCropDuration <= duration * 0.65 else { return nil }
        // Guard against overlapping source replacement ranges.
        for (a, b) in zip(windows, windows.dropFirst()) {
            guard a.sourceGapRange.upperBound <= b.sourceGapRange.lowerBound else { return nil }
        }
        return windows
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

    static func splice(original: String, windows: [Window], cropOutputs: [String],
                       normalizeOutput: (String) -> String = { $0 }) -> String? {
        spliceWithEvidence(original: original, windows: windows, cropOutputs: cropOutputs,
                           normalizeOutput: normalizeOutput)?.normalized
    }

    /// Canonical anchors choose the gap; the raw gap remains available to
    /// consensus rules that require the verifier's exact spelling.
    static func spliceWithEvidence(original: String, windows: [Window], cropOutputs: [String],
                                   normalizeOutput: (String) -> String) -> (normalized: String, raw: String)? {
        guard !windows.isEmpty, windows.count == cropOutputs.count else { return nil }
        var edits: [(Range<String.Index>, String, String)] = []
        edits.reserveCapacity(windows.count)
        for (window, output) in zip(windows, cropOutputs) {
            let raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = normalizeOutput(raw)
            guard !normalized.isEmpty, !raw.contains(where: \.isNewline),
                  !normalized.contains(where: \.isNewline) else { return nil }
            let allTokens = tokenize(normalized)
            let hesitations = hesitationRanges(in: normalized)
            let indexes = allTokens.indices.filter { index in
                !hesitations.contains { NSIntersectionRange($0, NSRange(allTokens[index].range, in: normalized)).length > 0 }
            }
            let candTokens = indexes.map { allTokens[$0] }
            let candKeys = candTokens.map(\.key)
            let left: Int?
            let right: Int?
            switch window.anchors {
            case .internalAnchors(let leftAnchor, let rightAnchor):
                let leftHits = anchorSpans(leftAnchor, in: candKeys, original: original)
                let rightHits = anchorSpans(rightAnchor, in: candKeys, original: original)
                guard leftHits.count == 1, rightHits.count == 1,
                      let l = leftHits.first, let r = rightHits.first,
                      l.upperBound <= r.lowerBound else { return nil }
                let insertedWords = indexes[r.lowerBound] - indexes[l.upperBound - 1] - 1
                guard insertedWords <= window.maxSpanWords + 3 else { return nil }
                left = l.upperBound - 1
                right = r.lowerBound
            case .leadingEdge(let rightAnchor):
                let rightHits = anchorSpans(rightAnchor, in: candKeys, original: original)
                guard rightHits.count == 1, let r = rightHits.first,
                      indexes[r.lowerBound] <= window.maxSpanWords + 3 else { return nil }
                if window.requiresNonEmptyReplacement && r.lowerBound == 0 { return nil }
                left = nil
                right = r.lowerBound
            case .trailingEdge(let leftAnchor):
                let leftHits = anchorSpans(leftAnchor, in: candKeys, original: original)
                guard leftHits.count == 1, let l = leftHits.first else { return nil }
                let lastAnchor = l.upperBound - 1
                let trailingWords = allTokens.count - indexes[lastAnchor] - 1
                guard trailingWords <= window.maxSpanWords + 3 else { return nil }
                if window.requiresNonEmptyReplacement && lastAnchor + 1 == candKeys.count { return nil }
                left = lastAnchor
                right = nil
            }
            let start = left.map { after(candTokens[$0], in: normalized) } ?? normalized.startIndex
            let end = right.map { before(candTokens[$0], in: normalized) } ?? normalized.endIndex
            let rawTokens = tokenize(raw)
            let normalization = RecognitionTimedWords.normalizationRuns(in: raw, source: rawTokens.map(\.range),
                destination: allTokens.map(\.key), normalize: normalizeOutput)
            var rawStart = raw.startIndex
            var rawEnd = raw.endIndex
            if let left {
                let boundary = indexes[left] + 1
                guard let run = normalization.first(where: { !$0.0.isEmpty && !$0.1.isEmpty && $0.1.upperBound == boundary })
                else { return nil }
                rawStart = after(rawTokens[run.0.upperBound - 1], in: raw)
            }
            if let right {
                let boundary = indexes[right]
                guard let run = normalization.first(where: { !$0.0.isEmpty && !$0.1.isEmpty && $0.1.lowerBound == boundary })
                else { return nil }
                rawEnd = before(rawTokens[run.0.lowerBound], in: raw)
            }
            guard start <= end, rawStart <= rawEnd else { return nil }
            func checkedGap(in text: String, range: Range<String.Index>) -> String? {
                let nsRange = NSRange(range, in: text)
                let gap = text[range]
                guard !gap.contains(where: { "«»“”‘\"`".contains($0) }),
                      !TranscriptOrthography.literalRanges(in: text).contains(where: { NSIntersectionRange($0, nsRange).length > 0 })
                else { return nil }
                return String(gap)
            }
            guard let replacement = checkedGap(in: normalized, range: start..<end),
                  let rawReplacement = checkedGap(in: raw, range: rawStart..<rawEnd) else { return nil }
            edits.append((window.sourceGapRange, replacement, rawReplacement))
        }
        var normalized = original
        var raw = original
        for (range, replacement, rawReplacement) in edits.reversed() {
            normalized.replaceSubrange(range, with: replacement)
            raw.replaceSubrange(range, with: rawReplacement)
        }
        return (normalized, raw)
    }
}
