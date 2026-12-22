import Foundation

/// Prepared once per user vocabulary. Built-in terms are matched locally and
/// never saved as extra preference entries.
struct SpokenVocabulary {
    static func mergingSpeakerNames(vocabulary: String, speakerNames: [String]) -> String {
        func key(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: "ё", with: "е")
        }
        let existing = vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var known = Set(existing.map(key))
        let generic: Set<String> = ["я", "вы", "собеседник", "спикер", "участник", "speaker", "host", "guest",
                                    "да", "нет", "ок", "окей", "угу", "ага", "неизвестный", "unknown"]
        let accepted = speakerNames.compactMap { raw -> String? in
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let folded = key(name)
            let label = folded.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression)
            let words = folded.split(whereSeparator: { !$0.isLetter }).map(String.init)
            guard !name.isEmpty, name.count <= 40, !generic.contains(label),
                  words.allSatisfy({ !generic.contains($0) }),
                  name.filter(\.isLetter).count >= 3, !name.allSatisfy(\.isNumber),
                  name.range(of: #"^\p{L}\.?$"#, options: .regularExpression) == nil else { return nil }
            return known.insert(folded).inserted ? name : nil
        }
        return (existing + accepted).joined(separator: ", ")
    }

    private struct KeyInfo {
        let key: String
        let scalars: [UInt32]
        let mask: UInt64
    }

    private struct Entry {
        var term: String
        var keys: Set<String>
        var keyInfos: [KeyInfo]
        var vowelStemKeys: Set<String>
        var pronunciations: Set<String>
        var initialism: Bool
        var preservesDerivedEndings: Bool
        var cyrillicSpelling: String?
        var protectsEntrenchedRussianNouns: Bool
    }
    private struct Word {
        var text: String
        var range: NSRange

        var isOrdinaryRussian: Bool {
            let lower = text.lowercased().replacingOccurrences(of: "ё", with: "е")
            return AbbreviationFamilies.isRussianFunctionWord(lower)
                || TranscriptTerms.isCommonRussianWord(lower)
                || TranscriptTerms.isProtectedRoleNoun(lower)
        }
    }
    private static let vowelDeclensionEndings = ["ами", "ам", "ах", "ою", "ой", "ею", "ей", "ы", "и", "е", "у", "ю"]
    private struct TermVerificationInfo {
        let term: String
        let lower: String
        let foldedLetters: String
        let soundKey: String
        let articulatoryKeys: [String]
        let articulatoryFirstTwo: Set<UInt64>
        let twoConsonantSkeleton: String?
        let initialismKeys: Set<String>
        let initialismKeyScalars: [[UInt32]]
        let foldedLettersScalars: [UInt32]
        let foldedLettersMask: UInt64
        let lowerScalars: [UInt32]
        let lowerMask: UInt64
        let soundKeyScalars: [UInt32]
        let soundKeyMask: UInt64
        let containsTerm: RecognitionVocabulary.ContainsTerm
        let isRussian: Bool
        let hasCyrillicLetters: Bool
        let isFunctionWordBase: Bool
        let isNumericAcronym: Bool
        let isNumericForm: Bool
        let eligibleForNearMiss: Bool
    }
    private struct FocusedNameMatcher {
        let name: String
        let foldedNeedle: String
        let regex: NSRegularExpression
    }
    private struct CyrillicInflectionCandidate {
        let term: String
        let termFolded: String
        let inflection: String
        let infFolded: String
    }
    private struct CyrillicLengthFirstKey: Hashable {
        let length: Int
        let first: Character
    }
    private struct CyrillicFuzzyTermInfo {
        let term: String
        let termStem: String
        let tBase: String
        let endingsSet: Set<String>
        let isOrdinaryTerm: Bool
    }
    private struct SoundLenFirstKey: Hashable {
        let first: Character
        let length: Int
    }
    private struct MultiComponentBrand {
        let term: String
        let isCyrillic: Bool
        let cyrillicStem: String?
        let cyrillicEndings: Set<String>
        let comp0Folded: String
        let comp0IsSingleLetter: Bool
        let comp0SoundKeys: [String]
        let comp0EndsInStop: Bool
        let comp1Folded: String
        let comp1StartsWithConsonant: Bool
        let comp1SoundKeys: [String]
        let comp1InflectedForms: Set<String>
    }
    private struct SuggestionKeyTarget {
        let entryIndex: Int
        let keyInfo: KeyInfo
    }
    private struct NumericAcronymAliasInfo {
        let term: String
        let digits: String
        let foldedForms: [String]
        let acronymAliases: [String]
        let validFirstChars: Set<Character>
        let minStemLength: Int
    }
    struct LearnedHintHit: Sendable {
        let range: NSRange
        let observed: String
        let target: String
        let isNonLexical: Bool
    }

    private let vocabulary: String
    let learnedHints: [String: [String]]
    private let learnedTargetsByKey: [String: [String]]
    private let learnedMaxWords: Int
    let decodingVocabulary: String
    public let hasNumericTerms: Bool
    private let terms: [String]
    private let numericTerms: [String]
    private let numericAcronymAliases: [NumericAcronymAliasInfo]
    private let cyrillicInflectionBySoundKey: [String: [CyrillicInflectionCandidate]]
    private let cyrillicInflectionByLenFirst: [CyrillicLengthFirstKey: [CyrillicInflectionCandidate]]
    private let cyrillicFuzzyTerms: [CyrillicFuzzyTermInfo]
    private let cyrillicFuzzyVowelDroppedByBase: [String: [Int]]
    private let cyrillicFuzzyAOByBase: [String: [Int]]
    private let termVerificationInfo: [TermVerificationInfo]
    private let containsTermByTerm: [String: RecognitionVocabulary.ContainsTerm]
    private let twoConsonantTermsBySkel: [String: [Int]]
    private let longArticulatoryInfosByFirst: [Character: [Int]]
    private let multiComponentBrandsByComp1First: [Character: [MultiComponentBrand]]
    private let entries: [Entry]
    private let entriesByKey: [String: [Int]]
    private let entriesByVowelStemKey: [String: [Int]]
    private let initialismByLiteral: [String: [Int]]
    private let nonInitialismByFirstKeyChar: [Character: [Int]]
    private let nonInitialismTargetsByLenFirst: [SoundLenFirstKey: [SuggestionKeyTarget]]
    private let hasIYEntry: Bool
    private let hasInitialismEntry: Bool
    private let hasDerivedEndingEntry: Bool
    private let hasVowelStemEntry: Bool
    private let phones: [String: [String]]
    private let soundKeyCache = BoundedCache<Data, String>(countLimit: 4096)
    private let explicitTerms: Set<String>
    private let explicitInflectedTerms: Set<String>
    private let cyrillicFormsByFolded: [String: String]
    private let pronunciationsByTermFolded: [String: [String]]
    private let spelledInitialisms: [[String]: String]
    private let spelledInitialismFirstWords: Set<String>
    private let maxSpelledInitialismCount: Int
    private let cyrillicInitialisms: [(term: String, latin: String)]
    private let nameInstrumentals: [String]
    private let focusedNameMatchers: [FocusedNameMatcher]
    private let cyrillicNamesBySound: [String: [String]]
    private let technologyVocabulary: TechnologyVocabulary
    private static let splitCyrillicFunctionParts: Set<String> = ["с", "в", "к", "у", "о", "и", "а"]
    private static let standaloneWords: Set<String> = ["в", "во", "с", "со", "к", "и", "а", "у", "о", "на", "из", "от", "я", "ты", "мы", "он", "она", "они", "вы", "да", "но", "не", "же", "ли", "бы", "для", "по", "за"]
    private static let protectedShortRussianWords: Set<String> = [
        "сам", "сама", "само", "сами", "тем", "том", "тот", "тут", "там", "вот",
        "все", "это", "эта", "эти", "эту", "нет", "нам", "вам", "нас", "вас",
        "ним", "ней", "них", "его", "ему", "она", "они", "оно", "мой", "наш",
        "ваш", "уже", "еще"
    ]
    private static let cyrillicConsonantLetterNames: [Character: String] = [
        "б": "бэ", "в": "вэ", "г": "гэ", "д": "дэ", "ж": "жэ", "з": "зэ",
        "к": "ка", "л": "эл", "м": "эм", "н": "эн", "п": "пэ", "р": "эр",
        "с": "эс", "т": "тэ", "ф": "эф", "х": "ха", "ц": "цэ", "ч": "чэ",
        "ш": "ша", "щ": "ща"
    ]
    private static let nonInitialismCyrillicContractions: Set<String> = [
        "мм", "ммм", "см", "дм", "км", "кг", "мг", "мл", "гг", "вв", "др", "пр",
        "тыс", "млн", "млрд", "трлн", "руб", "коп", "чел", "экз", "стр", "рис",
        "табл", "обл", "им", "ул", "кв", "пл", "корп"
    ]
    private static let cxCountingPrefixes = [
        "тысяч", "миллион", "миллиард", "триллион", "минут", "процент", "клиент", "рубл"
    ]
    private static let cxCountingExact: Set<String> = [
        "человек", "штук", "раз", "лет", "дней", "часов", "тыс", "млн", "млрд"
    ]
    private static let multiComponentLeadingPrepositions: Set<String> = [
        "в", "во", "на", "по", "под", "из", "от", "к", "ко", "у", "за", "про", "для", "с", "со", "о", "об"
    ]
    private static let stopConsonants: Set<Character> = ["т", "д", "к", "г", "п", "б", "t", "d", "k", "g", "p", "b"]
    private static let allVowels: Set<Character> = Set("аеёиоуыэюяaeiouy")
    private static let spokenInitialismTrailingLetterNames: Set<String> = {
        var names = Set(letterNames.values.filter { $0.count >= 2 })
        names.formUnion(cyrillicConsonantLetterNames.values)
        names.insert("аш")
        return names
    }()
    private static let plainWordRegex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*"#)

    private static let cyrillicConsonantScalarValues: Set<UInt32> = [
        0x431, 0x432, 0x433, 0x434, 0x436, 0x437, 0x43A, 0x43B, 0x43C, 0x43D,
        0x43F, 0x440, 0x441, 0x442, 0x444, 0x445, 0x446, 0x447, 0x448, 0x449,
        0x411, 0x412, 0x413, 0x414, 0x416, 0x417, 0x41A, 0x41B, 0x41C, 0x41D,
        0x41F, 0x420, 0x421, 0x422, 0x424, 0x425, 0x426, 0x427, 0x428, 0x429
    ]

    static func expandSpokenCyrillicInitialisms(in text: String, excluding explicitTerms: Set<String> = [],
                                                allowSingleToken: Bool = false,
                                                allowLeadingUppercaseConsonant: Bool = false) -> String {
        // Fast precheck before NSRegularExpression: only pure 1-letter uppercase
        // leading consonant or 2..4-char Cyrillic-consonant tokens can expand.
        var hasCandidateRun = false
        var currentLen = 0
        var currentAllConsonants = true
        var tokenCount = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isWordScalar = (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39) || (v >= 0x400 && v <= 0x4FF)
                || CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
            if isWordScalar {
                if currentLen == 0 {
                    tokenCount += 1
                    currentAllConsonants = true
                }
                currentLen += 1
                if currentAllConsonants {
                    if currentLen <= 4 {
                        if !cyrillicConsonantScalarValues.contains(v) {
                            currentAllConsonants = false
                        }
                    } else {
                        currentAllConsonants = false
                    }
                }
            } else if currentLen > 0 {
                if currentAllConsonants && ((currentLen >= 2 && currentLen <= 4) || (allowLeadingUppercaseConsonant && tokenCount == 1 && currentLen == 1)) {
                    hasCandidateRun = true
                    break
                }
                currentLen = 0
            }
        }
        if !hasCandidateRun && currentLen > 0 && currentAllConsonants {
            if (2...4).contains(currentLen) || (allowLeadingUppercaseConsonant && tokenCount == 1 && currentLen == 1) {
                hasCandidateRun = true
            }
        }
        guard hasCandidateRun else { return text }
        let matches = plainWordRegex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        guard allowSingleToken || matches.count >= 2 else { return text }
        var result = text
        for (idx, match) in matches.enumerated().reversed() {
            guard let range = Range(match.range, in: result),
                  String.Index(range.lowerBound, within: result) != nil,
                  String.Index(range.upperBound, within: result) != nil else { continue }
            let token = String(result[range])
            let lower = token.lowercased()
            let isSingleConsonantInInitialismSpan = allowLeadingUppercaseConsonant && matches.count >= 2
                && token.count == 1 && (idx == 0 || (token == token.uppercased() && token != token.lowercased()))
            guard (isSingleConsonantInInitialismSpan || (2...4).contains(lower.count)),
                  !explicitTerms.contains(lower),
                  !nonInitialismCyrillicContractions.contains(lower),
                  lower.allSatisfy({ cyrillicConsonantLetterNames[$0] != nil }) else { continue }
            let expanded = lower.compactMap { cyrillicConsonantLetterNames[$0] }.joined()
            result.replaceSubrange(range, with: expanded)
        }
        return result
    }

    init(_ vocabulary: String, pronunciations: String = "", learnedHints: [String: [String]] = [:]) {
        self.vocabulary = vocabulary
        let prunedHints = LearnedTermHints.pruned(learnedHints, vocabulary: vocabulary)
        self.learnedHints = prunedHints
        let invertedHints = LearnedTermHints.invertedIndex(prunedHints, vocabulary: vocabulary)
        self.learnedTargetsByKey = invertedHints
        self.learnedMaxWords = invertedHints.keys.map { $0.split(separator: " ").count }.max() ?? 0
        technologyVocabulary = TechnologyVocabulary.cached(personalVocabulary: vocabulary)
        let terms = vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.terms = terms
        let names = terms.filter { term in
            term.count >= 5 && Self.isRussianWord(term) && term.first?.isUppercase == true
                && term.dropFirst().allSatisfy(\.isLowercase)
                && !TranscriptTerms.isCommonRussianWord(term.lowercased()) && !TranscriptTerms.isKnownEntityForm(term)
        }
        cyrillicNamesBySound = Dictionary(grouping: names.flatMap { RecognitionVocabulary.cyrillicInflections(of: $0) },
            by: { Self.cyrillicSound($0.lowercased()) })
        func key(_ value: String) -> String {
            value.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
        }
        var seen = Set(terms.map(key))
        var bases: Set<String> = []
        var forms: [String] = []
        var collectedNumericTerms: [String] = []
        var collectedNumericAliases: [NumericAcronymAliasInfo] = []
        for term in terms {
            guard let numForms = RecognitionVocabulary.numericForms(for: term) else { continue }
            collectedNumericTerms.append(term)
            let digits = String(term.prefix(while: \.isNumber))
            let aliases = AbbreviationFamilies.aliases(for: term)
                .map { String($0.dropFirst(digits.count)).lowercased().replacingOccurrences(of: "ё", with: "е") }
                .filter { Self.isRussianWord($0) }
            if !aliases.isEmpty {
                let foldedForms = numForms.map { $0.replacingOccurrences(of: "ё", with: "е") }
                var validFirst = Set(foldedForms.compactMap(\.first))
                if digits == "2" {
                    validFirst.insert("в")
                    validFirst.insert("т")
                }
                let minStemLen = (aliases.map(\.count).min() ?? 0) + 2
                collectedNumericAliases.append(NumericAcronymAliasInfo(
                    term: term, digits: digits, foldedForms: foldedForms, acronymAliases: aliases,
                    validFirstChars: validFirst, minStemLength: minStemLen
                ))
            }
            guard bases.count < 4 else { continue }
            guard bases.insert(key(term)).inserted else { continue }
            // Keep the hint compact and in the glossary's list format. A
            // separate, exhaustive paradigm can bias short audio decodes.
            for ending in AbbreviationFamilies.promptEndings {
                let form = AbbreviationFamilies.Form(base: term, ending: ending).text
                if seen.insert(key(form)).inserted { forms.append(form) }
            }
        }
        self.numericTerms = collectedNumericTerms
        self.numericAcronymAliases = collectedNumericAliases
        self.hasNumericTerms = !collectedNumericTerms.isEmpty
        decodingVocabulary = forms.isEmpty ? vocabulary : vocabulary + ", " + forms.joined(separator: ", ")
        explicitTerms = Set(terms.map { $0.lowercased() })
        var inflected = Set(terms.map { $0.lowercased().replacingOccurrences(of: "ё", with: "е") })
        var cyrillicByFolded: [String: String] = [:]
        var cyrillicSourceByFolded: [String: String] = [:]
        var ambiguousCyrillicFolded: Set<String> = []
        var bySoundKey: [String: [CyrillicInflectionCandidate]] = [:]
        var byLenFirst: [CyrillicLengthFirstKey: [CyrillicInflectionCandidate]] = [:]
        var fuzzyInfos: [CyrillicFuzzyTermInfo] = []
        var fuzzyVowelDropped: [String: [Int]] = [:]
        var fuzzyAO: [String: [Int]] = [:]
        for term in terms {
            inflected.formUnion(RecognitionVocabulary.cyrillicInflectedForms(for: term))
            guard term.count >= 4, Self.isRussianWord(term), term != term.uppercased(),
                  !TechnologyVocabulary.requiresCompanyContext(term),
                  !TechnologyVocabulary.requiresNearbyContext(term) else { continue }
            let termFolded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            let isCommonOrEntity = TranscriptTerms.isCommonRussianWord(termFolded)
                || TranscriptTerms.isKnownEntityForm(termFolded)
            let inflections = RecognitionVocabulary.cyrillicInflections(of: term)
            if term.filter(Self.isCyrillicConsonant).count >= 3 && !isCommonOrEntity {
                for inflection in inflections {
                    let infFolded = inflection.lowercased().replacingOccurrences(of: "ё", with: "е")
                    let cand = CyrillicInflectionCandidate(
                        term: term, termFolded: termFolded, inflection: inflection, infFolded: infFolded
                    )
                    bySoundKey[Self.cyrillicSoundFoldedKey(infFolded), default: []].append(cand)
                    if let first = Self.cyrillicVoicedFirst(infFolded) {
                        byLenFirst[CyrillicLengthFirstKey(length: infFolded.count, first: first), default: []].append(cand)
                    }
                }
            }
            let fuzzyConsonants = term.filter { !Self.russianVowels.contains($0.lowercased().first ?? $0) }
            if fuzzyConsonants.count >= 3, let (termStem, termEndings) = RecognitionVocabulary.cyrillicForm(term) {
                let tBase = termStem.lowercased().replacingOccurrences(of: "ё", with: "е")
                let isOrdinaryTerm = inflections.contains { inf in
                    let infFolded = inf.lowercased().replacingOccurrences(of: "ё", with: "е")
                    return TranscriptTerms.isCommonRussianWord(infFolded) || TranscriptTerms.isKnownEntityForm(infFolded)
                }
                let fuzzyIndex = fuzzyInfos.count
                fuzzyInfos.append(CyrillicFuzzyTermInfo(
                    term: term, termStem: termStem, tBase: tBase,
                    endingsSet: Set(termEndings), isOrdinaryTerm: isOrdinaryTerm
                ))
                let tChars = Array(tBase)
                var seenDropped: Set<String> = []
                for idx in tChars.indices where Self.russianVowels.contains(tChars[idx]) {
                    let dropped = String(tChars[..<idx] + tChars[(idx + 1)...])
                    if seenDropped.insert(dropped).inserted {
                        fuzzyVowelDropped[dropped, default: []].append(fuzzyIndex)
                    }
                }
                if term.count >= 5 && !isOrdinaryTerm {
                    let aoKey = tBase.replacingOccurrences(of: "о", with: "а")
                    fuzzyAO[aoKey, default: []].append(fuzzyIndex)
                }
            }
            guard term.count >= 5, !isCommonOrEntity else { continue }
            for inflection in inflections {
                let infFolded = inflection.lowercased().replacingOccurrences(of: "ё", with: "е")
                if ambiguousCyrillicFolded.contains(infFolded) { continue }
                if let existingSource = cyrillicSourceByFolded[infFolded], existingSource != termFolded {
                    cyrillicByFolded.removeValue(forKey: infFolded)
                    cyrillicSourceByFolded.removeValue(forKey: infFolded)
                    ambiguousCyrillicFolded.insert(infFolded)
                } else {
                    cyrillicByFolded[infFolded] = inflection
                    cyrillicSourceByFolded[infFolded] = termFolded
                }
            }
        }
        cyrillicInflectionBySoundKey = bySoundKey
        cyrillicInflectionByLenFirst = byLenFirst
        cyrillicFuzzyTerms = fuzzyInfos
        cyrillicFuzzyVowelDroppedByBase = fuzzyVowelDropped
        cyrillicFuzzyAOByBase = fuzzyAO
        explicitInflectedTerms = inflected
        cyrillicFormsByFolded = cyrillicByFolded
        cyrillicInitialisms = terms.compactMap { term in
            guard (3...8).contains(term.count), Self.isRussianWord(term), term == term.uppercased(),
                  let latin = term.applyingTransform(.toLatin, reverse: false)?.uppercased(),
                  latin.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) else { return nil }
            return (term, latin)
        }
        nameInstrumentals = terms.compactMap { term in
            // Only regular single title-case а-stems. Other declensions need
            // explicit linguistic support; e.g. Маша must not become Машой.
            guard term.count >= 4, Self.isRussianWord(term), term.hasSuffix("а"),
                  term == term.prefix(1).uppercased() + term.dropFirst().lowercased(),
                  let consonant = term.dropLast().last, "бвдзлмнпрстф".contains(consonant) else { return nil }
            return String(term.dropLast()) + "ой"
        }
        let english = terms.filter { $0.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) } }
        let builtSpelled = Dictionary(english.filter(Self.isInitialism).map { term in
            (term.lowercased().compactMap { Self.letterNames[$0] }, term)
        }, uniquingKeysWith: { first, _ in first })
        spelledInitialisms = builtSpelled
        spelledInitialismFirstWords = Set(builtSpelled.keys.compactMap(\.first))
        maxSpelledInitialismCount = builtSpelled.keys.map(\.count).max() ?? 0
        let needed = Set(english.flatMap { Self.parts($0).map { $0.lowercased() } })
        var phones: [String: [String]] = [:]
        if !needed.isEmpty {
            if pronunciations.isEmpty {
                for word in needed { phones[word] = Self.bundledPhones?.pronunciations(for: word) }
            } else {
                phones = Self.parsePhones(pronunciations, needed: needed)
            }
        }
        var compoundSoundsByLower: [String: [String]] = [:]
        if pronunciations.isEmpty, let bundled = Self.bundledPhones {
            for term in english where !Self.isInitialism(term) && Self.parts(term).count == 1 {
                let lower = term.lowercased()
                guard lower.count >= 6,
                      lower.unicodeScalars.allSatisfy({ (97...122).contains($0.value) }),
                      phones[lower] == nil,
                      compoundSoundsByLower[lower] == nil else { continue }
                let chars = Array(lower)
                var generated: [String] = []
                var seenSounds: Set<String> = []
                for split in 3...(chars.count - 3) {
                    let left = String(chars[..<split])
                    let right = String(chars[split...])
                    guard let leftPhones = bundled.pronunciations(for: left),
                          let rightPhones = bundled.pronunciations(for: right) else { continue }
                    if phones[left] == nil { phones[left] = leftPhones }
                    if phones[right] == nil { phones[right] = rightPhones }
                    let leftVars = Self.soundVariants(left) { _ in leftPhones }
                    let rightVars = Self.soundVariants(right) { _ in rightPhones }
                    for l in leftVars.prefix(4) {
                        for r in rightVars.prefix(4) {
                            let joined = l + r
                            if seenSounds.insert(joined).inserted { generated.append(joined) }
                            for (cluster, simplified) in [("ндб", "б"), ("ндб", "нб"), ("лдб", "лб"), ("лдф", "лф"), ("ндф", "нф"), ("нтб", "б"), ("нтб", "нб")] {
                                if joined.contains(cluster) {
                                    let simp = joined.replacingOccurrences(of: cluster, with: simplified)
                                    if seenSounds.insert(simp).inserted { generated.append(simp) }
                                }
                            }
                        }
                    }
                }
                if !generated.isEmpty {
                    compoundSoundsByLower[lower] = generated
                }
            }
        }
        self.phones = phones
        self.termVerificationInfo = terms.map { term in
            let lower = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            let foldedLetters = String(lower.filter { $0.isLetter || $0.isNumber })
            let isBase = AbbreviationFamilies.isBase(term)
            let isNumericAcronym = term.first?.isNumber == true
                && term.drop(while: \.isNumber).allSatisfy(\.isLetter)
                && term.contains(where: \.isLetter)
                && term == term.uppercased() && term != term.lowercased()
            let blocked = TechnologyVocabulary.requiresCompanyContext(term)
                || TechnologyVocabulary.requiresNearbyContext(term)
                || AbbreviationFamilies.isRussianFunctionWord(term)
            let hasCyrillic = foldedLetters.unicodeScalars.contains { (0x430...0x44f).contains($0.value) }
            let eligible = !blocked && (
                isNumericAcronym
                    || isBase
                    || (hasCyrillic && foldedLetters.count >= 5)
                    || lower.filter(\.isLetter).count >= 4
            )
            let compoundSounds = compoundSoundsByLower[lower]
            let soundKey: String
            if eligible {
                if let primaryCompound = compoundSounds?.first {
                    soundKey = Self.key(primaryCompound)
                } else {
                    soundKey = Self.key(Self.sound(term, phones: phones))
                }
            } else {
                soundKey = ""
            }
            var articulatoryKeys: [String] = []
            if eligible && !isBase && !isNumericAcronym {
                var rawKeys: [String] = []
                if let compoundSounds {
                    rawKeys.append(contentsOf: compoundSounds.map(Self.key))
                }
                if !soundKey.isEmpty { rawKeys.append(soundKey) }
                if term.contains(where: \.isWhitespace) || term.contains("-") {
                    rawKeys.append(contentsOf: Self.articulatorySoundKeys(for: term, phones: phones))
                }
                var seenKeys: Set<String> = []
                articulatoryKeys = rawKeys.filter { $0.count >= 6 && seenKeys.insert($0).inserted }
            }
            let twoConsonantSkel: String?
            if eligible && !isBase && !isNumericAcronym && !term.contains(where: \.isWhitespace)
                && Self.isRussianWord(term) && term != term.uppercased() && foldedLetters.count >= 5
                && !TranscriptTerms.isCommonRussianWord(lower) && !TranscriptTerms.isKnownEntityForm(lower) {
                let skel = RecognitionContext.consonantSkeleton(term)
                twoConsonantSkel = skel.count == 2 ? skel : nil
            } else {
                twoConsonantSkel = nil
            }
            var initKeys: Set<String> = []
            if eligible && (isBase || isNumericAcronym) {
                var initSounds = [Self.sound(term, phones: phones)]
                let hasLatin = term.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
                if hasLatin {
                    initSounds.append(Self.transliterate(lower))
                    initSounds.append(contentsOf: Self.russianInitialismSounds(for: term))
                }
                if isBase && hasCyrillic {
                    initSounds.append(Self.expandSpokenCyrillicInitialisms(in: lower, allowSingleToken: true))
                }
                if isNumericAcronym && !isBase, let first = term.first, let tail = term.drop(while: \.isNumber).first {
                    let numeral = first == "1" ? "один" : (first == "2" ? "два" : "")
                    let letterLower = String(tail).lowercased()
                    if let letterChar = letterLower.first {
                        let letterName = Self.russianInitialismLetterMap[letterChar]?.first
                            ?? Self.cyrillicConsonantLetterNames[letterChar]
                            ?? letterLower
                        if !numeral.isEmpty {
                            initSounds.append(numeral + letterName)
                        }
                        if letterChar == "с" {
                            initSounds.append(Self.sound(String(term.prefix(while: \.isNumber)) + "C", phones: phones))
                        }
                    }
                }
                initKeys = Set(initSounds.map(Self.key).filter { $0.count >= 3 })
            }
            var articulatoryFirstTwo: Set<UInt64> = []
            for aKey in articulatoryKeys {
                if let p2 = Self.firstTwoScalarKey(aKey) { articulatoryFirstTwo.insert(p2) }
            }
            let foldedSc = Self.scalarArray(foldedLetters)
            let lowerSc = Self.scalarArray(lower)
            let soundSc = Self.scalarArray(soundKey)
            return TermVerificationInfo(
                term: term,
                lower: lower,
                foldedLetters: foldedLetters,
                soundKey: soundKey,
                articulatoryKeys: articulatoryKeys,
                articulatoryFirstTwo: articulatoryFirstTwo,
                twoConsonantSkeleton: twoConsonantSkel,
                initialismKeys: initKeys,
                initialismKeyScalars: initKeys.map { Self.scalarArray($0) },
                foldedLettersScalars: foldedSc,
                foldedLettersMask: Self.letterMask(foldedSc),
                lowerScalars: lowerSc,
                lowerMask: Self.letterMask(lowerSc),
                soundKeyScalars: soundSc,
                soundKeyMask: Self.letterMask(soundSc),
                containsTerm: RecognitionVocabulary.ContainsTerm(term),
                isRussian: Self.isRussianWord(lower),
                hasCyrillicLetters: hasCyrillic,
                isFunctionWordBase: isBase && AbbreviationFamilies.isRussianFunctionWord(term),
                isNumericAcronym: isNumericAcronym,
                isNumericForm: RecognitionVocabulary.numericForms(for: term) != nil,
                eligibleForNearMiss: eligible && (isNumericAcronym || !initKeys.isEmpty || (hasCyrillic && foldedLetters.count >= 5) || soundKey.count >= 3)
            )
        }
        self.containsTermByTerm = Dictionary(
            self.termVerificationInfo.map { ($0.term, $0.containsTerm) },
            uniquingKeysWith: { first, _ in first }
        )
        var seenNameInstrumentals: Set<String> = []
        self.focusedNameMatchers = nameInstrumentals.compactMap { name in
            guard seenNameInstrumentals.insert(name).inserted,
                  let regex = Self.makeFocusedNameRegex(for: name) else { return nil }
            return FocusedNameMatcher(
                name: name,
                foldedNeedle: name.lowercased().replacingOccurrences(of: "ё", with: "е"),
                regex: regex
            )
        }
        self.entries = english.filter {
            !TechnologyVocabulary.requiresCompanyContext($0) && !TechnologyVocabulary.requiresNearbyContext($0)
        }.map { term in
            let initialism = Self.isInitialism(term)
            let parts = term.components(separatedBy: "&")
            var sounds: [String] = []
            for dictionary in [phones, [:]] {
                if parts.count > 1 {
                    let spoken = parts.map { Self.sound($0, phones: dictionary) }
                    // The ampersand in R&D is spoken. Dropping it makes C&B
                    // sound like «себе» after the normal vowel folding.
                    sounds += ["энд", "эн"].map { spoken.joined(separator: $0) }
                } else {
                    sounds += Self.soundVariants(parts[0]) { dictionary[$0] }
                }
            }
            if !initialism, parts.count == 1, let compoundSounds = compoundSoundsByLower[term.lowercased()] {
                sounds += compoundSounds
            }
            if !initialism, let catalogAliases = Self.curatedSpokenAliasesByKey[term.lowercased()] {
                sounds += catalogAliases
            }
            if initialism {
                sounds.append(Self.transliterate(term.lowercased()))
                // Adjacent English letter names can contract in Russian speech:
                // джи + ар → джар. Keep the affricate; жар is not equivalent.
                sounds += sounds.map { $0.replacingOccurrences(of: "джиар", with: "джар") }
                if term.count >= 3 && !term.contains(where: \.isNumber) {
                    sounds += Self.russianInitialismSounds(for: term)
                }
            }
            // In Russian, the initial English Y is commonly pronounced both
            // /wai/ and /ai/. Limit this variant to a separate letter in a name.
            if Self.parts(term).first?.uppercased() == "Y" || term.lowercased().hasPrefix("yc") {
                sounds += sounds.filter { $0.hasPrefix("вай") }.map { String($0.dropFirst()) }
            }
            let spelling = initialism && term.count >= 3 ? Self.transliterate(term.lowercased()) : nil
            let keys = Set(sounds.map(Self.key).filter { $0.count >= 3 })
            let decomposed = TermComponents.cached(term: term)
            var vowelStemKeys: Set<String> = []
            if !initialism,
               !decomposed.isMultiComponent,
               decomposed.components.last?.kind != .initialism,
               let last = term.lowercased().last, "aeiouy".contains(last), term.count >= 4 {
                for k in keys where k.count >= 4 && (k.hasSuffix("A") || k.hasSuffix("E")) {
                    vowelStemKeys.insert(String(k.dropLast()))
                }
            }
            let keyInfoList = keys.map { k -> KeyInfo in
                let sc = Self.scalarArray(k)
                return KeyInfo(key: k, scalars: sc, mask: Self.letterMask(sc))
            }
            let protectsEntrenched = !initialism && !term.contains(where: \.isWhitespace)
                && term.unicodeScalars.allSatisfy({ $0.value < 0x80 })
                && sounds.contains { pron in
                    let f = pron.lowercased().replacingOccurrences(of: "ё", with: "е")
                    return TranscriptTerms.isEntrenchedRussianNoun(f) || TranscriptTerms.isEntrenchedRussianNoun(f + "ь")
                }
            return Entry(term: term, keys: keys, keyInfos: keyInfoList, vowelStemKeys: vowelStemKeys,
                         pronunciations: Set(sounds), initialism: initialism,
                         preservesDerivedEndings: initialism || AbbreviationFamilies.isBase(term),
                         cyrillicSpelling: spelling,
                         protectsEntrenchedRussianNouns: protectsEntrenched)
        }
        pronunciationsByTermFolded = Dictionary(
            self.entries.map { ($0.term.lowercased().replacingOccurrences(of: "ё", with: "е"), Array($0.pronunciations)) },
            uniquingKeysWith: { first, _ in first }
        )
        var byKey: [String: [Int]] = [:]
        var byVowelStem: [String: [Int]] = [:]
        var byLiteral: [String: [Int]] = [:]
        var nonInitByChar: [Character: [Int]] = [:]
        var nonInitTargetsByLenFirst: [SoundLenFirstKey: [SuggestionKeyTarget]] = [:]
        var iy = false
        var initEntry = false
        var derivedEndingEntry = false
        var vowelStemEntry = false
        for (idx, entry) in self.entries.enumerated() {
            if ["I", "Y"].contains(Self.parts(entry.term).first?.uppercased() ?? "") { iy = true }
            if entry.preservesDerivedEndings { derivedEndingEntry = true }
            if entry.initialism {
                initEntry = true
                byLiteral[entry.term.lowercased(), default: []].append(idx)
                if let spelling = entry.cyrillicSpelling {
                    byLiteral[spelling, default: []].append(idx)
                }
            } else {
                var chars: Set<Character> = []
                for k in entry.keys where k.count >= 5 {
                    if let first = k.first, chars.insert(first).inserted {
                        nonInitByChar[first, default: []].append(idx)
                    }
                }
                for keyInfo in entry.keyInfos where keyInfo.scalars.count >= 5 {
                    if let first = keyInfo.key.first {
                        let key = SoundLenFirstKey(first: first, length: keyInfo.scalars.count)
                        nonInitTargetsByLenFirst[key, default: []].append(
                            SuggestionKeyTarget(entryIndex: idx, keyInfo: keyInfo)
                        )
                    }
                }
                for vk in entry.vowelStemKeys {
                    vowelStemEntry = true
                    byVowelStem[vk, default: []].append(idx)
                }
            }
            for k in entry.keys {
                byKey[k, default: []].append(idx)
            }
        }
        entriesByKey = byKey
        entriesByVowelStemKey = byVowelStem
        initialismByLiteral = byLiteral
        nonInitialismByFirstKeyChar = nonInitByChar
        nonInitialismTargetsByLenFirst = nonInitTargetsByLenFirst
        hasIYEntry = iy
        hasInitialismEntry = initEntry
        hasDerivedEndingEntry = derivedEndingEntry
        hasVowelStemEntry = vowelStemEntry
        var twoConsonantMap: [String: [Int]] = [:]
        var longArticMap: [Character: [Int]] = [:]
        for (infoIndex, info) in self.termVerificationInfo.enumerated() where info.eligibleForNearMiss {
            if let skel = info.twoConsonantSkeleton {
                twoConsonantMap[skel, default: []].append(infoIndex)
            }
            var addedChars: Set<Character> = []
            for key in info.articulatoryKeys where key.count >= 8 {
                if let first = key.first, addedChars.insert(first).inserted {
                    longArticMap[first, default: []].append(infoIndex)
                }
            }
        }
        twoConsonantTermsBySkel = twoConsonantMap
        longArticulatoryInfosByFirst = longArticMap

        var multiBrandsMap: [Character: [MultiComponentBrand]] = [:]
        for term in terms {
            guard !TechnologyVocabulary.requiresCompanyContext(term),
                  !TechnologyVocabulary.requiresNearbyContext(term),
                  !AbbreviationFamilies.isBase(term),
                  let (c0, c1) = Self.multiComponentBrandSplit(for: term) else { continue }
            let c0Folded = c0.lowercased().replacingOccurrences(of: "ё", with: "е")
            let c1Folded = c1.lowercased().replacingOccurrences(of: "ё", with: "е")
            let c0Single = c0.count == 1 && c0.first?.isUppercase == true
            var c0Keys: [String] = []
            if c0Single, let ch = c0Folded.first {
                if let rus = Self.cyrillicConsonantLetterNames[ch] {
                    c0Keys.append(Self.key(rus))
                } else if let eng = Self.letterNames[ch] {
                    c0Keys.append(Self.key(eng))
                } else {
                    c0Keys.append(Self.key(c0Folded))
                }
            } else {
                c0Keys = Self.wordSoundKeys(for: c0, phones: phones)
                let direct = Self.key(c0Folded)
                if !direct.isEmpty, !c0Keys.contains(direct) { c0Keys.append(direct) }
            }
            var c1Keys = Self.wordSoundKeys(for: c1, phones: phones)
            let direct1 = Self.key(c1Folded)
            if !direct1.isEmpty, !c1Keys.contains(direct1) { c1Keys.append(direct1) }
            let isCyrillicBrand = !term.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
            let cyrForm: (stem: String, endings: [String])? = isCyrillicBrand
                ? (RecognitionVocabulary.cyrillicForm(term) ?? RecognitionVocabulary.cyrillicForm(c1).map { (c0 + "." + $0.stem, $0.endings) })
                : nil
            let c1Inflected = Set([c1Folded] + Array(RecognitionVocabulary.cyrillicInflectedForms(for: c1)))
            let brand = MultiComponentBrand(
                term: term,
                isCyrillic: isCyrillicBrand,
                cyrillicStem: cyrForm?.stem,
                cyrillicEndings: Set(cyrForm?.endings ?? []),
                comp0Folded: c0Folded,
                comp0IsSingleLetter: c0Single,
                comp0SoundKeys: c0Keys,
                comp0EndsInStop: c0Folded.last.map(Self.stopConsonants.contains) == true,
                comp1Folded: c1Folded,
                comp1StartsWithConsonant: c1Folded.first.map { !Self.allVowels.contains($0) } == true,
                comp1SoundKeys: c1Keys,
                comp1InflectedForms: c1Inflected
            )
            var bucketChars: Set<Character> = []
            for k in c1Keys {
                if let first = k.first {
                    bucketChars.insert(first)
                    if let voiced = Self.cyrillicVoicedFirst(String(first)) { bucketChars.insert(voiced) }
                    for (v, u) in [("б","п"), ("в","ф"), ("г","к"), ("д","т"), ("ж","ш"), ("з","с")] {
                        if String(first) == u, let vc = v.first { bucketChars.insert(vc) }
                    }
                }
            }
            for ch in bucketChars {
                multiBrandsMap[ch, default: []].append(brand)
            }
        }
        multiComponentBrandsByComp1First = multiBrandsMap
    }

    private func cyrillicSplitFunctionWordMatch(_ firstWord: String, _ secondWord: String) -> String? {
        guard !cyrillicFormsByFolded.isEmpty,
              Self.isRussianWord(firstWord), Self.isRussianWord(secondWord),
              !(firstWord.count >= 2 && firstWord == firstWord.uppercased()),
              !(secondWord.count >= 2 && secondWord == secondWord.uppercased()) else { return nil }
        let firstFolded = firstWord.lowercased().replacingOccurrences(of: "ё", with: "е")
        let secondFolded = secondWord.lowercased().replacingOccurrences(of: "ё", with: "е")
        let oovWord: String
        if Self.splitCyrillicFunctionParts.contains(secondFolded) {
            oovWord = firstFolded
        } else if Self.splitCyrillicFunctionParts.contains(firstFolded) {
            oovWord = secondFolded
        } else {
            return nil
        }
        guard !oovWord.isEmpty,
              !Self.splitCyrillicFunctionParts.contains(oovWord),
              !AbbreviationFamilies.isRussianFunctionWord(oovWord),
              !TranscriptTerms.isCommonRussianWord(oovWord),
              !TranscriptTerms.isKnownEntityForm(oovWord),
              !TranscriptTerms.hasRussianSurnameEnding(oovWord),
              !explicitTerms.contains(oovWord),
              !explicitInflectedTerms.contains(oovWord) else { return nil }
        guard let canonical = cyrillicFormsByFolded[firstFolded + secondFolded] else { return nil }
        return Self.matchingSentenceCase(canonical, for: firstWord)
    }

    func apply(to text: String) -> String {
        let original = RecognitionVocabulary.apply(to: text, vocabulary: vocabulary)
        guard !entries.isEmpty || !cyrillicFormsByFolded.isEmpty || !multiComponentBrandsByComp1First.isEmpty || terms.contains(where: Self.isRussianWord) else {
            return technologyVocabulary.apply(to: original)
        }
        let ns = original as NSString
        let words = Self.words(original)
        let wordTexts = words.map(\.text)
        let hasCyrillicWordInTurn = words.contains { Self.isRussianWord($0.text) }
        let protected = TranscriptOrthography.literalRanges(in: original)
        var replacements: [(NSRange, String)] = []
        // Cache each stem across the SpokenVocabulary instance using exact UTF-8 byte
        // keys so canonically equivalent Unicode spellings (e.g. K vs Kelvin sign)
        // stay distinct.
        var localStringSoundKeys: [String: String] = [:]
        var localByteSoundKeys: [Data: String] = [:]
        func soundKey(_ stem: String) -> String {
            if !stem.utf8.contains(0xE2) {
                if let cached = localStringSoundKeys[stem] { return cached }
                let value = cachedSoundKey(stem)
                localStringSoundKeys[stem] = value
                return value
            }
            let cacheKey = Data(stem.utf8)
            if let cached = localByteSoundKeys[cacheKey] { return cached }
            let value = cachedSoundKey(stem)
            localByteSoundKeys[cacheKey] = value
            return value
        }
        var index = 0
        while index < words.count {
            let atSentenceStart: Bool = {
                guard index > 0 else { return true }
                let gapStart = NSMaxRange(words[index - 1].range)
                let gap = ns.substring(with: NSRange(location: gapStart, length: max(0, words[index].range.location - gapStart)))
                return gap.contains(where: { ".!?…\n\r".contains($0) })
            }()
            var found: (NSRange, String, Int)?
            for count in stride(from: min(6, words.count - index), through: 1, by: -1) {
                let range = NSRange(location: words[index].range.location,
                    length: NSMaxRange(words[index + count - 1].range) - words[index].range.location)
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                let source = ns.substring(with: range)
                guard Self.joinable(source) else { continue }
                let gluedLeadingHyphen = Self.hasGluedLeadingHyphen(before: range, in: original)
                let span = words[index..<(index + count)]
                let spelled: String?
                if count > 1 && count <= maxSpelledInitialismCount
                    && spelledInitialismFirstWords.contains(words[index].text.lowercased()) {
                    spelled = spelledInitialisms[span.map { $0.text.lowercased() }]
                } else {
                    spelled = nil
                }
                let leadingConsonantSpan = count > 1 && isLeadingConsonantInitialismSpan(span, atSentenceStart: atSentenceStart)
                if count > 1, !leadingConsonantSpan,
                   Self.isStandaloneBoundaryWord(words[index].text) || Self.isStandaloneBoundaryWord(words[index + count - 1].text) {
                    if count == 2, !gluedLeadingHyphen, !source.contains(where: \.isNewline),
                       let splitJoin = cyrillicSplitFunctionWordMatch(words[index].text, words[index + 1].text) {
                        found = (range, splitJoin, count)
                        break
                    }
                    // A function word can also be an exact letter name (E → и).
                    // Require every letter as a separate word before consuming it.
                    if !gluedLeadingHyphen, let term = spelled, !explicitTerms.contains(source.lowercased()) {
                        found = (range, term, count)
                        break
                    }
                    continue
                }
                let candidateIndices = candidateEntries(for: source, soundKey: soundKey, allowLeadingConsonant: leadingConsonantSpan)
                let matches = candidateIndices.compactMap { entryIndex -> (replacement: String, isDirect: Bool)? in
                    let entry = entries[entryIndex]
                    if gluedLeadingHyphen {
                        if TermComponents.cached(term: entry.term).isMultiComponent { return nil }
                        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                        if entry.term.lowercased().replacingOccurrences(of: "ё", with: "е") != foldedSource { return nil }
                    }
                    guard let match = matched(source, entry: entry, soundKey: soundKey, allowLeadingConsonant: leadingConsonantSpan) else { return nil }
                    // Vowel folding makes both «это» and «это её» match ETA.
                    // Check the original words before discarding their endings.
                    if entry.initialism, spelled != entry.term, span.allSatisfy(\.isOrdinaryRussian) { return nil }
                    if count > 1, !entry.initialism, !entry.term.contains(where: \.isWhitespace),
                       !entry.term.dropFirst().contains(where: \.isUppercase) {
                        let hasLowercaseCommonRussian = span.contains { word in
                            guard Self.isRussianWord(word.text), word.text.first?.isLowercase == true else { return false }
                            let foldedWord = word.text.lowercased().replacingOccurrences(of: "ё", with: "е")
                            return TranscriptTerms.isCommonRussianWord(foldedWord)
                        }
                        let hasLatinWord = span.contains { word in
                            word.text.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
                        }
                        if hasLowercaseCommonRussian && hasLatinWord { return nil }
                    }
                    if entry.term.uppercased() == "CX", Self.isCXCountingFollower(in: words, after: index + count - 1, text: original) {
                        return nil
                    }
                    if entry.term == "WhatsApp", Self.isRussianWord(source) {
                        let prevWord = index > 0 ? words[index - 1] : nil
                        let gapBefore = prevWord.map { ns.substring(with: NSRange(location: NSMaxRange($0.range), length: max(0, range.location - NSMaxRange($0.range)))) } ?? ""
                        let nextWord = index + count < words.count ? words[index + count] : nil
                        let gapAfter = nextWord.map { ns.substring(with: NSRange(location: NSMaxRange(range), length: max(0, $0.range.location - NSMaxRange(range)))) } ?? ""
                        let nextFollowedByHyphen = nextWord.flatMap { Range($0.range, in: original) }.flatMap { original[$0.upperBound...].first }.map(AbbreviationFamilies.hyphens.contains) == true
                        if !nextFollowedByHyphen,
                           TechnologyVocabulary.isWhatsAppConjunctionSlip(
                            prevWord: prevWord?.text,
                            gapBefore: Substring(gapBefore),
                            nextWord: nextWord?.text,
                            gapAfter: Substring(gapAfter)
                           ) {
                            return nil
                        }
                    }
                    if count == 1, !entry.initialism, Self.isRussianWord(source) {
                        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                        // Russian function words and common short pronouns («тем», «сам»,
                        // «нет», «про», «под») must never be phonetically replaced by a
                        // non-initialism glossary term.
                        if AbbreviationFamilies.isRussianFunctionWord(foldedSource)
                            || AbbreviationFamilies.isRussianNumeralHomograph(foldedSource)
                            || Self.protectedShortRussianWords.contains(foldedSource) { return nil }
                        if TranscriptTerms.isProtectedRoleNoun(foldedSource)
                            || (entry.protectsEntrenchedRussianNouns && TranscriptTerms.isEntrenchedRussianNoun(foldedSource)) {
                            return nil
                        }
                        if entry.term.lowercased() == "excel",
                           TechnologyVocabulary.isSizeRangeContext(tokens: wordTexts, startIndex: index, endIndex: index) {
                            return nil
                        }
                        if (source.first?.isLowercase == true || atSentenceStart),
                           TranscriptTerms.isCommonRussianWord(foldedSource),
                           (!TechnologyVocabulary.isCuratedTerm(entry.term)
                            || TranscriptOrthography.yoSpelling(for: Substring(foldedSource)) != nil
                            || foldedSource.hasSuffix("ц")),
                           !entry.pronunciations.contains(foldedSource) { return nil }
                        // A declined personal name may share a glossary term's
                        // vowel-folded key. An adjacent surname also disambiguates
                        // exact homophones in either name order.
                        if TranscriptTerms.isKnownEntityForm(source),
                           (source.first?.isUppercase == true && !entry.pronunciations.contains(foldedSource))
                            || Self.hasAdjacentSurname(at: index, words: words, text: ns) { return nil }
                        // Protect capitalized short/vocative Russian personal names («Да, Тём,»,
                        // «Да, Тим,», «Макс, расшарь», «Привет, Паш!», «Мы с Тимом») against
                        // personal-glossary Latin homophones like Team/Tim/Max/Den/Rom/Dim/Dash.
                        if !TechnologyVocabulary.isCuratedTerm(entry.term) {
                            let prev = index > 0 ? words[index - 1] : nil
                            let next = index + 1 < words.count ? words[index + 1] : nil
                            if TranscriptTerms.isVocativePersonalAddress(
                                word: source, range: range, in: ns,
                                previousWord: prev?.text, previousRange: prev?.range,
                                nextWord: next?.text, nextRange: next?.range
                            ) { return nil }
                            if source.first?.isUppercase == true, let prev,
                               TranscriptTerms.isKnownEntityForm(foldedSource) {
                                let gapStart = NSMaxRange(prev.range)
                                let gap = ns.substring(with: NSRange(location: gapStart, length: max(0, range.location - gapStart)))
                                let atSentenceStart = gap.contains(where: { ".!?…\n\r".contains($0) })
                                let prevFolded = prev.text.lowercased().replacingOccurrences(of: "ё", with: "е")
                                if !atSentenceStart,
                                   !["в", "во", "на", "из", "через", "для", "от", "без", "у", "к", "по", "под", "про"].contains(prevFolded) {
                                    return nil
                                }
                            }
                        }
                    }
                    return (replacement: match.prefix + entry.term + match.suffix, isDirect: match.prefix.isEmpty)
                }
                let replacementTexts = matches.map(\.replacement)
                // Exact letter names beat an alternative pronunciation with
                // the same sounds, e.g. CNB vs the reduced conjunction in C&B.
                if !gluedLeadingHyphen, let spelled, replacementTexts.contains(spelled) {
                    found = (range, spelled, count)
                    break
                }
                let directReplacements = matches.filter(\.isDirect).map(\.replacement)
                let chosenPool = directReplacements.isEmpty ? replacementTexts : directReplacements
                if Set(chosenPool).count == 1, let replacement = chosenPool.first {
                    found = (range, replacement, count); break
                }
                if !gluedLeadingHyphen, count <= 2, let articulatory = articulatoryMatch(span: span, source: source, hasCyrillicWordInTurn: hasCyrillicWordInTurn, soundKey: soundKey) {
                    found = (range, articulatory, count); break
                }
                if !gluedLeadingHyphen, count == 2, !multiComponentBrandsByComp1First.isEmpty,
                   let multiComp = multiComponentPrepositionMatch(span: span, index: index, words: words, text: original, ns: ns, soundKey: soundKey, allowFusedCommonNearMiss: false) {
                    found = (range, multiComp, count); break
                }
                if !gluedLeadingHyphen, count == 1, let cyrillicReplacement = cyrillicFuzzyMatch(word: source, range: range, in: original, atSentenceStart: atSentenceStart) {
                    found = (range, cyrillicReplacement, count); break
                }
            }
            if let found { replacements.append((found.0, found.1)); index += found.2 }
            else { index += 1 }
        }
        let output = NSMutableString(string: original)
        for (range, replacement) in replacements.reversed() { output.replaceCharacters(in: range, with: replacement) }
        return technologyVocabulary.apply(to: output as String)
    }

    func projectedAcoustic(_ raw: RecognitionAcousticResult, canonicalText: String? = nil) -> RecognitionAcousticResult {
        let canonical = canonicalText ?? apply(to: raw.text)
        guard canonical != raw.text, !raw.words.isEmpty else { return raw }
        let sourceRanges = RecognitionTimedWords.tokenRanges(in: raw.text)
        let source = sourceRanges.map { String(raw.text[$0]) }
        let destination = RecognitionTimedWords.tokenRanges(in: canonical).map { String(canonical[$0]) }
        guard source != destination else { return raw }
        let sourceKeys = source.map(RecognitionTimedWords.key)
        guard sourceKeys == raw.words.map({ RecognitionTimedWords.key($0.text) }),
              raw.words.allSatisfy({ $0.start.isFinite && $0.end.isFinite })
        else { return .init(text: canonical, words: []) }

        var words: [RecognitionTimedWord] = []
        words.reserveCapacity(destination.count)
        let runs = RecognitionTimedWords.normalizationRuns(in: raw.text, source: sourceRanges,
            destination: destination.map(RecognitionTimedWords.key), normalize: apply(to:))
        for (old, new) in runs where !new.isEmpty {
            let previousEnd = words.last?.end ?? 0
            let first = raw.words.indices.contains(old.lowerBound) ? raw.words[old.lowerBound].start : previousEnd
            let start = max(previousEnd, first)
            let end = old.isEmpty ? start : max(start, raw.words[old.upperBound - 1].end)
            let length = destination[new].reduce(0) { $0 + $1.count }
            var consumed = 0
            var boundary = start
            for index in new {
                let token = destination[index]
                consumed += token.count
                let next = consumed == length ? end : start + (end - start) * (Double(consumed) / Double(length))
                words.append(.init(text: token, start: boundary, end: next))
                boundary = next
            }
        }
        return .init(text: canonical, words: words)
    }

    private static func hasAdjacentSurname(at index: Int, words: [Word], text: NSString) -> Bool {
        [index - 1, index + 1].contains { neighbor in
            guard words.indices.contains(neighbor) else { return false }
            let word = words[neighbor].text
            guard TranscriptTerms.hasRussianSurnameEnding(word.lowercased().replacingOccurrences(of: "ё", with: "е")),
                  word.first?.isUppercase == true || TranscriptTerms.isKnownEntityForm(word) else { return false }
            let start = NSMaxRange(words[min(index, neighbor)].range)
            let end = words[max(index, neighbor)].range.location
            return text.substring(with: NSRange(location: start, length: end - start))
                .allSatisfy { $0 == " " || $0 == "\u{00A0}" }
        }
    }

    func needsNumericEndingCheck(in text: String) -> Bool {
        guard hasNumericTerms, numericTerms.contains(where: text.contains) else { return false }
        return RussianRecognition.needsNumericEndingCheck(in: text, vocabulary: vocabulary)
    }

    /// Compact glossary for Qwen numeric-ending checks: prioritized triggered
    /// bare numeric terms with their prompt endings, then other terms observed in `text`.
    func numericEndingVocabulary(in text: String, maxTerms: Int = 24) -> String {
        guard maxTerms > 0, !text.isEmpty else { return "" }
        func key(_ value: String) -> String {
            value.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
        }
        var seen: Set<String> = []
        var selected: [String] = []
        func append(_ term: String) {
            guard selected.count < maxTerms else { return }
            if seen.insert(key(term)).inserted { selected.append(term) }
        }
        var bases: Set<String> = []
        func appendNumericWithEndings(_ term: String) {
            append(term)
            guard bases.count < 4, bases.insert(key(term)).inserted else { return }
            for ending in AbbreviationFamilies.promptEndings {
                append(AbbreviationFamilies.Form(base: term, ending: ending).text)
            }
        }
        let triggeredNumericTerms = hasNumericTerms
            ? RussianRecognition.numericBaseTerms(in: text, vocabulary: vocabulary)
            : []
        for term in triggeredNumericTerms {
            appendNumericWithEndings(term)
        }
        let folded = RecognitionVocabulary.fold(text)
        var observedOther: [String] = []
        for info in termVerificationInfo {
            if info.isNumericForm {
                guard text.contains(info.term),
                      info.containsTerm.matches(in: text, foldedText: folded) else { continue }
                if triggeredNumericTerms.isEmpty {
                    appendNumericWithEndings(info.term)
                } else {
                    observedOther.append(info.term)
                }
            } else if info.containsTerm.matches(in: text, foldedText: folded) {
                observedOther.append(info.term)
            }
        }
        for term in observedOther {
            guard selected.count < maxTerms else { break }
            append(term)
        }
        if selected.count < maxTerms {
            for term in technologyVocabulary.observedTerms(in: [text], limit: min(6, maxTerms - selected.count)) {
                append(term)
            }
        }
        return selected.joined(separator: ", ")
    }

    private static let russianVowels = Set("аеёиоуыэюя")

    private static func cyrillicSound(_ word: String) -> String {
        String(word.map { russianVowels.contains($0) ? Character("*") : $0 })
    }

    struct CyrillicNameReading {
        fileprivate let original: String
        fileprivate let vocabulary: String
        fileprivate let range: NSRange
        fileprivate let left: [String]
        fileprivate let right: [String]
        let form: String
        let context: String

        fileprivate func sites(_ keys: [String], bothSides: Bool) -> [Int] {
            keys.indices.filter { i in
                let before = i >= left.count && keys[(i - left.count)..<i].elementsEqual(left)
                    && (!left.isEmpty || i == 0)
                let after = i + 1 + right.count <= keys.count && keys[(i + 1)..<(i + 1 + right.count)].elementsEqual(right)
                    && (!right.isEmpty || i + 1 == keys.count)
                return bothSides ? before && after : (before && left.count == 2 || after && right.count == 2)
            }
        }

        func confirmedText(_ reread: String, language: String?) -> String? {
            guard language?.lowercased() == "russian", TranscriptOrthography.literalRanges(in: reread).isEmpty else { return nil }
            let keys = RussianRecognition.words(reread)
            let target = form.lowercased().replacingOccurrences(of: "ё", with: "е")
            let matches = sites(keys, bothSides: true)
            if matches.count == 1, keys[matches[0]] == target {
                let revised = (original as NSString).replacingCharacters(in: range, with: form)
                return RecognitionVocabulary.apply(to: revised, vocabulary: vocabulary)
            }
            if !left.isEmpty {
                let withConjunction = keys.indices.filter { i in
                    i > left.count && keys[i] == target && keys[i - 1] == "и"
                        && keys[(i - 1 - left.count)..<(i - 1)].elementsEqual(left)
                        && (right.isEmpty || (i + 1 + right.count <= keys.count
                            && keys[(i + 1)..<(i + 1 + right.count)].elementsEqual(right)))
                }
                let trailing = Range(range, in: original).map { original[$0.upperBound...] } ?? ""
                let endsAtSentence = !right.isEmpty
                    && trailing.trimmingCharacters(in: .whitespaces).first.map({ ".!?…".contains($0) }) == true
                    && reread.trimmingCharacters(in: .whitespacesAndNewlines).last.map({ ".!?…".contains($0) }) == true
                if withConjunction.count == 1 {
                    let idx = withConjunction[0]
                    if idx + 1 + right.count <= keys.count && keys[(idx + 1)..<(idx + 1 + right.count)].elementsEqual(right) {
                        let revised = (original as NSString).replacingCharacters(in: range, with: "и " + form)
                        return RecognitionVocabulary.apply(to: revised, vocabulary: vocabulary)
                    }
                    if endsAtSentence && idx + 1 == keys.count {
                        let revised = (original as NSString).replacingCharacters(in: range, with: "и " + form)
                        return RecognitionVocabulary.apply(to: revised, vocabulary: vocabulary)
                    }
                }
                if endsAtSentence && right.isEmpty == false {
                    let sentenceMatches = keys.indices.filter { i in
                        i >= left.count && i + 1 == keys.count && keys[i] == target
                            && keys[(i - left.count)..<i].elementsEqual(left)
                    }
                    if sentenceMatches.count == 1 {
                        let revised = (original as NSString).replacingCharacters(in: range, with: form)
                        return RecognitionVocabulary.apply(to: revised, vocabulary: vocabulary)
                    }
                }
            }
            return nil
        }
    }

    /// An explicit rare spelling is a verifier hint only. The Russian acoustic
    /// model must hear the same single-vowel miss at the same site, and the
    /// independent unprompted primary must retain its consonants and ending.
    func cyrillicNameReading(original: String, acoustic: String, primary: String) -> CyrillicNameReading? {
        guard !cyrillicNamesBySound.isEmpty else { return nil }
        let words = Self.words(original)
        guard words.count >= 4 else { return nil }
        let keys = words.map { $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") }
        lazy var heard = RussianRecognition.words(acoustic)
        lazy var independent = Self.words(primary)
        lazy var rawKeys = independent.map { $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") }
        lazy var protected = TranscriptOrthography.literalRanges(in: original) + TranscriptOrthography.glossaryRanges(in: original,
            vocabulary: vocabulary, range: NSRange(original.startIndex..., in: original))
        lazy var originalFolded = RecognitionVocabulary.fold(original)
        var readings: [CyrillicNameReading] = []
        for i in words.indices {
            let old = keys[i], site = words[i].range
            guard old.count >= 5, Self.isRussianWord(old),
                  !words[i].isOrdinaryRussian, !TranscriptTerms.isKnownEntityForm(old),
                  !Self.hasAdjacentSurname(at: i, words: words, text: original as NSString),
                  !protected.contains(where: { NSIntersectionRange($0, site).length > 0 }) else { continue }
            let exactForms = cyrillicNamesBySound[Self.cyrillicSound(old)]
            let prostheticStripped = exactForms == nil && old.first.map(Self.russianVowels.contains) == true
                ? String(old.dropFirst()) : nil
            let forms = exactForms ?? prostheticStripped.flatMap { cyrillicNamesBySound[Self.cyrillicSound($0)] }
            guard let forms else { continue }
            let matches = Set(forms.filter { form in
                let key = form.lowercased().replacingOccurrences(of: "ё", with: "е")
                if exactForms != nil {
                    return key.first == old.first && key.last == old.last && zip(key, old).filter({ $0.0 != $0.1 }).count == 1
                }
                guard let stripped = prostheticStripped, key.count == stripped.count,
                      key.first == stripped.first, key.last == stripped.last else { return false }
                let diffs = zip(key, stripped).filter { $0.0 != $0.1 }
                return (1...2).contains(diffs.count) && diffs.allSatisfy { Self.russianVowels.contains($0.0) && Self.russianVowels.contains($0.1) }
            })
            guard matches.count == 1, let form = matches.first else { continue }
            let formKey = form.lowercased().replacingOccurrences(of: "ё", with: "е")
            let adjacent = termVerificationInfo.lazy
                .filter { $0.containsTerm.matches(in: original, foldedText: originalFolded) }
                .prefix(7)
                .map(\.term)
            let context = (Array(adjacent) + [form]).joined(separator: ", ")
            let leftAnchors = Array(keys[..<i].suffix(2))
            let rightAnchors = Array(keys[(i + 1)...].prefix(2))
            let reading = CyrillicNameReading(original: original, vocabulary: vocabulary, range: site, left: leftAnchors,
                right: rightAnchors, form: form, context: context)
            guard reading.sites(keys, bothSides: true) == [i] else { continue }
            let directEvidence = reading.sites(heard, bothSides: true)
            let evidenceMatchesAcoustic: Bool
            var acousticHeardWord = ""
            if directEvidence.count == 1 {
                let heardWord = heard[directEvidence[0]]
                acousticHeardWord = heardWord
                evidenceMatchesAcoustic = heardWord == old || (
                    prostheticStripped != nil
                        && heardWord.count == formKey.count
                        && heardWord.first == formKey.first && heardWord.last == formKey.last
                        && zip(heardWord, formKey).filter({ $0.0 != $0.1 }).count <= 1
                        && Self.cyrillicSound(heardWord) == Self.cyrillicSound(formKey)
                )
            } else if directEvidence.isEmpty, !leftAnchors.isEmpty, !rightAnchors.isEmpty {
                let conjEvidence = heard.indices.filter { k in
                    k > leftAnchors.count && k + 1 + rightAnchors.count <= heard.count
                        && heard[k - 1] == "и"
                        && heard[(k - 1 - leftAnchors.count)..<(k - 1)].elementsEqual(leftAnchors)
                        && heard[(k + 1)..<(k + 1 + rightAnchors.count)].elementsEqual(rightAnchors)
                }
                if conjEvidence.count == 1 {
                    let heardWord = heard[conjEvidence[0]]
                    acousticHeardWord = heardWord
                    evidenceMatchesAcoustic = heardWord.count == formKey.count
                        && heardWord.first == formKey.first && heardWord.last == formKey.last
                        && zip(heardWord, formKey).filter({ $0.0 != $0.1 }).count <= 1
                        && Self.cyrillicSound(heardWord) == Self.cyrillicSound(formKey)
                } else {
                    evidenceMatchesAcoustic = false
                }
            } else {
                evidenceMatchesAcoustic = false
            }
            guard evidenceMatchesAcoustic else { continue }
            let close = reading.sites(rawKeys, bothSides: false).filter { j in
                var word = rawKeys[j]
                guard word != old || (prostheticStripped != nil && acousticHeardWord != old),
                      !independent[j].isOrdinaryRussian, !TranscriptTerms.isKnownEntityForm(word),
                      !Self.hasAdjacentSurname(at: j, words: independent, text: primary as NSString) else { return false }
                if prostheticStripped != nil && word == old { return true }
                if word.count == old.count + 1, let first = word.first, Self.russianVowels.contains(first) { word.removeFirst() }
                return word.first == old.first && word.last == old.last && Self.cyrillicSound(word) == Self.cyrillicSound(old)
            }
            if close.count == 1 { readings.append(reading) }
        }
        return readings.count == 1 ? readings.first : nil
    }

    /// Near misses are suggestions for a fresh audio decode, never direct text
    /// replacements. Short English initialisms stay unchanged; a unique explicit
    /// Cyrillic initialism can supply a cross-script audio hypothesis.
    /// Numeric near misses suggest a spelling only; the fresh decode must
    /// independently contain that exact form at the same local anchors.
    func numericRepairContext(in original: String) -> String? {
        guard hasNumericTerms else { return nil }
        return RussianRecognition.numericRepairContext(in: original, vocabulary: vocabulary, expected: numericRepairForm)
    }

    func restoringNumericName(original: String, candidate: String) -> String? {
        guard hasNumericTerms else { return nil }
        return RussianRecognition.restoringNumericName(original: original, candidate: apply(to: candidate),
                                                          vocabulary: vocabulary, expected: numericRepairForm)
    }

    private func numericRepairForm(_ source: String) -> String? {
        guard hasNumericTerms, Self.isRussianWord(source),
              let suggestion = numericSuggestion(source),
              let apostrophe = suggestion.firstIndex(of: "'") else { return nil }
        let term = String(suggestion[..<apostrophe])
        let ending = String(suggestion[suggestion.index(after: apostrophe)...]).lowercased()
        let acronym = String(term.drop(while: \.isNumber)).lowercased().replacingOccurrences(of: "ё", with: "е")
        let lower = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !ending.isEmpty, lower.hasSuffix(acronym + ending),
              apply(to: source) == source,
              !termVerificationInfo.contains(where: { $0.containsTerm.matches(in: source, foldedText: lower) }),
              promptHypothesis(source) == suggestion else { return nil }
        let suggestionFolded = RecognitionVocabulary.fold(suggestion)
        guard !termVerificationInfo.contains(where: {
            $0.term != term && $0.containsTerm.matches(in: suggestion, foldedText: suggestionFolded)
        }) else { return nil }
        return suggestion
    }

    func promptHypothesis(_ text: String) -> String {
        promptResult(text).text
    }

    /// A compact glossary for a fresh decode, containing only terms observed in
    /// either hypothesis or supported by the existing conservative hint path.
    func relevantTerms(in texts: [String]) -> String {
        var seenObserved: Set<String> = []
        let observed = texts.flatMap { [$0, promptHypothesis($0)] }.filter { seenObserved.insert($0).inserted }
        let observedPairs = observed.map { ($0, RecognitionVocabulary.fold($0)) }
        var seen: Set<String> = []
        var relevant: [String] = []
        for info in termVerificationInfo where observedPairs.contains(where: { info.containsTerm.matches(in: $0.0, foldedText: $0.1) }) {
            if seen.insert(info.term.lowercased()).inserted { relevant.append(info.term) }
            if relevant.count == 8 { break }
        }
        if relevant.count < 8 {
            relevant += technologyVocabulary.observedTerms(in: texts, limit: 8 - relevant.count)
        }
        return relevant.joined(separator: ", ")
    }

    private func matchesPromptTerm(_ term: String, in text: String, foldedText: String) -> Bool {
        if let compiled = containsTermByTerm[term] {
            return compiled.matches(in: text, foldedText: foldedText)
        }
        return RecognitionVocabulary.contains(term, in: text, foldedText: foldedText)
    }

    func matchingPromptTerms(_ candidateTerms: [String], inAny texts: [String]) -> [String] {
        guard !candidateTerms.isEmpty, !texts.isEmpty else { return [] }
        let pairs = texts.map { ($0, RecognitionVocabulary.fold($0)) }
        return candidateTerms.filter { term in
            pairs.contains { matchesPromptTerm(term, in: $0.0, foldedText: $0.1) }
        }
    }

    func matchingPromptTerms(_ candidateTerms: [String], inAll texts: [String]) -> [String] {
        guard !candidateTerms.isEmpty, !texts.isEmpty else { return [] }
        let pairs = texts.map { ($0, RecognitionVocabulary.fold($0)) }
        return candidateTerms.filter { term in
            pairs.allSatisfy { matchesPromptTerm(term, in: $0.0, foldedText: $0.1) }
        }
    }

    /// Compact glossary for Qwen verification prompts. Small user dictionaries
    /// (<= maxTerms) are passed in full so rare Cyrillic/foreign terms garbled
    /// by both primary models (e.g. «Эгиопой» -> «Геопэй») stay visible; large
    /// dictionaries are shortlisted to observed, phonetic-hint, and near-miss
    /// candidates so prompt prefill stays fast without losing recall.
    var hasLearnedHints: Bool { !learnedTargetsByKey.isEmpty }

    func learnedHintHits(in text: String) -> [LearnedHintHit] {
        guard !learnedTargetsByKey.isEmpty, learnedMaxWords > 0, !text.isEmpty else { return [] }
        let words = Self.words(text)
        guard !words.isEmpty else { return [] }
        let ns = text as NSString
        var cachedProtected: [NSRange]?
        var hits: [LearnedHintHit] = []
        var index = 0
        while index < words.count {
            var matched: (LearnedHintHit, Int)?
            let maxCount = min(learnedMaxWords, words.count - index)
            for count in stride(from: maxCount, through: 1, by: -1) {
                let range = NSRange(
                    location: words[index].range.location,
                    length: NSMaxRange(words[index + count - 1].range) - words[index].range.location
                )
                let observed = ns.substring(with: range)
                if count > 1 && !Self.joinable(observed) { continue }
                let key = LearnedTermHints.normalizedKey(observed)
                var targets = learnedTargetsByKey[key]
                if targets == nil, count == 1,
                   let apos = observed.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                    let tail = String(observed[observed.index(after: apos)...])
                    if AbbreviationFamilies.ending(tail, numeric: false) != nil {
                        let baseKey = LearnedTermHints.normalizedKey(String(observed[..<apos]))
                        targets = learnedTargetsByKey[baseKey]
                    }
                }
                guard let targets, targets.count == 1, let target = targets.first else { continue }
                if cachedProtected == nil {
                    cachedProtected = TranscriptOrthography.literalRanges(in: text)
                }
                guard !cachedProtected!.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                matched = (LearnedHintHit(
                    range: range,
                    observed: observed,
                    target: target,
                    isNonLexical: LearnedTermHints.isSafeNonLexicalHint(observed)
                ), count)
                break
            }
            if let (hit, count) = matched {
                hits.append(hit)
                index += count
            } else {
                index += 1
            }
        }
        return hits
    }

    func verificationVocabulary(in texts: [String], maxTerms: Int = 24, priorityTerms: [String] = []) -> String {
        guard maxTerms > 0 else { return "" }
        var seen: Set<String> = []
        var selected: [String] = []
        func append(_ term: String) {
            guard selected.count < maxTerms else { return }
            if seen.insert(term.lowercased()).inserted { selected.append(term) }
        }
        if !learnedTargetsByKey.isEmpty {
            for text in texts {
                for hit in learnedHintHits(in: text) {
                    append(hit.target)
                }
            }
        }
        if terms.count <= maxTerms {
            for term in terms {
                if TechnologyVocabulary.requiresCompanyContext(term) || TechnologyVocabulary.requiresNearbyContext(term) {
                    continue
                }
                append(term)
            }
        } else {
            let rawObserved = texts.flatMap { [$0, promptHypothesis($0)] }
            var seenObserved: Set<String> = []
            let observed = rawObserved.filter { seenObserved.insert($0).inserted }
            let observedFolded = observed.map { $0.lowercased().replacingOccurrences(of: "ё", with: "е") }
            for info in termVerificationInfo where zip(observed, observedFolded).contains(where: { info.containsTerm.matches(in: $0.0, foldedText: $0.1) }) {
                append(info.term)
            }
            if selected.count < maxTerms && !priorityTerms.isEmpty {
                for term in priorityTerms {
                    if TechnologyVocabulary.requiresCompanyContext(term) || TechnologyVocabulary.requiresNearbyContext(term) {
                        continue
                    }
                    append(term)
                }
            }
            if selected.count < maxTerms {
                var rawWords: [String] = []
                var seenRawWords: Set<String> = []
                var rawTwoWordSpans: [String] = []
                var seenRawTwoWordSpans: Set<String> = []
                var rawSpans: [String] = []
                var seenRawSpans: Set<String> = []
                for text in texts {
                    let words = Self.words(text)
                    for w in words where seenRawWords.insert(w.text).inserted {
                        rawWords.append(w.text)
                    }
                    guard words.count >= 2 else { continue }
                    let ns = text as NSString
                    for start in words.indices {
                        for width in 2...3 where start + width <= words.count {
                            let end = start + width - 1
                            let spanRange = NSRange(location: words[start].range.location,
                                                    length: NSMaxRange(words[end].range) - words[start].range.location)
                            let spanText = ns.substring(with: spanRange)
                            if Self.joinable(spanText) {
                                if seenRawSpans.insert(spanText).inserted { rawSpans.append(spanText) }
                                if width == 2, seenRawTwoWordSpans.insert(spanText).inserted { rawTwoWordSpans.append(spanText) }
                            } else if width == 2,
                                      spanText.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-.'’".contains($0) }) {
                                if seenRawTwoWordSpans.insert(spanText).inserted { rawTwoWordSpans.append(spanText) }
                            }
                        }
                    }
                }

                let numericCandidates = rawWords.filter { $0.first?.isNumber == true }
                    + rawTwoWordSpans.filter { $0.first?.isNumber == true }

                let hasAnyInitKeys = termVerificationInfo.contains { $0.eligibleForNearMiss && !$0.initialismKeys.isEmpty }
                var candidateInitialismKeys: [(span: String, key: String, scalars: [UInt32])] = []
                if hasAnyInitKeys {
                    for word in rawWords {
                        if word.allSatisfy(\.isNumber) { continue }
                        let folded = word.lowercased().replacingOccurrences(of: "ё", with: "е")
                        guard !AbbreviationFamilies.isRussianFunctionWord(folded),
                              !TranscriptTerms.isCommonRussianWord(folded) else { continue }
                        let k = cachedSoundKey(word)
                        if k.count >= 3 { candidateInitialismKeys.append((word, k, Self.scalarArray(k))) }
                        if Self.isRussianWord(folded) {
                            let expanded = Self.expandSpokenCyrillicInitialisms(
                                in: word, excluding: explicitTerms, allowSingleToken: true
                            )
                            if expanded != word {
                                let ek = cachedSoundKey(expanded)
                                if ek.count >= 3 { candidateInitialismKeys.append((word, ek, Self.scalarArray(ek))) }
                            }
                        }
                    }
                    for spanText in rawSpans {
                        let foldedSpan = spanText.lowercased().replacingOccurrences(of: "ё", with: "е")
                        let k = cachedSoundKey(foldedSpan)
                        if k.count >= 3 { candidateInitialismKeys.append((spanText, k, Self.scalarArray(k))) }
                        let expanded = Self.expandSpokenCyrillicInitialisms(in: spanText, excluding: explicitTerms)
                        if expanded != spanText {
                            let ek = cachedSoundKey(expanded.lowercased().replacingOccurrences(of: "ё", with: "е"))
                            if ek.count >= 3 { candidateInitialismKeys.append((spanText, ek, Self.scalarArray(ek))) }
                        }
                    }
                }

                var candidateFoldedBuckets: [[(span: String, scalars: [UInt32], mask: UInt64)]] = []
                for spanText in (rawWords + rawTwoWordSpans) {
                    let folded = String(spanText.lowercased().replacingOccurrences(of: "ё", with: "е").filter { $0.isLetter || $0.isNumber })
                    guard folded.count >= 5, folded.contains(where: \.isLetter) else { continue }
                    let sc = Self.scalarArray(folded)
                    while candidateFoldedBuckets.count <= sc.count { candidateFoldedBuckets.append([]) }
                    candidateFoldedBuckets[sc.count].append((spanText, sc, Self.letterMask(sc)))
                }

                let rawWordFolded = rawWords.map { (span: $0, folded: $0.lowercased().replacingOccurrences(of: "ё", with: "е")) }
                    .filter { $0.folded.count >= 4 }
                let candidateWords: [(span: String, folded: String, scalars: [UInt32], mask: UInt64, isRussian: Bool)] = rawWordFolded.map {
                    let sc = Self.scalarArray($0.folded)
                    return ($0.span, $0.folded, sc, Self.letterMask(sc), Self.isRussianWord($0.folded))
                }
                var candidateWordsByFirst: [UInt32: [(span: String, scalars: [UInt32])]] = [:]
                var russianCandidateWordsBuckets: [[(span: String, scalars: [UInt32], mask: UInt64)]] = []
                for item in candidateWords {
                    if item.scalars.count >= 5, let first = item.scalars.first {
                        candidateWordsByFirst[first, default: []].append((item.span, item.scalars))
                    }
                    if item.isRussian {
                        while russianCandidateWordsBuckets.count <= item.scalars.count { russianCandidateWordsBuckets.append([]) }
                        russianCandidateWordsBuckets[item.scalars.count].append((item.span, item.scalars, item.mask))
                    }
                }
                var candidateKeySpanBuckets: [[(span: String, key: String, scalars: [UInt32], mask: UInt64)]] = []
                var minCandKeyLen = Int.max
                var maxCandKeyLen = 0
                var articulatoryByPrefix2: [UInt64: [(span: String, key: String)]] = [:]
                for item in candidateWords {
                    let k = cachedSoundKey(item.folded)
                    guard k.count >= 3 else { continue }
                    let sc = Self.scalarArray(k)
                    if sc.count < minCandKeyLen { minCandKeyLen = sc.count }
                    if sc.count > maxCandKeyLen { maxCandKeyLen = sc.count }
                    while candidateKeySpanBuckets.count <= sc.count { candidateKeySpanBuckets.append([]) }
                    candidateKeySpanBuckets[sc.count].append((item.span, k, sc, Self.letterMask(sc)))
                    if k.count >= 8, let p2 = Self.firstTwoScalarKey(k) {
                        articulatoryByPrefix2[p2, default: []].append((item.span, k))
                    }
                }
                for spanText in rawSpans where spanText.filter(\.isLetter).count >= 5 {
                    let spanKey = cachedSoundKey(spanText.lowercased().replacingOccurrences(of: "ё", with: "е"))
                    if spanKey.count >= 4 {
                        let sc = Self.scalarArray(spanKey)
                        if sc.count < minCandKeyLen { minCandKeyLen = sc.count }
                        if sc.count > maxCandKeyLen { maxCandKeyLen = sc.count }
                        while candidateKeySpanBuckets.count <= sc.count { candidateKeySpanBuckets.append([]) }
                        candidateKeySpanBuckets[sc.count].append((spanText, spanKey, sc, Self.letterMask(sc)))
                        if spanKey.count >= 8, let p2 = Self.firstTwoScalarKey(spanKey) {
                            articulatoryByPrefix2[p2, default: []].append((spanText, spanKey))
                        }
                    }
                }
                var candidateTwoConsonantBySkel: [String: [String]] = [:]
                for item in candidateWords where item.folded.count >= 5 && item.isRussian
                    && !TranscriptTerms.isCommonRussianWord(item.folded)
                    && !TranscriptTerms.isKnownEntityForm(item.folded)
                    && !AbbreviationFamilies.isRussianFunctionWord(item.folded) {
                    let skel = RecognitionContext.consonantSkeleton(item.folded)
                    if skel.count == 2 {
                        candidateTwoConsonantBySkel[skel, default: []].append(item.span)
                    }
                }

                var ranked: [(score: Int, order: Int, term: String)] = []
                for (order, info) in termVerificationInfo.enumerated() where info.eligibleForNearMiss && !seen.contains(info.lower) {
                    var bestScore: Int?
                    var compatibilityCache: [String: Bool]?
                    func isCompatible(_ span: String) -> Bool {
                        if let cached = compatibilityCache?[span] { return cached }
                        let ok = isVerificationSpanCompatible(span, for: info.term)
                        if compatibilityCache == nil { compatibilityCache = [:] }
                        compatibilityCache?[span] = ok
                        return ok
                    }
                    func record(_ score: Int) {
                        if let current = bestScore {
                            if score < current { bestScore = score }
                        } else {
                            bestScore = score
                        }
                    }

                    if info.isNumericAcronym, AbbreviationFamilies.isBase(info.term) {
                        let form = AbbreviationFamilies.Form(base: info.term, ending: "")
                        if numericCandidates.contains(where: {
                            AbbreviationFamilies.isNumericAcronymNearMiss($0, of: form, allowEndingMismatch: true)
                                && isCompatible($0)
                        }) {
                            record(0)
                        }
                    }

                    if !info.initialismKeys.isEmpty {
                        for item in candidateInitialismKeys {
                            let key = item.key
                            if info.initialismKeys.contains(key) {
                                if isCompatible(item.span) {
                                    record(0)
                                    break
                                }
                                continue
                            }
                            let keyScalars = item.scalars
                            guard keyScalars.count >= 5, let firstS = keyScalars.first else { continue }
                            for targetScalars in info.initialismKeyScalars where targetScalars.count >= 5
                                && abs(keyScalars.count - targetScalars.count) <= 1 && firstS == targetScalars[0] {
                                if Self.boundedDistance(keyScalars, targetScalars, maxDist: 1) == 1, isCompatible(item.span) {
                                    record(1)
                                }
                            }
                        }
                    }

                    if info.hasCyrillicLetters && info.foldedLettersScalars.count >= 5 {
                        let targetScalars = info.foldedLettersScalars
                        let targetMask = info.foldedLettersMask
                        let targetCount = targetScalars.count
                        let targetFirst = targetScalars[0]
                        if targetCount < candidateFoldedBuckets.count {
                            for item in candidateFoldedBuckets[targetCount] where item.scalars == targetScalars {
                                if isCompatible(item.span) {
                                    record(0)
                                    break
                                }
                            }
                        }
                        let minFoldLen = max(5, targetCount - 2)
                        let maxFoldLen = min(candidateFoldedBuckets.count - 1, targetCount + 2)
                        if minFoldLen <= maxFoldLen {
                            for candLen in minFoldLen...maxFoldLen {
                                let bucket = candidateFoldedBuckets[candLen]
                                if bucket.isEmpty { continue }
                                let diff = abs(candLen - targetCount)
                                let minLen = min(candLen, targetCount)
                                let maxDist = minLen >= 7 ? 2 : 1
                                for item in bucket {
                                    let candScalars = item.scalars
                                    if candScalars == targetScalars { continue }
                                    let extraA = (item.mask & ~targetMask).nonzeroBitCount
                                    let extraB = (targetMask & ~item.mask).nonzeroBitCount
                                    guard extraA <= 2 && extraB <= 2 else { continue }
                                    var candidateScore: Int?
                                    if candScalars[0] == targetFirst,
                                       (candScalars.starts(with: targetScalars) || targetScalars.starts(with: candScalars)) {
                                        candidateScore = diff
                                    }
                                    if diff <= maxDist, extraA <= maxDist, extraB <= maxDist {
                                        let dist = Self.boundedDistance(candScalars, targetScalars, maxDist: maxDist)
                                        if dist <= maxDist {
                                            candidateScore = candidateScore.map { min($0, dist) } ?? dist
                                        }
                                    }
                                    if let score = candidateScore, isCompatible(item.span) {
                                        record(score)
                                    }
                                }
                            }
                        }
                    }

                    if info.soundKeyScalars.count >= 3 {
                        let infoLowerScalars = info.lowerScalars
                        let infoLowerMask = info.lowerMask
                        let infoLowerCount = infoLowerScalars.count
                        if infoLowerCount > 0 {
                            let infoLowerFirst = infoLowerScalars[0]
                            if let firstBucket = candidateWordsByFirst[infoLowerFirst] {
                                for item in firstBucket {
                                    let wordScalars = item.scalars
                                    if infoLowerScalars.starts(with: wordScalars) || wordScalars.starts(with: infoLowerScalars) {
                                        let score = min(2, max(1, abs(wordScalars.count - infoLowerCount)))
                                        if isCompatible(item.span) { record(score) }
                                    }
                                }
                            }
                            if info.isRussian, !russianCandidateWordsBuckets.isEmpty {
                                let minW = max(4, infoLowerCount - 2)
                                let maxW = min(russianCandidateWordsBuckets.count - 1, infoLowerCount + 2)
                                if minW <= maxW {
                                    for candLen in minW...maxW {
                                        let lenBucket = russianCandidateWordsBuckets[candLen]
                                        if lenBucket.isEmpty { continue }
                                        for item in lenBucket {
                                            guard (item.mask & ~infoLowerMask).nonzeroBitCount <= 2,
                                                  (infoLowerMask & ~item.mask).nonzeroBitCount <= 2 else { continue }
                                            let dist = Self.boundedDistance(item.scalars, infoLowerScalars, maxDist: 2)
                                            if dist <= 2, isCompatible(item.span) { record(dist) }
                                        }
                                    }
                                }
                            }
                        }
                        let targetKeyScalars = info.soundKeyScalars
                        let targetKeyMask = info.soundKeyMask
                        let targetKeyCount = targetKeyScalars.count
                        let maxDist = targetKeyCount >= 6 ? 2 : 1
                        let minLen = max(minCandKeyLen, max(3, targetKeyCount - maxDist))
                        let maxLen = min(min(maxCandKeyLen, candidateKeySpanBuckets.count - 1), targetKeyCount + maxDist)
                        if minLen <= maxLen {
                            for candLen in minLen...maxLen {
                                let bucket = candidateKeySpanBuckets[candLen]
                                if bucket.isEmpty { continue }
                                for item in bucket {
                                    guard (item.mask & ~targetKeyMask).nonzeroBitCount <= maxDist,
                                          (targetKeyMask & ~item.mask).nonzeroBitCount <= maxDist else { continue }
                                    let dist = Self.boundedDistance(item.scalars, targetKeyScalars, maxDist: maxDist)
                                    if dist <= maxDist, isCompatible(item.span) {
                                        record(dist)
                                    }
                                }
                            }
                        }
                        if bestScore == nil, !info.articulatoryFirstTwo.isEmpty {
                            for p2 in info.articulatoryFirstTwo {
                                guard let bucket = articulatoryByPrefix2[p2] else { continue }
                                for item in bucket {
                                    var matchedArtic = false
                                    for targetKey in info.articulatoryKeys where targetKey.count >= 8 {
                                        if Self.articulatoryKeyDistance(item.key, targetKey) <= 2.0 {
                                            matchedArtic = true
                                            break
                                        }
                                    }
                                    if matchedArtic, isCompatible(item.span) {
                                        record(2)
                                    }
                                }
                            }
                        }
                    }

                    if let skel = info.twoConsonantSkeleton, let matches = candidateTwoConsonantBySkel[skel] {
                        for span in matches where RecognitionContext.isTwoConsonantCyrillicNearMiss(span, term: info.term)
                            && isCompatible(span) {
                            record(1)
                            break
                        }
                    }

                    if let score = bestScore {
                        ranked.append((score, order, info.term))
                    }
                }
                ranked.sort { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score < rhs.score }
                    return lhs.order < rhs.order
                }
                for item in ranked {
                    guard selected.count < maxTerms else { break }
                    append(item.term)
                }
            }
        }
        if selected.count < maxTerms {
            for term in technologyVocabulary.observedTerms(in: texts, limit: min(6, maxTerms - selected.count)) {
                append(term)
            }
        }
        return selected.joined(separator: ", ")
    }

    func hasUnresolvedNearMiss(in text: String, acoustic: String, knownCyrillicPromptSites: Bool? = nil) -> Bool {
        if knownCyrillicPromptSites ?? !promptAssessment(canonical: text).cyrillicSites.isEmpty { return true }
        if cyrillicNameReading(original: text, acoustic: acoustic, primary: text) != nil { return true }
        guard !twoConsonantTermsBySkel.isEmpty || !longArticulatoryInfosByFirst.isEmpty else { return false }
        let tokens = Self.words(text)
        guard !tokens.isEmpty else { return false }
        let foldedText = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        for (index, token) in tokens.enumerated() {
            let word = token.text
            let folded = word.lowercased().replacingOccurrences(of: "ё", with: "е")
            if !twoConsonantTermsBySkel.isEmpty, word.count >= 5, Self.isRussianWord(word),
               !explicitTerms.contains(word.lowercased()), !explicitTerms.contains(folded),
               !explicitInflectedTerms.contains(folded),
               !TranscriptTerms.isCommonRussianWord(folded),
               !TranscriptTerms.isKnownEntityForm(folded),
               !AbbreviationFamilies.isRussianFunctionWord(folded) {
                let skel = RecognitionContext.consonantSkeleton(folded)
                if skel.count == 2, let indices = twoConsonantTermsBySkel[skel] {
                    for idx in indices {
                        let term = termVerificationInfo[idx].term
                        if RecognitionContext.isTwoConsonantCyrillicNearMiss(word, term: term),
                           isVerificationSpanCompatible(word, for: term) {
                            return true
                        }
                    }
                }
            }
            if !longArticulatoryInfosByFirst.isEmpty, index + 1 < tokens.count {
                let nextWord = tokens[index + 1].text
                guard word.count + nextWord.count >= 7 else { continue }
                let nextFolded = nextWord.lowercased().replacingOccurrences(of: "ё", with: "е")
                guard !AbbreviationFamilies.isRussianFunctionWord(folded),
                      !AbbreviationFamilies.isRussianFunctionWord(nextFolded),
                      (!TranscriptTerms.isCommonRussianWord(folded) || !TranscriptTerms.isCommonRussianWord(nextFolded)) else { continue }
                let span = word + " " + nextWord
                guard span.filter(\.isLetter).count >= 7 else { continue }
                let spanFolded = folded + " " + nextFolded
                guard !explicitTerms.contains(span.lowercased()),
                      !explicitTerms.contains(spanFolded) else { continue }
                for key in Self.articulatorySoundKeys(for: span, phones: phones) where key.count >= 8 {
                    guard let first = key.first, let indices = longArticulatoryInfosByFirst[first] else { continue }
                    for idx in indices {
                        let info = termVerificationInfo[idx]
                        if info.articulatoryFirstTwo.contains(Self.firstTwoScalarKey(key) ?? 0),
                           info.articulatoryKeys.contains(where: { $0.count >= 8 && Self.articulatoryKeyDistance(key, $0) <= 2.0 }),
                           !info.containsTerm.matches(in: text, foldedText: foldedText), // perf-checked: O(1) bucket hit per OOV span
                           isVerificationSpanCompatible(span, for: info.term) {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    func isAllKnownRussianWithoutNearMiss(in text: String, acoustic: String) -> Bool {
        let tokens = Self.words(text)
        guard !tokens.isEmpty else { return false }
        for token in tokens {
            let folded = token.text.lowercased().replacingOccurrences(of: "ё", with: "е")
            guard folded.unicodeScalars.allSatisfy({ (0x430...0x44f).contains($0.value) }),
                  TranscriptTerms.isCommonRussianWord(folded) || AbbreviationFamilies.isRussianFunctionWord(folded) else {
                return false
            }
        }
        guard apply(to: text) == text,
              promptAssessment(canonical: text).cyrillicSites.isEmpty,
              !hasUnresolvedNearMiss(in: text, acoustic: acoustic, knownCyrillicPromptSites: false) else {
            return false
        }
        return true
    }

    func observedTechnologyTerms(in text: String, limit: Int = 8) -> [String] {
        guard !text.isEmpty, limit > 0 else { return [] }
        return technologyVocabulary.observedTerms(in: [text], limit: limit)
    }

    private func isExplicitFormOfAnotherTerm(_ foldedWord: String, excluding term: String) -> Bool {
        guard explicitInflectedTerms.contains(foldedWord) else { return false }
        let foldedTerm = term.lowercased().replacingOccurrences(of: "ё", with: "е")
        if foldedWord == foldedTerm { return false }
        if RecognitionVocabulary.cyrillicInflectedForms(for: term).contains(foldedWord) { return false }
        return true
    }

    private func isVerificationSpanCompatible(_ span: String, for term: String) -> Bool {
        let spanWords = Self.words(span)
        guard !spanWords.isEmpty else { return false }
        let foldedTerm = term.lowercased().replacingOccurrences(of: "ё", with: "е")
        let aliases = pronunciationsByTermFolded[foldedTerm] ?? []
        guard TermComponents.spanConfirmsAddedComponents(
            sourceSpan: span,
            term: term,
            spokenAliases: aliases
        ) else { return false }

        if spanWords.count == 1 {
            let rawWord = spanWords[0].text
            let foldedWord = rawWord.lowercased().replacingOccurrences(of: "ё", with: "е")
            if rawWord.allSatisfy(\.isNumber) { return foldedWord == foldedTerm }
            if Self.isInitialism(term), term.count == 2,
               term.unicodeScalars.allSatisfy({ $0.value < 0x80 }),
               foldedWord != foldedTerm,
               !aliases.contains(Self.sound(rawWord, phones: phones)) {
                return false
            }
            if isExplicitFormOfAnotherTerm(foldedWord, excluding: term) { return false }
            if TechnologyVocabulary.matchesIndependentCatalogForm(foldedWord, excluding: term) { return false }
            if (TranscriptTerms.isCommonRussianWord(foldedWord) || AbbreviationFamilies.isRussianFunctionWord(foldedWord)),
               foldedWord != foldedTerm,
               !RecognitionVocabulary.cyrillicInflectedForms(for: term).contains(foldedWord),
               !aliases.contains(foldedWord) {
                return false
            }
        } else if spanWords.count == 2 {
            let w0 = spanWords[0].text.lowercased().replacingOccurrences(of: "ё", with: "е")
            let w1 = spanWords[1].text.lowercased().replacingOccurrences(of: "ё", with: "е")
            if AbbreviationFamilies.isRussianFunctionWord(w0) {
                if isExplicitFormOfAnotherTerm(w1, excluding: term) { return false }
                if TechnologyVocabulary.matchesIndependentCatalogForm(w1, excluding: term) { return false }
            }
        }
        return true
    }

    func contextualVocabulary(in texts: [String]) -> String {
        let observed = technologyVocabulary.observedTerms(in: texts, limit: 8)
        guard !observed.isEmpty else { return vocabulary }
        return ([vocabulary].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } + observed)
            .joined(separator: ", ")
    }

    func technologyRereadHint(in text: String) -> (term: String, range: Range<String.Index>)? {
        technologyVocabulary.rereadHint(in: text)
    }

    /// These conservative hints must not authorize a rewrite of an entire turn.
    /// Report the actual prompt traversal, including normalization and competing
    /// phrase matches, so callers can require a localized audio-confirmed repair.
    func hasCyrillicHints(in text: String) -> Bool {
        promptResult(text).hasCyrillicHints
    }

    private static func makeFocusedNameRegex(for name: String) -> NSRegularExpression? {
        let pattern = #"(?<![\p{L}\p{M}\p{N}])с\s+"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{M}\p{N}])"#
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// Give the audio decoder only explicit name phrases independently heard by
    /// the verifier. Its unrelated wording must not outweigh the original audio.
    func focusedNameHypothesis(original: String, corroboration: String) -> String? {
        guard !focusedNameMatchers.isEmpty else { return nil }
        let corroborationFolded = corroboration.lowercased().replacingOccurrences(of: "ё", with: "е")
        let corroborationRange = NSRange(location: 0, length: corroboration.utf16.count)
        lazy var originalFolded = original.lowercased().replacingOccurrences(of: "ё", with: "е")
        lazy var originalRange = NSRange(location: 0, length: original.utf16.count)
        var phrases: [String] = []
        for matcher in focusedNameMatchers {
            guard corroborationFolded.contains(matcher.foldedNeedle),
                  matcher.regex.firstMatch(in: corroboration, range: corroborationRange) != nil else { continue }
            let presentInOriginal = originalFolded.contains(matcher.foldedNeedle)
                && matcher.regex.firstMatch(in: original, range: originalRange) != nil
            guard !presentInOriginal else { continue }
            phrases.append("с " + matcher.name)
        }
        return phrases.isEmpty ? nil : phrases.joined(separator: ", ")
    }

    func promptResult(_ text: String) -> (text: String, hasCyrillicHints: Bool) {
        let assessment = promptAssessment(canonical: apply(to: text))
        return (assessment.text, !assessment.cyrillicSites.isEmpty)
    }

    func promptAssessment(canonical normalized: String) -> (text: String, cyrillicSites: [NSRange]) {
        let ns = normalized as NSString
        let words = Self.words(normalized)
        let protected = TranscriptOrthography.literalRanges(in: normalized)
        // Filter terms once against the whole normalized turn instead of running
        // every glossary regex against every 1..3-word span (O(W*T) regexes).
        // Function-word acronyms (e.g. ПО) keep stricter surrounding checks, so
        // retain them in the shortlist when present as case-folded tokens.
        let normalizedFolded = normalized.lowercased().replacingOccurrences(of: "ё", with: "е")
        var cachedPresentInfos: [TermVerificationInfo]?
        func resolvedPresentContains() -> [RecognitionVocabulary.ContainsTerm] {
            if let cachedPresentInfos { return cachedPresentInfos.map(\.containsTerm) }
            let infos = termVerificationInfo.filter { info in
                info.isFunctionWordBase || info.containsTerm.matches(in: normalized, foldedText: normalizedFolded)
            }
            cachedPresentInfos = infos
            return infos.map(\.containsTerm)
        }
        let wordIsOrdinary = words.map(\.isOrdinaryRussian)
        var localSoundKeys: [String: String] = [:]
        var replacements: [(NSRange, String)] = []
        var cyrillicSites: [NSRange] = []
        var index = 0
        while index < words.count {
            var found: (NSRange, String, Int)?
            for count in stride(from: min(3, words.count - index), through: 1, by: -1) {
                let isBoundary = count > 1 && (Self.isStandaloneBoundaryWord(words[index].text)
                    || Self.isStandaloneBoundaryWord(words[index + count - 1].text))
                if isBoundary && count > 2 { continue }
                let range = NSRange(location: words[index].range.location,
                    length: NSMaxRange(words[index + count - 1].range) - words[index].range.location)
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                let source = ns.substring(with: range)
                if Self.hasGluedLeadingHyphen(before: range, in: normalized) { continue }
                if count == 1 {
                    let wordText = words[index].text
                    if !(wordIsOrdinary[index] && !wordText.contains("'") && !wordText.contains("’")),
                       let suggestion = cyrillicSuggestion(source, presentContainsProvider: resolvedPresentContains) {
                        cyrillicSites.append(range)
                        found = (range, suggestion, count); break
                    }
                }
                guard source.filter(\.isLetter).count >= 6 else { continue }
                if source.contains("&") {
                    guard count > 1, source.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-‐‑'’&".contains($0) }),
                          let span = Range(range, in: normalized) else { continue }
                    let surrounding = String(normalized[..<span.lowerBound].reversed().prefix { !$0.isWhitespace }.reversed())
                        + source + String(normalized[span.upperBound...].prefix { !$0.isWhitespace })
                    guard !surrounding.contains(where: { ":/\\@=_`\"«»“”".contains($0) }) else { continue }
                } else if !Self.joinable(source) { continue }
                if isBoundary {
                    if count == 2, !source.contains(where: \.isNewline),
                       let splitJoin = cyrillicSplitFunctionWordMatch(words[index].text, words[index + 1].text) {
                        cyrillicSites.append(range)
                        found = (range, splitJoin, count); break
                    }
                    continue
                }
                if count == 2, !source.contains(where: \.isNewline),
                   let suggestion = cyrillicJoinedSuggestion(words[index].text, words[index + 1].text, presentContainsProvider: resolvedPresentContains) {
                    cyrillicSites.append(range)
                    found = (range, suggestion, count); break
                }
                if count == 2, !source.contains(where: \.isNewline), !multiComponentBrandsByComp1First.isEmpty,
                   let multiComp = multiComponentPrepositionMatch(
                    span: words[index..<(index + 2)],
                    index: index,
                    words: words,
                    text: normalized,
                    ns: ns,
                    soundKey: cachedSoundKey,
                    allowFusedCommonNearMiss: true
                   ) {
                    cyrillicSites.append(range)
                    found = (range, multiComp, count); break
                }
                if count == 1 && wordIsOrdinary[index] && !words[index].text.contains("'") && !words[index].text.contains("’") {
                    continue
                }
                if let suggestion = suggestion(source, presentContainsProvider: resolvedPresentContains, localSoundKeys: &localSoundKeys) { found = (range, suggestion, count); break }
            }
            if let found { replacements.append((found.0, found.1)); index += found.2 }
            else { index += 1 }
        }
        let output = NSMutableString(string: normalized)
        for (range, replacement) in replacements.reversed() { output.replaceCharacters(in: range, with: replacement) }
        return (output as String, cyrillicSites)
    }

    private func hasAnyPresentTerm(in span: String, presentContainsProvider: (() -> [RecognitionVocabulary.ContainsTerm])?) -> Bool {
        if let presentContainsProvider {
            return presentContainsProvider().contains { $0.matches(in: span) }
        }
        return termVerificationInfo.contains { $0.containsTerm.matches(in: span) }
    }

    private func cyrillicSuggestion(_ source: String, presentContainsProvider: (() -> [RecognitionVocabulary.ContainsTerm])? = nil) -> String? {
        guard source.count >= 3 || (hasNumericTerms && source.first?.isNumber == true) else { return nil }
        func rawCyrillicCandidate() -> String? {
            if hasNumericTerms, source.first?.isNumber == true {
                let endings = [""] + AbbreviationFamilies.endings
                var numericMatches: [String] = []
                for term in numericTerms {
                    for ending in endings {
                        let form = AbbreviationFamilies.Form(base: term, ending: ending)
                        if AbbreviationFamilies.isNumericAcronymNearMiss(source, of: form) {
                            numericMatches.append(form.text)
                            break
                        }
                    }
                }
                if Set(numericMatches).count == 1, let match = numericMatches.first {
                    return match
                }
            }
            if let numeric = numericSuggestion(source) { return numeric }
            if (3...8).contains(source.count), source.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) {
                // An exact transliterated spelling is already plausible. Never
                // trade it for a neighboring dictionary acronym.
                guard !cyrillicInitialisms.contains(where: { $0.latin == source }) else { return nil }
                let matches = Set(cyrillicInitialisms.filter {
                    (source.count >= 4 && $0.latin.count == source.count && Self.distance(source, $0.latin) == 1)
                        || Self.omitsRepeatedLetter(source, from: $0.latin)
                }.map(\.term))
                return matches.count == 1 ? matches.first : nil
            }
            guard Self.isRussianWord(source) else { return nil }
            let lower = source.lowercased()
            let folded = lower.replacingOccurrences(of: "ё", with: "е")
            if lower.hasPrefix("с") {
                let form = String(lower.dropFirst())
                // Only repair a fused preposition before an inflected known name.
                // A correctly spelled competing name always defeats a fuzzy match.
                if form.count >= 5, !nameInstrumentals.contains(where: { $0.lowercased() == form }) {
                    let matches = Set(nameInstrumentals.filter {
                        $0.lowercased().first == form.first && Self.distance(form, $0.lowercased()) == 1
                    })
                    if matches.count == 1, let match = matches.first {
                        return "с " + match
                    }
                }
            }
            if !cyrillicInflectionBySoundKey.isEmpty || !cyrillicInflectionByLenFirst.isEmpty,
               source.count >= 4, source != source.uppercased(),
               !explicitTerms.contains(lower), !explicitTerms.contains(folded),
               !explicitInflectedTerms.contains(folded),
               !TranscriptTerms.isCommonRussianWord(folded),
               !TranscriptTerms.isKnownEntityForm(folded),
               !TranscriptTerms.hasRussianSurnameEnding(folded),
               !AbbreviationFamilies.isRussianFunctionWord(folded) {
                let vowelSet = Set("еиэао")
                var candidates: [(term: String, replacement: String, distance: Int)] = []
                var compatibilityByTerm: [String: Bool] = [:]
                func isCompatibleTerm(_ term: String) -> Bool {
                    if let cached = compatibilityByTerm[term] { return cached }
                    let ok = !TechnologyVocabulary.matchesIndependentCatalogForm(folded, excluding: term)
                        && TermComponents.spanConfirmsAddedComponents(sourceSpan: source, term: term)
                    compatibilityByTerm[term] = ok
                    return ok
                }
                let soundKey = Self.cyrillicSoundFoldedKey(folded)
                for cand in cyrillicInflectionBySoundKey[soundKey] ?? [] where cand.infFolded.count == folded.count {
                    let allowExtendedCustom = cand.term.count >= 5 && source.count >= 5
                    let diffs = zip(cand.infFolded, folded).filter { $0.0 != $0.1 }
                    guard diffs.count == 1, let diff = diffs.first else { continue }
                    let matchesChar = (vowelSet.contains(diff.0) && vowelSet.contains(diff.1))
                        || (allowExtendedCustom && Self.isVoicingPair(diff.0, diff.1))
                    guard matchesChar, isCompatibleTerm(cand.term) else { continue }
                    candidates.append((cand.term, Self.matchingSentenceCase(cand.inflection, for: source), 1))
                }
                if source.count >= 5, let firstChar = Self.cyrillicVoicedFirst(folded) {
                    for len in [folded.count - 1, folded.count + 1] where len >= 5 {
                        for cand in cyrillicInflectionByLenFirst[CyrillicLengthFirstKey(length: len, first: firstChar)] ?? []
                        where cand.term.count >= 5 {
                            guard let infFirst = cand.infFolded.first, let srcFirst = folded.first,
                                  infFirst == srcFirst || Self.isVoicingPair(infFirst, srcFirst),
                                  Self.sharedConsonantCount(cand.infFolded, folded) >= 3,
                                  Self.distance(cand.infFolded, folded) == 1,
                                  isCompatibleTerm(cand.term) else { continue }
                            candidates.append((cand.term, Self.matchingSentenceCase(cand.inflection, for: source), 1))
                        }
                    }
                }
                if let best = candidates.map(\.distance).min() {
                    let winners = candidates.filter { $0.distance == best }
                    if Set(winners.map(\.term)).count == 1, Set(winners.map(\.replacement)).count == 1 {
                        return winners.first?.replacement
                    }
                }
            }
            return nil
        }
        guard let candidate = rawCyrillicCandidate(),
              !hasAnyPresentTerm(in: source, presentContainsProvider: presentContainsProvider) else { return nil }
        return candidate
    }

    private func cyrillicJoinedSuggestion(_ firstWord: String, _ secondWord: String, presentContainsProvider: (() -> [RecognitionVocabulary.ContainsTerm])? = nil) -> String? {
        if let splitJoin = cyrillicSplitFunctionWordMatch(firstWord, secondWord) {
            return splitJoin
        }
        guard !cyrillicInflectionByLenFirst.isEmpty,
              Self.isRussianWord(firstWord), Self.isRussianWord(secondWord),
              !(firstWord.count >= 2 && firstWord == firstWord.uppercased()),
              !(secondWord.count >= 2 && secondWord == secondWord.uppercased()) else { return nil }
        let firstFolded = firstWord.lowercased().replacingOccurrences(of: "ё", with: "е")
        let secondFolded = secondWord.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !Self.standaloneWords.contains(firstFolded),
              !Self.standaloneWords.contains(secondFolded),
              !AbbreviationFamilies.isRussianFunctionWord(firstFolded),
              !AbbreviationFamilies.isRussianFunctionWord(secondFolded) else { return nil }
        let spaced = firstWord + " " + secondWord
        let joined = firstWord + secondWord
        let joinedFolded = firstFolded + secondFolded
        guard joinedFolded.count >= 6,
              !explicitTerms.contains(joined.lowercased()), !explicitTerms.contains(joinedFolded),
              !explicitInflectedTerms.contains(joinedFolded),
              !TranscriptTerms.isCommonRussianWord(joinedFolded),
              !TranscriptTerms.isKnownEntityForm(joinedFolded),
              !TranscriptTerms.hasRussianSurnameEnding(joinedFolded),
              let firstChar = Self.cyrillicVoicedFirst(joinedFolded),
              let srcFirst = joinedFolded.first else { return nil }

        var candidates: [(term: String, replacement: String, distance: Int)] = []
        var compatibilityByTerm: [String: Bool] = [:]
        func isCompatibleTerm(_ term: String) -> Bool {
            if let cached = compatibilityByTerm[term] { return cached }
            let ok = !TechnologyVocabulary.matchesIndependentCatalogForm(joinedFolded, excluding: term)
                && TermComponents.spanConfirmsAddedComponents(sourceSpan: spaced, term: term)
            compatibilityByTerm[term] = ok
            return ok
        }
        for len in (joinedFolded.count - 1)...(joinedFolded.count + 1) where len >= 5 {
            for cand in cyrillicInflectionByLenFirst[CyrillicLengthFirstKey(length: len, first: firstChar)] ?? []
            where cand.term.count >= 5 {
                let dist = Self.distance(cand.infFolded, joinedFolded)
                guard dist <= 1 else { continue }
                if dist == 1 {
                    guard let infFirst = cand.infFolded.first,
                          infFirst == srcFirst || Self.isVoicingPair(infFirst, srcFirst),
                          Self.sharedConsonantCount(cand.infFolded, joinedFolded) >= 3 else { continue }
                }
                guard isCompatibleTerm(cand.term) else { continue }
                candidates.append((cand.term, Self.matchingSentenceCase(cand.inflection, for: firstWord), dist))
            }
        }
        guard let best = candidates.map(\.distance).min() else { return nil }
        let winners = candidates.filter { $0.distance == best }
        guard Set(winners.map(\.term)).count == 1, Set(winners.map(\.replacement)).count == 1,
              !hasAnyPresentTerm(in: spaced, presentContainsProvider: presentContainsProvider) else { return nil }
        return winners.first?.replacement
    }

    private static func isCyrillicConsonant(_ character: Character) -> Bool {
        let lower = character.lowercased().first ?? character
        return !russianVowels.contains(lower) && lower != "ь" && lower != "ъ"
    }

    private static func sharedConsonantCount(_ lhs: String, _ rhs: String) -> Int {
        Set(lhs.filter(isCyrillicConsonant)).intersection(rhs.filter(isCyrillicConsonant)).count
    }

    private static func isVoicingPair(_ lhs: Character, _ rhs: Character) -> Bool {
        switch (lhs, rhs) {
        case ("б", "п"), ("п", "б"),
             ("в", "ф"), ("ф", "в"),
             ("г", "к"), ("к", "г"),
             ("д", "т"), ("т", "д"),
             ("ж", "ш"), ("ш", "ж"),
             ("з", "с"), ("с", "з"):
            return true
        default:
            return false
        }
    }

    private static func matchingSentenceCase(_ suggestion: String, for source: String) -> String {
        guard suggestion.first?.isLowercase == true, source.first?.isUppercase == true else { return suggestion }
        return suggestion.prefix(1).uppercased() + suggestion.dropFirst()
    }

    /// A hint requires a whole fused numeral, acronym and recognized ending.
    /// Permit a miss in either the numeral or the acronym, never both.
    private func numericSuggestion(_ source: String) -> String? {
        guard hasNumericTerms, source.count >= 4 else { return nil }
        let lowerRaw = source.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "ё", with: "е")
        let isLatinToken = source.unicodeScalars.allSatisfy {
            (65...90).contains($0.value) || (97...122).contains($0.value) || $0.value == 39 || $0.value == 0x2019
                || (0x430...0x44f).contains($0.value) || $0.value == 0x451
        }
        guard Self.isRussianWord(lowerRaw) || isLatinToken else { return nil }
        let parts = lowerRaw.split(separator: "'", maxSplits: 1, omittingEmptySubsequences: false)
        let basePart = String(parts[0])
        let explicitEnding = parts.count == 2 ? String(parts[1]) : nil
        if let explicitEnding, !AbbreviationFamilies.caseEndings.contains(explicitEnding) { return nil }
        let isBaseLatin = !basePart.isEmpty && basePart.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
        let lower: String
        if isBaseLatin {
            lower = Self.transliterate(basePart) + (explicitEnding ?? "")
        } else {
            lower = basePart + (explicitEnding ?? "")
        }
        guard Self.isRussianWord(lower), let firstChar = lower.first else { return nil }
        var candidates: [(term: String, ending: String, distance: Int)] = []
        for info in numericAcronymAliases where lower.count >= info.minStemLength && info.validFirstChars.contains(firstChar) {
            let term = info.term
            let digits = info.digits
            let candidateEndings = explicitEnding.map { [$0] } ?? ([""] + AbbreviationFamilies.caseEndings)
            for acronym in info.acronymAliases {
                for ending in candidateEndings {
                    if explicitEnding == nil && !ending.isEmpty && !lower.hasSuffix(ending) { continue }
                    let stem = explicitEnding != nil ? String(lower.dropLast(ending.count))
                        : (ending.isEmpty ? lower : String(lower.dropLast(ending.count)))
                    guard stem.count >= acronym.count + 2 else { continue }
                    let prefix = String(stem.dropLast(acronym.count))
                    let actualAcronym = String(stem.suffix(acronym.count))
                    let acronymDistance = Self.distance(actualAcronym, acronym)
                    if digits == "2", acronym.count >= 3, acronymDistance == 0,
                       (prefix == "ва" || prefix == "тва") {
                        candidates.append((term, ending, 1))
                        continue
                    }
                    guard !ending.isEmpty, !isBaseLatin else { continue }
                    for numeral in info.foldedForms {
                        guard prefix.first == numeral.first else { continue }
                        let numeralDistance = Self.distance(prefix, numeral)
                        guard (acronymDistance == 0 && numeralDistance <= 2)
                            || (numeralDistance == 0 && acronymDistance <= 1) else { continue }
                        let distance = numeralDistance + acronymDistance
                        if distance > 0 { candidates.append((term, ending, distance)) }
                    }
                }
            }
        }
        guard let best = candidates.map(\.distance).min() else { return nil }
        let winners = candidates.filter { $0.distance == best }
        let replacements = Set(winners.map { $0.ending.isEmpty ? $0.term : $0.term + "'" + $0.ending })
        return replacements.count == 1 ? replacements.first : nil
    }

    private static func isRussianWord(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451
        }
    }

    private static func omitsRepeatedLetter(_ source: String, from target: String) -> Bool {
        let letters = Array(target)
        guard letters.count == source.count + 1 else { return false }
        for index in 1..<letters.count {
            guard letters[index] == letters[index - 1] else { continue }
            let candidate = String(letters[..<index]) + String(letters[(index + 1)...])
            if candidate == source { return true }
        }
        return false
    }

    private func suggestion(_ source: String, presentContainsProvider: (() -> [RecognitionVocabulary.ContainsTerm])? = nil) -> String? {
        var dummy: [String: String] = [:]
        return suggestion(source, presentContainsProvider: presentContainsProvider, localSoundKeys: &dummy)
    }

    private func suggestion(_ source: String, presentContainsProvider: (() -> [RecognitionVocabulary.ContainsTerm])? = nil, localSoundKeys: inout [String: String]) -> String? {
        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        if Self.isRussianWord(source) {
            if explicitInflectedTerms.contains(foldedSource)
                || TranscriptTerms.isCommonRussianWord(foldedSource)
                || TranscriptTerms.isProtectedRoleNoun(foldedSource)
                || AbbreviationFamilies.isRussianFunctionWord(foldedSource)
                || AbbreviationFamilies.isRussianNumeralHomograph(foldedSource)
                || TranscriptTerms.isKnownEntityForm(source)
                || TranscriptTerms.isKnownEntityForm(foldedSource)
                || TranscriptTerms.hasRussianSurnameEnding(foldedSource) {
                return nil
            }
        }
        var forms = [(source, "")]
        if source.lowercased().hasPrefix("с") { forms.append((String(source.dropFirst()), "с ")) }
        let completeForms = forms
        for (form, prefix) in completeForms {
            let formLower = form.lowercased()
            if let last = formLower.last, Self.caseEndingLastChars.contains(last) {
                for ending in AbbreviationFamilies.caseEndings where formLower.hasSuffix(ending) {
                    let stem = String(form.dropLast(ending.count))
                    if (stem.split(whereSeparator: \.isWhitespace).last?.count ?? 0) >= 3 { forms.append((stem, prefix)) }
                }
            }
        }
        let formKeys: [(prefix: String, key: String, scalars: [UInt32], mask: UInt64)] = forms.compactMap { form, prefix in
            let k: String
            if !form.utf8.contains(0xE2), let cached = localSoundKeys[form] {
                k = cached
            } else {
                let computed = cachedSoundKey(form)
                if !form.utf8.contains(0xE2) { localSoundKeys[form] = computed }
                k = computed
            }
            guard k.count >= 5 else { return nil }
            let sc = Self.scalarArray(k)
            return (prefix, k, sc, Self.letterMask(sc))
        }
        guard !formKeys.isEmpty else { return nil }
        let latin = source.filter(\.isLetter).unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
        let sourceWords = source.split(whereSeparator: { $0.isWhitespace || "-‐‑".contains($0) }).map(String.init)
        if sourceWords.count == 1, explicitInflectedTerms.contains(foldedSource) { return nil }
        let isNonDictCyrillic = !sourceWords.isEmpty && sourceWords.allSatisfy { word in
            guard Self.isRussianWord(word) else { return false }
            let folded = word.lowercased().replacingOccurrences(of: "ё", with: "е")
            return !TranscriptTerms.isCommonRussianWord(folded)
                && !TranscriptTerms.isKnownEntityForm(folded)
                && !TranscriptTerms.hasRussianSurnameEnding(folded)
                && !AbbreviationFamilies.isRussianFunctionWord(folded)
        }
        var candidates: [(term: String, replacement: String, distance: Int)] = []
        let maxSearchLimit = (latin || isNonDictCyrillic) ? 2 : 1
        let hasAmpersand = source.contains("&")
        var compatibilityByEntry: [Int: Bool]?
        for (prefix, key, keyScalars, keyMask) in formKeys {
            guard let first = key.first else { continue }
            let keyLen = keyScalars.count
            let minTargetLen = max(5, keyLen - maxSearchLimit)
            let maxTargetLen = keyLen + maxSearchLimit
            for targetLen in minTargetLen...maxTargetLen {
                guard let bucket = nonInitialismTargetsByLenFirst[SoundLenFirstKey(first: first, length: targetLen)] else { continue }
                for item in bucket {
                    let entryIndex = item.entryIndex
                    let entry = entries[entryIndex]
                    if hasAmpersand, entry.term.split(whereSeparator: \.isWhitespace).count < 2 { continue }
                    if sourceWords.count == 1,
                       (entry.protectsEntrenchedRussianNouns && TranscriptTerms.isEntrenchedRussianNoun(foldedSource))
                        || isExplicitFormOfAnotherTerm(foldedSource, excluding: entry.term)
                        || TechnologyVocabulary.matchesIndependentCatalogForm(foldedSource, excluding: entry.term) {
                        continue
                    }
                    if entry.term.lowercased() == "fuelup",
                       foldedSource.hasPrefix("фол") || foldedSource.hasPrefix("follow") {
                        continue
                    }
                    let target = item.keyInfo
                    let limit = (latin || isNonDictCyrillic) && min(keyLen, target.scalars.count) >= 6 ? 2 : 1
                    guard abs(keyLen - target.scalars.count) <= limit,
                          (keyMask & ~target.mask).nonzeroBitCount <= limit,
                          (target.mask & ~keyMask).nonzeroBitCount <= limit else { continue }
                    let distance = Self.boundedDistance(keyScalars, target.scalars, maxDist: limit)
                    guard distance <= limit else { continue }
                    let confirmed: Bool
                    if let cached = compatibilityByEntry?[entryIndex] {
                        confirmed = cached
                    } else {
                        confirmed = TermComponents.spanConfirmsAddedComponents(
                            sourceSpan: source,
                            term: entry.term,
                            spokenAliases: Array(entry.pronunciations)
                        )
                        if compatibilityByEntry == nil { compatibilityByEntry = [:] }
                        compatibilityByEntry?[entryIndex] = confirmed
                    }
                    guard confirmed else { continue }
                    candidates.append((entry.term, prefix + entry.term, distance))
                }
            }
        }
        guard let best = candidates.map(\.distance).min(), best > 0 || source.contains("&") else { return nil }
        let winners = candidates.filter { $0.distance == best }
        guard Set(winners.map(\.term)).count == 1,
              !hasAnyPresentTerm(in: source, presentContainsProvider: presentContainsProvider) else { return nil }
        return winners.first?.replacement
    }

    /// Generate safe Cyrillic spoken hotwords from the user's own dictionary for
    /// GigaAM-v3 first-pass beam-search biasing. Excludes short tokens and common
    /// Russian words to avoid false positives on near-misses (панель, пенал, клиенты).
    func gigaHotwords(limit: Int = 48) -> [String] {
        guard !terms.isEmpty, limit > 0 else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        func appendPhrase(_ raw: String) {
            let cleaned = raw.lowercased()
                .replacingOccurrences(of: "ё", with: "е")
                .components(separatedBy: CharacterSet(charactersIn: " .-_/'’\"«»"))
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let lettersOnly = cleaned.filter(\.isLetter)
            guard lettersOnly.count >= 5,
                  cleaned.allSatisfy({ ($0 == " ") || ((0x430...0x44f).contains($0.unicodeScalars.first?.value ?? 0)) }),
                  !TranscriptTerms.isCommonRussianWord(cleaned),
                  !AbbreviationFamilies.isRussianFunctionWord(cleaned),
                  seen.insert(cleaned).inserted else { return }
            result.append(cleaned)
        }
        for term in terms {
            if result.count >= limit { break }
            if TechnologyVocabulary.requiresCompanyContext(term) || TechnologyVocabulary.requiresNearbyContext(term) {
                continue
            }
            if let numeric = RecognitionVocabulary.numericForms(for: term)?.first {
                let tail = String(term.drop(while: \.isNumber)).lowercased()
                appendPhrase(numeric + " " + Self.transliterate(tail))
                continue
            }
            if Self.isInitialism(term) {
                if term.count >= 3 {
                    let spelled = term.lowercased().compactMap { Self.letterNames[$0] }.joined(separator: " ")
                    appendPhrase(spelled)
                }
                continue
            }
            if term.unicodeScalars.contains(where: { (65...90).contains($0.value) || (97...122).contains($0.value) }) {
                let primary = Self.sound(term, phones: phones)
                appendPhrase(primary)
                if result.count < limit {
                    let translit = Self.parts(term).map { Self.transliterate($0.lowercased()) }.joined(separator: " ")
                    appendPhrase(translit)
                }
            } else {
                appendPhrase(term)
            }
        }
        return Array(result.prefix(limit))
    }

    private static let caseEndingLastChars: Set<Character> = Set("авеиймоухыяю")

    private func candidateEntries(for source: String, soundKey: (String) -> String, allowLeadingConsonant: Bool = false) -> [Int] {
        var variants = [source]
        let loweredSource = source.lowercased()
        if !source.contains(where: \.isWhitespace), loweredSource.hasPrefix("с"), source.count > 6 {
            variants.append(String(source.dropFirst()))
        }
        if hasIYEntry, !source.contains(where: \.isWhitespace), source.count > 6, ["ци", "цы"].contains(String(loweredSource.prefix(2))) {
            variants.append("ай" + source.dropFirst(2))
        }
        if hasInitialismEntry {
            let expanded = Self.expandSpokenCyrillicInitialisms(
                in: source, excluding: explicitTerms, allowLeadingUppercaseConsonant: allowLeadingConsonant
            )
            if expanded != source {
                variants.append(expanded)
            }
        }
        var seen: Set<Int>?
        var result: [Int] = []
        func appendIndex(_ idx: Int) {
            if result.isEmpty {
                result.append(idx)
            } else if result.count == 1 {
                guard result[0] != idx else { return }
                result.append(idx)
            } else {
                if seen == nil {
                    var s = Set(result)
                    if s.insert(idx).inserted { result.append(idx) }
                    seen = s
                } else if seen!.insert(idx).inserted {
                    result.append(idx)
                }
            }
        }
        func consider(_ stem: String, hasSuffix: Bool, vowelEnding: Bool = false) {
            guard stem == stem.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            if hasInitialismEntry && !vowelEnding {
                let separators = hasSuffix ? "'’" + AbbreviationFamilies.hyphens : "'’"
                let literal = stem.trimmingCharacters(in: CharacterSet(charactersIn: separators)).lowercased()
                if let list = initialismByLiteral[literal] {
                    for idx in list { appendIndex(idx) }
                }
            }
            let key = soundKey(stem)
            if !vowelEnding, let list = entriesByKey[key] {
                for idx in list { appendIndex(idx) }
            }
            if vowelEnding && hasVowelStemEntry, let list = entriesByVowelStemKey[key] {
                for idx in list { appendIndex(idx) }
            }
        }
        for variant in variants {
            let lower = variant.lowercased()
            consider(variant, hasSuffix: false)
            if let last = lower.last, Self.caseEndingLastChars.contains(last) {
                for ending in AbbreviationFamilies.caseEndings where lower.hasSuffix(ending) {
                    consider(String(variant.dropLast(ending.count)), hasSuffix: true)
                }
            }
            if hasVowelStemEntry, let last = lower.last, Self.caseEndingLastChars.contains(last) {
                for ending in Self.vowelDeclensionEndings where lower.hasSuffix(ending) {
                    consider(String(variant.dropLast(ending.count)), hasSuffix: true, vowelEnding: true)
                }
            }
            if hasDerivedEndingEntry {
                for ending in AbbreviationFamilies.matchingDerivedEndings(in: lower) {
                    consider(String(variant.dropLast(ending.count)), hasSuffix: true)
                }
            }
            if Self.hasUppercaseWordPart(variant) {
                for wordKey in Self.wordSoundKeys(for: variant, phones: phones) {
                    if let list = entriesByKey[wordKey] {
                        for idx in list where !entries[idx].initialism {
                            appendIndex(idx)
                        }
                    }
                }
            }
        }
        return result
    }

    private func matched(_ source: String, entry: Entry, soundKey: (String) -> String, allowLeadingConsonant: Bool = false) -> (prefix: String, suffix: String)? {
        guard !source.isEmpty, !source.allSatisfy(\.isNumber) else { return nil }
        var variants = [(source, "")]
        // A preposition sometimes sticks to a following foreign name. Only
        // split с when a complete dictionary pronunciation follows it.
        if !source.contains(where: \.isWhitespace), source.lowercased().hasPrefix("с"), source.count > 6 {
            variants.append((String(source.dropFirst()), "с "))
        }
        // A fused с + English I/Y can be written as ци/цы by ASR. The complete
        // remaining name must still match; ordinary цикл/циклон do not qualify.
        if !source.contains(where: \.isWhitespace),
           ["I", "Y"].contains(Self.parts(entry.term).first?.uppercased() ?? ""),
           source.count > 6, ["ци", "цы"].contains(String(source.lowercased().prefix(2))) {
            variants.append(("ай" + source.dropFirst(2), "с "))
        }
        if entry.initialism, entry.term.count >= 3 {
            let expanded = Self.expandSpokenCyrillicInitialisms(
                in: source, excluding: explicitTerms, allowLeadingUppercaseConsonant: allowLeadingConsonant
            )
            if expanded != source {
                variants.append((expanded, ""))
            }
        }
        for (variant, prefix) in variants {
            // The spelling pass already handled exact numeric initials.
            // Collapsed vowel sounds can make 2GS and 2GIS sound identical.
            if entry.initialism, entry.term.first?.isNumber == true, variant.first?.isNumber == true,
               variant.prefix(while: { !$0.isWhitespace }).contains(where: \.isLetter) { continue }
            let lower = variant.lowercased()
            let preservesEnding = entry.preservesDerivedEndings
            var stems: [(text: String, phoneticSuffix: String, literalSuffix: String, vowelStem: Bool)] = [(variant, "", "", false)]
            for ending in AbbreviationFamilies.caseEndings where lower.hasSuffix(ending) {
                let dropped = String(variant.dropLast(ending.count))
                guard (dropped.split(whereSeparator: \.isWhitespace).last?.count ?? 0) >= 2 else { continue }
                stems.append((dropped, preservesEnding ? "'" + ending : "", "'" + ending, false))
            }
            if !entry.initialism, !entry.vowelStemKeys.isEmpty {
                for ending in Self.vowelDeclensionEndings where lower.hasSuffix(ending) {
                    stems.append((String(variant.dropLast(ending.count)), "", "'" + ending, true))
                }
            }
            if preservesEnding {
                for ending in AbbreviationFamilies.matchingDerivedEndings(in: lower) {
                    stems.append((String(variant.dropLast(ending.count)), "'" + ending, "'" + ending, false))
                }
            }
            for (stem, phoneticSuffix, literalSuffix, vowelStem) in stems {
                guard stem == stem.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                // A separately supplied Russian name takes precedence over an
                // acronym pronunciation, including its recognized case ending.
                let separators = literalSuffix.isEmpty ? "'’" : "'’" + AbbreviationFamilies.hyphens
                let literal = stem.trimmingCharacters(in: CharacterSet(charactersIn: separators)).lowercased()
                if literal != entry.term.lowercased(), explicitTerms.contains(literal) { return nil }
                if !entry.initialism {
                    let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                    let foldedLiteral = literal.replacingOccurrences(of: "ё", with: "е")
                    if !source.contains(where: \.isWhitespace) {
                        if Self.isRussianWord(source) && (
                            TranscriptTerms.isProtectedRoleNoun(foldedSource)
                                || TranscriptTerms.isProtectedRoleNoun(foldedLiteral)
                                || (entry.protectsEntrenchedRussianNouns && (
                                    TranscriptTerms.isEntrenchedRussianNoun(foldedSource)
                                        || TranscriptTerms.isEntrenchedRussianNoun(foldedLiteral)
                                ))
                        ) {
                            return nil
                        }
                        if isExplicitFormOfAnotherTerm(foldedSource, excluding: entry.term)
                            || isExplicitFormOfAnotherTerm(foldedLiteral, excluding: entry.term) {
                            return nil
                        }
                        if TechnologyVocabulary.matchesIndependentCatalogForm(foldedSource, excluding: entry.term) {
                            return nil
                        }
                    }
                    if entry.term.lowercased() == "fuelup" {
                        let foldedStem = stem.lowercased().replacingOccurrences(of: "ё", with: "е")
                        if foldedStem.hasPrefix("фол") || foldedStem.hasPrefix("follow") {
                            continue
                        }
                    }
                    guard TermComponents.spanConfirmsAddedComponents(
                        sourceSpan: source,
                        term: entry.term,
                        spokenAliases: Array(entry.pronunciations)
                    ) else { return nil }
                }
                // Exact letters retain repetitions that a phonetic key collapses
                // (LLM is not LM or LMM). Preserve an ending attached to that
                // explicit spelling without interpreting a Latin M as Russian ем.
                if entry.initialism, !vowelStem, literal == entry.term.lowercased() || literal == entry.cyrillicSpelling {
                    return (prefix, literalSuffix)
                }
                let key = soundKey(stem)
                if vowelStem {
                    guard entry.vowelStemKeys.contains(key), !literalSuffix.isEmpty else { continue }
                    let foldedLower = lower.replacingOccurrences(of: "ё", with: "е")
                    if TranscriptTerms.isCommonRussianWord(foldedLower) || TranscriptTerms.isKnownEntityForm(foldedLower) { continue }
                } else {
                    let directKeyMatch = entry.keys.contains(key)
                    let uppercaseWordMatch = !directKeyMatch && !entry.initialism && Self.hasUppercaseWordPart(stem)
                        && Self.wordSoundKeys(for: stem, phones: phones).contains(where: entry.keys.contains)
                    guard directKeyMatch || uppercaseWordMatch else { continue }
                    // A Russian case ending can distinguish an ordinary noun
                    // from a glossary homophone. Keep the audible inflection.
                    if !entry.initialism, !literalSuffix.isEmpty, prefix.isEmpty,
                       TranscriptTerms.isCommonRussianWord(lower), TranscriptTerms.isCommonRussianWord(literal) { continue }
                    // In a short name or two-letter code, folding vowels can
                    // erase the only distinction between an acronym and a word.
                    // Additionally, a 2-letter Latin initialism (e.g. CX) must not
                    // absorb an unrelated single-word token (e.g. сикс/секс/шесть/six/sex/6).
                    let isSingleTokenForTwoLetterLatin = entry.initialism && entry.term.count == 2
                        && entry.term.unicodeScalars.allSatisfy({ $0.value < 0x80 })
                        && !source.contains(where: \.isWhitespace)
                        && !source.contains("-")
                    if directKeyMatch,
                       isSingleTokenForTwoLetterLatin || (key.count <= 3 && (!entry.initialism || entry.term.count <= 2 || entry.term.contains(where: \.isNumber))),
                       !entry.pronunciations.contains(Self.sound(stem, phones: phones)) { continue }
                }
                if literal != entry.term.lowercased(), BackchannelLanguage.russianSpelling(ofFiller: source) != nil { continue }
                return (prefix, phoneticSuffix)
            }
        }
        return nil
    }

    static let letterNames: [Character: String] = [
        "a":"эй", "b":"би", "c":"си", "d":"ди", "e":"и", "f":"эф", "g":"джи", "h":"эйч", "i":"ай",
        "j":"джей", "k":"кей", "l":"эл", "m":"эм", "n":"эн", "o":"оу", "p":"пи", "q":"кью", "r":"ар",
        "s":"эс", "t":"ти", "u":"ю", "v":"ви", "w":"даблъю", "x":"экс", "y":"вай", "z":"зед",
        "0":"зироу", "1":"уан", "2":"ту", "3":"три", "4":"фор", "5":"файв", "6":"сикс", "7":"севен", "8":"эйт", "9":"найн"
    ]
    private static let russianDigitNames: [Character: String] = [
        "0":"ноль", "1":"один", "2":"два", "3":"три", "4":"четыре",
        "5":"пять", "6":"шесть", "7":"семь", "8":"восемь", "9":"девять"
    ]
    private static let arpabet = [
        "AA":"а", "AE":"э", "AH":"а", "AO":"о", "AW":"ау", "AY":"ай", "EH":"э", "ER":"ер", "EY":"эй",
        "IH":"и", "IY":"и", "OW":"оу", "OY":"ой", "UH":"у", "UW":"у", "B":"б", "CH":"ч", "D":"д",
        "DH":"з", "F":"ф", "G":"г", "HH":"х", "JH":"дж", "K":"к", "L":"л", "M":"м", "N":"н", "NG":"нг",
        "P":"п", "R":"р", "S":"с", "SH":"ш", "T":"т", "TH":"т", "V":"в", "W":"в", "Y":"й", "Z":"з", "ZH":"ж"
    ]

    struct PronunciationIndex: Sendable {
        private let data: Data
        private let lineOffsets: [UInt32]

        init?(_ data: Data) {
            guard data.count <= Int(UInt32.max) else { return nil }
            self.data = data
            lineOffsets = data.withUnsafeBytes { rawBytes in
                let bytes = rawBytes.bindMemory(to: UInt8.self)
                var offsets: [UInt32] = []
                var start = 0
                while start < bytes.count {
                    let first = bytes[start]
                    if first != 35 && first != 59 && Self.wordByte(in: bytes, at: start) != 0 {
                        offsets.append(UInt32(start))
                    }
                    while start < bytes.count && bytes[start] != 10 { start += 1 }
                    start += 1
                }
                // The bundled file has a few entries out of order. Keep variants
                // in their original order even after grouping them by base word.
                offsets.sort { lhs, rhs in
                    let order = Self.compareWord(in: bytes, at: Int(lhs), to: bytes, at: Int(rhs))
                    return order == 0 ? lhs < rhs : order < 0
                }
                return offsets
            }
        }

        func pronunciations(for word: String) -> [String]? {
            let key = Array(word.utf8)
            guard !key.isEmpty, key.allSatisfy({ $0 >= 33 && $0 <= 126 && $0 != 40 }) else { return nil }
            return data.withUnsafeBytes { rawBytes in
                let bytes = rawBytes.bindMemory(to: UInt8.self)
                return key.withUnsafeBufferPointer { keyBytes in
                    var lower = 0
                    var upper = lineOffsets.count
                    while lower < upper {
                        let middle = lower + (upper - lower) / 2
                        let start = Int(lineOffsets[middle])
                        if Self.compareWord(in: bytes, at: start, to: keyBytes, at: 0) < 0 {
                            lower = middle + 1
                        } else {
                            upper = middle
                        }
                    }
                    var variants: [String] = []
                    for offset in lineOffsets[lower...] {
                        let start = Int(offset)
                        guard Self.compareWord(in: bytes, at: start, to: keyBytes, at: 0) == 0 else { break }
                        var end = start
                        while end < bytes.count && bytes[end] != 10 { end += 1 }
                        let line = String(decoding: bytes[start..<end], as: UTF8.self)
                        let spoken = SpokenVocabulary.pronunciation(from: line.split(whereSeparator: \.isWhitespace).dropFirst())
                        if !spoken.isEmpty { variants.append(spoken) }
                    }
                    return variants.isEmpty ? nil : variants
                }
            }
        }

        private static func compareWord(in lhs: UnsafeBufferPointer<UInt8>, at lhsStart: Int,
                                        to rhs: UnsafeBufferPointer<UInt8>, at rhsStart: Int) -> Int {
            var offset = 0
            while true {
                let left = wordByte(in: lhs, at: lhsStart + offset)
                let right = wordByte(in: rhs, at: rhsStart + offset)
                if left != right { return Int(left) - Int(right) }
                if left == 0 { return 0 }
                offset += 1
            }
        }

        private static func wordByte(in bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> UInt8 {
            guard index < bytes.count else { return 0 }
            let byte = bytes[index]
            // Spaces delimit ARPAbet fields and “(” introduces a variant number.
            return byte <= 32 || byte == 40 ? 0 : byte
        }
    }

    private static let bundledPhones: PronunciationIndex? = {
        #if SWIFT_PACKAGE
        let bundled = Bundle.module.url(forResource: "cmudict", withExtension: "dict")
        #else
        let bundled = Bundle.main.url(forResource: "cmudict", withExtension: "dict")
        #endif
        let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
        let candidates = [
            bundled,
            executableDirectory?.appendingPathComponent("Resources/cmudict.dict"),
            executableDirectory?.deletingLastPathComponent().appendingPathComponent("Resources/cmudict.dict")
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               let index = PronunciationIndex(data) { return index }
        }
        return nil
    }()

    private static func parsePhones(_ text: String, needed: Set<String>) -> [String: [String]] {
        var phones: [String: [String]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let word = fields.first, !word.hasPrefix("#"), !word.hasPrefix(";;;"),
                  let base = word.split(separator: "(").first.map(String.init),
                  needed.contains(base) else { continue }
            let spoken = pronunciation(from: fields.dropFirst())
            if !spoken.isEmpty { phones[base, default: []].append(spoken) }
        }
        return phones
    }

    private static func pronunciation(from fields: ArraySlice<Substring>) -> String {
        var spoken = ""
        for field in fields {
            if field.hasPrefix("#") { break }
            if let sound = arpabet[String(field.prefix(while: { !$0.isNumber }))] {
                spoken += sound
            }
        }
        return spoken
    }

    private func cachedSoundKey(_ stem: String) -> String {
        soundKeyCache.value(forKey: Data(stem.utf8)) {
            Self.key(Self.sound(stem, phones: phones))
        }
    }

    private static func isInitialism(_ text: String) -> Bool {
        (2...6).contains(text.count) && text == text.uppercased() && text != text.lowercased()
            && text.allSatisfy { letterNames[$0.lowercased().first!] != nil }
    }
    private static let partExpression = try! NSRegularExpression(
        pattern: #"[A-Z]+(?![a-z])|[A-Z]?[a-z]+|[0-9]|[\p{L}&&[^A-Za-z]]+"#)
    private static func parts(_ text: String) -> [String] {
        var isSimple = true
        var scalars: [UInt32] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        for s in text.unicodeScalars {
            let v = s.value
            if v < 0x80 || (v >= 0x410 && v <= 0x44F) || v == 0x401 || v == 0x451 {
                scalars.append(v)
            } else {
                isSimple = false
                break
            }
        }
        if isSimple {
            var result: [String] = []
            var i = 0
            let n = scalars.count
            while i < n {
                let v = scalars[i]
                if v >= 0x30 && v <= 0x39 {
                    var str = ""
                    if let sc = UnicodeScalar(v) { str.unicodeScalars.append(sc) }
                    result.append(str)
                    i += 1
                } else if v >= 0x41 && v <= 0x5A {
                    if i + 1 < n && scalars[i + 1] >= 0x61 && scalars[i + 1] <= 0x7A {
                        var j = i + 2
                        while j < n && scalars[j] >= 0x61 && scalars[j] <= 0x7A { j += 1 }
                        var str = ""
                        str.unicodeScalars.reserveCapacity(j - i)
                        for k in i..<j { if let sc = UnicodeScalar(scalars[k]) { str.unicodeScalars.append(sc) } }
                        result.append(str)
                        i = j
                    } else {
                        var j = i + 1
                        while j < n && scalars[j] >= 0x41 && scalars[j] <= 0x5A {
                            if j + 1 < n && scalars[j + 1] >= 0x61 && scalars[j + 1] <= 0x7A { break }
                            j += 1
                        }
                        var str = ""
                        str.unicodeScalars.reserveCapacity(j - i)
                        for k in i..<j { if let sc = UnicodeScalar(scalars[k]) { str.unicodeScalars.append(sc) } }
                        result.append(str)
                        i = j
                    }
                } else if v >= 0x61 && v <= 0x7A {
                    var j = i + 1
                    while j < n && scalars[j] >= 0x61 && scalars[j] <= 0x7A { j += 1 }
                    var str = ""
                    str.unicodeScalars.reserveCapacity(j - i)
                    for k in i..<j { if let sc = UnicodeScalar(scalars[k]) { str.unicodeScalars.append(sc) } }
                    result.append(str)
                    i = j
                } else if (v >= 0x410 && v <= 0x44F) || v == 0x401 || v == 0x451 {
                    var j = i + 1
                    while j < n && ((scalars[j] >= 0x410 && scalars[j] <= 0x44F) || scalars[j] == 0x401 || scalars[j] == 0x451) { j += 1 }
                    var str = ""
                    str.unicodeScalars.reserveCapacity(j - i)
                    for k in i..<j { if let sc = UnicodeScalar(scalars[k]) { str.unicodeScalars.append(sc) } }
                    result.append(str)
                    i = j
                } else {
                    i += 1
                }
            }
            return result
        }
        let ns = text as NSString
        return partExpression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
    private static func sound(_ text: String, phones: [String: [String]]) -> String {
        parts(text).map { part in
            let lower = part.lowercased()
            if part.count == 1, let sound = letterNames[lower.first!] { return sound }
            if isInitialism(part) { return lower.compactMap { letterNames[$0] }.joined() }
            if let spoken = phones[lower]?.first { return spoken }
            return transliterate(lower)
        }.joined()
    }

    /// Generate multiple Russian IT pronunciations for a glossary term using all
    /// CMUdict variants plus common Russian loanword transliteration doublets
    /// (router/роутер, cache/кеш, header/хедер, query/квери, merge/мердж, stage/стейдж, agile/аджайл).
    private static func soundVariants(_ text: String, pronunciations: (String) -> [String]?) -> [String] {
        let tokenParts = parts(text)
        guard !tokenParts.isEmpty else { return [] }
        var hasCyrillic = false
        var hasLatin = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x410...0x44F).contains(v) || v == 0x401 || v == 0x451 {
                hasCyrillic = true
            } else if (65...90).contains(v) || (97...122).contains(v) {
                hasLatin = true
            }
            if hasCyrillic && hasLatin { break }
        }
        let preferRussianDigits = hasCyrillic && !hasLatin
        let latinVowels = Set("AEIOUY")
        var combos = [""]
        for (partIndex, part) in tokenParts.enumerated() {
            let lower = part.lowercased()
            var options: [String] = []
            if part.count == 1, preferRussianDigits, let russianDigit = russianDigitNames[lower.first!] {
                options = [russianDigit]
            } else if part.count == 1, let letter = letterNames[lower.first!] {
                options = [letter]
                // Leading single-letter `E` in compounds (e.g. `E-COM`, `E-mail`)
                // is routinely pronounced both /i:/ («иком») and /je/ («еком»).
                if tokenParts.count >= 2 && partIndex == 0 && lower == "e" {
                    options.append(contentsOf: ["е", "э"])
                }
            } else if isInitialism(part) {
                options = [lower.compactMap { letterNames[$0] }.joined()]
                // Pronounceable all-caps segments inside non-numeric multi-part terms
                // (e.g. `COM` in `E-COM`, `OPS` in `ML-OPS`, `PAY` in `SBER-PAY`)
                // are spoken as words, not only spelled letter by letter.
                if tokenParts.count >= 2,
                   !tokenParts.contains(where: { $0.allSatisfy(\.isNumber) }),
                   part.count >= 3,
                   part.contains(where: latinVowels.contains) {
                    if let cmu = pronunciations(lower), !cmu.isEmpty {
                        options.append(contentsOf: cmu.prefix(2))
                    }
                    options.append(contentsOf: transliterateVariants(lower).prefix(3))
                }
            } else {
                if let cmu = pronunciations(lower), !cmu.isEmpty {
                    options.append(contentsOf: cmu.prefix(3))
                    if lower.count < 4 {
                        options.append(transliterate(lower))
                    } else {
                        options.append(contentsOf: transliterateVariants(lower))
                    }
                } else {
                    options.append(contentsOf: transliterateVariants(lower))
                }
            }
            var unique: [String] = []
            var seen: Set<String> = []
            for option in options where seen.insert(option).inserted {
                unique.append(option)
                if unique.count == 8 { break }
            }
            var next: [String] = []
            for prefix in combos {
                for option in unique {
                    next.append(prefix + option)
                    if next.count >= 16 { break }
                }
                if next.count >= 16 { break }
            }
            combos = next
        }
        return combos
    }

    private static let syllableFinalEW = try! NSRegularExpression(pattern: #"ew(?![aeiouy])"#)

    private static func transliterateVariants(_ text: String) -> [String] {
        let base = transliterate(text)
        guard text.utf8.contains(where: { (97...122).contains($0) }) else { return [base] }
        var variants = [base]
        // Russian IT loanword transliteration doublets.
        var alt = syllableFinalEW.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "ю"
        )
        for (from, to) in [("tion", "шн"), ("sh", "ш"), ("ch", "ш"), ("ph", "ф"), ("th", "т"), ("ueue", "ью"),
                           ("qu", "кв"), ("ou", "оу"), ("au", "ау"), ("ead", "ед"), ("eath", "ет"), ("ealth", "елт"), ("ck", "к"),
                           ("ay", "ей"), ("ey", "ей"),
                           ("dge", "дж"), ("ge", "дж"), ("gi", "джи"), ("gy", "джи"), ("j", "дж"),
                           ("ce", "се"), ("ci", "си"), ("cy", "си")] {
            alt = alt.replacingOccurrences(of: from, with: to)
        }
        if alt.hasSuffix("e") || alt.hasSuffix("е"), alt.unicodeScalars.contains(where: { (97...122).contains($0.value) }) { alt.removeLast() }
        alt = alt.replacingOccurrences(of: "x", with: "кс")
        let letters = Dictionary(uniqueKeysWithValues: zip(Array("abcdefghijklmnopqrstuvwyz"), Array("абкдефгхийклмнопкрстуввиз")))
        let russianAlt = alt.replacingOccurrences(of: "ea", with: "е").map { String(letters[$0] ?? $0) }.joined()
        if russianAlt != base { variants.append(russianAlt) }
        // The English dental fricative also maps to Russian «с» in some
        // borrowed words (health check → хелс чек).
        if text.hasSuffix("th"), russianAlt.hasSuffix("т") {
            variants.append(String(russianAlt.dropLast()) + "с")
        }
        if text.count >= 4, alt.contains("ea") {
            let longE = alt.replacingOccurrences(of: "ea", with: "и")
            variants.append(longE.map { String(letters[$0] ?? $0) }.joined())
        }
        // Handle -age -> -ейдж (stage -> стейдж) and -ile -> -айл (agile -> аджайл) and cache -> кеш/кэш.
        if text.hasSuffix("age"), text.count >= 4 {
            variants.append(transliterate(String(text.dropLast(3))) + "ейдж")
        }
        if text.hasSuffix("ile"), text.count >= 4 {
            let prefix = String(text.dropLast(3)).replacingOccurrences(of: "g", with: "дж")
            variants.append(transliterate(prefix) + "айл")
        }
        if text.contains("ca") && text.contains("ch") {
            let soft = text.replacingOccurrences(of: "ca", with: "ке").replacingOccurrences(of: "ch", with: "ш")
            variants.append(transliterate(soft))
        }
        if text.hasPrefix("wi"), text.count >= 4 {
            let tail = String(text.dropFirst(2))
            variants.append("вай" + transliterate(tail))
            if russianAlt != base {
                let altTail = String(alt.dropFirst(2)).replacingOccurrences(of: "ea", with: "е")
                    .map { String(letters[$0] ?? $0) }.joined()
                variants.append("вай" + altTail)
            }
        }
        // Natural Russian simplification of 3-consonant clusters (лдб->лб, ндб->нб, etc.)
        // and colloquial вайлд -> валд / вал before a consonant.
        var expanded: [String] = []
        var seen: Set<String> = []
        func appendVariant(_ v: String) {
            if seen.insert(v).inserted { expanded.append(v) }
        }
        for variant in variants {
            appendVariant(variant)
            for (cluster, simplified) in [("лдб", "лб"), ("лдф", "лф"), ("ндб", "нб"), ("ндф", "нф")] {
                if variant.contains(cluster) {
                    appendVariant(variant.replacingOccurrences(of: cluster, with: simplified))
                }
            }
            if variant.contains("вайлд") {
                let vald = variant.replacingOccurrences(of: "вайлд", with: "валд")
                appendVariant(vald)
                for (cluster, simplified) in [("лдб", "лб"), ("лдф", "лф")] where vald.contains(cluster) {
                    appendVariant(vald.replacingOccurrences(of: cluster, with: simplified))
                }
                let val = variant.replacingOccurrences(of: "вайлд", with: "вал")
                appendVariant(val)
            }
        }
        return expanded
    }
    private static let phoneticVariantsCache = BoundedCache<Data, [String]>(countLimit: 4096)

    static func phoneticVariants(for word: String) -> [String] {
        phoneticVariantsCache.value(forKey: Data(word.utf8)) {
            soundVariants(word) { bundledPhones?.pronunciations(for: $0) }
        }
    }

    private static func cyrillicVoicedFirst(_ text: String) -> Character? {
        guard let ch = text.first else { return nil }
        switch ch {
        case "б": return "п"
        case "в": return "ф"
        case "г": return "к"
        case "д": return "т"
        case "ж": return "ш"
        case "з": return "с"
        default: return ch
        }
    }

    private static func cyrillicSoundFoldedKey(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "е", "и", "э", "а", "о": result.append("A")
            case "б": result.append("п")
            case "в": result.append("ф")
            case "г": result.append("к")
            case "д": result.append("т")
            case "ж": result.append("ш")
            case "з": result.append("с")
            default: result.append(ch)
            }
        }
        return result
    }
    static func phoneticKey(_ sound: String) -> String {
        key(sound)
    }
    private static let transliterateLettersMap: [Character: Character] = Dictionary(
        uniqueKeysWithValues: zip(Array("abcdefghijklmnopqrstuvwyz"), Array("абкдефгхийклмнопкрстуввиз"))
    )

    static func transliterate(_ text: String) -> String {
        guard text.utf8.contains(where: { (97...122).contains($0) }) else { return text }
        var value = text
        for (from, to) in [("tion", "шн"), ("sh", "ш"), ("ch", "ч"), ("ph", "ф"), ("th", "т"), ("qu", "к"),
                           ("ce", "се"), ("ci", "си"), ("cy", "си"), ("ck", "к")] {
            value = value.replacingOccurrences(of: from, with: to)
        }
        if value.hasSuffix("e") || value.hasSuffix("е"), value.unicodeScalars.contains(where: { (97...122).contains($0.value) }) { value.removeLast() }
        value = value.replacingOccurrences(of: "x", with: "кс")
        return value.map { String(transliterateLettersMap[$0] ?? $0) }.joined()
    }
    private static let keyVoicelessSet: Set<Character> = ["п", "т", "к", "с", "ш", "ф", "х", "ч", "щ"]
    private static let keyIgnorableSet: Set<Character> = ["ь", "ъ", "й", "'", "’", " ", "-", "\u{2010}", "\u{2011}"]
    private static let keyVowelSet: Set<Character> = ["а", "о", "ы", "у", "э", "е", "и", "ё", "ю", "я"]
    private static let keyFrontVowelSet: Set<Character> = ["э", "е", "и", "ё"]

    private static func key(_ sound: String) -> String {
        var value = sound.lowercased()
        if value.contains("ц") { value = value.replacingOccurrences(of: "ц", with: "тс") }
        if value.contains("нтс") { value = value.replacingOccurrences(of: "нтс", with: "нс") }
        if value.contains("дз") { value = value.replacingOccurrences(of: "дз", with: "тс") }
        if value.contains("дс") { value = value.replacingOccurrences(of: "дс", with: "тс") }
        let chars = Array(value)
        var result = ""
        result.reserveCapacity(chars.count)
        var previousVowel = false
        for (i, character) in chars.enumerated() {
            if keyIgnorableSet.contains(character) { continue }
            let vowel = keyVowelSet.contains(character)
            if vowel {
                if !previousVowel {
                    result.append(keyFrontVowelSet.contains(character) ? "E" : "A")
                }
            } else {
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                let normalized: Character
                if character == "з" {
                    normalized = "с"
                } else if character == "в", let next, keyVoicelessSet.contains(next) {
                    normalized = "ф"
                } else {
                    normalized = character
                }
                if result.last != normalized { result.append(normalized) }
            }
            previousVowel = vowel
        }
        return result
    }
    private static func words(_ text: String) -> [Word] {
        var result: [Word] = []
        RecognitionVocabulary.scanWordTokens(in: text) { word, range, _ in
            result.append(Word(text: word, range: range))
        }
        return result
    }
    private static func joinable(_ source: String) -> Bool {
        source.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || "-‐‑'’".contains($0) }
    }
    private static func hasGluedLeadingHyphen(before range: NSRange, in text: String) -> Bool {
        guard let stringRange = Range(range, in: text),
              let lowerBound = String.Index(stringRange.lowerBound, within: text),
              let hyphenIndex = text.index(lowerBound, offsetBy: -1, limitedBy: text.startIndex),
              AbbreviationFamilies.hyphens.contains(text[hyphenIndex]),
              let beforeHyphenIndex = text.index(hyphenIndex, offsetBy: -1, limitedBy: text.startIndex) else {
            return false
        }
        let beforeHyphen = text[beforeHyphenIndex]
        return beforeHyphen.isLetter || beforeHyphen.isNumber
    }
    private static func isStandaloneBoundaryWord(_ word: String) -> Bool {
        let folded = word.lowercased().replacingOccurrences(of: "ё", with: "е")
        return standaloneWords.contains(folded) || AbbreviationFamilies.isRussianFunctionWord(folded)
    }
    private static func letterMask(_ scalars: [UInt32]) -> UInt64 {
        var mask: UInt64 = 0
        for s in scalars {
            let bit: UInt32
            if s >= 0x61 && s <= 0x7A {
                bit = s - 0x61
            } else if s >= 0x430 && s <= 0x44F {
                bit = 26 + (s - 0x430)
            } else if s == 0x41 {
                bit = 58
            } else if s == 0x45 {
                bit = 59
            } else {
                bit = 60 + (s & 3)
            }
            mask |= (UInt64(1) << bit)
        }
        return mask
    }

    private static func scalarArray(_ s: String) -> [UInt32] {
        var result: [UInt32] = []
        result.reserveCapacity(s.unicodeScalars.count)
        for u in s.unicodeScalars { result.append(u.value) }
        return result
    }

    private static func firstTwoScalarKey(_ s: String) -> UInt64? {
        var it = s.unicodeScalars.makeIterator()
        guard let a = it.next()?.value, let b = it.next()?.value else { return nil }
        return (UInt64(a) << 32) | UInt64(b)
    }

    private static func boundedDistance(_ a: [UInt32], _ b: [UInt32], maxDist: Int) -> Int {
        let n = a.count
        let m = b.count
        if abs(n - m) > maxDist { return maxDist + 1 }
        if n == 0 { return m }
        if m == 0 { return n }
        var row = Array(0...m)
        for i in 0..<n {
            let ch = a[i]
            var prevDiag = row[0]
            row[0] = i + 1
            var minVal = row[0]
            for j in 0..<m {
                let up = row[j + 1]
                let diag = prevDiag + (ch == b[j] ? 0 : 1)
                let left = row[j] + 1
                let val = min(diag, min(up + 1, left))
                prevDiag = up
                row[j + 1] = val
                if val < minVal { minVal = val }
            }
            if minVal > maxDist { return maxDist + 1 }
        }
        return row[m]
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let left = Array(a), right = Array(b)
        var row = Array(0...right.count)
        for (i, character) in left.enumerated() {
            var next = [i + 1]
            for (j, other) in right.enumerated() { next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (character == other ? 0 : 1))) }
            row = next
        }
        return row.last!
    }

    /// Cross-script phonetic check between an English IT term/phrase (from Qwen)
    /// and a Cyrillic phonetic transcription (from GigaAM) when repairing a
    /// non-dictionary Cyrillic gibberish span in Russian speech.
    static func crossScriptPhoneticMatch(latin: String, cyrillic: String, allowApproximation: Bool = true) -> Bool {
        let cyrKey = key(cyrillic)
        let spelling = cyrillic.lowercased().filter(\.isLetter)
        guard spelling.count >= 3 else { return false }
        let latinParts = latin.split { $0.isWhitespace || $0 == "-" }
        guard !latinParts.isEmpty else { return false }
        var combos = [""]
        for part in latinParts {
            let variants = soundVariants(String(part)) { Self.bundledPhones?.pronunciations(for: $0) }
            var next: [String] = []
            for prefix in combos {
                for v in variants {
                    next.append(prefix + v)
                    if next.count >= 16 { break }
                }
                if next.count >= 16 { break }
            }
            combos = next
        }
        return combos.contains { variant in
            // Short Russian spellings such as «кью» and «лик» need full
            // spelling agreement. The folded key is too coarse at this length.
            if variant == spelling { return true }
            let latKey = key(variant)
            guard min(latKey.count, cyrKey.count) >= 4, abs(latKey.count - cyrKey.count) <= 1 else { return false }
            if !allowApproximation { return latKey == cyrKey }
            let maxDist = min(latKey.count, cyrKey.count) >= 6 ? 2 : 1
            return latKey.first == cyrKey.first && distance(latKey, cyrKey) <= maxDist
        }
    }

    static let russianInitialismLetterMap: [Character: [String]] = [
        "a": ["а"], "b": ["бэ"], "c": ["эс", "цэ"], "d": ["дэ"], "e": ["е"],
        "f": ["эф"], "g": ["гэ", "джи"], "h": ["аш", "ха"], "i": ["и"], "j": ["жи", "джей"],
        "k": ["ка"], "l": ["эл"], "m": ["эм"], "n": ["эн"], "o": ["о"],
        "p": ["пэ"], "q": ["ку"], "r": ["эр"], "s": ["эс"], "t": ["тэ"],
        "u": ["у"], "v": ["вэ"], "w": ["вэ"], "x": ["икс"], "y": ["и"], "z": ["зэ"]
    ]

    static let cyrillicSpellLetterMap: [Character: [String]] = [
        "a": ["а"], "b": ["б"], "c": ["с", "ц"], "d": ["д"], "e": ["е"],
        "f": ["ф"], "g": ["г"], "h": ["х"], "i": ["и"], "j": ["ж"],
        "k": ["к"], "l": ["л"], "m": ["м"], "n": ["н"], "o": ["о"],
        "p": ["п"], "q": ["к"], "r": ["р"], "s": ["с"], "t": ["т"],
        "u": ["у"], "v": ["в"], "w": ["в"], "x": ["кс"], "y": ["й"], "z": ["з"]
    ]

    private static func russianInitialismSounds(for term: String) -> [String] {
        var letterReadings = [""]
        var cyrillicSpellings = [""]
        for ch in term.lowercased() {
            if let options = russianInitialismLetterMap[ch] {
                var next: [String] = []
                for prefix in letterReadings {
                    for option in options {
                        next.append(prefix + option)
                        if next.count >= 8 { break }
                    }
                    if next.count >= 8 { break }
                }
                letterReadings = next
            }
            if let options = cyrillicSpellLetterMap[ch] {
                var next: [String] = []
                for prefix in cyrillicSpellings {
                    for option in options {
                        next.append(prefix + option)
                        if next.count >= 8 { break }
                    }
                    if next.count >= 8 { break }
                }
                cyrillicSpellings = next
            }
        }
        let safeSpellings = cyrillicSpellings.filter { spelling in
            !spelling.isEmpty
                && !TranscriptTerms.isCommonRussianWord(spelling)
                && !AbbreviationFamilies.isRussianFunctionWord(spelling)
                && !AbbreviationFamilies.isRussianNumeralHomograph(spelling)
                && !nonInitialismCyrillicContractions.contains(spelling)
                && !TranscriptTerms.isKnownEntityForm(spelling)
        }
        return letterReadings + safeSpellings
    }

    private static let curatedSpokenAliasesByKey: [String: [String]] = {
        var aliasesByKey: [String: [String]] = [:]
        for line in TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let term = fields[0]
            let mode = fields.count > 1 ? fields[1] : ""
            guard !mode.contains("?"), !mode.contains("c"), !mode.contains("!"), !mode.contains("h") else { continue }
            let rawAliases = fields.count > 2 ? fields[2].split(separator: ";").map(String.init) : []
            let spokenAliases = rawAliases.compactMap { raw -> String? in
                guard !raw.hasPrefix("="), !raw.contains("~"), !raw.contains("!") else { return nil }
                return raw.filter { !$0.isWhitespace }
            }
            if !spokenAliases.isEmpty {
                aliasesByKey[term.lowercased()] = spokenAliases
            }
        }
        return aliasesByKey
    }()

    private static func hasUppercaseWordPart(_ text: String) -> Bool {
        let latinVowels = Set("AEIOUY")
        return parts(text).contains { part in
            part.count >= 4
                && part.unicodeScalars.allSatisfy { (65...90).contains($0.value) }
                && part.contains(where: latinVowels.contains)
        }
    }

    private static func wordSoundKeys(for text: String, phones: [String: [String]]) -> [String] {
        let latinVowels = Set("AEIOUY")
        let tokenParts = parts(text)
        guard !tokenParts.isEmpty else { return [] }
        var combos = [""]
        for (idx, part) in tokenParts.enumerated() {
            let lower = part.lowercased()
            let options: [String]
            if part.count == 1 && (lower == "i" || lower == "y") && idx == 0 {
                options = lower == "i" ? ["ай"] : ["вай", "ай"]
            } else if part.count == 1, let letter = letterNames[lower.first!] {
                options = [letter]
            } else if isInitialism(part),
                      !(part.count >= 4 && part.contains(where: latinVowels.contains)) {
                options = [lower.compactMap { letterNames[$0] }.joined()]
            } else {
                var opts: [String] = []
                if let cmu = phones[lower] ?? bundledPhones?.pronunciations(for: lower) {
                    opts.append(contentsOf: cmu.prefix(2))
                }
                opts.append(contentsOf: transliterateVariants(lower).prefix(4))
                options = opts
            }
            var next: [String] = []
            for prefix in combos {
                for opt in options {
                    next.append(prefix + opt)
                    if next.count >= 12 { break }
                }
                if next.count >= 12 { break }
            }
            combos = next
        }
        return Array(Set(combos.map(Self.key).filter { $0.count >= 3 }))
    }

    private static func articulatorySoundKeys(for text: String, phones: [String: [String]]) -> [String] {
        var result = wordSoundKeys(for: text, phones: phones)
        let direct = Self.key(Self.sound(text, phones: phones))
        if !result.contains(direct) { result.append(direct) }
        return result.filter { $0.count >= 6 }
    }

    static func articulatoryKeyDistance(_ a: String, _ b: String) -> Double {
        guard a.count >= 6, b.count >= 6, a.prefix(2) == b.prefix(2) else { return .infinity }
        func isVowelClass(_ ch: Character) -> Bool { ch == "A" || ch == "E" }

        let left: [Character]
        let right: [Character]
        let stopDropPenalty: Double
        let pinLast: Bool
        if a.last == b.last {
            guard abs(a.count - b.count) <= 1 else { return .infinity }
            left = Array(a)
            right = Array(b)
            stopDropPenalty = 0
            pinLast = true
        } else {
            guard max(a.count, b.count) >= 8, let lastA = a.last, let lastB = b.last else { return .infinity }
            let stops: Set<Character> = ["т", "д"]
            if stops.contains(lastB) && !stops.contains(lastA) {
                left = Array(a)
                right = Array(b.dropLast())
            } else if stops.contains(lastA) && !stops.contains(lastB) {
                left = Array(a.dropLast())
                right = Array(b)
            } else {
                return .infinity
            }
            guard left.count >= 6, right.count >= 6, abs(left.count - right.count) <= 1,
                  let strippedLastA = left.last, let strippedLastB = right.last else { return .infinity }
            if strippedLastA == strippedLastB {
                pinLast = true
            } else if isVowelClass(strippedLastA) && isVowelClass(strippedLastB) {
                pinLast = false
            } else {
                return .infinity
            }
            stopDropPenalty = 0.5
        }
        let midLeft = Array(left[2..<(pinLast ? left.count - 1 : left.count)])
        let midRight = Array(right[2..<(pinLast ? right.count - 1 : right.count)])

        let labials: Set<Character> = ["б", "в", "п", "ф"]
        let liquids: Set<Character> = ["р", "л"]
        let velars: Set<Character> = ["г", "к"]
        let dentals: Set<Character> = ["д", "т"]
        let sibilants: Set<Character> = ["с", "ш", "ж", "щ", "ч"]
        let clusterConsonants: Set<Character> = ["л", "р", "м", "н", "б", "п", "в", "ф", "д", "т", "г", "к"]

        func subCost(_ i: Int, _ j: Int) -> Double {
            let ca = midLeft[i]
            let cb = midRight[j]
            if ca == cb { return 0 }
            if labials.contains(ca) && labials.contains(cb) { return 0.4 }
            if liquids.contains(ca) && liquids.contains(cb) { return 0.4 }
            if (velars.contains(ca) && velars.contains(cb)) || (dentals.contains(ca) && dentals.contains(cb)) { return 0.4 }
            // Coarticulatory neutralization of stops before liquids (т<->к, д<->г before л/р).
            let nextA = 2 + i + 1 < left.count ? left[2 + i + 1] : Character(" ")
            let nextB = 2 + j + 1 < right.count ? right[2 + j + 1] : Character(" ")
            if (liquids.contains(nextA) || liquids.contains(nextB))
                && (((ca == "т" && cb == "к") || (ca == "к" && cb == "т"))
                    || ((ca == "д" && cb == "г") || (ca == "г" && cb == "д"))) {
                return 0.4
            }
            if sibilants.contains(ca) && sibilants.contains(cb) { return 0.45 }
            if isVowelClass(ca) && isVowelClass(cb) { return 0.45 }
            return 1.0
        }

        func indelCost(_ chars: [Character], fullIndex: Int) -> Double {
            let ch = chars[fullIndex]
            let prev = chars[fullIndex - 1]
            let hasNext = fullIndex + 1 < chars.count
            let next = hasNext ? chars[fullIndex + 1] : Character(" ")
            if hasNext && ch == "E" && !isVowelClass(prev) && !isVowelClass(next) {
                return 0.15
            }
            if clusterConsonants.contains(ch) && (!isVowelClass(prev) || (hasNext && !isVowelClass(next))) {
                return 0.55
            }
            return 1.0
        }

        let n = midLeft.count
        let m = midRight.count
        var dp = Array(repeating: Array(repeating: Double.infinity, count: m + 1), count: n + 1)
        dp[0][0] = 0
        if n > 0 {
            for i in 1...n { dp[i][0] = dp[i - 1][0] + indelCost(left, fullIndex: 2 + i - 1) }
        }
        if m > 0 {
            for j in 1...m { dp[0][j] = dp[0][j - 1] + indelCost(right, fullIndex: 2 + j - 1) }
        }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    dp[i][j] = min(
                        dp[i - 1][j - 1] + subCost(i - 1, j - 1),
                        dp[i - 1][j] + indelCost(left, fullIndex: 2 + i - 1),
                        dp[i][j - 1] + indelCost(right, fullIndex: 2 + j - 1)
                    )
                }
            }
        }
        return dp[n][m] + stopDropPenalty
    }

    private func isLeadingConsonantInitialismSpan(_ span: ArraySlice<Word>, atSentenceStart: Bool) -> Bool {
        guard span.count == 2 || span.count == 3 else { return false }
        let first = span[span.startIndex].text
        guard first.count == 1, first == first.uppercased(), first != first.lowercased(),
              let firstChar = first.lowercased().first,
              Self.cyrillicConsonantLetterNames[firstChar] != nil else { return false }
        for word in span.dropFirst() {
            let text = word.text
            guard (1...3).contains(text.count) else { return false }
            let lower = text.lowercased()
            let isConsonants = lower.allSatisfy({ Self.cyrillicConsonantLetterNames[$0] != nil })
            let isSpokenLetter = span.count == 3 && Self.spokenInitialismTrailingLetterNames.contains(lower)
            guard isConsonants || isSpokenLetter,
                  !explicitTerms.contains(lower),
                  !Self.nonInitialismCyrillicContractions.contains(lower),
                  !TechnologyVocabulary.isCuratedTerm(text),
                  !TechnologyVocabulary.isCuratedTerm(text.uppercased()) else { return false }
            if isConsonants && text.count >= 2 && text == text.uppercased() && text != text.lowercased() && atSentenceStart {
                return false
            }
        }
        return true
    }

    private static func isCXCountingFollower(in words: [Word], after lastIndex: Int, text: String) -> Bool {
        guard let swiftRange = Range(words[lastIndex].range, in: text) else { return false }
        let tail = text[swiftRange.upperBound...].drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
        if tail.first == "%" { return true }
        guard lastIndex + 1 < words.count,
              let nextSwift = Range(words[lastIndex + 1].range, in: text) else { return false }
        let gap = text[swiftRange.upperBound..<nextSwift.lowerBound]
        guard gap.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }) else { return false }
        let next = words[lastIndex + 1].text.lowercased().replacingOccurrences(of: "ё", with: "е")
        return cxCountingExact.contains(next) || cxCountingPrefixes.contains(where: { next.hasPrefix($0) })
    }

    private static func multiComponentBrandSplit(for term: String) -> (String, String)? {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace || ".‐‑-/".contains($0) }).map(String.init)
        if parts.count == 2, parts[0].count >= 1, parts[1].count >= 3 {
            return (parts[0], parts[1])
        }
        guard parts.count == 1 else { return nil }
        let chars = Array(parts[0])
        if chars.count >= 4, chars[0].isUppercase, chars[1].isUppercase, chars[2].isLowercase,
           !chars.dropFirst(2).contains(where: \.isUppercase) {
            return (String(chars[0]), String(chars[1...]))
        }
        var transitions: [Int] = []
        for i in 1..<chars.count where chars[i - 1].isLowercase && chars[i].isUppercase {
            transitions.append(i)
        }
        if transitions.count == 1 {
            let split = transitions[0]
            if split >= 2 && (chars.count - split) >= 3 {
                return (String(chars[..<split]), String(chars[split...]))
            }
        }
        return nil
    }

    private func multiComponentPrepositionMatch(
        span: ArraySlice<Word>,
        index: Int,
        words: [Word],
        text: String,
        ns: NSString,
        soundKey: (String) -> String,
        allowFusedCommonNearMiss: Bool
    ) -> String? {
        guard span.count == 2 else { return nil }
        let w0 = words[index].text
        let w1 = words[index + 1].text
        let lettersCount = w0.filter(\.isLetter).count + w1.filter(\.isLetter).count
        guard lettersCount >= 7, Self.isRussianWord(w0) else { return nil }
        let gapBetween = ns.substring(with: NSRange(
            location: NSMaxRange(words[index].range),
            length: max(0, words[index + 1].range.location - NSMaxRange(words[index].range))
        ))
        guard !gapBetween.isEmpty, gapBetween.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }) else { return nil }
        let w0Folded = w0.lowercased().replacingOccurrences(of: "ё", with: "е")
        let w1Folded = w1.lowercased().replacingOccurrences(of: "ё", with: "е")
        let spanFolded = w0Folded + " " + w1Folded
        guard !explicitTerms.contains(w0.lowercased()), !explicitTerms.contains(w1.lowercased()),
              !explicitTerms.contains(spanFolded) else { return nil }

        let preposition: String
        let fusedPrefix: String
        let w0CandFolded: String
        if index > 0 {
            let gapBefore = ns.substring(with: NSRange(
                location: NSMaxRange(words[index - 1].range),
                length: max(0, words[index].range.location - NSMaxRange(words[index - 1].range))
            ))
            guard !gapBefore.isEmpty, gapBefore.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }) else { return nil }
            let prevFolded = words[index - 1].text.lowercased().replacingOccurrences(of: "ё", with: "е")
            if Self.multiComponentLeadingPrepositions.contains(prevFolded) {
                preposition = prevFolded
                fusedPrefix = ""
                w0CandFolded = w0Folded
            } else if w0Folded.hasPrefix("с"), w0Folded.count >= 4 {
                preposition = "с"
                fusedPrefix = "с "
                w0CandFolded = String(w0Folded.dropFirst())
            } else {
                return nil
            }
        } else {
            return nil
        }

        let w1SoundKey = soundKey(w1Folded)
        guard let w1First = w1SoundKey.first,
              let candidates = multiComponentBrandsByComp1First[w1First] else { return nil }
        let w0SoundKey = soundKey(w0CandFolded)

        var matches: [(brand: MultiComponentBrand, score: Int)] = []
        for brand in candidates {
            // Component 1 check
            let comp1Dist: Int
            if brand.comp1InflectedForms.contains(w1Folded) {
                comp1Dist = 0
            } else {
                var best1 = Self.distance(w1Folded, brand.comp1Folded)
                for ck in brand.comp1SoundKeys {
                    let d = Self.distance(w1SoundKey, ck)
                    if d < best1 { best1 = d }
                }
                comp1Dist = best1
            }
            guard comp1Dist <= 1 else { continue }

            // Component 0 check
            let comp0Dist: Int
            if brand.comp0IsSingleLetter {
                guard brand.comp0SoundKeys.contains(w0SoundKey) else { continue }
                comp0Dist = 0
            } else {
                var best0 = Self.distance(w0CandFolded, brand.comp0Folded)
                for ck in brand.comp0SoundKeys {
                    let d = Self.distance(w0SoundKey, ck)
                    if d < best0 { best0 = d }
                }
                if best0 > 1, brand.comp0EndsInStop, brand.comp1StartsWithConsonant,
                   w0CandFolded.count >= 4, let firstV = w0CandFolded.first, Self.russianVowels.contains(firstV) {
                    let dropped = String(w0CandFolded.dropFirst())
                    let droppedKey = soundKey(dropped)
                    var dBest = Self.distance(dropped, brand.comp0Folded)
                    for ck in brand.comp0SoundKeys {
                        let d = Self.distance(droppedKey, ck)
                        if d < dBest { dBest = d }
                    }
                    if dBest <= 1 { best0 = dBest }
                }
                comp0Dist = best0
            }
            guard comp0Dist <= 1 else { continue }
            if !fusedPrefix.isEmpty,
               (comp0Dist > 0 || comp1Dist > 0),
               !allowFusedCommonNearMiss,
               TranscriptTerms.isCommonRussianWord(w0Folded),
               TranscriptTerms.isCommonRussianWord(w1Folded) {
                continue
            }
            matches.append((brand, comp0Dist + comp1Dist))
        }
        guard !matches.isEmpty else { return nil }
        let minScore = matches.map(\.score).min()!
        let bestMatches = matches.filter { $0.score == minScore }
        let allCyrillicInput = Self.isRussianWord(w1)
        let pool = allCyrillicInput && bestMatches.contains(where: { $0.brand.isCyrillic })
            ? bestMatches.filter(\.brand.isCyrillic)
            : bestMatches
        guard Set(pool.map(\.brand.term)).count == 1, let winner = pool.first?.brand else { return nil }
        let rendered = Self.renderMultiComponentBrand(winner, preposition: preposition, w0CandFolded: w0CandFolded, w1Folded: w1Folded)
        return fusedPrefix + rendered
    }

    private static func renderMultiComponentBrand(
        _ brand: MultiComponentBrand,
        preposition: String,
        w0CandFolded: String,
        w1Folded: String
    ) -> String {
        guard brand.isCyrillic, let stem = brand.cyrillicStem, brand.cyrillicEndings.count > 1 else {
            return brand.term
        }
        if preposition == "с" || preposition == "со" {
            if brand.term.hasSuffix("а"), brand.cyrillicEndings.contains("ой") { return stem + "ой" }
            if brand.term.hasSuffix("я"), brand.cyrillicEndings.contains("ей") { return stem + "ей" }
            if brand.term.hasSuffix("ь"), brand.cyrillicEndings.contains("ью") { return stem + "ью" }
            if brand.cyrillicEndings.contains("ом") { return stem + "ом" }
        }
        if ["по", "к", "ко", "в", "во", "на", "о", "об", "при"].contains(preposition),
           brand.cyrillicEndings.contains("е"),
           (w0CandFolded.hasSuffix("е") || w1Folded.hasSuffix("е") || ["по", "к", "ко", "о", "об", "при"].contains(preposition)) {
            return stem + "е"
        }
        if ["из", "от", "у", "для"].contains(preposition) {
            if brand.term.hasSuffix("а"), brand.cyrillicEndings.contains("ы") { return stem + "ы" }
            if brand.term.hasSuffix("я"), brand.cyrillicEndings.contains("и") { return stem + "и" }
            if brand.cyrillicEndings.contains("а") { return stem + "а" }
        }
        for ending in brand.cyrillicEndings.sorted(by: { $0.count > $1.count })
        where !ending.isEmpty && w1Folded.hasSuffix(ending) {
            return stem + ending
        }
        return brand.term
    }

    private func articulatoryMatch(span: ArraySlice<Word>, source: String, hasCyrillicWordInTurn: Bool,
                                   soundKey: (String) -> String) -> String? {
        guard span.count == 1 || span.count == 2, source.count >= 6 else { return nil }
        let firstWord = span[span.startIndex]
        let secondWord = span.count == 2 ? span[span.index(after: span.startIndex)] : nil

        let allCyrillic = Self.isRussianWord(firstWord.text) && (secondWord.map { Self.isRussianWord($0.text) } ?? true)
        let allLatin: Bool
        if allCyrillic {
            allLatin = false
        } else {
            let fLat = !firstWord.text.isEmpty && firstWord.text.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
            let sLat = secondWord.map { !$0.text.isEmpty && $0.text.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) } } ?? true
            allLatin = fLat && sLat
        }
        let isMixedCyrillicLatinSingleToken: Bool
        if span.count == 1 && !allCyrillic && !allLatin {
            let scalars = source.unicodeScalars
            let hasCyrillic = scalars.contains { (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 }
            let hasLatin = scalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
            let onlyCyrillicAndLatin = scalars.allSatisfy {
                (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451
                    || (65...90).contains($0.value) || (97...122).contains($0.value)
            }
            isMixedCyrillicLatinSingleToken = hasCyrillic && hasLatin && onlyCyrillicAndLatin
        } else {
            isMixedCyrillicLatinSingleToken = false
        }
        guard allCyrillic || isMixedCyrillicLatinSingleToken || (allLatin && span.count == 2 && hasCyrillicWordInTurn) else { return nil }
        guard source.filter(\.isLetter).count >= (isMixedCyrillicLatinSingleToken ? 6 : 7) else { return nil }

        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !explicitTerms.contains(source.lowercased()),
              !explicitTerms.contains(foldedSource),
              !explicitInflectedTerms.contains(foldedSource) else { return nil }
        if allCyrillic {
            for word in span {
                let folded = word.text.lowercased().replacingOccurrences(of: "ё", with: "е")
                if span.count == 1 && explicitInflectedTerms.contains(folded) { return nil }
                guard !TranscriptTerms.isCommonRussianWord(folded),
                      !TranscriptTerms.isProtectedRoleNoun(folded),
                      !TranscriptTerms.isKnownEntityForm(folded),
                      !TranscriptTerms.hasRussianSurnameEnding(folded),
                      !AbbreviationFamilies.isRussianFunctionWord(folded),
                      !AbbreviationFamilies.isRussianNumeralHomograph(folded),
                      !Self.protectedShortRussianWords.contains(folded) else { return nil }
            }
        }

        var stems = [source]
        if allCyrillic && span.count == 1 {
            for stem in RecognitionVocabulary.cyrillicBaseStems(for: foldedSource)
            where stem.filter(\.isLetter).count >= 6 && !explicitInflectedTerms.contains(stem) && !stems.contains(stem) {
                stems.append(stem)
            }
        } else if allCyrillic {
            for ending in AbbreviationFamilies.caseEndings where foldedSource.hasSuffix(ending) {
                let stem = String(source.dropLast(ending.count))
                if stem.filter(\.isLetter).count >= 6, !explicitTerms.contains(stem.lowercased()) {
                    stems.append(stem)
                }
            }
        }

        var sourceKeys: [String] = []
        var seenKeys: Set<String> = []
        for stem in stems {
            let keys = allCyrillic ? [soundKey(stem)].filter { $0.count >= 6 } : Self.articulatorySoundKeys(for: stem, phones: phones)
            for k in keys where seenKeys.insert(k).inserted {
                sourceKeys.append(k)
            }
        }
        guard !sourceKeys.isEmpty else { return nil }

        var candidateIndices: [Int] = []
        var seenIndices: Set<Int> = []
        for srcKey in sourceKeys {
            guard let first = srcKey.first, let bucket = nonInitialismByFirstKeyChar[first] else { continue }
            for idx in bucket where seenIndices.insert(idx).inserted {
                candidateIndices.append(idx)
            }
        }
        guard !candidateIndices.isEmpty else { return nil }

        var distancesByTerm: [String: Double] = [:]
        for entryIndex in candidateIndices {
            let entry = entries[entryIndex]
            if span.count == 1,
               (entry.protectsEntrenchedRussianNouns && TranscriptTerms.isEntrenchedRussianNoun(foldedSource))
                || TechnologyVocabulary.matchesIndependentCatalogForm(foldedSource, excluding: entry.term) {
                continue
            }
            var bestForEntry = Double.infinity
            for srcKey in sourceKeys {
                for targetKey in entry.keys where targetKey.count >= 6 {
                    let dist = Self.articulatoryKeyDistance(srcKey, targetKey)
                    if dist < bestForEntry { bestForEntry = dist }
                }
            }
            guard bestForEntry <= 1.5 else { continue }
            guard TermComponents.spanConfirmsAddedComponents(
                sourceSpan: source,
                term: entry.term,
                spokenAliases: Array(entry.pronunciations)
            ) else { continue }
            distancesByTerm[entry.term] = min(distancesByTerm[entry.term] ?? .infinity, bestForEntry)
        }

        let sorted = distancesByTerm.sorted { $0.value < $1.value }
        guard let winner = sorted.first, winner.value <= 1.0 else { return nil }
        let secondDistance = sorted.dropFirst().first?.value ?? .infinity
        guard (secondDistance - winner.value) >= 0.5 else { return nil }
        return winner.key
    }

    private static let cyrillicFuzzyPossibleEndings: [String] = [
        "", "а", "у", "е", "ы", "и", "я", "ю", "ь",
        "ам", "ям", "ах", "ях", "ов", "ом", "ем",
        "ой", "ей", "ою", "ею", "ами", "ями"
    ]

    private func cyrillicFuzzyMatch(word: String, range: NSRange, in original: String, atSentenceStart: Bool) -> String? {
        guard !cyrillicFuzzyTerms.isEmpty,
              Self.isRussianWord(word), word != word.uppercased(), word.count >= 3 else { return nil }
        let lower = word.lowercased()
        let folded = lower.replacingOccurrences(of: "ё", with: "е")
        guard !explicitTerms.contains(lower), !explicitTerms.contains(folded),
              !explicitInflectedTerms.contains(folded),
              !TranscriptTerms.isCommonRussianWord(folded),
              !TranscriptTerms.isKnownEntityForm(folded),
              !TranscriptTerms.hasRussianSurnameEnding(folded),
              !AbbreviationFamilies.isRussianFunctionWord(folded),
              !Self.nonInitialismCyrillicContractions.contains(folded) else { return nil }

        let afterChar = Range(range, in: original).flatMap { original[$0.upperBound...].first }
        let isBeforePeriod = afterChar == "."

        var matches: [(term: String, replacement: String)] = []
        var compatibilityByTerm: [String: Bool] = [:]
        func isCompatible(_ term: String) -> Bool {
            if let cached = compatibilityByTerm[term] { return cached }
            let ok = !TechnologyVocabulary.matchesIndependentCatalogForm(folded, excluding: term)
                && TermComponents.spanConfirmsAddedComponents(sourceSpan: word, term: term)
            compatibilityByTerm[term] = ok
            return ok
        }
        for ending in Self.cyrillicFuzzyPossibleEndings {
            guard (ending.isEmpty || folded.hasSuffix(ending)) && folded.count > ending.count else { continue }
            let wBase = ending.isEmpty ? folded : String(folded.dropLast(ending.count))
            let allowVowelDrop = !(isBeforePeriod && word == word.lowercased() && ending.isEmpty)
            if allowVowelDrop, !wBase.contains(where: Self.russianVowels.contains), wBase.count >= 3,
               let indices = cyrillicFuzzyVowelDroppedByBase[wBase] {
                for idx in indices {
                    let info = cyrillicFuzzyTerms[idx]
                    guard info.endingsSet.contains(ending),
                          info.tBase.count == wBase.count + 1,
                          isCompatible(info.term) else { continue }
                    var replacement = info.termStem + ending
                    if replacement.first?.isLowercase == true, atSentenceStart, word.first?.isUppercase == true {
                        replacement = replacement.prefix(1).uppercased() + replacement.dropFirst()
                    }
                    matches.append((info.term, replacement))
                }
            }
            let aoQuery = wBase.replacingOccurrences(of: "о", with: "а")
            if wBase.count >= 4, let indices = cyrillicFuzzyAOByBase[aoQuery] {
                for idx in indices {
                    let info = cyrillicFuzzyTerms[idx]
                    guard info.endingsSet.contains(ending),
                          wBase.count == info.tBase.count else { continue }
                    let diffs = zip(wBase, info.tBase).filter { $0.0 != $0.1 }
                    guard diffs.count == 1, let diff = diffs.first,
                          (diff.0 == "а" && diff.1 == "о") || (diff.0 == "о" && diff.1 == "а"),
                          isCompatible(info.term) else { continue }
                    var replacement = info.termStem + ending
                    if replacement.first?.isLowercase == true, atSentenceStart, word.first?.isUppercase == true {
                        replacement = replacement.prefix(1).uppercased() + replacement.dropFirst()
                    }
                    matches.append((info.term, replacement))
                }
            }
        }
        guard Set(matches.map(\.term)).count == 1, Set(matches.map(\.replacement)).count == 1 else { return nil }
        return matches.first?.replacement
    }
}
