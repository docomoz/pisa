import Foundation

/// High-speed Russian lexical validation, articulatory skeleton matching, and
/// bounded 1-edit acoustic candidate generation backed by existing compressed lexicons.
public enum RussianLexicon {
    private static let vowelSwaps: [Character: [Character]] = [
        "а": ["о"],
        "о": ["а"],
        "е": ["и", "я", "э"],
        "и": ["е", "я", "ы"],
        "я": ["е", "и"],
        "э": ["е"],
        "ы": ["и"],
        "у": ["ю"],
        "ю": ["у"]
    ]

    private static let voicingSwaps: [Character: Character] = [
        "б": "п", "п": "б",
        "в": "ф", "ф": "в",
        "г": "к", "к": "г",
        "д": "т", "т": "д",
        "ж": "ш", "ш": "ж",
        "з": "с", "с": "з"
    ]

    private static let doubleableConsonants: Set<Character> = [
        "н", "с", "л", "т", "м", "п", "к", "р", "в"
    ]

    private static let surnameSuffixes = [
        "енко",
        "ук", "ука", "уку", "уком", "уке",
        "юк", "юка", "юку", "юком", "юке",
        "вич", "вича", "вичу", "вичем", "виче",
        "овна", "овны", "овне", "овну", "овной",
        "евна", "евны", "евне", "евну", "евной"
    ]

    private static let sentenceBreaks: Set<Character> = [".", "!", "?", "…", "\n", "\r"]
    private static let openingPunctuation: Set<Character> = ["«", "“", "\"", "'", "(", "[", "—", "–"]

    // MARK: - Public API

    /// Returns `true` if `word` is a recognized Russian function word, common form,
    /// geographic place form, or known entity/person form.
    public static func isKnownRussianWord(_ word: String) -> Bool {
        let key = normalizedKey(word)
        guard !key.isEmpty else { return false }
        return AbbreviationFamilies.isRussianFunctionWord(key)
            || TranscriptTerms.isCommonRussianWord(key)
            || RussianGeoLexicon.isKnownGeoForm(key)
            || TranscriptTerms.isKnownEntityForm(word)
    }

    /// Returns `true` if `word` is a Russian function word, common word form, or geographic form
    /// (excluding arbitrary personal surnames from `PisaEntityForms`).
    public static func isCommonOrGeoWord(_ word: String) -> Bool {
        let key = normalizedKey(word)
        guard !key.isEmpty else { return false }
        return AbbreviationFamilies.isRussianFunctionWord(key)
            || TranscriptTerms.isCommonRussianWord(key)
            || RussianGeoLexicon.isKnownGeoForm(key)
    }

    /// Strips Russian vowels and signs, folds voiced/voiceless and sibilant pairs,
    /// and collapses adjacent duplicate consonants into a compact articulatory skeleton.
    public static func articulatoryConsonantSkeleton(_ word: String) -> String {
        var result = ""
        result.reserveCapacity(word.count)
        var lastChar: Character?
        for ch in word.lowercased() {
            guard let mapped = articulatoryConsonant(ch) else { continue }
            if lastChar != mapped {
                result.append(mapped)
                lastChar = mapped
            }
        }
        return result
    }

    /// Returns `true` when `garbled` is an acoustically plausible Russian ASR misspelling of `valid`.
    public static func isAcousticallyCloseRussianSpelling(_ garbled: String, to valid: String) -> Bool {
        let a = stripHyphens(normalizedKey(garbled))
        let b = stripHyphens(normalizedKey(valid))
        guard isPureLowerCyrillic(a), isPureLowerCyrillic(b) else { return false }

        let minLen = min(a.count, b.count)
        guard minLen >= 4, abs(a.count - b.count) <= 2 else { return false }
        if a == b { return true }

        let aChars = Array(a)
        let bChars = Array(b)

        // (a) Same length with <= 2 unstressed Russian vowel differences and >= half identical.
        if aChars.count == bChars.count {
            var diffs = 0
            var onlyUnstressedVowels = true
            for (ca, cb) in zip(aChars, bChars) where ca != cb {
                if !areUnstressedEquivalentVowels(ca, cb) {
                    onlyUnstressedVowels = false
                    break
                }
                diffs += 1
            }
            if onlyUnstressedVowels && diffs <= 2 && (aChars.count - diffs) * 2 >= aChars.count {
                return true
            }
        }

        let dist = levenshtein(aChars, bChars)

        // (b) Single edit distance with length/initial guard.
        if dist == 1 {
            if minLen >= 5 { return true }
            if minLen == 4 {
                if aChars[0] == bChars[0] { return true }
                if let c1 = articulatoryConsonant(aChars[0]),
                   let c2 = articulatoryConsonant(bChars[0]),
                   c1 == c2 {
                    return true
                }
            }
        }

        // (c) Reflexive / affricate confusion: ться / тся <-> ца.
        let normA = a.replacingOccurrences(of: "ться", with: "ца").replacingOccurrences(of: "тся", with: "ца")
        let normB = b.replacingOccurrences(of: "ться", with: "ца").replacingOccurrences(of: "тся", with: "ца")
        if (normA != a || normB != b),
           min(normA.count, normB.count) >= 4,
           levenshtein(Array(normA), Array(normB)) <= 1 {
            return true
        }

        // (d) & (e) Up to 2 edits with identical articulatory consonant skeleton.
        if dist <= 2 {
            let skelA = articulatoryConsonantSkeleton(a)
            let skelB = articulatoryConsonantSkeleton(b)
            if skelA == skelB {
                if minLen >= 7 { return true }
                if minLen >= 6 {
                    if aChars.prefix(2) == bChars.prefix(2) { return true }
                    if let c1 = articulatoryConsonant(aChars[0]),
                       let c2 = articulatoryConsonant(bChars[0]),
                       c1 == c2 {
                        return true
                    }
                }
            }
        }

        return false
    }

    /// Generates high-probability 1-edit Russian ASR correction candidates for an OOV Cyrillic word,
    /// validating each against `RussianGeoLexicon` and `TranscriptTerms.isCommonRussianWord`.
    public static func acousticCorrectionCandidates(for oovWord: String, maxCandidates: Int = 4) -> [String] {
        guard maxCandidates > 0 else { return [] }
        let folded = normalizedKey(oovWord)
        guard folded.count >= 5,
              isPureLowerCyrillic(folded),
              !isKnownRussianWord(folded) else {
            return []
        }

        var results: [String] = []
        var seen = Set<String>([folded])

        func addIfValid(_ candidate: String, alreadyValidated: Bool = false) {
            guard results.count < maxCandidates else { return }
            let key = normalizedKey(candidate)
            guard seen.insert(key).inserted else { return }
            if alreadyValidated || TranscriptTerms.isCommonRussianWord(candidate) {
                results.append(candidate)
            }
        }

        if let geo = RussianGeoLexicon.uniqueNearMiss(for: oovWord) {
            addIfValid(geo, alreadyValidated: true)
            if results.count >= maxCandidates { return results }
        }

        // Reflexive ца -> тся / ться
        if folded.hasSuffix("цца") {
            let stem = String(folded.dropLast(3))
            addIfValid(stem + "тся")
            addIfValid(stem + "ться")
        } else if folded.hasSuffix("ца") {
            let stem = String(folded.dropLast(2))
            addIfValid(stem + "тся")
            addIfValid(stem + "ться")
        }

        let chars = Array(folded)

        // Silent consonant insertions (ст->вст, сн/сл->стн/стл, зн->здн, нц->лнц, рц->рдц)
        for i in 0..<(chars.count - 1) {
            let cur = chars[i]
            let next = chars[i + 1]
            if cur == "с" && (next == "н" || next == "л") {
                addIfValid(inserting("т", at: i + 1, in: chars))
            } else if cur == "з" && next == "н" {
                addIfValid(inserting("д", at: i + 1, in: chars))
            } else if cur == "с" && next == "т" {
                addIfValid(inserting("в", at: i, in: chars))
            } else if cur == "н" && next == "ц" {
                addIfValid(inserting("л", at: i, in: chars))
            } else if cur == "р" && next == "ц" {
                addIfValid(inserting("д", at: i + 1, in: chars))
            }
            if results.count >= maxCandidates { return results }
        }

        // Single unstressed-vowel swaps
        for i in chars.indices {
            guard let replacements = vowelSwaps[chars[i]] else { continue }
            var copy = chars
            for replacement in replacements {
                copy[i] = replacement
                addIfValid(String(copy))
                if results.count >= maxCandidates { return results }
            }
        }

        // Single voiced/voiceless swaps
        for i in chars.indices {
            guard let replacement = voicingSwaps[chars[i]] else { continue }
            var copy = chars
            copy[i] = replacement
            addIfValid(String(copy))
            if results.count >= maxCandidates { return results }
        }

        // Double-letter collapse (сс -> с, вв -> в, etc.)
        for i in 0..<(chars.count - 1) where chars[i] == chars[i + 1] {
            var copy = chars
            copy.remove(at: i)
            addIfValid(String(copy))
            if results.count >= maxCandidates { return results }
        }

        // Doubling of common Russian double consonants
        for i in chars.indices where doubleableConsonants.contains(chars[i]) {
            let prevSame = i > 0 && chars[i - 1] == chars[i]
            let nextSame = i + 1 < chars.count && chars[i + 1] == chars[i]
            guard !prevSame && !nextSame else { continue }
            addIfValid(inserting(chars[i], at: i, in: chars))
            if results.count >= maxCandidates { return results }
        }

        // Single-character deletion & adjacent transposition (len >= 6)
        if chars.count >= 6 {
            for i in 1..<chars.count {
                var copy = chars
                copy.remove(at: i)
                addIfValid(String(copy))
                if results.count >= maxCandidates { return results }
            }

            for i in 0..<(chars.count - 1) where chars[i] != chars[i + 1] {
                var copy = chars
                copy.swapAt(i, i + 1)
                addIfValid(String(copy))
                if results.count >= maxCandidates { return results }
            }
        }

        return results
    }

    /// Scans `text` for pure Cyrillic OOV tokens (`len >= 5`) that have 1–3 unambiguous
    /// acoustic correction candidates, skipping literal ranges, personal vocabulary, and surnames.
    public static func suspiciousGarbledWords(
        in text: String,
        vocabulary: String = ""
    ) -> [(word: String, candidates: [String])] {
        guard !text.isEmpty else { return [] }
        let tokens = tokenizeWords(in: text)
        guard !tokens.isEmpty else { return [] }

        var candidateTokens: [(range: Range<String.Index>, text: String)] = []
        for token in tokens {
            let word = token.text
            guard word.count >= 5,
                  word != word.uppercased(),
                  isPureCyrillicLetters(word),
                  !isKnownRussianWord(word) else {
                continue
            }
            candidateTokens.append(token)
        }
        guard !candidateTokens.isEmpty else { return [] }

        let literalNSRanges = TranscriptOrthography.literalRanges(in: text)
        let literalRanges = literalNSRanges.compactMap { Range($0, in: text) }
        let glossaryRanges: [Range<String.Index>]
        let personalFolded: Set<String>
        if vocabulary.isEmpty {
            glossaryRanges = []
            personalFolded = []
        } else {
            let full = NSRange(text.startIndex..., in: text)
            glossaryRanges = TranscriptOrthography.glossaryRanges(in: text, vocabulary: vocabulary, range: full)
                .compactMap { Range($0, in: text) }
            personalFolded = Set(
                vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
                    .map { normalizedKey($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .filter { !$0.isEmpty }
            )
        }
        let techRanges = TechnologyVocabulary.cached(personalVocabulary: vocabulary)
            .matches(in: text, literalRanges: literalNSRanges)
            .compactMap { Range($0.range, in: text) }

        var results: [(word: String, candidates: [String])] = []
        for (range, word) in candidateTokens {
            if literalRanges.contains(where: { $0.overlaps(range) })
                || glossaryRanges.contains(where: { $0.overlaps(range) })
                || techRanges.contains(where: { $0.overlaps(range) })
                || personalFolded.contains(normalizedKey(word)) {
                continue
            }

            if word.first?.isUppercase == true,
               !isAtSentenceStart(range.lowerBound, in: text),
               hasObviousSurnameEnding(normalizedKey(word)),
               RussianGeoLexicon.uniqueNearMiss(for: word) == nil {
                continue
            }

            let candidates = acousticCorrectionCandidates(for: word, maxCandidates: 4)
            if (1...3).contains(candidates.count) {
                results.append((word: word, candidates: candidates))
            }
        }
        return results
    }

    // MARK: - Helpers

    private static func articulatoryConsonant(_ ch: Character) -> Character? {
        switch ch {
        case "б", "п": return "п"
        case "в", "ф": return "ф"
        case "г", "х", "к": return "к"
        case "д", "т": return "т"
        case "ж", "щ", "ш": return "ш"
        case "з", "ц", "с": return "с"
        case "й", "л", "м", "н", "р", "ч": return ch
        default: return nil
        }
    }

    private static func areUnstressedEquivalentVowels(_ a: Character, _ b: Character) -> Bool {
        if (a == "а" && b == "о") || (a == "о" && b == "а") { return true }
        if (a == "ы" && b == "и") || (a == "и" && b == "ы") { return true }
        let front: Set<Character> = ["е", "и", "я", "э"]
        return front.contains(a) && front.contains(b)
    }

    private static func inserting(_ ch: Character, at index: Int, in chars: [Character]) -> String {
        var copy = chars
        copy.insert(ch, at: index)
        return String(copy)
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, chA) in a.enumerated() {
            var next = [i + 1]
            next.reserveCapacity(b.count + 1)
            for (j, chB) in b.enumerated() {
                next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (chA == chB ? 0 : 1)))
            }
            row = next
        }
        return row[b.count]
    }

    private static func normalizedKey(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "‑", with: "-")
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func stripHyphens(_ text: String) -> String {
        text.contains("-") ? text.replacingOccurrences(of: "-", with: "") : text
    }

    private static func isPureLowerCyrillic(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x430...0x44F).contains($0.value) }
    }

    private static func isPureCyrillicLetters(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            (0x410...0x44F).contains($0.value) || $0.value == 0x401 || $0.value == 0x451
        }
    }

    private static func hasObviousSurnameEnding(_ folded: String) -> Bool {
        TranscriptTerms.hasRussianSurnameEnding(folded)
            || surnameSuffixes.contains(where: { folded.hasSuffix($0) })
    }

    private static func isAtSentenceStart(_ index: String.Index, in text: String) -> Bool {
        var cursor = index
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            let ch = text[cursor]
            if ch.isWhitespace && !ch.isNewline { continue }
            if openingPunctuation.contains(ch) { continue }
            return sentenceBreaks.contains(ch)
        }
        return true
    }

    private static func tokenizeWords(in text: String) -> [(range: Range<String.Index>, text: String)] {
        var tokens: [(Range<String.Index>, String)] = []
        var idx = text.startIndex
        let joiners: Set<Character> = ["-", "‐", "‑", "'", "’"]
        while idx < text.endIndex {
            let ch = text[idx]
            if ch.isLetter || ch.isNumber {
                let start = idx
                idx = text.index(after: idx)
                while idx < text.endIndex {
                    let cur = text[idx]
                    if cur.isLetter || cur.isNumber {
                        idx = text.index(after: idx)
                    } else if joiners.contains(cur) {
                        let next = text.index(after: idx)
                        if next < text.endIndex, text[next].isLetter || text[next].isNumber {
                            idx = text.index(after: next)
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                tokens.append((start..<idx, String(text[start..<idx])))
            } else {
                idx = text.index(after: idx)
            }
        }
        return tokens
    }
}
