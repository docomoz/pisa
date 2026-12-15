import Foundation

/// Suppresses phantom intra-track nested microsegments (for example, powerset
/// overlap scraps that decode as "Неразборчиво", "…", or duplicate words of
/// the enclosing turn) and cross-track network echo scraps ("Я" microphone ->
/// "Собеседники" remote track).
public enum RecognitionOverlapFilter {
    private enum TrackKind: Equatable {
        case micFile
        case micInferred
        case remoteFile
        case remoteInferred
        case other(String)
    }

    private struct PreparedItem {
        let index: Int
        let isTarget: Bool
        let segment: TranscriptSegment
        let duration: Double
        let track: TrackKind
        let isMicForEcho: Bool
        let isRemoteForEcho: Bool
        let isUnidentifiedOrMixed: Bool
        let isUnidentifiedRemote: Bool
        let words: [String]
        let wordSet: Set<String>
        let meaningfulWords: [String]
        let collapsedEchoWords: [String]
        let isPlaceholder: Bool
        let isProtectedReply: Bool

        init(index: Int, isTarget: Bool, segment: TranscriptSegment) {
            self.index = index
            self.isTarget = isTarget
            self.segment = segment

            let validTiming = segment.start.isFinite && segment.end.isFinite && segment.end > segment.start
            let duration = validTiming ? (segment.end - segment.start) : 0
            self.duration = duration

            let fileIsMic: Bool
            if let file = segment.audioFile {
                if file.contains("-mic.") {
                    self.track = .micFile
                    fileIsMic = true
                } else if file.contains("-remote.") {
                    self.track = .remoteFile
                    fileIsMic = false
                } else {
                    self.track = .other(file)
                    fileIsMic = false
                }
            } else if segment.speaker == "Я" {
                self.track = .micInferred
                fileIsMic = false
            } else {
                self.track = .remoteInferred
                fileIsMic = false
            }

            let isUnidentifiedSpeaker = RecognitionOverlapFilter.isUnidentifiedSpeakerName(segment.speaker)
            let isMixed = segment.speakerEvidenceIsMixed == true
            self.isUnidentifiedRemote = isUnidentifiedSpeaker || isMixed
            self.isUnidentifiedOrMixed = isUnidentifiedSpeaker || isMixed

            self.isMicForEcho = (fileIsMic || segment.speaker == "Я")
                && !isUnidentifiedSpeaker
                && !isMixed
            self.isRemoteForEcho = !fileIsMic && segment.speaker != "Я"

            let tokens = RecognitionOverlapFilter.tokenize(segment.text)
            self.words = tokens
            let isPlaceholder = tokens.isEmpty || tokens.allSatisfy { $0 == "неразборчиво" }
            self.isPlaceholder = isPlaceholder
            self.wordSet = (!isPlaceholder && duration >= 2.0) ? Set(tokens) : []
            let isProtectedReply = isTarget
                && duration > 0
                && duration <= 2.2
                && !tokens.isEmpty
                && tokens.allSatisfy { RecognitionOverlapFilter.protectedShortReplies.contains($0) }
            self.isProtectedReply = isProtectedReply
            self.meaningfulWords = (isTarget && duration > 0 && duration <= 2.2 && !isPlaceholder && !isProtectedReply)
                ? RecognitionOverlapFilter.extractMeaningfulWords(from: tokens)
                : []
            self.collapsedEchoWords = (isTarget && self.isRemoteForEcho && self.isUnidentifiedRemote && !isProtectedReply && duration > 0 && duration <= 2.2 && (2...6).contains(tokens.count))
                ? RecognitionOverlapFilter.collapseStutters(tokens)
                : []
        }
    }

    private static let protectedShortReplies: Set<String> = [
        "да", "нет", "угу", "ага", "окей", "ок", "хм", "мм",
        "понял", "поняла", "согласен", "согласна", "точно", "конечно",
        "хорошо", "супер", "ладно", "верно", "спасибо", "сорри",
        "ok", "okay", "yeah", "yes", "hmm", "mhm"
    ]

    private static let echoFunctionWords: Set<String> = [
        "я", "ты", "мы", "вы", "он", "она", "они",
        "не", "ни", "ну", "да", "нет", "вот", "это", "так", "там", "тут",
        "как", "что", "ли", "же", "бы", "то", "а", "и", "но", "или",
        "все", "вообще", "просто", "даже", "уже", "еще", "тоже", "также",
        "есть", "был", "была", "были", "будет"
    ]

    private static let russianStopwords3: Set<String> = [
        "это", "так", "тут", "там", "про", "для", "при", "под", "над", "без",
        "или", "уже", "еще", "вот", "как", "что", "кто", "где", "они", "она",
        "оно", "его", "вас", "нас", "них", "мне", "все", "нет", "ага", "угу",
        "был", "быт", "ему", "ней", "ним", "той", "том", "тем", "тех", "чем",
        "чьи", "чье", "чья", "ну", "да", "не", "на", "по", "за", "из", "от", "до"
    ]

    /// Filters `segments` while preserving their original relative order.
    /// Optional `preceding` segments act strictly as read-only reference parents
    /// or microphone sources (for live window boundaries).
    public static func filter(
        _ segments: [TranscriptSegment],
        preceding: [TranscriptSegment] = []
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return segments }

        var items: [PreparedItem] = []
        items.reserveCapacity(segments.count + preceding.count)
        for (idx, segment) in segments.enumerated() {
            items.append(PreparedItem(index: idx, isTarget: true, segment: segment))
        }
        for segment in preceding {
            items.append(PreparedItem(index: -1, isTarget: false, segment: segment))
        }

        let droppedIndices = sweepFilter(items: items, segmentCount: segments.count, phaseBOnly: false)
        guard droppedIndices.contains(true) else { return segments }

        var result: [TranscriptSegment] = []
        result.reserveCapacity(segments.count)
        for idx in segments.indices where !droppedIndices[idx] {
            result.append(segments[idx])
        }
        return result
    }

    /// Identifies short unidentified/mixed Phase B segments that are >= 85% nested
    /// inside an already-clean longer turn on the same remote track and carry only
    /// placeholder, foreign-script garbage, or duplicate words so Phase C can skip
    /// verifier calls on them.
    public static func phaseBPhantomSegmentIDs(in segments: [TranscriptSegment]) -> Set<UUID> {
        guard segments.count >= 2 else { return [] }

        var items: [PreparedItem] = []
        items.reserveCapacity(segments.count)
        for (idx, segment) in segments.enumerated() {
            items.append(PreparedItem(index: idx, isTarget: true, segment: segment))
        }

        let droppedIndices = sweepFilter(items: items, segmentCount: segments.count, phaseBOnly: true)
        var droppedIDs: Set<UUID> = []
        for idx in segments.indices where droppedIndices[idx] {
            droppedIDs.insert(segments[idx].id)
        }
        return droppedIDs
    }

    private static func sweepFilter(items: [PreparedItem], segmentCount: Int, phaseBOnly: Bool) -> [Bool] {
        let maxCandidateDuration = phaseBOnly ? 1.8 : 2.2
        let potentialParents = items.indices
            .filter { items[$0].duration >= 2.0 && !items[$0].isPlaceholder }
            .sorted { items[$0].segment.start < items[$1].segment.start }

        let candidateIndices = items.indices
            .filter {
                items[$0].isTarget
                    && items[$0].duration > 0
                    && items[$0].duration <= maxCandidateDuration
            }
            .sorted { items[$0].segment.start < items[$1].segment.start }

        var dropped = [Bool](repeating: false, count: segmentCount)
        guard !potentialParents.isEmpty, !candidateIndices.isEmpty else { return dropped }

        var parentCursor = 0
        var activeParents: [Int] = []
        activeParents.reserveCapacity(8)

        for candIdx in candidateIndices {
            let cand = items[candIdx]
            let lookaheadLimit = cand.segment.start + maxCandidateDuration + 0.10
            while parentCursor < potentialParents.count,
                  items[potentialParents[parentCursor]].segment.start < lookaheadLimit {
                activeParents.append(potentialParents[parentCursor])
                parentCursor += 1
            }

            let expireBefore = cand.segment.start
            activeParents.removeAll { items[$0].segment.end + 0.90 <= expireBefore }

            for parentIdx in activeParents where parentIdx != candIdx {
                let parent = items[parentIdx]
                if phaseBOnly {
                    if shouldDropPhaseBPhantom(child: cand, parent: parent) {
                        dropped[cand.index] = true
                        break
                    }
                } else if shouldDropSameTrackPhantom(child: cand, parent: parent)
                            || shouldDropCrossTrackEcho(echo: cand, mic: parent) {
                    dropped[cand.index] = true
                    break
                }
            }
        }

        return dropped
    }

    private static func shouldDropSameTrackPhantom(child: PreparedItem, parent: PreparedItem) -> Bool {
        guard child.isUnidentifiedOrMixed,
              child.duration > 0,
              child.duration <= 2.2,
              parent.duration >= 2.5,
              parent.duration >= child.duration * 2.0,
              !parent.isPlaceholder,
              sameTrack(child.track, parent.track) else {
            return false
        }

        let overlap = min(child.segment.end, parent.segment.end) - max(child.segment.start, parent.segment.start)
        guard overlap > 0, overlap / child.duration >= 0.85 else {
            return false
        }

        if child.isPlaceholder {
            return true
        }
        return isLexicalDuplicate(child: child, parent: parent)
    }

    private static func shouldDropPhaseBPhantom(child: PreparedItem, parent: PreparedItem) -> Bool {
        guard child.isRemoteForEcho,
              (child.segment.speakerEvidenceIsMixed == true || child.segment.embedding == nil),
              child.duration > 0,
              child.duration <= 1.8,
              !child.isProtectedReply,
              parent.duration >= 2.5,
              parent.duration >= child.duration * 2.0,
              sameTrack(child.track, parent.track),
              hasCleanPhaseBText(parent) else {
            return false
        }

        let overlap = min(child.segment.end, parent.segment.end) - max(child.segment.start, parent.segment.start)
        guard overlap > 0, overlap / child.duration >= 0.85 else {
            return false
        }

        if child.isPlaceholder {
            return true
        }
        if child.duration <= 1.1,
           MeetingSpeechText.containsForeignLetters(child.segment.text)
            || ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(child.segment.text) {
            return true
        }
        return isLexicalDuplicate(child: child, parent: parent)
    }

    private static func hasCleanPhaseBText(_ item: PreparedItem) -> Bool {
        guard !item.isPlaceholder,
              item.segment.independentRecognitionLanguage != false else {
            return false
        }
        return !MeetingSpeechText.containsForeignLetters(item.segment.text)
            && !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(item.segment.text)
    }

    private static func shouldDropCrossTrackEcho(echo: PreparedItem, mic: PreparedItem) -> Bool {
        guard echo.isRemoteForEcho,
              echo.isUnidentifiedRemote,
              echo.duration > 0,
              echo.duration <= 2.2,
              (2...6).contains(echo.words.count),
              !echo.isProtectedReply,
              mic.isMicForEcho,
              mic.duration >= 2.0,
              mic.duration > echo.duration * 1.5,
              !sameTrack(echo.track, mic.track) else {
            return false
        }

        let windowStart = mic.segment.start - 0.10
        let windowEnd = mic.segment.end + 0.90
        let overlap = min(echo.segment.end, windowEnd) - max(echo.segment.start, windowStart)
        guard overlap > 0, overlap / echo.duration >= 0.70 else {
            return false
        }

        return isEchoSubsequence(echoWords: echo.collapsedEchoWords, micWords: mic.words)
    }

    private static func sameTrack(_ lhs: TrackKind, _ rhs: TrackKind) -> Bool {
        lhs == rhs
    }

    private static func isUnidentifiedSpeakerName(_ speaker: String) -> Bool {
        if speaker == "Я" { return false }
        if speaker == TranscriptSegment.unidentifiedSpeaker || speaker.isEmpty { return true }
        let scalars = speaker.unicodeScalars
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end {
            let s = scalars[start]
            if !(s.properties.isWhitespace || s.value == 0x200B) { break }
            start = scalars.index(after: start)
        }
        while end > start {
            let prev = scalars.index(before: end)
            let s = scalars[prev]
            if !(s.properties.isWhitespace || s.value == 0x200B) { break }
            end = prev
        }
        if start == end { return true }
        if start == scalars.startIndex && end == scalars.endIndex {
            return false
        }
        return speaker[start..<end] == TranscriptSegment.unidentifiedSpeaker
    }

    private static func isLexicalDuplicate(child: PreparedItem, parent: PreparedItem) -> Bool {
        guard !child.isProtectedReply else { return false }
        if child.words.count == 1 && child.words[0].count < 4 { return false }
        let meaningful = child.meaningfulWords
        guard !meaningful.isEmpty else { return false }
        if meaningful.count == 1 && meaningful[0].count < 4 { return false }

        var matched = 0
        for word in meaningful {
            if parent.wordSet.contains(word) || parent.words.contains(where: { wordsMatch(word, $0) }) {
                matched += 1
            }
        }
        return matched * 5 >= meaningful.count * 3
    }

    private static func isEchoSubsequence(echoWords: [String], micWords: [String]) -> Bool {
        let count = echoWords.count
        guard count > 0, count <= 6, !micWords.isEmpty else { return false }

        let hasContentWord = echoWords.contains { !echoFunctionWords.contains($0) }
        let hasTruncatedStartEcho: Bool = {
            guard count >= 3,
                  let last = echoWords.last,
                  (2...3).contains(last.count),
                  micWords.count >= count else {
                return false
            }
            for start in 0...(micWords.count - count) {
                var prefixMatches = true
                for i in 0..<(count - 1) where echoWords[i] != micWords[start + i] {
                    prefixMatches = false
                    break
                }
                if prefixMatches {
                    let target = micWords[start + count - 1]
                    if target.count > last.count && target.hasPrefix(last) {
                        return true
                    }
                }
            }
            return false
        }()
        if hasTruncatedStartEcho {
            return true
        }
        guard hasContentWord else { return false }

        let echoHasLongWord = echoWords.contains { $0.count >= 4 }
        var requiredContentMask: UInt8 = 0
        for (i, word) in echoWords.enumerated() where word.count >= 4 && !echoFunctionWords.contains(word) {
            requiredContentMask |= (UInt8(1) << i)
        }

        typealias EchoDPState = (
            count: Int,
            letters: Int,
            hasLongMatch: Bool,
            hasContentMatch: Bool,
            matchedMask: UInt8
        )

        func isSatisfied(_ state: EchoDPState) -> Bool {
            state.count * 4 >= count * 3
                && (state.count >= 2 || state.letters >= 7)
                && (!echoHasLongWord || state.hasLongMatch)
                && state.hasContentMatch
                && (state.matchedMask & requiredContentMask) == requiredContentMask
        }

        func isBetter(_ lhs: EchoDPState, than rhs: EchoDPState) -> Bool {
            let lhsReq = (lhs.matchedMask & requiredContentMask) == requiredContentMask
            let rhsReq = (rhs.matchedMask & requiredContentMask) == requiredContentMask
            if lhsReq != rhsReq { return lhsReq }
            if lhs.hasContentMatch != rhs.hasContentMatch { return lhs.hasContentMatch }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.hasLongMatch != rhs.hasLongMatch { return lhs.hasLongMatch }
            return lhs.letters > rhs.letters
        }

        // Restrict matches in `micWords` to a compact local window:
        // `lastMatchIdx - firstMatchIdx <= echoWords.count + 1`.
        let maxWindowLength = count + 2
        let maxStartEcho = count >= 4 ? 1 : 0
        let emptyState: EchoDPState = (0, 0, false, false, 0)

        for startMicIdx in micWords.indices {
            let firstMicWord = micWords[startMicIdx]
            var dp = [EchoDPState](repeating: emptyState, count: count + 1)
            var matchedAnchor = false
            for s in 0...maxStartEcho {
                if echoWordMatches(echoWords[s], micWord: firstMicWord, index: s, total: count) {
                    let w = echoWords[s]
                    dp[s + 1] = (1, w.count, w.count >= 4, !echoFunctionWords.contains(w), UInt8(1) << s)
                    matchedAnchor = true
                }
            }
            guard matchedAnchor else { continue }

            for i in 1...count {
                if dp[i - 1].count > 0, isBetter(dp[i - 1], than: dp[i]) {
                    dp[i] = dp[i - 1]
                }
            }
            if isSatisfied(dp[count]) { return true }

            let windowEnd = min(micWords.count, startMicIdx + maxWindowLength)
            if startMicIdx + 1 < windowEnd {
                for micIdx in (startMicIdx + 1)..<windowEnd {
                    let micWord = micWords[micIdx]
                    var prev = emptyState
                    for i in 0..<count {
                        let saved = dp[i + 1]
                        let echoWord = echoWords[i]
                        if prev.count > 0,
                           echoWordMatches(echoWord, micWord: micWord, index: i, total: count) {
                            let candidate: EchoDPState = (
                                count: prev.count + 1,
                                letters: prev.letters + echoWord.count,
                                hasLongMatch: prev.hasLongMatch || echoWord.count >= 4,
                                hasContentMatch: prev.hasContentMatch || !echoFunctionWords.contains(echoWord),
                                matchedMask: prev.matchedMask | (UInt8(1) << i)
                            )
                            if isBetter(candidate, than: dp[i + 1]) {
                                dp[i + 1] = candidate
                            }
                        }
                        if dp[i].count > 0, isBetter(dp[i], than: dp[i + 1]) {
                            dp[i + 1] = dp[i]
                        }
                        prev = saved
                    }
                    if isSatisfied(dp[count]) { return true }
                }
            }
        }

        return false
    }

    private static func echoWordMatches(_ echoWord: String, micWord: String, index: Int, total: Int) -> Bool {
        if total == 2 {
            if index == 0 {
                return echoWord == micWord
            }
            return echoWord == micWord || (echoWord.count >= 3 && micWord.hasPrefix(echoWord))
        }
        let isLast = (index == total - 1)
        return echoWord == micWord
            || (isLast && echoWord.count >= 3 && micWord.hasPrefix(echoWord))
            || (echoWord.count >= 4 && wordsMatch(echoWord, micWord))
    }

    private static func collapseStutters(_ words: [String]) -> [String] {
        guard words.count >= 2 else { return words }
        var collapsed: [String] = []
        collapsed.reserveCapacity(words.count)
        var i = 0
        while i < words.count {
            if i + 1 < words.count {
                let current = words[i]
                let next = words[i + 1]
                if (1...3).contains(current.count),
                   next.count > current.count,
                   next.hasPrefix(current) {
                    i += 1
                    continue
                }
            }
            collapsed.append(words[i])
            i += 1
        }
        return collapsed
    }

    private static func extractMeaningfulWords(from words: [String]) -> [String] {
        words.filter { $0.count >= 3 && !russianStopwords3.contains($0) }
    }

    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)

        func flushToken() {
            guard !bytes.isEmpty else { return }
            tokens.append(String(decoding: bytes, as: UTF8.self))
            bytes.removeAll(keepingCapacity: true)
        }

        @inline(__always)
        func appendBMP(_ value: UInt32) {
            if value < 0x80 {
                bytes.append(UInt8(value))
            } else {
                bytes.append(UInt8(0xC0 | (value >> 6)))
                bytes.append(UInt8(0x80 | (value & 0x3F)))
            }
        }

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 {
                if (0x61...0x7A).contains(v) || (0x30...0x39).contains(v) {
                    bytes.append(UInt8(v))
                } else if (0x41...0x5A).contains(v) {
                    bytes.append(UInt8(v + 0x20))
                } else {
                    flushToken()
                }
                continue
            }

            if (0x0430...0x044F).contains(v) {
                appendBMP(v)
                continue
            }
            if (0x0410...0x042F).contains(v) {
                appendBMP(v + 0x20)
                continue
            }
            if v == 0x0401 || v == 0x0451 {
                appendBMP(0x0435)
                continue
            }

            let props = scalar.properties
            guard props.canonicalCombiningClass == .notReordered else {
                return tokenizeNormalized(text.precomposedStringWithCanonicalMapping.lowercased())
            }
            if props.isAlphabetic || props.numericType != nil {
                for lowerScalar in props.lowercaseMapping.unicodeScalars {
                    if lowerScalar.value == 0x0451 {
                        appendBMP(0x0435)
                    } else {
                        for b in lowerScalar.utf8 {
                            bytes.append(b)
                        }
                    }
                }
            } else {
                flushToken()
            }
        }

        flushToken()
        return tokens
    }

    private static func tokenizeNormalized(_ normalized: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in normalized {
            if ch.isLetter || ch.isNumber {
                current.append(ch == "ё" ? "е" : ch)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func wordsMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let lenA = lhs.count
        let lenB = rhs.count
        let prefix = commonPrefixCount(lhs, rhs)
        let maxLen = max(lenA, lenB)
        if prefix >= 4 && prefix * 5 >= maxLen * 3 {
            return true
        }
        return editDistanceAtMostOne(lhs, rhs, lenA: lenA, lenB: lenB)
    }

    private static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        var ia = lhs.startIndex
        var ib = rhs.startIndex
        while ia < lhs.endIndex && ib < rhs.endIndex && lhs[ia] == rhs[ib] {
            count += 1
            ia = lhs.index(after: ia)
            ib = rhs.index(after: ib)
        }
        return count
    }

    private static func editDistanceAtMostOne(_ lhs: String, _ rhs: String, lenA: Int, lenB: Int) -> Bool {
        guard lenA >= 5, lenB >= 5, abs(lenA - lenB) <= 1 else { return false }
        if lenA == lenB {
            var diffs = 0
            var ia = lhs.startIndex
            var ib = rhs.startIndex
            while ia < lhs.endIndex {
                if lhs[ia] != rhs[ib] {
                    diffs += 1
                    if diffs > 1 { return false }
                }
                ia = lhs.index(after: ia)
                ib = rhs.index(after: ib)
            }
            return true
        }
        let (short, long) = lenA < lenB ? (lhs, rhs) : (rhs, lhs)
        var ishort = short.startIndex
        var ilong = long.startIndex
        var skipped = false
        while ishort < short.endIndex && ilong < long.endIndex {
            if short[ishort] == long[ilong] {
                ishort = short.index(after: ishort)
                ilong = long.index(after: ilong)
            } else {
                if skipped { return false }
                skipped = true
                ilong = long.index(after: ilong)
            }
        }
        return true
    }
}
