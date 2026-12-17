import Foundation

public enum TranscriptOrthography {
    // The context-free dictionary contains only unambiguous forms.
    private static let fallbackYoSpellings = Dictionary(uniqueKeysWithValues: [
        "ещё", "даёшь", "даёт", "даём", "даёте", "даётся",
        "идёшь", "идёт", "идём", "идёте", "придёшь", "придёт", "придём", "придёте",
        "пойдёшь", "пойдёт", "пойдём", "пойдёте", "живёшь", "живёт", "живём", "живёте",
        "учёт", "учёта", "учёту", "учётом", "учёте",
        "отчёт", "отчёта", "отчёту", "отчётом", "отчёте", "отчёты", "отчётов", "отчётам", "отчётами", "отчётах",
        "расчёт", "расчёта", "расчёту", "расчётом", "расчёте", "расчёты", "расчётов", "расчётам", "расчётами", "расчётах",
        "лёха", "лёхи", "лёхе", "лёху", "лёхой", "лёша", "серёга", "серёжа", "артём", "алёна", "фёдор", "пётр",
    ].map { ($0.replacingOccurrences(of: "ё", with: "е"), $0) })

    private static let yoSpellings: [String: String] = {
        guard let url = yoWordformsURL(), let compressed = NSData(contentsOf: url),
              let data = try? compressed.decompressed(using: .zlib),
              let text = String(data: data as Data, encoding: .utf8), !text.isEmpty else { return fallbackYoSpellings }
        let forms = text.split(separator: "\n")
        var result = [String: String](minimumCapacity: forms.count)
        for form in forms {
            let canonical = String(form)
            result[canonical.replacingOccurrences(of: "ё", with: "е")] = canonical
        }
        return result
    }()

    private static func yoWordformsURL() -> URL? {
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: "PisaYoWords", withExtension: "deflate")
        #else
        return Bundle.main.url(forResource: "PisaYoWords", withExtension: "deflate")
            ?? Bundle.main.executableURL?.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/PisaYoWords.deflate")
        #endif
    }

    private static let candidates: NSRegularExpression = {
        let separator = #"(?:\p{Zs}+|\p{Zs}*[-‐‑]\p{Zs}*)"#
        let focus = "(?:focus|фокус)" + separator + "(групп(?:ами|ах|ам|ою|ой|а|ы|е|у)?)"
        let idea = "(иде(?:ями|ях|ям|ей|ею|я|и|е|ю|й))" + separator + "(?:fix|фикс)"
        let yo = "([а-яё]*е[а-яё]*)"
        let filler = "(uh" + separator + "huh|mm" + separator + "hmm|uhhuh|uhum|hmm|hm|mmhmm|mhm|uh|huh|um|ah|oh|ajá|yeah|yep|yes|ok|okay)"
        let alternatives = [focus, idea, "sorry|сори", yo, filler].joined(separator: "|")
        let pattern = #"(?i)(?<![\p{L}\p{N}_/\\@])(?:"# + alternatives + #")(?![\p{L}\p{N}_/\\@])"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    private struct YoContext {
        let spelling: String
        let before: NSRegularExpression?
        let after: NSRegularExpression?

        init(_ spelling: String, before: String? = nil, after: String? = nil) {
            self.spelling = spelling
            self.before = before.map {
                try! NSRegularExpression(pattern: #"(?i)(?<![\p{L}\p{N}_])(?:"# + $0 + #")\h+$"#) // perf-checked: existing tech debt — static ё context compiles the before pattern once
            }
            self.after = after.map {
                try! NSRegularExpression(pattern: #"(?i)^(?:"# + $0 + ")") // perf-checked: existing tech debt — static ё context compiles the after pattern once
            }
        }

        func matches(before preceding: String, after following: String) -> Bool {
            func matches(_ pattern: NSRegularExpression?, _ text: String) -> Bool {
                guard let pattern else { return true }
                return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
            return matches(before, preceding) && matches(after, following)
        }
    }

    private static let contextualYoSpellings: [String: [YoContext]] = [
        "все": [
            YoContext("всё", before: #"вот\h+(?:это|и)|на\h+этом|это|и"#, after: #"\h*$"#),
            YoContext("всё", after: #"[-‐‑]таки\b|\h+(?:остальное|готово|сделано|получилось|закончилось|началось|работает)\b"#),
            YoContext("всё", after: #"\h+(?:ясно|понятно|нормально|хорошо|правильно|отлично)\h*(?=$|[,;:—–])"#),
            YoContext("всё", before: "я|ты|он|она|оно", after: #"\h+ещ[её]\b"#),
            YoContext("всё", before: "мне|тебе|ему|ей|нам|вам|им", after: #"\h+равно\b"#),
        ],
        "черт": [YoContext("чёрт", after: #"\h+(?:с\h+(?:ним|ней|ними|тобой|вами|этим)|(?:его\h+)?знает|побери|возьми)\b"#)],
        "нее": [YoContext("неё", before: "у|для|из|от|до|без|из-за|возле|вокруг|около|на|про|за|в|через|под")],
        "чем": [YoContext("чём", before: "о|об|в|на|при")],
        "берет": [YoContext("берёт", after: #"\h+(?:на\h+себя|в\h+работу|под\h+контроль)\b"#)],
    ]

    private static let vocativeYoSpellings = [
        "лех": "лёх",
        "леш": "лёш",
        "сереж": "серёж",
    ]

    // A hyphen only counts as punctuation when separated from words. An en or
    // figure dash can also be a numeric range separator or a signed number.
    private static let dashes = try! NSRegularExpression(pattern:
        #"(?m)\p{N}\h*[-‐‑–‒]\h*(?=[+−-]?\p{N})|(?<![\p{L}\p{N}])[–‒](?=\p{N})|([–‒―]|(?:^|(?<=\h))[-‐‑]{1,2}(?=\h|$)|(?<=\p{L})--(?=\p{L}))"#)
    private static let numericSpacing = try! NSRegularExpression(pattern:
        #"\p{Nd}(\h+)%(?![0-9A-Fa-f]{2})|(?<=[А-Яа-яЁё])(\$\h*)\p{Nd}|(?<![^\s(\[{])\$(\h+)\p{Nd}"#)
    private static let uppercaseSto = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_/\\@\-‐‑])СТО(?![\p{L}\p{N}_/\\@\-‐‑'’])"#
    )
    private static let twoGisLocative = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_/\\@\-‐‑])([Вв][Оо]?|[Нн][Аа])\p{Zs}+(2(?:ГИС|GIS))['’]?и(?![\p{L}\p{N}_/\\@\-‐‑'’])"#
    )
    private static let stoQuantifierPrefixes = [
        "процент", "тысяч", "миллион", "миллиард", "триллион", "рубл",
        "доллар", "копе", "грамм", "килограмм", "метр", "километр",
        "минут", "секунд", "балл", "штук", "человек"
    ]
    private static let stoExactQuantifiers: Set<String> = [
        "тыс", "млн", "млрд", "евро", "раз", "лет", "дней", "часов"
    ]
    private static let russianNumeralWords: Set<String> = [
        "ноль", "нуль", "один", "одна", "одно", "одного", "два", "две", "двух", "три", "трех", "четыре", "четырех",
        "пять", "пяти", "шесть", "шести", "семь", "семи", "восемь", "восьми", "девять", "девяти", "десять", "десяти",
        "одиннадцать", "двенадцать", "тринадцать", "четырнадцать", "пятнадцать",
        "шестнадцать", "семнадцать", "восемнадцать", "девятнадцать",
        "двадцать", "двадцати", "тридцать", "тридцати", "сорок", "сорока",
        "пятьдесят", "пятидесяти", "шестьдесят", "шестидесяти",
        "семьдесят", "семидесяти", "восемьдесят", "восьмидесяти", "девяносто", "девяноста",
        "двести", "двухсот", "триста", "трехсот", "четыреста", "четырехсот",
        "пятьсот", "пятисот", "шестьсот", "шестисот", "семьсот", "семисот",
        "восемьсот", "восьмисот", "девятьсот", "девятисот",
        "тысяча", "тысячи", "тысяч",
        "первый", "второй", "третий", "четвертый", "пятый", "шестой", "седьмой", "восьмой", "девятый", "десятый"
    ]
    private static let stoNumericLeadIns: Set<String> = [
        "не", "около", "примерно", "почти", "ровно",
        "более", "менее", "больше", "меньше", "или", "чем", "порядка"
    ]
    private static let stoClauseBreaksBefore = ".!?…\n\r,:;—–"
    private static let stoClauseBreaksAfter = ".!?…\n\r:;—–"

    // Each protected form starts with a quote/fence or contains one of these
    // link markers. Ordinary turns can skip the more expensive full matcher.
    private static let literalCue = try! NSRegularExpression(pattern:
        #"["«“‘`@]|(?<![\p{L}\p{N}])'|~~~|://|(?i:mailto:)|\.(?=\S)"#)
    private static let quotedOrLinked = try! NSRegularExpression(pattern:
        #"(?i)(?m:^[\t ]{0,3}((`|~)\2{2,})(?!\2)[^\r\n]*\R[\s\S]*?^[\t ]{0,3}\1\2*[\t ]*(?=\r?$))|(?<!`)(`+)(?!`)[\s\S]*?(?<!`)\3(?!`)|"[^"\r\n]*"|(?<![\p{L}\p{N}])'[^'\r\n]*'(?![\p{L}\p{N}])|«[^»]*»|“[^”]*”|‘[^’]*’|\b(?:[a-z][a-z0-9+.-]*://|www\.|mailto:)\S+|[\p{L}\p{N}_.+%'-]+@[\p{L}\p{N}.-]+|(?:[\p{L}\p{N}-]+\.)+[\p{L}]{2,}(?:[/#?]\S*)?"#)
    private static let sentenceBreaks = CharacterSet(charactersIn: ".!?…\n\r")
    private static let shortRussianClauseWords: Set<String> = [
        "ну", "вот", "я", "ты", "он", "она", "оно", "мы", "вы", "они",
        "мне", "нам", "вам", "тут", "там", "где", "кто", "уже", "все", "еще",
        "мой", "моя", "мои", "был", "нет", "так", "как", "что", "это",
    ]
    private static let leadingAffirmatives: Set<String> = ["yeah", "yep", "ok", "okay"]

    static func literalRanges(in text: String) -> [NSRange] {
        // Fast UTF-8 cue precheck matching literalCue before NSRegularExpression.
        var hasCue = false
        let utf8 = text.utf8
        var idx = utf8.startIndex
        while idx < utf8.endIndex {
            let b = utf8[idx]
            if b == 0x22 || b == 0x27 || b == 0x40 || b == 0x60 || b == 0x7E || b == 0x3A || b == 0xC2 || b == 0xE2 {
                hasCue = true
                break
            }
            if b == 0x2E {
                let next = utf8.index(after: idx)
                if next < utf8.endIndex {
                    let nb = utf8[next]
                    if nb != 0x20 && nb != 0x0A && nb != 0x0D && nb != 0x09 {
                        hasCue = true
                        break
                    }
                }
            }
            idx = utf8.index(after: idx)
        }
        guard hasCue else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        guard literalCue.firstMatch(in: text, range: range) != nil else { return [] }
        return quotedOrLinked.matches(in: text, range: range).map(\.range)
    }

    public static func normalize(_ text: String, vocabulary: String = "") -> String {
        let spelling = normalizeSpelling(in: text, vocabulary: vocabulary)
        let geo = RussianGeoLexicon.normalizeCompoundCities(
            in: spelling,
            protecting: literalRanges(in: spelling).compactMap { Range($0, in: spelling) },
            vocabulary: vocabulary
        )
        let punctuation = normalizeDashes(in: geo, vocabulary: vocabulary)
        return normalizeNumericSpacing(in: punctuation, vocabulary: vocabulary)
    }

    private static let cyrillicCodeToLatin: [Character: [Character]] = [
        "А": ["A"], "Б": ["B"], "В": ["B", "V"], "Г": ["G"], "Е": ["E"],
        "К": ["K"], "Л": ["L"], "М": ["M"], "Н": ["H", "N"], "П": ["P"],
        "Р": ["P", "R"], "С": ["C", "S"], "Т": ["T"], "Х": ["H", "X"]
    ]

    private enum AlphanumericCodeKind {
        case upperLatin(String)
        case lowerLatin(String)
        case upperCyrillic(prefix: String, digits: String, suffix: String)
    }

    private static func classifyAlphanumericCode(_ token: String) -> AlphanumericCodeKind? {
        guard (3...7).contains(token.count),
              let first = token.first, first.isLetter else { return nil }
        var prefixEnd = token.startIndex
        while prefixEnd < token.endIndex, token[prefixEnd].isLetter {
            token.formIndex(after: &prefixEnd)
        }
        let prefix = token[..<prefixEnd]
        guard (1...2).contains(prefix.count) else { return nil }
        var digitsEnd = prefixEnd
        while digitsEnd < token.endIndex, token[digitsEnd].isASCII && token[digitsEnd].isNumber {
            token.formIndex(after: &digitsEnd)
        }
        let digits = token[prefixEnd..<digitsEnd]
        guard (2...4).contains(digits.count) else { return nil }
        let suffix = token[digitsEnd...]
        guard suffix.count <= 1, suffix.allSatisfy(\.isLetter) else { return nil }

        let allLetters = String(prefix) + String(suffix)
        if allLetters.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) {
            return .upperLatin(token)
        }
        if allLetters.unicodeScalars.allSatisfy({ (97...122).contains($0.value) }) {
            return .lowerLatin(token.uppercased())
        }
        if allLetters.unicodeScalars.allSatisfy({ (0x410...0x42F).contains($0.value) }) {
            return .upperCyrillic(prefix: String(prefix), digits: String(digits), suffix: String(suffix))
        }
        return nil
    }

    private static func latinCodeCandidates(prefix: String, digits: String, suffix: String) -> [String] {
        var prefixes = [""]
        for ch in prefix {
            guard let choices = cyrillicCodeToLatin[ch] else { return [] }
            prefixes = prefixes.flatMap { p in choices.map { p + String($0) } }
        }
        var suffixes = [""]
        for ch in suffix {
            guard let choices = cyrillicCodeToLatin[ch] else { return [] }
            suffixes = suffixes.flatMap { s in choices.map { s + String($0) } }
        }
        return prefixes.flatMap { p in suffixes.map { p + digits + $0 } }
    }

    /// Unifies meeting-wide script and case variants of alphanumeric model codes
    /// (e.g. `Б200` and `b200` -> `B200`) when the uppercase Latin code is already
    /// established in at least 2 distinct segments of the same meeting and the
    /// variant is not explicitly saved in the user's personal vocabulary.
    public static func unifyAlphanumericCodes(
        in segments: [TranscriptSegment],
        preceding: [TranscriptSegment] = [],
        vocabulary: String = ""
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return segments }
        var segmentCounts: [String: Int] = [:]
        for segment in preceding + segments {
            let text = segment.text
            guard text.utf8.contains(where: { (0x30...0x39).contains($0) }) else { continue }
            let literals = literalRanges(in: text)
            var seenInSegment: Set<String> = []
            RecognitionVocabulary.scanWordTokens(in: text) { word, nsRange, stringRange in
                guard case .upperLatin(let code) = classifyAlphanumericCode(word) else { return }
                guard !literals.contains(where: { NSIntersectionRange($0, nsRange).length > 0 }) else { return }
                let attached = "_/@\\-‐‑"
                if stringRange.lowerBound > text.startIndex,
                   attached.contains(text[text.index(before: stringRange.lowerBound)]) { return }
                if stringRange.upperBound < text.endIndex,
                   attached.contains(text[stringRange.upperBound]) { return }
                if seenInSegment.insert(code).inserted {
                    segmentCounts[code, default: 0] += 1
                }
            }
        }
        let established = Set(segmentCounts.compactMap { $0.value >= 2 ? $0.key : nil })
        guard !established.isEmpty else { return segments }

        var explicitVocabFolded: Set<String> = []
        if !vocabulary.isEmpty {
            for raw in vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n\r")) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    explicitVocabFolded.insert(RecognitionVocabulary.fold(trimmed))
                }
            }
        }

        var updated = segments
        var anyChanged = false
        for i in updated.indices {
            let text = updated[i].text
            guard text.utf8.contains(where: { (0x30...0x39).contains($0) }) else { continue }
            var replacements: [(NSRange, String)] = []
            var cachedLiterals: [NSRange]?
            RecognitionVocabulary.scanWordTokens(in: text) { word, nsRange, stringRange in
                guard let kind = classifyAlphanumericCode(word) else { return }
                let target: String
                switch kind {
                case .upperLatin:
                    return
                case .lowerLatin(let upper):
                    guard established.contains(upper) else { return }
                    target = upper
                case .upperCyrillic(let prefix, let digits, let suffix):
                    let matches = latinCodeCandidates(prefix: prefix, digits: digits, suffix: suffix)
                        .filter(established.contains)
                    guard matches.count == 1, let unique = matches.first else { return }
                    target = unique
                }
                guard !explicitVocabFolded.contains(RecognitionVocabulary.fold(word)) else { return }
                let attached = "_/@\\-‐‑"
                if stringRange.lowerBound > text.startIndex,
                   attached.contains(text[text.index(before: stringRange.lowerBound)]) { return }
                if stringRange.upperBound < text.endIndex,
                   attached.contains(text[stringRange.upperBound]) { return }
                if cachedLiterals == nil { cachedLiterals = literalRanges(in: text) }
                guard !cachedLiterals!.contains(where: { NSIntersectionRange($0, nsRange).length > 0 }) else { return }
                replacements.append((nsRange, target))
            }
            guard !replacements.isEmpty else { continue }
            let mutable = NSMutableString(string: text)
            for (range, replacement) in replacements.reversed() {
                mutable.replaceCharacters(in: range, with: replacement)
            }
            updated[i].text = mutable as String
            anyChanged = true
        }
        return anyChanged ? updated : segments
    }

    private static func normalizeNumericSpacing(in text: String, vocabulary: String) -> String {
        guard text.utf8.contains(where: { $0 == 36 || $0 == 37 }) else { return text }
        let full = NSRange(text.startIndex..., in: text)
        let matches = numericSpacing.matches(in: text, range: full)
        guard !matches.isEmpty else { return text }
        let protected = literalRanges(in: text) + glossaryRanges(in: text, vocabulary: vocabulary, range: full)
        let result = NSMutableString(string: text)
        for match in matches.reversed() where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            if match.range(at: 2).location != NSNotFound {
                result.replaceCharacters(in: match.range(at: 2), with: " $")
            } else {
                let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 3)
                result.deleteCharacters(in: range)
            }
        }
        return result as String
    }

    private static func normalizeSpelling(in text: String, vocabulary: String) -> String {
        let phrases = glossaryRanges(in: text, vocabulary: vocabulary, range: NSRange(text.startIndex..., in: text), minimumWordCount: 2)
        var text = RecognitionVocabulary.abbreviationFamilies(for: vocabulary).normalize(in: text, includeInferred: true, protecting: phrases)
        if text.contains("СТО") {
            let protectedSto = literalRanges(in: text) + glossaryRanges(in: text, vocabulary: vocabulary, range: NSRange(text.startIndex..., in: text), minimumWordCount: 2)
            text = normalizeNumericSto(in: text, protecting: protectedSto)
        }
        if text.contains("2ГИС") || text.contains("2GIS") {
            let protectedLoc = literalRanges(in: text) + glossaryRanges(in: text, vocabulary: vocabulary, range: NSRange(text.startIndex..., in: text), minimumWordCount: 2)
            text = normalizeTwoGisLocative(in: text, protecting: protectedLoc)
        }
        let entireText = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = candidates.matches(in: text, range: entireText).filter { match in
            guard let word = Range(match.range(at: 3), in: text) else { return true }
            return yoSpelling(for: text[word]) != nil
                || contextualYoSpellings[text[word].lowercased()] != nil
                || vocativeYoSpelling(for: text[word]) != nil
        }
        guard !matches.isEmpty else { return text }
        let quoted = literalRanges(in: text)
        let protected = quoted + glossaryRanges(in: text, vocabulary: vocabulary, range: entireText)
        let editable = matches.filter { match in
            !protected.contains { NSIntersectionRange($0, match.range).length > 0 }
        }
        let source = text as NSString
        let evidence = NSMutableString(string: text)
        for range in quoted { mask(range, in: evidence) }

        // Use the same language evidence before and after compound spelling
        // changes. Quoted text and the spelling being decided cannot vote.
        var isolatedFillers: Set<Int> = []
        var standaloneVocalizations: Set<Int> = []
        for match in editable {
            let group = match.range(at: 1)
            let idea = match.range(at: 2)
            if group.location != NSNotFound {
                mask(NSRange(location: match.range.location, length: group.location - match.range.location), in: evidence)
            } else if idea.location != NSNotFound {
                mask(NSRange(location: NSMaxRange(idea), length: NSMaxRange(match.range) - NSMaxRange(idea)), in: evidence)
            } else if match.range(at: 4).location != NSNotFound {
                let context = sentenceContext(around: match.range, source: source, evidence: evidence)
                let evidenceBefore = evidence.substring(with: NSRange(
                    location: context.range.location,
                    length: match.range.location - context.range.location
                ))
                let token = source.substring(with: match.range)
                let isStandaloneVocalization = !context.before.contains(where: \.isLetter)
                    && !context.after.contains(where: \.isLetter)
                    && BackchannelLanguage.isVocalization(token)
                if isIsolatedFiller(before: context.before, after: context.after)
                    || isLeadingFillerOrVocalization(token, evidenceBefore: evidenceBefore, after: context.after)
                    || isTrailingVocalization(token, before: context.before, evidenceBefore: evidenceBefore, after: context.after)
                    || isStandaloneVocalization {
                    isolatedFillers.insert(match.range.location)
                    if isStandaloneVocalization { standaloneVocalizations.insert(match.range.location) }
                    mask(match.range, in: evidence)
                }
            } else if match.range(at: 3).location == NSNotFound {
                mask(match.range, in: evidence)
            }
        }

        let evidenceText = evidence as String
        let wholeTurnWords = standaloneVocalizations.isEmpty ? [] : RussianRecognition.words(evidenceText)
        let wholeTurnCyrillic = wholeTurnWords.filter { $0.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) } }.count
        let wholeTurnLatin = wholeTurnWords.filter { $0.unicodeScalars.allSatisfy { (0x61...0x7A).contains($0.value) } }.count
        let wholeTurnIsRussian = !standaloneVocalizations.isEmpty
            && !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(evidenceText)
            && wholeTurnCyrillic > wholeTurnLatin * 2

        let result = NSMutableString(string: text)
        for match in editable.reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            if match.range(at: 3).location != NSNotFound {
                let word = text[range]
                var spelling = yoSpelling(for: word)
                if spelling == nil, let rules = contextualYoSpellings[word.lowercased()] {
                    let context = sentenceContext(around: match.range, source: source, evidence: evidence)
                    spelling = rules.first { $0.matches(before: context.before, after: context.after) }?.spelling
                }
                if spelling == nil, let vocative = vocativeYoSpelling(for: word) {
                    let context = sentenceContext(around: match.range, source: source, evidence: evidence)
                    if isVocativeAddress(before: context.before, after: context.after, contextEnd: NSMaxRange(context.range), in: source) {
                        spelling = vocative
                    }
                }
                guard let spelling else { continue }
                let revised = zip(word, spelling).map { original, canonical in
                    canonical == "ё" ? (original.isUppercase ? "Ё" : "ё") : original
                }
                result.replaceCharacters(in: match.range, with: String(revised))
                continue
            }
            let context = sentenceContext(around: match.range, source: source, evidence: evidence)
            if standaloneVocalizations.contains(match.range.location) {
                guard wholeTurnIsRussian else { continue }
            } else {
                let contextEvidence = evidence.substring(with: context.range)
                let tokens = contextEvidence.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                var cyrillic = 0
                var latin = 0
                var acronyms = 0
                for token in tokens {
                    let folded = foldedRussianWord(token)
                    if folded.unicodeScalars.allSatisfy({ (0x0430...0x044F).contains($0.value) }) {
                        cyrillic += 1
                    } else if folded.unicodeScalars.allSatisfy({ (0x61...0x7A).contains($0.value) }) {
                        if isAllUppercaseAcronym(token) || TechnologyVocabulary.isCanonical(String(token)) {
                            acronyms += 1
                        } else {
                            latin += 1
                        }
                    }
                }
                if cyrillic == 0 {
                    latin += acronyms
                }
                guard cyrillic > latin else { continue }
            }
            let capitalize = !context.before.contains(where: \.isLetter)
            let spelling: String
            if let group = Range(match.range(at: 1), in: text) {
                guard RussianRecognition.words(context.before).last != "ford" else { continue }
                spelling = "фокус-" + text[group].lowercased()
            } else if let idea = Range(match.range(at: 2), in: text) {
                // Match the requested transcript spelling of this expression.
                spelling = text[idea].lowercased() + "-фикс"
            } else if match.range(at: 4).location != NSNotFound {
                guard isolatedFillers.contains(match.range.location),
                      let russian = BackchannelLanguage.russianSpelling(ofFiller: String(text[range])) else { continue }
                spelling = russian
            } else {
                if text[range].lowercased() == "сори" {
                    guard isIsolatedFiller(before: context.before, after: context.after) else { continue }
                }
                spelling = "сорри"
            }
            result.replaceCharacters(in: match.range, with: capitalize ? spelling.prefix(1).uppercased() + spelling.dropFirst() : spelling)
        }
        return result as String
    }

    static func normalizeNumericSto(in text: String, protecting protected: [NSRange]) -> String {
        guard text.contains("СТО") else { return text }
        let full = NSRange(text.startIndex..., in: text)
        let matches = uppercaseSto.matches(in: text, range: full)
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: text)
        var changed = false
        for match in matches.reversed() where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            guard let range = Range(match.range, in: text) else { continue }
            let afterSlice = text[range.upperBound...]
            let afterSpaces = afterSlice.drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
            var isNumeric = afterSpaces.first == "%"
            if !isNumeric, !afterSpaces.isEmpty,
               let firstChar = afterSpaces.first, firstChar.isLetter || firstChar.isNumber {
                let nextWord = String(afterSpaces.prefix(while: { $0.isLetter || $0.isNumber }))
                    .lowercased().replacingOccurrences(of: "ё", with: "е")
                if stoExactQuantifiers.contains(nextWord)
                    || stoQuantifierPrefixes.contains(where: { nextWord.hasPrefix($0) })
                    || russianNumeralWords.contains(nextWord) {
                    isNumeric = true
                }
            }
            let beforeSlice = text[..<range.lowerBound]
            let prevWords = beforeSlice.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            let prevWord = prevWords.last.map { String($0).lowercased().replacingOccurrences(of: "ё", with: "е") }
            let trailingGapBeforeSto = beforeSlice.reversed().prefix(while: { !$0.isLetter && !$0.isNumber })
            let immediatelyPrecededByPrevWord = !trailingGapBeforeSto.isEmpty && trailingGapBeforeSto.allSatisfy(\.isWhitespace)
            if !isNumeric, immediatelyPrecededByPrevWord, prevWord == "от", !afterSpaces.isEmpty {
                let nextToken = afterSpaces.prefix(while: { $0.isLetter || $0.isNumber })
                if nextToken.lowercased() == "до" {
                    let afterDo = afterSpaces.dropFirst(nextToken.count).drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
                    let afterDoWord = String(afterDo.prefix(while: { $0.isLetter || $0.isNumber }))
                        .lowercased().replacingOccurrences(of: "ё", with: "е")
                    if !afterDoWord.isEmpty,
                       russianNumeralWords.contains(afterDoWord) || afterDoWord.allSatisfy(\.isNumber) {
                        isNumeric = true
                    }
                }
            }
            if !isNumeric {
                let hasNumericLeadIn = immediatelyPrecededByPrevWord
                    && prevWord.map { stoNumericLeadIns.contains($0) } == true
                if hasNumericLeadIn {
                    let windowEnd = text.index(range.upperBound, offsetBy: 48, limitedBy: text.endIndex) ?? text.endIndex
                    let clauseAfter = text[range.upperBound..<windowEnd].prefix(while: { !stoClauseBreaksAfter.contains($0) })
                    let windowStart = text.index(range.lowerBound, offsetBy: -32, limitedBy: text.startIndex) ?? text.startIndex
                    let clauseBefore = String(text[windowStart..<range.lowerBound].reversed().prefix(while: { !stoClauseBreaksBefore.contains($0) }).reversed())
                    let beforeWords = clauseBefore.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .map { String($0).lowercased().replacingOccurrences(of: "ё", with: "е") }
                    let commaParts = clauseAfter.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false)
                    let beforeCommaWords = commaParts.first?.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .map { String($0).lowercased().replacingOccurrences(of: "ё", with: "е") } ?? []
                    var afterHasNumeral = beforeCommaWords.contains(where: { russianNumeralWords.contains($0) || $0.allSatisfy(\.isNumber) })
                    if !afterHasNumeral, commaParts.count >= 2 {
                        let postCommaWords = commaParts[1].split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                            .prefix(2)
                            .map { String($0).lowercased().replacingOccurrences(of: "ё", with: "е") }
                        if let firstPost = postCommaWords.first {
                            if russianNumeralWords.contains(firstPost) || firstPost.allSatisfy(\.isNumber) {
                                afterHasNumeral = true
                            } else if ["а", "или", "но"].contains(firstPost),
                                      postCommaWords.count >= 2,
                                      russianNumeralWords.contains(postCommaWords[1]) || postCommaWords[1].allSatisfy(\.isNumber) {
                                afterHasNumeral = true
                            }
                        }
                    }
                    if afterHasNumeral
                        || beforeWords.contains(where: { russianNumeralWords.contains($0) || $0.allSatisfy(\.isNumber) }) {
                        isNumeric = true
                    }
                }
            }
            guard isNumeric else { continue }
            let line = text[..<range.lowerBound].reversed().prefix { $0 != "\n" && $0 != "\r" }.reversed()
            let preceding = line.last { !$0.isWhitespace && !"«“\"'([—".contains($0) }
            let atSentenceStart = preceding == nil || preceding.map({ ".!?…".contains($0) }) == true
            result.replaceCharacters(in: match.range, with: atSentenceStart ? "Сто" : "сто")
            changed = true
        }
        return changed ? (result as String) : text
    }

    static func normalizeTwoGisLocative(in text: String, protecting protected: [NSRange]) -> String {
        guard text.contains("2ГИС") || text.contains("2GIS") else { return text }
        let full = NSRange(text.startIndex..., in: text)
        let matches = twoGisLocative.matches(in: text, range: full)
        guard !matches.isEmpty else { return text }
        let ns = text as NSString
        let result = NSMutableString(string: text)
        var changed = false
        for match in matches.reversed() where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            let prep = ns.substring(with: match.range(at: 1))
            let base = ns.substring(with: match.range(at: 2))
            result.replaceCharacters(in: match.range, with: prep + " " + base + "'е")
            changed = true
        }
        return changed ? (result as String) : text
    }

    private static func normalizeDashes(in text: String, vocabulary: String) -> String {
        let full = NSRange(text.startIndex..., in: text)
        let matches = dashes.matches(in: text, range: full).map { $0.range(at: 1) }.filter { $0.location != NSNotFound }
        guard !matches.isEmpty else { return text }
        let protected = literalRanges(in: text) + glossaryRanges(in: text, vocabulary: vocabulary, range: full, minimumWordCount: 2)
        let result = NSMutableString(string: text)
        for range in matches.reversed() where !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
            result.replaceCharacters(in: range, with: "—")
        }
        return result as String
    }

    static func yoSpelling(for word: Substring) -> String? {
        let lower = word.lowercased()
        guard lower.contains("ё") else { return yoSpellings[lower] }
        guard let canonical = yoSpellings[lower.replacingOccurrences(of: "ё", with: "е")], canonical != lower,
              !zip(lower, canonical).contains(where: { $0 == "ё" && $1 != "ё" }) else { return nil }
        return canonical
    }

    private static func vocativeYoSpelling(for word: Substring) -> String? {
        guard word.first?.isUppercase == true else { return nil }
        return vocativeYoSpellings[word.lowercased()]
    }

    private static func isVocativeAddress(before: String, after: String, contextEnd: Int, in source: NSString) -> Bool {
        let leading = before.last { !$0.isWhitespace }
        let trailing = after.first { !$0.isWhitespace }
        if leading == ",", trailing == "," || trailing == nil {
            return true
        }
        guard !before.contains(where: \.isLetter) else { return false }
        if trailing == "," {
            return true
        }
        guard trailing == nil, contextEnd < source.length else { return false }
        return source.character(at: contextEnd) == 33
    }

    private static func mask(_ range: NSRange, in text: NSMutableString) {
        text.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
    }

    private static func sentenceContext(around match: NSRange, source: NSString, evidence: NSString) -> (range: NSRange, before: String, after: String) {
        let endOfMatch = NSMaxRange(match)
        let left = evidence.rangeOfCharacter(from: sentenceBreaks, options: .backwards, range: NSRange(location: 0, length: match.location))
        let right = evidence.rangeOfCharacter(from: sentenceBreaks, range: NSRange(location: endOfMatch, length: source.length - endOfMatch))
        let start = left.location == NSNotFound ? 0 : NSMaxRange(left)
        let end = right.location == NSNotFound ? source.length : right.location
        return (NSRange(location: start, length: end - start),
                source.substring(with: NSRange(location: start, length: match.location - start)),
                source.substring(with: NSRange(location: endOfMatch, length: end - endOfMatch)))
    }

    private static func isIsolatedFiller(before: String, after: String) -> Bool {
        let leading = before.last { !$0.isWhitespace }
        let trailing = after.first { !$0.isWhitespace }
        // A preceding word can make "Yes" in "слушаю Yes, ..." a name.
        return (!before.contains(where: \.isLetter) && trailing == ",")
            || (leading == "," && (trailing == "," || trailing == nil))
    }

    private static func isKnownRussianClauseWord(_ word: String) -> Bool {
        TranscriptTerms.isCommonRussianWord(word)
            || AbbreviationFamilies.isRussianFunctionWord(word)
            || shortRussianClauseWords.contains(word)
    }

    private static func isStandardCyrillicToken(_ raw: Substring) -> Bool {
        !raw.isEmpty && raw.unicodeScalars.allSatisfy {
            (0x0410...0x044F).contains($0.value) || $0.value == 0x0401 || $0.value == 0x0451
        }
    }

    private static func isStandardLowercaseCyrillic(_ raw: Substring) -> Bool {
        !raw.isEmpty && raw.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }
    }

    private static func foldedRussianWord(_ raw: Substring) -> String {
        raw.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    private static func isAllUppercaseAcronym(_ raw: Substring) -> Bool {
        guard (2...6).contains(raw.count) else { return false }
        var hasUppercase = false
        for scalar in raw.unicodeScalars {
            if (0x41...0x5A).contains(scalar.value) {
                hasUppercase = true
            } else if !(0x30...0x39).contains(scalar.value) {
                return false
            }
        }
        return hasUppercase
    }

    private static func hasLowercaseNonAcronymEnglishWord(in text: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { token in
            token.unicodeScalars.allSatisfy { (0x61...0x7A).contains($0.value) }
                && !TechnologyVocabulary.isCanonical(String(token))
        }
    }

    private static func isLeadingFillerOrVocalization(_ word: String, evidenceBefore: String, after: String) -> Bool {
        guard !evidenceBefore.contains(where: \.isLetter),
              evidenceBefore.allSatisfy({ $0.isWhitespace || $0 == "," }),
              after.first?.isWhitespace == true,
              !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(after) else { return false }
        let rawFollowing = Array(after.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(4))
        guard !rawFollowing.isEmpty else { return false }
        if BackchannelLanguage.isVocalization(word) {
            if rawFollowing.count >= 2,
               rawFollowing.prefix(2).allSatisfy({
                   isStandardLowercaseCyrillic($0) && isKnownRussianClauseWord(foldedRussianWord($0))
               }),
               rawFollowing.contains(where: {
                   isStandardLowercaseCyrillic($0)
                       && $0.count >= 4
                       && TranscriptTerms.isCommonRussianWord(foldedRussianWord($0))
               }) || rawFollowing.prefix(2).allSatisfy({
                   let folded = foldedRussianWord($0)
                   return AbbreviationFamilies.isRussianFunctionWord(folded) || shortRussianClauseWords.contains(folded)
               }) {
                return true
            }
            if isStandardLowercaseCyrillic(rawFollowing[0]),
               rawFollowing[0].count >= 4,
               isKnownRussianClauseWord(foldedRussianWord(rawFollowing[0])),
               !hasLowercaseNonAcronymEnglishWord(in: after) {
                return true
            }
            if rawFollowing.count >= 2,
               (isAllUppercaseAcronym(rawFollowing[0]) || TechnologyVocabulary.isCanonical(String(rawFollowing[0]))),
               isStandardLowercaseCyrillic(rawFollowing[1]),
               isKnownRussianClauseWord(foldedRussianWord(rawFollowing[1])) {
                return true
            }
            return false
        }
        let lower = word.lowercased()
        if leadingAffirmatives.contains(lower) {
            let firstKnown = isStandardLowercaseCyrillic(rawFollowing[0]) && isKnownRussianClauseWord(foldedRussianWord(rawFollowing[0]))
            if firstKnown && rawFollowing[0].count >= 3 && !hasLowercaseNonAcronymEnglishWord(in: after) {
                return true
            }
            if rawFollowing.count >= 2,
               rawFollowing.prefix(2).allSatisfy({
                   isStandardLowercaseCyrillic($0) && isKnownRussianClauseWord(foldedRussianWord($0))
               }),
               !hasLowercaseNonAcronymEnglishWord(in: after) {
                return true
            }
            return false
        }
        return false
    }

    private static func isTrailingVocalization(_ word: String, before: String, evidenceBefore: String, after: String) -> Bool {
        guard word == word.lowercased(),
              BackchannelLanguage.isVocalization(word),
              !after.contains(where: \.isLetter),
              before.last?.isWhitespace == true,
              before.trimmingCharacters(in: .whitespaces).last?.isNumber != true else { return false }
        return evidenceBefore.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { token in
            isStandardCyrillicToken(token) && isKnownRussianClauseWord(foldedRussianWord(token))
        }
    }

    private final class CompiledGlossaryMatcher {
        let expression: NSRegularExpression?
        let firstWordTokens: Set<String>

        init(vocabulary: String, minimumWordCount: Int) {
            let rawTerms = vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            var firsts = Set<String>()
            var patterns = Set<String>()
            for rawTerm in rawTerms {
                let trimmed = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                let words = RussianRecognition.words(trimmed)
                guard words.count >= minimumWordCount else { continue }
                if let first = words.first { firsts.insert(first) }
                patterns.insert(
                    words.map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "е", with: "[её]") }
                        .joined(separator: #"[^\p{L}\p{N}]+"#)
                )
                if words.count == 1 {
                    for form in RecognitionVocabulary.cyrillicInflections(of: trimmed) {
                        let folded = form.lowercased().replacingOccurrences(of: "ё", with: "е")
                        firsts.insert(folded)
                        patterns.insert(NSRegularExpression.escapedPattern(for: folded).replacingOccurrences(of: "е", with: "[её]"))
                    }
                }
            }
            guard !patterns.isEmpty else {
                expression = nil
                firstWordTokens = []
                return
            }
            firstWordTokens = firsts
            let alternatives = patterns.sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }.joined(separator: "|")
            let pattern = #"(?i)(?=(?<![\p{L}\p{N}])("# + alternatives + #")(?![\p{L}\p{N}]))"#
            expression = try? NSRegularExpression(pattern: pattern)
        }
    }

    private static let glossaryMatcherCache: NSCache<NSData, CompiledGlossaryMatcher> = {
        let cache = NSCache<NSData, CompiledGlossaryMatcher>()
        cache.countLimit = 256
        return cache
    }()

    private static func glossaryMatcher(for vocabulary: String, minimumWordCount: Int) -> CompiledGlossaryMatcher {
        let key = Data("\(minimumWordCount)\0\(vocabulary)".utf8) as NSData
        if let cached = glossaryMatcherCache.object(forKey: key) { return cached }
        let built = CompiledGlossaryMatcher(vocabulary: vocabulary, minimumWordCount: minimumWordCount)
        glossaryMatcherCache.setObject(built, forKey: key)
        return built
    }

    static func glossaryRanges(in text: String, vocabulary: String, range: NSRange, minimumWordCount: Int = 1) -> [NSRange] {
        guard !vocabulary.isEmpty, range.length > 0 else { return [] }
        let matcher = glossaryMatcher(for: vocabulary, minimumWordCount: minimumWordCount)
        guard let expression = matcher.expression else { return [] }
        let ns = text as NSString
        let slice = (range.location == 0 && range.length == ns.length) ? text : ns.substring(with: range)
        let sliceWords = RussianRecognition.words(slice)
        guard sliceWords.contains(where: matcher.firstWordTokens.contains) else { return [] }
        return expression.matches(in: text, range: range).map { $0.range(at: 1) }
    }
}
