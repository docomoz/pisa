import Foundation

/// Shared spelling families. A suffix is evidence already present in a token,
/// never a grammatical prediction. Explicit dictionary entries win over aliases.
struct AbbreviationFamilies: Sendable {
    struct Form: Equatable, Sendable {
        let base: String
        let ending: String
        var text: String {
            guard !ending.isEmpty else { return base }
            if AbbreviationFamilies.isIndeclinableCyrillicAcronym(base),
               AbbreviationFamilies.isCaseEnding(ending) {
                return base
            }
            return base + "'" + ending
        }
    }

    static let caseEndings = ["ами", "ями", "ого", "ому", "ов", "ом", "ем", "ам", "ах", "ям", "ях", "а", "у", "е", "ы", "и"]
    private static let hardAdjectiveEndings = ["ый", "ая", "ое", "ые", "ого", "ой", "ому", "ым", "ую", "ою", "ом", "ых", "ыми"]
    private static let velarAdjectiveEndings = ["ий", "ая", "ое", "ие", "ого", "ой", "ому", "им", "ую", "ою", "ом", "их", "ими"]
    static let adjectiveSuffixes = ["ов", "ев"].flatMap { stem in hardAdjectiveEndings.map { stem + $0 } }
        + ["овск", "евск", "ск"].flatMap { stem in velarAdjectiveEndings.map { stem + $0 } }
    static let diminutiveEndings = ["ками", "кой", "кою", "ках", "кам", "ка", "ку", "ке", "ки", "ок",
                                    "шками", "шкой", "шкою", "шкам", "шках", "шек", "шка", "шки", "шку", "шке"]
    static let derivedEndings = diminutiveEndings
        + ["ник", "шник"].flatMap { stem in ["", "а", "у", "ом", "е", "и", "ов", "ам", "ами", "ах"].map { stem + $0 } }
        + ["ниц", "шниц"].flatMap { stem in ["", "а", "ы", "е", "у", "ей", "ею", "ам", "ами", "ах"].map { stem + $0 } }
        + adjectiveSuffixes
    static let endings = (caseEndings + derivedEndings).sorted { $0.count > $1.count }
    static let promptEndings = ["а", "ом", "е", "у"]
    private static let latinEndings = ["a": "а", "u": "у", "om": "ом", "e": "е"]
    static let hyphens = "-‐‑"
    private static let apostrophes = "'’"
    private static let derivedEndingSet = Set(derivedEndings)
    private static let caseEndingSet = Set(caseEndings)
    private static let cyrillicUppercaseVowels: Set<Character> = Set("АЕЁИОУЫЭЮЯ")
    private static let derivedEndingsByLastLetter = Dictionary(
        grouping: derivedEndings.sorted { $0.count > $1.count }, by: \.last
    )
    private static let endingSet = Set(endings)
    private static let endingsByLastLetter = Dictionary(grouping: endings, by: \.last)
    private static let token = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’\-‐‑][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*"#)
    private static let russianFunctionWords: Set<String> = [
        "а", "без", "близ", "будто", "бы", "в", "вблизи", "ввиду", "вдоль",
        "взамен", "вместо", "вне", "внутри", "во", "вокруг", "вопреки",
        "вроде", "вслед", "да", "дабы", "даже", "для", "до", "едва", "если",
        "же", "за", "зато", "и", "ибо", "из", "или", "как", "к", "ко",
        "кроме", "ли", "либо", "лишь", "меж", "между", "мимо", "на", "над",
        "не", "ни", "но", "о", "об", "обо", "около", "от", "ото", "перед",
        "по", "под", "подо", "пока", "помимо", "после", "при", "про", "против",
        "пусть", "ради", "разве", "с", "сверх", "сквозь", "словно", "со",
        "согласно", "среди", "так", "типа", "то", "у", "уж", "хоть", "хотя",
        "через", "чем", "что", "чтобы"
    ]
    private static let russianNumeralHomographs: Set<String> = [
        "сто", "два", "три", "пять", "семь"
    ]
    private struct Entry: Sendable {
        let base: String
        let aliases: [String]
    }
    private var entriesByAliasKey: [String: [Entry]] = [:]
    private var seenBases: Set<String> = []
    private var explicit: [String: String] = [:]

    init(_ vocabulary: String) {
        let terms = vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        for term in terms {
            append(term)
        }
    }

    mutating func append(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let explicitKey = Self.key(trimmed)
        if explicit[explicitKey] == nil {
            explicit[explicitKey] = trimmed
        }
        if Self.isBase(trimmed), seenBases.insert(trimmed).inserted {
            let entry = Entry(base: trimmed, aliases: Self.aliases(for: trimmed))
            for alias in entry.aliases {
                entriesByAliasKey[Self.key(alias), default: []].append(entry)
            }
        }
    }

    static func isBase(_ term: String) -> Bool {
        let letters = term.filter(\.isLetter)
        guard (2...12).contains(letters.count), term.count <= 20 else { return false }
        if term.contains(where: hyphens.contains) {
            let parts = term.split(whereSeparator: hyphens.contains)
            guard parts.count == 2,
                  !term.first.map(hyphens.contains)!, !term.last.map(hyphens.contains)!,
                  term.filter(hyphens.contains).count == 1,
                  parts.allSatisfy({ part in
                      !part.isEmpty && part.allSatisfy { character in
                          character.isLetter && character.isUppercase && character.unicodeScalars.allSatisfy {
                              (65...90).contains($0.value) || (0x410...0x42f).contains($0.value) || $0.value == 0x401
                          }
                      }
                  }) else { return false }
            return true
        }
        return term.allSatisfy { character in
            (character.isASCII && character.isNumber) || (character.isLetter && character.isUppercase && character.unicodeScalars.allSatisfy {
                (65...90).contains($0.value) || (0x410...0x42f).contains($0.value) || $0.value == 0x401
            })
        }
    }

    static func key(_ text: String) -> String {
        let lower = text.lowercased()
        return lower.contains("’") ? lower.replacingOccurrences(of: "’", with: "'") : lower
    }

    static func isCaseEnding(_ ending: String) -> Bool {
        caseEndingSet.contains(ending.lowercased())
    }

    static func isIndeclinableCyrillicAcronym(_ base: String) -> Bool {
        guard isBase(base), base.filter(\.isLetter).count >= 2 else { return false }
        var hasCyrillic = false
        for scalar in base.unicodeScalars {
            if (65...90).contains(scalar.value) { return false }
            if (0x410...0x42F).contains(scalar.value) || scalar.value == 0x401 {
                hasCyrillic = true
            }
        }
        guard hasCyrillic, let last = base.last else { return false }
        return cyrillicUppercaseVowels.contains(last)
    }

    static func isRussianFunctionWord(_ token: String) -> Bool {
        russianFunctionWords.contains(token.lowercased())
    }

    static func isRussianNumeralHomograph(_ token: String) -> Bool {
        russianNumeralHomographs.contains(token.lowercased())
    }

    /// A known base such as ПО needs explicit acronym casing because
    /// its lowercase and sentence-case spellings are ordinary Russian.
    private static func matchesBaseCasing(_ source: String, as base: String) -> Bool {
        source == base || (!isRussianFunctionWord(base) && !isRussianNumeralHomograph(base))
    }

    static func ending(_ raw: String, numeric: Bool, separator: Character? = nil) -> String? {
        let lower = raw.lowercased()
        if let separator, hyphens.contains(separator) { return derivedEndingSet.contains(lower) ? lower : nil }
        if endingSet.contains(lower) { return lower }
        return numeric ? latinEndings[lower] : nil
    }

    static let hyphenatedEndingPattern = "[-‐‑](?:" + derivedEndings.joined(separator: "|") + ")"
    private static let russianWrittenEndings = makeWrittenEndingPattern(endings)
    private static let numericWrittenEndings = makeWrittenEndingPattern(
        (endings + Array(latinEndings.keys)).sorted { $0.count > $1.count }
    )

    static func writtenEndingPattern(numeric: Bool) -> String {
        numeric ? numericWrittenEndings : russianWrittenEndings
    }

    private static func makeWrittenEndingPattern(_ endings: [String]) -> String {
        "(?:['’]?(?:" + endings.joined(separator: "|") + ")|" + hyphenatedEndingPattern + ")"
    }

    static func matchingDerivedEndings(in word: String) -> [String] {
        (derivedEndingsByLastLetter[word.last] ?? []).filter { word.hasSuffix($0) }
    }

    /// Without a known base, infer only an uppercase abbreviation followed by
    /// an explicit separator or a lowercase Russian ending. All-uppercase
    /// spellings such as 2GISA may themselves be independent abbreviations.
    static func inferred(_ token: String) -> Form? {
        if isBase(token) { return Form(base: token, ending: "") }
        if let separator = token.lastIndex(where: apostrophes.contains) {
            let base = String(token[..<separator])
            let tail = String(token[token.index(after: separator)...])
            guard isBase(base), let ending = ending(tail, numeric: base.first?.isNumber == true,
                                                    separator: token[separator]) else { return nil }
            return Form(base: base, ending: ending)
        }
        if let separator = token.lastIndex(where: hyphens.contains) {
            let base = String(token[..<separator])
            let tail = String(token[token.index(after: separator)...])
            if isBase(base), let ending = ending(tail, numeric: base.first?.isNumber == true,
                                                 separator: token[separator]) {
                return Form(base: base, ending: ending)
            }
        }
        if let last = token.last, let candidates = endingsByLastLetter[last] {
            for suffix in candidates where token.hasSuffix(suffix) {
                let base = String(token.dropLast(suffix.count))
                if isBase(base) { return Form(base: base, ending: suffix) }
            }
        }
        return nil
    }

    static func aliases(for base: String) -> [String] {
        guard base.first?.isNumber == true else { return [base] }
        var aliases = [base]
        if let latin = base.applyingTransform(.toLatin, reverse: false)?.uppercased() { aliases.append(latin) }
        // Letter-for-letter Russian spelling is useful only for a numeric
        // acronym. It is not a general phonetic equivalence for foreign names.
        let russian: [Character: Character] = ["A":"А", "B":"Б", "V":"В", "G":"Г", "D":"Д", "E":"Е", "Z":"З", "I":"И", "K":"К", "L":"Л", "M":"М", "N":"Н", "O":"О", "P":"П", "R":"Р", "S":"С", "T":"Т", "U":"У", "F":"Ф"]
        if base.drop(while: \.isNumber).allSatisfy({ russian[$0] != nil }) {
            aliases.append(String(base.map { russian[$0] ?? $0 }))
        }
        return Array(Set(aliases)).sorted()
    }

    static func parse(_ token: String, as base: String) -> Form? {
        parse(token, as: base, aliases: aliases(for: base))
    }

    /// Shape check for an independently corroborated numeric abbreviation.
    /// The digit and any heard ending must survive the missing letter.
    static func omitsNumericAcronymLetter(_ source: String, from form: Form) -> Bool {
        let digits = form.base.prefix(while: \.isNumber)
        guard !digits.isEmpty, isBase(form.base), form.base.count >= digits.count + 3 else { return false }
        return aliases(for: form.base).contains { alias in
            let letters = Array(alias)
            return letters.indices.dropFirst(digits.count).contains { index in
                let shortened = String(letters[..<index] + letters[(index + 1)...])
                return parse(source, as: shortened, aliases: [shortened])?.ending == form.ending
            }
        }
    }

    static func isNumericAcronymNearMiss(_ source: String, of form: Form, allowEndingMismatch: Bool = false) -> Bool {
        let digits = String(form.base.prefix(while: \.isNumber))
        guard !digits.isEmpty, isBase(form.base) else { return false }
        let targetAcronym = String(form.base.dropFirst(digits.count))
        guard targetAcronym.count >= 3, targetAcronym.allSatisfy(\.isLetter) else { return false }

        let sourceDigits = String(source.prefix(while: \.isNumber))
        guard sourceDigits == digits else { return false }
        var rest = String(source.dropFirst(digits.count))
        rest = String(rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }))
        guard !rest.isEmpty else { return false }

        let sourceAcronym: String
        let sourceEnding: String
        if let separator = rest.firstIndex(where: { apostrophes.contains($0) || hyphens.contains($0) }) {
            sourceAcronym = String(rest[..<separator])
            let tail = String(rest[rest.index(after: separator)...])
            guard let resolvedEnding = ending(tail, numeric: true, separator: nil) else { return false }
            sourceEnding = resolvedEnding
        } else if let suffix = (endings + Array(latinEndings.keys))
            .sorted(by: { $0.count > $1.count })
            .first(where: { rest.hasSuffix($0) && rest.count > $0.count }),
            let resolvedEnding = ending(suffix, numeric: true, separator: nil) {
            sourceAcronym = String(rest.dropLast(suffix.count))
            sourceEnding = resolvedEnding
        } else {
            sourceAcronym = rest
            sourceEnding = ""
        }

        if !allowEndingMismatch {
            guard sourceEnding == form.ending else { return false }
        } else if !form.ending.isEmpty {
            guard ending(form.ending, numeric: true, separator: nil) != nil else { return false }
        }
        guard sourceAcronym.count >= 2, sourceAcronym.allSatisfy({ character in
            character.isLetter && character.isUppercase && character.unicodeScalars.allSatisfy {
                (65...90).contains($0.value) || (0x410...0x42F).contains($0.value) || $0.value == 0x401
            }
        }) else { return false }

        guard let sourceFirst = sourceAcronym.first, let targetFirst = targetAcronym.first else { return false }
        let firstMatches = numericAcronymFirstLettersMatch(sourceFirst, targetFirst)
        let sourceVariants = cyrillicAcronymVariants(sourceAcronym)
        let targetVariants = cyrillicAcronymVariants(targetAcronym)
        if firstMatches {
            for src in sourceVariants {
                for dst in targetVariants {
                    if matchesNumericAcronymNearMiss(source: src, target: dst) {
                        return true
                    }
                }
            }
            return false
        }
        // Allow a single phonetically confusable stop substitution on the initial
        // letter (e.g. 2DIS/2ДИС -> 2ГИС/2GIS, 2KIS -> 2GIS) when the remaining
        // suffix of length >= 2 matches identically. Fricatives like 2ВИС stay rejected.
        guard sourceAcronym.count == targetAcronym.count, sourceAcronym.count >= 3 else { return false }
        for src in sourceVariants {
            for dst in targetVariants {
                if let sFirst = src.first, let dFirst = dst.first,
                   areConfusableNumericAcronymStops(sFirst, dFirst),
                   src.dropFirst() == dst.dropFirst() {
                    return true
                }
            }
        }
        return false
    }

    private static func areConfusableNumericAcronymStops(_ lhs: Character, _ rhs: Character) -> Bool {
        if lhs == rhs { return true }
        let voicedStops: Set<Character> = ["Б", "Д", "Г"]
        let voicelessStops: Set<Character> = ["П", "Т", "К"]
        if voicedStops.contains(lhs) && voicedStops.contains(rhs) { return true }
        if voicelessStops.contains(lhs) && voicelessStops.contains(rhs) { return true }
        switch (lhs, rhs) {
        case ("Б", "П"), ("П", "Б"), ("Д", "Т"), ("Т", "Д"), ("Г", "К"), ("К", "Г"):
            return true
        default:
            return false
        }
    }

    private static func numericAcronymFirstLettersMatch(_ lhs: Character, _ rhs: Character) -> Bool {
        if lhs == rhs { return true }
        let map: [Character: Set<Character>] = [
            "A": ["А"], "А": ["А"],
            "B": ["Б"], "Б": ["Б"],
            "C": ["С", "К"], "С": ["С"], "S": ["С"], "K": ["К"], "К": ["К"],
            "D": ["Д"], "Д": ["Д"],
            "E": ["Е"], "Е": ["Е"], "Ё": ["Е"],
            "F": ["Ф"], "Ф": ["Ф"],
            "G": ["Г"], "Г": ["Г"],
            "H": ["Х", "Н"], "Х": ["Х"],
            "I": ["И"], "И": ["И"],
            "L": ["Л"], "Л": ["Л"],
            "M": ["М"], "М": ["М"],
            "N": ["Н"], "Н": ["Н"],
            "O": ["О"], "О": ["О"],
            "P": ["П"], "П": ["П"],
            "R": ["Р"], "Р": ["Р"],
            "T": ["Т"], "Т": ["Т"],
            "U": ["У"], "У": ["У"],
            "V": ["В"], "W": ["В"], "В": ["В"],
            "Z": ["З"], "З": ["З"]
        ]
        let left = map[lhs] ?? [lhs]
        let right = map[rhs] ?? [rhs]
        return !left.isDisjoint(with: right)
    }

    private static func cyrillicAcronymVariants(_ acronym: String) -> [String] {
        let baseMap: [Character: Character] = [
            "A": "А", "B": "Б", "D": "Д", "E": "Е", "F": "Ф", "G": "Г",
            "H": "Х", "I": "И", "K": "К", "L": "Л", "M": "М", "N": "Н",
            "O": "О", "P": "П", "Q": "К", "R": "Р", "S": "С", "T": "Т",
            "U": "У", "V": "В", "W": "В", "X": "Х", "Y": "Й", "Z": "З",
            "Ё": "Е"
        ]
        var variants = [""]
        for ch in acronym {
            let choices: [Character] = ch == "C" ? ["С", "К"] : [baseMap[ch] ?? ch]
            variants = variants.flatMap { prefix in choices.map { prefix + String($0) } }
        }
        return Array(Set(variants))
    }

    private static func matchesNumericAcronymNearMiss(source: String, target: String) -> Bool {
        // (а) omission of 1 internal/final letter
        let targetChars = Array(target)
        if source.count + 1 == target.count {
            for idx in targetChars.indices.dropFirst() {
                let shortened = String(targetChars[..<idx] + targetChars[(idx + 1)...])
                if shortened == source { return true }
            }
        }
        // (б) vowel reduction И<->Е/Э and voicing/devoicing С<->З
        if source.count == target.count {
            let fold: (String) -> String = { text in
                String(text.map { ch -> Character in
                    if ch == "Е" || ch == "Э" { return "И" }
                    if ch == "З" { return "С" }
                    return ch
                })
            }
            if fold(source) == fold(target) { return true }
        }
        // (в) English phonetic fusion ИС -> С (e.g. 2GIS -> 2GC, 2GС)
        if target.contains("ИС"), target.replacingOccurrences(of: "ИС", with: "С") == source {
            return true
        }
        // (г) edit distance <= 1 for bases of length >= 3
        if source.count >= 3 && target.count >= 3 {
            let left = Array(source), right = targetChars
            var row = Array(0...right.count)
            for (i, ch) in left.enumerated() {
                var next = [i + 1]
                for (j, other) in right.enumerated() {
                    next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (ch == other ? 0 : 1)))
                }
                row = next
            }
            if row.last! <= 1 { return true }
        }
        return false
    }

    private static func parse(_ token: String, as base: String, aliases: [String]) -> Form? {
        let tokenVariants: [String]
        if let homoglyphs = RecognitionVocabulary.mixedScriptHomoglyphVariants(of: token) {
            tokenVariants = [token] + homoglyphs
        } else {
            tokenVariants = [token]
        }
        for candidateToken in tokenVariants {
            for alias in aliases {
                guard candidateToken.count >= alias.count else { continue }
                let prefix = String(candidateToken.prefix(alias.count))
                guard key(prefix) == key(alias), matchesBaseCasing(prefix, as: alias) else { continue }
                var tail = String(candidateToken.dropFirst(alias.count))
                if tail.isEmpty { return Form(base: base, ending: "") }
                let separator = tail.first.flatMap { apostrophes.contains($0) || hyphens.contains($0) ? $0 : nil }
                if separator != nil { tail.removeFirst() }
                guard let ending = ending(tail, numeric: base.first?.isNumber == true, separator: separator) else { continue }
                // A lowercase acronym prefix can coincide with an ordinary word,
                // e.g. a saved СОТ in «сотниками» or ЖД in «ждем». A written
                // separator or uppercase base establishes an actual abbreviation.
                if separator == nil, prefix != prefix.uppercased(),
                   TranscriptTerms.isCommonRussianWord(key(candidateToken).replacingOccurrences(of: "ё", with: "е")) { continue }
                return Form(base: base, ending: ending)
            }
        }
        return nil
    }

    private func matchingEntries(for token: String) -> [Entry] {
        guard !entriesByAliasKey.isEmpty, !token.isEmpty else { return [] }
        let variants: [String]
        if let homoglyphs = RecognitionVocabulary.mixedScriptHomoglyphVariants(of: token) {
            variants = [token] + homoglyphs
        } else {
            variants = [token]
        }
        var candidates: [Entry]?
        func append(_ matched: [Entry]) {
            if candidates == nil {
                candidates = matched
            } else {
                candidates?.append(contentsOf: matched)
            }
        }
        for variant in variants {
            if let exact = entriesByAliasKey[Self.key(variant)] {
                append(exact)
            }
            if let separatorIndex = variant.lastIndex(where: Self.apostrophes.contains) {
                let prefix = String(variant[..<separatorIndex])
                if let matched = entriesByAliasKey[Self.key(prefix)] {
                    append(matched)
                }
                continue
            }
            if let separatorIndex = variant.lastIndex(where: Self.hyphens.contains) {
                let prefix = String(variant[..<separatorIndex])
                if let matched = entriesByAliasKey[Self.key(prefix)] {
                    append(matched)
                }
            }
            let tokenLower = variant.lowercased()
            if let lowerLast = tokenLower.last, let matchingEndings = Self.endingsByLastLetter[lowerLast] {
                for suffix in matchingEndings where tokenLower.hasSuffix(suffix) {
                    let prefix = String(variant.dropLast(suffix.count))
                    if let matched = entriesByAliasKey[Self.key(prefix)] {
                        append(matched)
                    }
                }
            }
            if variant.first?.isNumber == true {
                for latinSuffix in Self.latinEndings.keys where tokenLower.hasSuffix(latinSuffix) {
                    let prefix = String(variant.dropLast(latinSuffix.count))
                    if let matched = entriesByAliasKey[Self.key(prefix)] {
                        append(matched)
                    }
                }
            }
        }
        return candidates ?? []
    }

    func isExplicit(_ token: String) -> Bool { explicit[Self.key(token)] != nil }

    func hasKnownBase(_ token: String) -> Bool {
        matchingEntries(for: token).contains { Self.parse(token, as: $0.base, aliases: $0.aliases) != nil }
    }

    func known(_ token: String) -> Form? {
        if let exact = explicit[Self.key(token)] {
            guard Self.isBase(exact), Self.matchesBaseCasing(token, as: exact) else { return nil }
            return Form(base: exact, ending: "")
        }
        let matched = matchingEntries(for: token).compactMap { entry -> (entry: Entry, form: Form)? in
            guard let form = Self.parse(token, as: entry.base, aliases: entry.aliases) else { return nil }
            return (entry, form)
        }
        guard let first = matched.first else { return nil }
        if Set(matched.map { Self.key($0.form.base) }).count == 1 {
            return first.form
        }
        guard Set(matched.map(\.entry.aliases)).count == 1 else { return nil }
        let tokenKey = Self.key(token)
        return matched.first(where: { tokenKey.hasPrefix(Self.key($0.form.base)) })?.form ?? first.form
    }

    func form(_ token: String) -> Form? {
        if let known = known(token) { return known }
        // An explicit full form or competing aliases must not be regrouped.
        guard !isExplicit(token), !hasKnownBase(token) else { return nil }
        return Self.inferred(token)
    }

    func normalize(in text: String, includeInferred: Bool = false, protecting ranges: [NSRange] = []) -> String {
        guard includeInferred || !entriesByAliasKey.isEmpty || !explicit.isEmpty else { return text }
        var output: NSMutableString?
        var cachedProtected: [NSRange]?
        func resolvedProtected() -> [NSRange] {
            if let cachedProtected { return cachedProtected }
            let val = TranscriptOrthography.literalRanges(in: text) + ranges
            cachedProtected = val
            return val
        }
        for match in Self.token.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text),
                  let lower = String.Index(range.lowerBound, within: text),
                  let upper = String.Index(range.upperBound, within: text) else { continue }
            let token = String(text[lower..<upper])
            let spelling = includeInferred ? form(token) : known(token)
            guard let replacement = spelling?.text, replacement != token else { continue }
            guard !resolvedProtected().contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
            // Do not repair a fragment of an identifier, address or hyphenated name.
            let before = text.index(lower, offsetBy: -1, limitedBy: text.startIndex).map { text[$0] }
            let after = upper < text.endIndex ? text[upper] : nil
            let attached = "_/@\\-‐‑"
            guard before.map({ attached.contains($0) }) != true,
                  after.map({ attached.contains($0) }) != true else { continue }
            if output == nil { output = NSMutableString(string: text) }
            output?.replaceCharacters(in: match.range, with: replacement)
        }
        return (output as String?) ?? text
    }
}
