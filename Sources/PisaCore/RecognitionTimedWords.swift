import Foundation

public struct RecognitionAcousticResult: Codable, Equatable, Sendable {
    public let text: String
    public let words: [RecognitionTimedWord]

    public init(text: String, words: [RecognitionTimedWord]) {
        self.text = text
        self.words = words
    }

    /// Put an isolated read's word times back on its parent audio interval.
    func offsettingWords(by offset: Double) -> Self {
        guard offset != 0 else { return self }
        return Self(text: text, words: words.map {
            RecognitionTimedWord(text: $0.text, start: $0.start + offset, end: $0.end + offset)
        })
    }
}

public struct RecognitionTimedWord: Equatable, Codable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct ParakeetTokenTiming: Equatable, Codable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct ProjectedTurnWindow: Equatable, Sendable {
    public let primaryText: String
    public let primaryWords: [RecognitionTimedWord]
    public let gigaText: String
    public let gigaWords: [RecognitionTimedWord]
    public let needsIndividualFallback: Bool

    public init(primaryText: String, primaryWords: [RecognitionTimedWord],
                gigaText: String, gigaWords: [RecognitionTimedWord],
                needsIndividualFallback: Bool) {
        self.primaryText = primaryText
        self.primaryWords = primaryWords
        self.gigaText = gigaText
        self.gigaWords = gigaWords
        self.needsIndividualFallback = needsIndividualFallback
    }
}

public enum RecognitionTimedWords {
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)?"#)

    static func tokenRanges(in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    static func key(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "’", with: "'")
    }

    /// Unchanged tokens keep their own intervals. A changed run shares the
    /// source interval between the immediately surrounding unchanged tokens.
    static func alignment(from source: [String], to destination: [String]) -> [(Range<Int>, Range<Int>)] {
        if source == destination { return source.indices.map { ($0..<($0 + 1), $0..<($0 + 1)) } }
        let difference = destination.difference(from: source)
        let removed = Set(difference.removals.map { change in
            switch change { case .remove(let index, _, _), .insert(let index, _, _): return index }
        })
        let inserted = Set(difference.insertions.map { change in
            switch change { case .remove(let index, _, _), .insert(let index, _, _): return index }
        })
        let matches = zip(source.indices.filter { !removed.contains($0) },
                          destination.indices.filter { !inserted.contains($0) })
        var result: [(Range<Int>, Range<Int>)] = []
        var old = 0
        var new = 0
        for (left, right) in matches {
            if old != left || new != right { result.append((old..<left, new..<right)) }
            old = left + 1
            new = right + 1
            result.append((left..<old, right..<new))
        }
        if old != source.count || new != destination.count {
            result.append((old..<source.count, new..<destination.count))
        }
        return result
    }

    static func normalizationRuns(in text: String, source: [Range<String.Index>], destination: [String],
                                  normalize: (String) -> String) -> [(Range<Int>, Range<Int>)] {
        let sourceKeys = source.map { key(String(text[$0])) }
        return alignment(from: sourceKeys, to: destination).flatMap { old, new in
            guard old.count > 1, new.count > 1 else { return [(old, new)] }
            // A diff groups adjacent replacements without a shared word. Use
            // the same normalizer to recover the boundaries within that run.
            var parts: [(Range<Int>, Range<Int>)] = []
            var left = old.lowerBound
            var right = new.lowerBound
            while left < old.upperBound, right < new.upperBound {
                var match: (Int, Int)?
                for count in 1...min(6, old.upperBound - left) {
                    let span = source[left].lowerBound..<source[left + count - 1].upperBound
                    let normalized = normalize(String(text[span]))
                    let keys = tokenRanges(in: normalized).map { key(String(normalized[$0])) }
                    let end = right + keys.count
                    guard !keys.isEmpty, end <= new.upperBound, destination[right..<end].elementsEqual(keys)
                    else { continue }
                    match = (left + count, end)
                    break
                }
                guard let (nextLeft, nextRight) = match else { return [(old, new)] }
                parts.append((left..<nextLeft, right..<nextRight))
                left = nextLeft
                right = nextRight
            }
            return left == old.upperBound && right == new.upperBound ? parts : [(old, new)]
        }
    }

    /// Align only when every reconstructed token word matches the text. A token
    /// may contain several words: those words share its conservative interval.
    static func map(text: String, tokens: [String], timestamps: [Double], duration: Double) -> [RecognitionTimedWord] {
        guard duration.isFinite, duration > 0, !tokens.isEmpty,
              tokens.count == timestamps.count, timestamps.allSatisfy(\.isFinite),
              zip(timestamps, timestamps.dropFirst()).allSatisfy({ $0 <= $1 }) else { return [] }
        var joined = ""
        var spans: [NSRange] = []
        for token in tokens {
            let piece = token.replacingOccurrences(of: "▁", with: " ")
            let location = (joined as NSString).length
            joined += piece
            spans.append(NSRange(location: location, length: (piece as NSString).length))
        }
        let source = pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        let decoded = pattern.matches(in: joined, range: NSRange(location: 0, length: (joined as NSString).length))
        guard !source.isEmpty, source.count == decoded.count else { return [] }
        let input = text as NSString, reconstructed = joined as NSString
        let bounded = timestamps.map { min(duration, max(0, $0)) }
        var result: [RecognitionTimedWord] = []
        for (actual, tokenWord) in zip(source, decoded) {
            let word = input.substring(with: actual.range)
            guard word.lowercased() == reconstructed.substring(with: tokenWord.range).lowercased() else { return [] }
            let indexes = spans.indices.filter { NSIntersectionRange(spans[$0], tokenWord.range).length > 0 }
            guard let first = indexes.first, let last = indexes.last else { return [] }
            let end = last + 1 < bounded.count ? bounded[last + 1] : duration
            result.append(RecognitionTimedWord(text: word, start: bounded[first], end: max(bounded[first], end)))
        }
        return result
    }

    public static func mapParakeetTokens(
        text: String,
        tokens: [(text: String, start: Double, end: Double)],
        duration: Double
    ) -> [RecognitionTimedWord] {
        guard duration.isFinite, duration > 0, !tokens.isEmpty,
              tokens.allSatisfy({ $0.start.isFinite && $0.end.isFinite }) else { return [] }
        let clampedStarts = tokens.map { min(duration, max(0, $0.start)) }
        let clampedEnds = tokens.enumerated().map { idx, tok in
            min(duration, max(clampedStarts[idx], tok.end))
        }
        guard zip(clampedStarts, clampedStarts.dropFirst()).allSatisfy({ $0 <= $1 + 1e-6 }) else { return [] }

        var joined = ""
        var spans: [NSRange] = []
        spans.reserveCapacity(tokens.count)
        for token in tokens {
            let piece = token.text.replacingOccurrences(of: "▁", with: " ")
            let location = (joined as NSString).length
            joined += piece
            spans.append(NSRange(location: location, length: (piece as NSString).length))
        }

        let inputNS = text as NSString
        let reconstructedNS = joined as NSString
        let source = pattern.matches(in: text, range: NSRange(location: 0, length: inputNS.length))
        guard !source.isEmpty else { return [] }
        let decoded = pattern.matches(in: joined, range: NSRange(location: 0, length: reconstructedNS.length))

        var wordTokenRanges: [(first: Int, last: Int)]?
        if source.count == decoded.count,
           zip(source, decoded).allSatisfy({ key(inputNS.substring(with: $0.range)) == key(reconstructedNS.substring(with: $1.range)) }) {
            var mapped: [(first: Int, last: Int)] = []
            mapped.reserveCapacity(source.count)
            var valid = true
            for tokenWord in decoded {
                let indexes = spans.indices.filter { NSIntersectionRange(spans[$0], tokenWord.range).length > 0 }
                guard let first = indexes.first, let last = indexes.last else { valid = false; break }
                mapped.append((first, last))
            }
            if valid { wordTokenRanges = mapped }
        }

        if wordTokenRanges == nil {
            let sourceKeys = source.map { key(inputNS.substring(with: $0.range)) }
            let decodedKeys = decoded.map { key(reconstructedNS.substring(with: $0.range)) }
            let decodedTokenSpans: [(first: Int, last: Int)?] = decoded.map { tokenWord in
                let indexes = spans.indices.filter { NSIntersectionRange(spans[$0], tokenWord.range).length > 0 }
                guard let f = indexes.first, let l = indexes.last else { return nil }
                return (f, l)
            }
            if !decoded.isEmpty {
                let aligned = alignment(from: decodedKeys, to: sourceKeys)
                var bySource = [(first: Int, last: Int)?](repeating: nil, count: source.count)
                for (dRange, sRange) in aligned where !sRange.isEmpty && !dRange.isEmpty {
                    let dHits = dRange.compactMap { decodedTokenSpans[$0] }
                    if let f = dHits.first?.first, let l = dHits.last?.last {
                        for si in sRange { bySource[si] = (f, l) }
                    }
                }
                if bySource.allSatisfy({ $0 != nil }) {
                    wordTokenRanges = bySource.compactMap { $0 }
                }
            }
            if wordTokenRanges == nil {
                let trimmedJoined = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedRange = reconstructedNS.range(of: trimmedJoined, options: .literal)
                let baseLoc = trimmedRange.location != NSNotFound ? trimmedRange.location : 0
                let baseLen = trimmedRange.location != NSNotFound ? trimmedRange.length : reconstructedNS.length
                let srcLen = max(1, inputNS.length)
                var mappedByChar: [(first: Int, last: Int)] = []
                mappedByChar.reserveCapacity(source.count)
                for match in source {
                    let r = match.range
                    let startOff = baseLoc + Int((Double(r.location) / Double(srcLen) * Double(baseLen)).rounded(.down))
                    let endOff = baseLoc + max(startOff - baseLoc + 1,
                                                 Int((Double(NSMaxRange(r)) / Double(srcLen) * Double(baseLen)).rounded(.up)))
                    let clampedLoc = max(0, min(reconstructedNS.length, startOff))
                    let clampedEnd = max(clampedLoc, min(reconstructedNS.length, endOff))
                    let query = NSRange(location: clampedLoc, length: max(1, clampedEnd - clampedLoc))
                    let indexes = spans.indices.filter { NSIntersectionRange(spans[$0], query).length > 0 }
                    if let f = indexes.first, let l = indexes.last {
                        mappedByChar.append((f, l))
                    } else {
                        let nearest = spans.indices.min(by: {
                            abs(spans[$0].location - clampedLoc) < abs(spans[$1].location - clampedLoc)
                        }) ?? 0
                        mappedByChar.append((nearest, nearest))
                    }
                }
                wordTokenRanges = mappedByChar
            }
        }

        guard let tokenRanges = wordTokenRanges, tokenRanges.count == source.count else { return [] }
        var result: [RecognitionTimedWord] = []
        result.reserveCapacity(source.count)
        for wIdx in source.indices {
            let word = inputNS.substring(with: source[wIdx].range)
            let (first, last) = tokenRanges[wIdx]
            let wordStart = clampedStarts[first]
            var nextBoundary = duration
            for nextIdx in (wIdx + 1)..<source.count {
                let nextFirst = tokenRanges[nextIdx].first
                if nextFirst > last {
                    nextBoundary = min(duration, clampedStarts[nextFirst])
                    break
                }
            }
            let rawEnd = max(wordStart + 0.04, clampedEnds[last])
            let wordEnd = max(wordStart, min(nextBoundary, min(duration, rawEnd)))
            result.append(RecognitionTimedWord(text: word, start: wordStart, end: wordEnd))
        }
        return result
    }

    public static func projectWindowToTurns(
        turns: [Range<Double>],
        primaryText: String,
        primaryWords: [RecognitionTimedWord],
        acousticResult: RecognitionAcousticResult?,
        windowDuration: Double? = nil
    ) -> [ProjectedTurnWindow] {
        guard !turns.isEmpty else { return [] }
        let effectiveDuration = max(
            0,
            windowDuration ?? max(
                turns.map(\.upperBound).max() ?? 0,
                max(primaryWords.map(\.end).max() ?? 0, acousticResult?.words.map(\.end).max() ?? 0)
            )
        )
        let wordRanges = tokenRanges(in: primaryText)
        guard !primaryWords.isEmpty, primaryWords.count == wordRanges.count else {
            return turns.map { _ in
                ProjectedTurnWindow(primaryText: "", primaryWords: [], gigaText: "", gigaWords: [],
                                    needsIndividualFallback: true)
            }
        }

        func overlap(_ start: Double, _ end: Double, _ turn: Range<Double>) -> Double {
            max(0, min(end, turn.upperBound) - max(start, turn.lowerBound))
        }
        func distance(_ mid: Double, to turn: Range<Double>) -> Double {
            if mid < turn.lowerBound { return turn.lowerBound - mid }
            if mid > turn.upperBound { return mid - turn.upperBound }
            return 0
        }
        func bestTurnIndex(start: Double, end: Double, minIndex: Int) -> Int {
            let mid = 0.5 * (start + end)
            var bestIdx = minIndex
            var bestOverlap = -1.0
            var bestDist = Double.infinity
            for k in minIndex..<turns.count {
                let ov = overlap(start, end, turns[k])
                let dist = distance(mid, to: turns[k])
                if ov > bestOverlap + 1e-9 || (abs(ov - bestOverlap) <= 1e-9 && dist < bestDist - 1e-9) {
                    bestOverlap = ov
                    bestDist = dist
                    bestIdx = k
                }
            }
            return bestIdx
        }

        var assignedTurns = [Int](repeating: 0, count: primaryWords.count)
        var lastTurn = 0
        for i in primaryWords.indices {
            let w = primaryWords[i]
            var chosen: Int?
            for k in lastTurn..<(turns.count - 1) {
                let gap = turns[k + 1].lowerBound - turns[k].upperBound
                guard gap <= 0.15, w.start < turns[k].upperBound, w.end > turns[k + 1].lowerBound else { continue }
                let oLeft = overlap(w.start, w.end, turns[k])
                let oRight = overlap(w.start, w.end, turns[k + 1])
                let totalO = oLeft + oRight
                if totalO > 0 {
                    let leftShare = oLeft / totalO
                    if leftShare > 0.55 {
                        chosen = k
                    } else if leftShare < 0.45 {
                        chosen = k + 1
                    } else {
                        let prevEnd = i > 0 ? wordRanges[i - 1].upperBound : primaryText.startIndex
                        let before = primaryText[prevEnd..<wordRanges[i].lowerBound]
                        let nextStart = i + 1 < wordRanges.count ? wordRanges[i + 1].lowerBound : primaryText.endIndex
                        let after = primaryText[wordRanges[i].upperBound..<nextStart]
                        if before.contains(where: { ".!?…".contains($0) }) {
                            chosen = k + 1
                        } else if after.contains(where: { ".!?…,".contains($0) }) {
                            chosen = k
                        } else {
                            chosen = oLeft >= oRight ? k : (k + 1)
                        }
                    }
                    break
                }
            }
            let turnIndex = chosen ?? bestTurnIndex(start: w.start, end: w.end, minIndex: lastTurn)
            assignedTurns[i] = max(lastTurn, turnIndex)
            lastTurn = assignedTurns[i]
        }

        var primaryWordBuckets = [[RecognitionTimedWord]](repeating: [], count: turns.count)
        var primarySpanByTurn = [Range<Int>?](repeating: nil, count: turns.count)
        for i in primaryWords.indices {
            let t = assignedTurns[i]
            primaryWordBuckets[t].append(primaryWords[i])
            if let existing = primarySpanByTurn[t] {
                primarySpanByTurn[t] = existing.lowerBound..<(i + 1)
            } else {
                primarySpanByTurn[t] = i..<(i + 1)
            }
        }

        func uppercasingFirstLetter(_ value: String) -> String {
            guard let letterIdx = value.firstIndex(where: \.isLetter) else { return value }
            let ch = value[letterIdx]
            guard ch.isLowercase else { return value }
            let nextIdx = value.index(after: letterIdx)
            return String(value[..<letterIdx]) + ch.uppercased() + value[nextIdx...]
        }
        func endsWithSentencePunctuation(_ value: String) -> Bool {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            for ch in trimmed.reversed() {
                if "»”’')]\"".contains(ch) { continue }
                return ".!?…".contains(ch)
            }
            return false
        }

        var primaryTexts = [String](repeating: "", count: turns.count)
        var capitalizeNext = true
        for k in turns.indices {
            guard let span = primarySpanByTurn[k], !span.isEmpty else { continue }
            let firstW = span.lowerBound
            let lastW = span.upperBound - 1
            let sliceStart: String.Index
            if firstW == 0 {
                sliceStart = primaryText.startIndex
            } else {
                let gap = primaryText[wordRanges[firstW - 1].upperBound..<wordRanges[firstW].lowerBound]
                if let ws = gap.lastIndex(where: \.isWhitespace) {
                    sliceStart = gap.index(after: ws)
                } else {
                    sliceStart = wordRanges[firstW].lowerBound
                }
            }
            let sliceEnd: String.Index
            if lastW + 1 == wordRanges.count {
                sliceEnd = primaryText.endIndex
            } else {
                let gap = primaryText[wordRanges[lastW].upperBound..<wordRanges[lastW + 1].lowerBound]
                if let ws = gap.firstIndex(where: \.isWhitespace) {
                    sliceEnd = ws
                } else {
                    sliceEnd = wordRanges[lastW].upperBound
                }
            }
            var turnText = String(primaryText[sliceStart..<sliceEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if capitalizeNext {
                turnText = uppercasingFirstLetter(turnText)
            }
            primaryTexts[k] = turnText
            capitalizeNext = endsWithSentencePunctuation(turnText)
        }

        var gigaBuckets = [[RecognitionTimedWord]](repeating: [], count: turns.count)
        if let giga = acousticResult, !giga.words.isEmpty {
            let rawGiga = giga.words
            var clampedGiga: [RecognitionTimedWord] = []
            clampedGiga.reserveCapacity(rawGiga.count)
            for j in rawGiga.indices {
                let gw = rawGiga[j]
                let s = min(effectiveDuration, max(0, gw.start))
                let bound = gw.start + max(0.24, 0.13 * Double(max(2, gw.text.count)))
                var e = min(gw.end, bound)
                if j + 1 < rawGiga.count {
                    e = min(e, rawGiga[j + 1].start)
                }
                e = min(effectiveDuration, max(s, e))
                clampedGiga.append(RecognitionTimedWord(text: gw.text, start: s, end: e))
            }

            let primaryKeyBuckets = primaryWordBuckets.map { $0.map { key($0.text) } }
            func lexicallyMatches(_ a: String, _ b: String) -> Bool {
                if a == b { return true }
                guard a.count >= 5, b.count >= 5 else { return false }
                return zip(a, b).prefix { $0 == $1 }.count >= 4
            }

            var lastGigaTurn = 0
            for gw in clampedGiga {
                let gwMid = 0.5 * (gw.start + gw.end)
                let gwKey = key(gw.text)
                var chosen: Int?
                for k in lastGigaTurn..<(turns.count - 1) {
                    let gap = turns[k + 1].lowerBound - turns[k].upperBound
                    guard gap <= 0.18 else { continue }
                    if turns[k].upperBound - gw.end > 0.35 { break }
                    let junctionMid = 0.5 * (turns[k].upperBound + turns[k + 1].lowerBound)
                    let nearJunction = abs(gwMid - junctionMid) <= 0.28
                        || (gw.start <= turns[k + 1].lowerBound + 0.28
                            && gw.end >= turns[k].upperBound - 0.28
                            && min(abs(gw.start - turns[k].upperBound), abs(gw.end - turns[k + 1].lowerBound)) <= 0.28)
                    guard nearJunction else { continue }

                    let leftPW = primaryWordBuckets[k].last
                    let rightPW = primaryWordBuckets[k + 1].first
                    let leftNear = leftPW.map { $0.end >= turns[k].upperBound - 0.35 } ?? false
                    let rightNear = rightPW.map { $0.start <= turns[k + 1].lowerBound + 0.35 } ?? false
                    let matchesLeft = leftNear && (primaryKeyBuckets[k].last.map { lexicallyMatches(gwKey, $0) } ?? false)
                    let matchesRight = rightNear && (primaryKeyBuckets[k + 1].first.map { lexicallyMatches(gwKey, $0) } ?? false)

                    if matchesLeft && !matchesRight {
                        chosen = k
                        break
                    }
                    if matchesRight && !matchesLeft {
                        chosen = k + 1
                        break
                    }
                    if matchesLeft && matchesRight, let leftPW, let rightPW {
                        let leftDist = abs(gwMid - 0.5 * (leftPW.start + leftPW.end))
                        let rightDist = abs(gwMid - 0.5 * (rightPW.start + rightPW.end))
                        chosen = leftDist <= rightDist ? k : (k + 1)
                        break
                    }

                    let straddlesJunction = gw.start < turns[k].upperBound && gw.end > turns[k + 1].lowerBound
                    if straddlesJunction {
                        var bestProximityMatch: (turn: Int, dist: Double)?
                        for (pTurn, pwOpt) in [(k, leftPW), (k + 1, rightPW)] {
                            guard let pw = pwOpt else { continue }
                            let pwStraddles = pw.start < turns[k].upperBound && pw.end > turns[k + 1].lowerBound
                            guard pwStraddles else { continue }
                            let pwMid = 0.5 * (pw.start + pw.end)
                            let midDist = abs(gwMid - pwMid)
                            let intervalClose = pw.start <= gw.end + 0.20 && gw.start <= pw.end + 0.20
                            guard midDist <= 0.20 || intervalClose else { continue }
                            if bestProximityMatch == nil || midDist < bestProximityMatch!.dist {
                                bestProximityMatch = (pTurn, midDist)
                            }
                        }
                        if let match = bestProximityMatch {
                            chosen = match.turn
                            break
                        }
                    }
                }
                let turnIndex = chosen ?? bestTurnIndex(start: gw.start, end: gw.end, minIndex: lastGigaTurn)
                let finalTurn = max(lastGigaTurn, turnIndex)
                gigaBuckets[finalTurn].append(gw)
                lastGigaTurn = finalTurn
            }
        }

        return turns.indices.map { k in
            let pWords = primaryWordBuckets[k]
            let gWords = gigaBuckets[k]
            let gText = gWords.map(\.text).joined(separator: " ")
            return ProjectedTurnWindow(
                primaryText: primaryTexts[k],
                primaryWords: pWords,
                gigaText: gText,
                gigaWords: gWords,
                needsIndividualFallback: pWords.isEmpty
            )
        }
    }
}

/// A padded decode can mistake the beginning of a neighboring word for a
/// short particle. Only the words independently heard inside the turn survive.
struct RecognitionTrailingFragment {
    let prefix: String
    let paddedWords: [String]

    static func rereadRanges(source: String, speechStart: Double, duration: Double, sampleCount: Int)
        -> (exact: Range<Int>, retainingLeadingAudio: Range<Int>)? {
        guard (0.35..<2).contains(duration), (2...6).contains(RussianRecognition.words(source).count),
              let core = SpeechCoverage.unpaddedShortTurn(start: speechStart, duration: duration, sampleCount: sampleCount)
        else { return nil }
        return (core, 0..<core.upperBound)
    }

    init?(source: String, acoustic: RecognitionAcousticResult, core: Range<Int>, sampleCount: Int) {
        guard let match = Self.sourcePattern.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let prefixRange = Range(match.range(at: 1), in: source), let fragment = Range(match.range(at: 2), in: source),
              let last = acoustic.words.last, core.upperBound <= sampleCount else { return nil }
        let heard = RussianRecognition.words(acoustic.text)
        let prefix = String(source[prefixRange]), end = Double(core.upperBound) / 16000
        guard heard == acoustic.words.map({ $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") }),
              heard.dropLast().elementsEqual(RussianRecognition.words(prefix)), let word = heard.last,
              word.count >= 4, word.first == source[fragment].lowercased().first,
              word.unicodeScalars.allSatisfy({ (0x430...0x44F).contains($0.value) }), !AbbreviationFamilies.isRussianFunctionWord(word),
              last.start.isFinite, last.end.isFinite,
              last.start >= end - 0.16, last.start < end,
              last.end >= end + 0.06, last.end <= Double(sampleCount) / 16000 + 0.001,
              last.end - end >= (last.end - last.start) / 3 else { return nil }
        self.prefix = prefix
        paddedWords = heard
    }

    private static let sourcePattern = try! NSRegularExpression(pattern: #"(?i)^([а-яё]+(?: [а-яё]+){0,4}) ([а-яё]{1,2})$"#)

    func matchesCore(_ text: String?) -> Bool {
        text.map(RussianRecognition.words) == Array(paddedWords.dropLast())
    }

    func confirmedText(padded: String, paddedLanguage: String?, exact: String, exactLanguage: String?) -> String? {
        guard paddedLanguage?.lowercased() == "russian", exactLanguage?.lowercased() == "russian",
              RussianRecognition.words(padded) == paddedWords, matchesCore(exact) else { return nil }
        return prefix
    }
}
