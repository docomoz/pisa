import Foundation

/// Pre-indexed user dictionary for the isolated English recognition profile.
/// Built once outside segment loops so per-segment normalization and hint lookup stay O(W).
public struct EnglishVocabulary: Sendable, Equatable {
    struct SingleWordTerm: Sendable, Equatable {
        let canonical: String
        let folded: String
        let chars: [Character]
        let length: Int
    }

    struct BucketKey: Hashable, Sendable {
        let first: Character
        let length: Int
    }

    struct PhraseTerm: Sendable, Equatable {
        let canonical: String
        let words: [String]
    }

    public let entries: [String]
    let exactSingleWord: [String: String]
    let exactCompoundWord: [String: String]
    let phrases: [PhraseTerm]
    let maxPhraseWords: Int
    private let singleWordsByBucket: [BucketKey: [SingleWordTerm]]
    private let compoundWordsByBucket: [BucketKey: [SingleWordTerm]]
    private let learnedHintTargets: [String: [String]]

    public init(_ rawVocabulary: String, learnedHints: [String: [String]] = [:]) {
        let parsed = VocabularyDictionary.entries(in: rawVocabulary)
        var latinEntries: [String] = []
        var exactSingle: [String: String] = [:]
        var exactCompound: [String: String] = [:]
        var phraseList: [PhraseTerm] = []
        var maxWords = 1
        var buckets: [BucketKey: [SingleWordTerm]] = [:]
        var compoundBuckets: [BucketKey: [SingleWordTerm]] = [:]
        var seenCanonical = Set<String>()

        for entry in parsed {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !EnglishRecognition.containsNonEnglishScript(trimmed) else { continue }
            guard trimmed.unicodeScalars.contains(where: CharacterSet.letters.contains) else { continue }
            let foldedFull = EnglishRecognition.foldPhrase(trimmed)
            guard !foldedFull.isEmpty, seenCanonical.insert(foldedFull).inserted else { continue }
            latinEntries.append(trimmed)

            let words = EnglishRecognition.foldedWords(in: trimmed)
            if words.count == 1, let word = words.first {
                exactSingle[word] = trimmed
                let chars = Array(word)
                let term = SingleWordTerm(canonical: trimmed, folded: word, chars: chars, length: chars.count)
                if trimmed.dropFirst().contains(where: { $0.isUppercase || $0.isNumber }) {
                    exactCompound[word] = trimmed
                    if chars.count >= 6, let first = chars.first {
                        compoundBuckets[BucketKey(first: first, length: chars.count), default: []].append(term)
                    }
                }
                if chars.count >= 4, let first = chars.first {
                    buckets[BucketKey(first: first, length: chars.count), default: []].append(term)
                }
            } else if words.count > 1 {
                phraseList.append(PhraseTerm(canonical: trimmed, words: words))
                maxWords = max(maxWords, words.count)
            }
        }

        // Longest multi-word phrases first so more specific terms win before shorter sub-phrases.
        phraseList.sort {
            if $0.words.count != $1.words.count { return $0.words.count > $1.words.count }
            return $0.canonical.count > $1.canonical.count
        }

        var normalizedHints: [String: [String]] = [:]
        let allowedTargets = Set(latinEntries)
        for (target, variants) in learnedHints where allowedTargets.contains(target) {
            for variant in variants {
                let foldedVariant = EnglishRecognition.foldWord(variant)
                guard foldedVariant.count >= 3 else { continue }
                var list = normalizedHints[foldedVariant, default: []]
                if !list.contains(target) {
                    list.append(target)
                    normalizedHints[foldedVariant] = list
                }
            }
        }

        self.entries = latinEntries
        self.exactSingleWord = exactSingle
        self.exactCompoundWord = exactCompound
        self.phrases = phraseList
        self.maxPhraseWords = maxWords
        self.singleWordsByBucket = buckets
        self.compoundWordsByBucket = compoundBuckets
        self.learnedHintTargets = normalizedHints
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// Returns up to `limit` dictionary terms that closely match tokens in `text` (without already
    /// matching verbatim in the exact user casing), suitable as a short Qwen3-ASR verification hint.
    func nearMissTerms(in text: String, limit: Int = 8) -> [String] {
        guard !entries.isEmpty else { return [] }
        let words = EnglishRecognition.foldedWords(in: text)
        guard !words.isEmpty else { return [] }
        let rawTokens = Set(text.split(whereSeparator: { $0.isWhitespace }).map {
            String($0).trimmingCharacters(in: .punctuationCharacters)
        })

        var matched: [String] = []
        var seen = Set<String>()
        func add(_ canonical: String) {
            guard matched.count < limit, !rawTokens.contains(canonical), seen.insert(canonical).inserted else { return }
            matched.append(canonical)
        }

        // 1. Learned misrecognition hints (O(1) lookup per token).
        for word in words {
            if let targets = learnedHintTargets[word] {
                for target in targets { add(target) }
            }
        }
        if matched.count >= limit { return matched }

        // 2. Bounded edit-distance near-misses on single-word dictionary terms (length >= 4, same initial char).
        for word in words where word.count >= 4 && exactSingleWord[word] == nil {
            let wordChars = Array(word)
            guard let first = wordChars.first else { continue }
            let maxDist = wordChars.count >= 7 ? 2 : 1
            for bucketLen in max(4, wordChars.count - maxDist)...(wordChars.count + maxDist) {
                guard let candidates = singleWordsByBucket[BucketKey(first: first, length: bucketLen)] else { continue }
                for candidate in candidates {
                    if EnglishRecognition.boundedEditDistance(wordChars, candidate.chars, limit: maxDist) <= maxDist {
                        add(candidate.canonical)
                        if matched.count >= limit { return matched }
                    }
                }
            }
        }
        if matched.count >= limit || compoundWordsByBucket.isEmpty || words.count < 2 {
            return matched
        }

        // 3. Two-word split near-misses on camelCase/compound dictionary terms (e.g. "PostGur SQL" -> "PostgreSQL").
        // Exact splits ("click house" -> "ClickHouse") are skipped here because normalize() resolves them deterministically.
        for i in 0..<(words.count - 1) {
            let firstWord = words[i]
            let secondWord = words[i + 1]
            guard firstWord.count >= 2, secondWord.count >= 2 else { continue }
            let joined = firstWord + secondWord
            guard joined.count >= 6, exactCompoundWord[joined] == nil, exactSingleWord[joined] == nil else { continue }
            let joinedChars = Array(joined)
            guard let firstChar = joinedChars.first, let lastChar = joinedChars.last else { continue }
            let secondChar = joinedChars[1]
            let maxDist = joinedChars.count >= 8 ? 2 : 1
            for bucketLen in max(6, joinedChars.count - maxDist)...(joinedChars.count + maxDist) {
                guard let candidates = compoundWordsByBucket[BucketKey(first: firstChar, length: bucketLen)] else { continue }
                for candidate in candidates {
                    guard candidate.chars[1] == secondChar || candidate.chars.last == lastChar else { continue }
                    if EnglishRecognition.boundedEditDistance(joinedChars, candidate.chars, limit: maxDist) <= maxDist {
                        add(candidate.canonical)
                        if matched.count >= limit { return matched }
                    }
                }
            }
        }
        return matched
    }
}

/// Clean, isolated English recognition policy (Parakeet-TDT-v3 + Qwen3-ASR English verification).
/// Completely decoupled from Russian orthography, GigaAM-v3, and Cyrillic backchannel heuristics.
public enum EnglishRecognition {
    public enum VerificationReason: Equatable, Sendable {
        case nonEnglishScript
        case emptyOrBoilerplate
        case dictionaryNearMiss([String])
    }

    public struct VerificationPlan: Equatable, Sendable {
        public let reason: VerificationReason
        public let promptContext: String

        public init(reason: VerificationReason, promptContext: String) {
            self.reason = reason
            self.promptContext = promptContext
        }
    }

    private static let nonEnglishLetterRegex = try! NSRegularExpression(pattern: #"[^\P{L}\p{Latin}]"#)
    private static let latinLetterRegex = try! NSRegularExpression(pattern: #"\p{Latin}"#)
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)
    private static let spaceBeforePunctRegex = try! NSRegularExpression(pattern: #"\s+([,?!;:])"#)
    private static let spaceBeforeSingleDotRegex = try! NSRegularExpression(pattern: #"\s+\.(?!\.)"#)

    private static let boilerplateExact: Set<String> = [
        "thanks for watching",
        "thank you for watching",
        "thanks for listening",
        "thank you for listening",
        "please subscribe",
        "subscribe to our channel",
        "like and subscribe",
        "subtitles by",
        "transcribed by",
        "amara org",
        "thank you",
    ]

    public static func containsNonEnglishScript(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return nonEnglishLetterRegex.firstMatch(in: text, range: range) != nil
    }

    public static func containsLatinLetters(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return latinLetterRegex.firstMatch(in: text, range: range) != nil
    }

    public static func isHallucinatedBoilerplate(_ text: String) -> Bool {
        let words = foldedWords(in: text)
        guard !words.isEmpty else { return false }
        let phrase = words.joined(separator: " ")
        if boilerplateExact.contains(phrase) {
            // Keep genuine short "thank you" unless it's explicitly a subtitle credit phrase.
            return phrase != "thank you"
        }
        if phrase.hasPrefix("subtitles by ") || phrase.hasPrefix("transcribed by ") || phrase.contains("amara org") {
            return true
        }
        // Detect pathological 4+ word repetition loops ("the the the the").
        var run = 1
        for i in 1..<words.count {
            if words[i] == words[i - 1] {
                run += 1
                if run >= 4 { return true }
            } else {
                run = 1
            }
        }
        return false
    }

    public static func verificationPlan(
        primaryText: String,
        duration: Double,
        vocabulary: EnglishVocabulary
    ) -> VerificationPlan? {
        let trimmed = primaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return duration >= 0.6 ? VerificationPlan(reason: .emptyOrBoilerplate, promptContext: "") : nil
        }
        if containsNonEnglishScript(trimmed) {
            return VerificationPlan(reason: .nonEnglishScript, promptContext: "")
        }
        if isHallucinatedBoilerplate(trimmed) {
            return VerificationPlan(reason: .emptyOrBoilerplate, promptContext: "")
        }
        let nearMisses = vocabulary.nearMissTerms(in: trimmed, limit: 8)
        if !nearMisses.isEmpty {
            return VerificationPlan(
                reason: .dictionaryNearMiss(nearMisses),
                promptContext: nearMisses.joined(separator: ", ")
            )
        }
        return nil
    }

    public static func chooseCandidate(
        primary: String,
        verified: String,
        verifiedLanguage: String?,
        reason: VerificationReason,
        vocabulary: EnglishVocabulary
    ) -> String {
        let cleanPrimary = primary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVerified = verified.trimmingCharacters(in: .whitespacesAndNewlines)
        let verifiedIsCleanEnglish = !cleanVerified.isEmpty
            && !containsNonEnglishScript(cleanVerified)
            && !isHallucinatedBoilerplate(cleanVerified)
            && (verifiedLanguage == nil || verifiedLanguage?.lowercased() == "english")

        switch reason {
        case .nonEnglishScript:
            if verifiedIsCleanEnglish {
                return cleanVerified
            }
            return containsNonEnglishScript(cleanPrimary) ? "" : cleanPrimary

        case .emptyOrBoilerplate:
            if verifiedIsCleanEnglish {
                return cleanVerified
            }
            return isHallucinatedBoilerplate(cleanPrimary) ? "" : cleanPrimary

        case .dictionaryNearMiss(let terms):
            guard verifiedIsCleanEnglish else { return cleanPrimary }
            let primaryWords = foldedWords(in: cleanPrimary)
            let verifiedWords = foldedWords(in: cleanVerified)
            guard !primaryWords.isEmpty, !verifiedWords.isEmpty else { return cleanPrimary }

            // Guard against Qwen inventing or truncating an entire sentence.
            let maxCount = max(primaryWords.count, verifiedWords.count)
            let minCount = min(primaryWords.count, verifiedWords.count)
            if maxCount >= 4 && Double(minCount) / Double(maxCount) < 0.6 {
                return cleanPrimary
            }

            // Require at least one prompted dictionary term to appear in the verified candidate.
            let verifiedLower = cleanVerified.lowercased()
            let introducesTerm = terms.contains { verifiedLower.contains($0.lowercased()) }
            guard introducesTerm else { return cleanPrimary }

            // Require reasonable lexical anchor overlap with primary for longer utterances.
            if primaryWords.count >= 4 {
                let primarySet = Set(primaryWords)
                let shared = verifiedWords.filter { primarySet.contains($0) }.count
                if Double(shared) / Double(primaryWords.count) < 0.45 {
                    return cleanPrimary
                }
            }
            return cleanVerified
        }
    }

    public static func normalize(_ text: String, vocabulary: EnglishVocabulary = EnglishVocabulary("")) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        let fullRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = whitespaceRegex.stringByReplacingMatches(in: result, range: fullRange, withTemplate: " ")
        let r2 = NSRange(result.startIndex..<result.endIndex, in: result)
        result = spaceBeforePunctRegex.stringByReplacingMatches(in: result, range: r2, withTemplate: "$1")
        let r3 = NSRange(result.startIndex..<result.endIndex, in: result)
        result = spaceBeforeSingleDotRegex.stringByReplacingMatches(in: result, range: r3, withTemplate: ".")

        guard !vocabulary.isEmpty else { return result }
        return applyExactVocabulary(to: result, vocabulary: vocabulary)
    }

    private static func applyExactVocabulary(to text: String, vocabulary: EnglishVocabulary) -> String {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !tokens.isEmpty else { return text }

        struct ParsedToken {
            let leading: String
            let core: String
            let trailing: String
            let folded: String
        }

        let parsed: [ParsedToken] = tokens.map { token in
            var start = token.startIndex
            while start < token.endIndex, isEdgePunctuation(token[start]) {
                start = token.index(after: start)
            }
            var end = token.endIndex
            while end > start {
                let prev = token.index(before: end)
                if isEdgePunctuation(token[prev]) {
                    end = prev
                } else {
                    break
                }
            }
            let leading = String(token[..<start])
            let core = String(token[start..<end])
            let trailing = String(token[end...])
            return ParsedToken(leading: leading, core: core, trailing: trailing, folded: foldWord(core))
        }

        var output: [String] = []
        output.reserveCapacity(parsed.count)
        var i = 0
        while i < parsed.count {
            var matchedPhrase = false
            if !vocabulary.phrases.isEmpty, parsed[i].trailing.isEmpty {
                for phrase in vocabulary.phrases {
                    let count = phrase.words.count
                    guard i + count <= parsed.count else { continue }
                    var matches = true
                    for offset in 0..<count {
                        let tok = parsed[i + offset]
                        if tok.folded != phrase.words[offset] {
                            matches = false
                            break
                        }
                        if offset > 0 && !tok.leading.isEmpty {
                            matches = false
                            break
                        }
                        if offset < count - 1 && !tok.trailing.isEmpty {
                            matches = false
                            break
                        }
                    }
                    if matches {
                        let first = parsed[i]
                        let last = parsed[i + count - 1]
                        output.append(first.leading + phrase.canonical + last.trailing)
                        i += count
                        matchedPhrase = true
                        break
                    }
                }
            }
            if matchedPhrase { continue }

            if i + 1 < parsed.count,
               parsed[i].trailing.isEmpty,
               parsed[i + 1].leading.isEmpty,
               !parsed[i].folded.isEmpty,
               !parsed[i + 1].folded.isEmpty,
               let joinedCanonical = vocabulary.exactCompoundWord[parsed[i].folded + parsed[i + 1].folded] {
                output.append(parsed[i].leading + joinedCanonical + parsed[i + 1].trailing)
                i += 2
                continue
            }

            let tok = parsed[i]
            if !tok.folded.isEmpty, let canonical = vocabulary.exactSingleWord[tok.folded] {
                output.append(tok.leading + canonical + tok.trailing)
            } else {
                output.append(tokens[i])
            }
            i += 1
        }
        return output.joined(separator: " ")
    }

    private static func isEdgePunctuation(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        if scalar == "'" || scalar == "\u{2019}" { return false }
        return CharacterSet.punctuationCharacters.contains(scalar)
    }

    static func foldWord(_ value: String) -> String {
        value.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    static func foldPhrase(_ value: String) -> String {
        foldedWords(in: value).joined(separator: " ")
    }

    static func foldedWords(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "\u{2019}" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                let cleaned = current.trimmingCharacters(in: CharacterSet(charactersIn: "'\u{2019}"))
                if !cleaned.isEmpty { words.append(cleaned) }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            let cleaned = current.trimmingCharacters(in: CharacterSet(charactersIn: "'\u{2019}"))
            if !cleaned.isEmpty { words.append(cleaned) }
        }
        return words
    }

    static func boundedEditDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        boundedEditDistance(Array(lhs), Array(rhs), limit: limit)
    }

    static func boundedEditDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            var rowMin = curr[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if curr[j] < rowMin { rowMin = curr[j] }
            }
            if rowMin > limit { return limit + 1 }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
