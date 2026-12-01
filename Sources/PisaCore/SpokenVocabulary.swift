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

    private struct Entry {
        var term: String
        var keys: Set<String>
        var vowelStemKeys: Set<String>
        var pronunciations: Set<String>
        var initialism: Bool
        var cyrillicSpelling: String?
    }
    private struct Word {
        var text: String
        var range: NSRange

        var isOrdinaryRussian: Bool {
            let lower = text.lowercased().replacingOccurrences(of: "ё", with: "е")
            return AbbreviationFamilies.isRussianFunctionWord(lower) || TranscriptTerms.isCommonRussianWord(lower)
        }
    }
    private static let vowelDeclensionEndings = ["ами", "ам", "ах", "ою", "ой", "ею", "ей", "ы", "и", "е", "у", "ю"]
    private struct TermVerificationInfo {
        let term: String
        let lower: String
        let soundKey: String
        let isRussian: Bool
        let eligibleForNearMiss: Bool
    }
    private let vocabulary: String
    let decodingVocabulary: String
    private let terms: [String]
    private let termVerificationInfo: [TermVerificationInfo]
    private let entries: [Entry]
    private let entriesByKey: [String: [Int]]
    private let entriesByVowelStemKey: [String: [Int]]
    private let initialismByLiteral: [String: [Int]]
    private let nonInitialismByFirstKeyChar: [Character: [Int]]
    private let hasIYEntry: Bool
    private let hasInitialismEntry: Bool
    private let hasVowelStemEntry: Bool
    private let phones: [String: [String]]
    private let explicitTerms: Set<String>
    private let spelledInitialisms: [[String]: String]
    private let cyrillicInitialisms: [(term: String, latin: String)]
    private let nameInstrumentals: [String]
    private let cyrillicNamesBySound: [String: [String]]
    private let technologyVocabulary: TechnologyVocabulary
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
    private static let plainWordRegex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)

    static func expandSpokenCyrillicInitialisms(in text: String, excluding explicitTerms: Set<String> = [],
                                                allowSingleToken: Bool = false) -> String {
        let matches = plainWordRegex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        guard allowSingleToken || matches.count >= 2 else { return text }
        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let lower = result[range].lowercased()
            guard (2...4).contains(lower.count),
                  !explicitTerms.contains(lower),
                  !nonInitialismCyrillicContractions.contains(lower),
                  lower.allSatisfy({ cyrillicConsonantLetterNames[$0] != nil }) else { continue }
            let expanded = lower.compactMap { cyrillicConsonantLetterNames[$0] }.joined()
            result.replaceSubrange(range, with: expanded)
        }
        return result
    }

    init(_ vocabulary: String, pronunciations: String = "") {
        self.vocabulary = vocabulary
        technologyVocabulary = TechnologyVocabulary(personalVocabulary: vocabulary)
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
        for term in terms where RecognitionVocabulary.numericForms(for: term) != nil {
            guard bases.count < 4 else { break }
            guard bases.insert(key(term)).inserted else { continue }
            // Keep the hint compact and in the glossary's list format. A
            // separate, exhaustive paradigm can bias short audio decodes.
            for ending in AbbreviationFamilies.promptEndings {
                let form = term + "'" + ending
                if seen.insert(key(form)).inserted { forms.append(form) }
            }
        }
        decodingVocabulary = forms.isEmpty ? vocabulary : vocabulary + ", " + forms.joined(separator: ", ")
        explicitTerms = Set(terms.map { $0.lowercased() })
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
        spelledInitialisms = Dictionary(english.filter(Self.isInitialism).map { term in
            (term.lowercased().compactMap { Self.letterNames[$0] }, term)
        }, uniquingKeysWith: { first, _ in first })
        let needed = Set(english.flatMap { Self.parts($0).map { $0.lowercased() } })
        var phones: [String: [String]] = [:]
        if !needed.isEmpty {
            if pronunciations.isEmpty {
                for word in needed { phones[word] = Self.bundledPhones?.pronunciations(for: word) }
            } else {
                phones = Self.parsePhones(pronunciations, needed: needed)
            }
        }
        self.phones = phones
        self.termVerificationInfo = terms.map { term in
            let lower = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            let eligible = lower.filter(\.isLetter).count >= 5
                && !TechnologyVocabulary.requiresCompanyContext(term)
                && !TechnologyVocabulary.requiresNearbyContext(term)
            let soundKey = eligible ? Self.key(Self.sound(term, phones: phones)) : ""
            return TermVerificationInfo(term: term, lower: lower, soundKey: soundKey,
                                        isRussian: Self.isRussianWord(lower),
                                        eligibleForNearMiss: eligible && soundKey.count >= 3)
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
            if initialism {
                sounds.append(Self.transliterate(term.lowercased()))
                // Adjacent English letter names can contract in Russian speech:
                // джи + ар → джар. Keep the affricate; жар is not equivalent.
                sounds += sounds.map { $0.replacingOccurrences(of: "джиар", with: "джар") }
            }
            // In Russian, the initial English Y is commonly pronounced both
            // /wai/ and /ai/. Limit this variant to a separate letter in a name.
            if Self.parts(term).first?.uppercased() == "Y" {
                sounds += sounds.filter { $0.hasPrefix("вай") }.map { String($0.dropFirst()) }
            }
            let spelling = initialism && term.count >= 3 ? Self.transliterate(term.lowercased()) : nil
            let keys = Set(sounds.map(Self.key).filter { $0.count >= 3 })
            var vowelStemKeys: Set<String> = []
            if !initialism, let last = term.lowercased().last, "aeiouy".contains(last), term.count >= 4 {
                for k in keys where k.count >= 4 && (k.hasSuffix("A") || k.hasSuffix("E")) {
                    vowelStemKeys.insert(String(k.dropLast()))
                }
            }
            return Entry(term: term, keys: keys, vowelStemKeys: vowelStemKeys, pronunciations: Set(sounds),
                         initialism: initialism, cyrillicSpelling: spelling)
        }
        var byKey: [String: [Int]] = [:]
        var byVowelStem: [String: [Int]] = [:]
        var byLiteral: [String: [Int]] = [:]
        var nonInitByChar: [Character: [Int]] = [:]
        var iy = false
        var initEntry = false
        var vowelStemEntry = false
        for (idx, entry) in self.entries.enumerated() {
            if ["I", "Y"].contains(Self.parts(entry.term).first?.uppercased() ?? "") { iy = true }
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
        hasIYEntry = iy
        hasInitialismEntry = initEntry
        hasVowelStemEntry = vowelStemEntry
    }

    func apply(to text: String) -> String {
        let original = RecognitionVocabulary.apply(to: text, vocabulary: vocabulary)
        guard !entries.isEmpty else { return technologyVocabulary.apply(to: original) }
        let ns = original as NSString
        let words = Self.words(original)
        let protected = TranscriptOrthography.literalRanges(in: original)
        var replacements: [(NSRange, String)] = []
        // Every dictionary entry compares the same source stems against its
        // own keys. Compute each exact stem once for this invocation; preserve
        // casing because an acronym and an ordinary word can sound different.
        // Byte keys also keep canonically equivalent Unicode spellings distinct:
        // the sound tokenizer can treat Latin K and the Kelvin sign differently.
        var soundKeys: [Data: String] = [:]
        func soundKey(_ stem: String) -> String {
            let cacheKey = Data(stem.utf8)
            if let cached = soundKeys[cacheKey] { return cached }
            let value = Self.key(Self.sound(stem, phones: phones))
            soundKeys[cacheKey] = value
            return value
        }
        var index = 0
        while index < words.count {
            var found: (NSRange, String, Int)?
            for count in stride(from: min(6, words.count - index), through: 1, by: -1) {
                let range = NSRange(location: words[index].range.location,
                    length: NSMaxRange(words[index + count - 1].range) - words[index].range.location)
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                let source = ns.substring(with: range)
                guard Self.joinable(source) else { continue }
                let span = words[index..<(index + count)]
                let spelled = count > 1 ? spelledInitialisms[span.map { $0.text.lowercased() }] : nil
                if count > 1, Self.standaloneWords.contains(words[index].text.lowercased()) || Self.standaloneWords.contains(words[index + count - 1].text.lowercased()) {
                    // A function word can also be an exact letter name (E → и).
                    // Require every letter as a separate word before consuming it.
                    if let term = spelled, !explicitTerms.contains(source.lowercased()) {
                        found = (range, term, count)
                        break
                    }
                    continue
                }
                let candidateIndices = candidateEntries(for: source, soundKey: soundKey)
                let matches = candidateIndices.compactMap { entryIndex -> (replacement: String, isDirect: Bool)? in
                    let entry = entries[entryIndex]
                    guard let match = matched(source, entry: entry, soundKey: soundKey) else { return nil }
                    // Vowel folding makes both «это» and «это её» match ETA.
                    // Check the original words before discarding their endings.
                    if entry.initialism, spelled != entry.term, span.allSatisfy(\.isOrdinaryRussian) { return nil }
                    if count == 1, !entry.initialism, Self.isRussianWord(source) {
                        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                        // Russian function words and common short pronouns («тем», «сам»,
                        // «нет», «про», «под») must never be phonetically replaced by a
                        // non-initialism glossary term.
                        if AbbreviationFamilies.isRussianFunctionWord(foldedSource)
                            || Self.protectedShortRussianWords.contains(foldedSource) { return nil }
                        let atSentenceStart: Bool = {
                            guard index > 0 else { return true }
                            let gapStart = NSMaxRange(words[index - 1].range)
                            let gap = ns.substring(with: NSRange(location: gapStart, length: max(0, range.location - gapStart)))
                            return gap.contains(where: { ".!?…\n\r".contains($0) })
                        }()
                        if (source.first?.isLowercase == true || atSentenceStart),
                           TranscriptTerms.isCommonRussianWord(foldedSource),
                           TranscriptOrthography.yoSpelling(for: Substring(foldedSource)) != nil,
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
                if let spelled, replacementTexts.contains(spelled) {
                    found = (range, spelled, count)
                    break
                }
                let directReplacements = matches.filter(\.isDirect).map(\.replacement)
                let chosenPool = directReplacements.isEmpty ? replacementTexts : directReplacements
                if Set(chosenPool).count == 1, let replacement = chosenPool.first {
                    found = (range, replacement, count); break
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
        RussianRecognition.needsNumericEndingCheck(in: text, vocabulary: vocabulary)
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
            let matches = sites(keys, bothSides: true)
            guard matches.count == 1, keys[matches[0]] == form.lowercased().replacingOccurrences(of: "ё", with: "е") else { return nil }
            let revised = (original as NSString).replacingCharacters(in: range, with: form)
            return RecognitionVocabulary.apply(to: revised, vocabulary: vocabulary)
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
        var readings: [CyrillicNameReading] = []
        for i in words.indices {
            let old = keys[i], site = words[i].range
            guard old.count >= 5, let forms = cyrillicNamesBySound[Self.cyrillicSound(old)], Self.isRussianWord(old),
                  !words[i].isOrdinaryRussian, !TranscriptTerms.isKnownEntityForm(old),
                  !Self.hasAdjacentSurname(at: i, words: words, text: original as NSString),
                  !protected.contains(where: { NSIntersectionRange($0, site).length > 0 }) else { continue }
            let matches = Set(forms.filter { form in
                let key = form.lowercased().replacingOccurrences(of: "ё", with: "е")
                return key.first == old.first && key.last == old.last && zip(key, old).filter({ $0.0 != $0.1 }).count == 1
            })
            guard matches.count == 1, let form = matches.first else { continue }
            let adjacent = terms.filter { RecognitionVocabulary.contains($0, in: original) }.prefix(7)
            let context = (Array(adjacent) + [form]).joined(separator: ", ")
            let reading = CyrillicNameReading(original: original, vocabulary: vocabulary, range: site, left: Array(keys[..<i].suffix(2)),
                right: Array(keys[(i + 1)...].prefix(2)), form: form, context: context)
            guard reading.sites(keys, bothSides: true) == [i] else { continue }
            let evidence = reading.sites(heard, bothSides: true)
            guard evidence.count == 1, heard[evidence[0]] == old else { continue }
            let close = reading.sites(rawKeys, bothSides: false).filter { j in
                var word = rawKeys[j]
                guard word != old, !independent[j].isOrdinaryRussian, !TranscriptTerms.isKnownEntityForm(word),
                      !Self.hasAdjacentSurname(at: j, words: independent, text: primary as NSString) else { return false }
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
        RussianRecognition.numericRepairContext(in: original, vocabulary: vocabulary, expected: numericRepairForm)
    }

    func restoringNumericName(original: String, candidate: String) -> String? {
        RussianRecognition.restoringNumericName(original: original, candidate: apply(to: candidate),
                                                  vocabulary: vocabulary, expected: numericRepairForm)
    }

    private func numericRepairForm(_ source: String) -> String? {
        guard Self.isRussianWord(source), apply(to: source) == source,
              !terms.contains(where: { RecognitionVocabulary.contains($0, in: source) }),
              let suggestion = numericSuggestion(source), promptHypothesis(source) == suggestion,
              let apostrophe = suggestion.firstIndex(of: "'") else { return nil }
        let term = String(suggestion[..<apostrophe])
        let ending = String(suggestion[suggestion.index(after: apostrophe)...]).lowercased()
        let acronym = String(term.drop(while: \.isNumber)).lowercased().replacingOccurrences(of: "ё", with: "е")
        let lower = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !ending.isEmpty, lower.hasSuffix(acronym + ending),
              !terms.contains(where: { $0 != term && RecognitionVocabulary.contains($0, in: suggestion) }) else { return nil }
        return suggestion
    }

    func promptHypothesis(_ text: String) -> String {
        promptResult(text).text
    }

    /// A compact glossary for a fresh decode, containing only terms observed in
    /// either hypothesis or supported by the existing conservative hint path.
    func relevantTerms(in texts: [String]) -> String {
        let observed = texts.flatMap { [$0, promptHypothesis($0)] }
        var seen: Set<String> = []
        var relevant: [String] = []
        for term in terms where observed.contains(where: { RecognitionVocabulary.contains(term, in: $0) }) {
            if seen.insert(term.lowercased()).inserted { relevant.append(term) }
            if relevant.count == 8 { break }
        }
        if relevant.count < 8 {
            relevant += technologyVocabulary.observedTerms(in: texts, limit: 8 - relevant.count)
        }
        return relevant.joined(separator: ", ")
    }

    /// Compact glossary for Qwen verification prompts. Small user dictionaries
    /// (<= maxTerms) are passed in full so rare Cyrillic/foreign terms garbled
    /// by both primary models (e.g. «Эгиопой» -> «Геопэй») stay visible; large
    /// dictionaries are shortlisted to observed, phonetic-hint, and near-miss
    /// candidates so prompt prefill stays fast without losing recall.
    func verificationVocabulary(in texts: [String], maxTerms: Int = 24) -> String {
        guard maxTerms > 0 else { return "" }
        var seen: Set<String> = []
        var selected: [String] = []
        func append(_ term: String) {
            guard selected.count < maxTerms else { return }
            if seen.insert(term.lowercased()).inserted { selected.append(term) }
        }
        if terms.count <= maxTerms {
            for term in terms {
                if TechnologyVocabulary.requiresCompanyContext(term) || TechnologyVocabulary.requiresNearbyContext(term) {
                    continue
                }
                append(term)
            }
        } else {
            let observed = texts.flatMap { [$0, promptHypothesis($0)] }
            let observedFolded = observed.map { $0.lowercased().replacingOccurrences(of: "ё", with: "е") }
            for term in terms where zip(observed, observedFolded).contains(where: { RecognitionVocabulary.contains(term, in: $0.0, foldedText: $0.1) }) {
                append(term)
            }
            if selected.count < maxTerms {
                let candidateWords = texts.flatMap { Self.words($0).map { $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") } }
                    .filter { $0.count >= 4 }
                var candidateKeys = candidateWords.map { Self.key(Self.sound($0, phones: phones)) }.filter { $0.count >= 3 }
                for text in texts {
                    let words = Self.words(text)
                    guard words.count >= 2 else { continue }
                    let ns = text as NSString
                    for start in words.indices {
                        for width in 2...3 where start + width <= words.count {
                            let end = start + width - 1
                            let spanRange = NSRange(location: words[start].range.location,
                                                    length: NSMaxRange(words[end].range) - words[start].range.location)
                            let spanText = ns.substring(with: spanRange)
                            guard Self.joinable(spanText), spanText.filter(\.isLetter).count >= 5 else { continue }
                            let spanKey = Self.key(Self.sound(spanText.lowercased().replacingOccurrences(of: "ё", with: "е"), phones: phones))
                            if spanKey.count >= 4 {
                                candidateKeys.append(spanKey)
                            }
                        }
                    }
                }
                for info in termVerificationInfo where selected.count < maxTerms && info.eligibleForNearMiss {
                    guard !seen.contains(info.lower) else { continue }
                    let maxDist = info.soundKey.count >= 6 ? 2 : 1
                    let matched = candidateWords.contains { word in
                        (word.count >= 5 && (info.lower.hasPrefix(word) || word.hasPrefix(info.lower)))
                            || (info.isRussian && Self.isRussianWord(word) && abs(word.count - info.lower.count) <= 2 && Self.distance(word, info.lower) <= 2)
                    } || candidateKeys.contains { key in
                        abs(key.count - info.soundKey.count) <= maxDist && Self.distance(key, info.soundKey) <= maxDist
                    }
                    if matched { append(info.term) }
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

    func observedTechnologyTerms(in text: String, limit: Int = 8) -> [String] {
        guard !text.isEmpty, limit > 0 else { return [] }
        return technologyVocabulary.observedTerms(in: [text], limit: limit)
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

    /// Give the audio decoder only explicit name phrases independently heard by
    /// the verifier. Its unrelated wording must not outweigh the original audio.
    func focusedNameHypothesis(original: String, corroboration: String) -> String? {
        var seen: Set<String> = []
        let phrases = nameInstrumentals.compactMap { name -> String? in
            let pattern = #"(?<![\p{L}\p{N}])с\s+"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}])"#
            let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
            guard corroboration.range(of: pattern, options: options) != nil,
                  original.range(of: pattern, options: options) == nil,
                  seen.insert(name).inserted else { return nil }
            return "с " + name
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
        let presentTerms = terms.filter { term in
            (AbbreviationFamilies.isBase(term) && AbbreviationFamilies.isRussianFunctionWord(term))
                || RecognitionVocabulary.contains(term, in: normalized, foldedText: normalizedFolded)
        }
        var replacements: [(NSRange, String)] = []
        var cyrillicSites: [NSRange] = []
        var index = 0
        while index < words.count {
            var found: (NSRange, String, Int)?
            for count in stride(from: min(3, words.count - index), through: 1, by: -1) {
                let range = NSRange(location: words[index].range.location,
                    length: NSMaxRange(words[index + count - 1].range) - words[index].range.location)
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                let source = ns.substring(with: range)
                if count == 1, let suggestion = cyrillicSuggestion(source, presentTerms: presentTerms) {
                    cyrillicSites.append(range)
                    found = (range, suggestion, count); break
                }
                guard source.filter(\.isLetter).count >= 6 else { continue }
                if source.contains("&") {
                    guard count > 1, source.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-'’&".contains($0) }),
                          let span = Range(range, in: normalized) else { continue }
                    let surrounding = String(normalized[..<span.lowerBound].reversed().prefix { !$0.isWhitespace }.reversed())
                        + source + String(normalized[span.upperBound...].prefix { !$0.isWhitespace })
                    guard !surrounding.contains(where: { ":/\\@=_`\"«»“”".contains($0) }) else { continue }
                } else if !Self.joinable(source) { continue }
                if count > 1, Self.standaloneWords.contains(words[index].text.lowercased()) || Self.standaloneWords.contains(words[index + count - 1].text.lowercased()) { continue }
                if let suggestion = suggestion(source, presentTerms: presentTerms) { found = (range, suggestion, count); break }
            }
            if let found { replacements.append((found.0, found.1)); index += found.2 }
            else { index += 1 }
        }
        let output = NSMutableString(string: normalized)
        for (range, replacement) in replacements.reversed() { output.replaceCharacters(in: range, with: replacement) }
        return (output as String, cyrillicSites)
    }

    private func cyrillicSuggestion(_ source: String, presentTerms: [String]? = nil) -> String? {
        let activeTerms = presentTerms ?? terms
        guard !activeTerms.contains(where: { RecognitionVocabulary.contains($0, in: source) }) else { return nil }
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
        let lower = source.lowercased()
        guard lower.hasPrefix("с"), Self.isRussianWord(source) else { return nil }
        let form = String(lower.dropFirst())
        // Only repair a fused preposition before an inflected known name.
        // A correctly spelled competing name always defeats a fuzzy match.
        guard form.count >= 5, !nameInstrumentals.contains(where: { $0.lowercased() == form }) else { return nil }
        let matches = Set(nameInstrumentals.filter {
            $0.lowercased().first == form.first && Self.distance(form, $0.lowercased()) == 1
        })
        return matches.count == 1 ? matches.first.map { "с " + $0 } : nil
    }

    /// A hint requires a whole fused numeral, acronym and recognized ending.
    /// Permit a miss in either the numeral or the acronym, never both.
    private func numericSuggestion(_ source: String) -> String? {
        let lower = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard Self.isRussianWord(lower) else { return nil }
        var candidates: [(term: String, ending: String, distance: Int)] = []
        for term in terms {
            guard let forms = RecognitionVocabulary.numericForms(for: term) else { continue }
            let acronym = String(term.drop(while: \.isNumber)).lowercased().replacingOccurrences(of: "ё", with: "е")
            for ending in AbbreviationFamilies.caseEndings where lower.hasSuffix(ending) {
                let stem = String(lower.dropLast(ending.count))
                guard stem.count >= acronym.count + 2 else { continue }
                let prefix = String(stem.dropLast(acronym.count))
                let actualAcronym = String(stem.suffix(acronym.count))
                let acronymDistance = Self.distance(actualAcronym, acronym)
                for form in forms {
                    let numeral = form.replacingOccurrences(of: "ё", with: "е")
                    guard prefix.first == numeral.first else { continue }
                    let numeralDistance = Self.distance(prefix, numeral)
                    guard (acronymDistance == 0 && numeralDistance <= 2)
                        || (numeralDistance == 0 && acronymDistance <= 1) else { continue }
                    let distance = numeralDistance + acronymDistance
                    if distance > 0 { candidates.append((term, ending, distance)) }
                }
            }
        }
        guard let best = candidates.map(\.distance).min() else { return nil }
        let winners = candidates.filter { $0.distance == best }
        let replacements = Set(winners.map { $0.term + "'" + $0.ending })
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

    private func suggestion(_ source: String, presentTerms: [String]? = nil) -> String? {
        let activeTerms = presentTerms ?? terms
        guard !activeTerms.contains(where: { RecognitionVocabulary.contains($0, in: source) }) else { return nil }
        if Self.isRussianWord(source) {
            let folded = source.lowercased().replacingOccurrences(of: "ё", with: "е")
            if TranscriptTerms.isCommonRussianWord(folded)
                || AbbreviationFamilies.isRussianFunctionWord(folded)
                || TranscriptTerms.isKnownEntityForm(source)
                || TranscriptTerms.isKnownEntityForm(folded) {
                return nil
            }
        }
        var forms = [(source, "")]
        if source.lowercased().hasPrefix("с") { forms.append((String(source.dropFirst()), "с ")) }
        let completeForms = forms
        for (form, prefix) in completeForms {
            for ending in AbbreviationFamilies.caseEndings where form.lowercased().hasSuffix(ending) {
                let stem = String(form.dropLast(ending.count))
                if (stem.split(whereSeparator: \.isWhitespace).last?.count ?? 0) >= 3 { forms.append((stem, prefix)) }
            }
        }
        let formKeys: [(prefix: String, key: String)] = forms.compactMap { form, prefix in
            let k = Self.key(Self.sound(form, phones: phones))
            return k.count >= 5 ? (prefix, k) : nil
        }
        guard !formKeys.isEmpty else { return nil }
        let latin = source.filter(\.isLetter).unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
        var candidates: [(term: String, replacement: String, distance: Int)] = []
        for (prefix, key) in formKeys {
            guard let first = key.first, let bucket = nonInitialismByFirstKeyChar[first] else { continue }
            for entryIndex in bucket {
                let entry = entries[entryIndex]
                if source.contains("&"), entry.term.split(whereSeparator: \.isWhitespace).count < 2 { continue }
                for target in entry.keys where min(key.count, target.count) >= 5 && key.first == target.first {
                    let distance = Self.distance(key, target)
                    let limit = latin && min(key.count, target.count) >= 6 ? 2 : 1
                    if distance <= limit { candidates.append((entry.term, prefix + entry.term, distance)) }
                }
            }
        }
        guard let best = candidates.map(\.distance).min(), best > 0 || source.contains("&") else { return nil }
        let winners = candidates.filter { $0.distance == best }
        return Set(winners.map(\.term)).count == 1 ? winners.first?.replacement : nil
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

    private func candidateEntries(for source: String, soundKey: (String) -> String) -> [Int] {
        var variants = [source]
        let loweredSource = source.lowercased()
        if !source.contains(where: \.isWhitespace), loweredSource.hasPrefix("с"), source.count > 6 {
            variants.append(String(source.dropFirst()))
        }
        if hasIYEntry, !source.contains(where: \.isWhitespace), source.count > 6, ["ци", "цы"].contains(String(loweredSource.prefix(2))) {
            variants.append("ай" + source.dropFirst(2))
        }
        if hasInitialismEntry {
            let expanded = Self.expandSpokenCyrillicInitialisms(in: source, excluding: explicitTerms)
            if expanded != source {
                variants.append(expanded)
            }
        }
        var seen: Set<Int> = []
        var result: [Int] = []
        func consider(_ stem: String, hasSuffix: Bool, vowelEnding: Bool = false) {
            guard stem == stem.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            if hasInitialismEntry && !vowelEnding {
                let separators = hasSuffix ? "'’" + AbbreviationFamilies.hyphens : "'’"
                let literal = stem.trimmingCharacters(in: CharacterSet(charactersIn: separators)).lowercased()
                if let list = initialismByLiteral[literal] {
                    for idx in list where seen.insert(idx).inserted { result.append(idx) }
                }
            }
            let key = soundKey(stem)
            if !vowelEnding, let list = entriesByKey[key] {
                for idx in list where seen.insert(idx).inserted { result.append(idx) }
            }
            if vowelEnding && hasVowelStemEntry, let list = entriesByVowelStemKey[key] {
                for idx in list where seen.insert(idx).inserted { result.append(idx) }
            }
        }
        for variant in variants {
            let lower = variant.lowercased()
            consider(variant, hasSuffix: false)
            for ending in AbbreviationFamilies.caseEndings where lower.hasSuffix(ending) {
                consider(String(variant.dropLast(ending.count)), hasSuffix: true)
            }
            if hasVowelStemEntry {
                for ending in Self.vowelDeclensionEndings where lower.hasSuffix(ending) {
                    consider(String(variant.dropLast(ending.count)), hasSuffix: true, vowelEnding: true)
                }
            }
            if hasInitialismEntry {
                for ending in AbbreviationFamilies.matchingDerivedEndings(in: lower) {
                    consider(String(variant.dropLast(ending.count)), hasSuffix: true)
                }
            }
        }
        return result
    }

    private func matched(_ source: String, entry: Entry, soundKey: (String) -> String) -> (prefix: String, suffix: String)? {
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
            let expanded = Self.expandSpokenCyrillicInitialisms(in: source, excluding: explicitTerms)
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
            var stems: [(text: String, phoneticSuffix: String, literalSuffix: String, vowelStem: Bool)] = [(variant, "", "", false)]
            for ending in AbbreviationFamilies.caseEndings where lower.hasSuffix(ending) {
                stems.append((String(variant.dropLast(ending.count)), entry.initialism ? "'" + ending : "", "'" + ending, false))
            }
            if !entry.initialism, !entry.vowelStemKeys.isEmpty {
                for ending in Self.vowelDeclensionEndings where lower.hasSuffix(ending) {
                    stems.append((String(variant.dropLast(ending.count)), "", "'" + ending, true))
                }
            }
            if entry.initialism {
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
                    guard entry.keys.contains(key) else { continue }
                    // A Russian case ending can distinguish an ordinary noun
                    // from a glossary homophone. Keep the audible inflection.
                    if !entry.initialism, !literalSuffix.isEmpty, prefix.isEmpty,
                       TranscriptTerms.isCommonRussianWord(lower), TranscriptTerms.isCommonRussianWord(literal) { continue }
                    // In a short name or two-letter code, folding vowels can
                    // erase the only distinction between an acronym and a word.
                    if key.count <= 3, !entry.initialism || entry.term.count <= 2 || entry.term.contains(where: \.isNumber),
                       !entry.pronunciations.contains(Self.sound(stem, phones: phones)) { continue }
                }
                if literal != entry.term.lowercased(), BackchannelLanguage.russianSpelling(ofFiller: source) != nil { continue }
                return (prefix, phoneticSuffix)
            }
        }
        return nil
    }

    private static let letterNames: [Character: String] = [
        "a":"эй", "b":"би", "c":"си", "d":"ди", "e":"и", "f":"эф", "g":"джи", "h":"эйч", "i":"ай",
        "j":"джей", "k":"кей", "l":"эл", "m":"эм", "n":"эн", "o":"оу", "p":"пи", "q":"кью", "r":"ар",
        "s":"эс", "t":"ти", "u":"ю", "v":"ви", "w":"даблъю", "x":"экс", "y":"вай", "z":"зед",
        "0":"зироу", "1":"уан", "2":"ту", "3":"три", "4":"фор", "5":"файв", "6":"сикс", "7":"севен", "8":"эйт", "9":"найн"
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

    private static func isInitialism(_ text: String) -> Bool {
        (2...6).contains(text.count) && text == text.uppercased() && text != text.lowercased()
            && text.allSatisfy { letterNames[$0.lowercased().first!] != nil }
    }
    private static let partExpression = try! NSRegularExpression(
        pattern: #"[A-Z]+(?![a-z])|[A-Z]?[a-z]+|[0-9]|[\p{L}&&[^A-Za-z]]+"#)
    private static func parts(_ text: String) -> [String] {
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
        var combos = [""]
        for part in tokenParts {
            let lower = part.lowercased()
            var options: [String] = []
            if part.count == 1, let letter = letterNames[lower.first!] {
                options = [letter]
            } else if isInitialism(part) {
                options = [lower.compactMap { letterNames[$0] }.joined()]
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
                if unique.count == 4 { break }
            }
            var next: [String] = []
            for prefix in combos {
                for option in unique {
                    next.append(prefix + option)
                    if next.count >= 12 { break }
                }
                if next.count >= 12 { break }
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
        return variants
    }
    private static func transliterate(_ text: String) -> String {
        guard text.utf8.contains(where: { (97...122).contains($0) }) else { return text }
        var value = text
        for (from, to) in [("tion", "шн"), ("sh", "ш"), ("ch", "ч"), ("ph", "ф"), ("th", "т"), ("qu", "к"),
                           ("ce", "се"), ("ci", "си"), ("cy", "си"), ("ck", "к")] {
            value = value.replacingOccurrences(of: from, with: to)
        }
        if value.hasSuffix("e") || value.hasSuffix("е"), value.unicodeScalars.contains(where: { (97...122).contains($0.value) }) { value.removeLast() }
        value = value.replacingOccurrences(of: "x", with: "кс")
        let letters = Dictionary(uniqueKeysWithValues: zip(Array("abcdefghijklmnopqrstuvwyz"), Array("абкдефгхийклмнопкрстуввиз")))
        return value.map { String(letters[$0] ?? $0) }.joined()
    }
    private static func key(_ sound: String) -> String {
        var value = sound.lowercased().replacingOccurrences(of: "ц", with: "тс")
        value = value.replacingOccurrences(of: "нтс", with: "нс")
        let chars = Array(value)
        let voiceless: Set<Character> = ["п", "т", "к", "с", "ш", "ф", "х", "ч", "щ"]
        var result = "", previousVowel = false
        for (i, character) in chars.enumerated() {
            if "ьъй'’ -".contains(character) { continue }
            let vowel = "аоыуэеиёюя".contains(character)
            if vowel {
                if !previousVowel { result += "эеиё".contains(character) ? "E" : "A" }
            } else {
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                let normalized: Character
                if character == "з" {
                    normalized = "с"
                } else if character == "в", let next, voiceless.contains(next) {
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
    private static let wordRegex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}]+)?"#)
    private static func words(_ text: String) -> [Word] {
        let ns = text as NSString
        return wordRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { Word(text: ns.substring(with: $0.range), range: $0.range) }
    }
    private static func joinable(_ source: String) -> Bool {
        source.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || "-'’".contains($0) }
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
}
