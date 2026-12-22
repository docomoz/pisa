import Foundation
import NaturalLanguage

public struct TermCandidate: Identifiable, Sendable {
    public let id: String
    public let text: String
    public let occurrences: [TermOccurrence]
    public let observedLabel: String
    let alternativeSpellings: String?

    fileprivate init(id: String, text: String, occurrences: [TermOccurrence]) {
        self.id = id
        self.text = text
        self.occurrences = occurrences
        let forms = Set(occurrences.map(\.text))
        let observed = forms.contains(text) ? text : occurrences[0].text
        observedLabel = observed
        let alternatives = forms.filter { $0.lowercased() != observed.lowercased() }.sorted()
        alternativeSpellings = alternatives.isEmpty ? nil : alternatives.joined(separator: ", ")
    }
}

public struct TermOccurrence: Identifiable, Sendable {
    public var id: String { "\(segmentID.uuidString):\(range.location):\(range.length)" }
    public let segmentID: UUID
    public let range: NSRange
    public let text: String
    fileprivate let family: AbbreviationFamilies.Form?
    fileprivate let source: String

    fileprivate struct Spelling: Hashable {
        let text: String
        let ending: String?
    }

    fileprivate var spelling: Spelling { Spelling(text: text, ending: family?.ending) }
}

public enum TranscriptTerms {
    private static let separators = CharacterSet(charactersIn: ",;\n\r")
    private static let leadingBoundary = #"(?<![\p{L}\p{M}\p{N}_/\\@\-‐‑])(?<![\p{L}\p{M}\p{N}]['’])"#
    private static let trailingBoundary = #"(?![\p{L}\p{M}\p{N}_/\\@\-‐‑])(?!['’][\p{L}\p{M}\p{N}])"#
    private static let leadingEdge = try! NSRegularExpression(pattern: leadingBoundary)
    private static let trailingEdge = try! NSRegularExpression(pattern: trailingBoundary)
    private static let word = try! NSRegularExpression(
        pattern: leadingBoundary + #"[\p{L}\p{N}][\p{L}\p{M}\p{N}\-‐‑]*(?:['’][\p{L}\p{M}\p{N}]+)*"# + trailingBoundary
    )
    private static let numericExpression = try! NSRegularExpression(
        pattern: #"\A(?:\p{Nd}+[-‐‑](?:[йяеюмх]|го|му|ми)|(?:топ|top)[-‐‑]\p{Nd}+)\z"#, options: .caseInsensitive
    )
    private static let russianSurname = try! NSRegularExpression(pattern:
        #"\A[а-я]{2,}(?:(?:ов|ев|ин|ын)(?:а|у|е|ым|ой|ою|ых|ыми)?|(?:ск|цк)(?:ий|ая|ого|ому|им|ом|ой|ую|ие|их|ими))\z"#)
    private static let personRole = try! NSRegularExpression(pattern:
        #"\A(?:администратор|аналитик|архитектор|бухгалтер|врач|девопс|дизайнер|директор|инженер|клиент|коллег|консультант|лид|маркетолог|менеджер|продакт|проджект|программист|разработчик|редактор|рекрутер|руководитель|тестировщик|техлид|тимлид|фаундер|юрист)(?:а|у|е|ом|ы|и|ов|ам|ами|ах)?\z"#)
    private static let repeatedPersonSubject = try! NSRegularExpression(
        pattern: #"\A(?:[\p{Zs},]+\p{L}+){0,4}[\p{Zs},]+(?:он|она)(?![\p{L}\p{M}])"#, options: .caseInsensitive)
    private static let sentenceBreaks = Set<Character>(".!?…\n\r")
    private static let commonLatin: Set<String> = [
        "and", "but", "for", "from", "good", "have", "hello", "into", "just", "like",
        "more", "okay", "please", "right", "sorry", "that", "the", "their", "then", "there",
        "these", "they", "think", "this", "very", "was", "well", "were", "what", "when", "which",
        "will", "with", "would", "yeah", "you", "your"
    ]
    private static let phraseStopwordsLatin: Set<String> = commonLatin.union([
        "about", "after", "again", "all", "also", "am", "an", "any", "are", "as", "at",
        "back", "be", "been", "before", "being", "below", "between", "both", "by",
        "can", "could", "did", "do", "does", "done", "down", "during", "each", "even",
        "every", "few", "first", "get", "give", "go", "got", "had", "has", "he", "her",
        "here", "him", "his", "how", "if", "in", "is", "it", "its", "keep", "know",
        "last", "late", "later", "let", "made", "make", "many", "may", "maybe", "me",
        "might", "most", "much", "must", "my", "need", "never", "next", "no", "nor",
        "not", "now", "of", "off", "on", "once", "only", "or", "other", "our", "out",
        "over", "own", "put", "same", "saw", "say", "see", "set", "shall", "she",
        "should", "since", "so", "some", "still", "such", "take", "than", "them",
        "thing", "those", "through", "to", "today", "too", "try", "under", "until",
        "up", "us", "use", "want", "way", "we", "where", "while", "who", "whom", "why",
        "work", "yes", "yet"
    ])

    static func isLatinStopword(_ folded: String) -> Bool {
        phraseStopwordsLatin.contains(folded)
    }
    private static let entityFormsData = wordFormData(named: "PisaEntityForms")
    private static let commonForms = wordFormData(named: "PisaCommonForms")
    private static let russianParticles = ["-то", "-либо", "-нибудь", "-ка"]

    private static func wordFormData(named resource: String) -> Data {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: resource, withExtension: "deflate"),
              let compressed = NSData(contentsOf: url),
              let data = try? compressed.decompressed(using: .zlib) else { return Data() }
        return Data(referencing: data)
    }

    public static func candidates(in segments: [TranscriptSegment], vocabulary: String) -> [TermCandidate] {
        let terms = vocabulary.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let known = Set(terms.flatMap(dictionaryForms).map(key))
        let families = AbbreviationFamilies(vocabulary)
        let technology = TechnologyVocabulary(personalVocabulary: vocabulary)
        let speakers = speakerNameForms(in: segments)
        let tagger = NLTagger(tagSchemes: [.nameType])
        struct Group {
            var text: String
            var score = 0
            var occurrences: [TermOccurrence] = []
        }
        struct SegmentAnalysis {
            let segment: TranscriptSegment
            let protected: [NSRange]
            let personalPhrases: [NSRange]
            let builtIn: [(match: TechnologyVocabulary.Match, absorbable: Bool)]
            let nonAbsorbableRanges: [NSRange]
            let wordMatches: [NSTextCheckingResult]
            var taggedNames: [NSRange]?
        }
        struct PhraseToken {
            let token: String
            let range: NSRange
            let swiftRange: Range<String.Index>
        }

        var analyses: [SegmentAnalysis] = []
        analyses.reserveCapacity(segments.count)
        var discoveredPhrases: [String: String] = [:]
        var phraseEligibleTokens: [String: Bool] = [:]

        func isPhraseEligible(_ token: String) -> Bool {
            if let cached = phraseEligibleTokens[token] { return cached }
            let eligible: Bool = {
                guard (2...48).contains(token.count) else { return false }
                let letters = token.filter(\.isLetter)
                guard !letters.isEmpty, letters.contains(where: \.isUppercase) else { return false }
                guard !AbbreviationFamilies.isRussianFunctionWord(token),
                      !(AbbreviationFamilies.isRussianNumeralHomograph(token) && token != token.uppercased()),
                      !TechnologyVocabulary.isHiddenFromCandidates(token),
                      !isDescriptiveCompound(token),
                      !isSpokenFiller(token),
                      numericExpression.firstMatch(in: token, range: NSRange(location: 0, length: (token as NSString).length)) == nil,
                      !token.contains("'"), !token.contains("’")
                else { return false }
                let family = families.form(token)
                guard family?.ending.isEmpty != false else { return false }
                let norm = key(token)
                guard token == token.uppercased() || !phraseStopwordsLatin.contains(norm) else { return false }
                let entity = entityKey(token)
                guard !speakers.contains(entity) else { return false }
                return family != nil || (
                    !isCommonRussianWord(entity)
                        && !isCommonHyphenatedPhrase(entity)
                        && !isKnownEntityForm(token)
                        && (token.contains(where: \.isNumber) || !hasRussianSurnameEnding(entity))
                )
            }()
            phraseEligibleTokens[token] = eligible
            return eligible
        }

        // Pass 1: Analyze each segment once and discover multi-word proper-name phrases.
        for segment in segments {
            guard !Task.isCancelled else { return [] }
            let text = segment.text
            let fullRange = NSRange(text.startIndex..., in: text)
            let ns = text as NSString
            let protected = TranscriptOrthography.literalRanges(in: text)
            let personalPhrases = technology.personalPhraseRanges(in: text)
            let builtIn = technology.matches(in: text, literalRanges: protected).filter { !speakers.contains(entityKey($0.term)) }
            let wordMatches = word.matches(in: text, range: fullRange)
            let exactWordRanges = Set(wordMatches.map(\.range))
            var classifiedBuiltIn: [(match: TechnologyVocabulary.Match, absorbable: Bool)] = []
            classifiedBuiltIn.reserveCapacity(builtIn.count)
            var nonAbsorbableRanges: [NSRange] = []
            for match in builtIn {
                let absorbable = match.ending.isEmpty
                    && !TechnologyVocabulary.isHiddenFromCandidates(match.term)
                    && exactWordRanges.contains(match.range)
                    && ns.substring(with: match.range).contains(where: \.isUppercase)
                classifiedBuiltIn.append((match, absorbable))
                if !absorbable {
                    nonAbsorbableRanges.append(match.range)
                }
            }

            var analysis = SegmentAnalysis(
                segment: segment,
                protected: protected,
                personalPhrases: personalPhrases,
                builtIn: classifiedBuiltIn,
                nonAbsorbableRanges: nonAbsorbableRanges,
                wordMatches: wordMatches
            )

            let hardBlocked = protected + personalPhrases + nonAbsorbableRanges
            var runs: [[PhraseToken]] = []
            var currentRun: [PhraseToken] = []
            func flushRun() {
                if currentRun.count >= 2 { runs.append(currentRun) }
                currentRun.removeAll(keepingCapacity: true)
            }
            for match in wordMatches {
                guard let swiftRange = Range(match.range, in: text),
                      !hardBlocked.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
                else {
                    flushRun()
                    continue
                }
                let token = String(text[swiftRange])
                guard isPhraseEligible(token) else {
                    flushRun()
                    continue
                }
                if families.form(token) == nil && !token.contains(where: \.isNumber),
                   hasPersonNameShape(token, key: entityKey(token), in: text, at: swiftRange) {
                    flushRun()
                    continue
                }
                let item = PhraseToken(token: token, range: match.range, swiftRange: swiftRange)
                if let prev = currentRun.last {
                    let gap = text[prev.swiftRange.upperBound..<swiftRange.lowerBound]
                    if !gap.isEmpty && gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }) {
                        currentRun.append(item)
                    } else {
                        flushRun()
                        currentRun.append(item)
                    }
                } else {
                    currentRun.append(item)
                }
            }
            flushRun()

            let hasCyrillic = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
            for run in runs {
                var trimmedRun = run
                if !hasCyrillic, let first = trimmedRun.first {
                    let prevChar = text[..<first.swiftRange.lowerBound].last { !$0.isWhitespace && !"«“\"'([—".contains($0) }
                    let atSentenceStart = prevChar == nil || sentenceBreaks.contains(prevChar!)
                    let isPlainTitleCase = !AbbreviationFamilies.isBase(first.token)
                        && !first.token.contains(where: \.isNumber)
                        && !first.token.dropFirst().contains(where: \.isUppercase)
                    if atSentenceStart && isPlainTitleCase {
                        trimmedRun.removeFirst()
                    }
                }
                guard (2...4).contains(trimmedRun.count) else { continue }
                let phraseRange = NSRange(
                    location: trimmedRun.first!.range.location,
                    length: NSMaxRange(trimmedRun.last!.range) - trimmedRun.first!.range.location
                )
                if analysis.taggedNames == nil {
                    analysis.taggedNames = contextualEntityRanges(in: text, using: tagger)
                }
                if analysis.taggedNames?.contains(where: { NSIntersectionRange($0, phraseRange).length > 0 }) == true,
                   !TechnologyVocabulary.hasPrecedingCompanyCue(in: text, before: phraseRange, protecting: hardBlocked) {
                    continue
                }
                let canonical = trimmedRun.map(\.token).joined(separator: " ")
                let phraseKey = key(canonical)
                guard !known.contains(phraseKey) else { continue }
                guard !trimmedRun.allSatisfy({ known.contains(key($0.token)) || families.known($0.token) != nil }) else { continue }
                if let existing = discoveredPhrases[phraseKey] {
                    if canonical.filter(\.isUppercase).count > existing.filter(\.isUppercase).count {
                        discoveredPhrases[phraseKey] = canonical
                    }
                } else {
                    discoveredPhrases[phraseKey] = canonical
                }
            }

            analyses.append(analysis)
        }

        let compiledPhrases: [(phraseKey: String, canonical: String, regex: NSRegularExpression)] = discoveredPhrases
            .sorted { lhs, rhs in
                if lhs.key.count != rhs.key.count { return lhs.key.count > rhs.key.count }
                return lhs.key < rhs.key
            }
            .compactMap { phraseKey, canonical in
                guard let regex = phraseRegex(for: canonical) else { return nil }
                return (phraseKey, canonical, regex)
            }

        var groups: [String: Group] = [:]
        var phraseGroups: [String: Group] = [:]
        var technologyGroups: [String: Group] = [:]
        // The same spelling occurs in many turns. Its dictionary and family
        // classification is independent of the surrounding sentence.
        var eligibleForms: [String: (normalized: String, family: AbbreviationFamilies.Form?)?] = [:]

        // Pass 2: Collect occurrences of discovered phrases, built-in terms, and single-word terms.
        for index in analyses.indices {
            guard !Task.isCancelled else { return [] }
            let segment = analyses[index].segment
            let text = segment.text
            let ns = text as NSString
            let fullRange = NSRange(text.startIndex..., in: text)
            let protected = analyses[index].protected
            let personalPhrases = analyses[index].personalPhrases
            let hardBlocked = protected + personalPhrases + analyses[index].nonAbsorbableRanges
            var claimedPhraseRanges: [NSRange] = []
            if !compiledPhrases.isEmpty {
                for (phraseKey, canonical, regex) in compiledPhrases {
                    for match in regex.matches(in: text, range: fullRange) {
                        guard Range(match.range, in: text) != nil,
                              !hardBlocked.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                              !claimedPhraseRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
                        else { continue }
                        if analyses[index].taggedNames == nil {
                            analyses[index].taggedNames = contextualEntityRanges(in: text, using: tagger)
                        }
                        if analyses[index].taggedNames?.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) == true,
                           !TechnologyVocabulary.hasPrecedingCompanyCue(in: text, before: match.range, protecting: hardBlocked) {
                            continue
                        }
                        claimedPhraseRanges.append(match.range)
                        let matchedText = ns.substring(with: match.range)
                        phraseGroups[phraseKey, default: Group(text: canonical, score: 4)]
                            .occurrences.append(occurrence(match.range, in: segment, text: matchedText))
                    }
                }
            }

            var keptBuiltInRanges: [NSRange] = []
            for (match, absorbable) in analyses[index].builtIn {
                guard !absorbable || !claimedPhraseRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else {
                    continue
                }
                keptBuiltInRanges.append(match.range)
                let normalized = key(match.term)
                if !known.contains(normalized), !TechnologyVocabulary.isHiddenFromCandidates(match.term) {
                    technologyGroups[normalized, default: Group(text: match.term, score: 4)]
                        .occurrences.append(technologyOccurrence(match, in: segment))
                }
            }

            let literals = protected + personalPhrases + claimedPhraseRanges + keptBuiltInRanges
            for match in analyses[index].wordMatches {
                guard let range = Range(match.range, in: text),
                      !literals.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
                else { continue }
                let token = String(text[range])
                if eligibleForms[token] == nil {
                    // A lowercase or sentence-case function word can otherwise
                    // join an uppercase acronym through the case-folded key.
                    let plainFunctionWord = (AbbreviationFamilies.isRussianFunctionWord(token) || AbbreviationFamilies.isRussianNumeralHomograph(token)) && token != token.uppercased()
                    if (2...48).contains(token.count), token.contains(where: \.isLetter),
                       !plainFunctionWord, !known.contains(key(token)),
                       !isKnownApostropheInflection(token, known: known), families.known(token) == nil,
                       !TechnologyVocabulary.isHiddenFromCandidates(token),
                       !isDescriptiveCompound(token), !isSpokenFiller(token),
                       numericExpression.firstMatch(in: token, range: NSRange(location: 0, length: match.range.length)) == nil {
                        let family = families.form(token)
                        eligibleForms.updateValue((key(family?.base ?? token), family), forKey: token)
                    } else {
                        eligibleForms.updateValue(nil, forKey: token)
                    }
                }
                guard let entry = eligibleForms[token], let (normalized, family) = entry else { continue }

                let stem = family?.base ?? String(token.prefix { $0 != "'" && $0 != "’" })
                let score = signal(for: stem, normalized: key(stem), preceding: text[..<range.lowerBound])
                if score > 0 {
                    let entity = entityKey(stem)
                    // An acronym can have the same lowercase spelling as a dictionary word.
                    if family == nil, isCommonRussianWord(entity) || isCommonHyphenatedPhrase(entity) { continue }
                    var isEntity = isKnownEntityForm(stem) || speakers.contains(entity)
                    // Contextual tags can mistake acronyms and model names for entities.
                    if !isEntity, family == nil, !stem.contains(where: \.isNumber) {
                        isEntity = stem.first?.isUppercase == true && hasRussianSurnameEnding(entity)
                        isEntity = isEntity || hasPersonNameShape(stem, key: entity, in: text, at: range)
                        if !isEntity {
                            if analyses[index].taggedNames == nil {
                                analyses[index].taggedNames = contextualEntityRanges(in: text, using: tagger)
                            }
                            isEntity = analyses[index].taggedNames?.contains { NSIntersectionRange($0, match.range).length > 0 } == true
                        }
                    }
                    if isEntity, family != nil || !TechnologyVocabulary.hasPrecedingCompanyCue(
                        in: text, before: match.range, protecting: literals) { continue }
                }
                if score > (groups[normalized]?.score ?? 0) {
                    groups[normalized, default: Group(text: token)].score = score
                    groups[normalized, default: Group(text: token)].text = family?.base ?? token
                }
                groups[normalized, default: Group(text: family?.base ?? token)].occurrences.append(occurrence(match.range, in: segment, text: token, family: family))
            }
        }

        return groups.merging(phraseGroups) { _, phrase in phrase }
            .merging(technologyGroups) { _, validated in validated }
            .filter { $0.value.score >= 3 || ($0.value.score > 0 && $0.value.occurrences.count >= 2) }
            .sorted { lhs, rhs in
                if lhs.value.score != rhs.value.score { return lhs.value.score > rhs.value.score }
                if lhs.value.occurrences.count != rhs.value.occurrences.count {
                    return lhs.value.occurrences.count > rhs.value.occurrences.count
                }
                return lhs.key < rhs.key
            }
            .map { TermCandidate(id: $0.key, text: $0.value.text, occurrences: $0.value.occurrences) }
    }

    public static func matches(_ term: String, in segments: [TranscriptSegment], vocabulary: String = "") -> [TermOccurrence] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let numericSpelling = TechnologyVocabulary.canonicalNumericSpelling(trimmed)
        guard numericSpelling != nil || TechnologyVocabulary.isCanonical(trimmed) else {
            return literalMatches(trimmed, in: segments, vocabulary: vocabulary)
        }
        let technology = TechnologyVocabulary(personalVocabulary: vocabulary)
        let normalized = key(trimmed)
        let validated = collectMatches(in: segments) { segment in
            technology.matches(in: segment.text).filter {
                key($0.term) == normalized || (numericSpelling != nil && TechnologyVocabulary.canonicalNumericSpelling($0.term) == numericSpelling)
            }.map { technologyOccurrence($0, in: segment) }
        }
        guard numericSpelling != nil || TechnologyVocabulary.isHiddenFromCandidates(trimmed)
                || VocabularyDictionary.entries(in: vocabulary).contains(where: { key($0.text) == normalized }) else {
            return validated
        }
        // Include case variants of hidden terms and personal spellings that
        // the normalizer protects, alongside the validated aliases.
        let literal = literalMatches(trimmed, in: segments, vocabulary: vocabulary)
        var bySegment: [UUID: [NSRange: TermOccurrence]] = [:]
        for occurrence in literal + validated {
            bySegment[occurrence.segmentID, default: [:]][occurrence.range] = occurrence
        }
        return collectMatches(in: segments) { segment in
            bySegment[segment.id, default: [:]].values.sorted { $0.range.location < $1.range.location }
        }
    }

    private static func literalMatches(_ trimmed: String, in segments: [TranscriptSegment], vocabulary: String) -> [TermOccurrence] {
        let families = AbbreviationFamilies(vocabulary)
        let knownQuery = families.known(trimmed)
        let base = knownQuery.flatMap { $0.ending.isEmpty ? $0.base : nil } ?? trimmed
        let abbreviation = AbbreviationFamilies.isBase(base)
        if abbreviation || (TechnologyVocabulary.isCanonical(base) && TechnologyVocabulary.supportsEndings(for: base)) {
            let queryFamily = AbbreviationFamilies(base)
            let baseKey = key(base)
            var formsByToken: [String: AbbreviationFamilies.Form?] = [:]
            return collectMatches(in: segments) { segment in
                let text = segment.text
                let protected = TranscriptOrthography.literalRanges(in: text)
                return word.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                    guard let range = Range(match.range, in: text),
                          !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { return nil }
                    let token = String(text[range])
                    if formsByToken[token] == nil {
                        let form: AbbreviationFamilies.Form?
                        if abbreviation {
                            form = families.isExplicit(token) || families.hasKnownBase(token)
                                ? families.known(token) : queryFamily.known(token)
                        } else {
                            // A saved catalog name can protect its written span in
                            // the technology matcher while still taking endings.
                            form = AbbreviationFamilies.parse(token, as: base).flatMap { parsed in
                                let competingSpelling = key(token) != baseKey && families.isExplicit(token)
                                return !competingSpelling && !families.hasKnownBase(token) ? parsed : nil
                            }
                        }
                        formsByToken.updateValue(form, forKey: token)
                    }
                    guard let form = formsByToken[token] ?? nil, key(form.base) == baseKey else { return nil }
                    return occurrence(match.range, in: segment, text: token, family: form)
                }
            }
        }
        guard let expression = phraseRegex(for: trimmed) else { return [] }
        return collectMatches(in: segments) { segment in
            let text = segment.text
            let protected = TranscriptOrthography.literalRanges(in: text)
            return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> TermOccurrence? in
                guard let range = Range(match.range, in: text),
                      !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
                else { return nil }
                return occurrence(match.range, in: segment, text: String(text[range]))
            }
        }
    }

    private static func phraseRegex(for phrase: String) -> NSRegularExpression? {
        let words = phrase.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        let body = words.map { word in
            word.replacingOccurrences(of: "’", with: "'")
                .components(separatedBy: "'")
                .map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "['’]")
        }.joined(separator: #"\p{Zs}+"#)
        return try? NSRegularExpression(pattern: leadingBoundary + body + trailingBoundary, options: .caseInsensitive)
    }

    private static func collectMatches(in segments: [TranscriptSegment],
                                       find: (TranscriptSegment) -> [TermOccurrence]) -> [TermOccurrence] {
        var matches: [TermOccurrence] = []
        for segment in segments {
            guard !Task.isCancelled else { return [] }
            matches.append(contentsOf: find(segment))
        }
        return matches
    }

    public static func replacing(_ occurrences: [TermOccurrence], with replacement: String,
                                 in segments: [TranscriptSegment]) -> [TranscriptSegment]? {
        let replacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replacement.isEmpty, replacement.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let allowLiteralFallback = !preservesMixedEndings(in: occurrences)
        var pending = Dictionary(grouping: occurrences, by: \.segmentID)
        var result = segments
        for index in segments.indices {
            let segment = segments[index]
            guard let selected = pending.removeValue(forKey: segment.id) else { continue }
            let edited = NSMutableString(string: segment.text)
            var end = edited.length
            for item in selected.sorted(by: { $0.range.location > $1.range.location }) {
                guard item.source == segment.text, item.range.length > 0,
                      let range = Range(item.range, in: segment.text), NSMaxRange(item.range) <= end,
                      segment.text[range] == item.text else { return nil }
                guard let rendered = self.replacement(for: item, with: replacement, allowLiteralFallback: allowLiteralFallback) else { return nil }
                edited.replaceCharacters(in: item.range, with: rendered)
                end = item.range.location
            }
            result[index].text = edited as String
        }
        return pending.isEmpty ? result : nil
    }

    // Patch the selected contexts immediately. The corrected spelling can
    // have other occurrences, which are added by the subsequent search.
    static func correctedOccurrences(_ occurrences: [TermOccurrence], with replacement: String,
                                     in segments: [UUID: TranscriptSegment]) -> [TermOccurrence] {
        let allowLiteralFallback = !preservesMixedEndings(in: occurrences)
        var offsets: [UUID: Int] = [:]
        return occurrences.compactMap { item in
            guard let segment = segments[item.segmentID],
                  let rendered = self.replacement(for: item, with: replacement, allowLiteralFallback: allowLiteralFallback)
            else { return nil }
            let offset = offsets[item.segmentID, default: 0]
            let range = NSRange(location: item.range.location + offset, length: rendered.utf16.count)
            offsets[item.segmentID] = offset + range.length - item.range.length
            return occurrence(range, in: segment, text: rendered)
        }
    }

    // Keep the worklist in place after a correction. A reviewed spelling
    // that was already correct is resolved alongside the spans that changed.
    static func retainingCandidates(_ candidates: [TermCandidate], afterReplacing occurrences: [TermOccurrence],
                                    with replacement: String, in segmentsByID: [UUID: TranscriptSegment]) -> [TermCandidate] {
        let allowLiteralFallback = !preservesMixedEndings(in: occurrences)
        let edits = Dictionary(grouping: occurrences, by: \.segmentID).compactMapValues { occurrences in
            let offsets = occurrences.compactMap { occurrence -> (range: NSRange, offset: Int)? in
                guard let rendered = self.replacement(for: occurrence, with: replacement, allowLiteralFallback: allowLiteralFallback) else { return nil }
                return (occurrence.range, rendered.utf16.count - occurrence.range.length)
            }
            return offsets.isEmpty ? nil : offsets
        }
        let literals = edits.keys.reduce(into: [UUID: [NSRange]]()) { result, id in
            if let text = segmentsByID[id]?.text { result[id] = TranscriptOrthography.literalRanges(in: text) }
        }
        return candidates.compactMap { candidate in
            let retained = candidate.occurrences.compactMap { item -> TermOccurrence? in
                guard let segmentEdits = edits[item.segmentID] else { return item }
                var offset = 0
                var touchesEdit = false
                for edit in segmentEdits {
                    let start = item.range.location
                    let end = NSMaxRange(item.range)
                    if NSMaxRange(edit.range) <= start {
                        offset += edit.offset
                        touchesEdit = touchesEdit || NSMaxRange(edit.range) == start
                    } else if edit.range.location < end {
                        return nil
                    } else {
                        touchesEdit = touchesEdit || edit.range.location == end
                    }
                }
                guard let segment = segmentsByID[item.segmentID] else { return nil }
                let range = NSRange(location: item.range.location + offset, length: item.range.length)
                guard let protected = literals[item.segmentID],
                      !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                      let indices = Range(range, in: segment.text),
                      segment.text[indices] == item.text else { return nil }
                if touchesEdit {
                    let left = NSRange(location: range.location, length: 0)
                    let right = NSRange(location: NSMaxRange(range), length: 0)
                    guard leadingEdge.firstMatch(in: segment.text, options: .withTransparentBounds, range: left) != nil,
                          trailingEdge.firstMatch(in: segment.text, options: .withTransparentBounds, range: right) != nil
                    else { return nil }
                }
                return occurrence(range, in: segment, text: item.text, family: item.family)
            }
            guard !retained.isEmpty else { return nil }
            return TermCandidate(id: candidate.id, text: candidate.text, occurrences: retained)
        }
    }

    static func retainingCandidates(_ candidates: [TermCandidate], afterAdding term: String) -> [TermCandidate] {
        let known = Set(dictionaryForms(term).map(key))
        let families = AbbreviationFamilies(term)
        let technology = TechnologyVocabulary(personalVocabulary: term)
        let numericFamily = TechnologyVocabulary.canonicalNumericSpelling(term)
        let isPhrase = term.contains(where: \.isWhitespace)
        var phraseRangesBySegment: [UUID: [NSRange]] = [:]
        return candidates.compactMap { candidate in
            guard !known.contains(candidate.id), families.known(candidate.text) == nil else { return nil }
            if let numericFamily, TechnologyVocabulary.canonicalNumericSpelling(candidate.text) == numericFamily { return nil }
            let builtIn = TechnologyVocabulary.isCanonical(candidate.text)
            var knownSpellings: [TermOccurrence.Spelling: Bool] = [:]
            let retained = candidate.occurrences.filter { item in
                if knownSpellings[item.spelling] == nil {
                    let spokenBase = String(item.text.dropLast(item.family?.ending.count ?? 0))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "'’" + AbbreviationFamilies.hyphens))
                    knownSpellings[item.spelling] = known.contains(key(item.text))
                        || isKnownApostropheInflection(item.text, known: known)
                        || families.known(item.text) != nil
                        || (builtIn && technology.hasPersonalSpokenSpelling(spokenBase))
                }
                guard knownSpellings[item.spelling] == false else { return false }
                guard isPhrase else { return true }
                if phraseRangesBySegment[item.segmentID] == nil {
                    phraseRangesBySegment[item.segmentID] = technology.personalPhraseRanges(in: item.source)
                }
                return phraseRangesBySegment[item.segmentID]?.contains {
                    NSIntersectionRange($0, item.range).length > 0
                } != true
            }
            guard !retained.isEmpty else { return nil }
            if retained.count == candidate.occurrences.count { return candidate }
            return TermCandidate(id: candidate.id, text: candidate.text, occurrences: retained)
        }
    }

    // Replacement only depends on the spelling and the presence and value of
    // its ending. The form need not revalidate every occurrence on each key press.
    static func distinctSpellingCounts(in occurrences: [TermOccurrence]) -> [(sample: TermOccurrence, count: Int)] {
        var indices: [TermOccurrence.Spelling: Int] = [:]
        var result: [(sample: TermOccurrence, count: Int)] = []
        for occurrence in occurrences {
            if let index = indices[occurrence.spelling] {
                result[index].count += 1
            } else {
                indices[occurrence.spelling] = result.count
                result.append((occurrence, 1))
            }
        }
        return result
    }

    struct DictionaryAdditions {
        private var families: AbbreviationFamilies
        private var terms: Set<String>

        init(_ vocabulary: String) {
            families = AbbreviationFamilies(vocabulary)
            terms = Set(vocabulary.components(separatedBy: separators).map(key))
        }

        func termToAdd(_ term: String) -> String? {
            termToAdd(canonical: dictionaryTerm(term))
        }

        func termToAdd(canonical: String) -> String? {
            guard canonical.contains(where: \.isLetter), canonical.rangeOfCharacter(from: separators) == nil,
                  canonical.rangeOfCharacter(from: .newlines) == nil,
                  !terms.contains(key(canonical)),
                  families.known(canonical)?.ending.isEmpty ?? true else { return nil }
            return canonical
        }

        mutating func record(_ term: String) {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            terms.insert(key(trimmed))
            families.append(trimmed)
        }
    }

    public static func adding(_ term: String, to vocabulary: String) -> String {
        guard let trimmed = DictionaryAdditions(vocabulary).termToAdd(term) else { return vocabulary }
        if vocabulary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return trimmed }
        return vocabulary + (vocabulary.hasSuffix("\n") ? "" : "\n") + trimmed
    }

    public static func dictionaryTerm(_ term: String) -> String {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return explicitlyInflectedBase(trimmed) ?? AbbreviationFamilies.inferred(trimmed)?.base ?? trimmed
    }

    public static func preservesMixedEndings(in occurrences: [TermOccurrence]) -> Bool {
        guard occurrences.contains(where: { $0.family?.ending.isEmpty == false }) else { return false }
        return Set(occurrences.map { $0.family?.ending ?? "" }).count > 1
    }

    /// The preview and mutation share this renderer. Family edits keep each
    /// observed ending and accept an explicitly separated spelling.
    public static func replacement(for occurrence: TermOccurrence, with replacement: String) -> String? {
        self.replacement(for: occurrence, with: replacement, allowLiteralFallback: false)
    }

    public static func replacement(for occurrence: TermOccurrence, with replacement: String,
                                   in occurrences: [TermOccurrence]) -> String? {
        self.replacement(for: occurrence, with: replacement, allowLiteralFallback: !preservesMixedEndings(in: occurrences))
    }

    private static func replacement(for occurrence: TermOccurrence, with replacement: String,
                                    allowLiteralFallback: Bool) -> String? {
        let trimmed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .newlines) == nil else { return nil }
        guard let family = occurrence.family else { return trimmed }
        let base = explicitlyInflectedBase(trimmed) ?? trimmed
        guard !family.ending.isEmpty else { return base }
        if AbbreviationFamilies.isBase(base) {
            return AbbreviationFamilies.Form(base: base, ending: family.ending).text
        }
        if TechnologyVocabulary.supportsEndings(for: base) {
            return base
        }
        return allowLiteralFallback ? trimmed : nil
    }

    public static func replacementSearchTerm(for occurrences: [TermOccurrence], with replacement: String) -> String {
        guard occurrences.contains(where: { $0.family != nil }) else { return replacement }
        return explicitlyInflectedBase(replacement) ?? replacement
    }

    private static func explicitlyInflectedBase(_ term: String) -> String? {
        guard let separator = term.firstIndex(where: { ("'’" + AbbreviationFamilies.hyphens).contains($0) }) else { return nil }
        if let inferred = AbbreviationFamilies.inferred(term) { return inferred.base }
        let base = String(term[..<separator])
        let tail = String(term[term.index(after: separator)...])
        guard AbbreviationFamilies.ending(tail, numeric: false, separator: term[separator]) != nil,
              TechnologyVocabulary.supportsEndings(for: base) else { return nil }
        return base
    }

    static func dictionaryForms(_ term: String) -> [String] {
        let regular = RecognitionVocabulary.cyrillicInflections(of: term)
        // A consonant-ending Russian name keeps its stem in adjectives,
        // e.g. Сбер → сберовский. These spellings are already ordinary words.
        let derived = regular.contains(term + "а") ? AbbreviationFamilies.adjectiveSuffixes.map { term + $0 } : []
        return [term] + regular + derived
    }

    private static func isKnownApostropheInflection(_ token: String, known: Set<String>) -> Bool {
        guard let apos = token.lastIndex(where: { $0 == "'" || $0 == "’" }) else { return false }
        let stem = String(token[..<apos])
        let tail = String(token[token.index(after: apos)...])
        guard !stem.isEmpty, !tail.isEmpty,
              known.contains(key(stem)),
              AbbreviationFamilies.ending(tail, numeric: stem.first?.isNumber == true) != nil else {
            return false
        }
        return true
    }

    private static func key(_ term: String) -> String {
        term.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func entityKey(_ term: String) -> String {
        term.lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "‐", with: "-").replacingOccurrences(of: "‑", with: "-")
            .replacingOccurrences(of: "’", with: "'")
    }

    private static let knownEntityFormCache = BoundedCache<String, Bool>(countLimit: 4096)
    private static let commonRussianWordCache = BoundedCache<String, Bool>(countLimit: 4096)
    private static let entrenchedRussianNounCache = BoundedCache<String, Bool>(countLimit: 4096)
    private static let additionalCommonRussianForms: Set<String> = {
        var forms: Set<String> = [
            "финмодель", "финмодели", "финмоделью", "финмоделей", "финмоделям", "финмоделями", "финмоделях"
        ]
        for stem in ["фоллоу-ап", "фолоу-ап", "фоллоуап", "фолоуап", "кликаут", "клик-аут"] {
            for suffix in ["", "а", "у", "ом", "е", "ы", "ов", "ам", "ами", "ах"] {
                forms.insert(stem + suffix)
            }
        }
        return forms
    }()
    private static let protectedRoleHomophoneNouns: Set<String> = Set(
        ["", "а", "у", "ом", "е", "ы", "ов", "ам", "ами", "ах"].map { "продакт" + $0 }
    )
    private static let nounAdjSuffixes = [
        "ный", "ная", "ное", "ные", "ного", "ной",
        "овый", "овая", "овое", "овые",
        "евый", "евая", "евое", "евые",
        "ский", "ская", "ское", "ские",
        "ьный", "ьная", "ьное", "ьные",
        "ивный", "ивная", "ивное"
    ]

    static func isKnownEntityForm(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        return knownEntityFormCache.value(forKey: word) {
            containsSortedLine(entityKey(word), in: entityFormsData) || RussianGeoLexicon.isKnownGeoForm(word)
        }
    }

    private static let russianVowels: Set<Character> = Set("аеёиоуыэюя")
    private static let vocativeLeadIns: Set<String> = [
        "да", "нет", "ага", "угу", "окей", "ок", "ладно", "хорошо", "понял", "поняла", "понятно",
        "привет", "здравствуй", "здравствуйте", "слушай", "слушайте", "смотри", "смотрите",
        "подожди", "подождите", "погоди", "извини", "извините", "прости", "простите",
        "спасибо", "благодарю", "пожалуйста", "ну", "а", "ой", "эй", "кстати", "короче",
        "давай", "давайте", "погнали", "поехали", "подскажи", "подскажите", "скажи", "скажите",
        "расскажи", "расскажите", "покажи", "покажите", "скинь", "скиньте", "пришли", "пришлите",
        "верно", "точно", "согласен", "согласна", "конечно", "правда", "отлично", "супер",
        "ясно", "пока", "удачи", "алло", "ало", "хэй"
    ]
    private static let directVocativeLeadIns: Set<String> = [
        "привет", "здравствуй", "здравствуйте", "слушай", "слушайте",
        "подожди", "подождите", "погоди", "извини", "извините",
        "прости", "простите", "спасибо", "благодарю", "пока"
    ]

    private static func isPureRussianWord(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy {
            (0x410...0x44F).contains($0.value) || $0.value == 0x401 || $0.value == 0x451
        }
    }

    /// True for known Russian personal-name forms (including colloquial/short
    /// names like «Тём», «Тим», «Макс», «Ден», «Ром», «Дим», «Даш», «Саш»,
    /// «Вики») and productive Russian neo-vocative truncations whose base -а/-я
    /// diminutive is a known entity form (e.g. «Паш» ← «Паша», «Кост» ← «Костя»,
    /// «Кир» ← «Кира», «Юр» ← «Юра», «Ир» ← «Ира», «Иль» ← «Илья»).
    static func isShortPersonalNameForm(_ word: String) -> Bool {
        guard word.count >= 2, isPureRussianWord(word) else { return false }
        let folded = entityKey(word)
        if containsSortedLine(folded, in: entityFormsData) { return true }
        guard (2...6).contains(folded.count),
              let last = folded.last, !russianVowels.contains(last) else { return false }
        if containsSortedLine(folded + "а", in: entityFormsData)
            || containsSortedLine(folded + "я", in: entityFormsData) { return true }
        if last == "ь", folded.count >= 3,
           containsSortedLine(String(folded.dropLast()) + "я", in: entityFormsData) { return true }
        return false
    }

    /// Detects a capitalized Russian personal name used in direct address
    /// (vocative), e.g. «Да, Тём, посмотри», «Тим, ты здесь?», «Привет, Макс!»,
    /// «Спасибо, Паш», «Да, Вики, скинь ссылку».
    static func isVocativePersonalAddress(
        word: String,
        range: NSRange,
        in text: NSString,
        previousWord: String?,
        previousRange: NSRange?,
        nextWord: String?,
        nextRange: NSRange?
    ) -> Bool {
        guard word.first?.isUppercase == true, isShortPersonalNameForm(word) else { return false }
        let beforeStart = previousRange.map { NSMaxRange($0) } ?? 0
        let beforeLen = max(0, range.location - beforeStart)
        let before = text.substring(with: NSRange(location: beforeStart, length: beforeLen))
        let afterStart = NSMaxRange(range)
        let afterEnd = nextRange?.location ?? text.length
        let afterLen = max(0, afterEnd - afterStart)
        let after = text.substring(with: NSRange(location: afterStart, length: afterLen))
        let afterTrimmed = after.trimmingCharacters(in: .whitespaces)
        let prevLower = previousWord.map(entityKey)
        let prevIsRussian = previousWord.map(isPureRussianWord) ?? false
        let atSentenceStart = previousRange == nil || before.contains(where: { ".!?…\n\r".contains($0) })
        let hasCommaBefore = before.contains(",")
        let followedByComma = afterTrimmed.hasPrefix(",")
        let followedByExclamation = afterTrimmed.hasPrefix("!")
        let followedBySentenceEnd = afterTrimmed.isEmpty
            || afterTrimmed.first.map({ ".!?…;—–".contains($0) }) == true
        let nextStartsLowerRussian: Bool = {
            guard let nextWord, let first = nextWord.first else { return false }
            return first.isLowercase && isPureRussianWord(nextWord)
        }()

        if hasCommaBefore, followedByComma || followedBySentenceEnd {
            if let prevLower, vocativeLeadIns.contains(prevLower) { return true }
            let prevStartsLower = previousWord?.first?.isLowercase == true
            if prevIsRussian, prevStartsLower {
                if followedBySentenceEnd { return true }
                if followedByComma, nextWord == nil || nextStartsLowerRussian { return true }
            }
        }
        if atSentenceStart, followedByComma || followedByExclamation {
            if nextWord == nil || nextStartsLowerRussian || followedByExclamation { return true }
        }
        if !atSentenceStart, before.allSatisfy(\.isWhitespace),
           let prevLower, directVocativeLeadIns.contains(prevLower),
           followedByComma || followedBySentenceEnd || nextStartsLowerRussian {
            return true
        }
        return false
    }

    private static let surnameLastChars: Set<Character> = Set("внаеумйюхия")

    static func hasRussianSurnameEnding(_ key: String) -> Bool {
        guard key.count >= 4, let last = key.last, surnameLastChars.contains(last) else { return false }
        return russianSurname.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
    }

    static func isCommonRussianWord(_ word: String) -> Bool {
        guard !word.isEmpty, word.unicodeScalars.allSatisfy({ (0x430...0x44F).contains($0.value) || $0.value == 0x2D }) else {
            return false
        }
        return commonRussianWordCache.value(forKey: word) {
            if containsCommonForm(word) { return true }
            guard let particle = russianParticles.first(where: { word.hasSuffix($0) }) else { return false }
            return containsCommonForm(String(word.dropLast(particle.count)))
        }
    }

    static func isProtectedRoleNoun(_ foldedWord: String) -> Bool {
        protectedRoleHomophoneNouns.contains(foldedWord)
    }

    static func isEntrenchedRussianNoun(_ foldedWord: String) -> Bool {
        guard !foldedWord.isEmpty,
              foldedWord.unicodeScalars.allSatisfy({ (0x430...0x44F).contains($0.value) || $0.value == 0x2D }) else {
            return false
        }
        if protectedRoleHomophoneNouns.contains(foldedWord) { return true }
        guard !foldedWord.contains("-") else { return false }
        return entrenchedRussianNounCache.value(forKey: foldedWord) {
            guard containsCommonForm(foldedWord) else { return false }
            for stem in RecognitionVocabulary.cyrillicBaseStems(for: foldedWord) {
                guard containsCommonForm(stem) else { continue }
                let derivStem: String
                let caseEndings: [String]
                if stem.hasSuffix("а") {
                    derivStem = String(stem.dropLast())
                    caseEndings = ["ы", "е", "у", "ой", "ами"]
                } else if stem.hasSuffix("я") {
                    derivStem = String(stem.dropLast())
                    caseEndings = ["и", "е", "ю", "ей", "ями"]
                } else if stem.hasSuffix("ь") {
                    derivStem = String(stem.dropLast())
                    caseEndings = ["и", "е", "ю", "ей", "ью"]
                } else {
                    derivStem = stem
                    caseEndings = ["а", "у", "ом", "е", "ы", "ов"]
                }
                guard derivStem.count >= 3 else { continue }
                var caseHits = 0
                for ending in caseEndings where containsCommonForm(derivStem + ending) {
                    caseHits += 1
                    if caseHits >= 3 { break }
                }
                guard caseHits >= 3 else { continue }
                if nounAdjSuffixes.contains(where: { containsCommonForm(derivStem + $0) }) {
                    return true
                }
            }
            return false
        }
    }

    private static func isCommonHyphenatedPhrase(_ word: String) -> Bool {
        let parts = word.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { !$0.isEmpty && isCommonRussianWord(String($0)) }
    }

    /// Written abbreviations and foreign modifiers combine freely with Russian
    /// words. Their case forms do not establish a new name for each compound.
    private static func isDescriptiveCompound(_ token: String) -> Bool {
        guard let hyphen = token.lastIndex(where: { "-‐‑".contains($0) }) else { return false }
        let head = token[..<hyphen]
        let tail = token[token.index(after: hyphen)...]
        guard !head.isEmpty, !tail.isEmpty, tail.allSatisfy(\.isLowercase),
              AbbreviationFamilies.inferred(token) == nil,
              AbbreviationFamilies.isBase(String(head)) || head.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return false }
        let word = entityKey(String(tail))
        return isCommonRussianWord(word) || AbbreviationFamilies.ending(word, numeric: false) != nil
    }

    private static func isSpokenFiller(_ token: String) -> Bool {
        token.first?.isASCII == true && token.first?.isLetter == true && !AbbreviationFamilies.isBase(token)
            && BackchannelLanguage.russianSpelling(ofFiller: token) != nil
    }

    private static func hasPersonNameShape(_ word: String, key: String, in text: String, at range: Range<String.Index>) -> Bool {
        // A speaker name can run into a role separated by a hyphen.
        let parts = word.split(whereSeparator: { "-‐‑".contains($0) })
        if parts.count == 2 {
            for index in parts.indices {
                let name = parts[index], role = parts[1 - index]
                if name.first?.isUppercase == true, containsSortedLine(entityKey(String(name)), in: entityFormsData),
                   role == role.lowercased(), personRole.firstMatch(in: String(role), range: NSRange(location: 0, length: role.utf16.count)) != nil {
                    return true
                }
            }
        }
        guard word.first?.isUppercase == true else { return false }

        // A known name written with a different vowel can mark a direct address.
        if key.contains("э"), containsSortedLine(key.replacingOccurrences(of: "э", with: "е"), in: entityFormsData),
           text[..<range.lowerBound].last(where: { !$0.isWhitespace }) == ",",
           text[range.upperBound...].first(where: { !$0.isWhitespace }) == "," { return true }

        // Speech recognition can attach the pronoun to a name and then
        // transcribe it again nearby. Keep unsupported lookalikes eligible.
        guard let subject = ["она", "он"].first(where: key.hasSuffix),
              containsSortedLine(String(key.dropLast(subject.count)), in: entityFormsData) else { return false }
        let following = text[range.upperBound...].prefix(96)
        return repeatedPersonSubject.firstMatch(in: String(following),
            range: NSRange(location: 0, length: following.utf16.count)) != nil
    }

    private static func containsCommonForm(_ word: String) -> Bool {
        additionalCommonRussianForms.contains(word) || containsSortedLine(word, in: commonForms)
    }

    private static func containsSortedLine(_ word: String, in data: Data) -> Bool {
        guard !word.isEmpty, !data.isEmpty else { return false }
        let query = Array(word.utf8)
        // The resource is sorted UTF-8, one form per line. Search the bytes
        // directly to avoid creating millions of strings on first use.
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var lower = 0
            var upper = bytes.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                var start = middle
                var end = middle
                while start > lower, bytes[start - 1] != 0x0A { start -= 1 }
                while end < upper, bytes[end] != 0x0A { end += 1 }
                let form = bytes[start..<end]
                if form.elementsEqual(query) { return true }
                if form.lexicographicallyPrecedes(query) {
                    lower = end + 1
                } else {
                    upper = start
                }
            }
            return false
        }
    }

    private static func speakerNameForms(in segments: [TranscriptSegment]) -> Set<String> {
        let labels = Set(segments.map(\.speaker))
        return Set(labels.flatMap { label -> [String] in
            guard label != "Собеседники", !label.contains(where: \.isNumber) else { return [] }
            return word.matches(in: label, range: NSRange(label.startIndex..., in: label)).compactMap { match in
                guard let range = Range(match.range, in: label), label[range].count >= 3 else { return nil }
                return entityKey(String(label[range]))
            }
        })
    }

    private static func contextualEntityRanges(in text: String, using tagger: NLTagger) -> [NSRange] {
        tagger.string = text
        var names: [NSRange] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName || tag == .placeName { names.append(NSRange(range, in: text)) }
            return true
        }
        return names
    }

    private static func occurrence(_ range: NSRange, in segment: TranscriptSegment, text: String,
                                   family: AbbreviationFamilies.Form? = nil) -> TermOccurrence {
        TermOccurrence(segmentID: segment.id, range: range, text: text, family: family, source: segment.text)
    }

    private static func technologyOccurrence(_ match: TechnologyVocabulary.Match, in segment: TranscriptSegment) -> TermOccurrence {
        let supportsEndings = AbbreviationFamilies.isBase(match.term) || TechnologyVocabulary.supportsEndings(for: match.term)
        let family = supportsEndings ? AbbreviationFamilies.Form(base: match.term, ending: match.ending) : nil
        return occurrence(match.range, in: segment, text: (segment.text as NSString).substring(with: match.range), family: family)
    }

    private static func signal(for token: String, normalized: String, preceding: Substring) -> Int {
        let letters = token.filter(\.isLetter)
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return 4 }
        if token.contains(where: \.isNumber) || (letters.first?.isLowercase == true && letters.contains(where: \.isUppercase)) {
            return 3
        }
        if phraseStopwordsLatin.contains(normalized) { return 0 }
        if token.first?.isUppercase == true,
           let previous = preceding.last(where: { !$0.isWhitespace && !"«“\"'([—".contains($0) }),
           !sentenceBreaks.contains(previous) {
            return 3
        }
        if (letters.contains(where: \.isUppercase) && token.contains(where: { "-‐‑".contains($0) })) ||
            (token.count >= 4 && token.allSatisfy({ $0.isASCII && $0.isLetter })) {
            return 1
        }
        return 0
    }

    /// Precomputed dictionary lookup for Term Review suggestions and 1-click quick-bind.
    /// Keeps WordPrefixQuery prefix matches first in original dictionary order, then adds
    /// ranked matches by learned hints, stem/homoglyph/ё, phonetics, and 1-edit near-misses.
    public struct DictionarySuggestionIndex: Sendable {
        private struct Entry: Sendable {
            let text: String
            let folded: String
            let foldedChars: [Character]
            let digits: String
            let compactCuratedAliases: Set<String>
            let isSingleWord: Bool
            let isCyrillicSingleWord: Bool
            let isLatinSingleWord: Bool
            let isCyrillicAcronym: Bool
            let isLatinAcronym: Bool
        }

        private static let sortedDerivedEndings = AbbreviationFamilies.derivedEndings.sorted { $0.count > $1.count }
        private static let spokenDigitSubstrings: [Character: [String]] = [
            "0": ["ноль", "нуль", "зеро", "зиро", "zero"],
            "1": ["один", "одна", "одно", "ван", "уан", "one"],
            "2": ["два", "две", "двух", "дву", "ту", "two"],
            "3": ["три", "трех", "фри", "three"],
            "4": ["четыре", "фор", "four"],
            "5": ["пять", "файв", "five"],
            "6": ["шесть", "сикс", "six"],
            "7": ["семь", "севен", "сэвен", "seven"],
            "8": ["восемь", "эйт", "eight"],
            "9": ["девять", "найн", "nine"]
        ]

        private let entries: [Entry]
        private let exactTexts: Set<String>
        private let entriesByFolded: [String: [Int]]
        private let entriesByFoldedNoSep: [String: [Int]]
        private let entriesByInflectedKey: [String: [Int]]
        private let entriesByPhoneticKey: [String: [Int]]
        private let entriesByNeutralPhoneticKey: [String: [Int]]
        private let latinAcronymIndices: [Int]
        private let cyrillicAcronymIndices: [Int]
        private let numericAcronymIndices: [Int]
        private let latinBrandSkeletonsByBucket: [Character: [(index: Int, skeleton: String)]]
        private let singleWordByFirstChar: [Character: [Int]]
        private let learnedByKey: [String: [Int]]
        private let families: AbbreviationFamilies

        public init(vocabulary: String, learnedHints: [String: [String]] = [:]) {
            var seenExact: Set<String> = []
            var builtEntries: [Entry] = []
            var indexByText: [String: Int] = [:]
            var byFolded: [String: [Int]] = [:]
            var byFoldedNoSep: [String: [Int]] = [:]
            var byInflected: [String: [Int]] = [:]
            var byPhonetic: [String: [Int]] = [:]
            var byNeutralPhonetic: [String: [Int]] = [:]
            var latinAcronyms: [Int] = []
            var cyrillicAcronyms: [Int] = []
            var numericAcronyms: [Int] = []
            var latinBrandsByBucket: [Character: [(index: Int, skeleton: String)]] = [:]
            var byFirstChar: [Character: [Int]] = [:]

            func appendUnique(_ idx: Int, to table: inout [String: [Int]], key: String) {
                if table[key]?.contains(idx) != true {
                    table[key, default: []].append(idx)
                }
            }

            let rawEntries = VocabularyDictionary.entries(in: vocabulary)
            builtEntries.reserveCapacity(rawEntries.count)
            for raw in rawEntries where seenExact.insert(raw.text).inserted {
                let text = raw.text
                let idx = builtEntries.count
                let folded = TranscriptTerms.entityKey(text)
                let foldedChars = Array(folded)
                let isSingleWord = !folded.contains(" ")
                let isCyrillicSingle = isSingleWord && Self.isPureCyrillic(folded)
                let isLatinSingle = isSingleWord && Self.isPureLatin(folded)
                let isLatinAcr = (3...6).contains(text.count)
                    && text.allSatisfy { ("A"..."Z").contains($0) }
                    && !TranscriptTerms.isLatinStopword(folded)
                let isCyrillicAcr = (3...6).contains(text.count)
                    && text.unicodeScalars.allSatisfy {
                        (0x410...0x42F).contains($0.value) || $0.value == 0x401
                    }
                    && !AbbreviationFamilies.isRussianNumeralHomograph(text)
                    && !AbbreviationFamilies.isRussianFunctionWord(text)
                    && !TranscriptTerms.isCommonRussianWord(folded)
                let isNumericAcr = text.first?.isNumber == true && AbbreviationFamilies.isBase(text)
                let digits = Self.digitsOnly(folded)
                let curatedAliases = TechnologyVocabulary.curatedSpokenAliases(for: text)
                let compactAliases: Set<String> = digits.isEmpty
                    ? []
                    : Set(curatedAliases.map(Self.compactKey).filter { !$0.isEmpty })
                builtEntries.append(Entry(
                    text: text,
                    folded: folded,
                    foldedChars: foldedChars,
                    digits: digits,
                    compactCuratedAliases: compactAliases,
                    isSingleWord: isSingleWord,
                    isCyrillicSingleWord: isCyrillicSingle,
                    isLatinSingleWord: isLatinSingle,
                    isCyrillicAcronym: isCyrillicAcr,
                    isLatinAcronym: isLatinAcr
                ))
                indexByText[text] = idx
                appendUnique(idx, to: &byFolded, key: folded)

                let noSep = folded.filter { $0.isLetter || $0.isNumber }
                if noSep.count >= 4 && noSep != folded {
                    appendUnique(idx, to: &byFoldedNoSep, key: noSep)
                }

                for form in TranscriptTerms.dictionaryForms(text) {
                    appendUnique(idx, to: &byInflected, key: TranscriptTerms.entityKey(form))
                }

                if isLatinAcr { latinAcronyms.append(idx) }
                if isCyrillicAcr { cyrillicAcronyms.append(idx) }
                if isNumericAcr { numericAcronyms.append(idx) }
                if isLatinSingle && !isLatinAcr && foldedChars.count >= 6 {
                    let skel = RecognitionContext.consonantSkeleton(text)
                    if skel.count >= 4, let bucket = RecognitionContext.articulatoryBucketKey(skel) {
                        latinBrandsByBucket[bucket, default: []].append((idx, skel))
                    }
                }
                if (isCyrillicSingle || isLatinSingle), foldedChars.count >= 5, let first = foldedChars.first {
                    byFirstChar[first, default: []].append(idx)
                }

                var rawSounds: [String] = []
                if isCyrillicSingle {
                    rawSounds.append(folded)
                }
                if !isCyrillicSingle || isCyrillicAcr {
                    rawSounds.append(contentsOf: SpokenVocabulary.phoneticVariants(for: text))
                }
                rawSounds.append(contentsOf: curatedAliases)
                for sound in rawSounds {
                    let pk = SpokenVocabulary.phoneticKey(sound)
                    guard pk.count >= 3 else { continue }
                    appendUnique(idx, to: &byPhonetic, key: pk)
                    if pk.count >= 4, pk.last == "A" || pk.last == "E" {
                        appendUnique(idx, to: &byPhonetic, key: String(pk.dropLast()))
                    }
                    let nk = pk.replacingOccurrences(of: "E", with: "A")
                    if nk.count >= 4 && Self.phoneticConsonantCount(nk) >= 2 {
                        appendUnique(idx, to: &byNeutralPhonetic, key: nk)
                        if nk.count >= 5 && nk.last == "A" {
                            let stripped = String(nk.dropLast())
                            if Self.phoneticConsonantCount(stripped) >= 2 {
                                appendUnique(idx, to: &byNeutralPhonetic, key: stripped)
                            }
                        }
                    }
                }
            }

            var learned: [String: [Int]] = [:]
            if !learnedHints.isEmpty {
                for (observedKey, targets) in LearnedTermHints.invertedIndex(learnedHints, vocabulary: vocabulary) {
                    let indices = targets.compactMap { indexByText[$0] }
                    if !indices.isEmpty {
                        learned[observedKey] = indices
                    }
                }
            }

            self.entries = builtEntries
            self.exactTexts = seenExact
            self.entriesByFolded = byFolded
            self.entriesByFoldedNoSep = byFoldedNoSep
            self.entriesByInflectedKey = byInflected
            self.entriesByPhoneticKey = byPhonetic
            self.entriesByNeutralPhoneticKey = byNeutralPhonetic
            self.latinAcronymIndices = latinAcronyms
            self.cyrillicAcronymIndices = cyrillicAcronyms
            self.numericAcronymIndices = numericAcronyms
            self.latinBrandSkeletonsByBucket = latinBrandsByBucket
            self.singleWordByFirstChar = byFirstChar
            self.learnedByKey = learned
            self.families = AbbreviationFamilies(vocabulary)
        }

        public func suggestions(for query: String, smartLimit: Int = 6) -> [String] {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !entries.isEmpty else { return [] }
            var results: [String] = []
            var seen: Set<Int> = []
            if let prefixQuery = WordPrefixQuery(trimmed) {
                for (idx, entry) in entries.enumerated() where entry.text != trimmed && prefixQuery.matches(entry.text) {
                    if seen.insert(idx).inserted {
                        results.append(entry.text)
                    }
                }
            }
            if smartLimit > 0 {
                let smart = smartMatchIndices(for: trimmed, excluding: seen, limit: smartLimit)
                for idx in smart {
                    results.append(entries[idx].text)
                }
            }
            return results
        }

        /// Returns a high-confidence dictionary target for an observed candidate spelling,
        /// excluding loose word-prefix expansions (e.g. MapKit -> MapKit Enterprise).
        public func bestMatch(for candidate: String) -> String? {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !entries.isEmpty, !exactTexts.contains(trimmed) else { return nil }
            guard let idx = smartMatchIndices(for: trimmed, excluding: [], limit: 1).first else { return nil }
            return entries[idx].text
        }

        private func smartMatchIndices(for trimmed: String, excluding alreadySeen: Set<Int>, limit: Int) -> [Int] {
            var matched: [Int] = []
            var seen = alreadySeen
            func record(_ idx: Int) -> Bool {
                guard entries[idx].text != trimmed, seen.insert(idx).inserted else { return false }
                matched.append(idx)
                return matched.count >= limit
            }
            func recordAll(_ indices: [Int]?) -> Bool {
                guard let indices else { return false }
                for idx in indices {
                    if record(idx) { return true }
                }
                return false
            }

            let queryBase = Self.stripApostropheEnding(trimmed)
            let queryFolded = TranscriptTerms.entityKey(trimmed)
            let queryBaseFolded = TranscriptTerms.entityKey(queryBase)

            // Tier 1: Learned correction hints.
            if recordAll(learnedByKey[LearnedTermHints.normalizedKey(trimmed)]) { return matched }
            if queryBase != trimmed, recordAll(learnedByKey[LearnedTermHints.normalizedKey(queryBase)]) { return matched }

            // Tier 2: Exact folded / ё↔е / family / inflection / mixed-script homoglyph / separator-free.
            if recordAll(entriesByFolded[queryFolded]) { return matched }
            if queryBaseFolded != queryFolded, recordAll(entriesByFolded[queryBaseFolded]) { return matched }
            if let known = families.known(trimmed), recordAll(entriesByFolded[TranscriptTerms.entityKey(known.base)]) {
                return matched
            }
            if recordAll(entriesByInflectedKey[queryFolded]) { return matched }
            if queryBaseFolded != queryFolded, recordAll(entriesByInflectedKey[queryBaseFolded]) { return matched }
            if let variants = RecognitionVocabulary.mixedScriptHomoglyphVariants(of: queryBase) {
                for variant in variants {
                    if recordAll(entriesByFolded[TranscriptTerms.entityKey(variant)]) { return matched }
                }
            }
            let queryNoSep = queryBaseFolded.filter { $0.isLetter || $0.isNumber }
            if queryNoSep.count >= 4 {
                if recordAll(entriesByFolded[queryNoSep]) { return matched }
                if recordAll(entriesByFoldedNoSep[queryNoSep]) { return matched }
            }

            let isLowercaseCommonWord = queryBase.first?.isUppercase != true
                && TranscriptTerms.isCommonRussianWord(queryBaseFolded)
            let isCommonOrEntity = isLowercaseCommonWord
                || AbbreviationFamilies.isRussianFunctionWord(queryBaseFolded)
                || TranscriptTerms.isKnownEntityForm(queryBase)
            guard !isCommonOrEntity, queryBase.filter(\.isLetter).count >= 2 else { return matched }

            // Tier 3: Phonetic match (exact phonetic key first, then vowel-neutralized).
            let stems = Self.phoneticQueryStems(for: queryBase, folded: queryBaseFolded)
            let queryDigits = Self.digitsOnly(queryBaseFolded)
            let queryCompactStems: Set<String> = queryDigits.isEmpty
                ? Set(stems.map(Self.compactKey).filter { !$0.isEmpty })
                : []
            func recordPhonetic(_ indices: [Int]?) -> Bool {
                guard let indices else { return false }
                for idx in indices {
                    guard Self.isPhoneticDigitCompatible(
                        entries[idx],
                        queryDigits: queryDigits,
                        queryFolded: queryBaseFolded,
                        queryCompactStems: queryCompactStems
                    ) else { continue }
                    if record(idx) { return true }
                }
                return false
            }
            var neutralKeys: [String] = []
            var seenNeutral: Set<String> = []
            for stem in stems {
                var sounds: [String] = Self.isPureCyrillic(stem) ? [stem] : SpokenVocabulary.phoneticVariants(for: stem)
                if !queryDigits.isEmpty {
                    sounds.append(stem)
                }
                for sound in sounds {
                    let pk = SpokenVocabulary.phoneticKey(sound)
                    guard pk.count >= 3 else { continue }
                    if recordPhonetic(entriesByPhoneticKey[pk]) { return matched }
                    if pk.count >= 4, pk.last == "A" || pk.last == "E",
                       recordPhonetic(entriesByPhoneticKey[String(pk.dropLast())]) { return matched }
                    let nk = pk.replacingOccurrences(of: "E", with: "A")
                    if nk.count >= 4 && Self.phoneticConsonantCount(nk) >= 2 && seenNeutral.insert(nk).inserted {
                        neutralKeys.append(nk)
                    }
                }
            }
            for nk in neutralKeys {
                if recordPhonetic(entriesByNeutralPhoneticKey[nk]) { return matched }
                if nk.count >= 5 && nk.last == "A" {
                    let stripped = String(nk.dropLast())
                    if Self.phoneticConsonantCount(stripped) >= 2,
                       recordPhonetic(entriesByNeutralPhoneticKey[stripped]) { return matched }
                }
            }

            // Tier 4: Acronym near-miss & 1-edit single-word typo.
            if (2...7).contains(queryBase.count), queryBase.allSatisfy({ ("A"..."Z").contains($0) }) {
                for idx in latinAcronymIndices {
                    if RecognitionContext.isLatinAcronymNearMiss(queryBase, of: entries[idx].text, families: families) {
                        if record(idx) { return matched }
                    }
                }
            }
            if queryBase.first?.isNumber == true, !families.isExplicit(queryBase), !numericAcronymIndices.isEmpty {
                let queryHasLatin = queryBase.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
                var sameScript: [Int] = []
                var otherScript: [Int] = []
                for idx in numericAcronymIndices {
                    let target = entries[idx].text
                    if AbbreviationFamilies.isNumericAcronymNearMiss(
                        queryBase, of: AbbreviationFamilies.Form(base: target, ending: ""), allowEndingMismatch: true
                    ) {
                        let targetHasLatin = target.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
                        if targetHasLatin == queryHasLatin {
                            sameScript.append(idx)
                        } else {
                            otherScript.append(idx)
                        }
                    }
                }
                if recordAll(sameScript) { return matched }
                if recordAll(otherScript) { return matched }
            }
            if (3...6).contains(queryBase.count),
               queryBase.unicodeScalars.allSatisfy({ (0x410...0x42F).contains($0.value) || $0.value == 0x401 }),
               !families.isExplicit(queryBase),
               !TranscriptTerms.isCommonRussianWord(queryBaseFolded),
               !AbbreviationFamilies.isRussianFunctionWord(queryBaseFolded),
               !AbbreviationFamilies.isRussianNumeralHomograph(queryBaseFolded),
               !RecognitionVocabulary.isCommonITNoun(queryBaseFolded) {
                let queryChars = Array(queryBaseFolded)
                for idx in cyrillicAcronymIndices {
                    let entryChars = entries[idx].foldedChars
                    if (queryChars.first == entryChars.first || queryChars.last == entryChars.last),
                       Self.editDistanceIsOne(queryChars, entryChars) {
                        if record(idx) { return matched }
                    }
                }
            }
            if !queryBaseFolded.contains(" "),
               !latinBrandSkeletonsByBucket.isEmpty,
               !families.isExplicit(queryBase),
               RecognitionContext.isNonLexicalLatinNearMissSpan(queryBase) {
                let querySkels = RecognitionContext.nearMissSkeletons(for: queryBase)
                var uniqueBrands: [Int] = []
                var seenBrands: Set<Int> = []
                for skel in querySkels where skel.count >= 3 {
                    guard let bucket = RecognitionContext.articulatoryBucketKey(skel),
                          let candidates = latinBrandSkeletonsByBucket[bucket] else { continue }
                    for (idx, entrySkel) in candidates {
                        let matchedBrand = skel == entrySkel
                            || (entrySkel.count == 4 && skel.count == 3
                                && skel.prefix(2) == entrySkel.prefix(2)
                                && RecognitionContext.isSubsequence(skel, of: entrySkel))
                        if matchedBrand, seenBrands.insert(idx).inserted {
                            uniqueBrands.append(idx)
                        }
                    }
                }
                if uniqueBrands.count == 1, record(uniqueBrands[0]) { return matched }
            }
            if !queryBaseFolded.contains(" ") {
                let isCyrillicQuery = Self.isPureCyrillic(queryBaseFolded)
                let isLatinQuery = Self.isPureLatin(queryBaseFolded)
                if isCyrillicQuery || isLatinQuery {
                    let typoStems = isCyrillicQuery
                        ? Self.cyrillicStemCandidates(for: queryBaseFolded)
                        : [queryBaseFolded]
                    for stem in typoStems where stem.count >= 5 {
                        guard let first = stem.first, let bucket = singleWordByFirstChar[first] else { continue }
                        let stemChars = Array(stem)
                        for idx in bucket {
                            let entry = entries[idx]
                            guard (isCyrillicQuery && entry.isCyrillicSingleWord)
                                || (isLatinQuery && entry.isLatinSingleWord) else { continue }
                            if Self.editDistanceIsOne(stemChars, entry.foldedChars) {
                                if record(idx) { return matched }
                            }
                        }
                    }
                }
            }
            return matched
        }

        private static func stripApostropheEnding(_ text: String) -> String {
            guard let apos = text.lastIndex(where: { $0 == "'" || $0 == "’" }) else { return text }
            let stem = String(text[..<apos])
            let tail = String(text[text.index(after: apos)...])
            guard !stem.isEmpty,
                  AbbreviationFamilies.ending(tail, numeric: stem.first?.isNumber == true) != nil else { return text }
            return stem
        }

        private static func phoneticQueryStems(for original: String, folded: String) -> [String] {
            if isPureCyrillic(folded) {
                return cyrillicStemCandidates(for: folded)
            }
            return [original]
        }

        private static func cyrillicStemCandidates(for folded: String) -> [String] {
            var stems: [String] = [folded]
            var seen: Set<String> = [folded]
            for base in RecognitionVocabulary.cyrillicBaseStems(for: folded) where base.count >= 3 && seen.insert(base).inserted {
                stems.append(base)
            }
            for suffix in sortedDerivedEndings where folded.hasSuffix(suffix) {
                let stem = String(folded.dropLast(suffix.count))
                if stem.count >= 3 && seen.insert(stem).inserted {
                    stems.append(stem)
                }
            }
            return stems
        }

        private static func phoneticConsonantCount(_ key: String) -> Int {
            key.reduce(0) { count, ch in count + ((ch == "A" || ch == "E") ? 0 : 1) }
        }

        private static func digitsOnly(_ text: String) -> String {
            var result = ""
            for ch in text where ch.isASCII && ch.isNumber {
                result.append(ch)
            }
            return result
        }

        private static func compactKey(_ text: String) -> String {
            var result = ""
            for ch in TranscriptTerms.entityKey(text) where ch.isLetter || ch.isNumber {
                result.append(ch)
            }
            return result
        }

        private static func isPhoneticDigitCompatible(
            _ entry: Entry,
            queryDigits: String,
            queryFolded: String,
            queryCompactStems: Set<String>
        ) -> Bool {
            if !queryDigits.isEmpty {
                return entry.digits == queryDigits
            }
            guard !entry.digits.isEmpty else { return true }
            if !entry.compactCuratedAliases.isDisjoint(with: queryCompactStems) {
                return true
            }
            return containsSpokenDigits(in: queryFolded, digits: entry.digits)
        }

        private static func containsSpokenDigits(in queryFolded: String, digits: String) -> Bool {
            for ch in digits {
                guard let words = spokenDigitSubstrings[ch],
                      words.contains(where: { queryFolded.contains($0) }) else {
                    return false
                }
            }
            return true
        }

        private static func isPureCyrillic(_ text: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy {
                (0x430...0x44F).contains($0.value) || $0.value == 0x451 || $0.value == 0x2D
            }
        }

        private static func isPureLatin(_ text: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy {
                (97...122).contains($0.value) || $0.value == 0x2D
            }
        }

        private static func editDistanceIsOne(_ lhs: [Character], _ rhs: [Character]) -> Bool {
            let m = lhs.count
            let n = rhs.count
            if abs(m - n) > 1 { return false }
            if m == n {
                var diffs = 0
                for i in 0..<m where lhs[i] != rhs[i] {
                    diffs += 1
                    if diffs > 1 { return false }
                }
                return diffs == 1
            }
            let shorter = m < n ? lhs : rhs
            let longer = m < n ? rhs : lhs
            var i = 0
            var j = 0
            var skipped = false
            while i < shorter.count && j < longer.count {
                if shorter[i] == longer[j] {
                    i += 1
                    j += 1
                } else {
                    if skipped { return false }
                    skipped = true
                    j += 1
                }
            }
            return true
        }
    }
}
