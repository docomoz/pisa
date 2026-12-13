import Foundation

/// A boundary repair requires agreement from full-context acoustic and language
/// decodes. The clipped reads cannot supply a replacement.
enum RecognitionBoundaryRepair {
    struct Probe {
        let left: String
        let right: String
        let cut: Double
        let sharedAudio: Range<Double>
        /// When the excerpts show no suspicious text, check this unexplained
        /// interval for speech before asking the wider decoder to read it.
        let unexplainedGap: Range<Double>?
        fileprivate let evidence: Evidence
    }
    struct Proposal {
        let probe: Probe
        let word: RecognitionTimedWord
        fileprivate let leftAnchor: String
        fileprivate let rightAnchor: String
        fileprivate let crossing: Crossing?
    }
    struct Revision {
        let left: String
        let right: String
        /// Same clock as the supplied timed words. The caller validates and
        /// moves both segment endpoints together before applying the text.
        let cut: Double?
    }

    fileprivate enum Evidence {
        case localWord(leftAnchor: String, rightAnchor: String, word: String, observed: [RecognitionTimedWord])
        case crossing(left: [Edge], right: [Edge])
    }
    fileprivate struct Edge {
        let anchor: RecognitionTimedWord
        let fragments: ArraySlice<RecognitionTimedWord>
        let displayed: [String]
        let acoustic: [String]
        let edit: Range<String.Index>
        let separator: Range<String.Index>?
        let preservesAnchorCase: Bool

        var isEmpty: Bool { displayed.isEmpty && acoustic.isEmpty }
        var agreedWord: String? {
            guard let word = displayed.first, displayed.count == 1, displayed == acoustic, word.count >= 4 else { return nil }
            return word
        }
    }
    fileprivate struct Crossing {
        let left: Edge
        let right: Edge
        let cut: Double
        let pause: Double
    }

    private struct Token {
        let raw: String
        let canonical: String
        let range: Range<String.Index>
    }
    private struct Text {
        let source: String
        let tokens: [Token]
        init(_ source: String) {
            self.source = source
            tokens = pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                guard let range = Range(match.range, in: source) else { return nil }
                let raw = String(source[range])
                return Token(raw: raw, canonical: normalize(raw), range: range)
            }
        }
        func safeBoundary(_ token: Token, minimumLength: Int = 4) -> Bool {
            guard token.canonical.count >= minimumLength, token.canonical.allSatisfy(\.isLetter) else { return false }
            let attached: Set<Character> = ["-", "‐", "‑", "‒", "–", "—", "«", "»", "“", "”", "\"", "'", "‘", "’", "„", "‟", "(", ")", "[", "]", "{", "}"]
            if token.range.lowerBound > source.startIndex,
               attached.contains(source[source.index(before: token.range.lowerBound)]) { return false }
            if token.range.upperBound < source.endIndex, attached.contains(source[token.range.upperBound]) { return false }
            return true
        }
    }
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{M}\p{N}]+)?"#)
    // An actually heard short word must not become a "clipped prefix" merely
    // because the next longer word starts with the same letters.
    private static let completeShortWords: Set<String> = [
        "а", "и", "я", "в", "к", "с", "у", "о", "да", "ну", "но", "мы", "вы", "он", "ты",
        "по", "на", "за", "от", "до", "из", "об", "во", "со", "ко", "то", "та", "те", "же", "ли", "бы", "уж",
        "ей", "её", "ее", "ею", "им", "их",
        "эх", "ах", "ох", "ой", "ай", "эй", "ок", "a", "i", "ok"
    ]
    private static let boundaryUtterances = completeShortWords.union([
        "ага", "угу", "вот", "это", "или", "что", "как", "так", "ещё", "еще", "давай",
        "ладно", "окей", "yes", "no", "not", "yeah", "okay"
    ])
    private static let spacing = CharacterSet.whitespacesAndNewlines
    private static let ordinaryEnd = spacing.union(CharacterSet(charactersIn: ".,;:!?…"))
    private static let anchorTolerance = 0.18
    private static let minimumCrossing = 0.04
    private static let minimumUnexplainedGap = 0.18
    private static let clippedEdgeTolerance = 0.05

    private static func normalize(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }
    private static func protectsBoundaryWord(_ word: String, includesOrdinals: Bool = false) -> Bool {
        boundaryUtterances.contains(word)
            || (includesOrdinals ? RecognitionNumeral.isProtected(word) : RecognitionNumeral.isRussianCardinal(word))
            || RecognitionNegation.isRussian(word.replacingOccurrences(of: "ё", with: "е"))
    }

    private static func isRussianLetters(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }
    }
    private static func hasTiming(_ word: RecognitionTimedWord) -> Bool {
        word.start.isFinite && word.end.isFinite && word.end > word.start
    }
    private static func overlaps(_ word: RecognitionTimedWord, _ range: Range<Double>) -> Bool {
        hasTiming(word) && word.start < range.upperBound && word.end > range.lowerBound
    }

    /// Interleaved microphone speech must not hide an adjacent remote cut. Every
    /// turn updates its own file's predecessor, including non-recovered turns.
    static func adjacentPairs(_ segments: [TranscriptSegment]) -> [(left: Int, right: Int)] {
        var previous: [String: Int] = [:]
        var result: [(left: Int, right: Int)] = []
        for index in segments.indices {
            guard let file = segments[index].audioFile else { continue }
            if let left = previous[file] { result.append((left, index)) }
            previous[file] = index
        }
        return result
    }

    /// Cheap gate using only hypotheses already computed for the two excerpts.
    /// A confidently heard different word on either side vetoes the repair.
    static func probe(left: String, right: String, leftWords: [RecognitionTimedWord],
                      rightWords: [RecognitionTimedWord], cut: Double, sharedAudio: Range<Double>,
                      requireCrossing: Bool = false, protectsToken: (String) -> Bool = { _ in false }) -> Probe? {
        guard cut.isFinite, sharedAudio.lowerBound.isFinite, sharedAudio.upperBound.isFinite,
              sharedAudio.lowerBound < cut, sharedAudio.upperBound > cut else { return nil }
        if requireCrossing {
            let a = edges(Text(left), words: leftWords.suffix(3), cut: cut, leading: false, protectsToken: protectsToken)
            guard !a.isEmpty else { return nil }
            let b = edges(Text(right), words: rightWords.prefix(3), cut: cut, leading: true, protectsToken: protectsToken)
            let pairs = a.flatMap { left in b.map { (left, $0) } }
            guard pairs.contains(where: { viableEdges($0.0, $0.1, at: cut) }) else { return nil }
            let gap = pairs.compactMap { unexplainedSpeechGap($0.0, $0.1, at: cut) }.first
            return Probe(left: left, right: right, cut: cut, sharedAudio: sharedAudio, unexplainedGap: gap,
                         evidence: .crossing(left: a, right: b))
        }
        let a = Text(left), b = Text(right)
        guard a.tokens.count >= 2, b.tokens.count >= 2, leftWords.count >= 2, rightWords.count >= 2,
              let leftToken = a.tokens.last, let rightToken = b.tokens.first,
              a.safeBoundary(leftToken), b.safeBoundary(rightToken),
              isRussianLetters(leftToken.canonical), isRussianLetters(rightToken.canonical),
              !protectsBoundaryWord(leftToken.canonical), !protectsBoundaryWord(rightToken.canonical),
              !protectsToken(leftToken.canonical), !protectsToken(rightToken.canonical),
              right[..<rightToken.range.lowerBound].trimmingCharacters(in: spacing).isEmpty else { return nil }
        let leftGap = left[a.tokens[a.tokens.count - 2].range.upperBound..<leftToken.range.lowerBound]
        let leftSuffix = left[leftToken.range.upperBound...]
        let rightGap = right[rightToken.range.upperBound..<b.tokens[1].range.lowerBound]
        guard leftGap.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains),
              leftSuffix.unicodeScalars.allSatisfy(ordinaryEnd.contains),
              rightGap.unicodeScalars.allSatisfy(ordinaryEnd.contains) else { return nil }
        let before = a.tokens[a.tokens.count - 2].canonical, after = b.tokens[1].canonical
        guard before.count >= 3, after.count >= 3, before.allSatisfy(\.isLetter), after.allSatisfy(\.isLetter) else { return nil }
        let leftObserved: RecognitionTimedWord?
        if normalize(leftWords.last!.text) == before { leftObserved = nil }
        else if normalize(leftWords[leftWords.count - 2].text) == before { leftObserved = leftWords.last }
        else { return nil }
        let rightObserved: RecognitionTimedWord?
        if normalize(rightWords[0].text) == after { rightObserved = nil }
        else if normalize(rightWords[1].text) == after { rightObserved = rightWords[0] }
        else { return nil }
        let observed = [leftObserved, rightObserved].compactMap { $0 }
        let complete = Set(observed.map { normalize($0.text) }.filter { $0.count >= 4 })
        guard complete.count == 1, let word = complete.first,
              isRussianLetters(word), !protectsBoundaryWord(word), word != before, word != after else { return nil }
        // A cut can leave only one or two acoustic letters on one side. This
        // exact prefix never supplies the replacement; both full-context
        // decodes must later agree on the complete word and its actual timing.
        guard observed.allSatisfy({ piece in
            let text = normalize(piece.text)
            let agrees = text == word || ((1...2).contains(text.count) && isRussianLetters(text)
                                          && !protectsBoundaryWord(text) && word.hasPrefix(text))
            return agrees && !protectsToken(text) && hasTiming(piece)
        }) else { return nil }
        return Probe(left: left, right: right, cut: cut, sharedAudio: sharedAudio, unexplainedGap: nil,
                     evidence: .localWord(leftAnchor: before, rightAnchor: after, word: word, observed: observed))
    }

    /// Align the inner edge of the transcript and its clipped acoustic read.
    /// Keep a small number of alternatives until the full read selects the
    /// anchor. Neither clipped read needs to contain the restored word.
    private static func edges(_ text: Text, words: ArraySlice<RecognitionTimedWord>, cut: Double, leading: Bool,
                              protectsToken: (String) -> Bool) -> [Edge] {
        guard let first = text.tokens.first, let last = text.tokens.last,
              !words.isEmpty, words.allSatisfy(hasTiming),
              zip(words, words.dropFirst()).allSatisfy({ $0.start <= $1.start && $0.end <= $1.end }) else { return [] }
        let edgeToken = leading ? first : last
        let edgePunctuation = leading
            ? text.source[..<edgeToken.range.lowerBound] : text.source[edgeToken.range.upperBound...]
        guard edgePunctuation.unicodeScalars.allSatisfy((leading ? spacing : ordinaryEnd).contains) else { return [] }

        func eligible(_ token: String) -> Bool {
            isRussianLetters(token) && !protectsBoundaryWord(token, includesOrdinals: true) && !protectsToken(token)
        }
        return (0...min(2, text.tokens.count - 1)).compactMap { count in
            let token = text.tokens[leading ? count : text.tokens.count - 1 - count]
            guard text.safeBoundary(token, minimumLength: 3) else { return nil }
            let fragments = Array(leading ? text.tokens.prefix(count) : text.tokens.suffix(count))
            let fragmentEnd = fragments.last?.range.upperBound ?? token.range.lowerBound
            let edit = leading ? edgeToken.range.lowerBound..<fragmentEnd : token.range.upperBound..<edgeToken.range.upperBound
            let separator = leading ? fragmentEnd..<token.range.lowerBound : nil
            let neighbors = leading ? fragments : [token] + fragments
            let displayed = fragments.map(\.canonical)
            guard fragments.allSatisfy({ text.safeBoundary($0, minimumLength: 1) && eligible($0.canonical) }),
                  Set(displayed + [token.canonical]).count == displayed.count + 1,
                  zip(neighbors, neighbors.dropFirst()).allSatisfy({
                      text.source[$0.range.upperBound..<$1.range.lowerBound].unicodeScalars.allSatisfy(spacing.contains)
                  }) else { return nil }
            if let separator,
               !text.source[separator].unicodeScalars.allSatisfy(spacing.contains),
               text.source[separator].trimmingCharacters(in: spacing) != "," { return nil }
            let matches = words.indices.filter { normalize(words[$0].text) == token.canonical }
            guard matches.count == 1, let index = matches.first else { return nil }
            let anchor = words[index]
            let edge = leading ? anchor.start : anchor.end
            guard abs(edge - cut) <= 0.9 else { return nil }
            let observed = leading ? words[..<index] : words[(index + 1)...]
            let acoustic = observed.map { normalize($0.text) }
            guard count <= max(1, observed.count), acoustic.allSatisfy(eligible),
                  Set(acoustic + [token.canonical]).count == acoustic.count + 1 else { return nil }
            return Edge(anchor: anchor, fragments: observed, displayed: displayed, acoustic: acoustic, edit: edit,
                        separator: separator, preservesAnchorCase: protectsToken(token.canonical))
        }
    }

    private static func unexplainedSpeechGap(_ left: Edge, _ right: Edge, at cut: Double) -> Range<Double>? {
        let end = left.fragments.last?.end ?? left.anchor.end
        let start = right.fragments.first?.start ?? right.anchor.start
        if left.isEmpty && right.isEmpty {
            guard end <= cut - minimumCrossing, start >= cut + minimumCrossing,
                  start - end >= minimumUnexplainedGap else { return nil }
            return end..<start
        }
        // The text of a word may already be correct on one side while the
        // other excerpt skips its clipped syllables before the next anchor.
        guard start - end >= 0.10,
              (left.agreedWord != nil && right.isEmpty && abs(end - cut) <= clippedEdgeTolerance)
                || (right.agreedWord != nil && left.isEmpty && abs(start - cut) <= clippedEdgeTolerance) else { return nil }
        return end..<start
    }

    private static func viableEdges(_ left: Edge, _ right: Edge, at cut: Double) -> Bool {
        if left.isEmpty && right.isEmpty { return unexplainedSpeechGap(left, right, at: cut) != nil }
        if (left.isEmpty || left.agreedWord != nil) && (right.isEmpty || right.agreedWord != nil) {
            let end = left.fragments.last?.end ?? left.anchor.end
            let start = right.fragments.first?.start ?? right.anchor.start
            // Both excerpts already account for the local audio. Only look
            // again if those words actually touch the cut.
            guard start - end <= 0.025 || unexplainedSpeechGap(left, right, at: cut) != nil else { return false }
        }
        return !sameNonempty(left.displayed.last, right.displayed.first) && !sameNonempty(left.acoustic.last, right.acoustic.first)
    }

    /// Full audio must contain one unique anchored word in the shared region.
    static func proposal(_ probe: Probe, unionWords: [RecognitionTimedWord]) -> Proposal? {
        switch probe.evidence {
        case let .localWord(leftAnchor, rightAnchor, word, observed):
            let tokens = unionWords.map { normalize($0.text) }
            let matches = triplets(tokens, left: leftAnchor, word: word, right: rightAnchor)
            guard matches.count == 1, let index = matches.first else { return nil }
            let timed = unionWords[index]
            guard overlaps(timed, probe.sharedAudio),
                  unionWords.filter({ normalize($0.text) == word && overlaps($0, probe.sharedAudio) }).count == 1,
                  observed.allSatisfy({ overlaps($0, timed.start..<timed.end) }) else { return nil }
            return Proposal(probe: probe, word: timed, leftAnchor: leftAnchor, rightAnchor: rightAnchor, crossing: nil)

        case let .crossing(left, right):
            let hits = unionWords.indices.filter { index in
                let word = unionWords[index]
                return hasTiming(word) && word.start < probe.cut && word.end > probe.cut
            }
            guard hits.count == 1, let index = hits.first, index > 0, index + 1 < unionWords.count else { return nil }
            let timed = unionWords[index], before = unionWords[index - 1], after = unionWords[index + 1]
            let word = normalize(timed.text), leftAnchor = normalize(before.text), rightAnchor = normalize(after.text)
            guard timed.start <= probe.cut - minimumCrossing, timed.end >= probe.cut + minimumCrossing,
                  hasTiming(before), hasTiming(after), before.end <= timed.start, after.start >= timed.end,
                  probe.sharedAudio.lowerBound <= before.start, after.end <= probe.sharedAudio.upperBound,
                  word.count >= 4, isRussianLetters(word), !protectsBoundaryWord(word, includesOrdinals: true),
                  word != leftAnchor, word != rightAnchor,
                  let a = alignedEdge(left, to: before, crossing: timed),
                  let b = alignedEdge(right, to: after, crossing: timed),
                  viableEdges(a, b, at: probe.cut),
                  compatibleWithClippedWords(timed, left: a, right: b, cut: probe.cut),
                  triplets(unionWords.map { normalize($0.text) }, left: leftAnchor, word: word, right: rightAnchor).count == 1 else { return nil }
            let cut: Double
            if a.agreedWord == word {
                cut = timed.end
            } else if b.agreedWord == word {
                cut = timed.start
            } else {
                cut = probe.cut - timed.start >= timed.end - probe.cut ? timed.end : timed.start
            }
            guard cut < probe.cut || b.separator.map({ probe.right[$0].unicodeScalars.allSatisfy(spacing.contains) }) == true else { return nil }
            let pause = cut < probe.cut ? timed.start - before.end : after.start - timed.end
            return Proposal(probe: probe, word: timed, leftAnchor: leftAnchor, rightAnchor: rightAnchor,
                            crossing: Crossing(left: a, right: b, cut: cut, pause: pause))
        }
    }

    // Both models can collapse a real repetition. Keep repeats in the source
    // unless the dedicated shared-clip duplicate check proves they are one word.
    private static func sameNonempty(_ left: String?, _ right: String?) -> Bool {
        left != nil && left == right
    }

    private static func isLiteralClippedPiece(_ edge: Edge, of timed: RecognitionTimedWord, cut: Double, onLeft: Bool) -> Bool {
        guard let piece = edge.agreedWord, let fragment = edge.fragments.first else { return false }
        let word = normalize(timed.text)
        // A whole word the two clipped reads agree on can be shortened speech
        // only if its spelling and interval both line up with that same edge.
        // In particular a separate, repeated whole word is not a fragment.
        guard word.count >= piece.count + 3,
              onLeft ? word.hasPrefix(piece) : word.hasSuffix(piece) else { return false }
        let measuredCut = onLeft ? fragment.end : fragment.start
        let measuredOuterEdge = onLeft ? fragment.start : fragment.end
        let wholeOuterEdge = onLeft ? timed.start : timed.end
        let overlap = min(fragment.end, timed.end) - max(fragment.start, timed.start)
        return abs(measuredCut - cut) <= clippedEdgeTolerance
            && abs(measuredOuterEdge - wholeOuterEdge) <= 0.10
            && overlap >= (fragment.end - fragment.start) * (2.0 / 3)
    }

    private static func compatibleWithClippedWords(_ timed: RecognitionTimedWord, left: Edge, right: Edge, cut: Double) -> Bool {
        // A wider decode may complete a literal fragment. It cannot replace a
        // word that both clipped readings already agree on without that link.
        let word = normalize(timed.text)
        switch (left.agreedWord, right.agreedWord) {
        case let (leading?, trailing?):
            return word == leading + trailing
                || (word == trailing && isLiteralClippedPiece(left, of: timed, cut: cut, onLeft: true))
                || (word == leading && isLiteralClippedPiece(right, of: timed, cut: cut, onLeft: false))
        case let (leading?, nil):
            let rest = (right.acoustic.isEmpty ? right.displayed : right.acoustic).joined()
            if word == leading { return rest.isEmpty || word.hasSuffix(rest) }
            return rest.isEmpty ? isLiteralClippedPiece(left, of: timed, cut: cut, onLeft: true) : word == leading + rest
        case let (nil, trailing?):
            let rest = (left.acoustic.isEmpty ? left.displayed : left.acoustic).joined()
            if word == trailing { return rest.isEmpty || word.hasPrefix(rest) }
            return rest.isEmpty ? isLiteralClippedPiece(right, of: timed, cut: cut, onLeft: false) : word == rest + trailing
        case (nil, nil):
            return true
        }
    }

    private static func alignedEdge(_ edges: [Edge], to anchor: RecognitionTimedWord,
                                    crossing word: RecognitionTimedWord) -> Edge? {
        let matches = edges.filter { edge in
            normalize(edge.anchor.text) == normalize(anchor.text)
                && overlaps(edge.anchor, anchor.start..<anchor.end)
                && abs(edge.anchor.start - anchor.start) <= anchorTolerance
                && abs(edge.anchor.end - anchor.end) <= anchorTolerance
                && edge.fragments.allSatisfy { fragment in
                    // A distinct word well inside either turn must not be eaten
                    // by a slight timestamp overlap near the cut.
                    let shared = min(fragment.end, word.end) - max(fragment.start, word.start)
                    return shared > 0 && shared >= (fragment.end - fragment.start) / 2
                }
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// With weaker voice evidence, the legacy repair may clean the already
    /// recognized word on its acoustically supported side. A reading heard
    /// only in the other excerpt's padding cannot establish ownership.
    static func preservesLegacyOwnership(_ proposal: Proposal, leftWords: [RecognitionTimedWord],
                                         rightWords: [RecognitionTimedWord]) -> Bool {
        guard proposal.crossing == nil, hasTiming(proposal.word) else { return false }
        let cut = proposal.probe.cut
        let onLeft = proposal.word.start < cut
        guard let local = onLeft ? leftWords.last : rightWords.first,
              hasTiming(local), normalize(local.text) == normalize(proposal.word.text) else { return false }
        let leftEdge = max(local.start, proposal.word.start)
        let rightEdge = min(local.end, proposal.word.end)
        let supported = onLeft ? min(cut, rightEdge) - leftEdge : rightEdge - max(cut, leftEdge)
        return supported >= 0.04
    }

    /// The unprompted replay must independently agree on the exact unique
    /// anchor/word/anchor sequence. Preserve every word outside the two fragments.
    static func confirm(_ proposal: Proposal, reread: String, acousticText: String? = nil,
                        allowsLowercasing: (String) -> Bool = { _ in false },
                        normalizeReplacement: (String) -> String = { $0 }) -> Revision? {
        let probe = proposal.probe, replay = Text(reread)
        let matches = triplets(replay.tokens.map(\.canonical), left: proposal.leftAnchor,
                               word: normalize(proposal.word.text), right: proposal.rightAnchor)
        guard matches.count == 1, let index = matches.first, replay.safeBoundary(replay.tokens[index]) else { return nil }
        if let crossing = proposal.crossing {
            let first = replay.tokens[index - 1], word = replay.tokens[index], last = replay.tokens[index + 1]
            let belongsToLeft = crossing.cut > probe.cut
            let separator = crossing.right.separator.map { String(probe.right[$0]).trimmingCharacters(in: spacing) } ?? ""
            let rereadSeparator = replay.source[word.range.upperBound..<last.range.lowerBound].trimmingCharacters(in: spacing)
            guard replay.source[first.range.upperBound..<word.range.lowerBound].unicodeScalars.allSatisfy(spacing.contains),
                  rereadSeparator.isEmpty || rereadSeparator == separator else { return nil }
            let replacement = normalizeReplacement(word.raw)
            let normalized = Text(replacement)
            guard normalized.tokens.count == 1, let token = normalized.tokens.first,
                  token.range == replacement.startIndex..<replacement.endIndex else { return nil }
            let oldLeft = String(probe.left[crossing.left.edit])
            let leftText = normalize(oldLeft.trimmingCharacters(in: spacing)) == token.canonical ? oldLeft : " " + replacement
            let rightRange = belongsToLeft
                ? crossing.right.edit.lowerBound..<(crossing.right.separator?.upperBound ?? crossing.right.edit.upperBound)
                : crossing.right.edit
            let oldRight = String(probe.right[rightRange])
            let rightText = normalize(oldRight) == token.canonical ? oldRight : (rightRange.isEmpty ? replacement + " " : replacement)
            var revisedLeft = probe.left.replacingCharacters(in: crossing.left.edit, with: belongsToLeft ? leftText : "")
            var revisedRight = probe.right.replacingCharacters(in: rightRange, with: belongsToLeft ? "" : rightText)
            if let acousticText, revisedLeft != probe.left || revisedRight != probe.right,
               crossing.pause <= 0.12 {
                let acoustic = Text(acousticText)
                let heard = triplets(acoustic.tokens.map(\.canonical), left: proposal.leftAnchor,
                                     word: normalize(proposal.word.text), right: proposal.rightAnchor)
                let gapAfterWord = word.range.upperBound..<last.range.lowerBound
                if heard.count == 1, let acousticIndex = heard.first,
                   !belongsToLeft || replay.source[gapAfterWord].unicodeScalars.allSatisfy(spacing.contains) {
                    let acousticLeftIndex = belongsToLeft ? acousticIndex : acousticIndex - 1
                    let acousticEnd = acoustic.tokens[acousticLeftIndex].range.upperBound
                    let acousticStart = acoustic.tokens[acousticLeftIndex + 1].range.lowerBound
                    if acoustic.source[acousticEnd..<acousticStart].unicodeScalars.allSatisfy(spacing.contains) {
                        let ending = revisedLeft.trimmingCharacters(in: spacing)
                        if ending.last == ".", ending.dropLast().last?.isLetter == true {
                            revisedLeft = String(ending.dropLast())
                        }
                        if revisedLeft.last(where: { !$0.isWhitespace })?.isLetter == true,
                           crossing.right.displayed.isEmpty, !crossing.right.preservesAnchorCase,
                           let original = Text(probe.right).tokens.first, original.raw.first?.isUppercase == true,
                           original.raw.dropFirst().allSatisfy(\.isLowercase), isRussianLetters(original.canonical),
                           last.raw == original.canonical, acoustic.tokens[acousticIndex + 1].raw == last.raw,
                           allowsLowercasing(original.canonical) {
                            let prefix = belongsToLeft ? "" : rightText
                            revisedRight = probe.right.replacingCharacters(in: original.range, with: prefix + last.raw)
                        }
                    }
                }
            }
            return Revision(left: revisedLeft, right: revisedRight, cut: crossing.cut)
        }
        // Spelling preferences apply only after the raw audio proof succeeds,
        // and only to this token; unrelated transcript text stays untouched.
        let replacement = normalizeReplacement(replay.tokens[index].raw)
        guard replacement.contains(where: \.isLetter) else { return nil }
        let left = Text(probe.left), right = Text(probe.right)
        guard let last = left.tokens.last, let first = right.tokens.first else { return nil }
        let revisedLeft: String, revisedRight: String
        if proposal.word.start < probe.cut {
            revisedLeft = probe.left.replacingCharacters(in: last.range, with: replacement)
            var suffix = probe.right[first.range.upperBound...]
            let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:.!?…—–-"))
            while let scalar = suffix.unicodeScalars.first, separators.contains(scalar) { suffix = suffix.dropFirst() }
            revisedRight = String(suffix)
        } else {
            let prefix = probe.left[..<last.range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            revisedLeft = prefix + probe.left[last.range.upperBound...]
            revisedRight = probe.right.replacingCharacters(in: first.range, with: replacement)
        }
        guard !revisedLeft.isEmpty, !revisedRight.isEmpty else { return nil }
        return Revision(left: revisedLeft, right: revisedRight, cut: nil)
    }

    private static func triplets(_ words: [String], left: String, word: String, right: String) -> [Int] {
        guard words.count >= 3 else { return [] }
        return (1..<(words.count - 1)).filter {
            words[$0 - 1] == left && words[$0] == word && words[$0 + 1] == right
        }
    }
}
