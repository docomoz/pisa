import Foundation

final class BoundedCache<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Key: Value]
    private var ring: [Key?]
    private var head = 0
    private let countLimit: Int

    init(countLimit: Int) {
        let limit = max(1, countLimit)
        self.countLimit = limit
        self.storage = Dictionary(minimumCapacity: min(limit, 256))
        self.ring = Array(repeating: nil, count: limit)
    }

    func value(forKey key: Key, compute: () -> Value) -> Value {
        lock.lock()
        if let existing = storage[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()
        let computed = compute()
        lock.lock()
        if let existing = storage[key] {
            lock.unlock()
            return existing
        }
        if storage.count >= countLimit, let evicted = ring[head] {
            storage.removeValue(forKey: evicted)
        }
        ring[head] = key
        storage[key] = computed
        head = (head + 1) % countLimit
        lock.unlock()
        return computed
    }
}

/// Render explicitly supplied dictionary entries consistently. This is spelling
/// normalization, not fuzzy replacement of names inferred from transcript text.
enum RecognitionVocabulary {
    /// Matches `#"[\\p{L}\\p{N}]+(?:['’][\\p{L}]+)?"#` without NSRegularExpression / NSString overhead.
    static func scanWordTokens(in text: String, _ visit: (_ word: String, _ nsRange: NSRange, _ stringRange: Range<String.Index>) -> Void) {
        let view = text.unicodeScalars
        var i = view.startIndex
        var utf16Pos = 0
        while i < view.endIndex {
            let s = view[i]
            let v = s.value
            let startIsLN: Bool
            if (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x410 && v <= 0x44F) || v == 0x401 || v == 0x451 {
                startIsLN = true
            } else if v < 0x80 {
                startIsLN = false
            } else {
                switch s.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber:
                    startIsLN = true
                default:
                    startIsLN = false
                }
            }
            if startIsLN {
                let startIdx = i
                let startUTF16 = utf16Pos
                utf16Pos += v <= 0xFFFF ? 1 : 2
                i = view.index(after: i)
                while i < view.endIndex {
                    let ns = view[i]
                    let nv = ns.value
                    let isLN: Bool
                    if (nv >= 0x30 && nv <= 0x39)
                        || (nv >= 0x41 && nv <= 0x5A) || (nv >= 0x61 && nv <= 0x7A)
                        || (nv >= 0x410 && nv <= 0x44F) || nv == 0x401 || nv == 0x451 {
                        isLN = true
                    } else if nv < 0x80 {
                        isLN = false
                    } else {
                        switch ns.properties.generalCategory {
                        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                             .decimalNumber, .letterNumber, .otherNumber,
                             .nonspacingMark, .spacingMark, .enclosingMark:
                            isLN = true
                        default:
                            isLN = false
                        }
                    }
                    if !isLN { break }
                    utf16Pos += nv <= 0xFFFF ? 1 : 2
                    i = view.index(after: i)
                }
                if i < view.endIndex && (view[i].value == 0x27 || view[i].value == 0x2019) {
                    let afterApos = view.index(after: i)
                    if afterApos < view.endIndex {
                        let ascalar = view[afterApos]
                        let av = ascalar.value
                        let afterIsL: Bool
                        if (av >= 0x41 && av <= 0x5A) || (av >= 0x61 && av <= 0x7A)
                            || (av >= 0x410 && av <= 0x44F) || av == 0x401 || av == 0x451 {
                            afterIsL = true
                        } else if av < 0x80 {
                            afterIsL = false
                        } else {
                            switch ascalar.properties.generalCategory {
                            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                                afterIsL = true
                            default:
                                afterIsL = false
                            }
                        }
                        if afterIsL {
                            utf16Pos += 1
                            i = view.index(after: afterApos)
                            utf16Pos += av <= 0xFFFF ? 1 : 2
                            while i < view.endIndex {
                                let ls = view[i]
                                let lv = ls.value
                                let isL: Bool
                                if (lv >= 0x41 && lv <= 0x5A) || (lv >= 0x61 && lv <= 0x7A)
                                    || (lv >= 0x410 && lv <= 0x44F) || lv == 0x401 || lv == 0x451 {
                                    isL = true
                                } else if lv < 0x80 {
                                    isL = false
                                } else {
                                    switch ls.properties.generalCategory {
                                    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                                         .nonspacingMark, .spacingMark, .enclosingMark:
                                        isL = true
                                    default:
                                        isL = false
                                    }
                                }
                                if !isL { break }
                                utf16Pos += lv <= 0xFFFF ? 1 : 2
                                i = view.index(after: i)
                            }
                        }
                    }
                }
                let endIdx = i
                let range: Range<String.Index> = startIdx..<endIdx
                visit(String(text[range]), NSRange(location: startUTF16, length: utf16Pos - startUTF16), range)
            } else {
                utf16Pos += v <= 0xFFFF ? 1 : 2
                i = view.index(after: i)
            }
        }
    }

    // The same spelling rules are used for many candidate spans in a turn.
    private static let expressions: NSCache<NSData, NSRegularExpression> = {
        let cache = NSCache<NSData, NSRegularExpression>()
        cache.countLimit = 4096
        return cache
    }()

    private static func expression(for pattern: String) -> NSRegularExpression? {
        let key = Data(pattern.utf8) as NSData
        if let cached = expressions.object(forKey: key) { return cached }
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        expressions.setObject(expression, forKey: key)
        return expression
    }

    // Cache compiled per-vocabulary rules so applying a large user glossary
    // across dozens of turns does not re-parse terms or run hundreds of regexes.
    private final class PreparedVocabulary {
        struct DirectRule {
            let term: String
            let digits: String
            let numericAcronym: Bool
            let isMultiWord: Bool
            let preserveLowercaseMidSentence: Bool
            let expression: NSRegularExpression
            let requiredSubstrings: [String] // any-of substrings in lowercased ё->е text
        }
        struct CyrillicRule {
            let stem: String
            let preserveLowercaseMidSentence: Bool
            let expression: NSRegularExpression
            let prefixKey: String
            let suffixKey: String
        }
        let families: AbbreviationFamilies
        let directRules: [DirectRule]
        let multiWordRules: [DirectRule]
        let cyrillicRules: [CyrillicRule]
        let explicitByFolded: [String: String]

        init(_ vocabulary: String) {
            let terms = vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .sorted { $0.count > $1.count }
            families = AbbreviationFamilies(vocabulary)
            var direct: [DirectRule] = []
            direct.reserveCapacity(terms.count)
            for term in terms {
                if AbbreviationFamilies.isBase(term), RecognitionVocabulary.numericForms(for: term) == nil { continue }
                let digits = String(term.prefix(while: \.isNumber))
                var pattern = term.split(whereSeparator: \.isWhitespace)
                    .map { RecognitionVocabulary.escapedTokenPattern(for: String($0)) }.joined(separator: #"\s+"#)
                var numericAcronym = false
                var required: [String] = []
                if let forms = RecognitionVocabulary.numericForms(for: term) {
                    let aliasStems = AbbreviationFamilies.aliases(for: term).map { String($0.dropFirst(digits.count)) }
                    let stems = aliasStems.map(NSRegularExpression.escapedPattern).joined(separator: "|")
                    let spoken = forms.map { form in
                        form.map { "ао".contains($0) ? "[ао]" : ($0 == "ё" || $0 == "е" ? "[её]" : NSRegularExpression.escapedPattern(for: String($0))) }.joined()
                    }.joined(separator: "|")
                    pattern = "(?:\(NSRegularExpression.escapedPattern(for: digits))|\(spoken))[\\p{Zs}\\t\\-‐‑]*(\(stems))(\(AbbreviationFamilies.writtenEndingPattern(numeric: true)))?"
                    numericAcronym = true
                    required = aliasStems.map(RecognitionVocabulary.fold).filter { !$0.isEmpty }
                } else {
                    if let firstWord = term.split(whereSeparator: \.isWhitespace).first {
                        required = [RecognitionVocabulary.fold(String(firstWord))]
                    }
                }
                guard let expression = RecognitionVocabulary.expression(for: #"(?<![\p{L}\p{M}\p{N}])(?:"# + pattern + #")(?![\p{L}\p{M}\p{N}])"#) else { continue }
                let isMultiWord = !numericAcronym && term.contains(where: \.isWhitespace)
                let preserveLowercaseMidSentence = !numericAcronym && !isMultiWord
                    && RecognitionVocabulary.preservesLowercaseCommonNoun(term)
                direct.append(DirectRule(term: term, digits: digits, numericAcronym: numericAcronym,
                                         isMultiWord: isMultiWord,
                                         preserveLowercaseMidSentence: preserveLowercaseMidSentence,
                                         expression: expression, requiredSubstrings: required))
            }
            directRules = direct
            multiWordRules = direct.filter(\.isMultiWord)

            let separateWords: Set<String> = ["без", "для", "при", "под", "над", "про", "как", "что", "или", "это", "тот", "через", "перед", "между"]
            let keyCounts = Dictionary(grouping: terms, by: RecognitionVocabulary.spellingKey).mapValues(\.count)
            var cyrillic: [CyrillicRule] = []
            for term in terms {
                guard let (stem, endings) = RecognitionVocabulary.cyrillicForm(term) else { continue }
                guard (keyCounts[RecognitionVocabulary.spellingKey(term)] ?? 0) == 1 else { continue }
                let letters = Array(stem)
                let splits = letters.count >= 6 && !stem.contains("-") && !stem.contains(".") ? (3...(letters.count - 3)).compactMap { index -> String? in
                    let left = String(letters[..<index]), right = String(letters[index...])
                    guard !separateWords.contains(left.lowercased()), !separateWords.contains(right.lowercased()) else { return nil }
                    return RecognitionVocabulary.spellingPattern(left) + #"(?:\s+|[-‐‑])"# + RecognitionVocabulary.spellingPattern(right)
                } : []
                let alternatives = [RecognitionVocabulary.spellingPattern(stem)] + splits
                let endingPattern = "(" + endings.joined(separator: "|") + ")"
                let pattern = #"(?<![\p{L}\p{M}\p{N}])(?:"# + alternatives.joined(separator: "|") + ")" + endingPattern + #"(?![\p{L}\p{M}\p{N}])"#
                guard let expression = RecognitionVocabulary.expression(for: pattern) else { continue }
                let foldedStem = RecognitionVocabulary.fold(stem)
                let parts = foldedStem.split { $0 == "-" || $0 == "." }
                let firstPart = String(parts.first ?? Substring(foldedStem))
                let lastPart = String(parts.last ?? Substring(foldedStem))
                let prefixKey = String(firstPart.prefix(min(3, firstPart.count)))
                let suffixKey = String(lastPart.suffix(min(3, lastPart.count)))
                let preserveLowercaseMidSentence = RecognitionVocabulary.preservesLowercaseCommonNoun(term)
                cyrillic.append(CyrillicRule(stem: stem, preserveLowercaseMidSentence: preserveLowercaseMidSentence,
                                             expression: expression, prefixKey: prefixKey, suffixKey: suffixKey))
            }
            cyrillicRules = cyrillic
            var byFolded: [String: String] = [:]
            for term in terms where !term.contains(where: \.isWhitespace) {
                let folded = RecognitionVocabulary.fold(term)
                if byFolded[folded] == nil { byFolded[folded] = term }
                for form in RecognitionVocabulary.cyrillicInflections(of: term) {
                    let f = RecognitionVocabulary.fold(form)
                    if byFolded[f] == nil { byFolded[f] = form }
                }
            }
            explicitByFolded = byFolded
        }
    }

    private static let preparedCache = BoundedCache<Data, PreparedVocabulary>(countLimit: 32)
    private static let singleTermPreparedCache = BoundedCache<Data, PreparedVocabulary>(countLimit: 4096)

    private static func prepared(for vocabulary: String) -> PreparedVocabulary {
        let key = Data(vocabulary.utf8)
        let isSingleTerm = !vocabulary.contains(where: { $0 == "," || $0 == ";" || $0 == "\n" })
        let cache = isSingleTerm ? singleTermPreparedCache : preparedCache
        return cache.value(forKey: key) {
            PreparedVocabulary(vocabulary)
        }
    }

    static func abbreviationFamilies(for vocabulary: String) -> AbbreviationFamilies {
        prepared(for: vocabulary).families
    }

    private final class ContainsRule {
        let acronym: Bool
        let requiresExactCase: Bool
        let exactCaseAnySubstrings: [String]
        let foldedAnySubstrings: [String]
        let foldedAllSubstrings: [String]
        let expression: NSRegularExpression

        init?(term: String) {
            let body: String
            let acronym = AbbreviationFamilies.isBase(term)
            let requiresExactCase = acronym && (AbbreviationFamilies.isRussianFunctionWord(term) || AbbreviationFamilies.isRussianNumeralHomograph(term))
            var exactAny: [String] = []
            var foldedAny: [String] = []
            var foldedAll: [String] = []
            func isSimpleKey(_ s: String) -> Bool {
                !s.isEmpty && s.unicodeScalars.allSatisfy { v in
                    (0x30...0x39).contains(v.value) || (0x61...0x7A).contains(v.value)
                        || (0x430...0x44F).contains(v.value)
                }
            }
            if acronym {
                let rawAliases = AbbreviationFamilies.aliases(for: term)
                let aliases: String
                if RecognitionVocabulary.numericForms(for: term) != nil {
                    let digits = String(term.prefix(while: \.isNumber))
                    let escapedDigits = NSRegularExpression.escapedPattern(for: digits)
                    let stems = rawAliases.map { NSRegularExpression.escapedPattern(for: String($0.dropFirst(digits.count))) }
                        .joined(separator: "|")
                    aliases = escapedDigits + #"[\p{Zs}\t]*"# + "(?:" + stems + ")"
                } else {
                    aliases = rawAliases.map(NSRegularExpression.escapedPattern).joined(separator: "|")
                }
                let base = requiresExactCase ? "(?-i:\(aliases))" : "(?:\(aliases))"
                body = base + AbbreviationFamilies.writtenEndingPattern(numeric: term.first?.isNumber == true) + "?"
                if requiresExactCase {
                    if rawAliases.allSatisfy({ !$0.isEmpty }) { exactAny = rawAliases }
                } else {
                    let foldedAliases: [String]
                    if RecognitionVocabulary.numericForms(for: term) != nil {
                        let digitsCount = term.prefix(while: \.isNumber).count
                        foldedAliases = rawAliases.map { RecognitionVocabulary.fold(String($0.dropFirst(digitsCount))) }
                    } else {
                        foldedAliases = rawAliases.map(RecognitionVocabulary.fold)
                    }
                    if !foldedAliases.isEmpty && foldedAliases.allSatisfy(isSimpleKey) {
                        foldedAny = foldedAliases
                    }
                }
            } else if let (stem, endings) = RecognitionVocabulary.cyrillicForm(term) {
                body = RecognitionVocabulary.spellingPattern(stem) + "(?:" + endings.joined(separator: "|") + ")"
                let parts = RecognitionVocabulary.fold(stem)
                    .split { $0 == "-" || $0 == "." }.map(String.init)
                if !parts.isEmpty && parts.allSatisfy(isSimpleKey) {
                    foldedAll = parts
                }
            } else {
                let parts = term.split(whereSeparator: \.isWhitespace).map(String.init)
                body = parts.map(RecognitionVocabulary.escapedTokenPattern(for:))
                    .joined(separator: #"\s+"#) + #"(?:['’]?(?:ками|кой|ках|кам|ка|ку|ке|ки|ами|ями|ого|ому|ов|ом|ем|ам|ах|ям|ях|а|у|е|ы|и))?"#
                let foldedParts = parts.map(RecognitionVocabulary.fold)
                if !foldedParts.isEmpty && foldedParts.allSatisfy(isSimpleKey) {
                    foldedAll = foldedParts
                }
            }
            let leading = requiresExactCase
                ? #"(?<![\p{L}\p{M}\p{N}_/@\\\-‐‑])(?<![\p{L}\p{M}\p{N}]['’])"# : #"(?<![\p{L}\p{M}\p{N}])"#
            let trailing = requiresExactCase
                ? #"(?![\p{L}\p{M}\p{N}_/@\\\-‐‑])(?!['’][\p{L}\p{M}\p{N}])"# : #"(?![\p{L}\p{M}\p{N}])"#
            let pattern = leading + "(?:" + body + ")" + trailing
            guard let expression = RecognitionVocabulary.expression(for: pattern) else { return nil }
            self.acronym = acronym
            self.requiresExactCase = requiresExactCase
            self.exactCaseAnySubstrings = exactAny
            self.foldedAnySubstrings = foldedAny
            self.foldedAllSubstrings = foldedAll
            self.expression = expression
        }
    }

    private static let containsRuleCache: NSCache<NSData, ContainsRule> = {
        let cache = NSCache<NSData, ContainsRule>()
        cache.countLimit = 2048
        return cache
    }()

    private static func containsRule(for term: String) -> ContainsRule? {
        let key = Data(term.utf8) as NSData
        if let cached = containsRuleCache.object(forKey: key) { return cached }
        guard let built = ContainsRule(term: term) else { return nil }
        containsRuleCache.setObject(built, forKey: key)
        return built
    }

    private static func multiWordRanges(in text: String, folded: String, rules: [PreparedVocabulary.DirectRule]) -> [NSRange] {
        guard !rules.isEmpty else { return [] }
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        var ranges: [NSRange] = []
        for rule in rules {
            if !rule.requiredSubstrings.isEmpty && !rule.requiredSubstrings.contains(where: folded.contains) {
                continue
            }
            for match in rule.expression.matches(in: text, range: fullRange) {
                ranges.append(match.range)
            }
        }
        return ranges
    }

    static func apply(to text: String, vocabulary: String) -> String {
        guard !text.isEmpty, !vocabulary.isEmpty else { return text }
        let vocab = prepared(for: vocabulary)
        let phraseRanges: [NSRange]
        let initialFolded: String?
        if vocab.multiWordRules.isEmpty {
            phraseRanges = []
            initialFolded = nil
        } else {
            let f = fold(text)
            initialFolded = f
            phraseRanges = multiWordRanges(in: text, folded: f, rules: vocab.multiWordRules)
        }
        var result = vocab.families.normalize(in: text, protecting: phraseRanges)
        result = normalizeMixedScriptTokens(in: result, explicitByFolded: vocab.explicitByFolded, protecting: phraseRanges)
        var folded = (result == text ? initialFolded : nil) ?? fold(result)
        for rule in vocab.directRules {
            if !rule.requiredSubstrings.isEmpty && !rule.requiredSubstrings.contains(where: folded.contains) {
                continue
            }
            let ns = result as NSString
            let matches = rule.expression.matches(in: result, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var protected = TranscriptOrthography.literalRanges(in: result)
            if !rule.isMultiWord && !vocab.multiWordRules.isEmpty {
                protected += multiWordRanges(in: result, folded: folded, rules: vocab.multiWordRules)
            }
            let output = NSMutableString(string: result)
            var changed = false
            if rule.numericAcronym {
                for match in matches.reversed()
                where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    let source = ns.substring(with: match.range)
                    let range = match.range(at: 2)
                    let suffix = range.location == NSNotFound ? "" : ns.substring(with: range)
                    let sourceBase = (range.location == NSNotFound || range.location < match.range.location)
                        ? source
                        : ns.substring(with: NSRange(location: match.range.location, length: range.location - match.range.location))
                    guard (!vocab.families.isExplicit(source) || AbbreviationFamilies.key(source) == AbbreviationFamilies.key(rule.term)),
                          (!vocab.families.isExplicit(sourceBase) || AbbreviationFamilies.key(sourceBase) == AbbreviationFamilies.key(rule.term)) else { continue }
                    if suffix.first.map(AbbreviationFamilies.hyphens.contains) == true,
                       let span = Range(match.range, in: result),
                       result[span.upperBound...].first.map(AbbreviationFamilies.hyphens.contains) == true { continue }
                    let written = rule.digits + ns.substring(with: match.range(at: 1)) + suffix
                    guard let form = vocab.families.known(written), form.base == rule.term else { continue }
                    output.replaceCharacters(in: match.range, with: form.text)
                    changed = true
                }
            } else {
                for match in matches.reversed()
                where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    output.replaceCharacters(in: match.range, with: sentenceCase(
                        rule.term,
                        replacing: match.range,
                        in: result,
                        preserveLowercaseMidSentence: rule.preserveLowercaseMidSentence
                    ))
                    changed = true
                }
            }
            if changed {
                result = output as String
                folded = fold(result)
            }
        }
        result = normalizeCyrillicSpelling(in: result, folded: folded, rules: vocab.cyrillicRules, multiWordRules: vocab.multiWordRules)
        if result.contains("СТО") {
            let protectedSto = TranscriptOrthography.literalRanges(in: result)
                + multiWordRanges(in: result, folded: fold(result), rules: vocab.multiWordRules)
            result = TranscriptOrthography.normalizeNumericSto(in: result, protecting: protectedSto)
        }
        if result.contains("2ГИС") || result.contains("2GIS") {
            let protectedLoc = TranscriptOrthography.literalRanges(in: result)
                + multiWordRanges(in: result, folded: fold(result), rules: vocab.multiWordRules)
            result = TranscriptOrthography.normalizeTwoGisLocative(in: result, protecting: protectedLoc)
        }
        return result
    }

    private static let cardinalForms = [
        ["ноль", "нуля", "нулю", "нулём", "нуле"],
        ["один", "одна", "одно", "одного", "одному", "одним", "одной"],
        ["два", "две", "двух", "двум", "двумя", "дву"],
        ["три", "трёх", "трём", "тремя"],
        ["четыре", "четырёх", "четырём", "четырьмя"],
        ["пять", "пяти", "пятью"], ["шесть", "шести", "шестью"],
        ["семь", "семи", "семью"], ["восемь", "восьми", "восемью"],
        ["девять", "девяти", "девятью"], ["десять", "десяти", "десятью"],
        ["одиннадцать", "одиннадцати", "одиннадцатью"], ["двенадцать", "двенадцати", "двенадцатью"],
        ["тринадцать", "тринадцати", "тринадцатью"], ["четырнадцать", "четырнадцати", "четырнадцатью"],
        ["пятнадцать", "пятнадцати", "пятнадцатью"], ["шестнадцать", "шестнадцати", "шестнадцатью"],
        ["семнадцать", "семнадцати", "семнадцатью"], ["восемнадцать", "восемнадцати", "восемнадцатью"],
        ["девятнадцать", "девятнадцати", "девятнадцатью"], ["двадцать", "двадцати", "двадцатью"]
    ]

    /// Cardinal numeral forms used as prefixes of an explicit numeric acronym.
    static func numericForms(for term: String) -> [String]? {
        let digits = term.prefix(while: \.isNumber)
        guard let number = Int(digits), cardinalForms.indices.contains(number) else { return nil }
        let acronym = term.dropFirst(digits.count)
        guard (2...8).contains(acronym.count),
              acronym.allSatisfy(\.isLetter), acronym == acronym.uppercased(), acronym != acronym.lowercased() else { return nil }
        return cardinalForms[number]
    }

    private static func normalizeMixedScriptTokens(
        in text: String,
        explicitByFolded: [String: String],
        protecting phraseRanges: [NSRange]
    ) -> String {
        guard !explicitByFolded.isEmpty else { return text }
        var hasLatin = false
        var hasCyrillic = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (65...90).contains(v) || (97...122).contains(v) { hasLatin = true }
            else if (0x410...0x44F).contains(v) || v == 0x401 || v == 0x451 || v == 0x406 || v == 0x456 { hasCyrillic = true }
            if hasLatin && hasCyrillic { break }
        }
        guard hasLatin && hasCyrillic else { return text }
        var replacements: [(NSRange, String)] = []
        var cachedProtected: [NSRange]?
        scanWordTokens(in: text) { word, range, _ in
            guard let variants = mixedScriptHomoglyphVariants(of: word) else { return }
            for variant in variants {
                let folded = fold(variant)
                if let canonical = explicitByFolded[folded] {
                    if cachedProtected == nil {
                        cachedProtected = TranscriptOrthography.literalRanges(in: text) + phraseRanges
                    }
                    guard !cachedProtected!.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
                    let rendered = sentenceCase(canonical, replacing: range, in: text)
                    if rendered != word {
                        replacements.append((range, rendered))
                    }
                    return
                }
            }
        }
        guard !replacements.isEmpty else { return text }
        let output = NSMutableString(string: text)
        for (range, replacement) in replacements.reversed() {
            output.replaceCharacters(in: range, with: replacement)
        }
        return output as String
    }

    private static func normalizeCyrillicSpelling(
        in text: String,
        folded initialFolded: String,
        rules: [PreparedVocabulary.CyrillicRule],
        multiWordRules: [PreparedVocabulary.DirectRule]
    ) -> String {
        var result = text
        var folded = initialFolded
        for rule in rules {
            guard folded.contains(rule.prefixKey), folded.contains(rule.suffixKey) else { continue }
            let ns = result as NSString
            let matches = rule.expression.matches(in: result, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let output = NSMutableString(string: result)
            var protected = TranscriptOrthography.literalRanges(in: result)
            if !multiWordRules.isEmpty {
                protected += multiWordRanges(in: result, folded: folded, rules: multiWordRules)
            }
            var changed = false
            for match in matches.reversed()
            where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                let ending = match.range(at: 1)
                let suffix = ending.location == NSNotFound ? "" : ns.substring(with: ending).lowercased()
                output.replaceCharacters(in: match.range, with: sentenceCase(
                    rule.stem + suffix,
                    replacing: match.range,
                    in: result,
                    preserveLowercaseMidSentence: rule.preserveLowercaseMidSentence
                ))
                changed = true
            }
            if changed {
                result = output as String
                folded = fold(result)
            }
        }
        return result
    }

    struct ContainsTerm {
        let term: String
        private let rule: ContainsRule?

        init(_ term: String) {
            self.term = term
            rule = term.isEmpty ? nil : containsRule(for: term)
        }

        /// Exact dictionary spelling and regular endings, never a phonetic guess.
        func matches(in text: String, foldedText: String? = nil) -> Bool {
            guard !text.isEmpty, let rule else { return false }
            if !rule.exactCaseAnySubstrings.isEmpty {
                guard rule.exactCaseAnySubstrings.contains(where: text.contains) else { return false }
            } else if !rule.foldedAnySubstrings.isEmpty {
                let folded = foldedText ?? fold(text)
                guard rule.foldedAnySubstrings.contains(where: folded.contains) else { return false }
            } else if !rule.foldedAllSubstrings.isEmpty {
                let folded = foldedText ?? fold(text)
                guard rule.foldedAllSubstrings.allSatisfy(folded.contains) else { return false }
            }
            let range = NSRange(text.startIndex..., in: text)
            if !rule.acronym { return rule.expression.firstMatch(in: text, range: range) != nil }
            return rule.expression.matches(in: text, range: range).contains { match in
                guard let indices = Range(match.range, in: text) else { return false }
                var token = String(text[indices])
                if numericForms(for: term) != nil {
                    let digits = token.prefix(while: \.isNumber)
                    let rest = token.dropFirst(digits.count).drop(while: { $0 == "\t" || $0.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) } })
                    token = String(digits) + String(rest)
                }
                return AbbreviationFamilies.parse(token, as: term) != nil
            }
        }
    }

    static func contains(_ term: String, in text: String, foldedText: String? = nil) -> Bool {
        !text.isEmpty && ContainsTerm(term).matches(in: text, foldedText: foldedText)
    }

    static func establishPrecheckKeys(for term: String) -> (anyOf: [String], allOf: [String])? {
        func isSimpleKey(_ s: String) -> Bool {
            !s.isEmpty && s.unicodeScalars.allSatisfy { v in
                (0x30...0x39).contains(v.value) || (0x61...0x7A).contains(v.value)
                    || (0x430...0x44F).contains(v.value)
            }
        }
        if numericForms(for: term) != nil {
            let digits = String(term.prefix(while: \.isNumber))
            let stems = AbbreviationFamilies.aliases(for: term)
                .map { fold(String($0.dropFirst(digits.count))) }
                .filter { !$0.isEmpty }
            return (!stems.isEmpty && stems.allSatisfy(isSimpleKey)) ? (stems, []) : nil
        }
        if AbbreviationFamilies.isBase(term) {
            let aliases = AbbreviationFamilies.aliases(for: term).map(fold)
            return (!aliases.isEmpty && aliases.allSatisfy(isSimpleKey)) ? (aliases, []) : nil
        }
        if let (stem, _) = cyrillicForm(term) {
            let folded = fold(stem)
            let parts = folded.split { $0 == "-" || $0 == "." }.map(String.init)
            guard let first = parts.first, let last = parts.last,
                  isSimpleKey(first), isSimpleKey(last) else { return nil }
            let prefix = String(first.prefix(min(3, first.count)))
            let suffix = String(last.suffix(min(3, last.count)))
            return ([], prefix == suffix ? [prefix] : [prefix, suffix])
        }
        let parts = term.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !parts.isEmpty, parts.allSatisfy(isSimpleKey) else { return nil }
        return ([], parts)
    }

    private static let cyrillicInflectionsCache = BoundedCache<Data, [String]>(countLimit: 4096)
    private static let cyrillicInflectedFormsCache = BoundedCache<Data, Set<String>>(countLimit: 4096)
    private static let cyrillicBaseStemsCache = BoundedCache<Data, [String]>(countLimit: 4096)

    static func cyrillicInflections(of term: String) -> [String] {
        cyrillicInflectionsCache.value(forKey: Data(term.utf8)) {
            guard let (stem, endings) = cyrillicForm(term) else { return [] }
            return endings.map { stem + $0 }
        }
    }

    /// All folded lowercase (`ё->е`) Cyrillic case forms for `base` using the
    /// full `-а`/`-я`/`-ь`/consonant paradigms without a 6-letter minimum.
    static func cyrillicInflectedForms(for base: String) -> Set<String> {
        cyrillicInflectedFormsCache.value(forKey: Data(base.utf8)) {
            let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }
            let inflections = cyrillicInflections(of: trimmed)
            guard !inflections.isEmpty else { return [] }
            return Set(inflections.map(fold))
        }
    }

    /// Candidate folded base stems obtained by stripping `-а`/`-я`/`-ь`/consonant
    /// case endings from an observed Cyrillic `form`.
    static func cyrillicBaseStems(for form: String) -> [String] {
        cyrillicBaseStemsCache.value(forKey: Data(form.utf8)) {
            computeCyrillicBaseStems(for: form)
        }
    }

    private static let cyrillicToLatinHomoglyphs: [Character: Character] = [
        "А": "A", "а": "a", "В": "B", "Е": "E", "е": "e", "К": "K", "к": "k",
        "М": "M", "м": "m", "Н": "H", "О": "O", "о": "o", "Р": "P", "р": "p",
        "С": "C", "с": "c", "Т": "T", "т": "t", "У": "Y", "у": "y", "Х": "X", "х": "x",
        "І": "I", "і": "i"
    ]
    private static let latinToCyrillicHomoglyphs: [Character: Character] = [
        "A": "А", "a": "а", "B": "В", "E": "Е", "e": "е", "K": "К", "k": "к",
        "M": "М", "m": "м", "H": "Н", "O": "О", "o": "о", "P": "Р", "p": "р",
        "C": "С", "c": "с", "T": "Т", "t": "т", "Y": "У", "y": "у", "X": "Х", "x": "х"
    ]
    private static let cyrillicToLatinPhoneticSlips: [Character: Character] = [
        "А": "A", "а": "a", "Б": "B", "б": "b", "В": "V", "в": "v", "Г": "G", "г": "g",
        "Д": "D", "д": "d", "Е": "E", "е": "e", "З": "Z", "з": "z", "И": "I", "и": "i",
        "К": "K", "к": "k", "Л": "L", "л": "l", "М": "M", "м": "m", "Н": "N", "н": "n",
        "О": "O", "о": "o", "П": "P", "п": "p", "Р": "R", "р": "r", "С": "S", "с": "s",
        "Т": "T", "т": "t", "У": "U", "у": "u", "Ф": "F", "ф": "f", "Х": "H", "х": "h"
    ]
    private static let latinToCyrillicPhoneticSlips: [Character: Character] = [
        "A": "А", "a": "а", "B": "Б", "b": "б", "C": "С", "c": "с", "D": "Д", "d": "д",
        "E": "Е", "e": "е", "F": "Ф", "f": "ф", "G": "Г", "g": "г", "H": "Н", "h": "н",
        "I": "И", "i": "и", "K": "К", "k": "к", "L": "Л", "l": "л", "M": "М", "m": "м",
        "N": "Н", "n": "н", "O": "О", "o": "о", "P": "П", "p": "п", "R": "Р", "r": "р",
        "S": "С", "s": "с", "T": "Т", "t": "т", "U": "У", "u": "у", "V": "В", "v": "в",
        "X": "Х", "x": "х", "Y": "У", "y": "у", "Z": "З", "z": "з"
    ]

    /// Converts visually mixed Cyrillic+Latin stems (e.g. `рps` -> `rps`,
    /// `СRM'ку` -> `CRM'ку`, `2ГИS` -> `2ГИС`) to single-script candidates.
    /// Returns nil for pure-script stems or normal Latin stems with a Russian suffix.
    static func mixedScriptHomoglyphVariants(of token: String) -> [String]? {
        guard !token.isEmpty else { return nil }
        let stemRange: Range<String.Index>
        let suffix: Substring
        if let apos = token.lastIndex(where: { $0 == "'" || $0 == "’" }) {
            stemRange = token.startIndex..<apos
            suffix = token[apos...]
        } else {
            stemRange = token.startIndex..<token.endIndex
            suffix = ""
        }
        let stem = token[stemRange]
        var hasLatin = false
        var hasCyrillic = false
        for scalar in stem.unicodeScalars {
            let v = scalar.value
            if (65...90).contains(v) || (97...122).contains(v) {
                hasLatin = true
            } else if (0x410...0x44F).contains(v) || v == 0x401 || v == 0x451 || v == 0x406 || v == 0x456 {
                hasCyrillic = true
            }
            if hasLatin && hasCyrillic { break }
        }
        guard hasLatin && hasCyrillic else { return nil }
        // Keep genuine Latin-acronym + fused lowercase Cyrillic ending (e.g. `LLMки`, `APIшку`)
        // untouched unless the Latin portion itself has mixed-script letters.
        let coreStem: Substring
        let fusedSuffix: Substring
        if suffix.isEmpty,
           let lastLatin = stem.lastIndex(where: { ch in
               ch.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
           }),
           stem.index(after: lastLatin) < stem.endIndex {
            let afterLatin = stem[stem.index(after: lastLatin)...]
            if afterLatin.allSatisfy(\.isLowercase),
               AbbreviationFamilies.ending(String(afterLatin), numeric: stem.first?.isNumber == true) != nil {
                coreStem = stem[..<stem.index(after: lastLatin)]
                fusedSuffix = afterLatin
            } else {
                coreStem = stem
                fusedSuffix = ""
            }
        } else {
            coreStem = stem
            fusedSuffix = ""
        }
        var coreHasLatin = false
        var coreHasCyrillic = false
        for scalar in coreStem.unicodeScalars {
            let v = scalar.value
            if (65...90).contains(v) || (97...122).contains(v) { coreHasLatin = true }
            else if (0x410...0x44F).contains(v) || v == 0x401 || v == 0x451 || v == 0x406 || v == 0x456 { coreHasCyrillic = true }
        }
        guard coreHasLatin && coreHasCyrillic else { return nil }

        var variants: [String] = []
        var seenVariants: Set<String> = []
        func appendVariant(_ text: String) {
            if seenVariants.insert(text).inserted { variants.append(text) }
        }
        func mapToLatin(using table: [Character: Character]) {
            var out = ""
            out.reserveCapacity(coreStem.count)
            for ch in coreStem {
                if let mapped = table[ch] {
                    out.append(mapped)
                } else if ch.unicodeScalars.allSatisfy({ $0.value < 0x80 }) {
                    out.append(ch)
                } else {
                    return
                }
            }
            appendVariant(out + fusedSuffix + suffix)
        }
        func mapToCyrillic(using table: [Character: Character]) {
            var out = ""
            out.reserveCapacity(coreStem.count)
            for ch in coreStem {
                if let mapped = table[ch] {
                    out.append(mapped)
                } else if ch.unicodeScalars.allSatisfy({
                    (0x410...0x44F).contains($0.value) || $0.value == 0x401 || $0.value == 0x451
                        || ($0.value >= 0x30 && $0.value <= 0x39) || $0.value == 0x2D
                }) {
                    out.append(ch)
                } else {
                    return
                }
            }
            appendVariant(out + fusedSuffix + suffix)
        }
        mapToLatin(using: cyrillicToLatinHomoglyphs)
        mapToCyrillic(using: latinToCyrillicHomoglyphs)
        mapToLatin(using: cyrillicToLatinPhoneticSlips)
        mapToCyrillic(using: latinToCyrillicPhoneticSlips)
        return variants.isEmpty ? nil : variants
    }

    private static func computeCyrillicBaseStems(for form: String) -> [String] {
        let folded = fold(form.trimmingCharacters(in: .whitespacesAndNewlines))
        guard folded.count >= 3, folded.unicodeScalars.allSatisfy({
            (0x430...0x44f).contains($0.value) || $0.value == 45 || $0.value == 46
        }) else { return [] }
        if folded.contains(".") {
            let parts = folded.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts.allSatisfy({ $0.count >= 3 && !$0.contains("-") }) else { return [] }
        }
        var seen: Set<String> = []
        var stems: [String] = []
        func append(_ stem: String) {
            if seen.insert(stem).inserted { stems.append(stem) }
        }
        let consonantEndings = ["ами", "ам", "ах", "ов", "ом", "а", "у", "е", "ы", "и", ""]
        let aEndings = ["ами", "ам", "ах", "ою", "ой", "ею", "ей", "а", "ы", "и", "е", "у"]
        let yaEndings = ["ями", "ям", "ях", "ею", "ей", "я", "и", "е", "ю"]
        let softEndings = ["ями", "ям", "ях", "ем", "ей", "ь", "я", "ю", "е", "и"]
        let yEndings = ["ями", "ям", "ях", "ев", "ем", "й", "я", "ю", "е", "и"]
        let yStemVowels: Set<Character> = Set("аеёэуюя")
        let stemConsonants = "бвгджзклмнпрстфхцчшщ"
        for ending in consonantEndings where folded.hasSuffix(ending) {
            let stem = String(folded.dropLast(ending.count))
            if stem.count >= 3, let last = stem.last, stemConsonants.contains(last) {
                append(stem)
            }
        }
        for ending in aEndings where folded.hasSuffix(ending) {
            let stem = String(folded.dropLast(ending.count))
            if stem.count >= 2 {
                append(stem + "а")
            }
        }
        for ending in yaEndings where folded.hasSuffix(ending) {
            let stem = String(folded.dropLast(ending.count))
            if stem.count >= 2 {
                append(stem + "я")
            }
        }
        for ending in softEndings where folded.hasSuffix(ending) {
            let stem = String(folded.dropLast(ending.count))
            if stem.count >= 2 {
                append(stem + "ь")
            }
        }
        for ending in yEndings where folded.hasSuffix(ending) {
            let stem = String(folded.dropLast(ending.count))
            if stem.count >= 2, let last = stem.last, yStemVowels.contains(last) {
                append(stem + "й")
            }
        }
        append(folded)
        return stems
    }

    private static let cyrillicYStemVowels: Set<Character> = Set("аеёэуюяАЕЁЭУЮЯ")

    static func cyrillicForm(_ term: String) -> (stem: String, endings: [String])? {
        guard term.count >= 3, term != term.uppercased(), term.unicodeScalars.allSatisfy({
            (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 || $0.value == 45 || $0.value == 46
        }) else { return nil }
        if term.contains(".") {
            let parts = term.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts.allSatisfy({ $0.count >= 3 && !$0.contains("-") }) else { return nil }
        }
        if term.hasSuffix("а") { return (String(term.dropLast()), ["ами", "ам", "ах", "ою", "ой", "ею", "ей", "а", "ы", "и", "е", "у"]) }
        if term.hasSuffix("я") { return (String(term.dropLast()), ["ями", "ям", "ях", "ею", "ей", "я", "и", "е", "ю"]) }
        if term.hasSuffix("ь") { return (String(term.dropLast()), ["ями", "ям", "ях", "ем", "ей", "ь", "я", "ю", "е", "и"]) }
        if term.hasSuffix("й"), let prev = term.dropLast().last, cyrillicYStemVowels.contains(prev) {
            return (String(term.dropLast()), ["ями", "ям", "ях", "ев", "ем", "й", "я", "ю", "е", "и"])
        }
        return (term, term.last.map { "бвгджзклмнпрстфхцчшщ".contains($0) } == true
                ? ["ами", "ам", "ах", "ов", "ом", "а", "у", "е", "ы", "и", ""] : [""])
    }

    private static let commonITNounStems: Set<String> = [
        "пуш", "фич", "бриф", "релиз", "спринт", "таск", "баг", "фикс",
        "деплой", "мердж", "стейдж", "бэклог", "беклог", "стендап", "митап",
        "оффер", "онбординг", "промпт", "токен", "продакт", "проджект",
        "апдейт", "роутер", "хедер", "кеш", "кэш", "лид", "тренд", "скрипт",
        "сервер", "клиент", "синк", "стор", "дашборд", "ревшер", "рефшер", "аквиз",
        "скоуп", "драфт", "флоу", "трек", "пилот", "инсайт", "през",
        "бэкенд", "фронтенд", "дедлайн", "роадмап", "воркшоп",
        "дискавери", "деливери", "матчинг", "ретеншн", "эквайринг",
        "ассистент", "агент"
    ]

    static func isCommonITNoun(_ foldedWord: String) -> Bool {
        if commonITNounStems.contains(foldedWord) { return true }
        return cyrillicBaseStems(for: foldedWord).contains(where: commonITNounStems.contains)
    }

    private static func preservesLowercaseCommonNoun(_ term: String) -> Bool {
        guard term.count >= 3,
              term.first?.isUppercase == true,
              term.dropFirst().allSatisfy(\.isLowercase),
              term.unicodeScalars.allSatisfy({ (0x410...0x44F).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 }) else {
            return false
        }
        let folded = fold(term)
        guard !TranscriptTerms.isKnownEntityForm(folded),
              !TranscriptTerms.hasRussianSurnameEnding(folded) else {
            return false
        }
        if TranscriptTerms.isCommonRussianWord(folded) || commonITNounStems.contains(folded) {
            return true
        }
        if let (stem, _) = cyrillicForm(term) {
            if commonITNounStems.contains(fold(stem)) { return true }
        }
        return false
    }

    private static func isAtSentenceStart(_ index: String.Index, in text: String) -> Bool {
        let line = text[..<index].reversed().prefix { $0 != "\n" && $0 != "\r" }.reversed()
        let preceding = line.last { !$0.isWhitespace && !"«“\"'([—".contains($0) }
        return preceding == nil || preceding.map({ ".!?…".contains($0) }) == true
    }

    private static func sentenceCase(
        _ spelling: String,
        replacing range: NSRange,
        in text: String,
        preserveLowercaseMidSentence: Bool = false
    ) -> String {
        guard let source = Range(range, in: text) else { return spelling }
        if spelling.first?.isUppercase == true {
            guard preserveLowercaseMidSentence,
                  text[source].first?.isLowercase == true,
                  !isAtSentenceStart(source.lowerBound, in: text) else { return spelling }
            return spelling.prefix(1).lowercased() + spelling.dropFirst()
        }
        guard spelling.first?.isLowercase == true, cyrillicForm(spelling) != nil,
              text[source].first?.isUppercase == true,
              isAtSentenceStart(source.lowerBound, in: text) else { return spelling }
        return spelling.prefix(1).uppercased() + spelling.dropFirst()
    }

    static func fold(_ text: String) -> String {
        let lower = text.lowercased()
        let hasYo = lower.contains("ё")
        let hasCurly = lower.contains("’")
        if !hasYo && !hasCurly { return lower }
        var res = hasYo ? lower.replacingOccurrences(of: "ё", with: "е") : lower
        if hasCurly { res = res.replacingOccurrences(of: "’", with: "'") }
        return res
    }

    private static func escapedTokenPattern(for word: String) -> String {
        word.map { character in
            switch character {
            case "е", "ё": return "[её]"
            case "Е", "Ё": return "[ЕЁ]"
            case "'", "’": return "['’]"
            default: return NSRegularExpression.escapedPattern(for: String(character))
            }
        }.joined()
    }

    private static func spellingKey(_ text: String) -> String {
        fold(text.filter { !$0.isWhitespace && $0 != "-" && $0 != "." })
    }

    private static func spellingPattern(_ text: String) -> String {
        text.map { character in
            if character == "ё" || character == "Ё" { return "[её]" }
            if character == "-" { return #"(?:[-‐‑]|\s+)?"# }
            if character == "." { return #"(?:\.|\s+|[-‐‑])"# }
            return NSRegularExpression.escapedPattern(for: String(character))
        }.joined()
    }
}
