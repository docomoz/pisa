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
        let foldedLetters: String
        let soundKey: String
        let articulatoryKeys: [String]
        let twoConsonantSkeleton: String?
        let initialismKeys: Set<String>
        let isRussian: Bool
        let isNumericAcronym: Bool
        let eligibleForNearMiss: Bool
    }
    private let vocabulary: String
    let decodingVocabulary: String
    private let terms: [String]
    private let termVerificationInfo: [TermVerificationInfo]
    private let twoConsonantTermsBySkel: [String: [Int]]
    private let longArticulatoryInfosByFirst: [Character: [Int]]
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
    private let explicitInflectedTerms: Set<String>
    private let cyrillicFormsByFolded: [String: String]
    private let pronunciationsByTermFolded: [String: [String]]
    private let spelledInitialisms: [[String]: String]
    private let cyrillicInitialisms: [(term: String, latin: String)]
    private let nameInstrumentals: [String]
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
    private static let plainWordRegex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)

    static func expandSpokenCyrillicInitialisms(in text: String, excluding explicitTerms: Set<String> = [],
                                                allowSingleToken: Bool = false,
                                                allowLeadingUppercaseConsonant: Bool = false) -> String {
        let matches = plainWordRegex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        guard allowSingleToken || matches.count >= 2 else { return text }
        var result = text
        for (idx, match) in matches.enumerated().reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let token = String(result[range])
            let lower = token.lowercased()
            let isLeadingSingleUpper = allowLeadingUppercaseConsonant && idx == 0 && matches.count >= 2
                && token.count == 1 && token == token.uppercased() && token != token.lowercased()
            guard (isLeadingSingleUpper || (2...4).contains(lower.count)),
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
        var inflected = Set(terms.map { $0.lowercased().replacingOccurrences(of: "ё", with: "е") })
        var cyrillicByFolded: [String: String] = [:]
        var cyrillicSourceByFolded: [String: String] = [:]
        var ambiguousCyrillicFolded: Set<String> = []
        for term in terms {
            inflected.formUnion(RecognitionVocabulary.cyrillicInflectedForms(for: term))
            guard term.count >= 5, Self.isRussianWord(term), term != term.uppercased(),
                  !TechnologyVocabulary.requiresCompanyContext(term),
                  !TechnologyVocabulary.requiresNearbyContext(term) else { continue }
            let termFolded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            guard !TranscriptTerms.isCommonRussianWord(termFolded),
                  !TranscriptTerms.isKnownEntityForm(termFolded) else { continue }
            for inflection in RecognitionVocabulary.cyrillicInflections(of: term) {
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
            return TermVerificationInfo(
                term: term,
                lower: lower,
                foldedLetters: foldedLetters,
                soundKey: soundKey,
                articulatoryKeys: articulatoryKeys,
                twoConsonantSkeleton: twoConsonantSkel,
                initialismKeys: initKeys,
                isRussian: Self.isRussianWord(lower),
                isNumericAcronym: isNumericAcronym,
                eligibleForNearMiss: eligible && (isNumericAcronym || !initKeys.isEmpty || (hasCyrillic && foldedLetters.count >= 5) || soundKey.count >= 3)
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
            let decomposed = TermComponents(term: term)
            var vowelStemKeys: Set<String> = []
            if !initialism,
               !decomposed.isMultiComponent,
               decomposed.components.last?.kind != .initialism,
               let last = term.lowercased().last, "aeiouy".contains(last), term.count >= 4 {
                for k in keys where k.count >= 4 && (k.hasSuffix("A") || k.hasSuffix("E")) {
                    vowelStemKeys.insert(String(k.dropLast()))
                }
            }
            return Entry(term: term, keys: keys, vowelStemKeys: vowelStemKeys, pronunciations: Set(sounds),
                         initialism: initialism, cyrillicSpelling: spelling)
        }
        pronunciationsByTermFolded = Dictionary(
            self.entries.map { ($0.term.lowercased().replacingOccurrences(of: "ё", with: "е"), Array($0.pronunciations)) },
            uniquingKeysWith: { first, _ in first }
        )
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
        guard !entries.isEmpty || !cyrillicFormsByFolded.isEmpty || terms.contains(where: Self.isRussianWord) else {
            return technologyVocabulary.apply(to: original)
        }
        let ns = original as NSString
        let words = Self.words(original)
        let hasCyrillicWordInTurn = words.contains { Self.isRussianWord($0.text) }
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
                let spelled = count > 1 ? spelledInitialisms[span.map { $0.text.lowercased() }] : nil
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
                        if TermComponents(term: entry.term).isMultiComponent { return nil }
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
                    if count == 1, !entry.initialism, Self.isRussianWord(source) {
                        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                        // Russian function words and common short pronouns («тем», «сам»,
                        // «нет», «про», «под») must never be phonetically replaced by a
                        // non-initialism glossary term.
                        if AbbreviationFamilies.isRussianFunctionWord(foldedSource)
                            || Self.protectedShortRussianWords.contains(foldedSource) { return nil }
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
                let endsAtSentence = !right.isEmpty
                    && original.dropFirst(NSMaxRange(range)).trimmingCharacters(in: .whitespaces).first.map({ ".!?…".contains($0) }) == true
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
            let adjacent = terms.filter { RecognitionVocabulary.contains($0, in: original) }.prefix(7) // perf-checked: existing tech debt — shortened phrase finds adjacent terms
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
        RussianRecognition.numericRepairContext(in: original, vocabulary: vocabulary, expected: numericRepairForm)
    }

    func restoringNumericName(original: String, candidate: String) -> String? {
        RussianRecognition.restoringNumericName(original: original, candidate: apply(to: candidate),
                                                  vocabulary: vocabulary, expected: numericRepairForm)
    }

    private func numericRepairForm(_ source: String) -> String? {
        guard Self.isRussianWord(source), apply(to: source) == source,
              !terms.contains(where: { RecognitionVocabulary.contains($0, in: source) }), // perf-checked: existing tech debt — suggestion checks source against active terms
              let suggestion = numericSuggestion(source), promptHypothesis(source) == suggestion,
              let apostrophe = suggestion.firstIndex(of: "'") else { return nil }
        let term = String(suggestion[..<apostrophe])
        let ending = String(suggestion[suggestion.index(after: apostrophe)...]).lowercased()
        let acronym = String(term.drop(while: \.isNumber)).lowercased().replacingOccurrences(of: "ё", with: "е")
        let lower = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !ending.isEmpty, lower.hasSuffix(acronym + ending),
              !terms.contains(where: { $0 != term && RecognitionVocabulary.contains($0, in: suggestion) }) else { return nil } // perf-checked: existing tech debt — suggestion checks competing terms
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
        for term in terms where observed.contains(where: { RecognitionVocabulary.contains(term, in: $0) }) { // perf-checked: existing tech debt — prompt shortlist scans observations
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
                let rawWords = texts.flatMap { Self.words($0).map(\.text) }
                var rawTwoWordSpans: [String] = []
                var rawSpans: [String] = []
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
                            if Self.joinable(spanText) {
                                rawSpans.append(spanText)
                                if width == 2 { rawTwoWordSpans.append(spanText) }
                            } else if width == 2,
                                      spanText.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-.'’".contains($0) }) {
                                rawTwoWordSpans.append(spanText)
                            }
                        }
                    }
                }

                let numericCandidates = rawWords.filter { $0.first?.isNumber == true }
                    + rawTwoWordSpans.filter { $0.first?.isNumber == true }

                var candidateInitialismKeys: [(span: String, key: String)] = []
                for word in rawWords {
                    let folded = word.lowercased().replacingOccurrences(of: "ё", with: "е")
                    guard !AbbreviationFamilies.isRussianFunctionWord(folded),
                          !TranscriptTerms.isCommonRussianWord(folded) else { continue }
                    let k = Self.key(Self.sound(word, phones: phones))
                    if k.count >= 3 { candidateInitialismKeys.append((word, k)) }
                    if Self.isRussianWord(folded) {
                        let expanded = Self.expandSpokenCyrillicInitialisms(
                            in: word, excluding: explicitTerms, allowSingleToken: true
                        )
                        if expanded != word {
                            let ek = Self.key(Self.sound(expanded, phones: phones))
                            if ek.count >= 3 { candidateInitialismKeys.append((word, ek)) }
                        }
                    }
                }
                for spanText in rawSpans {
                    let foldedSpan = spanText.lowercased().replacingOccurrences(of: "ё", with: "е")
                    let k = Self.key(Self.sound(foldedSpan, phones: phones))
                    if k.count >= 3 { candidateInitialismKeys.append((spanText, k)) }
                    let expanded = Self.expandSpokenCyrillicInitialisms(in: spanText, excluding: explicitTerms)
                    if expanded != spanText {
                        let ek = Self.key(Self.sound(expanded.lowercased().replacingOccurrences(of: "ё", with: "е"), phones: phones))
                        if ek.count >= 3 { candidateInitialismKeys.append((spanText, ek)) }
                    }
                }

                let candidateFoldedSpans: [(span: String, foldedLetters: String)] = (rawWords + rawTwoWordSpans).compactMap { spanText in
                    let folded = String(spanText.lowercased().replacingOccurrences(of: "ё", with: "е").filter { $0.isLetter || $0.isNumber })
                    guard folded.count >= 5, folded.contains(where: \.isLetter) else { return nil }
                    return (spanText, folded)
                }

                let candidateWords = rawWords.map { (span: $0, folded: $0.lowercased().replacingOccurrences(of: "ё", with: "е")) }
                    .filter { $0.folded.count >= 4 }
                var candidateKeySpans: [(span: String, key: String)] = candidateWords.compactMap { item in
                    let k = Self.key(Self.sound(item.folded, phones: phones))
                    return k.count >= 3 ? (item.span, k) : nil
                }
                for spanText in rawSpans where spanText.filter(\.isLetter).count >= 5 {
                    let spanKey = Self.key(Self.sound(spanText.lowercased().replacingOccurrences(of: "ё", with: "е"), phones: phones))
                    if spanKey.count >= 4 {
                        candidateKeySpans.append((spanText, spanKey))
                    }
                }
                var candidateTwoConsonantBySkel: [String: [String]] = [:]
                for item in candidateWords where item.folded.count >= 5 && Self.isRussianWord(item.folded)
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
                    var compatibilityCache: [String: Bool] = [:]
                    func isCompatible(_ span: String) -> Bool {
                        if let cached = compatibilityCache[span] { return cached }
                        let ok = isVerificationSpanCompatible(span, for: info.term)
                        compatibilityCache[span] = ok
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
                            isCompatible($0)
                                && AbbreviationFamilies.isNumericAcronymNearMiss($0, of: form, allowEndingMismatch: true)
                        }) {
                            record(0)
                        }
                    }

                    if !info.initialismKeys.isEmpty {
                        for item in candidateInitialismKeys {
                            guard isCompatible(item.span) else { continue }
                            let key = item.key
                            if info.initialismKeys.contains(key) {
                                record(0)
                                break
                            }
                            for target in info.initialismKeys where min(key.count, target.count) >= 5
                                && abs(key.count - target.count) <= 1 && key.first == target.first {
                                if Self.distance(key, target) == 1 {
                                    record(1)
                                }
                            }
                        }
                    }

                    if info.foldedLetters.count >= 5,
                       info.foldedLetters.unicodeScalars.contains(where: { (0x430...0x44f).contains($0.value) }) {
                        for item in candidateFoldedSpans {
                            guard isCompatible(item.span) else { continue }
                            let candidate = item.foldedLetters
                            if candidate == info.foldedLetters {
                                record(0)
                                break
                            }
                            if candidate.hasPrefix(info.foldedLetters) || info.foldedLetters.hasPrefix(candidate) {
                                let diff = abs(candidate.count - info.foldedLetters.count)
                                if diff <= 2 { record(diff) }
                            }
                            let minLen = min(candidate.count, info.foldedLetters.count)
                            let maxDist = minLen >= 7 ? 2 : 1
                            if abs(candidate.count - info.foldedLetters.count) <= maxDist {
                                let dist = Self.distance(candidate, info.foldedLetters)
                                if dist <= maxDist { record(dist) }
                            }
                        }
                    }

                    if info.soundKey.count >= 3 {
                        let maxDist = info.soundKey.count >= 6 ? 2 : 1
                        for item in candidateWords {
                            guard isCompatible(item.span) else { continue }
                            let word = item.folded
                            if word.count >= 5 && (info.lower.hasPrefix(word) || word.hasPrefix(info.lower)) {
                                let diff = abs(word.count - info.lower.count)
                                record(min(2, max(1, diff)))
                            } else if info.isRussian && Self.isRussianWord(word) && abs(word.count - info.lower.count) <= 2 {
                                let dist = Self.distance(word, info.lower)
                                if dist <= 2 { record(dist) }
                            }
                        }
                        for item in candidateKeySpans {
                            guard isCompatible(item.span) else { continue }
                            let key = item.key
                            if abs(key.count - info.soundKey.count) <= maxDist {
                                let dist = Self.distance(key, info.soundKey)
                                if dist <= maxDist { record(dist) }
                            }
                            if bestScore == nil, key.count >= 8, !info.articulatoryKeys.isEmpty {
                                for targetKey in info.articulatoryKeys where targetKey.count >= 8 {
                                    if Self.articulatoryKeyDistance(key, targetKey) <= 2.0 {
                                        record(2)
                                        break
                                    }
                                }
                            }
                        }
                    }

                    if let skel = info.twoConsonantSkeleton, let matches = candidateTwoConsonantBySkel[skel] {
                        for span in matches where isCompatible(span)
                            && RecognitionContext.isTwoConsonantCyrillicNearMiss(span, term: info.term) {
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

    func hasUnresolvedNearMiss(in text: String, acoustic: String) -> Bool {
        if !promptAssessment(canonical: text).cyrillicSites.isEmpty { return true }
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
                        if isVerificationSpanCompatible(word, for: term),
                           RecognitionContext.isTwoConsonantCyrillicNearMiss(word, term: term) {
                            return true
                        }
                    }
                }
            }
            if !longArticulatoryInfosByFirst.isEmpty, index + 1 < tokens.count {
                let nextWord = tokens[index + 1].text
                let nextFolded = nextWord.lowercased().replacingOccurrences(of: "ё", with: "е")
                let span = word + " " + nextWord
                let spanFolded = folded + " " + nextFolded
                guard !explicitTerms.contains(span.lowercased()),
                      !explicitTerms.contains(spanFolded),
                      !AbbreviationFamilies.isRussianFunctionWord(folded),
                      !AbbreviationFamilies.isRussianFunctionWord(nextFolded),
                      (!TranscriptTerms.isCommonRussianWord(folded) || !TranscriptTerms.isCommonRussianWord(nextFolded)),
                      span.filter(\.isLetter).count >= 7 else { continue }
                for key in Self.articulatorySoundKeys(for: span, phones: phones) where key.count >= 8 {
                    guard let first = key.first, let indices = longArticulatoryInfosByFirst[first] else { continue }
                    for idx in indices {
                        let info = termVerificationInfo[idx]
                        if !RecognitionVocabulary.contains(info.term, in: text, foldedText: foldedText), // perf-checked: O(1) bucket hit per OOV span
                           isVerificationSpanCompatible(span, for: info.term),
                           info.articulatoryKeys.contains(where: { $0.count >= 8 && Self.articulatoryKeyDistance(key, $0) <= 2.0 }) {
                            return true
                        }
                    }
                }
            }
        }
        return false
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
            let foldedWord = spanWords[0].text.lowercased().replacingOccurrences(of: "ё", with: "е")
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
                if Self.hasGluedLeadingHyphen(before: range, in: normalized) { continue }
                if count == 1, let suggestion = cyrillicSuggestion(source, presentTerms: presentTerms) {
                    cyrillicSites.append(range)
                    found = (range, suggestion, count); break
                }
                guard source.filter(\.isLetter).count >= 6 else { continue }
                if source.contains("&") {
                    guard count > 1, source.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-‐‑'’&".contains($0) }),
                          let span = Range(range, in: normalized) else { continue }
                    let surrounding = String(normalized[..<span.lowerBound].reversed().prefix { !$0.isWhitespace }.reversed())
                        + source + String(normalized[span.upperBound...].prefix { !$0.isWhitespace })
                    guard !surrounding.contains(where: { ":/\\@=_`\"«»“”".contains($0) }) else { continue }
                } else if !Self.joinable(source) { continue }
                if count > 1, Self.isStandaloneBoundaryWord(words[index].text) || Self.isStandaloneBoundaryWord(words[index + count - 1].text) {
                    if count == 2, !source.contains(where: \.isNewline),
                       let splitJoin = cyrillicSplitFunctionWordMatch(words[index].text, words[index + 1].text) {
                        cyrillicSites.append(range)
                        found = (range, splitJoin, count); break
                    }
                    continue
                }
                if count == 2, !source.contains(where: \.isNewline),
                   let suggestion = cyrillicJoinedSuggestion(words[index].text, words[index + 1].text, presentTerms: presentTerms) {
                    cyrillicSites.append(range)
                    found = (range, suggestion, count); break
                }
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
        guard !activeTerms.contains(where: { RecognitionVocabulary.contains($0, in: source) }) else { return nil } // perf-checked: existing tech debt — local spelling checks active terms
        if source.first?.isNumber == true {
            let endings = [""] + AbbreviationFamilies.endings
            var numericMatches: [String] = []
            for term in terms where RecognitionVocabulary.numericForms(for: term) != nil {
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
        if source.count >= 4, source != source.uppercased(),
           !explicitTerms.contains(lower), !explicitTerms.contains(folded),
           !explicitInflectedTerms.contains(folded),
           !TranscriptTerms.isCommonRussianWord(folded),
           !TranscriptTerms.isKnownEntityForm(folded),
           !TranscriptTerms.hasRussianSurnameEnding(folded),
           !AbbreviationFamilies.isRussianFunctionWord(folded) {
            let vowelSet = Set("еиэао")
            var candidates: [(term: String, replacement: String, distance: Int)] = []
            for term in terms {
                guard term.count >= 4, Self.isRussianWord(term), term != term.uppercased(),
                      !TechnologyVocabulary.requiresCompanyContext(term),
                      !TechnologyVocabulary.requiresNearbyContext(term),
                      !TechnologyVocabulary.matchesIndependentCatalogForm(folded, excluding: term),
                      TermComponents.spanConfirmsAddedComponents(sourceSpan: source, term: term),
                      term.filter(Self.isCyrillicConsonant).count >= 3 else { continue }
                let termFolded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
                guard !TranscriptTerms.isCommonRussianWord(termFolded),
                      !TranscriptTerms.isKnownEntityForm(termFolded) else { continue }
                let allowExtendedCustom = term.count >= 5 && source.count >= 5
                for inflection in RecognitionVocabulary.cyrillicInflections(of: term) {
                    let infFolded = inflection.lowercased().replacingOccurrences(of: "ё", with: "е")
                    if infFolded.count == folded.count {
                        let diffs = zip(infFolded, folded).filter { $0.0 != $0.1 }
                        if diffs.count == 1, let diff = diffs.first {
                            if vowelSet.contains(diff.0) && vowelSet.contains(diff.1) {
                                candidates.append((term, Self.matchingSentenceCase(inflection, for: source), 1))
                            } else if allowExtendedCustom && Self.isVoicingPair(diff.0, diff.1) {
                                candidates.append((term, Self.matchingSentenceCase(inflection, for: source), 1))
                            }
                        }
                    } else if allowExtendedCustom,
                              abs(infFolded.count - folded.count) == 1,
                              min(infFolded.count, folded.count) >= 5,
                              let infFirst = infFolded.first, let srcFirst = folded.first,
                              infFirst == srcFirst || Self.isVoicingPair(infFirst, srcFirst),
                              Self.sharedConsonantCount(infFolded, folded) >= 3,
                              Self.distance(infFolded, folded) == 1 {
                        candidates.append((term, Self.matchingSentenceCase(inflection, for: source), 1))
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

    private func cyrillicJoinedSuggestion(_ firstWord: String, _ secondWord: String, presentTerms: [String]? = nil) -> String? {
        if let splitJoin = cyrillicSplitFunctionWordMatch(firstWord, secondWord) {
            return splitJoin
        }
        guard Self.isRussianWord(firstWord), Self.isRussianWord(secondWord),
              !(firstWord.count >= 2 && firstWord == firstWord.uppercased()),
              !(secondWord.count >= 2 && secondWord == secondWord.uppercased()) else { return nil }
        let firstFolded = firstWord.lowercased().replacingOccurrences(of: "ё", with: "е")
        let secondFolded = secondWord.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !Self.standaloneWords.contains(firstFolded),
              !Self.standaloneWords.contains(secondFolded),
              !AbbreviationFamilies.isRussianFunctionWord(firstFolded),
              !AbbreviationFamilies.isRussianFunctionWord(secondFolded) else { return nil }
        let activeTerms = presentTerms ?? terms
        let spaced = firstWord + " " + secondWord
        guard !activeTerms.contains(where: { RecognitionVocabulary.contains($0, in: spaced) }) else { return nil } // perf-checked: existing tech debt — joined spelling checks active terms
        let joined = firstWord + secondWord
        let joinedFolded = firstFolded + secondFolded
        guard joinedFolded.count >= 6,
              !explicitTerms.contains(joined.lowercased()), !explicitTerms.contains(joinedFolded),
              !explicitInflectedTerms.contains(joinedFolded),
              !TranscriptTerms.isCommonRussianWord(joinedFolded),
              !TranscriptTerms.isKnownEntityForm(joinedFolded),
              !TranscriptTerms.hasRussianSurnameEnding(joinedFolded) else { return nil }

        var candidates: [(term: String, replacement: String, distance: Int)] = []
        for term in terms {
            guard term.count >= 5, Self.isRussianWord(term), term != term.uppercased(),
                  !TechnologyVocabulary.requiresCompanyContext(term),
                  !TechnologyVocabulary.requiresNearbyContext(term),
                  !TechnologyVocabulary.matchesIndependentCatalogForm(joinedFolded, excluding: term),
                  TermComponents.spanConfirmsAddedComponents(sourceSpan: spaced, term: term),
                  term.filter(Self.isCyrillicConsonant).count >= 3 else { continue }
            let termFolded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            guard !TranscriptTerms.isCommonRussianWord(termFolded),
                  !TranscriptTerms.isKnownEntityForm(termFolded) else { continue }
            for inflection in RecognitionVocabulary.cyrillicInflections(of: term) {
                let infFolded = inflection.lowercased().replacingOccurrences(of: "ё", with: "е")
                guard abs(infFolded.count - joinedFolded.count) <= 1,
                      min(infFolded.count, joinedFolded.count) >= 5 else { continue }
                let dist = Self.distance(infFolded, joinedFolded)
                guard dist <= 1 else { continue }
                if dist == 1 {
                    guard let infFirst = infFolded.first, let srcFirst = joinedFolded.first,
                          infFirst == srcFirst || Self.isVoicingPair(infFirst, srcFirst),
                          Self.sharedConsonantCount(infFolded, joinedFolded) >= 3 else { continue }
                }
                candidates.append((term, Self.matchingSentenceCase(inflection, for: firstWord), dist))
            }
        }
        guard let best = candidates.map(\.distance).min() else { return nil }
        let winners = candidates.filter { $0.distance == best }
        guard Set(winners.map(\.term)).count == 1, Set(winners.map(\.replacement)).count == 1 else { return nil }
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
        guard Self.isRussianWord(lower) else { return nil }
        var candidates: [(term: String, ending: String, distance: Int)] = []
        for term in terms {
            guard let forms = RecognitionVocabulary.numericForms(for: term) else { continue }
            let digits = String(term.prefix(while: \.isNumber))
            let acronymAliases = AbbreviationFamilies.aliases(for: term)
                .map { String($0.dropFirst(digits.count)).lowercased().replacingOccurrences(of: "ё", with: "е") }
                .filter { Self.isRussianWord($0) }
            let candidateEndings = explicitEnding.map { [$0] } ?? ([""] + AbbreviationFamilies.caseEndings)
            for acronym in acronymAliases {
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

    private func suggestion(_ source: String, presentTerms: [String]? = nil) -> String? {
        let activeTerms = presentTerms ?? terms
        guard !activeTerms.contains(where: { RecognitionVocabulary.contains($0, in: source) }) else { return nil } // perf-checked: existing tech debt — joined candidate checks source terms
        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        if Self.isRussianWord(source) {
            if explicitInflectedTerms.contains(foldedSource)
                || TranscriptTerms.isCommonRussianWord(foldedSource)
                || AbbreviationFamilies.isRussianFunctionWord(foldedSource)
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
        for (prefix, key) in formKeys {
            guard let first = key.first, let bucket = nonInitialismByFirstKeyChar[first] else { continue }
            for entryIndex in bucket {
                let entry = entries[entryIndex]
                if source.contains("&"), entry.term.split(whereSeparator: \.isWhitespace).count < 2 { continue }
                if sourceWords.count == 1,
                   isExplicitFormOfAnotherTerm(foldedSource, excluding: entry.term)
                    || TechnologyVocabulary.matchesIndependentCatalogForm(foldedSource, excluding: entry.term) {
                    continue
                }
                guard TermComponents.spanConfirmsAddedComponents(
                    sourceSpan: source,
                    term: entry.term,
                    spokenAliases: Array(entry.pronunciations)
                ) else { continue }
                for target in entry.keys where min(key.count, target.count) >= 5 && key.first == target.first {
                    let distance = Self.distance(key, target)
                    let limit = (latin || isNonDictCyrillic) && min(key.count, target.count) >= 6 ? 2 : 1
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
            if Self.hasUppercaseWordPart(variant) {
                for wordKey in Self.wordSoundKeys(for: variant, phones: phones) {
                    if let list = entriesByKey[wordKey] {
                        for idx in list where !entries[idx].initialism && seen.insert(idx).inserted {
                            result.append(idx)
                        }
                    }
                }
            }
        }
        return result
    }

    private func matched(_ source: String, entry: Entry, soundKey: (String) -> String, allowLeadingConsonant: Bool = false) -> (prefix: String, suffix: String)? {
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
            var stems: [(text: String, phoneticSuffix: String, literalSuffix: String, vowelStem: Bool)] = [(variant, "", "", false)]
            for ending in AbbreviationFamilies.caseEndings where lower.hasSuffix(ending) {
                let dropped = String(variant.dropLast(ending.count))
                guard (dropped.split(whereSeparator: \.isWhitespace).last?.count ?? 0) >= 2 else { continue }
                stems.append((dropped, entry.initialism ? "'" + ending : "", "'" + ending, false))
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
                if !entry.initialism {
                    let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                    let foldedLiteral = literal.replacingOccurrences(of: "ё", with: "е")
                    if !source.contains(where: \.isWhitespace) {
                        if isExplicitFormOfAnotherTerm(foldedSource, excluding: entry.term)
                            || isExplicitFormOfAnotherTerm(foldedLiteral, excluding: entry.term) {
                            return nil
                        }
                        if TechnologyVocabulary.matchesIndependentCatalogForm(foldedSource, excluding: entry.term) {
                            return nil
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
                    if directKeyMatch, key.count <= 3, !entry.initialism || entry.term.count <= 2 || entry.term.contains(where: \.isNumber),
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
    static func phoneticVariants(for word: String) -> [String] {
        soundVariants(word) { bundledPhones?.pronunciations(for: $0) }
    }
    static func phoneticKey(_ sound: String) -> String {
        key(sound)
    }
    static func transliterate(_ text: String) -> String {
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
        value = value.replacingOccurrences(of: "дз", with: "тс")
        value = value.replacingOccurrences(of: "дс", with: "тс")
        let chars = Array(value)
        let voiceless: Set<Character> = ["п", "т", "к", "с", "ш", "ф", "х", "ч", "щ"]
        var result = "", previousVowel = false
        for (i, character) in chars.enumerated() {
            if "ьъй'’ -‐‑".contains(character) { continue }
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
        source.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || "-‐‑'’".contains($0) }
    }
    private static func hasGluedLeadingHyphen(before range: NSRange, in text: String) -> Bool {
        guard let stringRange = Range(range, in: text),
              stringRange.lowerBound > text.startIndex else { return false }
        let hyphenIndex = text.index(before: stringRange.lowerBound)
        guard AbbreviationFamilies.hyphens.contains(text[hyphenIndex]),
              hyphenIndex > text.startIndex else { return false }
        let beforeHyphen = text[text.index(before: hyphenIndex)]
        return beforeHyphen.isLetter || beforeHyphen.isNumber
    }
    private static func isStandaloneBoundaryWord(_ word: String) -> Bool {
        let folded = word.lowercased().replacingOccurrences(of: "ё", with: "е")
        return standaloneWords.contains(folded) || AbbreviationFamilies.isRussianFunctionWord(folded)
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
            guard lower.allSatisfy({ Self.cyrillicConsonantLetterNames[$0] != nil }),
                  !explicitTerms.contains(lower),
                  !Self.nonInitialismCyrillicContractions.contains(lower),
                  !TechnologyVocabulary.isCuratedTerm(text),
                  !TechnologyVocabulary.isCuratedTerm(text.uppercased()) else { return false }
            if text.count >= 2 && text == text.uppercased() && text != text.lowercased() && atSentenceStart {
                return false
            }
        }
        return true
    }

    private func articulatoryMatch(span: ArraySlice<Word>, source: String, hasCyrillicWordInTurn: Bool,
                                   soundKey: (String) -> String) -> String? {
        let spanWords = Array(span)
        guard spanWords.count == 1 || spanWords.count == 2 else { return nil }

        let allCyrillic = spanWords.allSatisfy { Self.isRussianWord($0.text) }
        let allLatin = spanWords.allSatisfy { word in
            !word.text.isEmpty && word.text.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
        }
        let isMixedCyrillicLatinSingleToken: Bool
        if spanWords.count == 1 && !allCyrillic && !allLatin {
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
        guard source.filter(\.isLetter).count >= (isMixedCyrillicLatinSingleToken ? 6 : 7) else { return nil }
        guard allCyrillic || isMixedCyrillicLatinSingleToken || (allLatin && spanWords.count == 2 && hasCyrillicWordInTurn) else { return nil }

        let foldedSource = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !explicitTerms.contains(source.lowercased()),
              !explicitTerms.contains(foldedSource),
              !explicitInflectedTerms.contains(foldedSource) else { return nil }
        if allCyrillic {
            for word in spanWords {
                let folded = word.text.lowercased().replacingOccurrences(of: "ё", with: "е")
                if spanWords.count == 1 && explicitInflectedTerms.contains(folded) { return nil }
                guard !TranscriptTerms.isCommonRussianWord(folded),
                      !TranscriptTerms.isKnownEntityForm(folded),
                      !TranscriptTerms.hasRussianSurnameEnding(folded),
                      !AbbreviationFamilies.isRussianFunctionWord(folded),
                      !Self.protectedShortRussianWords.contains(folded) else { return nil }
            }
        }

        var stems = [source]
        if allCyrillic && spanWords.count == 1 {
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

        let pool = entries.filter { !$0.initialism }
        guard !pool.isEmpty else { return nil }

        var distancesByTerm: [String: Double] = [:]
        for entry in pool {
            if spanWords.count == 1,
               TechnologyVocabulary.matchesIndependentCatalogForm(foldedSource, excluding: entry.term) {
                continue
            }
            guard TermComponents.spanConfirmsAddedComponents(
                sourceSpan: source,
                term: entry.term,
                spokenAliases: Array(entry.pronunciations)
            ) else { continue }
            var bestForEntry = Double.infinity
            for srcKey in sourceKeys {
                for targetKey in entry.keys where targetKey.count >= 6 {
                    let dist = Self.articulatoryKeyDistance(srcKey, targetKey)
                    if dist < bestForEntry { bestForEntry = dist }
                }
            }
            if bestForEntry.isFinite {
                distancesByTerm[entry.term] = min(distancesByTerm[entry.term] ?? .infinity, bestForEntry)
            }
        }

        let sorted = distancesByTerm.sorted { $0.value < $1.value }
        guard let winner = sorted.first, winner.value <= 1.0 else { return nil }
        let secondDistance = sorted.dropFirst().first?.value ?? .infinity
        guard (secondDistance - winner.value) >= 0.5 else { return nil }
        return winner.key
    }

    private func cyrillicFuzzyMatch(word: String, range: NSRange, in original: String, atSentenceStart: Bool) -> String? {
        guard Self.isRussianWord(word), word != word.uppercased(), word.count >= 3 else { return nil }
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
        for term in terms {
            guard term.count >= 4, Self.isRussianWord(term), term != term.uppercased(),
                  !TechnologyVocabulary.requiresCompanyContext(term),
                  !TechnologyVocabulary.requiresNearbyContext(term),
                  !TechnologyVocabulary.matchesIndependentCatalogForm(folded, excluding: term),
                  TermComponents.spanConfirmsAddedComponents(sourceSpan: word, term: term),
                  let (termStem, endings) = RecognitionVocabulary.cyrillicForm(term) else { continue }
            let consonants = term.filter { !Self.russianVowels.contains($0.lowercased().first ?? $0) }
            guard consonants.count >= 3 else { continue }
            let tBase = termStem.lowercased().replacingOccurrences(of: "ё", with: "е")

            let inflections = RecognitionVocabulary.cyrillicInflections(of: term)
            let isOrdinaryTerm = inflections.contains { inf in
                let infFolded = inf.lowercased().replacingOccurrences(of: "ё", with: "е")
                return TranscriptTerms.isCommonRussianWord(infFolded) || TranscriptTerms.isKnownEntityForm(infFolded)
            }

            for ending in endings {
                guard (ending.isEmpty || folded.hasSuffix(ending)) && folded.count > ending.count else { continue }
                let wBase = ending.isEmpty ? folded : String(folded.dropLast(ending.count))
                var matched = false
                let allowVowelDrop = !(isBeforePeriod && word == word.lowercased() && ending.isEmpty)
                if allowVowelDrop, !wBase.contains(where: Self.russianVowels.contains), wBase.count >= 3,
                   tBase.count == wBase.count + 1 {
                    let tChars = Array(tBase)
                    for idx in tChars.indices where Self.russianVowels.contains(tChars[idx]) {
                        let dropped = String(tChars[..<idx] + tChars[(idx + 1)...])
                        if dropped == wBase {
                            matched = true
                            break
                        }
                    }
                }
                if !matched, term.count >= 5, !isOrdinaryTerm, wBase.count == tBase.count {
                    let diffs = zip(wBase, tBase).filter { $0.0 != $0.1 }
                    if diffs.count == 1, let diff = diffs.first,
                       (diff.0 == "а" && diff.1 == "о") || (diff.0 == "о" && diff.1 == "а") {
                        matched = true
                    }
                }
                if matched {
                    var replacement = termStem + ending
                    if replacement.first?.isLowercase == true, atSentenceStart, word.first?.isUppercase == true {
                        replacement = replacement.prefix(1).uppercased() + replacement.dropFirst()
                    }
                    matches.append((term, replacement))
                }
            }
        }
        guard Set(matches.map(\.term)).count == 1, Set(matches.map(\.replacement)).count == 1 else { return nil }
        return matches.first?.replacement
    }
}
