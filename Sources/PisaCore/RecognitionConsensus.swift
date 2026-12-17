import Foundation
import NaturalLanguage

enum RecognitionConsensus {
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+|[\p{Sc}%‰‱]"#)
    private static let meaningMarkers: Set<String> = [
        "не", "ни", "нет", "нельзя", "никогда", "никто", "ничего", "нигде", "никак", "без", "или", "либо",
    ]
    private static let affirmations: Set<String> = ["да", "ага", "угу", "окей"]
    private static let alignmentHesitations: Set<String> = ["э", "ээ", "эм", "мм"]
    private static let technologyVocabulary = TechnologyVocabulary(personalVocabulary: "")

    private static func isLongLatinWord(_ word: String) -> Bool {
        word.count >= 4 && word.utf8.allSatisfy { (97...122).contains($0) }
    }

    private static func technologyReadings(in text: String) -> [NSRange: String] {
        let readings = technologyVocabulary.matches(in: text).compactMap { match -> (NSRange, String)? in
            let term = match.term.lowercased()
            guard isLongLatinWord(term), match.range.length >= 4,
                  let range = Range(match.range, in: text),
                  isRussian(text[range].lowercased().replacingOccurrences(of: "ё", with: "е")),
                  match.ending.isEmpty || !AbbreviationFamilies.isBase(match.term) else { return nil }
            return (match.range, term)
        }
        return Dictionary(readings, uniquingKeysWith: { first, _ in first })
    }

    private static func alignmentKeys(in text: String, tokens: [Token], written: Set<String>) -> [String] {
        guard !written.isEmpty else { return tokens.map(\.key) }
        let readings = technologyReadings(in: text)
        return tokens.map { token in
            guard isRussian(token.key), let term = readings[NSRange(token.range, in: text)],
                  written.contains(term) else { return token.key }
            return term
        }
    }

    static func confirmsTechnologySpelling(_ written: String, at range: Range<String.Index>, in speech: String) -> Bool {
        guard isLongLatinWord(written.lowercased()) else { return false }
        return technologyReadings(in: speech)[NSRange(range, in: speech)] == written.lowercased()
    }

    private static let nominalFlexions: Set<String> = [
        "а", "я", "у", "ю", "е", "и", "ы", "о", "ом", "ем", "ой", "ей", "ам", "ям", "ах", "ях",
        "ами", "ями", "ов", "ев",
    ]
    private static let adjectiveFlexions: Set<String> = [
        "ый", "ий", "ой", "ая", "яя", "ое", "ее", "ые", "ие", "ого", "его", "ому", "ему",
        "ым", "им", "ом", "ем", "ую", "юю", "ых", "их", "ыми", "ими", "ей",
    ]
    private static let verbFlexions: Set<String> = [
        "ем", "ём", "ет", "ёт", "им", "ит", "ешь", "ёшь", "ете", "ёте", "ите", "ут", "ют", "ат", "ят",
    ]

    static func isFlexionAnchor(_ first: String, _ second: String) -> Bool {
        guard min(first.count, second.count) >= 6, first.prefix(5) == second.prefix(5) else { return false }
        let a = first.replacingOccurrences(of: "ё", with: "е")
        let b = second.replacingOccurrences(of: "ё", with: "е")
        guard a != b, isRussian(a), isRussian(b) else { return false }
        let shared = zip(first, second).prefix { $0.0 == $0.1 }.count
        let shortestStem = max(5, max(first.count, second.count) - 3)
        guard shared >= shortestStem, !isSensitiveAtCut(a), !isSensitiveAtCut(b),
              !quantityUnits.contains(a), !quantityUnits.contains(b) else { return false }
        for stem in shortestStem...shared {
            let left = String(first.dropFirst(stem)), right = String(second.dropFirst(stem))
            if [nominalFlexions, adjectiveFlexions, verbFlexions].contains(where: { $0.contains(left) && $0.contains(right) }) {
                return true
            }
        }
        // The thematic vowel can supply the fifth shared letter (делаем/делает).
        return "еёи".contains(first.prefix(shared).last!)
            && Set([String(first.dropFirst(shared)), String(second.dropFirst(shared))]) == ["м", "т"]
    }

    static func preservesYo(from original: String, in replacement: String) -> Bool {
        !replacement.lowercased().difference(from: original.lowercased()).contains { edit in
            if case .remove(_, let letter, _) = edit { return letter == "ё" }
            return false
        }
    }

    private static func copyingYo(from source: String, into target: String) -> String {
        let sourceChars = Array(source)
        var targetChars = Array(target)
        guard sourceChars.count == targetChars.count else { return target }
        var changed = false
        for i in sourceChars.indices {
            if sourceChars[i].lowercased() == "ё", targetChars[i].lowercased() == "е" {
                targetChars[i] = targetChars[i].isUppercase ? "Ё" : "ё"
                changed = true
            }
        }
        return changed ? String(targetChars) : target
    }

    static func restoringYo(from old: String, into new: String) -> String {
        guard !preservesYo(from: old, in: new) else { return new }
        let oldChars = Array(old)
        var newChars = Array(new)
        var sharedPrefix = 0
        for (oc, nc) in zip(oldChars, newChars) {
            let of = oc.lowercased() == "ё" ? "е" : oc.lowercased()
            let nf = nc.lowercased() == "ё" ? "е" : nc.lowercased()
            guard of == nf else { break }
            sharedPrefix += 1
        }
        guard sharedPrefix > 0 else { return new }
        if let canonical = TranscriptOrthography.yoSpelling(for: Substring(new)),
           preservesYo(from: old, in: canonical) {
            let canonicalChars = Array(canonical)
            if canonicalChars.count == newChars.count,
               (0..<sharedPrefix).contains(where: {
                   oldChars[$0].lowercased() == "ё" && newChars[$0].lowercased() == "е" && canonicalChars[$0] == "ё"
               }) {
                return copyingYo(from: canonical, into: new)
            }
        }
        guard sharedPrefix >= 6 else { return new }
        var restored = false
        for i in 0..<(sharedPrefix - 1) where oldChars[i].lowercased() == "ё" && newChars[i].lowercased() == "е" {
            newChars[i] = newChars[i].isUppercase ? "Ё" : "ё"
            restored = true
        }
        guard restored else { return new }
        let candidate = String(newChars)
        return RussianLexicon.isKnownRussianWord(candidate) ? candidate : new
    }

    private static func spanPreservingYo(
        from original: String, source: [Token], old: Range<Int>, first: [String],
        into evidence: String, evidenceTokens: [Token], new: Range<Int>, evidenceKeys: [String],
        evidenceRange: Range<String.Index>,
        candidate: String, candidateTokens: [Token], candidateSpan: Range<Int>, candidateKeys: [String]
    ) -> String {
        guard !new.isEmpty else { return String(evidence[evidenceRange]) }
        let oldSlice = Array(first[old])
        let newSlice = Array(evidenceKeys[new])
        let diff = newSlice.difference(from: oldSlice)
        let removed = Set(diff.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
        let inserted = Set(diff.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })
        let pairedOffsets = Array(zip(oldSlice.indices.filter { !removed.contains($0) },
                                      newSlice.indices.filter { !inserted.contains($0) }))
        let pairedOldByNewOffset = Dictionary(uniqueKeysWithValues: pairedOffsets.map { ($0.1, old.lowerBound + $0.0) })
        let pairedOldIndices = Set(pairedOffsets.map { old.lowerBound + $0.0 })
        let unpairedOldSurfaces = old.filter { !pairedOldIndices.contains($0) }.map { String(original[source[$0].range]) }

        let baseLocation = NSRange(evidenceRange, in: evidence).location
        let output = NSMutableString(string: String(evidence[evidenceRange]))
        for offset in (0..<new.count).reversed() {
            let ni = new.lowerBound + offset
            let rawSurface = String(evidence[evidenceTokens[ni].range])
            var updatedSurface = rawSurface
            if let oi = pairedOldByNewOffset[offset] {
                let oldSurface = String(original[source[oi].range])
                if !preservesYo(from: oldSurface, in: updatedSurface) {
                    updatedSurface = copyingYo(from: oldSurface, into: updatedSurface)
                }
            } else {
                for oldSurface in unpairedOldSurfaces where !preservesYo(from: oldSurface, in: updatedSurface) {
                    let restored = restoringYo(from: oldSurface, into: updatedSurface)
                    if restored != updatedSurface {
                        updatedSurface = restored
                        break
                    }
                }
            }
            if candidateSpan.count == new.count {
                let ci = candidateSpan.lowerBound + offset
                if candidateKeys[ci] == evidenceKeys[ni] {
                    let candidateSurface = String(candidate[candidateTokens[ci].range])
                    if updatedSurface == updatedSurface.lowercased(),
                       isUppercaseCyrillicAbbreviation(candidateSurface) {
                        updatedSurface = candidateSurface
                    } else if !preservesYo(from: candidateSurface, in: updatedSurface) {
                        updatedSurface = copyingYo(from: candidateSurface, into: updatedSurface)
                    }
                }
            }
            if updatedSurface != rawSurface {
                let tokenNS = NSRange(evidenceTokens[ni].range, in: evidence)
                let localRange = NSRange(location: tokenNS.location - baseLocation, length: tokenNS.length)
                output.replaceCharacters(in: localRange, with: updatedSurface)
            }
        }
        return output as String
    }

    /// Retain speech that both unprompted decoders heard on the same long turn.
    /// Keep disagreements visible without losing corroborated speech after them.
    private static func containsWords(_ original: [String], in reading: [String]) -> Bool {
        reading.indices.contains { reading[$0...].starts(with: original) }
    }

    private static func russianTurnEvidence(original: String, corroboration: String)
        -> (originalWords: [String], initialisms: Set<String>, acousticTokens: [Token])? {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else { return nil }
        let originalTokens = tokens(original)
        let originalWords = originalTokens.map(\.key)
        let acousticTokens = tokens(corroboration).filter { !alignmentHesitations.contains($0.key) }
        guard acousticTokens.count >= max(8, originalWords.count * 2) else { return nil }
        // The sparse Latin-turn caller supplies a Latin source. A match on
        // non-Russian tokens survives every candidate-dependent alignment.
        if originalWords.allSatisfy({ !isRussian($0) }),
           containsWords(originalWords, in: acousticTokens.map(\.key)) { return nil }
        let initialisms = Set(originalTokens.compactMap { token -> String? in
            let spelling = original[token.range]
            return (2...6).contains(spelling.count) && spelling.utf8.allSatisfy { (65...90).contains($0) }
                ? token.key : nil
        })
        return (originalWords, initialisms, acousticTokens)
    }

    static func canCorroborateRussianTurn(original: String, corroboration: String) -> Bool {
        !BackchannelLanguage.containsLiteralMarks(original) && !BackchannelLanguage.containsLiteralMarks(corroboration)
            && russianTurnEvidence(original: original, corroboration: corroboration) != nil
    }

    static func corroboratedRussianTurn(original: String, candidate: String, corroboration: String) -> String? {
        guard MeetingSpeechText.accepts(candidate),
              let (originalWords, initialisms, acousticTokens) = russianTurnEvidence(original: original,
                  corroboration: corroboration) else { return nil }
        let candidateTokens = tokens(candidate).filter { !alignmentHesitations.contains($0.key) }
        let written = Set(candidateTokens.map(\.key).filter(isLongLatinWord))
        func keys(for tokens: [Token], in text: String) -> [String] {
            alignmentKeys(in: text, tokens: tokens, written: written).map { key in
                guard isRussian(key), let latin = key.applyingTransform(.toLatin, reverse: false),
                      initialisms.contains(latin) else { return key }
                return latin
            }
        }
        let checked = keys(for: candidateTokens, in: candidate), heard = keys(for: acousticTokens, in: corroboration)
        guard min(checked.count, heard.count) >= max(8, originalWords.count * 2),
              [checked, heard].allSatisfy({ words in
                  words.filter(isRussian).count * 4 >= words.count * 3
                      && !containsWords(originalWords, in: words)
              }),
              checked.prefix(3).elementsEqual(heard.prefix(3)), checked.suffix(3).elementsEqual(heard.suffix(3)) else { return nil }

        let difference = checked.difference(from: heard)
        let insertions = Set(difference.insertions.compactMap { change -> Int? in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        let removals = Set(difference.removals.compactMap { change -> Int? in
            if case .remove(let offset, _, _) = change { return offset }
            return nil
        })
        let paired = Array(zip(checked.indices.filter { !insertions.contains($0) },
                               heard.indices.filter { !removals.contains($0) }))
        guard paired.count * 100 >= max(checked.count, heard.count) * 85 else { return nil }

        var gaps: [NSRange] = []
        for (index, pair) in zip(paired, paired.dropFirst()).enumerated() {
            let (left, right) = pair
            let checkedGap = (left.0 + 1)..<right.0, heardGap = (left.1 + 1)..<right.1
            guard !checkedGap.isEmpty || !heardGap.isEmpty else { continue }
            let anchoredBefore = index > 0 && paired[index - 1].0 + 1 == left.0 && paired[index - 1].1 + 1 == left.1
            let anchoredAfter = index + 2 < paired.count && paired[index + 2].0 == right.0 + 1 && paired[index + 2].1 == right.1 + 1
            guard anchoredBefore || anchoredAfter, gaps.count < 3, max(checkedGap.count, heardGap.count) <= 3 else { return nil }
            let disputed = Array(checked[checkedGap]) + Array(heard[heardGap])
            guard disputed.allSatisfy({ word in
                !meaningMarkers.contains(word) && !quantityUnits.contains(word) && !isNumberWord(word)
                    && word.allSatisfy(\.isLetter)
            }) else { return nil }
            let range = candidateTokens[left.0].range.upperBound..<candidateTokens[right.0].range.lowerBound
            guard !intersectsLiteral(range, in: candidate) else { return nil }
            gaps.append(NSRange(range, in: candidate))
        }
        let result = NSMutableString(string: candidate)
        for range in gaps.reversed() {
            result.replaceCharacters(in: range, with: " … ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only identifies an audio disagreement worth checking; never supplies text.
    static func hasSplitDisagreement(original: String, corroboration: String, vocabulary: String) -> Bool {
        !splitChanges(original: original, corroboration: corroboration, vocabulary: vocabulary).isEmpty
    }

    /// A real acoustic hypothesis may guide the fresh audio decode. Both raw
    /// outputs must agree locally; glossary-normalized output is not evidence.
    static func revisedSplitText(original: String, candidate: String, corroboration: String, vocabulary: String) -> String? {
        revisedAnchoredText(original: original, candidate: candidate, corroboration: corroboration,
                            vocabulary: vocabulary, kind: .split)
    }

    /// Collapse an intra-segment phrase loop (`A [0..N bridge] A`) when both
    /// independent reads (`acoustic` and `verified`)—or, when `verified` is
    /// unavailable, `acoustic` matching the entire kept text across 0..3 bridge
    /// words—confirm the >= 4-word phrase was spoken once. Preserves casing,
    /// `ё`, and surrounding punctuation from `original`.
    static func collapsingConfirmedPhraseLoop(original: String, acoustic: String,
                                              verified: String?, vocabulary: String = "") -> String? {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(acoustic) else { return nil }
        if let verified {
            guard MeetingSpeechText.accepts(verified) else { return nil }
        }
        let source = tokens(original)
        let evidence = tokens(acoustic)
        let origKeys = source.map(\.key)
        let acKeys = evidence.map(\.key)
        guard origKeys.count >= 8,
              origKeys.filter(isRussian).count * 2 > origKeys.count,
              acKeys.filter(isRussian).count * 2 > acKeys.count,
              let loop = RussianRecognition.confirmedPhraseLoopRange(originalWords: origKeys, acousticWords: acKeys) else {
            return nil
        }
        let firstRange = loop.firstRange
        let secondRange = loop.secondRange
        let bridgeRange = firstRange.upperBound..<secondRange.lowerBound
        let fullLoopRange = wordRange(firstRange.lowerBound..<secondRange.upperBound, tokens: source)
        guard !intersectsLiteral(fullLoopRange, in: original) else { return nil }

        let phrase = Array(origKeys[firstRange])
        func occurrences(of sub: [String], in keys: [String]) -> [Int] {
            guard !sub.isEmpty, keys.count >= sub.count else { return [] }
            var hits: [Int] = []
            var cursor = 0
            while cursor + sub.count <= keys.count {
                if keys[cursor..<(cursor + sub.count)].elementsEqual(sub) {
                    hits.append(cursor)
                    cursor += sub.count
                } else {
                    cursor += 1
                }
            }
            return hits
        }

        let acHits = occurrences(of: phrase, in: acKeys)
        guard acHits.count == 1, let acHit = acHits.first else { return nil }
        let protected = protectedWords(in: origKeys, vocabulary: vocabulary)
        func protectedInBridgeLost(in extraKeys: [String]?) -> Bool {
            for span in protected where span.overlaps(bridgeRange) {
                let termKeys = Array(origKeys[span])
                if !occurrences(of: termKeys, in: acKeys).isEmpty { return true }
                if let extraKeys, !occurrences(of: termKeys, in: extraKeys).isEmpty { return true }
            }
            return false
        }

        func spliceKeepingFirst() -> String {
            let cutStart = source[firstRange.upperBound - 1].range.upperBound
            if secondRange.upperBound == source.count {
                let trailing = original[source[secondRange.upperBound - 1].range.upperBound...]
                if trailing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let gapPunct = original[cutStart..<source[firstRange.upperBound].range.lowerBound]
                        .prefix(while: { ".!?…".contains($0) })
                    return String(original[..<cutStart]) + String(gapPunct)
                }
                return String(original[..<cutStart]) + String(trailing)
            }
            let resume = source[secondRange.upperBound - 1].range.upperBound
            return String(original[..<cutStart]) + String(original[resume...])
        }

        func spliceKeepingSecond() -> String {
            if firstRange.lowerBound == 0 {
                var tail = String(original[source[secondRange.lowerBound].range.lowerBound...])
                if original[source[0].range].first?.isUppercase == true,
                   let firstLetter = tail.firstIndex(where: \.isLetter),
                   tail[firstLetter].isLowercase {
                    let nextIdx = tail.index(after: firstLetter)
                    tail = String(tail[..<firstLetter]) + tail[firstLetter].uppercased() + tail[nextIdx...]
                }
                return tail
            }
            let cutStart = source[firstRange.lowerBound].range.lowerBound
            let resume = source[secondRange.lowerBound].range.lowerBound
            return String(original[..<cutStart]) + String(original[resume...])
        }

        if let verified {
            let verTokens = tokens(verified)
            let verKeys = verTokens.map(\.key)
            guard verKeys.filter(isRussian).count * 2 > verKeys.count else { return nil }
            let verHits = occurrences(of: phrase, in: verKeys)
            guard verHits.count == 1, let verHit = verHits.first,
                  !protectedInBridgeLost(in: verKeys) else { return nil }

            let leftOuter = Array(origKeys[..<firstRange.lowerBound].suffix(2))
            let rightOuter = Array(origKeys[secondRange.upperBound...].prefix(2))

            func anchorsMatch(in keys: [String], hit: Int, requireLeft: Bool, requireRight: Bool) -> Bool {
                if requireLeft {
                    if leftOuter.isEmpty {
                        if hit != 0 { return false }
                    } else {
                        guard hit >= leftOuter.count,
                              keys[(hit - leftOuter.count)..<hit].elementsEqual(leftOuter) else { return false }
                    }
                }
                if requireRight {
                    let afterHit = hit + phrase.count
                    if rightOuter.isEmpty {
                        if afterHit != keys.count { return false }
                    } else {
                        guard afterHit + rightOuter.count <= keys.count,
                              keys[afterHit..<(afterHit + rightOuter.count)].elementsEqual(rightOuter) else { return false }
                    }
                }
                return true
            }

            if anchorsMatch(in: acKeys, hit: acHit, requireLeft: true, requireRight: true)
                && anchorsMatch(in: verKeys, hit: verHit, requireLeft: true, requireRight: true) {
                return spliceKeepingFirst()
            }
            return nil
        }

        // Unverified fallback (Qwen unavailable): strictly require 0..3 bridge words
        // and full alignment of the kept text with acoustic across left and right anchors.
        guard bridgeRange.count <= 3, !protectedInBridgeLost(in: nil) else { return nil }
        let keptFirst = Array(origKeys[..<firstRange.upperBound] + origKeys[secondRange.upperBound...])
        if keptFirst == acKeys {
            return spliceKeepingFirst()
        }
        let keptSecond = Array(origKeys[..<firstRange.lowerBound] + origKeys[secondRange.lowerBound...])
        if keptSecond == acKeys {
            return spliceKeepingSecond()
        }
        return nil
    }

    private static func revisedAnchoredText(original: String, candidate: String, corroboration: String,
                                            vocabulary: String, kind: AnchoredEditKind) -> String? {
        guard MeetingSpeechText.accepts(candidate) else { return nil }
        let source = tokens(original), evidence = tokens(corroboration), retry = tokens(candidate)
        let written = Set(source.map(\.key).filter(isLongLatinWord))
        let checked = alignmentKeys(in: candidate, tokens: retry, written: written)
        let heard = alignmentKeys(in: corroboration, tokens: evidence, written: written)
        var edits: [Range<Int>: Set<String>] = [:]
        for change in anchoredChanges(original: original, corroboration: corroboration, vocabulary: vocabulary, kind: kind) {
            let matches = splitMatches(in: checked, left: change.left, right: change.right)
            guard matches.count == 1, let matched = matches.first,
                  checked[matched].elementsEqual(heard[change.new]),
                  retry[matched].map({ candidate[$0.range].lowercased() })
                    == evidence[change.new].map({ corroboration[$0.range].lowercased() }),
                  safeSplitContext(matched, left: change.left, right: change.right, tokens: retry, text: candidate) else { continue }
            let replacement = String(candidate[wordRange(matched, tokens: retry)])
            let originalLetters = source[change.old].map { original[$0.range] }.joined()
            let replacementLetters = retry[matched].map { candidate[$0.range] }.joined()
            guard preservesYo(from: originalLetters, in: replacementLetters) else { continue }
            guard let side = change.flexionSide else {
                edits[change.old, default: []].insert(replacement)
                continue
            }
            // The neighboring word is copied only after the two fresh reads
            // agree on the exact form, including е/ё.
            func anchorAndGap(in text: String, tokens: [Token], span: Range<Int>) -> (Substring, Substring) {
                let anchor = side == .left ? tokens[span.lowerBound - 1] : tokens[span.upperBound]
                let site = wordRange(span, tokens: tokens)
                let gap = side == .left ? anchor.range.upperBound..<site.lowerBound : site.upperBound..<anchor.range.lowerBound
                return (text[anchor.range], text[gap])
            }
            let (oldWord, separator) = anchorAndGap(in: original, tokens: source, span: change.old)
            let (newWord, candidateGap) = anchorAndGap(in: candidate, tokens: retry, span: matched)
            let (heardWord, acousticGap) = anchorAndGap(in: corroboration, tokens: evidence, span: change.new)
            guard newWord == heardWord, isFlexionAnchor(String(oldWord), String(newWord)),
                  preservesYo(from: String(oldWord), in: String(newWord)),
                  [separator, candidateGap, acousticGap].allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isWhitespace && !$0.isNewline } })
            else { continue }
            let old = side == .left ? (change.old.lowerBound - 1)..<change.old.upperBound
                : change.old.lowerBound..<(change.old.upperBound + 1)
            let phrase = side == .left ? String(newWord) + separator + replacement : replacement + separator + newWord
            edits[old, default: []].insert(phrase)
        }
        // Overlapping or conflicting proposals do not identify a unique edit.
        let accepted = edits.filter { span, replacements in
            replacements.count == 1 && !edits.keys.contains { $0 != span && $0.overlaps(span) }
        }.sorted { $0.key.lowerBound > $1.key.lowerBound }
        guard !accepted.isEmpty else { return nil }
        var revised = original
        for (span, replacements) in accepted {
            revised.replaceSubrange(wordRange(span, tokens: source), with: replacements.first!)
        }
        return revised
    }

    private enum AnchorSide: Equatable { case left, right }
    private enum AnchoredEditKind: Equatable { case split, wordWithFlexion }

    private struct AnchoredChange {
        var old: Range<Int>
        var new: Range<Int>
        var left: [String]
        var right: [String]
        var flexionSide: AnchorSide?
    }

    private static func splitChanges(original: String, corroboration: String, vocabulary: String) -> [AnchoredChange] {
        anchoredChanges(original: original, corroboration: corroboration, vocabulary: vocabulary, kind: .split)
    }

    private static func anchoredChanges(original: String, corroboration: String, vocabulary: String,
                                        kind: AnchoredEditKind) -> [AnchoredChange] {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else { return [] }
        let source = tokens(original), evidence = tokens(corroboration)
        let first = source.map(\.key), rawHeard = evidence.map(\.key)
        guard [first, rawHeard].allSatisfy({ $0.filter(isRussian).count * 2 > $0.count }) else { return [] }
        let heard = alignmentKeys(in: corroboration, tokens: evidence, written: Set(first.filter(isLongLatinWord)))
        guard first != heard else { return [] }
        let protected = protectedWords(in: first, vocabulary: vocabulary)
        func acousticMatches(left: [String], right: [String]) -> [Range<Int>] {
            let exact = splitMatches(in: heard, left: left, right: right)
            return exact.isEmpty ? splitMatches(in: heard, left: left, right: right, allowingFlexion: true) : exact
        }
        var changes: [AnchoredChange] = []
        for start in first.indices {
            for width in 1...min(kind == .split ? 3 : 1, first.count - start) {
                let old = start..<(start + width)
                let leftCount = old.upperBound == first.count ? 2 : 1
                let rightCount = old.lowerBound == 0 ? 2 : 1
                guard (old.lowerBound == 0 || old.lowerBound >= leftCount),
                      (old.upperBound == first.count || first.count - old.upperBound >= rightCount),
                      !(old.lowerBound == 0 && old.upperBound == first.count) else { continue }
                let left = old.lowerBound == 0 ? [] : Array(first[(old.lowerBound - leftCount)..<old.lowerBound])
                let right = old.upperBound == first.count ? [] : Array(first[old.upperBound..<(old.upperBound + rightCount)])
                guard splitMatches(in: first, left: left, right: right) == [old] else { continue }
                let alternatives = acousticMatches(left: left, right: right)
                guard alternatives.count == 1, let new = alternatives.first,
                      kind == .split ? old.count != new.count : new.count == 1,
                      safeSplitContext(old, left: left, right: right, tokens: source, text: original),
                      safeSplitContext(new, left: left, right: right, tokens: evidence, text: corroboration) else { continue }
                let trimmed = trimmedSplit(old: old, new: new, source: first, evidence: heard)
                let before = Array(first[trimmed.old]), after = Array(heard[trimmed.new])
                guard !before.isEmpty, !after.isEmpty,
                      kind != .split || before.count != after.count,
                      canChange(first, range: trimmed.old, protected: protected),
                      after.allSatisfy({ isReplaceable($0) && !affirmations.contains($0) }),
                      !before.contains(where: isNumberWord), !after.contains(where: isNumberWord),
                      splitSoundsCompatible(before, after) else { continue }
                // Trimming unchanged words must not hide a repeated immediate
                // anchor behind a wider, superficially unique context.
                let leftWidth = trimmed.old.upperBound == first.count ? 2 : 1
                let rightWidth = trimmed.old.lowerBound == 0 ? 2 : 1
                guard (trimmed.old.lowerBound == 0 || trimmed.old.lowerBound >= leftWidth),
                      (trimmed.old.upperBound == first.count || first.count - trimmed.old.upperBound >= rightWidth) else { continue }
                let immediateLeft = trimmed.old.lowerBound == 0 ? [] : Array(first[(trimmed.old.lowerBound - leftWidth)..<trimmed.old.lowerBound])
                let immediateRight = trimmed.old.upperBound == first.count ? [] : Array(first[trimmed.old.upperBound..<(trimmed.old.upperBound + rightWidth)])
                guard splitMatches(in: first, left: immediateLeft, right: immediateRight) == [trimmed.old],
                      acousticMatches(left: immediateLeft, right: immediateRight) == [trimmed.new] else { continue }
                let heardLeft = Array(heard[(trimmed.new.lowerBound - immediateLeft.count)..<trimmed.new.lowerBound])
                let heardRight = Array(heard[trimmed.new.upperBound..<(trimmed.new.upperBound + immediateRight.count)])
                let leftChanges = immediateLeft.indices.filter { immediateLeft[$0] != heardLeft[$0] }
                let rightChanges = immediateRight.indices.filter { immediateRight[$0] != heardRight[$0] }
                guard leftChanges.count + rightChanges.count <= 1 else { continue }
                var flexionSide: AnchorSide?
                if !leftChanges.isEmpty || !rightChanges.isEmpty {
                    // Only the word touching the split can join the replacement.
                    guard leftChanges == [immediateLeft.count - 1] || rightChanges == [0] else { continue }
                    let oldAnchor = leftChanges.isEmpty ? trimmed.old.upperBound : trimmed.old.lowerBound - 1
                    let heardAnchor = leftChanges.isEmpty ? trimmed.new.upperBound : trimmed.new.lowerBound - 1
                    guard splitMatches(in: first, left: immediateLeft, right: immediateRight, allowingFlexion: true) == [trimmed.old],
                          canChange(first, range: oldAnchor..<(oldAnchor + 1), protected: protected),
                          isFlexionAnchor(String(original[source[oldAnchor].range]), String(corroboration[evidence[heardAnchor].range]))
                    else { continue }
                    flexionSide = leftChanges.isEmpty ? .right : .left
                }
                guard kind == .split || flexionSide != nil else { continue }
                changes.append(AnchoredChange(old: trimmed.old, new: trimmed.new, left: heardLeft, right: heardRight,
                                              flexionSide: flexionSide))
            }
        }
        return changes
    }

    private static func splitMatches(in words: [String], left: [String], right: [String],
                                     allowingFlexion: Bool = false) -> [Range<Int>] {
        func matchesAnchor(_ word: String, _ anchor: String) -> Bool {
            word == anchor || (allowingFlexion && isFlexionAnchor(word, anchor))
        }
        let edgeAnchor = left.isEmpty ? right : (right.isEmpty ? left : [])
        if !edgeAnchor.isEmpty {
            let occurrences = words.indices.filter { start in
                words[start...].starts(with: edgeAnchor, by: matchesAnchor)
            }
            guard occurrences.count == 1 else { return [] }
        }
        var matches: [Range<Int>] = []
        for start in words.indices {
            guard left.isEmpty ? start == 0 : start >= left.count && words[(start - left.count)..<start].elementsEqual(left, by: matchesAnchor) else { continue }
            for width in 1...min(3, words.count - start) {
                let end = start + width
                guard right.isEmpty ? end == words.count : end + right.count <= words.count && words[end..<(end + right.count)].elementsEqual(right, by: matchesAnchor) else { continue }
                matches.append(start..<end)
            }
        }
        return matches
    }

    private static func trimmedSplit(old: Range<Int>, new: Range<Int>, source: [String], evidence: [String]) -> (old: Range<Int>, new: Range<Int>) {
        let (a, b) = differingWords(Array(source[old]), Array(evidence[new]))
        return ((old.lowerBound + a.lowerBound)..<(old.lowerBound + a.upperBound),
                (new.lowerBound + b.lowerBound)..<(new.lowerBound + b.upperBound))
    }

    private static func wordRange(_ span: Range<Int>, tokens: [Token]) -> Range<String.Index> {
        tokens[span.lowerBound].range.lowerBound..<tokens[span.upperBound - 1].range.upperBound
    }

    private static func safeSplitContext(_ span: Range<Int>, left: [String], right: [String], tokens: [Token], text: String) -> Bool {
        let context = wordRange((span.lowerBound - left.count)..<(span.upperBound + right.count), tokens: tokens)
        let literalMarks = "/\\@_`#~"
        let adjacent = text[..<context.lowerBound].last.map(String.init) ?? ""
        let following = text[context.upperBound...].first.map(String.init) ?? ""
        guard !(adjacent + String(text[context]) + following).contains(where: literalMarks.contains),
              !intersectsLiteral(context, in: text), boundaryMarks(text[context]).isEmpty else { return false }
        let changed = text[wordRange(span, tokens: tokens)]
        return changed.allSatisfy(isSpokenEditCharacter)
    }

    private static func isSpokenEditCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == " " || character == "\t" || "-‐‑".contains(character)
    }

    private static func splitSoundsCompatible(_ before: [String], _ after: [String]) -> Bool {
        let first = Array(before.joined()), second = Array(after.joined())
        guard min(first.count, second.count) >= 5, abs(first.count - second.count) <= 1 else { return false }
        for prefix in ["не", "ни", "без"] where String(first).hasPrefix(prefix) != String(second).hasPrefix(prefix) { return false }
        // Word boundaries may move, with at most one spelling letter changed.
        // This does not license synonyms, grammatical cleanup or phrase deletion.
        if first.count == second.count { return zip(first, second).filter { $0 != $1 }.count <= 1 }
        let longer = first.count > second.count ? first : second
        let shorter = first.count > second.count ? second : first
        let prefix = zip(longer, shorter).prefix { $0 == $1 }.count
        return longer.dropFirst(prefix + 1).elementsEqual(shorter.dropFirst(prefix))
    }

    /// A short disagreement at an utterance edge can have no second anchor.
    /// The unchanged remainder must be at least three words, and the changed
    /// words must remain acoustically close and contain no protected meaning.
    static func hasBoundaryDisagreement(original: String, corroboration: String, vocabulary: String) -> Bool {
        boundaryChange(original: original, corroboration: corroboration, vocabulary: vocabulary) != nil
    }

    /// Only call with a fresh, unprompted decode of the same audio. A glossary
    /// or neighboring sentence is never evidence for an unanchored edge.
    static func revisedBoundaryText(original: String, candidate: String, corroboration: String, vocabulary: String,
                                    establishedPhrases: Set<String> = [], expandedCorroboration: String? = nil) -> String? {
        guard MeetingSpeechText.accepts(candidate),
              let change = boundaryChange(original: original, corroboration: corroboration, vocabulary: vocabulary) else { return nil }
        let retry = tokens(candidate), evidence = tokens(corroboration)
        let source = tokens(original)
        guard retry.count == source.count, evidence.count == source.count,
              retry.indices.allSatisfy({ retry[$0].key == source[$0].key || retry[$0].key == evidence[$0].key }) else { return nil }
        let expandedText = expandedCorroboration ?? ""
        let expandedTokens = tokens(expandedText)
        let expanded = expandedTokens.map(\.key)
        let heard = evidence.map(\.key)
        let twiceHeard = MeetingSpeechText.accepts(expandedText) && expanded.count >= heard.count && expanded.indices.filter { start in
            guard start + heard.count <= expanded.count, expanded[start..<(start + heard.count)].elementsEqual(heard) else { return false }
            let interval = expandedTokens[start].range.lowerBound..<expandedTokens[start + heard.count - 1].range.upperBound
            return !intersectsLiteral(interval, in: expandedText)
        }.count == 1
        var edits: [(Range<String.Index>, String)] = []
        for index in change.old where source[index].key != evidence[index].key {
            guard !intersectsLiteral(retry[index].range, in: candidate) else { continue }
            if retry[index].key == evidence[index].key {
                edits.append((source[index].range, String(candidate[retry[index].range])))
            } else if twiceHeard, repeatedBoundaryOnset(at: index, source: source, evidence: evidence,
                                                       establishedPhrases: establishedPhrases) {
                edits.append((source[index].range, String(corroboration[evidence[index].range])))
            }
        }
        guard !edits.isEmpty else { return nil }
        var revised = original
        for (range, replacement) in edits.reversed() { revised.replaceSubrange(range, with: replacement) }
        return revised
    }

    static func needsBoundaryOnsetVerification(original: String, corroboration: String, vocabulary: String,
                                               establishedPhrases: Set<String>) -> Bool {
        guard let change = boundaryChange(original: original, corroboration: corroboration, vocabulary: vocabulary) else { return false }
        let source = tokens(original), evidence = tokens(corroboration)
        return change.old.contains { repeatedBoundaryOnset(at: $0, source: source, evidence: evidence,
                                                           establishedPhrases: establishedPhrases) }
    }

    static func hasBoundaryOnsetShape(original: String, corroboration: String) -> Bool {
        let source = tokens(original), evidence = tokens(corroboration)
        guard source.count == evidence.count else { return false }
        return source.indices.contains { repeatedBoundaryOnset(at: $0, source: source, evidence: evidence, establishedPhrases: nil) }
    }

    private static func repeatedBoundaryOnset(at index: Int, source: [Token], evidence: [Token],
                                              establishedPhrases: Set<String>?) -> Bool {
        guard index > 0, index + 1 < source.count,
              source[index].key.count >= 5, evidence[index].key.count >= 4,
              let consonant = source[index].key.first, "бвгджзклмнпрстфхцчшщ".contains(consonant),
              source[index - 1].key == evidence[index - 1].key,
              source[index - 1].key.last(where: { !"ьъ".contains($0) }) == consonant,
              String(source[index].key.dropFirst()) == evidence[index].key,
              source[index + 1].key == evidence[index + 1].key else { return false }
        return establishedPhrases?.contains(evidence[index].key + " " + evidence[index + 1].key) ?? true
    }

    private static func boundaryChange(original: String, corroboration: String, vocabulary: String) -> (old: Range<Int>, new: Range<Int>)? {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else { return nil }
        let source = tokens(original), evidence = tokens(corroboration)
        let first = source.map(\.key), heard = evidence.map(\.key)
        let (old, new) = differingWords(first, heard)
        guard (1...3).contains(old.count), old.count == new.count,
              (old.lowerBound <= 2 && first.count - old.upperBound >= 3)
                || (first.count - old.upperBound <= 2 && old.lowerBound >= 3),
              first.filter(isRussian).count * 2 > first.count,
              heard.filter(isRussian).count * 2 > heard.count,
              canChange(first, range: old, protected: protectedWords(in: first, vocabulary: vocabulary)),
              heard[new].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) }),
              !first[old].contains(where: isNumberWord), !heard[new].contains(where: isNumberWord) else { return nil }
        let previousWords: [String] = Array(first[old])
        let proposedWords: [String] = Array(heard[new])
        let negativePrefixes: [String] = ["не", "ни", "без"]
        for pair in zip(previousWords, proposedWords) {
            let before: String = pair.0
            let after: String = pair.1
            for prefix in negativePrefixes {
                let prefixedBefore: String = prefix + before
                let prefixedAfter: String = prefix + after
                if before == prefixedAfter || after == prefixedBefore { return nil }
            }
        }
        guard soundsCompatible(previousWords, proposedWords) else { return nil }
        let oldRange = source[old.lowerBound].range.lowerBound..<source[old.upperBound - 1].range.upperBound
        let newRange = evidence[new.lowerBound].range.lowerBound..<evidence[new.upperBound - 1].range.upperBound
        guard !intersectsLiteral(oldRange, in: original), !intersectsLiteral(newRange, in: corroboration) else { return nil }
        return (old, new)
    }

    /// Omitting a subject, condition, negation or amount at an acoustic cut
    /// can reverse the meaning even when the following words agree.
    static func isSensitiveAtCut(_ word: String) -> Bool {
        meaningMarkers.contains(word) || ["если", "якобы", "возможно", "наверное", "вероятно",
            "невозможно", "запрещено", "разрешено", "можно"].contains(word)
            || word.contains(where: \.isNumber) || isNumberWord(word) || TranscriptTerms.isKnownEntityForm(word)
    }

    private static let numberWordStems = [
            "нол", "нул", "один", "одн", "два", "две", "двух", "двум", "три", "трех", "трем", "тремя",
            "четыр", "пят", "шест", "семь", "семи", "семью", "восем", "восьм", "девят", "десят",
            "одиннадц", "двенадц", "тринадц", "четырнадц", "пятнадц", "шестнадц", "семнадц", "восемнадц", "девятнадц",
            "двадц", "тридц", "сорок", "пятьдесят", "шестьдесят", "семьдесят", "восемьдесят", "девяност",
            "сто", "ста", "сот", "двести", "двухсот", "триста", "трехсот", "тысяч", "миллион", "миллиард", "триллион",
            "перв", "втор", "трет", "четверт", "седьм", "полтор", "полутор", "половин",
            "оба", "обе", "обои", "двое", "двоих", "двоим", "трое", "троих", "троим", "четверо", "четверых"]

    static func isNumberWord(_ word: String) -> Bool {
        // Prefix matching intentionally errs conservatively at audio cuts.
        numberWordStems.contains(where: word.hasPrefix)
    }

    /// Necessary condition for `revisedText(..., allowShortTurn: false)` to return
    /// a non-nil broad revision for *any* verifier output. Checks the bounded
    /// anchored disagreement branch (0..4 words between unique anchors) and the
    /// island-anchored phrase repair branch (1..6 common Russian words with
    /// compatible consonant contour), and the cross-script repair branch
    /// using only `original` and `corroboration`.
    static func hasRepairableDisagreement(original: String, corroboration: String, vocabulary: String,
                                          dictionaryCorroboration: String? = nil) -> Bool {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else { return false }
        let source = tokens(original), rawEvidence = tokens(corroboration)
        let first = source.map(\.key), rawHeard = rawEvidence.map(\.key)
        guard first.filter(isRussian).count * 2 > first.count,
              rawHeard.filter(isRussian).count * 2 > rawHeard.count else { return false }
        let protected = protectedWords(in: first, vocabulary: vocabulary)
        if first == rawHeard {
            return !crossScriptSites(original: original, corroboration: corroboration, source: source, evidence: rawEvidence,
                                     first: first, heard: rawHeard, protected: protected, vocabulary: vocabulary,
                                     includeInterior: false).isEmpty
        }
        let evidence = consensusEvidenceTokens(corroboration, firstSourceWord: first.first)
        let heard = evidence.map(\.key)
        if heard.filter(isRussian).count * 2 > heard.count {
            let vocabTerms = vocabularyTerms(in: vocabulary)
            let families = RecognitionVocabulary.abbreviationFamilies(for: vocabulary)
            let originalLiterals = TranscriptOrthography.literalRanges(in: original)
            let evidenceLiterals = TranscriptOrthography.literalRanges(in: corroboration)
            func intersects(_ range: Range<String.Index>, in text: String, literals: [NSRange]) -> Bool {
                guard !literals.isEmpty else { return false }
                let span = NSRange(range, in: text)
                return literals.contains { NSIntersectionRange($0, span).length > 0 }
            }

            func hasBoundedLocalDisagreement(in corrText: String, tokens corrTokens: [Token],
                                             keys corrKeys: [String], literals corrLiterals: [NSRange],
                                             requireRawCorroboration: Bool) -> Bool {
                guard first.count >= 3, corrKeys.count >= 2 else { return false }
                var positions: [String: [Int]] = [:]
                positions.reserveCapacity(corrKeys.count)
                for (i, w) in corrKeys.enumerated() { positions[w, default: []].append(i) }
                for leftIdx in 0..<(first.count - 1) {
                    let left = first[leftIdx]
                    guard let hLefts = positions[left] else { continue }
                    let maxRight = min(first.count - 1, leftIdx + 5)
                    for rightIdx in (leftIdx + 1)...maxRight {
                        let right = first[rightIdx]
                        guard let hRights = positions[right] else { continue }
                        var heardMatch: Range<Int>?
                        var heardMatchCount = 0
                        for hL in hLefts {
                            let start = hL + 1
                            let limit = min(corrKeys.count - 1, start + 4)
                            for hR in hRights where hR >= start && hR <= limit {
                                heardMatchCount += 1
                                if heardMatchCount > 1 { break }
                                heardMatch = start..<hR
                            }
                            if heardMatchCount > 1 { break }
                        }
                        guard heardMatchCount == 1, let new = heardMatch else { continue }
                        let old = (leftIdx + 1)..<rightIdx
                        guard !first[old].elementsEqual(corrKeys[new]),
                              anchors(in: first, left: left, right: right) == [old],
                              corrTokens[new.upperBound].rawIndex - corrTokens[new.lowerBound - 1].rawIndex == new.count + 1 else { continue }
                        let standardReplaceable = canChange(first, range: old, protected: protected)
                            && corrKeys[new].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) })
                        let vocabReplaceable: Bool
                        if !standardReplaceable, !old.isEmpty, !new.isEmpty, !vocabTerms.isEmpty {
                            let oldText = String(original[wordRange(old, tokens: source)])
                            let newText = String(corrText[wordRange(new, tokens: corrTokens)])
                            vocabReplaceable = canReplaceWithVocabularyTerm(
                                oldRange: old, oldText: oldText, newText: newText,
                                source: source, first: first, original: original,
                                protected: protected, families: families, terms: vocabTerms) != nil
                        } else {
                            vocabReplaceable = false
                        }
                        guard standardReplaceable || vocabReplaceable else { continue }
                        if requireRawCorroboration, !vocabReplaceable, !new.isEmpty,
                           !heard.indices.contains(where: { heard[$0...].starts(with: corrKeys[new]) }) {
                            continue
                        }
                        let sourceRange = source[leftIdx].range.upperBound..<source[rightIdx].range.lowerBound
                        let evidenceRange = corrTokens[new.lowerBound - 1].range.upperBound..<corrTokens[new.upperBound].range.lowerBound
                        let isSingleWordVocabEdit = old.count == 1 && new.count == 1 && !vocabTerms.isEmpty
                            && (vocabReplaceable || canReplaceWithVocabularyTerm(
                                oldRange: old,
                                oldText: String(original[wordRange(old, tokens: source)]),
                                newText: String(corrText[wordRange(new, tokens: corrTokens)]),
                                source: source, first: first, original: original,
                                protected: protected, families: families, terms: vocabTerms) != nil)
                        let preserveOuterBoundary = isSingleWordVocabEdit
                            && boundaryMarks(corrText[evidenceRange]).isEmpty
                            && boundaryMarks(original[wordRange(old, tokens: source)]).isEmpty
                        guard !intersects(sourceRange, in: original, literals: originalLiterals),
                              !intersects(evidenceRange, in: corrText, literals: corrLiterals),
                              boundaryMarks(original[sourceRange]) == boundaryMarks(corrText[evidenceRange])
                                  || preserveOuterBoundary else { continue }
                        return true
                    }
                }
                if !vocabTerms.isEmpty, first.count >= 3, corrKeys.count >= 3 {
                    for leading in [true, false] {
                        for oldWidth in 1...min(2, first.count - 2) {
                            let expectedOld = leading ? 0..<oldWidth : (first.count - oldWidth)..<first.count
                            let anchor = leading
                                ? [first[oldWidth], first[oldWidth + 1]]
                                : [first[first.count - oldWidth - 2], first[first.count - oldWidth - 1]]
                            guard uniqueEdgeSpan(in: first, anchor: anchor, leading: leading, maximumWidth: 2) == expectedOld,
                                  let new = uniqueEdgeSpan(in: corrKeys, anchor: anchor, leading: leading, maximumWidth: 2),
                                  !first[expectedOld].elementsEqual(corrKeys[new]) else { continue }
                            let oldText = String(original[wordRange(expectedOld, tokens: source)])
                            let newText = String(corrText[wordRange(new, tokens: corrTokens)])
                            guard canReplaceWithVocabularyTerm(
                                oldRange: expectedOld, oldText: oldText, newText: newText,
                                source: source, first: first, original: original,
                                protected: protected, families: families, terms: vocabTerms) != nil else { continue }
                            let ctxOld = edgeContextRange(expectedOld, tokens: source, leading: leading)
                            let ctxNew = edgeContextRange(new, tokens: corrTokens, leading: leading)
                            guard !intersects(ctxOld, in: original, literals: originalLiterals),
                                  !intersects(ctxNew, in: corrText, literals: corrLiterals),
                                  boundaryMarks(original[ctxOld]) == boundaryMarks(corrText[ctxNew]) else { continue }
                            return true
                        }
                    }
                }
                return false
            }

            func hasEdgeOOVDisagreement(in corrText: String, tokens corrTokens: [Token],
                                          keys corrKeys: [String], literals corrLiterals: [NSRange],
                                          requireRawCorroboration: Bool) -> Bool {
                guard first.count >= 3, corrKeys.count >= 3 else { return false }
                let protectedEvidence = corrKeys == heard
                    ? protectedWords(in: heard, vocabulary: vocabulary)
                    : protectedWords(in: corrKeys, vocabulary: vocabulary)
                for leading in [true, false] {
                    for oldWidth in 1...min(2, first.count - 2) {
                        let expectedOld = leading ? 0..<oldWidth : (first.count - oldWidth)..<first.count
                        let anchor = leading ? first[oldWidth] : first[first.count - oldWidth - 1]
                        guard first.filter({ $0 == anchor }).count == 1,
                              corrKeys.filter({ $0 == anchor }).count == 1,
                              let corrAnchorIdx = corrKeys.firstIndex(of: anchor) else { continue }
                        let new = leading ? 0..<corrAnchorIdx : (corrAnchorIdx + 1)..<corrKeys.count
                        guard (1...2).contains(new.count),
                              !first[expectedOld].elementsEqual(corrKeys[new]),
                              (leading
                                ? corrTokens[corrAnchorIdx].rawIndex - corrTokens[new.lowerBound].rawIndex == new.count
                                : corrTokens[new.upperBound - 1].rawIndex - corrTokens[corrAnchorIdx].rawIndex == new.count),
                              canChange(first, range: expectedOld, protected: protected),
                              !first[expectedOld].contains(where: { isNumberWord($0) || $0.contains(where: \.isNumber) || isSensitiveAtCut($0) }),
                              expectedOld.contains(where: { idx in
                                  let surface = String(original[source[idx].range])
                                  return isRussian(first[idx])
                                      && surface != surface.uppercased()
                                      && !RussianLexicon.isKnownRussianWord(surface)
                                      && !RussianLexicon.isKnownRussianWord(first[idx])
                              }),
                              !protectedEvidence.contains(where: { $0.overlaps(new) }),
                              corrKeys[new].allSatisfy({
                                  isReplaceable($0) && !affirmations.contains($0)
                                      && !meaningMarkers.contains($0) && !isNumberWord($0) && !$0.contains(where: \.isNumber)
                              }) else { continue }
                        let joinedNewHyphen = corrKeys[new].joined(separator: "-")
                        let joinedNew = corrKeys[new].joined()
                        let isValidReplacement = RussianGeoLexicon.canonicalForm(for: joinedNewHyphen) != nil
                            || (new.count == 1 && RussianGeoLexicon.canonicalForm(for: joinedNew) != nil)
                            || corrKeys[new].allSatisfy(RussianLexicon.isCommonOrGeoWord)
                            || (new.count == 2 && TranscriptTerms.isCommonRussianWord(joinedNewHyphen))
                        guard isValidReplacement,
                              RussianLexicon.isAcousticallyCloseRussianSpelling(first[expectedOld].joined(), to: joinedNew) else { continue }
                        if requireRawCorroboration,
                           !heard.indices.contains(where: { heard[$0...].starts(with: corrKeys[new]) }) {
                            continue
                        }
                        let oldWordSpan = wordRange(expectedOld, tokens: source)
                        let oldText = String(original[oldWordSpan])
                        guard isSafeOOVReplacementTarget(oldText, oldKey: first[expectedOld].joined(), vocabulary: vocabulary) else { continue }
                        let ctxOld = leading
                            ? source[0].range.lowerBound..<source[expectedOld.upperBound].range.upperBound
                            : source[expectedOld.lowerBound - 1].range.lowerBound..<source[expectedOld.upperBound - 1].range.upperBound
                        let ctxNew = leading
                            ? corrTokens[0].range.lowerBound..<corrTokens[new.upperBound].range.upperBound
                            : corrTokens[new.lowerBound - 1].range.lowerBound..<corrTokens[new.upperBound - 1].range.upperBound
                        guard !intersects(ctxOld, in: original, literals: originalLiterals),
                              !intersects(ctxNew, in: corrText, literals: corrLiterals),
                              boundaryMarks(original[ctxOld]) == boundaryMarks(corrText[ctxNew]) else { continue }
                        return true
                    }
                }
                return false
            }

            // Branch 1: bounded local edit (0..4 words) between unique anchors
            // (covers both `comparison == heard` and `comparison == checked`).
            let alignedHeard = alignmentKeys(in: corroboration, tokens: evidence, written: Set(first.filter(isLongLatinWord)))
            if hasBoundedLocalDisagreement(in: corroboration, tokens: evidence, keys: alignedHeard,
                                           literals: evidenceLiterals, requireRawCorroboration: false)
                || hasEdgeOOVDisagreement(in: corroboration, tokens: evidence, keys: alignedHeard,
                                          literals: evidenceLiterals, requireRawCorroboration: false) {
                return true
            }
            if let dictCorr = dictionaryCorroboration, dictCorr != corroboration, MeetingSpeechText.accepts(dictCorr) {
                let dictEvidence = consensusEvidenceTokens(dictCorr, firstSourceWord: first.first)
                let dictHeard = dictEvidence.map(\.key)
                if dictHeard != first, dictHeard.filter(isRussian).count * 2 > dictHeard.count {
                    let dictLiterals = TranscriptOrthography.literalRanges(in: dictCorr)
                    if hasBoundedLocalDisagreement(in: dictCorr, tokens: dictEvidence, keys: dictHeard,
                                                   literals: dictLiterals, requireRawCorroboration: true)
                        || hasEdgeOOVDisagreement(in: dictCorr, tokens: dictEvidence, keys: dictHeard,
                                                  literals: dictLiterals, requireRawCorroboration: true) {
                        return true
                    }
                }
            }
            if hasBridgedAcronymDisagreement(original: original, corroboration: corroboration, source: source,
                                             evidence: evidence, first: first, heard: heard, protected: protected,
                                             originalLiterals: originalLiterals, evidenceLiterals: evidenceLiterals) {
                return true
            }

            // Branch 2: island-anchored phrase repair (1..6 words between unique islands).
            if first.count >= 6, heard.count >= 6 {
                let diff = heard.difference(from: first)
                let removed = Set(diff.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
                let inserted = Set(diff.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })
                let paired = Array(zip(first.indices.filter { !removed.contains($0) },
                                       heard.indices.filter { !inserted.contains($0) }))
                if paired.count >= 2 {
                    for (left, right) in zip(paired, paired.dropFirst()) {
                        let old = (left.0 + 1)..<right.0
                        let new = (left.1 + 1)..<right.1
                        guard (1...6).contains(old.count), (1...6).contains(new.count),
                              canChange(first, range: old, protected: protected),
                              !first[old].contains(where: isNumberWord),
                              heard[new].allSatisfy({
                                  isReplaceable($0) && !affirmations.contains($0) && !isNumberWord($0)
                              }),
                              allKnownRussianOrHyphenatedGeo(in: corroboration, tokens: evidence, keys: heard, span: new),
                              evidence[right.1].rawIndex - evidence[left.1].rawIndex == right.1 - left.1,
                              islandSoundsCompatible(Array(first[old]), Array(heard[new])) else { continue }
                        let leftWord = first[left.0], rightWord = first[right.0]
                        func islandAnchors(in words: [String]) -> [Range<Int>] {
                            words.indices.filter { words[$0] == leftWord }.flatMap { index in
                                let start = index + 1
                                return words.indices.dropFirst(start).prefix(7).compactMap { end in
                                    words[end] == rightWord ? start..<end : nil
                                }
                            }
                        }
                        guard islandAnchors(in: first) == [old],
                              islandAnchors(in: heard) == [new] else { continue }
                        let sourceRange = source[left.0].range.upperBound..<source[right.0].range.lowerBound
                        let evidenceRange = evidence[left.1].range.upperBound..<evidence[right.1].range.lowerBound
                        guard !intersects(sourceRange, in: original, literals: originalLiterals),
                              !intersects(evidenceRange, in: corroboration, literals: evidenceLiterals),
                              boundaryMarks(original[sourceRange]) == boundaryMarks(corroboration[evidenceRange]) else { continue }
                        return true
                    }
                }
            }
        }
        return !anchoredChanges(original: original, corroboration: corroboration, vocabulary: vocabulary,
                                kind: .wordWithFlexion).isEmpty
            || !crossScriptSites(original: original, corroboration: corroboration, source: source, evidence: rawEvidence,
                                 first: first, heard: rawHeard, protected: protected, vocabulary: vocabulary,
                                 includeInterior: true).isEmpty
    }

    private static func revisionEvidence(original: String, corroboration: String, expandedAudio: Bool)
        -> (source: [Token], first: [String], rawEvidence: [Token], rawHeard: [String])? {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else { return nil }
        let source = tokens(original), rawEvidence = tokens(corroboration)
        let first = source.map(\.key), rawHeard = rawEvidence.map(\.key)
        guard [first, rawHeard].allSatisfy({ $0.filter(isRussian).count * 2 > $0.count }) else { return nil }
        guard !expandedAudio || first.count == rawHeard.count else { return nil }
        return (source, first, rawEvidence, rawHeard)
    }

    static func canReviseExpandedShortTurn(original: String, corroboration: String, vocabulary: String) -> Bool {
        guard let (source, first, evidence, heard) = revisionEvidence(original: original, corroboration: corroboration,
            expandedAudio: true) else { return false }
        if first != heard { return true }
        // Equal readings can still establish a curated technology spelling.
        return !crossScriptSites(original: original, corroboration: corroboration, source: source, evidence: evidence,
            first: first, heard: heard, protected: protectedWords(in: first, vocabulary: vocabulary), vocabulary: vocabulary,
            includeInterior: false, curatedOriginal: technologyReadings(in: original)).isEmpty
    }

    static func revisedText(original: String, candidate: String, corroboration: String,
                            vocabulary: String, allowShortTurn: Bool = false, expandedAudio: Bool = false,
                            dictionaryCorroboration: String? = nil, isShortCrop: Bool = false) -> String? {
        guard MeetingSpeechText.accepts(candidate),
              let (source, first, rawEvidence, rawHeard) = revisionEvidence(original: original,
                  corroboration: corroboration, expandedAudio: expandedAudio) else { return nil }
        let retry = tokens(candidate), checked = retry.map(\.key)
        let checkedRussian = checked.filter(isRussian).count
        let checkedIsMostlyRussian = checkedRussian * 2 > checked.count
        guard checkedIsMostlyRussian || (checkedRussian >= 3 && checkedRussian * 2 == checked.count) else { return nil }
        guard !expandedAudio || first.count == checked.count else { return nil }

        let protected = protectedWords(in: first, vocabulary: vocabulary)
        if !checkedIsMostlyRussian || first == rawHeard {
            if let crossScript = revisedCrossScriptLatinSpan(original: original, candidate: candidate, corroboration: corroboration,
                source: source, retry: retry, evidence: rawEvidence, first: first, checked: checked, heard: rawHeard,
                protected: protected, vocabulary: vocabulary) {
                return crossScript
            }
            if checkedIsMostlyRussian && !expandedAudio {
                return lexiconCorroboratedRevision(original: original, candidate: candidate,
                                                   corroboration: corroboration, vocabulary: vocabulary)
            }
            return nil
        }
        let evidence = expandedAudio ? rawEvidence : consensusEvidenceTokens(corroboration, firstSourceWord: first.first)
        let heard = evidence.map(\.key)
        if heard.filter(isRussian).count * 2 > heard.count {
            let vocabTerms = vocabularyTerms(in: vocabulary)
            let families = RecognitionVocabulary.abbreviationFamilies(for: vocabulary)
            func boundedLocalRevision(in corrText: String, tokens corrTokens: [Token],
                                      keys corrKeys: [String], checked: [String], requireRawCorroboration: Bool) -> String? {
                // Either output can propose the local edit. Both must agree at the
                // same anchors, even if one differs elsewhere on a glossary spelling.
                for comparison in [corrKeys, checked] where comparison != first {
                    let (old, proposal) = differingWords(first, comparison)
                    guard old.lowerBound > 0, old.upperBound < first.count, old.count <= 4, proposal.count <= 4 else { continue }
                    let left = first[old.lowerBound - 1], right = first[old.upperBound]
                    let independent = anchors(in: corrKeys, left: left, right: right)
                    let confirmed = anchors(in: checked, left: left, right: right)
                    guard anchors(in: first, left: left, right: right) == [old],
                          independent.count == 1, let new = independent.first,
                          confirmed.count == 1, let position = confirmed.first,
                          checked[position].elementsEqual(corrKeys[new]),
                          corrTokens[new.upperBound].rawIndex - corrTokens[new.lowerBound - 1].rawIndex == new.count + 1 else { continue }
                    let standardReplaceable = canChange(first, range: old, protected: protected)
                        && corrKeys[new].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) })
                    let vocabReplaceable: Bool
                    if !old.isEmpty, !new.isEmpty, !vocabTerms.isEmpty {
                        let oldText = String(original[wordRange(old, tokens: source)])
                        let evidenceText = String(corrText[wordRange(new, tokens: corrTokens)])
                        let candidateText = String(candidate[wordRange(position, tokens: retry)])
                        if !requireRawCorroboration,
                           dictionaryCorroboration != nil, dictionaryCorroboration != corroboration,
                           evidenceText != candidateText,
                           matchedVocabularyTerm(for: candidateText, terms: vocabTerms) != nil {
                            continue
                        }
                        if !standardReplaceable {
                            vocabReplaceable = evidenceText == candidateText
                                && canReplaceWithVocabularyTerm(
                                    oldRange: old, oldText: oldText, newText: evidenceText,
                                    source: source, first: first, original: original,
                                    protected: protected, families: families, terms: vocabTerms) != nil
                        } else {
                            vocabReplaceable = false
                        }
                    } else {
                        vocabReplaceable = false
                    }
                    guard standardReplaceable || vocabReplaceable else { continue }
                    if requireRawCorroboration, !vocabReplaceable, !new.isEmpty,
                       !heard.indices.contains(where: { heard[$0...].starts(with: corrKeys[new]) }) {
                        continue
                    }
                    let sourceRange = source[old.lowerBound - 1].range.upperBound..<source[old.upperBound].range.lowerBound
                    let evidenceRange = corrTokens[new.lowerBound - 1].range.upperBound..<corrTokens[new.upperBound].range.lowerBound
                    let candidateRange = retry[position.lowerBound - 1].range.upperBound..<retry[position.upperBound].range.lowerBound
                    guard !intersectsLiteral(sourceRange, in: original),
                          !intersectsLiteral(candidateRange, in: candidate),
                          !intersectsLiteral(evidenceRange, in: corrText) else { continue }
                    // Include the word separators, so a split can remove a stale hyphen.
                    // Avoid moving a sentence or opening quote across an anchor.
                    let boundariesMatch = boundaryMarks(original[sourceRange]) == boundaryMarks(corrText[evidenceRange])
                    let oldWordSpan: Range<String.Index>?
                    let preserveOuterBoundary: Bool
                    if old.count == 1 && new.count == 1 && !vocabTerms.isEmpty {
                        let span = wordRange(old, tokens: source)
                        let isVocabEdit: Bool
                        if vocabReplaceable {
                            isVocabEdit = true
                        } else {
                            let evidenceText = String(corrText[wordRange(new, tokens: corrTokens)])
                            let candidateText = String(candidate[wordRange(position, tokens: retry)])
                            isVocabEdit = evidenceText == candidateText
                                && canReplaceWithVocabularyTerm(
                                    oldRange: old,
                                    oldText: String(original[span]),
                                    newText: evidenceText,
                                    source: source, first: first, original: original,
                                    protected: protected, families: families, terms: vocabTerms) != nil
                        }
                        if isVocabEdit,
                           boundaryMarks(corrText[evidenceRange]).isEmpty,
                           boundaryMarks(original[span]).isEmpty,
                           (boundaryMarks(original[sourceRange]) == boundaryMarks(candidate[candidateRange])
                               || boundaryMarks(candidate[candidateRange]).isEmpty) {
                            oldWordSpan = span
                            preserveOuterBoundary = true
                        } else {
                            oldWordSpan = nil
                            preserveOuterBoundary = false
                        }
                    } else {
                        oldWordSpan = nil
                        preserveOuterBoundary = false
                    }
                    guard boundariesMatch || preserveOuterBoundary else { continue }
                    if isShortCrop, !vocabReplaceable,
                       !isSafeStandardRussianReplacement(
                           original: original, source: source, first: first, old: old, sourceRange: sourceRange,
                           corrText: corrText, corrTokens: corrTokens, corrKeys: corrKeys, new: new, evidenceRange: evidenceRange,
                           candidate: candidate, candidateTokens: retry, candidateSpan: position,
                           vocabTerms: vocabTerms
                       ) {
                        continue
                    }
                    if !boundariesMatch, let oldWordSpan {
                        let wordEvidenceRange = wordRange(new, tokens: corrTokens)
                        let replacement = spanPreservingYo(
                            from: original, source: source, old: old, first: first,
                            into: corrText, evidenceTokens: corrTokens, new: new, evidenceKeys: corrKeys,
                            evidenceRange: wordEvidenceRange,
                            candidate: candidate, candidateTokens: retry, candidateSpan: position, candidateKeys: checked)
                        return String(original[..<oldWordSpan.lowerBound]) + replacement + original[oldWordSpan.upperBound...]
                    }
                    let useCandidateSpan = !corrText.contains(where: { ",.!?;:«»“”\"()".contains($0) })
                        && candidate[candidateRange].contains(",")
                        && boundaryMarks(original[sourceRange]) == boundaryMarks(candidate[candidateRange])
                    let replacement: String
                    if useCandidateSpan {
                        replacement = spanPreservingYo(
                            from: original, source: source, old: old, first: first,
                            into: candidate, evidenceTokens: retry, new: position, evidenceKeys: checked,
                            evidenceRange: candidateRange,
                            candidate: candidate, candidateTokens: retry, candidateSpan: position, candidateKeys: checked)
                    } else {
                        replacement = spanPreservingYo(
                            from: original, source: source, old: old, first: first,
                            into: corrText, evidenceTokens: corrTokens, new: new, evidenceKeys: corrKeys,
                            evidenceRange: evidenceRange,
                            candidate: candidate, candidateTokens: retry, candidateSpan: position, candidateKeys: checked)
                    }
                    return String(original[..<sourceRange.lowerBound]) + replacement + original[sourceRange.upperBound...]
                }
                if !vocabTerms.isEmpty, first.count >= 3, corrKeys.count >= 3, checked.count >= 3 {
                    for leading in [true, false] {
                        for oldWidth in 1...min(2, first.count - 2) {
                            let expectedOld = leading ? 0..<oldWidth : (first.count - oldWidth)..<first.count
                            let anchor = leading
                                ? [first[oldWidth], first[oldWidth + 1]]
                                : [first[first.count - oldWidth - 2], first[first.count - oldWidth - 1]]
                            guard uniqueEdgeSpan(in: first, anchor: anchor, leading: leading, maximumWidth: 2) == expectedOld,
                                  let new = uniqueEdgeSpan(in: corrKeys, anchor: anchor, leading: leading, maximumWidth: 2),
                                  let position = uniqueEdgeSpan(in: checked, anchor: anchor, leading: leading, maximumWidth: 2),
                                  !first[expectedOld].elementsEqual(corrKeys[new]),
                                  checked[position].elementsEqual(corrKeys[new]) else { continue }
                            let oldWordRange = wordRange(expectedOld, tokens: source)
                            let oldText = String(original[oldWordRange])
                            let evidenceText = String(corrText[wordRange(new, tokens: corrTokens)])
                            let candidateText = String(candidate[wordRange(position, tokens: retry)])
                            if !requireRawCorroboration,
                               dictionaryCorroboration != nil, dictionaryCorroboration != corroboration,
                               evidenceText != candidateText,
                               matchedVocabularyTerm(for: candidateText, terms: vocabTerms) != nil {
                                continue
                            }
                            guard evidenceText == candidateText,
                                  canReplaceWithVocabularyTerm(
                                    oldRange: expectedOld, oldText: oldText, newText: evidenceText,
                                    source: source, first: first, original: original,
                                    protected: protected, families: families, terms: vocabTerms) != nil else { continue }
                            let ctxOld = edgeContextRange(expectedOld, tokens: source, leading: leading)
                            let ctxNew = edgeContextRange(new, tokens: corrTokens, leading: leading)
                            let ctxCand = edgeContextRange(position, tokens: retry, leading: leading)
                            guard !intersectsLiteral(ctxOld, in: original),
                                  !intersectsLiteral(ctxNew, in: corrText),
                                  !intersectsLiteral(ctxCand, in: candidate),
                                  boundaryMarks(original[ctxOld]) == boundaryMarks(corrText[ctxNew]) else { continue }
                            return String(original[..<oldWordRange.lowerBound]) + evidenceText + original[oldWordRange.upperBound...]
                        }
                    }
                }
                if first.count >= 3, corrKeys.count >= 3, checked.count >= 3 {
                    let protectedEvidence = corrKeys == heard
                        ? protectedWords(in: heard, vocabulary: vocabulary)
                        : protectedWords(in: corrKeys, vocabulary: vocabulary)
                    for leading in [true, false] {
                        for oldWidth in 1...min(2, first.count - 2) {
                            let expectedOld = leading ? 0..<oldWidth : (first.count - oldWidth)..<first.count
                            let anchor = leading ? first[oldWidth] : first[first.count - oldWidth - 1]
                            guard first.filter({ $0 == anchor }).count == 1,
                                  corrKeys.filter({ $0 == anchor }).count == 1,
                                  checked.filter({ $0 == anchor }).count == 1,
                                  let corrAnchorIdx = corrKeys.firstIndex(of: anchor),
                                  let checkedAnchorIdx = checked.firstIndex(of: anchor) else { continue }
                            let new = leading ? 0..<corrAnchorIdx : (corrAnchorIdx + 1)..<corrKeys.count
                            let position = leading ? 0..<checkedAnchorIdx : (checkedAnchorIdx + 1)..<checked.count
                            guard (1...2).contains(new.count),
                                  (1...2).contains(position.count),
                                  !first[expectedOld].elementsEqual(corrKeys[new]),
                                  checked[position].elementsEqual(corrKeys[new]),
                                  (leading
                                    ? corrTokens[corrAnchorIdx].rawIndex - corrTokens[new.lowerBound].rawIndex == new.count
                                    : corrTokens[new.upperBound - 1].rawIndex - corrTokens[corrAnchorIdx].rawIndex == new.count),
                                  canChange(first, range: expectedOld, protected: protected),
                                  !first[expectedOld].contains(where: { isNumberWord($0) || $0.contains(where: \.isNumber) || isSensitiveAtCut($0) }),
                                  expectedOld.contains(where: { idx in
                                      let surface = String(original[source[idx].range])
                                      return isRussian(first[idx])
                                          && surface != surface.uppercased()
                                          && !RussianLexicon.isKnownRussianWord(surface)
                                          && !RussianLexicon.isKnownRussianWord(first[idx])
                                  }),
                                  !protectedEvidence.contains(where: { $0.overlaps(new) }),
                                  corrKeys[new].allSatisfy({
                                      isReplaceable($0) && !affirmations.contains($0)
                                          && !meaningMarkers.contains($0) && !isNumberWord($0) && !$0.contains(where: \.isNumber)
                                  }) else { continue }
                            let joinedNewHyphen = corrKeys[new].joined(separator: "-")
                            let joinedNew = corrKeys[new].joined()
                            let geoCanonical = RussianGeoLexicon.canonicalForm(for: joinedNewHyphen)
                                ?? (new.count == 1 ? RussianGeoLexicon.canonicalForm(for: joinedNew) : nil)
                            let isValidReplacement = geoCanonical != nil
                                || corrKeys[new].allSatisfy(RussianLexicon.isCommonOrGeoWord)
                                || (new.count == 2 && TranscriptTerms.isCommonRussianWord(joinedNewHyphen))
                            guard isValidReplacement,
                                  RussianLexicon.isAcousticallyCloseRussianSpelling(first[expectedOld].joined(), to: joinedNew) else { continue }
                            if requireRawCorroboration,
                               !heard.indices.contains(where: { heard[$0...].starts(with: corrKeys[new]) }) {
                                continue
                            }
                            let oldWordRange = wordRange(expectedOld, tokens: source)
                            let oldText = String(original[oldWordRange])
                            guard isSafeOOVReplacementTarget(oldText, oldKey: first[expectedOld].joined(), vocabulary: vocabulary) else { continue }
                            let evidenceText = String(corrText[wordRange(new, tokens: corrTokens)])
                            let candidateText = String(candidate[wordRange(position, tokens: retry)])
                            let ctxOld = leading
                                ? source[0].range.lowerBound..<source[expectedOld.upperBound].range.upperBound
                                : source[expectedOld.lowerBound - 1].range.lowerBound..<source[expectedOld.upperBound - 1].range.upperBound
                            let ctxNew = leading
                                ? corrTokens[0].range.lowerBound..<corrTokens[new.upperBound].range.upperBound
                                : corrTokens[new.lowerBound - 1].range.lowerBound..<corrTokens[new.upperBound - 1].range.upperBound
                            let ctxCand = leading
                                ? retry[0].range.lowerBound..<retry[position.upperBound].range.upperBound
                                : retry[position.lowerBound - 1].range.lowerBound..<retry[position.upperBound - 1].range.upperBound
                            guard !intersectsLiteral(ctxOld, in: original),
                                  !intersectsLiteral(ctxNew, in: corrText),
                                  !intersectsLiteral(ctxCand, in: candidate),
                                  boundaryMarks(original[ctxOld]) == boundaryMarks(corrText[ctxNew]),
                                  boundaryMarks(original[ctxOld]) == boundaryMarks(candidate[ctxCand]) else { continue }
                            let replacement: String
                            if let geoCanonical {
                                replacement = geoCanonical
                            } else {
                                let preferredSurface = candidateText.lowercased() == evidenceText.lowercased()
                                    && preservesYo(from: oldText, in: candidateText)
                                    ? candidateText : evidenceText
                                guard preservesYo(from: oldText, in: preferredSurface) else { continue }
                                replacement = matchCase(preferredSurface, like: oldText)
                            }
                            return String(original[..<oldWordRange.lowerBound]) + replacement + original[oldWordRange.upperBound...]
                        }
                    }
                }
                return nil
            }

            let written = Set(first.filter(isLongLatinWord))
            let alignedHeard = alignmentKeys(in: corroboration, tokens: evidence, written: written)
            let alignedRetry = alignmentKeys(in: candidate, tokens: retry, written: written)
            if let revised = boundedLocalRevision(in: corroboration, tokens: evidence, keys: alignedHeard,
                                                    checked: alignedRetry, requireRawCorroboration: false) {
                return revised
            }
            if !expandedAudio, let revised = revisedAnchoredText(original: original, candidate: candidate,
                    corroboration: corroboration, vocabulary: vocabulary, kind: .wordWithFlexion) {
                return revised
            }
            if !expandedAudio, let dictCorr = dictionaryCorroboration, dictCorr != corroboration, MeetingSpeechText.accepts(dictCorr) {
                let dictEvidence = consensusEvidenceTokens(dictCorr, firstSourceWord: first.first)
                let dictHeard = dictEvidence.map(\.key)
                if dictHeard != first, dictHeard.filter(isRussian).count * 2 > dictHeard.count,
                   let revised = boundedLocalRevision(in: dictCorr, tokens: dictEvidence, keys: dictHeard,
                                                        checked: checked, requireRawCorroboration: true) {
                    return revised
                }
            }
            if !expandedAudio,
               let bridged = revisedBridgedAcronymSpan(original: original, candidate: candidate, corroboration: corroboration,
                                                       source: source, retry: retry, evidence: evidence,
                                                       first: first, checked: checked, heard: heard, protected: protected) {
                return bridged
            }

            // Island-anchored phrase repair: align via matching agreement islands
            // and allow up to 6-word coherent phrase repairs when Qwen + GigaAM
            // independently agree verbatim between unique islands and consonant
            // contour stays compatible with the primary acoustic signal.
            if !expandedAudio,
               let islandRevised = islandAnchoredPhraseRepair(original: original, candidate: candidate,
                    corroboration: corroboration, source: source, retry: retry, evidence: evidence,
                    first: first, checked: checked, heard: heard, protected: protected) {
                return islandRevised
            }
        }

        // Cross-script English IT term repair: when Parakeet produces a
        // non-dictionary Cyrillic garble beside unique Russian anchors,
        // Qwen hears a clean Latin IT term/phrase, and GigaAM independently
        // hears its Cyrillic phonetic match.
        if let crossScript = revisedCrossScriptLatinSpan(original: original, candidate: candidate,
                corroboration: corroboration, source: source, retry: retry, evidence: rawEvidence,
                first: first, checked: checked, heard: rawHeard, protected: protected, vocabulary: vocabulary) {
            return crossScript
        }

        if !expandedAudio,
           let lexiconRevised = lexiconCorroboratedRevision(original: original, candidate: candidate,
                corroboration: corroboration, vocabulary: vocabulary) {
            return lexiconRevised
        }

        // Without both anchors, only a complete, independently agreed short
        // Russian turn can replace the original. The caller owns audio bounds.
        let (old, new) = differingWords(first, rawHeard)
        guard allowShortTurn, !original.contains(where: { "\"'«»“”‘’`/\\@".contains($0) }),
              first.filter(affirmations.contains) == rawHeard.filter(affirmations.contains),
              (2...6).contains(first.count), (2...6).contains(rawHeard.count),
              first.allSatisfy(isReplaceable), rawHeard.allSatisfy(isReplaceable),
              canChange(first, range: old, protected: protected),
              soundsCompatible(first, rawHeard), agreesWithShortTurn(retry, keys: checked, candidate: candidate, heard: rawHeard) else { return nil }
        // Retain the exact spelling and place of every original glossary
        // occurrence, including words repeated elsewhere in the short turn.
        for range in protected {
            let shift = range.upperBound <= old.lowerBound ? 0 : new.count - old.count
            let originalRange = source[range.lowerBound].range.lowerBound..<source[range.upperBound - 1].range.upperBound
            let heardRange = rawEvidence[range.lowerBound + shift].range.lowerBound..<rawEvidence[range.upperBound - 1 + shift].range.upperBound
            guard original[originalRange] == corroboration[heardRange] else { return nil }
        }
        let punctuation = CharacterSet(charactersIn: ".!?…")
        let originalTrimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let evidenceTrimmed = corroboration.trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = originalTrimmed.unicodeScalars.reversed().prefix { punctuation.contains($0) }.reversed()
        let trailingCount = evidenceTrimmed.unicodeScalars.reversed().prefix { punctuation.contains($0) }.count
        let text = String(evidenceTrimmed.unicodeScalars.dropLast(trailingCount))
        return text + String(String.UnicodeScalarView(ending))
    }

    private struct Token {
        var key: String
        var range: Range<String.Index>
        var rawIndex: Int = 0
    }

    private static func tokens(_ text: String) -> [Token] {
        var idx = 0
        return wordPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range, in: text) else { return nil }
            defer { idx += 1 }
            return Token(key: text[range].lowercased().replacingOccurrences(of: "ё", with: "е"), range: range, rawIndex: idx)
        }
    }

    private static func consensusEvidenceTokens(_ text: String, firstSourceWord: String?) -> [Token] {
        let all = tokens(text)
        guard !all.isEmpty else { return all }
        let hyphenFillers = hyphenatedVocalizedFiller.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
        let standaloneFillers: Set<String> = ["ээ", "эээ", "эм", "мм", "ммм", "аа", "ааа"]
        return all.filter { token in
            if standaloneFillers.contains(token.key) { return false }
            if !hyphenFillers.isEmpty {
                let ns = NSRange(token.range, in: text)
                if hyphenFillers.contains(where: { NSIntersectionRange($0, ns).length > 0 }) { return false }
            }
            if token.rawIndex == 0, token.key == "а", firstSourceWord != "а" { return false }
            return true
        }
    }

    private static func compatibleSkippedAnchor(sourceToken: String, sourceKey: String,
                                                heardToken: String, heardKey: String) -> Bool {
        if sourceKey == heardKey { return true }
        guard !isRussian(sourceKey) else { return false }
        if !isRussian(heardKey) {
            guard min(sourceKey.count, heardKey.count) >= 2,
                  sourceKey.first == heardKey.first else { return false }
            let limit = min(sourceKey.count, heardKey.count) >= 4 ? 2 : 1
            return SpokenVocabulary.distance(sourceKey, heardKey) <= limit
        }
        return SpokenVocabulary.crossScriptPhoneticMatch(latin: sourceToken, cyrillic: heardToken)
    }

    private static func isStandaloneAcronymAnchor(_ token: Token, in text: String) -> Bool {
        let attached = "'’‐‑-"
        if let before = text[..<token.range.lowerBound].last, attached.contains(before) { return false }
        if let after = text[token.range.upperBound...].first, attached.contains(after) { return false }
        return true
    }

    private static func hasBridgedAcronymDisagreement(
        original: String, corroboration: String, source: [Token], evidence: [Token],
        first: [String], heard: [String], protected: [Range<Int>],
        originalLiterals: [NSRange], evidenceLiterals: [NSRange]
    ) -> Bool {
        guard first.count >= 4, heard.count >= 4 else { return false }
        func intersects(_ range: Range<String.Index>, in text: String, literals: [NSRange]) -> Bool {
            guard !literals.isEmpty else { return false }
            let span = NSRange(range, in: text)
            return literals.contains { NSIntersectionRange($0, span).length > 0 }
        }
        // Right-side non-Russian anchor: ... L [old: 1..4 Russian] A R ...
        for leftIdx in 0..<(first.count - 3) where isRussian(first[leftIdx]) {
            let maxAcronym = min(first.count - 2, leftIdx + 5)
            for acronymIdx in (leftIdx + 2)...maxAcronym where !isRussian(first[acronymIdx]) {
                let rightIdx = acronymIdx + 1
                guard isRussian(first[rightIdx]),
                      isStandaloneAcronymAnchor(source[acronymIdx], in: original) else { continue }
                let old = (leftIdx + 1)..<acronymIdx
                let outer = (leftIdx + 1)..<rightIdx
                guard (1...4).contains(old.count), canChange(first, range: old, protected: protected),
                      anchors(in: first, left: first[leftIdx], right: first[rightIdx]) == [outer] else { continue }
                let hMatches = anchors(in: heard, left: first[leftIdx], right: first[rightIdx])
                guard hMatches.count == 1, let hOuter = hMatches.first, hOuter.count >= 2, hOuter.count <= 5,
                      evidence[hOuter.upperBound].rawIndex - evidence[hOuter.lowerBound - 1].rawIndex == hOuter.count + 1 else { continue }
                let hAcronymIdx = hOuter.upperBound - 1
                let hProposal = hOuter.lowerBound..<hAcronymIdx
                guard (1...4).contains(hProposal.count),
                      isStandaloneAcronymAnchor(evidence[hAcronymIdx], in: corroboration),
                      !first[old].elementsEqual(heard[hProposal]),
                      heard[hProposal].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) }),
                      compatibleSkippedAnchor(sourceToken: String(original[source[acronymIdx].range]), sourceKey: first[acronymIdx],
                                              heardToken: String(corroboration[evidence[hAcronymIdx].range]), heardKey: heard[hAcronymIdx]) else { continue }
                let sourceRange = source[leftIdx].range.upperBound..<source[acronymIdx].range.lowerBound
                let evidenceRange = evidence[hOuter.lowerBound - 1].range.upperBound..<evidence[hAcronymIdx].range.lowerBound
                guard !intersects(sourceRange, in: original, literals: originalLiterals),
                      !intersects(evidenceRange, in: corroboration, literals: evidenceLiterals),
                      boundaryMarks(original[sourceRange]) == boundaryMarks(corroboration[evidenceRange]) else { continue }
                return true
            }
        }
        // Left-side non-Russian anchor: ... L A [old: 1..4 Russian] R ...
        for leftIdx in 0..<(first.count - 3) where isRussian(first[leftIdx]) {
            let acronymIdx = leftIdx + 1
            guard !isRussian(first[acronymIdx]),
                  isStandaloneAcronymAnchor(source[acronymIdx], in: original) else { continue }
            let maxRight = min(first.count - 1, acronymIdx + 5)
            for rightIdx in (acronymIdx + 2)...maxRight where isRussian(first[rightIdx]) {
                let old = (acronymIdx + 1)..<rightIdx
                let outer = acronymIdx..<rightIdx
                guard (1...4).contains(old.count), canChange(first, range: old, protected: protected),
                      anchors(in: first, left: first[leftIdx], right: first[rightIdx]) == [outer] else { continue }
                let hMatches = anchors(in: heard, left: first[leftIdx], right: first[rightIdx])
                guard hMatches.count == 1, let hOuter = hMatches.first, hOuter.count >= 2, hOuter.count <= 5,
                      evidence[hOuter.upperBound].rawIndex - evidence[hOuter.lowerBound - 1].rawIndex == hOuter.count + 1 else { continue }
                let hAcronymIdx = hOuter.lowerBound
                let hProposal = (hOuter.lowerBound + 1)..<hOuter.upperBound
                guard (1...4).contains(hProposal.count),
                      isStandaloneAcronymAnchor(evidence[hAcronymIdx], in: corroboration),
                      !first[old].elementsEqual(heard[hProposal]),
                      heard[hProposal].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) }),
                      compatibleSkippedAnchor(sourceToken: String(original[source[acronymIdx].range]), sourceKey: first[acronymIdx],
                                              heardToken: String(corroboration[evidence[hAcronymIdx].range]), heardKey: heard[hAcronymIdx]) else { continue }
                let sourceRange = source[acronymIdx].range.upperBound..<source[rightIdx].range.lowerBound
                let evidenceRange = evidence[hAcronymIdx].range.upperBound..<evidence[hOuter.upperBound].range.lowerBound
                guard !intersects(sourceRange, in: original, literals: originalLiterals),
                      !intersects(evidenceRange, in: corroboration, literals: evidenceLiterals),
                      boundaryMarks(original[sourceRange]) == boundaryMarks(corroboration[evidenceRange]) else { continue }
                return true
            }
        }
        return false
    }

    private static func revisedBridgedAcronymSpan(
        original: String, candidate: String, corroboration: String,
        source: [Token], retry: [Token], evidence: [Token],
        first: [String], checked: [String], heard: [String], protected: [Range<Int>]
    ) -> String? {
        guard first.count >= 4, heard.count >= 4, checked.count >= 4 else { return nil }
        // Right-side non-Russian anchor: ... L [old] A R ...
        for leftIdx in 0..<(first.count - 3) where isRussian(first[leftIdx]) {
            let maxAcronym = min(first.count - 2, leftIdx + 5)
            for acronymIdx in (leftIdx + 2)...maxAcronym where !isRussian(first[acronymIdx]) {
                let rightIdx = acronymIdx + 1
                guard isRussian(first[rightIdx]),
                      isStandaloneAcronymAnchor(source[acronymIdx], in: original) else { continue }
                let old = (leftIdx + 1)..<acronymIdx
                let outer = (leftIdx + 1)..<rightIdx
                guard (1...4).contains(old.count), canChange(first, range: old, protected: protected),
                      anchors(in: first, left: first[leftIdx], right: first[rightIdx]) == [outer] else { continue }
                let hMatches = anchors(in: heard, left: first[leftIdx], right: first[rightIdx])
                guard hMatches.count == 1, let hOuter = hMatches.first, hOuter.count >= 2, hOuter.count <= 5,
                      evidence[hOuter.upperBound].rawIndex - evidence[hOuter.lowerBound - 1].rawIndex == hOuter.count + 1 else { continue }
                let hAcronymIdx = hOuter.upperBound - 1
                let hProposal = hOuter.lowerBound..<hAcronymIdx
                guard (1...4).contains(hProposal.count),
                      isStandaloneAcronymAnchor(evidence[hAcronymIdx], in: corroboration),
                      !first[old].elementsEqual(heard[hProposal]),
                      heard[hProposal].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) }),
                      compatibleSkippedAnchor(sourceToken: String(original[source[acronymIdx].range]), sourceKey: first[acronymIdx],
                                              heardToken: String(corroboration[evidence[hAcronymIdx].range]), heardKey: heard[hAcronymIdx]) else { continue }
                let cDirect = anchors(in: checked, left: first[leftIdx], right: first[acronymIdx])
                let cProposal: Range<Int>?
                if cDirect.count == 1, let cSpan = cDirect.first, checked[cSpan].elementsEqual(heard[hProposal]),
                   isStandaloneAcronymAnchor(retry[cSpan.upperBound], in: candidate) {
                    cProposal = cSpan
                } else {
                    let cOuterMatches = anchors(in: checked, left: first[leftIdx], right: first[rightIdx])
                    if cOuterMatches.count == 1, let cOuter = cOuterMatches.first, cOuter.count == hProposal.count + 1,
                       checked[cOuter.dropLast()].elementsEqual(heard[hProposal]),
                       isStandaloneAcronymAnchor(retry[cOuter.upperBound - 1], in: candidate),
                       compatibleSkippedAnchor(sourceToken: String(original[source[acronymIdx].range]), sourceKey: first[acronymIdx],
                                               heardToken: String(candidate[retry[cOuter.upperBound - 1].range]), heardKey: checked[cOuter.upperBound - 1]) {
                        cProposal = cOuter.dropLast()
                    } else {
                        cProposal = nil
                    }
                }
                guard let cSpan = cProposal else { continue }
                let sourceRange = source[leftIdx].range.upperBound..<source[acronymIdx].range.lowerBound
                let evidenceRange = evidence[hOuter.lowerBound - 1].range.upperBound..<evidence[hAcronymIdx].range.lowerBound
                let candidateRange = retry[cSpan.lowerBound - 1].range.upperBound..<retry[cSpan.upperBound].range.lowerBound
                guard !intersectsLiteral(sourceRange, in: original),
                      !intersectsLiteral(evidenceRange, in: corroboration),
                      !intersectsLiteral(candidateRange, in: candidate),
                      boundaryMarks(original[sourceRange]) == boundaryMarks(corroboration[evidenceRange]) else { continue }
                return String(original[..<sourceRange.lowerBound]) + corroboration[evidenceRange] + original[sourceRange.upperBound...]
            }
        }
        // Left-side non-Russian anchor: ... L A [old] R ...
        for leftIdx in 0..<(first.count - 3) where isRussian(first[leftIdx]) {
            let acronymIdx = leftIdx + 1
            guard !isRussian(first[acronymIdx]),
                  isStandaloneAcronymAnchor(source[acronymIdx], in: original) else { continue }
            let maxRight = min(first.count - 1, acronymIdx + 5)
            for rightIdx in (acronymIdx + 2)...maxRight where isRussian(first[rightIdx]) {
                let old = (acronymIdx + 1)..<rightIdx
                let outer = acronymIdx..<rightIdx
                guard (1...4).contains(old.count), canChange(first, range: old, protected: protected),
                      anchors(in: first, left: first[leftIdx], right: first[rightIdx]) == [outer] else { continue }
                let hMatches = anchors(in: heard, left: first[leftIdx], right: first[rightIdx])
                guard hMatches.count == 1, let hOuter = hMatches.first, hOuter.count >= 2, hOuter.count <= 5,
                      evidence[hOuter.upperBound].rawIndex - evidence[hOuter.lowerBound - 1].rawIndex == hOuter.count + 1 else { continue }
                let hAcronymIdx = hOuter.lowerBound
                let hProposal = (hOuter.lowerBound + 1)..<hOuter.upperBound
                guard (1...4).contains(hProposal.count),
                      isStandaloneAcronymAnchor(evidence[hAcronymIdx], in: corroboration),
                      !first[old].elementsEqual(heard[hProposal]),
                      heard[hProposal].allSatisfy({ isReplaceable($0) && !affirmations.contains($0) }),
                      compatibleSkippedAnchor(sourceToken: String(original[source[acronymIdx].range]), sourceKey: first[acronymIdx],
                                              heardToken: String(corroboration[evidence[hAcronymIdx].range]), heardKey: heard[hAcronymIdx]) else { continue }
                let cDirect = anchors(in: checked, left: first[acronymIdx], right: first[rightIdx])
                let cProposal: Range<Int>?
                if cDirect.count == 1, let cSpan = cDirect.first, checked[cSpan].elementsEqual(heard[hProposal]),
                   isStandaloneAcronymAnchor(retry[cSpan.lowerBound - 1], in: candidate) {
                    cProposal = cSpan
                } else {
                    let cOuterMatches = anchors(in: checked, left: first[leftIdx], right: first[rightIdx])
                    if cOuterMatches.count == 1, let cOuter = cOuterMatches.first, cOuter.count == hProposal.count + 1,
                       checked[cOuter.dropFirst()].elementsEqual(heard[hProposal]),
                       isStandaloneAcronymAnchor(retry[cOuter.lowerBound], in: candidate),
                       compatibleSkippedAnchor(sourceToken: String(original[source[acronymIdx].range]), sourceKey: first[acronymIdx],
                                               heardToken: String(candidate[retry[cOuter.lowerBound].range]), heardKey: checked[cOuter.lowerBound]) {
                        cProposal = cOuter.dropFirst()
                    } else {
                        cProposal = nil
                    }
                }
                guard let cSpan = cProposal else { continue }
                let sourceRange = source[acronymIdx].range.upperBound..<source[rightIdx].range.lowerBound
                let evidenceRange = evidence[hAcronymIdx].range.upperBound..<evidence[hOuter.upperBound].range.lowerBound
                let candidateRange = retry[cSpan.lowerBound - 1].range.upperBound..<retry[cSpan.upperBound].range.lowerBound
                guard !intersectsLiteral(sourceRange, in: original),
                      !intersectsLiteral(evidenceRange, in: corroboration),
                      !intersectsLiteral(candidateRange, in: candidate),
                      boundaryMarks(original[sourceRange]) == boundaryMarks(corroboration[evidenceRange]) else { continue }
                return String(original[..<sourceRange.lowerBound]) + corroboration[evidenceRange] + original[sourceRange.upperBound...]
            }
        }
        return nil
    }

    private static func isRussian(_ word: String) -> Bool {
        word.unicodeScalars.allSatisfy { (0x0430...0x044f).contains($0.value) }
    }

    // Preserve quantity units and symbols against local deletion or duplication.
    // Symbols must also be tokens: otherwise a prefix "$" can fall outside a
    // span anchored on the number, silently deleting its spoken currency unit.
    // This does not establish equivalence or protect all spelled-out amounts.
    private static let quantityUnits: Set<String> = [
        "доллар", "доллара", "доллару", "долларом", "долларе", "доллары", "долларов", "долларам", "долларами", "долларах",
        "рубль", "рубля", "рублю", "рублем", "рубле", "рубли", "рублей", "рублям", "рублями", "рублях",
        "евро", "цент", "цента", "центу", "центом", "центе", "центы", "центов", "центам", "центами", "центах",
        "фунт", "фунта", "фунту", "фунтом", "фунте", "фунты", "фунтов", "фунтам", "фунтами", "фунтах",
        "юань", "юаня", "юаню", "юанем", "юане", "юани", "юаней", "юаням", "юанями", "юанях",
        "процент", "процента", "проценту", "процентом", "проценте", "проценты", "процентов", "процентам", "процентами", "процентах", "промилле"
    ]

    private static func vocabularyTerms(in vocabulary: String) -> [String] {
        vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func matchedVocabularyTerm(for spelling: String, terms: [String]) -> String? {
        for term in terms {
            if AbbreviationFamilies.isBase(term) || RecognitionVocabulary.numericForms(for: term) != nil || term == term.uppercased() {
                if spelling == term { return term }
                if let form = AbbreviationFamilies.parse(spelling, as: term), form.text == spelling { return term }
            } else {
                if spelling == term { return term }
                if RecognitionVocabulary.cyrillicInflections(of: term).contains(spelling) { return term }
                if spelling.hasPrefix(term + "'") || spelling.hasPrefix(term + "’") {
                    if AbbreviationFamilies.caseEndings.contains(String(spelling.dropFirst(term.count + 1))) { return term }
                }
            }
        }
        return nil
    }

    private static func uniqueEdgeSpan(in words: [String], anchor: [String], leading: Bool, maximumWidth: Int) -> Range<Int>? {
        guard anchor.count == 2, words.count >= 3 else { return nil }
        let occurrences = (0...(words.count - 2)).filter { words[$0] == anchor[0] && words[$0 + 1] == anchor[1] }
        guard occurrences.count == 1, let k = occurrences.first else { return nil }
        if leading {
            guard (1...maximumWidth).contains(k) else { return nil }
            return 0..<k
        }
        let start = k + 2
        guard (1...maximumWidth).contains(words.count - start) else { return nil }
        return start..<words.count
    }

    private static func edgeContextRange(_ span: Range<Int>, tokens: [Token], leading: Bool) -> Range<String.Index> {
        if leading {
            return tokens[0].range.lowerBound..<tokens[span.upperBound + 1].range.upperBound
        }
        return tokens[span.lowerBound - 2].range.lowerBound..<tokens[span.upperBound - 1].range.upperBound
    }

    private static func canReplaceWithVocabularyTerm(
        oldRange: Range<Int>, oldText: String, newText: String,
        source: [Token], first: [String], original: String,
        protected: [Range<Int>], families: AbbreviationFamilies, terms: [String]
    ) -> String? {
        guard !oldRange.isEmpty, oldText != newText,
              let term = matchedVocabularyTerm(for: newText, terms: terms),
              !protected.contains(where: { $0.overlaps(oldRange) }),
              !oldText.allSatisfy(\.isNumber),
              !families.isExplicit(oldText), !families.hasKnownBase(oldText),
              !oldRange.contains(where: {
                  meaningMarkers.contains(first[$0]) || quantityUnits.contains(first[$0])
                      || affirmations.contains(first[$0]) || isNumberWord(first[$0])
                      || families.isExplicit(String(original[source[$0].range]))
                      || families.hasKnownBase(String(original[source[$0].range]))
              }),
              !terms.contains(where: { $0 != term && RecognitionVocabulary.contains($0, in: oldText) }) else { return nil } // perf-checked: existing tech debt — inflection repair checks competing terms
        let rawSpan = wordRange(oldRange, tokens: source)
        let attached = "_/@\\-‐‑`«»“”\""
        guard original[..<rawSpan.lowerBound].last.map(attached.contains) != true,
              original[rawSpan.upperBound...].first.map(attached.contains) != true else { return nil }
        if oldText.first?.isNumber == true {
            guard let form = AbbreviationFamilies.parse(newText, as: term),
                  AbbreviationFamilies.isNumericAcronymNearMiss(oldText, of: form) else { return nil }
            return term
        }
        if !oldRange.allSatisfy({ isRussian(first[$0]) }) {
            guard (1...2).contains(oldRange.count),
                  !oldRange.contains(where: {
                      TranscriptTerms.isKnownEntityForm(first[$0]) || TranscriptTerms.hasRussianSurnameEnding(first[$0])
                  }) else { return nil }
            return term
        }
        let newKey = newText.lowercased().replacingOccurrences(of: "ё", with: "е")
        if !isRussian(newKey), oldRange.allSatisfy({ TranscriptTerms.isCommonRussianWord(first[$0]) }) {
            return nil
        }
        return term
    }

    private static func isReplaceable(_ word: String) -> Bool {
        isRussian(word) && !meaningMarkers.contains(word) && !quantityUnits.contains(word)
    }

    private static func differingWords(_ first: [String], _ second: [String]) -> (Range<Int>, Range<Int>) {
        let prefix = zip(first, second).prefix { $0.0 == $0.1 }.count
        let suffix = zip(first.dropFirst(prefix).reversed(), second.dropFirst(prefix).reversed())
            .prefix { $0.0 == $0.1 }.count
        return (prefix..<(first.count - suffix), prefix..<(second.count - suffix))
    }

    private static func canChange(_ words: [String], range: Range<Int>, protected: [Range<Int>]) -> Bool {
        words[range].allSatisfy { isReplaceable($0) && !affirmations.contains($0) } && !protected.contains { term in
            term.overlaps(range) || (range.isEmpty && term.lowerBound < range.lowerBound && term.upperBound > range.lowerBound)
        }
    }

    private final class CachedSpokenVocabulary {
        let value: SpokenVocabulary
        init(_ value: SpokenVocabulary) { self.value = value }
    }

    private static let spokenVocabularyCache: NSCache<NSData, CachedSpokenVocabulary> = {
        let cache = NSCache<NSData, CachedSpokenVocabulary>()
        cache.countLimit = 64
        return cache
    }()

    private static func cachedSpokenVocabulary(for vocabulary: String) -> SpokenVocabulary {
        let key = Data(vocabulary.utf8) as NSData
        if let cached = spokenVocabularyCache.object(forKey: key) { return cached.value }
        let built = SpokenVocabulary(vocabulary)
        spokenVocabularyCache.setObject(CachedSpokenVocabulary(built), forKey: key)
        return built
    }

    private static func isSafeOOVReplacementTarget(_ oldSurface: String, oldKey: String, vocabulary: String) -> Bool {
        guard technologyVocabulary.matches(in: oldSurface).isEmpty,
              !colloquialTechnologyForms.contains(oldKey) else { return false }
        if !vocabulary.isEmpty {
            let spoken = cachedSpokenVocabulary(for: vocabulary)
            guard spoken.promptHypothesis(oldSurface) == oldSurface,
                  spoken.apply(to: oldSurface) == oldSurface else { return false }
        }
        return true
    }

    private static func hasAttestedRussianContext(first: [String], excluding excludedRange: Range<Int>) -> Bool {
        let otherCyrillic = first.enumerated()
            .filter { !excludedRange.contains($0.offset) && isRussian($0.element) }
            .map(\.element)
        guard otherCyrillic.count >= 2 else { return false }
        let attested = otherCyrillic.filter { RussianLexicon.isKnownRussianWord($0) }.count
        if first.count <= 3 {
            let otherAll = first.enumerated().filter { !excludedRange.contains($0.offset) }.map(\.element)
            return otherCyrillic.count == otherAll.count && attested == otherCyrillic.count
        }
        return attested * 5 >= otherCyrillic.count * 4
    }

    private static func allKnownRussianOrHyphenatedGeo(in text: String, tokens: [Token], keys: [String], span: Range<Int>) -> Bool {
        var i = span.lowerBound
        while i < span.upperBound {
            if i + 2 < span.upperBound {
                let g1 = text[tokens[i].range.upperBound..<tokens[i + 1].range.lowerBound]
                let g2 = text[tokens[i + 1].range.upperBound..<tokens[i + 2].range.lowerBound]
                if g1.count == 1, g2.count == 1, "-‐‑".contains(g1), "-‐‑".contains(g2) {
                    let tri = keys[i] + "-" + keys[i + 1] + "-" + keys[i + 2]
                    if RussianGeoLexicon.isKnownGeoForm(tri) || TranscriptTerms.isCommonRussianWord(tri) {
                        i += 3
                        continue
                    }
                }
            }
            if i + 1 < span.upperBound {
                let g = text[tokens[i].range.upperBound..<tokens[i + 1].range.lowerBound]
                if g.count == 1, "-‐‑".contains(g) {
                    let pair = keys[i] + "-" + keys[i + 1]
                    if RussianGeoLexicon.isKnownGeoForm(pair) || TranscriptTerms.isCommonRussianWord(pair) {
                        i += 2
                        continue
                    }
                }
            }
            guard RussianLexicon.isKnownRussianWord(keys[i]) else { return false }
            i += 1
        }
        return true
    }

    /// Repairs 1..2 localized pure-Cyrillic OOV garbles when Qwen proposes an acoustically
    /// close valid Russian word or city and GigaAM acoustically corroborates the span.
    static func lexiconCorroboratedRevision(
        original: String,
        candidate: String,
        corroboration: String,
        vocabulary: String
    ) -> String? {
        guard MeetingSpeechText.accepts(original),
              MeetingSpeechText.accepts(candidate),
              MeetingSpeechText.accepts(corroboration),
              !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(original) else { return nil }

        let source = tokens(original)
        let retry = tokens(candidate)
        let rawEvidence = tokens(corroboration)
        let first = source.map(\.key), checked = retry.map(\.key), rawHeard = rawEvidence.map(\.key)
        guard first.count >= 3, checked.count >= 3, rawHeard.count >= 3,
              first.filter(isRussian).count * 2 > first.count,
              rawHeard.filter(isRussian).count * 2 > rawHeard.count,
              checked.filter(isRussian).count * 2 > checked.count else { return nil }

        let evidence = consensusEvidenceTokens(corroboration, firstSourceWord: first.first)
        let written = Set(first.filter(isLongLatinWord))
        let firstKeys = alignmentKeys(in: original, tokens: source, written: written)
        let checkedKeys = alignmentKeys(in: candidate, tokens: retry, written: written)
        let heardKeys = alignmentKeys(in: corroboration, tokens: evidence, written: written)
        guard heardKeys.count >= 3 else { return nil }

        let protected = protectedWords(in: first, vocabulary: vocabulary)
        let protectedChecked = protectedWords(in: checked, vocabulary: vocabulary)
        var edits: [(Range<String.Index>, String)] = []

        func verifySpan(_ old: Range<Int>) -> (Range<String.Index>, String)? {
            let isLeading = old.lowerBound == 0
            let isTrailing = old.upperBound == firstKeys.count
            if isLeading && isTrailing { return nil }

            let new: Range<Int>
            let heardSpan: Range<Int>
            let sourceContextRange: Range<String.Index>
            let candidateContextRange: Range<String.Index>
            if isLeading {
                let rightAnchor = firstKeys[old.upperBound]
                guard firstKeys.filter({ $0 == rightAnchor }).count == 1,
                      checkedKeys.filter({ $0 == rightAnchor }).count == 1,
                      heardKeys.filter({ $0 == rightAnchor }).count == 1,
                      let cAnchor = checkedKeys.firstIndex(of: rightAnchor),
                      let hAnchor = heardKeys.firstIndex(of: rightAnchor) else { return nil }
                new = 0..<cAnchor
                heardSpan = 0..<hAnchor
                guard (1...2).contains(new.count), (1...3).contains(heardSpan.count) else { return nil }
                sourceContextRange = source[0].range.lowerBound..<source[old.upperBound].range.lowerBound
                candidateContextRange = retry[0].range.lowerBound..<retry[new.upperBound].range.lowerBound
            } else if isTrailing {
                let leftAnchor = firstKeys[old.lowerBound - 1]
                guard firstKeys.filter({ $0 == leftAnchor }).count == 1,
                      checkedKeys.filter({ $0 == leftAnchor }).count == 1,
                      heardKeys.filter({ $0 == leftAnchor }).count == 1,
                      let cAnchor = checkedKeys.firstIndex(of: leftAnchor),
                      let hAnchor = heardKeys.firstIndex(of: leftAnchor) else { return nil }
                new = (cAnchor + 1)..<checkedKeys.count
                heardSpan = (hAnchor + 1)..<heardKeys.count
                guard (1...2).contains(new.count), (1...3).contains(heardSpan.count) else { return nil }
                sourceContextRange = source[old.lowerBound - 1].range.upperBound..<source[old.upperBound - 1].range.upperBound
                candidateContextRange = retry[new.lowerBound - 1].range.upperBound..<retry[new.upperBound - 1].range.upperBound
            } else {
                let leftAnchor = firstKeys[old.lowerBound - 1]
                let rightAnchor = firstKeys[old.upperBound]
                guard firstKeys.filter({ $0 == leftAnchor }).count == 1,
                      firstKeys.filter({ $0 == rightAnchor }).count == 1,
                      checkedKeys.filter({ $0 == leftAnchor }).count == 1,
                      checkedKeys.filter({ $0 == rightAnchor }).count == 1,
                      heardKeys.filter({ $0 == leftAnchor }).count == 1,
                      heardKeys.filter({ $0 == rightAnchor }).count == 1,
                      anchors(in: firstKeys, left: leftAnchor, right: rightAnchor) == [old] else { return nil }
                let cMatches = anchors(in: checkedKeys, left: leftAnchor, right: rightAnchor)
                let hMatches = anchors(in: heardKeys, left: leftAnchor, right: rightAnchor)
                guard cMatches.count == 1, let c = cMatches.first, (1...2).contains(c.count),
                      hMatches.count == 1, let h = hMatches.first, (1...3).contains(h.count) else { return nil }
                new = c
                heardSpan = h
                sourceContextRange = source[old.lowerBound - 1].range.upperBound..<source[old.upperBound].range.lowerBound
                candidateContextRange = retry[new.lowerBound - 1].range.upperBound..<retry[new.upperBound].range.lowerBound
            }

            let oldWordRange = wordRange(old, tokens: source)
            let newWordRange = wordRange(new, tokens: retry)
            let oldSurface = String(original[oldWordRange])
            let newSurface = String(candidate[newWordRange])

            guard !intersectsLiteral(sourceContextRange, in: original),
                  !intersectsLiteral(candidateContextRange, in: candidate),
                  boundaryMarks(original[oldWordRange]).isEmpty,
                  boundaryMarks(original[sourceContextRange]) == boundaryMarks(candidate[candidateContextRange]),
                  oldSurface.allSatisfy(isSpokenEditCharacter),
                  canChange(first, range: old, protected: protected),
                  !first[old].contains(where: { isNumberWord($0) || $0.contains(where: \.isNumber) || isSensitiveAtCut($0) }),
                  hasAttestedRussianContext(first: first, excluding: old),
                  !protectedChecked.contains(where: { $0.overlaps(new) }),
                  checked[new].allSatisfy({
                      isReplaceable($0) && !affirmations.contains($0)
                          && !meaningMarkers.contains($0) && !isNumberWord($0) && !$0.contains(where: \.isNumber)
                  }) else { return nil }

            let allPureCyrillic = old.allSatisfy { idx in
                let surf = String(original[source[idx].range])
                return isRussian(first[idx]) && surf != surf.uppercased()
            }
            let joinedOld = first[old].joined()
            guard allPureCyrillic,
                  isSafeOOVReplacementTarget(oldSurface, oldKey: joinedOld, vocabulary: vocabulary) else { return nil }

            let joinedNewHyphen = checked[new].joined(separator: "-")
            let joinedNewSpace = checked[new].joined(separator: " ")
            let joinedNew = checked[new].joined()
            let geoCanonical = RussianGeoLexicon.canonicalForm(for: joinedNewHyphen)
                ?? RussianGeoLexicon.canonicalForm(for: joinedNewSpace)
                ?? (new.count == 1 ? RussianGeoLexicon.canonicalForm(for: joinedNew) : nil)
            let isValidReplacement = geoCanonical != nil
                || checked[new].allSatisfy(RussianLexicon.isCommonOrGeoWord)
                || (new.count == 2 && TranscriptTerms.isCommonRussianWord(joinedNewHyphen))
            guard isValidReplacement else { return nil }

            guard !(old.count == 1 && oldSurface.first?.isUppercase == true && old.lowerBound > 0
                && geoCanonical == nil && TranscriptTerms.hasRussianSurnameEnding(first[old.lowerBound])) else { return nil }

            guard RussianLexicon.isAcousticallyCloseRussianSpelling(joinedOld, to: joinedNew) else { return nil }

            let joinedHeard = heardKeys[heardSpan].joined()
            guard joinedHeard == joinedNew
                || RussianLexicon.isAcousticallyCloseRussianSpelling(joinedHeard, to: joinedNew) else { return nil }

            let replacement: String
            if let geoCanonical {
                replacement = geoCanonical
            } else {
                guard preservesYo(from: oldSurface, in: newSurface) else { return nil }
                replacement = matchCase(newSurface, like: oldSurface)
            }
            guard replacement != oldSurface else { return nil }
            return (oldWordRange, replacement)
        }

        var index = 0
        while index < firstKeys.count {
            if index + 1 < firstKeys.count {
                let twoSpan = index..<(index + 2)
                let twoSurface = String(original[wordRange(twoSpan, tokens: source)])
                let twoHyphen = first[twoSpan].joined(separator: "-")
                let twoSpace = first[twoSpan].joined(separator: " ")
                let twoFused = first[twoSpan].joined()
                let bothOOV = !RussianLexicon.isKnownRussianWord(first[index])
                    && !RussianLexicon.isKnownRussianWord(first[index + 1])
                    && !RussianLexicon.isKnownRussianWord(String(original[source[index].range]))
                    && !RussianLexicon.isKnownRussianWord(String(original[source[index + 1].range]))
                let isSplitCompound = bothOOV
                    || (RussianGeoLexicon.canonicalForm(for: twoHyphen).map { $0 != twoSurface } == true)
                    || (RussianGeoLexicon.canonicalForm(for: twoSpace).map { $0 != twoSurface } == true)
                    || (TranscriptTerms.isCommonRussianWord(twoHyphen) && !twoSurface.contains(where: "-‐‑".contains))
                    || TranscriptTerms.isCommonRussianWord(twoFused)
                if isSplitCompound, let edit = verifySpan(twoSpan) {
                    edits.append(edit)
                    index += 2
                    continue
                }
            }
            let surf = String(original[source[index].range])
            if isRussian(first[index]), surf != surf.uppercased(),
               !RussianLexicon.isKnownRussianWord(first[index]),
               !RussianLexicon.isKnownRussianWord(surf),
               let edit = verifySpan(index..<(index + 1)) {
                edits.append(edit)
            }
            index += 1
        }

        guard (1...2).contains(edits.count) else { return nil }
        let ordered = edits.sorted { $0.0.lowerBound < $1.0.lowerBound }
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.0.upperBound <= $1.0.lowerBound }) else { return nil }
        var revised = original
        for (range, replacement) in ordered.reversed() {
            revised.replaceSubrange(range, with: replacement)
        }
        return revised == original ? nil : revised
    }

    private final class ProtectedVocabularyIndex {
        let byFirstWord: [String: [[String]]]

        init(_ vocabulary: String) {
            var map: [String: [[String]]] = [:]
            var seen: Set<[String]> = []
            let rawTerms = vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for term in rawTerms where !term.isEmpty {
                var forms = [term] + RecognitionVocabulary.cyrillicInflections(of: term)
                // Protect regular case forms of explicit я-ending names too.
                if term.count >= 3, term.first?.isUppercase == true, term.dropFirst().allSatisfy(\.isLowercase),
                   term.hasSuffix("я"), RecognitionConsensus.isRussian(term.lowercased().replacingOccurrences(of: "ё", with: "е")) {
                    forms += ["и", "е", "ю", "ей", "ею", "ям", "ями", "ях"].map { String(term.dropLast()) + $0 }
                }
                for form in forms {
                    let tokens = RussianRecognition.words(form)
                    guard let first = tokens.first, seen.insert(tokens).inserted else { continue }
                    map[first, default: []].append(tokens)
                }
            }
            byFirstWord = map
        }
    }

    private static let protectedIndexCache: NSCache<NSData, ProtectedVocabularyIndex> = {
        let cache = NSCache<NSData, ProtectedVocabularyIndex>()
        cache.countLimit = 256
        return cache
    }()

    private static func protectedIndex(for vocabulary: String) -> ProtectedVocabularyIndex {
        let key = Data(vocabulary.utf8) as NSData
        if let cached = protectedIndexCache.object(forKey: key) { return cached }
        let built = ProtectedVocabularyIndex(vocabulary)
        protectedIndexCache.setObject(built, forKey: key)
        return built
    }

    private static func protectedWords(in words: [String], vocabulary: String) -> [Range<Int>] {
        guard !vocabulary.isEmpty, !words.isEmpty else { return [] }
        let index = protectedIndex(for: vocabulary)
        guard !index.byFirstWord.isEmpty else { return [] }
        var result: [Range<Int>] = []
        for start in words.indices {
            guard let phrases = index.byFirstWord[words[start]] else { continue }
            for phrase in phrases where start + phrase.count <= words.count
                && words[start..<(start + phrase.count)].elementsEqual(phrase) {
                result.append(start..<(start + phrase.count))
            }
        }
        return result
    }

    private static func anchors(in words: [String], left: String, right: String) -> [Range<Int>] {
        words.indices.filter { words[$0] == left }.flatMap { index in
            let start = index + 1
            return words.indices.dropFirst(start).prefix(5).compactMap { end in
                words[end] == right ? start..<end : nil
            }
        }
    }

    private static func intersectsLiteral(_ range: Range<String.Index>, in text: String) -> Bool {
        let span = NSRange(range, in: text)
        return TranscriptOrthography.literalRanges(in: text).contains { NSIntersectionRange($0, span).length > 0 }
    }

    private static func boundaryMarks(_ text: Substring) -> String {
        String(text.filter { ".!?…\n\r«»“”\"()[]".contains($0) })
    }

    private static func soundsCompatible(_ first: [String], _ second: [String]) -> Bool {
        let old = first.joined(), new = second.joined()
        return old.difference(from: new).count * 2 <= max(old.count, new.count)
    }

    private static func russianConsonantContour(_ words: [String]) -> String {
        let joined = words.joined().lowercased().replacingOccurrences(of: "ё", with: "е")
        var result = ""
        for ch in joined where ch.isLetter {
            if "аеёиоуыэюяьъй".contains(ch) { continue }
            let norm: Character
            switch ch {
            case "з": norm = "с"
            case "д": norm = "т"
            case "б": norm = "п"
            case "в": norm = "ф"
            case "г": norm = "к"
            case "ж": norm = "ш"
            default: norm = ch
            }
            if result.last != norm { result.append(norm) }
        }
        return result
    }

    private static func islandSoundsCompatible(_ first: [String], _ second: [String]) -> Bool {
        let s1 = russianConsonantContour(first), s2 = russianConsonantContour(second)
        guard min(s1.count, s2.count) >= 3 else { return false }
        let dist = SpokenVocabulary.distance(s1, s2)
        return dist <= max(2, max(s1.count, s2.count) * 45 / 100)
    }

    private static func islandAnchoredPhraseRepair(
        original: String, candidate: String, corroboration: String,
        source: [Token], retry: [Token], evidence: [Token],
        first: [String], checked: [String], heard: [String],
        protected: [Range<Int>]
    ) -> String? {
        guard first.count >= 6, heard.count >= 6, checked.count >= 6 else { return nil }
        let diff = heard.difference(from: first)
        let removed = Set(diff.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
        let inserted = Set(diff.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })
        let paired = Array(zip(first.indices.filter { !removed.contains($0) },
                               heard.indices.filter { !inserted.contains($0) }))
        guard paired.count >= 2 else { return nil }
        var edits: [(Range<String.Index>, String)] = []
        for (left, right) in zip(paired, paired.dropFirst()) {
            let old = (left.0 + 1)..<right.0
            let new = (left.1 + 1)..<right.1
            guard (1...6).contains(old.count), (1...6).contains(new.count),
                  canChange(first, range: old, protected: protected),
                  !first[old].contains(where: isNumberWord),
                  heard[new].allSatisfy({
                      isReplaceable($0) && !affirmations.contains($0) && !isNumberWord($0)
                  }),
                  allKnownRussianOrHyphenatedGeo(in: corroboration, tokens: evidence, keys: heard, span: new),
                  evidence[right.1].rawIndex - evidence[left.1].rawIndex == right.1 - left.1,
                  islandSoundsCompatible(Array(first[old]), Array(heard[new])) else { continue }
            let leftWord = first[left.0], rightWord = first[right.0]
            func islandAnchors(in words: [String]) -> [Range<Int>] {
                words.indices.filter { words[$0] == leftWord }.flatMap { index in
                    let start = index + 1
                    return words.indices.dropFirst(start).prefix(7).compactMap { end in
                        words[end] == rightWord ? start..<end : nil
                    }
                }
            }
            guard islandAnchors(in: first) == [old],
                  islandAnchors(in: heard) == [new] else { continue }
            let confirmed = islandAnchors(in: checked)
            guard confirmed.count == 1, let pos = confirmed.first,
                  checked[pos].elementsEqual(heard[new]) else { continue }
            let sourceRange = source[left.0].range.upperBound..<source[right.0].range.lowerBound
            let evidenceRange = evidence[left.1].range.upperBound..<evidence[right.1].range.lowerBound
            let candidateRange = retry[pos.lowerBound - 1].range.upperBound..<retry[pos.upperBound].range.lowerBound
            guard !intersectsLiteral(sourceRange, in: original),
                  !intersectsLiteral(candidateRange, in: candidate),
                  !intersectsLiteral(evidenceRange, in: corroboration),
                  boundaryMarks(original[sourceRange]) == boundaryMarks(corroboration[evidenceRange]) else { continue }
            let replacement = spanPreservingYo(
                from: original, source: source, old: old, first: first,
                into: corroboration, evidenceTokens: evidence, new: new, evidenceKeys: heard,
                evidenceRange: evidenceRange,
                candidate: candidate, candidateTokens: retry, candidateSpan: pos, candidateKeys: checked)
            edits.append((sourceRange, replacement))
        }
        guard (1...2).contains(edits.count) else { return nil }
        let ordered = edits.sorted { $0.0.lowerBound < $1.0.lowerBound }
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.0.upperBound <= $1.0.lowerBound }) else { return nil }
        var revised = original
        for (range, replacement) in ordered.reversed() {
            revised.replaceSubrange(range, with: replacement)
        }
        return revised == original ? nil : revised
    }

    struct LocalDisagreementResolution: Equatable {
        var text: String
        var fullyResolved: Bool
        var localEdits: Int
    }

    private static let vocalizedFillerTokens: Set<String> = [
        "э", "ээ", "эээ", "эм", "мм", "ммм", "аа", "ааа"
    ]
    private static let introEdgeFillerTokens: Set<String> = vocalizedFillerTokens.union([
        "а", "ну", "угу", "ага", "вот"
    ])
    private static let standaloneNumberSeparators = ".,:/-‐‑–"

    private static func standaloneNumberParts(_ token: Token, in text: String) -> (digits: String, unit: RecognitionNumberMagnitude.SpokenUnit?)? {
        guard !token.key.isEmpty,
              token.key.utf8.allSatisfy({ (48...57).contains($0) }),
              token.key == "0" || token.key.first != "0" else { return nil }
        let prefix = text[..<token.range.lowerBound]
        let beforeChar = prefix.last == "$" ? prefix.dropLast().last : prefix.last
        if let beforeChar, standaloneNumberSeparators.contains(beforeChar) { return nil }
        let suffix = text[token.range.upperBound...]
        let afterChar = suffix.first == "%" ? suffix.dropFirst().first : suffix.first
        if let afterChar, standaloneNumberSeparators.contains(afterChar) { return nil }
        let unit: RecognitionNumberMagnitude.SpokenUnit?
        if suffix.first == "%" {
            unit = .percent
        } else if prefix.last == "$" {
            unit = .dollar
        } else {
            unit = nil
        }
        return (token.key, unit)
    }

    private static func isEquivalentSpokenNumber(digitTokens: ArraySlice<Token>, in digitText: String,
                                                 spokenWords: ArraySlice<String>) -> Bool {
        let candidateDigitToken: Token?
        if digitTokens.count == 1, let only = digitTokens.first {
            candidateDigitToken = only
        } else if digitTokens.count == 2 {
            let first = digitTokens[digitTokens.startIndex]
            let second = digitTokens[digitTokens.index(after: digitTokens.startIndex)]
            if digitText[first.range.upperBound..<second.range.lowerBound].isEmpty {
                if second.key == "%" {
                    candidateDigitToken = first
                } else if first.key == "$" {
                    candidateDigitToken = second
                } else {
                    candidateDigitToken = nil
                }
            } else {
                candidateDigitToken = nil
            }
        } else {
            candidateDigitToken = nil
        }
        guard let candidateDigitToken,
              let number = standaloneNumberParts(candidateDigitToken, in: digitText) else { return false }
        let words = Array(spokenWords)
        guard !words.isEmpty, words.allSatisfy(isRussian) else { return false }
        guard RecognitionNumberMagnitude.matchingSpokenSpan(
            forDigits: number.digits, trailingUnit: number.unit, in: words, at: 0) == words.count else {
            return false
        }
        if number.unit != nil {
            let bareCount = RecognitionNumberMagnitude.matchingSpokenSpan(
                forDigits: number.digits, trailingUnit: nil, in: words, at: 0) ?? words.count
            return words.count > bareCount
        }
        return true
    }

    static func hasAgreedAfterNormalization(
        text: String,
        canonical: String,
        hypothesis: String,
        rawHypothesis: String,
        usesCyrillicHints: Bool,
        localResolution: LocalDisagreementResolution,
        spokenVocabulary: SpokenVocabulary
    ) -> Bool {
        let textWords = RussianRecognition.words(text)
        let wordsMatch = textWords == RussianRecognition.words(canonical)
            || localResolution.fullyResolved
            || (usesCyrillicHints && textWords == RussianRecognition.words(hypothesis))
        guard wordsMatch else { return false }
        let knownSites: Bool? = text == canonical ? usesCyrillicHints : nil
        return !spokenVocabulary.hasUnresolvedNearMiss(in: text, acoustic: rawHypothesis, knownCyrillicPromptSites: knownSites)
    }

    private static let colloquialRussianSuffixes = [
        "ками", "лками", "лках", "лкам", "лкой", "чкой", "чики", "чиков", "чика",
        "чка", "чки", "чку", "чке", "чек", "чик", "няки", "няка", "ухой", "лка", "лки",
        "лок", "лке", "лку", "иков", "ика", "ики", "кам", "ках", "кой", "кою",
        "уха", "ухи", "уху", "ухе", "аха", "ахи", "яга", "яги", "няк",
        "ок", "ек", "ик", "ки", "ка", "ку", "ке"
    ]

    private static func isUppercaseCyrillicAbbreviation(_ surface: String) -> Bool {
        guard (2...5).contains(surface.count) else { return false }
        return surface.unicodeScalars.allSatisfy {
            (0x0410...0x042F).contains($0.value) || $0.value == 0x0401
        }
    }

    private static func isColloquialRussianFormWithKnownRoot(_ key: String) -> Bool {
        guard key.count >= 6,
              key.unicodeScalars.allSatisfy({ (0x0430...0x044F).contains($0.value) }) else {
            return false
        }
        for suffix in colloquialRussianSuffixes where key.hasSuffix(suffix) {
            let stem = String(key.dropLast(suffix.count))
            guard stem.count >= 4 else { continue }
            if TranscriptTerms.isCommonRussianWord(stem)
                || TranscriptTerms.isCommonRussianWord(stem + "а")
                || TranscriptTerms.isCommonRussianWord(stem + "и")
                || TranscriptTerms.isCommonRussianWord(stem + "о")
                || TranscriptTerms.isCommonRussianWord(stem + "ть")
                || TranscriptTerms.isCommonRussianWord(stem + "л")
                || TranscriptTerms.isCommonRussianWord(stem + "ла")
                || TranscriptTerms.isCommonRussianWord(stem + "ли") {
                return true
            }
        }
        return false
    }

    private static func isSafeStandardRussianReplacement(
        original: String,
        source: [Token],
        first: [String],
        old: Range<Int>,
        sourceRange: Range<String.Index>,
        corrText: String,
        corrTokens: [Token],
        corrKeys: [String],
        new: Range<Int>,
        evidenceRange: Range<String.Index>,
        candidate: String,
        candidateTokens: [Token],
        candidateSpan: Range<Int>,
        vocabTerms: [String]
    ) -> Bool {
        guard !old.isEmpty, !new.isEmpty,
              allKnownRussianOrHyphenatedGeo(in: original, tokens: source, keys: first, span: old) else {
            return true
        }
        let newWordSpan = wordRange(new, tokens: corrTokens)
        if !vocabTerms.isEmpty,
           matchedVocabularyTerm(for: String(corrText[newWordSpan]), terms: vocabTerms) != nil {
            return true
        }
        let allInLexicon = allKnownRussianOrHyphenatedGeo(in: corrText, tokens: corrTokens, keys: corrKeys, span: new)
        var usedAcronymOrColloquial = false
        if !allInLexicon {
            for offset in 0..<new.count {
                let ni = new.lowerBound + offset
                if allKnownRussianOrHyphenatedGeo(in: corrText, tokens: corrTokens, keys: corrKeys, span: ni..<(ni + 1)) {
                    continue
                }
                let corrSurface = String(corrText[corrTokens[ni].range])
                let candSurface = candidateSpan.count == new.count
                    ? String(candidate[candidateTokens[candidateSpan.lowerBound + offset].range])
                    : corrSurface
                if isUppercaseCyrillicAbbreviation(candSurface) || isUppercaseCyrillicAbbreviation(corrSurface)
                    || isColloquialRussianFormWithKnownRoot(corrKeys[ni]) {
                    usedAcronymOrColloquial = true
                    continue
                }
                return false
            }
        }
        let oldWordSpan = wordRange(old, tokens: source)
        if original[oldWordSpan].contains(",") && !corrText[newWordSpan].contains(",") {
            return false
        }
        if old.count != new.count && original[sourceRange].contains(",") != corrText[evidenceRange].contains(",") {
            return false
        }
        if usedAcronymOrColloquial && old.count <= 2 && new.count == 1 {
            return true
        }
        let oldJoined = first[old].joined()
        let newJoined = corrKeys[new].joined()
        if old.count != new.count || old.count >= 2 || abs(oldJoined.count - newJoined.count) > 2 {
            return RussianLexicon.isAcousticallyCloseRussianSpelling(oldJoined, to: newJoined)
                || islandSoundsCompatible(Array(first[old]), Array(corrKeys[new]))
        }
        return true
    }
    private static let hyphenatedVocalizedFiller = try! NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}])(?:а|э|м|и)(?:[-‐‑](?:а|э|м|и))+(?![\p{L}\p{N}])"#)

    private static let genitivePrepositions: Set<String> = [
        "из", "от", "до", "у", "для", "без", "после", "около", "кроме", "вокруг", "вместо", "внутри"
    ]
    private static let dativePrepositions: Set<String> = ["к", "ко"]
    private static let instrumentalPrepositions: Set<String> = ["над", "под", "перед", "между", "со"]
    private static let prepositionalPrepositions: Set<String> = ["о", "об", "обо", "при"]
    private static let locativePrepositionalModifiers: Set<String> = [
        "этом", "том", "нашем", "вашем", "своем", "новом", "старом", "каждом", "другом",
        "первом", "втором", "третьем", "последнем", "одном", "следующем", "текущем", "прошлом",
        "этой", "той", "нашей", "вашей", "своей", "новой", "старой", "каждой", "другой", "первой", "последней"
    ]

    private static let partitiveGenitiveForms: Set<String> = [
        "толку", "виду", "разу", "ходу", "дому", "лесу", "боку", "полу", "роду", "веку",
        "снегу", "дыму", "шуму", "страху", "голоду", "холоду", "чаю", "сахару", "народу",
        "спросу", "износу", "отбою"
    ]

    private static let speechQuotingVerbs: Set<String> = [
        "сказать", "сказал", "сказала", "сказали", "скажи", "скажите", "скажу", "скажем",
        "говорить", "говорил", "говорила", "говорили", "говорим", "говорю",
        "ответить", "ответил", "ответила", "ответили", "отвечу", "ответим"
    ]

    private static func isZeroEndingGenitivePlural(_ word: String) -> Bool {
        word.count >= 3 && TranscriptTerms.isCommonRussianWord(word)
            && TranscriptTerms.isCommonRussianWord(word + "а")
            && (TranscriptTerms.isCommonRussianWord(word + "ой") || TranscriptTerms.isCommonRussianWord(word + "ей"))
            && !TranscriptTerms.isCommonRussianWord(word + "ом")
            && !TranscriptTerms.isCommonRussianWord(word + "ем")
    }

    private static func isFeminineFirstDeclensionNominative(_ word: String) -> Bool {
        guard word.count >= 4, word.hasSuffix("а") || word.hasSuffix("я") else { return false }
        let stem = String(word.dropLast())
        return (TranscriptTerms.isCommonRussianWord(stem + "ой") || TranscriptTerms.isCommonRussianWord(stem + "ей"))
            && !TranscriptTerms.isCommonRussianWord(stem + "ом")
            && !TranscriptTerms.isCommonRussianWord(stem + "ем")
    }

    private static let existentialNetMarkers: Set<String> = [
        "пока", "больше", "еще", "уже", "вообще", "совсем", "сейчас", "теперь",
        "тоже", "просто", "точно", "здесь", "тут", "там", "давно", "сегодня"
    ]

    private static func matchesCase(_ word: String, caseName: String) -> Bool {
        switch caseName {
        case "gen":
            let hasGenitiveEnding = ((word.hasSuffix("а") || word.hasSuffix("я")) && !isFeminineFirstDeclensionNominative(word))
                || ["ы", "и", "ов", "ев", "ей", "ого", "его", "ой", "ых", "их"].contains { word.hasSuffix($0) }
            return partitiveGenitiveForms.contains(word)
                || hasGenitiveEnding
                || isZeroEndingGenitivePlural(word)
        case "dat":
            return ["у", "ю", "е", "и", "ам", "ям", "ому", "ему", "ой", "ей", "ым", "им"].contains { word.hasSuffix($0) }
        case "ins":
            return ["ом", "ем", "ой", "ей", "ою", "ею", "ью", "ами", "ями", "ым", "им", "ыми", "ими"].contains { word.hasSuffix($0) }
        case "prep":
            return ["е", "и", "ах", "ях", "ом", "ем", "ой", "ей", "ых", "их"].contains { word.hasSuffix($0) }
        default:
            return false
        }
    }

    private static func governedExistentialNet(before index: Int, in words: [String],
                                               original: String, source: [Token]) -> Bool {
        func isHorizontalGap(_ i: Int) -> Bool {
            let g = original[source[i].range.upperBound..<source[i + 1].range.lowerBound]
            return !g.isEmpty && g.allSatisfy { $0.isWhitespace && !$0.isNewline }
        }
        for netIdx in [index - 1, index - 2] where netIdx >= 0 && words[netIdx] == "нет" {
            if netIdx == index - 2 {
                let mid = words[index - 1]
                guard mid.count >= 4,
                      ["ого", "его", "ой", "ей", "ых", "их"].contains(where: { mid.hasSuffix($0) }),
                      matchesCase(mid, caseName: "gen") else { continue }
            }
            guard (netIdx..<index).allSatisfy(isHorizontalGap) else { continue }
            let hasUContext = netIdx >= 2 && words[netIdx - 2] == "у"
                && isHorizontalGap(netIdx - 2) && isHorizontalGap(netIdx - 1)
            let hasMarkerContext = netIdx >= 1 && existentialNetMarkers.contains(words[netIdx - 1])
                && isHorizontalGap(netIdx - 1)
            guard hasUContext || hasMarkerContext else { continue }
            if netIdx > 0, isHorizontalGap(netIdx - 1), speechQuotingVerbs.contains(words[netIdx - 1]) {
                continue
            }
            return true
        }
        return false
    }

    private static func governedCase(before index: Int, in words: [String]) -> String? {
        guard index > 0 else { return nil }
        let prev = words[index - 1]
        if genitivePrepositions.contains(prev) { return "gen" }
        if dativePrepositions.contains(prev) { return "dat" }
        if instrumentalPrepositions.contains(prev) { return "ins" }
        if prepositionalPrepositions.contains(prev) { return "prep" }
        if index >= 2 {
            let prep = words[index - 2]
            if genitivePrepositions.contains(prep) { return "gen" }
            if dativePrepositions.contains(prep) { return "dat" }
            if instrumentalPrepositions.contains(prep) { return "ins" }
            if prepositionalPrepositions.contains(prep) { return "prep" }
            if (prep == "в" || prep == "во" || prep == "на") && locativePrepositionalModifiers.contains(prev) {
                return "prep"
            }
        }
        return nil
    }

    private static func shareRussianStem(_ a: String, _ b: String) -> Bool {
        let minLen = min(a.count, b.count)
        guard minLen >= 4, abs(a.count - b.count) <= 3 else { return false }
        let prefix = zip(a, b).prefix { $0 == $1 }.count
        return prefix >= max(4, minLen - 3)
    }

    private static let dativeAfterPo = ["ому", "ему", "ам", "ям", "у", "ю"]
    private static let obliqueAfterPo = ["ого", "его", "ом", "ем", "ой", "ей"]
    private static let instrumentalAfterS = ["ами", "ями", "ом", "ем", "ой", "ей"]
    private static let dativeEndings = ["ому", "ему", "ам", "ям", "у", "ю"]
    private static let nonDativeEndings = ["ого", "его", "ом", "ем", "ами", "ями"]
    private static let genitiveEndings = ["ого", "его", "ых", "их", "ов", "ев", "а", "я", "ы", "и"]
    private static let nonGenitiveEndings = ["ому", "ему", "ым", "им", "ам", "ям", "ами", "ями", "ах", "ях", "ом", "ем", "е"]
    private static let numberStemContinuations: Set<String> = ["", "ь", "н", "ат", "ят", "ов", "ер", "сот"]

    /// Both spellings must be attested word forms with the same stem. The
    /// feminine endings -ой and -ей can themselves be dative on adjectives.
    private static func prefersGovernedForm(_ first: String, over second: String, after preposition: String) -> Bool {
        let preferredEndings: [String]
        let otherEndings: [String]
        switch preposition {
        case "по":
            preferredEndings = dativeAfterPo
            otherEndings = obliqueAfterPo
        case "с":
            preferredEndings = instrumentalAfterS
            otherEndings = ["е"]
        case let preposition where dativePrepositions.contains(preposition):
            preferredEndings = dativeEndings
            otherEndings = nonDativeEndings
        default:
            guard genitivePrepositions.contains(preposition) else { return false }
            preferredEndings = genitiveEndings
            otherEndings = nonGenitiveEndings
        }
        for ending in preferredEndings where first.hasSuffix(ending) {
            let stem = String(first.dropLast(ending.count))
            guard stem.count >= 3 else { continue }
            for other in otherEndings where second == stem + other {
                var feminineNoun = false
                if preposition == "по", other == "ой" || other == "ей" {
                    // Ordinary adjectives with this ending already fit "по".
                    // A noun such as семья can instead have семьям/семьёй.
                    let nominative = other == "ой" ? "а" : "я"
                    guard ending == "ам" || ending == "ям",
                          TranscriptTerms.isCommonRussianWord(stem + nominative) else { continue }
                    feminineNoun = true
                }
                // A cut may conservatively treat старый as a numeral based on
                // «ста». In attested inflections, check the entire shared stem.
                // A feminine noun paradigm also rules out a bare cardinal
                // prefix, but not quantitative nouns such as сотня.
                guard !numberWordStems.contains(where: { number in
                    stem.hasPrefix(number)
                        && numberStemContinuations.contains(String(stem.dropFirst(number.count)))
                        && (!feminineNoun || number != stem || ["тысяч", "половин"].contains(number))
                }) else { continue }
                return true
            }
        }
        return false
    }

    private static let indefiniteBases: Set<String> = [
        "почему", "зачем", "отчего", "кто", "кого", "кому", "кем", "куда", "откуда", "когда",
        "какой", "какая", "какое", "какие", "какого", "какому", "каким", "каком", "какую", "каких", "какими",
        "чей", "чья", "чье", "чьи"
    ]
    private static let ambiguousIndefiniteBases: Set<String> = ["что", "как", "где"]

    private static func isIndefinitePair(base: String, particle: String) -> Bool {
        if particle == "то" { return indefiniteBases.contains(base) }
        return (particle == "либо" || particle == "нибудь")
            && (indefiniteBases.contains(base) || ambiguousIndefiniteBases.contains(base))
    }

    private static func matchCase(_ replacement: String, like source: String) -> String {
        guard let first = replacement.first else { return replacement }
        if source.first?.isUppercase == true {
            return first.uppercased() + replacement.dropFirst()
        }
        return replacement.lowercased()
    }

    /// Resolve clear local disagreements between Parakeet (`original`) and GigaAM
    /// (`corroboration`) strictly from already-heard forms — vocalized hesitations,
    /// Russian preposition-case inflections, valid-vs-garbled endings, and
    /// unambiguous spellings of particles and conjunctions.
    static func resolveLocalDisagreements(original: String, corroboration: String,
                                          vocabulary: String,
                                          allowSlavicBareK: Bool = true) -> LocalDisagreementResolution {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else {
            return LocalDisagreementResolution(text: original, fullyResolved: false, localEdits: 0)
        }
        let cleanedCorroboration = hyphenatedVocalizedFiller.stringByReplacingMatches(
            in: corroboration, range: NSRange(corroboration.startIndex..., in: corroboration), withTemplate: " ")
        let source = tokens(original)
        let evidence = tokens(cleanedCorroboration)
        let first = source.map(\.key), rawHeard = evidence.map(\.key)
        let firstNonDigits = first.filter { !$0.utf8.allSatisfy { (48...57).contains($0) } && $0 != "%" && $0 != "$" }
        let heardNonDigits = rawHeard.filter { !$0.utf8.allSatisfy { (48...57).contains($0) } && $0 != "%" && $0 != "$" }
        guard !first.isEmpty, !rawHeard.isEmpty,
              !firstNonDigits.isEmpty, !heardNonDigits.isEmpty,
              firstNonDigits.filter(isRussian).count * 2 > firstNonDigits.count,
              heardNonDigits.filter(isRussian).count * 2 > heardNonDigits.count else {
            return LocalDisagreementResolution(text: original, fullyResolved: false, localEdits: 0)
        }
        let heard = alignmentKeys(in: cleanedCorroboration, tokens: evidence, written: Set(first.filter(isLongLatinWord)))
        let corroborationHasHyphen = cleanedCorroboration.contains(where: "-‐‑".contains)
        if first == heard && !corroborationHasHyphen {
            return LocalDisagreementResolution(text: original, fullyResolved: true, localEdits: 0)
        }
        let protected = protectedWords(in: first, vocabulary: vocabulary)
        let protectedEvidence = first == heard ? protected : protectedWords(in: heard, vocabulary: vocabulary)
        let paired: [(Int, Int)]
        if first == heard {
            paired = first.indices.map { ($0, $0) }
        } else {
            let diff = heard.difference(from: first)
            let removed = Set(diff.removals.compactMap { if case .remove(let i, _, _) = $0 { return i }; return nil })
            let inserted = Set(diff.insertions.compactMap { if case .insert(let i, _, _) = $0 { return i }; return nil })
            paired = Array(zip(first.indices.filter { !removed.contains($0) },
                               heard.indices.filter { !inserted.contains($0) }))
        }
        guard !paired.isEmpty else {
            return LocalDisagreementResolution(text: original, fullyResolved: false, localEdits: 0)
        }
        let edges = [(-1, -1)] + paired + [(first.count, heard.count)]
        var edits: [(Range<String.Index>, String)] = []
        var allResolved = true
        let hyphens = "-‐‑"

        if corroborationHasHyphen {
            var editedUpper = original.startIndex
            let unambiguousHyphenated: Set<String> = ["из-за", "из-под", "из-подо", "все-таки"]
            for (idx, pair) in paired.enumerated() {
                if idx + 2 < paired.count {
                    let p1 = paired[idx + 1], p2 = paired[idx + 2]
                    if p1.0 == pair.0 + 1, p1.1 == pair.1 + 1,
                       p2.0 == pair.0 + 2, p2.1 == pair.1 + 2 {
                        let oldG1 = source[pair.0].range.upperBound..<source[p1.0].range.lowerBound
                        let oldG2 = source[p1.0].range.upperBound..<source[p2.0].range.lowerBound
                        let newG1 = evidence[pair.1].range.upperBound..<evidence[p1.1].range.lowerBound
                        let newG2 = evidence[p1.1].range.upperBound..<evidence[p2.1].range.lowerBound
                        if !oldG1.isEmpty, !oldG2.isEmpty,
                           original[oldG1].allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                           original[oldG2].allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                           cleanedCorroboration[newG1].count == 1, cleanedCorroboration[newG2].count == 1,
                           cleanedCorroboration[newG1].first.map(hyphens.contains) == true,
                           cleanedCorroboration[newG2].first.map(hyphens.contains) == true {
                            let oldSpan = pair.0..<(p2.0 + 1), newSpan = pair.1..<(p2.1 + 1)
                            let oldRange = wordRange(oldSpan, tokens: source)
                            let newRange = wordRange(newSpan, tokens: evidence)
                            let hyphenJoined = [heard[pair.1], heard[p1.1], heard[p2.1]].joined(separator: "-")
                            if oldRange.lowerBound >= editedUpper,
                               !protected.contains(where: { $0.overlaps(oldSpan) }),
                               !protectedEvidence.contains(where: { $0.overlaps(newSpan) }),
                               !intersectsLiteral(oldRange, in: original),
                               !intersectsLiteral(newRange, in: cleanedCorroboration),
                               !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(original),
                               hasAttestedRussianContext(first: first, excluding: oldSpan),
                               let geo = RussianGeoLexicon.canonicalForm(for: hyphenJoined),
                               String(original[oldRange]) != geo {
                                edits.append((oldRange, geo))
                                editedUpper = oldRange.upperBound
                                continue
                            }
                        }
                    }
                }
                guard idx + 1 < paired.count else { continue }
                let left = pair, right = paired[idx + 1]
                guard right.0 == left.0 + 1, right.1 == left.1 + 1 else { continue }
                let oldGap = source[left.0].range.upperBound..<source[right.0].range.lowerBound
                let newGap = evidence[left.1].range.upperBound..<evidence[right.1].range.lowerBound
                guard !oldGap.isEmpty, original[oldGap].allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                      cleanedCorroboration[newGap].count == 1,
                      cleanedCorroboration[newGap].first.map(hyphens.contains) == true else { continue }
                let old = left.0..<(right.0 + 1), new = left.1..<(right.1 + 1)
                let oldRange = wordRange(old, tokens: source)
                let newRange = wordRange(new, tokens: evidence)
                guard oldRange.lowerBound >= editedUpper,
                      !protected.contains(where: { $0.overlaps(old) }),
                      !protectedEvidence.contains(where: { $0.overlaps(new) }),
                      !intersectsLiteral(oldRange, in: original),
                      !intersectsLiteral(newRange, in: cleanedCorroboration) else { continue }
                if isIndefinitePair(base: first[left.0], particle: first[right.0]) {
                    edits.append((oldGap, "-"))
                    editedUpper = oldRange.upperBound
                    continue
                }
                let hyphenJoined = heard[left.1] + "-" + heard[right.1]
                guard !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(original),
                      hasAttestedRussianContext(first: first, excluding: old) else { continue }
                if let geo = RussianGeoLexicon.canonicalForm(for: hyphenJoined),
                   String(original[oldRange]) != geo {
                    edits.append((oldRange, geo))
                    editedUpper = oldRange.upperBound
                } else if unambiguousHyphenated.contains(hyphenJoined) {
                    edits.append((oldGap, "-"))
                    editedUpper = oldRange.upperBound
                }
            }
        }

        for (left, right) in zip(edges, edges.dropFirst()) {
            let old = (left.0 + 1)..<right.0
            let new = (left.1 + 1)..<right.1
            if old.isEmpty && new.isEmpty { continue }

            // Case A: pure vocalized filler or edge/intro non-substantive filler particle.
            let isLeadingEdge = left.0 == -1 && left.1 == -1
            let isTrailingEdge = right.0 == first.count && right.1 == heard.count
            func isEdgeOrIntroSlice(_ slice: ArraySlice<String>, tokensList: [Token], textRef: String,
                                    leftTokenIdx: Int, rightTokenIdx: Int, atTurnEdge: Bool) -> Bool {
                guard !slice.isEmpty, slice.allSatisfy({ introEdgeFillerTokens.contains($0) }) else { return false }
                if slice.allSatisfy({ vocalizedFillerTokens.contains($0) || $0 == "угу" || $0 == "ага" }) {
                    return true
                }
                guard slice.count <= 2 else { return false }
                if atTurnEdge { return true }
                if leftTokenIdx >= 0, rightTokenIdx < tokensList.count {
                    let between = textRef[tokensList[leftTokenIdx].range.upperBound..<tokensList[rightTokenIdx].range.lowerBound]
                    if between.contains(where: { ".!?…\n\r".contains($0) }) { return true }
                }
                return false
            }
            if old.isEmpty {
                let protectedHit = protectedEvidence.contains(where: { $0.overlaps(new) })
                let gapValid = !protectedHit && isEdgeOrIntroSlice(
                    heard[new], tokensList: source, textRef: original,
                    leftTokenIdx: left.0, rightTokenIdx: right.0,
                    atTurnEdge: isLeadingEdge || isTrailingEdge
                )
                if gapValid { continue }
                allResolved = false
                continue
            }
            if new.isEmpty {
                let oldRange = wordRange(old, tokens: source)
                let protectedHit = protected.contains(where: { $0.overlaps(old) })
                    || intersectsLiteral(oldRange, in: original)
                let gapValid = !protectedHit && isEdgeOrIntroSlice(
                    first[old], tokensList: evidence, textRef: cleanedCorroboration,
                    leftTokenIdx: left.1, rightTokenIdx: right.1,
                    atTurnEdge: isLeadingEdge || isTrailingEdge
                )
                if gapValid { continue }
                allResolved = false
                continue
            }

            let oldRange = wordRange(old, tokens: source)
            let newRange = wordRange(new, tokens: evidence)
            let oldProtected = protected.contains(where: { $0.overlaps(old) })
            let newProtected = protectedEvidence.contains(where: { $0.overlaps(new) })

            if (isLeadingEdge || isTrailingEdge),
               !oldProtected, !newProtected,
               !intersectsLiteral(oldRange, in: original),
               !intersectsLiteral(newRange, in: cleanedCorroboration),
               old.count <= 2, new.count <= 2,
               first[old].allSatisfy(introEdgeFillerTokens.contains),
               heard[new].allSatisfy(introEdgeFillerTokens.contains) {
                continue
            }

            // Equivalent spoken vs numeric magnitudes already verified by RecognitionNumberMagnitude.
            if !oldProtected, !newProtected,
               !intersectsLiteral(oldRange, in: original),
               !intersectsLiteral(newRange, in: cleanedCorroboration) {
                if (1...2).contains(old.count),
                   isEquivalentSpokenNumber(digitTokens: source[old], in: original, spokenWords: heard[new]) {
                    continue
                }
                if (1...2).contains(new.count),
                   isEquivalentSpokenNumber(digitTokens: evidence[new], in: cleanedCorroboration, spokenWords: first[old]) {
                    continue
                }
            }

            // Guard protected spans and literals.
            guard !intersectsLiteral(oldRange, in: original),
                  !intersectsLiteral(newRange, in: cleanedCorroboration),
                  canChange(first, range: old, protected: protected) else {
                allResolved = false
                continue
            }

            // Case B: чтобы/что бы, тоже/то же, также/так же.
            let oldSlice = Array(first[old]), newSlice = Array(heard[new])
            let nextWord = old.upperBound < first.count ? first[old.upperBound] : ""
            if (oldSlice == ["чтобы"] && newSlice == ["что", "бы"]) || (oldSlice == ["что", "бы"] && newSlice == ["чтобы"]) {
                let separate = ["ни", "было", "случилось", "нибудь", "там"].contains(nextWord)
                let want = separate ? "что бы" : "чтобы"
                if oldSlice.joined(separator: " ") != want {
                    edits.append((oldRange, matchCase(want, like: String(original[oldRange]))))
                }
                continue
            }
            if (oldSlice == ["тоже"] && newSlice == ["то", "же"]) || (oldSlice == ["то", "же"] && newSlice == ["тоже"]) {
                let separate = ["самое", "самый", "самая", "самые", "самым", "самой"].contains(nextWord)
                let want = separate ? "то же" : "тоже"
                if oldSlice.joined(separator: " ") != want {
                    edits.append((oldRange, matchCase(want, like: String(original[oldRange]))))
                }
                continue
            }
            if (oldSlice == ["также"] && newSlice == ["так", "же"]) || (oldSlice == ["так", "же"] && newSlice == ["также"]) {
                let separate = nextWord == "как"
                let want = separate ? "так же" : "также"
                if oldSlice.joined(separator: " ") != want {
                    edits.append((oldRange, matchCase(want, like: String(original[oldRange]))))
                }
                continue
            }

            // Case B2: split / fused Russian word or compound city (1..3 tokens, old.count != new.count).
            if old.count != new.count, (1...3).contains(old.count), (1...3).contains(new.count),
               !protectedEvidence.contains(where: { $0.overlaps(new) }),
               !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(original),
               !first[old].contains(where: { isNumberWord($0) || $0.contains(where: \.isNumber) || isSensitiveAtCut($0) }),
               heard[new].allSatisfy({
                   isReplaceable($0) && !affirmations.contains($0)
                       && !meaningMarkers.contains($0) && !isNumberWord($0) && !$0.contains(where: \.isNumber)
               }),
               original[oldRange].allSatisfy({ $0.isLetter || $0.isWhitespace || "-‐‑".contains($0) }),
               hasAttestedRussianContext(first: first, excluding: old) {
                let oldSurface = String(original[oldRange])
                let newSurface = String(cleanedCorroboration[newRange])
                let joinedOld = first[old].joined()
                let heardHyphen = heard[new].joined(separator: "-")
                let heardSpace = heard[new].joined(separator: " ")
                let heardFused = heard[new].joined()
                if isSafeOOVReplacementTarget(oldSurface, oldKey: joinedOld, vocabulary: vocabulary) {
                    if let geo = RussianGeoLexicon.canonicalForm(for: heardHyphen)
                        ?? RussianGeoLexicon.canonicalForm(for: heardSpace)
                        ?? (new.count == 1 ? RussianGeoLexicon.canonicalForm(for: heardFused) : nil),
                       !first[old].allSatisfy(RussianLexicon.isKnownRussianWord)
                        || RussianGeoLexicon.canonicalForm(for: first[old].joined(separator: " ")) == geo
                        || RussianGeoLexicon.canonicalForm(for: joinedOld) == geo,
                       oldSurface != geo,
                       RussianLexicon.isAcousticallyCloseRussianSpelling(joinedOld, to: heardFused) {
                        edits.append((oldRange, geo))
                        continue
                    }
                    let oldAllKnown = first[old].allSatisfy(RussianLexicon.isKnownRussianWord)
                    if new.count >= 2,
                       cleanedCorroboration[newRange].contains(where: hyphens.contains),
                       TranscriptTerms.isCommonRussianWord(heardHyphen),
                       !oldAllKnown || ["из-за", "из-под", "из-подо", "все-таки", "как-нибудь", "что-нибудь", "где-нибудь", "кто-нибудь"].contains(heardHyphen),
                       RussianLexicon.isAcousticallyCloseRussianSpelling(joinedOld, to: heardFused),
                       preservesYo(from: oldSurface, in: newSurface) {
                        edits.append((oldRange, matchCase(newSurface, like: oldSurface)))
                        continue
                    }
                    if new.count == 1,
                       TranscriptTerms.isCommonRussianWord(heardFused),
                       !oldAllKnown,
                       RussianLexicon.isAcousticallyCloseRussianSpelling(joinedOld, to: heardFused),
                       preservesYo(from: oldSurface, in: newSurface) {
                        edits.append((oldRange, matchCase(newSurface, like: oldSurface)))
                        continue
                    }
                    if old.count == 1, new.count >= 2,
                       !RussianLexicon.isKnownRussianWord(first[old.lowerBound]),
                       heard[new].allSatisfy({ TranscriptTerms.isCommonRussianWord($0) || AbbreviationFamilies.isRussianFunctionWord($0) }),
                       RussianLexicon.isAcousticallyCloseRussianSpelling(joinedOld, to: heardFused),
                       preservesYo(from: oldSurface, in: newSurface) {
                        edits.append((oldRange, matchCase(newSurface, like: oldSurface)))
                        continue
                    }
                }
            }

            // Case C: single-word same-stem Russian inflection / preposition-case disambiguation.
            if old.count == 1, new.count == 1 {
                let oldWord = first[old.lowerBound], newWord = heard[new.lowerBound]
                guard isReplaceable(oldWord), isReplaceable(newWord),
                      !affirmations.contains(oldWord), !affirmations.contains(newWord) else {
                    allResolved = false
                    continue
                }
                let oldSurface = String(original[oldRange])
                let newSurface = String(cleanedCorroboration[newRange])
                func yoSafeReplacement(from oldSurface: String, to newSurface: String) -> String? {
                    let restored = restoringYo(from: oldSurface, into: newSurface)
                    guard preservesYo(from: oldSurface, in: restored) else { return nil }
                    return matchCase(restored, like: oldSurface)
                }
                let oldValid = TranscriptTerms.isCommonRussianWord(oldWord)
                let newValid = TranscriptTerms.isCommonRussianWord(newWord)
                if oldValid, newValid, left.0 >= 0, left.1 >= 0,
                   ["по", "с"].contains(first[left.0]) || dativePrepositions.contains(first[left.0])
                    || genitivePrepositions.contains(first[left.0]),
                   original[oldRange].first?.isUppercase == false, cleanedCorroboration[newRange].first?.isUppercase == false,
                   !protectedEvidence.contains(where: { $0.overlaps(new) }) {
                    let oldGap = original[source[left.0].range.upperBound..<oldRange.lowerBound]
                    let newGap = cleanedCorroboration[evidence[left.1].range.upperBound..<newRange.lowerBound]
                    if [oldGap, newGap].allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isWhitespace && !$0.isNewline } }) {
                        let preposition = first[left.0]
                        if prefersGovernedForm(newWord, over: oldWord, after: preposition) {
                            if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                                edits.append((oldRange, replacement))
                            } else {
                                allResolved = false
                            }
                            continue
                        }
                        if prefersGovernedForm(oldWord, over: newWord, after: preposition) { continue }
                    }
                }
                // Compound city missing hyphen where first part matched (e.g. "Улан уде" -> "Улан-Удэ").
                if left.0 >= 0, left.1 >= 0, first[left.0] == heard[left.1],
                   original[source[left.0].range.upperBound..<oldRange.lowerBound].allSatisfy({ ($0.isWhitespace && !$0.isNewline) || hyphens.contains($0) }),
                   cleanedCorroboration[evidence[left.1].range.upperBound..<newRange.lowerBound].contains(where: hyphens.contains),
                   let geo = RussianGeoLexicon.canonicalForm(for: heard[left.1] + "-" + newWord),
                   !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(original),
                   hasAttestedRussianContext(first: first, excluding: left.0..<(old.upperBound)),
                   !protected.contains(where: { $0.overlaps(left.0..<(old.upperBound)) }),
                   !protectedEvidence.contains(where: { $0.overlaps(left.1..<(new.upperBound)) }) {
                    let combinedOldRange = source[left.0].range.lowerBound..<oldRange.upperBound
                    if !intersectsLiteral(combinedOldRange, in: original),
                       !edits.contains(where: { $0.0.overlaps(combinedOldRange) }),
                       RussianLexicon.isAcousticallyCloseRussianSpelling(first[left.0] + oldWord, to: heard[left.1] + newWord) {
                        edits.append((combinedOldRange, geo))
                        continue
                    }
                }
                // Single-word OOV garble -> GigaAM valid Russian word or city.
                if oldSurface != oldSurface.uppercased(),
                   !RussianLexicon.isKnownRussianWord(oldSurface),
                   !RussianLexicon.isKnownRussianWord(oldWord),
                   RussianLexicon.isCommonOrGeoWord(newWord),
                   !isSensitiveAtCut(oldWord),
                   !meaningMarkers.contains(newWord),
                   !isNumberWord(newWord),
                   !newWord.contains(where: \.isNumber),
                   !protectedEvidence.contains(where: { $0.overlaps(new) }),
                   RussianLexicon.isAcousticallyCloseRussianSpelling(oldWord, to: newWord),
                   !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(original),
                   hasAttestedRussianContext(first: first, excluding: old),
                   isSafeOOVReplacementTarget(oldSurface, oldKey: oldWord, vocabulary: vocabulary),
                   !(oldSurface.first?.isUppercase == true && old.lowerBound > 0
                        && !RussianGeoLexicon.isKnownGeoForm(newWord)
                        && TranscriptTerms.hasRussianSurnameEnding(oldWord)) {
                    if RussianGeoLexicon.isKnownGeoForm(newWord) {
                        let canonicalCity = RussianGeoLexicon.canonicalForm(for: newWord) ?? newSurface
                        edits.append((oldRange, canonicalCity))
                        continue
                    }
                    if preservesYo(from: oldSurface, in: newSurface) {
                        edits.append((oldRange, matchCase(newSurface, like: oldSurface)))
                        continue
                    }
                }
                guard !isSensitiveAtCut(oldWord), !isSensitiveAtCut(newWord), shareRussianStem(oldWord, newWord) else {
                    allResolved = false
                    continue
                }
                if let governed = governedCase(before: old.lowerBound, in: first) {
                    let oldFits = oldValid && matchesCase(oldWord, caseName: governed)
                    let newFits = newValid && matchesCase(newWord, caseName: governed)
                    if oldFits != newFits {
                        if newFits {
                            if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                                edits.append((oldRange, replacement))
                            } else {
                                allResolved = false
                            }
                        }
                        continue
                    }
                }
                if oldValid, newValid,
                   original[oldRange].first?.isUppercase == false, cleanedCorroboration[newRange].first?.isUppercase == false,
                   !protectedEvidence.contains(where: { $0.overlaps(new) }),
                   governedExistentialNet(before: old.lowerBound, in: first, original: original, source: source),
                   governedExistentialNet(before: new.lowerBound, in: heard, original: cleanedCorroboration, source: evidence) {
                    let oldFits = matchesCase(oldWord, caseName: "gen")
                    let newFits = matchesCase(newWord, caseName: "gen")
                    if oldFits != newFits {
                        if newFits {
                            if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                                edits.append((oldRange, replacement))
                            } else {
                                allResolved = false
                            }
                        }
                        continue
                    }
                }
                if oldValid != newValid {
                    let otherRussian = first.enumerated()
                        .filter { $0.offset != old.lowerBound && isRussian($0.element) }
                        .map(\.element)
                    let attestedOtherRussian = otherRussian.filter {
                        TranscriptTerms.isCommonRussianWord($0)
                            || AbbreviationFamilies.isRussianFunctionWord($0)
                            || TranscriptTerms.isKnownEntityForm($0)
                    }.count
                    let hasAttestedRussianContext = otherRussian.count >= 3
                        && attestedOtherRussian * 5 >= otherRussian.count * 4
                    let slavicBareK = allowSlavicBareK
                        && hasAttestedRussianContext
                        && original[oldRange].first?.isUppercase == false
                        && cleanedCorroboration[newRange].first?.isUppercase == false
                        && !protectedEvidence.contains(where: { $0.overlaps(new) })
                        && (newValid
                            ? ParakeetRecognitionPolicy.isSlavicBareKIntrusion(oldWord, russianReplacement: newWord)
                            : ParakeetRecognitionPolicy.isSlavicBareKIntrusion(newWord, russianReplacement: oldWord))
                    if SpokenVocabulary.distance(oldWord, newWord) <= 1 || slavicBareK {
                        if newValid {
                            if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                                edits.append((oldRange, replacement))
                            } else {
                                allResolved = false
                            }
                        }
                        continue
                    }
                }
                // -ть vs -ться before a clear direct accusative object (e.g. "сделать задачу" vs "сделаться задачу").
                let oldIsPlainInf = oldWord.hasSuffix("ть") && newWord == oldWord + "ся"
                let newIsPlainInf = newWord.hasSuffix("ть") && oldWord == newWord + "ся"
                if (oldIsPlainInf || newIsPlainInf), oldValid, newValid,
                   nextWord.count >= 4, (nextWord.hasSuffix("у") || nextWord.hasSuffix("ю")),
                   TranscriptTerms.isCommonRussianWord(nextWord),
                   !AbbreviationFamilies.isRussianFunctionWord(nextWord) {
                    if newIsPlainInf {
                        if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                            edits.append((oldRange, replacement))
                        } else {
                            allResolved = false
                        }
                    }
                    continue
                }
                // -тся vs -ться homophones disambiguated by an immediately preceding
                // infinitive marker or 3rd-person subject without intervening punctuation.
                let oldIsTsa = oldWord.hasSuffix("тся") && !oldWord.hasSuffix("ться") && newWord == String(oldWord.dropLast(3)) + "ться"
                let newIsTsa = newWord.hasSuffix("тся") && !newWord.hasSuffix("ться") && oldWord == String(newWord.dropLast(3)) + "ться"
                if (oldIsTsa || newIsTsa), oldValid, newValid, old.lowerBound > 0 {
                    let gap = original[source[old.lowerBound - 1].range.upperBound..<source[old.lowerBound].range.lowerBound]
                    if gap.allSatisfy(\.isWhitespace) {
                        let prevWord = first[old.lowerBound - 1]
                        if Self.infinitiveMarkers.contains(prevWord) {
                            if oldIsTsa {
                                if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                                    edits.append((oldRange, replacement))
                                } else {
                                    allResolved = false
                                }
                            }
                            continue
                        }
                        if Self.thirdPersonSubjects.contains(prevWord) {
                            if newIsTsa {
                                if let replacement = yoSafeReplacement(from: oldSurface, to: newSurface) {
                                    edits.append((oldRange, replacement))
                                } else {
                                    allResolved = false
                                }
                            }
                            continue
                        }
                    }
                }
            }
            allResolved = false
        }

        if edits.isEmpty {
            return LocalDisagreementResolution(text: original, fullyResolved: allResolved, localEdits: 0)
        }
        let revised = NSMutableString(string: original)
        for (range, replacement) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            revised.replaceCharacters(in: NSRange(range, in: original), with: replacement)
        }
        return LocalDisagreementResolution(text: revised as String, fullyResolved: allResolved, localEdits: edits.count)
    }

    private static let infinitiveMarkers: Set<String> = [
        "нужно", "надо", "можно", "нельзя", "пора", "давайте",
        "буду", "будем", "будет", "будут", "хочу", "хотим",
        "должен", "должна", "должно", "должны"
    ]
    private static let thirdPersonSubjects: Set<String> = [
        "он", "она", "оно", "они", "который", "которая", "которое", "которые"
    ]

    private enum CrossScriptAnchors {
        case interior(left: [String], right: [String])
        case leading(right: [String])
        case trailing(left: [String])

        private func occurrences(of anchor: [String], in words: [String]) -> [Int] {
            guard words.count >= anchor.count else { return [] }
            return (0...(words.count - anchor.count)).filter { words[$0...].starts(with: anchor) }
        }

        func uniqueSpan(in words: [String]) -> Range<Int>? {
            switch self {
            case let .leading(right):
                let matches = occurrences(of: right, in: words)
                guard matches.count == 1, let end = matches.first, (1...2).contains(end) else { return nil }
                return 0..<end
            case let .trailing(left):
                let matches = occurrences(of: left, in: words)
                guard matches.count == 1, let match = matches.first else { return nil }
                let start = match + left.count
                guard (1...2).contains(words.count - start) else { return nil }
                return start..<words.count
            case let .interior(left, right):
                var found: Range<Int>?
                for index in occurrences(of: left, in: words) {
                    let start = index + left.count
                    for width in 1...2 {
                        let end = start + width
                        guard end + right.count <= words.count else { break }
                        if words[end...].starts(with: right) {
                            guard found == nil else { return nil }
                            found = start..<end
                        }
                    }
                }
                return found
            }
        }

        var isEdge: Bool {
            if case .interior = self { return false }
            return true
        }
    }

    private struct CrossScriptSite {
        let anchors: CrossScriptAnchors
        let source: Range<String.Index>
        let evidence: Range<String.Index>
        let needsCuratedSpelling: Bool
    }

    private static let colloquialTechnologyForms: Set<String> = [
        "кубер", "кубера", "куберу", "кубером", "кубере",
        "телега", "телеги", "телеге", "телегу", "телегой",
        "зум", "зума", "зуму", "зумом", "зуме",
        "прод", "прода", "проду", "продом", "проде",
        "деплой", "деплоя", "деплою", "деплоем", "деплое",
        "бэкенд", "бэкенда", "бэкенду", "бэкендом", "бэкенде", "бэкенды", "бэкендов",
        "бекенд", "бекенда", "бекенду", "бекендом", "бекенде",
        "фронтенд", "фронтенда", "фронтенду", "фронтендом", "фронтенде",
        "фронт", "фронта", "фронту", "фронтом", "фронте",
        "фича", "фичи", "фиче", "фичу", "фичей", "фич", "фичам", "фичами", "фичах",
        "баг", "бага", "багу", "багом", "баге", "баги", "багов", "багам", "багами", "багах", "багой",
        "таск", "таска", "таски", "таске", "таску", "таской", "таском", "тасков", "таскам", "тасками", "тасках",
        "дейлик", "дейлика", "дейлику", "дейликом", "дейлике", "дейлики", "дейликов",
        "стендап", "стендапа", "стендапу", "стендапом", "стендапе", "стендапы", "стендапов",
        "ретро",
        "синк", "синка", "синку", "синком", "синке", "синки", "синков",
        "репа", "репы", "репе", "репу", "репой",
        "бранч", "бранча", "бранчу", "бранчем", "бранче", "бранчи",
        "коммит", "коммита", "коммиту", "коммитом", "коммите", "коммиты", "коммитов",
        "хотфикс", "хотфикса", "хотфиксу", "хотфиксом", "хотфиксе", "хотфиксы",
        "стейджинг", "стейджинга", "стейджингу", "стейджингом", "стейджинге",
        "бэклог", "бэклога", "бэклогу", "бэклогом", "бэклоге"
    ]

    private static let unambiguousRussianEndings = [
        "ами", "ями", "ого", "его", "ому", "ему", "ыми", "ими",
        "ешь", "ете", "ите", "ться", "тся", "лись", "лось", "лся", "лась",
        "ание", "ение", "ость", "ости", "остью",
        "ский", "ская", "ское", "ские", "ского", "скому", "ским", "ском"
    ]

    /// A repeatable unknown word at the edge can be a phonetic reading in
    /// both Cyrillic decoders. A Latin reread still needs phonetic agreement.
    static func hasUnlistedCrossScriptEdge(original: String, corroboration: String, vocabulary: String) -> Bool {
        !unlistedCrossScriptEdges(original: original, corroboration: corroboration, vocabulary: vocabulary).isEmpty
    }

    static func unlistedCrossScriptEdges(original: String, corroboration: String, vocabulary: String) -> [Range<String.Index>] {
        guard MeetingSpeechText.accepts(original), MeetingSpeechText.accepts(corroboration) else { return [] }
        let source = tokens(original), evidence = tokens(corroboration)
        let first = source.map(\.key), heard = evidence.map(\.key)
        guard first == heard, first.filter(isRussian).count * 2 > first.count else { return [] }
        return crossScriptSites(original: original, corroboration: corroboration, source: source, evidence: evidence,
                                 first: first, heard: heard, protected: protectedWords(in: first, vocabulary: vocabulary),
                                 vocabulary: vocabulary, includeInterior: false).map(\.source)
    }

    /// Restrict all three transcripts to a single uninterrupted spoken phrase
    /// next to its anchors. Dots and quotes may occur outside the phrase.
    private static func crossScriptRange(_ span: Range<Int>, tokens: [Token], in text: String) -> Range<String.Index>? {
        let range = wordRange(span, tokens: tokens)
        let left = span.lowerBound > 0 ? tokens[span.lowerBound - 1].range.upperBound : text.startIndex
        let right = span.upperBound < tokens.count ? tokens[span.upperBound].range.lowerBound : text.endIndex
        let leadingGap = text[left..<range.lowerBound], trailingGap = text[range.upperBound..<right]
        let forbidden = #"\/@_`#~'’"«»“”‘’"#
        guard !leadingGap.contains(where: forbidden.contains), !trailingGap.contains(where: forbidden.contains),
              span.lowerBound == 0 || boundaryMarks(leadingGap).isEmpty,
              span.upperBound == tokens.count || boundaryMarks(trailingGap).isEmpty,
              !intersectsLiteral(left..<right, in: text) else { return nil }
        return range
    }

    private static func crossScriptSites(
        original: String, corroboration: String, source: [Token], evidence: [Token],
        first: [String], heard: [String], protected: [Range<Int>], vocabulary: String, includeInterior: Bool,
        curatedOriginal: [NSRange: String] = [:]
    ) -> [CrossScriptSite] {
        guard first.count >= 4, heard.count >= 4 else { return [] }
        func isSafeCyrillic(_ word: String) -> Bool {
            isReplaceable(word) && !affirmations.contains(word) && !isSensitiveAtCut(word)
                && !colloquialTechnologyForms.contains(word)
        }
        func isUnlisted(_ word: String) -> Bool {
            word.count >= 3 && (word == "кью" || !TranscriptTerms.isCommonRussianWord(word))
                && !AbbreviationFamilies.isRussianFunctionWord(word)
        }
        func isSpokenCyrillic(_ word: Character) -> Bool {
            "абвгдеёжзийклмнопрстуфхцчшщъыьэюя".contains(String(word).lowercased())
                || ((!word.isNewline && word.isWhitespace) || "-‐‑".contains(word))
        }

        var sites: [CrossScriptSite] = []
        let starts = includeInterior || !curatedOriginal.isEmpty
            ? first.indices.filter { $0 != 1 } : [0, first.count - 2, first.count - 1]
        let sameWords = first == heard
        let protectedEvidence = sameWords ? protected : protectedWords(in: heard, vocabulary: vocabulary)
        for start in starts {
            for width in 1...min(2, first.count - start) {
                let old = start..<(start + width)
                let anchor: CrossScriptAnchors
                if start == 0, first.count >= width + 4 {
                    let right = Array(first[old.upperBound..<(old.upperBound + 3)])
                    guard right.allSatisfy(isRussian) else { continue }
                    anchor = .leading(right: right)
                } else if old.upperBound == first.count, start >= 3 {
                    let left = Array(first[(start - 3)..<start])
                    guard left.allSatisfy(isRussian) else { continue }
                    anchor = .trailing(left: left)
                } else if includeInterior || !curatedOriginal.isEmpty, start >= 2, old.upperBound + 2 <= first.count {
                    let left = Array(first[(start - 2)..<start])
                    let right = Array(first[old.upperBound..<(old.upperBound + 2)])
                    guard left.allSatisfy(isRussian), right.allSatisfy(isRussian) else { continue }
                    anchor = .interior(left: left, right: right)
                } else {
                    continue
                }

                let needsCurated = !first[old].contains(where: isUnlisted) || (!includeInterior && !anchor.isEdge)
                guard (!needsCurated || (width == 1 && curatedOriginal[NSRange(source[start].range, in: original)] != nil)),
                      !first[old].contains(where: { word in unambiguousRussianEndings.contains(where: word.hasSuffix) }),
                      first[old].allSatisfy(isSafeCyrillic),
                      canChange(first, range: old, protected: protected),
                      anchor.uniqueSpan(in: first) == old,
                      let hSpan = anchor.uniqueSpan(in: heard),
                      !heard[hSpan].contains(where: { word in unambiguousRussianEndings.contains(where: word.hasSuffix) }),
                      heard[hSpan].allSatisfy(isSafeCyrillic),
                      canChange(heard, range: hSpan, protected: protectedEvidence),
                      needsCurated || !anchor.isEdge || !first[old].elementsEqual(heard[hSpan]) || heard[hSpan].contains(where: isUnlisted),
                      let oldRange = crossScriptRange(old, tokens: source, in: original),
                      let hRange = crossScriptRange(hSpan, tokens: evidence, in: corroboration),
                      original[oldRange].allSatisfy(isSpokenCyrillic),
                      corroboration[hRange].allSatisfy(isSpokenCyrillic) else { continue }

                // Capitalized internal words may be proper names absent from
                // the name lexicon. Sentence-leading capitals are ambiguous.
                if !needsCurated {
                    guard !old.contains(where: { $0 > 0 && original[source[$0].range].first?.isUppercase == true }),
                          !hSpan.contains(where: { $0 > 0 && corroboration[evidence[$0].range].first?.isUppercase == true })
                    else { continue }
                }
                sites.append(CrossScriptSite(anchors: anchor, source: oldRange, evidence: hRange,
                                             needsCuratedSpelling: needsCurated))
            }
        }
        return sites
    }

    private static func revisedCrossScriptLatinSpan(
        original: String, candidate: String, corroboration: String,
        source: [Token], retry: [Token], evidence: [Token],
        first: [String], checked: [String], heard: [String],
        protected: [Range<Int>], vocabulary: String
    ) -> String? {
        // Pure Cyrillic candidates cannot contribute a Latin replacement.
        guard checked.contains(where: { $0.utf8.contains { (97...122).contains($0) } }) else { return nil }
        let curatedOriginal = technologyReadings(in: original)
        let curatedEvidence = technologyReadings(in: corroboration)
        let sites = crossScriptSites(original: original, corroboration: corroboration, source: source, evidence: evidence,
                                     first: first, heard: heard, protected: protected, vocabulary: vocabulary,
                                     includeInterior: first != heard, curatedOriginal: curatedOriginal)
        for site in sites {
            guard let span = site.anchors.uniqueSpan(in: checked),
                  let replacement = crossScriptRange(span, tokens: retry, in: candidate),
                  checked[span].allSatisfy({ $0.utf8.allSatisfy { (97...122).contains($0) } }) else { continue }
            let raw = candidate[replacement]
            let written = raw.lowercased()
            let sourceTerm = curatedOriginal[NSRange(site.source, in: original)]
            let heardTerm = curatedEvidence[NSRange(site.evidence, in: corroboration)]
            guard sourceTerm == nil || sourceTerm == written, heardTerm == nil || heardTerm == written else { continue }
            if site.needsCuratedSpelling {
                guard heardTerm == written, sourceTerm == written else { continue }
            }
            guard raw.filter({ $0.isASCII && $0.isLetter }).count >= 4,
                  raw.allSatisfy({ ($0.isASCII && $0.isLetter) || (!$0.isNewline && $0.isWhitespace) || $0 == "-" }),
                  heardTerm != nil || SpokenVocabulary.crossScriptPhoneticMatch(latin: String(raw), cyrillic: String(corroboration[site.evidence]),
                                                             allowApproximation: !site.anchors.isEdge) else { continue }
            return String(original[..<site.source.lowerBound]) + raw + original[site.source.upperBound...]
        }
        return nil
    }

    private static func agreesWithShortTurn(_ retry: [Token], keys: [String], candidate: String, heard: [String]) -> Bool {
        if keys == heard { return true }
        // One additional coordinating conjunction between the same past verbs
        // does not change the words both recognizers heard. Never copy it.
        guard keys.count == heard.count + 1 else { return false }
        let index = zip(keys, heard).prefix { $0.0 == $0.1 }.count
        guard index > 0, index + 1 < keys.count, keys[index] == "и",
              keys[(index + 1)...].elementsEqual(heard[index...]) else { return false }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = candidate
        tagger.setLanguage(.russian, range: candidate.startIndex..<candidate.endIndex)
        return [retry[index - 1], retry[index + 1]].allSatisfy { token in
            guard ["л", "ла", "ло", "ли", "лся", "лась", "лось", "лись"].contains(where: token.key.hasSuffix),
                  let lemma = tagger.tag(at: token.range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue else { return false }
            return ["ть", "ти", "чь", "ться", "тись", "чься"].contains(where: lemma.hasSuffix)
        }
    }
}
