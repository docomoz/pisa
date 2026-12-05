import Foundation

/// Fast, lazy-indexed gazetteer of major Russian, CIS, and world cities and regions
/// with accurate Russian case forms, compound-city normalization, and acoustic near-miss lookup.
public enum RussianGeoLexicon {
    private enum Declension {
        case masc
        case mascSoft
        case mascAdj
        case femA
        case femYa
        case femSoft
        case neuterOvo
        case neuterAdj
        case neuterYe
        case indecl
        case explicit([String])
    }

    private struct CitySpec {
        let forms: [String]
        let isCompound: Bool
        let requiresCueOrCap: Bool
    }

    private struct CompoundPattern: Sendable {
        let words: [String]
        let canonical: String
        let requiresCueOrCap: Bool
    }

    private struct GeoEntry: Sendable {
        let folded: String
        let canonical: String
        let skeleton: String
        let chars: [Character]
    }

    private struct Index: Sendable {
        let canonicalByKey: [String: String]
        let compoundVariantByKey: [String: String]
        let compoundByFirstWord: [String: [CompoundPattern]]
        let fusedCompoundByKey: [String: (canonical: String, requiresCueOrCap: Bool)]
        let bySkeleton: [String: [GeoEntry]]
        let byPrefix3: [String: [GeoEntry]]
        let bySuffix3: [String: [GeoEntry]]
    }

    private static let geoPrepositions: Set<String> = [
        "в", "во", "из", "до", "от", "через", "под", "подо", "около", "по", "к", "ко", "на", "у", "возле"
    ]
    private static let velarOrSibilant: Set<Character> = ["г", "к", "х", "ж", "ч", "ш", "щ"]
    private static let sibilantOrC: Set<Character> = ["ж", "ч", "ш", "щ", "ц"]
    private static let russianVowelsAndSigns: Set<Character> = [
        "а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я", "ь", "ъ"
    ]

    private static let index: Index = buildIndex()

    // MARK: - Public API

    /// Returns `true` if `phrase` is a recognized city or region form (case-insensitive, `ё` folded to `е`).
    public static func isKnownGeoForm(_ phrase: String) -> Bool {
        let key = normalizeLookupKey(phrase)
        guard !key.isEmpty else { return false }
        return index.canonicalByKey[key] != nil
    }

    /// Returns the canonical properly-cased and hyphenated city/region form for an exact,
    /// space-separated, or fused variant of a known place name.
    public static func canonicalForm(for phrase: String) -> String? {
        let key = normalizeLookupKey(phrase)
        guard !key.isEmpty else { return nil }
        return index.canonicalByKey[key] ?? index.compoundVariantByKey[key]
    }

    /// Deterministically normalizes hyphenated and multi-word cities written with missing hyphens,
    /// fused together, or with lowercase components, while respecting protected literal ranges and vocabulary.
    public static func normalizeCompoundCities(
        in text: String,
        protecting ranges: [Range<String.Index>],
        vocabulary: String = ""
    ) -> String {
        guard !text.isEmpty else { return text }
        let tokens = tokenizeWords(in: text)
        guard !tokens.isEmpty else { return text }

        let glossary: [Range<String.Index>]
        if vocabulary.isEmpty {
            glossary = []
        } else {
            let full = NSRange(text.startIndex..., in: text)
            glossary = TranscriptOrthography.glossaryRanges(in: text, vocabulary: vocabulary, range: full)
                .compactMap { Range($0, in: text) }
        }

        var edits: [(range: Range<String.Index>, replacement: String)] = []
        var i = 0
        while i < tokens.count {
            let current = tokens[i]
            var matched = false

            if let patterns = index.compoundByFirstWord[current.key] {
                for pattern in patterns {
                    let count = pattern.words.count
                    let end = i + count - 1
                    guard end < tokens.count else { continue }
                    guard (0..<count).allSatisfy({ tokens[i + $0].key == pattern.words[$0] }) else { continue }
                    guard (0..<(count - 1)).allSatisfy({ idx in
                        isCompoundGap(text[tokens[i + idx].range.upperBound..<tokens[i + idx + 1].range.lowerBound])
                    }) else { continue }

                    let spanRange = current.range.lowerBound..<tokens[end].range.upperBound
                    guard !hasAttachedWordSuffix(in: text, after: spanRange.upperBound) else { continue }
                    if pattern.requiresCueOrCap && !hasCueOrCapital(at: i, tokens: tokens, in: text) {
                        continue
                    }
                    if ranges.contains(where: { $0.overlaps(spanRange) })
                        || glossary.contains(where: { $0.overlaps(spanRange) }) {
                        i = end + 1
                        matched = true
                        break
                    }
                    if String(text[spanRange]) != pattern.canonical {
                        edits.append((spanRange, pattern.canonical))
                    }
                    i = end + 1
                    matched = true
                    break
                }
            }

            if matched { continue }

            if let fused = index.fusedCompoundByKey[current.key] {
                let spanRange = current.range
                if !hasAttachedWordSuffix(in: text, after: spanRange.upperBound),
                   !fused.requiresCueOrCap || hasCueOrCapital(at: i, tokens: tokens, in: text),
                   !ranges.contains(where: { $0.overlaps(spanRange) }),
                   !glossary.contains(where: { $0.overlaps(spanRange) }),
                   String(text[spanRange]) != fused.canonical {
                    edits.append((spanRange, fused.canonical))
                }
            }

            i += 1
        }

        guard !edits.isEmpty else { return text }
        var result = text
        for edit in edits.reversed() {
            result.replaceSubrange(edit.range, with: edit.replacement)
        }
        return result
    }

    /// Resolves a garbled single Cyrillic token (`len >= 6`, OOV) to a unique declined city form
    /// if a single canonical city form matches via unstressed vowel equivalence or tight acoustic edit distance.
    public static func uniqueNearMiss(for garbledWord: String) -> String? {
        let folded = foldKey(garbledWord)
        guard folded.count >= 6, isPureLowerCyrillic(folded) else { return nil }
        guard !isKnownGeoForm(folded),
              !TranscriptTerms.isCommonRussianWord(folded),
              !TranscriptTerms.isKnownEntityForm(garbledWord) else {
            return nil
        }

        let queryChars = Array(folded)
        let querySkeleton = RussianLexicon.articulatoryConsonantSkeleton(folded)
        let queryPrefix3 = String(folded.prefix(3))
        let querySuffix3 = String(folded.suffix(3))

        var candidates: [GeoEntry] = []
        var seenFolded = Set<String>()

        func appendBucket(_ bucket: [GeoEntry]?) {
            guard let bucket else { return }
            for entry in bucket where seenFolded.insert(entry.folded).inserted {
                candidates.append(entry)
            }
        }

        appendBucket(index.bySkeleton[querySkeleton])
        if queryChars.count >= 6 {
            appendBucket(index.byPrefix3[queryPrefix3])
            appendBucket(index.bySuffix3[querySuffix3])
        }

        var matchedCanonicals = Set<String>()
        for entry in candidates {
            if matchesNearMiss(queryChars: queryChars, querySkeleton: querySkeleton, entry: entry) {
                matchedCanonicals.insert(entry.canonical)
                if matchedCanonicals.count > 1 {
                    return nil
                }
            }
        }
        return matchedCanonicals.first
    }

    // MARK: - Near-Miss Matching

    private static func matchesNearMiss(queryChars: [Character], querySkeleton: String, entry: GeoEntry) -> Bool {
        let qLen = queryChars.count
        let eLen = entry.chars.count
        let minLen = min(qLen, eLen)
        guard abs(qLen - eLen) <= 2 else { return false }

        // 1. Exact unstressed Russian vowel equivalence on same length.
        if qLen == eLen && zip(queryChars, entry.chars).allSatisfy(areUnstressedEquivalentOrEqual) {
            return true
        }

        // 2. Levenshtein distance == 1 (minLen >= 7, sharing >= 4 consonants).
        if minLen >= 7 && abs(qLen - eLen) <= 1 {
            let dist = levenshtein(queryChars, entry.chars)
            if dist == 1 && sharedConsonantCount(queryChars, entry.chars) >= 4 {
                return true
            }
        }

        // 3. Levenshtein distance <= 2 (minLen >= 8) with identical consonant skeleton and matching last character.
        if minLen >= 8 && querySkeleton == entry.skeleton && queryChars.last == entry.chars.last {
            if levenshtein(queryChars, entry.chars) <= 2 {
                return true
            }
        }

        return false
    }

    private static func areUnstressedEquivalentOrEqual(_ a: Character, _ b: Character) -> Bool {
        if a == b { return true }
        if (a == "а" && b == "о") || (a == "о" && b == "а") { return true }
        if (a == "ы" && b == "и") || (a == "и" && b == "ы") { return true }
        let front: Set<Character> = ["е", "и", "я", "э"]
        return front.contains(a) && front.contains(b)
    }

    private static func sharedConsonantCount(_ a: [Character], _ b: [Character]) -> Int {
        var counts: [Character: Int] = [:]
        for ch in a where !russianVowelsAndSigns.contains(ch) {
            counts[ch, default: 0] += 1
        }
        var shared = 0
        for ch in b where !russianVowelsAndSigns.contains(ch) {
            if let remaining = counts[ch], remaining > 0 {
                counts[ch] = remaining - 1
                shared += 1
            }
        }
        return shared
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

    // MARK: - Tokenization & Guards

    private struct Token {
        let range: Range<String.Index>
        let key: String
    }

    private static func tokenizeWords(in text: String) -> [Token] {
        var tokens: [Token] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch.isLetter || ch.isNumber {
                let start = idx
                idx = text.index(after: idx)
                while idx < text.endIndex, text[idx].isLetter || text[idx].isNumber {
                    idx = text.index(after: idx)
                }
                let raw = text[start..<idx]
                tokens.append(Token(range: start..<idx, key: foldKey(String(raw))))
            } else {
                idx = text.index(after: idx)
            }
        }
        return tokens
    }

    private static func isCompoundGap(_ gap: Substring) -> Bool {
        guard !gap.isEmpty else { return false }
        var hyphenCount = 0
        for ch in gap {
            if ch.isNewline { return false }
            if "-‐‑".contains(ch) {
                hyphenCount += 1
                if hyphenCount > 1 { return false }
            } else if !ch.isWhitespace {
                return false
            }
        }
        return true
    }

    private static func hasAttachedWordSuffix(in text: String, after index: String.Index) -> Bool {
        guard index < text.endIndex else { return false }
        let ch = text[index]
        return "-‐‑'’".contains(ch) || ch.isLetter || ch.isNumber
    }

    private static func hasCueOrCapital(at index: Int, tokens: [Token], in text: String) -> Bool {
        if text[tokens[index].range.lowerBound].isUppercase {
            return true
        }
        guard index > 0 else { return false }
        let prev = tokens[index - 1]
        guard geoPrepositions.contains(prev.key) else { return false }
        let gap = text[prev.range.upperBound..<tokens[index].range.lowerBound]
        return !gap.isEmpty && gap.allSatisfy { $0.isWhitespace && !$0.isNewline }
    }

    private static func foldKey(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "‑", with: "-")
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func normalizeLookupKey(_ phrase: String) -> String {
        let folded = foldKey(phrase)
        guard folded.contains(where: \.isWhitespace) else { return folded }
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func isPureLowerCyrillic(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x430...0x44F).contains($0.value) }
    }

    // MARK: - Gazetteer Generation

    private static func buildIndex() -> Index {
        var canonicalByKey: [String: String] = [:]
        var compoundVariantByKey: [String: String] = [:]
        var compoundPatterns: [CompoundPattern] = []
        var fusedCompoundByKey: [String: (canonical: String, requiresCueOrCap: Bool)] = [:]
        var bySkeleton: [String: [GeoEntry]] = [:]
        var byPrefix3: [String: [GeoEntry]] = [:]
        var bySuffix3: [String: [GeoEntry]] = [:]
        var seenNearMiss = Set<String>()

        func registerNearMiss(folded: String, canonical: String) {
            guard folded.count >= 6, isPureLowerCyrillic(folded) else { return }
            guard seenNearMiss.insert(folded + "\0" + canonical).inserted else { return }
            let skeleton = RussianLexicon.articulatoryConsonantSkeleton(folded)
            let entry = GeoEntry(folded: folded, canonical: canonical, skeleton: skeleton, chars: Array(folded))
            bySkeleton[skeleton, default: []].append(entry)
            byPrefix3[String(folded.prefix(3)), default: []].append(entry)
            bySuffix3[String(folded.suffix(3)), default: []].append(entry)
        }

        for spec in allCitySpecs() {
            for form in spec.forms {
                let key = normalizeLookupKey(form)
                if canonicalByKey[key] == nil {
                    canonicalByKey[key] = form
                }

                if spec.isCompound {
                    let words = key.split { $0 == " " || $0 == "-" }.map(String.init)
                    if words.count >= 2 {
                        compoundPatterns.append(
                            CompoundPattern(words: words, canonical: form, requiresCueOrCap: spec.requiresCueOrCap)
                        )
                        let spaced = words.joined(separator: " ")
                        if canonicalByKey[spaced] == nil && compoundVariantByKey[spaced] == nil {
                            compoundVariantByKey[spaced] = form
                        }
                        if spaced.contains("э") {
                            let eVariant = spaced.replacingOccurrences(of: "э", with: "е")
                            if canonicalByKey[eVariant] == nil && compoundVariantByKey[eVariant] == nil {
                                compoundVariantByKey[eVariant] = form
                            }
                            let eWords = words.map { $0.replacingOccurrences(of: "э", with: "е") }
                            compoundPatterns.append(
                                CompoundPattern(words: eWords, canonical: form, requiresCueOrCap: spec.requiresCueOrCap)
                            )
                        }

                        let fused = words.joined()
                        if fused.count >= 7 && !TranscriptTerms.isCommonRussianWord(fused) {
                            if compoundVariantByKey[fused] == nil {
                                compoundVariantByKey[fused] = form
                            }
                            if fusedCompoundByKey[fused] == nil {
                                fusedCompoundByKey[fused] = (form, spec.requiresCueOrCap)
                            }
                            registerNearMiss(folded: fused, canonical: form)

                            if fused.contains("э") {
                                let fusedE = fused.replacingOccurrences(of: "э", with: "е")
                                if compoundVariantByKey[fusedE] == nil {
                                    compoundVariantByKey[fusedE] = form
                                }
                                if fusedCompoundByKey[fusedE] == nil {
                                    fusedCompoundByKey[fusedE] = (form, spec.requiresCueOrCap)
                                }
                            }
                        }
                    }
                } else {
                    registerNearMiss(folded: key, canonical: form)
                }
            }
        }

        var compoundByFirstWord: [String: [CompoundPattern]] = [:]
        var seenPattern = Set<String>()
        for pattern in compoundPatterns {
            let signature = pattern.words.joined(separator: " ") + "\0" + pattern.canonical
            guard seenPattern.insert(signature).inserted else { continue }
            compoundByFirstWord[pattern.words[0], default: []].append(pattern)
        }
        for (first, list) in compoundByFirstWord {
            compoundByFirstWord[first] = list.sorted { lhs, rhs in
                if lhs.words.count != rhs.words.count { return lhs.words.count > rhs.words.count }
                return lhs.canonical.count > rhs.canonical.count
            }
        }

        return Index(
            canonicalByKey: canonicalByKey,
            compoundVariantByKey: compoundVariantByKey,
            compoundByFirstWord: compoundByFirstWord,
            fusedCompoundByKey: fusedCompoundByKey,
            bySkeleton: bySkeleton,
            byPrefix3: byPrefix3,
            bySuffix3: bySuffix3
        )
    }

    private static func inflect(_ base: String, _ declension: Declension) -> [String] {
        switch declension {
        case .masc:
            let instr = base.last.map(sibilantOrC.contains) == true ? "ем" : "ом"
            return [base, base + "а", base + "у", base + instr, base + "е"]
        case .mascSoft:
            let stem = String(base.dropLast())
            return [base, stem + "я", stem + "ю", stem + "ем", stem + "е"]
        case .mascAdj:
            let stem = String(base.dropLast(2))
            let instr = base.hasSuffix("ий") ? "им" : "ым"
            return [base, stem + "ого", stem + "ому", stem + instr, stem + "ом"]
        case .femA:
            let stem = String(base.dropLast())
            let gen = stem.last.map(velarOrSibilant.contains) == true ? "и" : "ы"
            var forms = [base, stem + gen, stem + "е", stem + "у", stem + "ой"]
            if stem.last.map(sibilantOrC.contains) == true {
                forms.append(stem + "ей")
            }
            return forms
        case .femYa:
            if base.hasSuffix("ия") {
                let stem = String(base.dropLast(2))
                return [base, stem + "ии", stem + "ию", stem + "ией"]
            }
            if base.hasSuffix("ья") {
                let stem = String(base.dropLast(2))
                return [base, stem + "ьи", stem + "ье", stem + "ью", stem + "ьей"]
            }
            let stem = String(base.dropLast())
            return [base, stem + "и", stem + "е", stem + "ю", stem + "ей"]
        case .femSoft:
            let stem = String(base.dropLast())
            return [base, stem + "и", stem + "ью"]
        case .neuterOvo:
            let stem = String(base.dropLast())
            return [base, stem + "а", stem + "у", stem + "ом", stem + "е"]
        case .neuterAdj:
            let stem = String(base.dropLast(2))
            return [base, stem + "ого", stem + "ому", stem + "ым", stem + "ом"]
        case .neuterYe:
            let stem = String(base.dropLast())
            return [base, stem + "я", stem + "ю", stem + "ем"]
        case .indecl:
            return [base]
        case .explicit(let forms):
            return forms
        }
    }

    private static func allCitySpecs() -> [CitySpec] {
        var specs: [CitySpec] = []

        func single(_ name: String, _ decl: Declension) {
            specs.append(CitySpec(forms: inflect(name, decl), isCompound: false, requiresCueOrCap: false))
        }
        func compound(_ forms: [String], requiresCueOrCap: Bool = false) {
            specs.append(CitySpec(forms: forms, isCompound: true, requiresCueOrCap: requiresCueOrCap))
        }
        func prefixedCompound(_ prefix: String, _ second: String, _ decl: Declension, requiresCueOrCap: Bool = false) {
            compound(inflect(second, decl).map { prefix + $0 }, requiresCueOrCap: requiresCueOrCap)
        }
        func suffixedCompound(_ first: String, _ decl: Declension, _ suffix: String) {
            compound(inflect(first, decl).map { $0 + suffix })
        }
        func parallelCompound(
            _ firstForms: [String],
            _ secondForms: [String],
            separator: String,
            requiresCueOrCap: Bool = false
        ) {
            let forms = zip(firstForms, secondForms).map { $0 + separator + $1 }
            compound(forms, requiresCueOrCap: requiresCueOrCap)
        }

        // Major Russian cities (1M+, regional capitals, Siberia, Far East, Ural, Caucasus, South, Central, NW)
        let mascCities = [
            "Новосибирск", "Екатеринбург", "Красноярск", "Челябинск", "Краснодар",
            "Омск", "Воронеж", "Волгоград", "Саратов", "Ижевск", "Барнаул",
            "Ульяновск", "Иркутск", "Хабаровск", "Владивосток", "Томск",
            "Оренбург", "Новокузнецк", "Киров", "Липецк", "Калининград",
            "Курск", "Магнитогорск", "Брянск", "Белгород", "Сургут",
            "Владимир", "Архангельск", "Смоленск", "Якутск", "Саранск",
            "Курган", "Владикавказ", "Подольск", "Мурманск", "Тамбов",
            "Петрозаводск", "Стерлитамак", "Нижневартовск", "Новороссийск", "Таганрог",
            "Сыктывкар", "Нижнекамск", "Нальчик", "Дзержинск", "Орск",
            "Братск", "Благовещенск", "Энгельс", "Ангарск", "Королёв",
            "Псков", "Бийск", "Прокопьевск", "Армавир", "Абакан",
            "Норильск", "Северодвинск", "Златоуст", "Альметьевск", "Миасс",
            "Копейск", "Пятигорск", "Рубцовск", "Майкоп", "Хасавюрт",
            "Ковров", "Кисловодск", "Нефтекамск", "Нефтеюганск", "Новочебоксарск",
            "Серпухов", "Новомосковск", "Батайск", "Первоуральск", "Дербент",
            "Черкесск", "Невинномысск", "Димитровград", "Кызыл", "Обнинск",
            "Каспийск", "Камышин", "Муром", "Новошахтинск", "Северск",
            "Ноябрьск", "Арзамас", "Ачинск", "Бердск", "Артём",
            "Ногинск", "Железногорск", "Магадан", "Биробиджан", "Салехард",
            "Геленджик", "Иннополис", "Зеленоград", "Шерегеш", "Светлогорск",
            "Зеленоградск", "Выборг", "Тобольск", "Ишим", "Междуреченск",
            "Уссурийск", "Красногорск", "Реутов", "Долгопрудный", "Дмитров",
            "Клин", "Солнечногорск", "Чехов", "Егорьевск", "Воскресенск",
            "Пушкин", "Петергоф", "Кронштадт", "Всеволожск", "Ростов",
            // CIS & World masc
            "Шымкент", "Павлодар", "Ташкент", "Самарканд", "Бишкек",
            "Ош", "Брест", "Витебск", "Могилёв", "Стамбул",
            "Ереван", "Ашхабад", "Кишинёв", "Белград", "Лондон",
            "Париж", "Берлин", "Мюнхен", "Амстердам", "Мадрид",
            "Рим", "Милан", "Лиссабон", "Сеул", "Пекин",
            "Гонконг", "Сингапур", "Бангкок", "Пхукет", "Сиэтл",
            "Остин", "Лимасол", "Пафос"
        ]
        for city in mascCities {
            single(city, city == "Долгопрудный" ? .mascAdj : .masc)
        }

        let mascSoftCities = [
            "Ярославль", "Ставрополь", "Севастополь", "Симферополь", "Суздаль",
            "Анадырь", "Гомель", "Шэньчжэнь", "Дубай", "Шанхай"
        ]
        for city in mascSoftCities { single(city, .mascSoft) }

        let mascAdjCities = ["Грозный", "Волжский", "Октябрьский", "Жуковский", "Берёзовский"]
        for city in mascAdjCities { single(city, .mascAdj) }

        let femACities = [
            "Москва", "Самара", "Уфа", "Пенза", "Балашиха",
            "Тула", "Махачкала", "Чита", "Калуга", "Вологда",
            "Кострома", "Находка", "Коломна", "Элиста", "Ялта",
            "Анапа", "Дубна", "Истра", "Гатчина",
            // CIS & World femA
            "Астана", "Караганда", "Бухара", "Шарджа", "Доха",
            "Анкара", "Прага", "Варшава", "Вена", "Барселона",
            "Ларнака"
        ]
        for city in femACities { single(city, .femA) }

        let femYaCities = ["Лобня", "Анталья", "Никосия"]
        for city in femYaCities { single(city, .femYa) }

        let femSoftCities = [
            "Казань", "Пермь", "Тверь", "Тюмень", "Рязань",
            "Астрахань", "Керчь", "Сызрань", "Электросталь", "Назрань"
        ]
        for city in femSoftCities { single(city, .femSoft) }

        let neuterOvoCities = [
            "Кемерово", "Иваново", "Щёлково", "Одинцово", "Пушкино",
            "Домодедово", "Сколково", "Мурино", "Кудрово", "Ступино",
            "Колпино", "Фрязино"
        ]
        for city in neuterOvoCities { single(city, .neuterOvo) }

        for city in ["Раменское", "Видное"] { single(city, .neuterAdj) }

        let indeclCities = [
            "Тольятти", "Сочи", "Алматы", "Актобе", "Гродно",
            "Тбилиси", "Батуми", "Баку", "Душанбе", "Токио",
            "Бали", "Майами", "Торонто"
        ]
        for city in indeclCities { single(city, .indecl) }

        // Irregular / fleeting-vowel / pluralia tantum single-word cities
        single("Орёл", .explicit(["Орёл", "Орла", "Орлу", "Орлом", "Орле"]))
        single("Елец", .explicit(["Елец", "Ельца", "Ельцу", "Ельцом", "Ельце"]))
        single("Череповец", .explicit(["Череповец", "Череповца", "Череповцу", "Череповцом", "Череповце"]))
        single("Академгородок", .explicit(["Академгородок", "Академгородка", "Академгородку", "Академгородком", "Академгородке"]))
        single("Чебоксары", .explicit(["Чебоксары", "Чебоксар", "Чебоксарам", "Чебоксарами", "Чебоксарах"]))
        single("Химки", .explicit(["Химки", "Химок", "Химкам", "Химками", "Химках"]))
        single("Люберцы", .explicit(["Люберцы", "Люберец", "Люберцам", "Люберцами", "Люберцах"]))
        single("Мытищи", .explicit(["Мытищи", "Мытищ", "Мытищам", "Мытищами", "Мытищах"]))
        single("Ессентуки", .explicit(["Ессентуки", "Ессентуков", "Ессентукам", "Ессентуками", "Ессентуках"]))
        single("Березники", .explicit(["Березники", "Березников", "Березникам", "Березниками", "Березниках"]))
        single("Шахты", .explicit(["Шахты", "Шахт", "Шахтам", "Шахтами", "Шахтах"]))

        // Key regions
        single("Сибирь", .femSoft)
        single("Урал", .masc)
        single("Кузбасс", .masc)
        single("Сахалин", .masc)
        single("Крым", .masc)
        single("Татарстан", .masc)
        single("Башкортостан", .masc)
        single("Кавказ", .masc)
        single("Ямал", .masc)
        single("Алтай", .mascSoft)
        single("Камчатка", .femA)
        single("Чукотка", .femA)
        single("Югра", .femA)
        single("Карелия", .femYa)
        single("Якутия", .femYa)
        single("Бурятия", .femYa)
        single("Забайкалье", .neuterYe)
        single("Приморье", .neuterYe)
        single("Поволжье", .neuterYe)
        single("Подмосковье", .neuterYe)

        // Hyphenated cities
        prefixedCompound("Санкт-", "Петербург", .masc)
        suffixedCompound("Ростов", .masc, "-на-Дону")
        suffixedCompound("Комсомольск", .masc, "-на-Амуре")
        prefixedCompound("Йошкар-", "Ола", .femA)
        compound(["Улан-Удэ"])
        prefixedCompound("Южно-", "Сахалинск", .masc)
        prefixedCompound("Горно-", "Алтайск", .masc)
        prefixedCompound("Ханты-", "Мансийск", .masc)
        prefixedCompound("Усть-", "Каменогорск", .masc)
        prefixedCompound("Анжеро-", "Судженск", .masc)
        prefixedCompound("Наро-", "Фоминск", .masc)
        prefixedCompound("Нарьян-", "Мар", .masc)
        prefixedCompound("Орехово-", "Зуево", .neuterOvo)
        prefixedCompound("Нью-", "Йорк", .masc)
        prefixedCompound("Лос-", "Анджелес", .masc)
        prefixedCompound("Тель-", "Авив", .masc)
        prefixedCompound("Эр-", "Рияд", .masc)
        compound(["Сан-Франциско"])
        compound(["Абу-Даби"])

        parallelCompound(inflect("Петропавловск", .masc), inflect("Камчатский", .mascAdj), separator: "-")
        parallelCompound(inflect("Каменск", .masc), inflect("Уральский", .mascAdj), separator: "-")
        parallelCompound(inflect("Ленинск", .masc), inflect("Кузнецкий", .mascAdj), separator: "-")
        parallelCompound(inflect("Переславль", .mascSoft), inflect("Залесский", .mascAdj), separator: "-")

        // Multi-word space-separated cities
        let lowerAdjective = ["Нижний", "Нижнего", "Нижнему", "Нижним", "Нижнем"]
        parallelCompound(lowerAdjective, inflect("Новгород", .masc), separator: " ")
        parallelCompound(lowerAdjective, inflect("Тагил", .masc), separator: " ")
        parallelCompound(inflect("Великий", .mascAdj), inflect("Новгород", .masc), separator: " ")
        parallelCompound(inflect("Старый", .mascAdj), inflect("Оскол", .masc), separator: " ")
        parallelCompound(inflect("Новый", .mascAdj), inflect("Уренгой", .mascSoft), separator: " ")
        parallelCompound(inflect("Ростов", .masc), inflect("Великий", .mascAdj), separator: " ")
        compound([
            "Сергиев Посад", "Сергиева Посада", "Сергиеву Посаду",
            "Сергиевым Посадом", "Сергиевом Посаде", "Сергиеве Посаде"
        ])
        compound([
            "Набережные Челны", "Набережных Челнов", "Набережным Челнам",
            "Набережными Челнами", "Набережных Челнах"
        ])
        compound([
            "Минеральные Воды", "Минеральных Вод", "Минеральным Водам",
            "Минеральными Водами", "Минеральных Водах"
        ], requiresCueOrCap: true)
        compound([
            "Красная Поляна", "Красной Поляны", "Красной Поляне",
            "Красную Поляну", "Красной Поляной"
        ], requiresCueOrCap: true)
        compound([
            "Верхняя Пышма", "Верхней Пышмы", "Верхней Пышме",
            "Верхнюю Пышму", "Верхней Пышмой"
        ])

        return specs
    }
}
