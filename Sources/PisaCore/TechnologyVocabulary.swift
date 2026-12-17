import Foundation

/// Exact written and spoken technical vocabulary shared by the decoder and term review.
/// The index is local and the decoder sees only terms actually observed in a turn.
struct TechnologyVocabulary {
    struct Match {
        let term: String
        let range: NSRange
        let ending: String
        let replacement: String?
    }

    private struct Pattern {
        let term: String
        let words: [String]
        let spelling: String
        let spoken: Bool
        let personalOnly: Bool
        let requiresContext: Bool
        let requiresCompanyCue: Bool
        let inflectable: Bool
        let isAbbreviation: Bool
        let vowelStem: Bool
    }

    private static let token = try! NSRegularExpression(pattern:
        #"[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}\p{N}]+)*(?:(?i:"#
        + AbbreviationFamilies.hyphenatedEndingPattern + #")(?![\p{L}\p{M}\p{N}]))?|[.+#/&]"#)
    private static let suffixSeparators = "'’" + AbbreviationFamilies.hyphens
    private static let latinBrandCaseEndings = [
        "ами", "ями", "ам", "ах", "ям", "ях", "ою", "ею", "ой", "ей", "ов", "ом", "ем", "а", "у", "е", "ы", "и", "ю"
    ]
    private static let vowelStemEndings = [
        "ами", "ам", "ах", "ою", "ой", "ею", "ей", "ы", "и", "е", "у", "ю"
    ]
    private static let endingLastLetters = Set((AbbreviationFamilies.endings + latinBrandCaseEndings).compactMap(\.last))
    private static let attached = "_/@\\"
    private static let hyphens = "-‐‑"
    private static let dataAmountNouns: Set<String> = ["данных", "памяти", "трафика", "места", "информации"]
    private static let cxCountingPrefixes = [
        "тысяч", "миллион", "миллиард", "триллион", "минут", "процент", "клиент", "рубл"
    ]
    private static let cxCountingExact: Set<String> = [
        "человек", "штук", "раз", "лет", "дней", "часов", "тыс", "млн", "млрд"
    ]
    private static let spreadsheetCuePrefixes = ["таблиц", "файл", "формул", "выгруз", "ячейк"]
    private static let sizeLeadIns: Set<String> = [
        "уровня", "размер", "размера", "размеры", "размеров", "размеру", "размере", "размером"
    ]
    private static let sizeTokens: Set<String> = ["XS", "XXS", "XXL", "XXXL", "S", "M", "L", "XL"]
    private static let twoGisLocativePrepositions: Set<String> = ["в", "во", "на"]
    private static let twoGisFusedTokens: Set<String> = ["2g'се", "2g’се", "2g'сё", "2g’сё", "2gсе", "2gсё"]
    private static let iosFusedPrepositionTokens: Set<String> = ["пойосу", "поиосу", "пойосе", "поиосе"]
    private static let dockerCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:кубернетес[а-яё]*|kubernetes|dockerfile|podman|депло[яй][а-яё]*|образ[а-яё]*\p{Zs}+контейнер[а-яё]*|контейнеризац[а-яё]*|кластер[а-яё]*|микросервис[а-яё]*|бэкенд[а-яё]*|сервис[а-яё]*|запусти[а-яё]*\p{Zs}+в\p{Zs}+докер[а-яё]*|поднял[а-яё]*\p{Zs}+в\p{Zs}+докер[а-яё]*|собра[а-яё]*\p{Zs}+в\p{Zs}+докер[а-яё]*|крутит[а-яё]*\p{Zs}+в\p{Zs}+докер[а-яё]*)\b"#)
    private static let redisCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:кеш[а-яё]*|кэш[а-яё]*|баз[а-яё]*|ключ[а-яё]*|кластер[а-яё]*|очеред[а-яё]*|сесси[а-яё]*|бэкенд[а-яё]*|сервис[а-яё]*|брокер[а-яё]*|хранилищ[а-яё]*|инстанс[а-яё]*|cache|in-memory)\b"#)
    private static let wikiCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:страниц[а-яё]*|стать[яиюей][а-яё]*|документац[а-яё]*|раздел[а-яё]*|портал[а-яё]*|проект[а-яё]*|команд[а-яё]*|сервис[а-яё]*|продукт[а-яё]*|конфлюенс[а-яё]*|confluence|баз[а-яё]*\p{Zs}+знаний|корпоративн[а-яё]*|внутренн[а-яё]*|ссылк[а-яё]*|откро[яйе][а-яё]*\p{Zs}+вики|описа[а-яё]*\p{Zs}+в\p{Zs}+вики|обнови[а-яё]*\p{Zs}+в\p{Zs}+вики)\b"#)
    private static let aiModelCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:модел[ьияюей][а-яё]*|нейросет[ьияюей][а-яё]*|ассистент[а-яё]*|агент[а-яё]*|промпт[а-яё]*|токен[а-яё]*|контекстн[а-яё]*|генерац[а-яё]*|инференс[а-яё]*|дообуч[а-яё]*|распознава[а-яё]*|транскрибац[а-яё]*|расшифровк[а-яё]*|компани[яиюей]|сервис[а-яё]*|платформ[а-яё]*|подписк[а-яё]*|llm|gpt|asr|stt|openai|anthropic|claude|gemini|deepseek|qwen|cursor|курсор[а-яё]*)\b"#)
    private static let cursorCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:редактор[а-яё]*|ide|код[а-яё]*|агент[а-яё]*|промпт[а-яё]*|коммит[а-яё]*|ветк[а-яё]*|репозитори[а-яё]*|плагин[а-яё]*|подписк[а-яё]*|приложени[а-яё]*|vs\p{Zs}*code|vscode|claude|codex|copilot)\b"#)
    private static let languageCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:язык[а-яё]*|код[а-яё]*\p{Zs}+на|пиш[еуая][а-яё]*\p{Zs}+на|написа[а-яё]*\p{Zs}+на|переписа[а-яё]*\p{Zs}+на|бэкенд[а-яё]*\p{Zs}+на|сервис[а-яё]*\p{Zs}+на|приложени[а-яё]*\p{Zs}+на|компилятор[а-яё]*|фреймворк[а-яё]*|библиотек[а-яё]*|крейт[а-яё]*|cargo|xcode|swiftui|ios|macos|flutter|jvm|rails|python|пайтон[а-яё]*)\b"#)
    private static let devCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:сборк[а-яё]*|бандлер[а-яё]*|конфиг[а-яё]*|фронтенд[а-яё]*|принцип[а-яё]*|архитектур[а-яё]*|рефакторинг[а-яё]*|метрик[а-яё]*|прокси|балансиров[а-яё]*|ingress|service\p{Zs}+mesh|react|vue|svelte|webpack|devops)\b"#)
    private static let analyticsCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:дашборд[а-яё]*|аналитик[а-яё]*|метрик[а-яё]*|отч[её]т[а-яё]*|воронк[а-яё]*|когорт[а-яё]*|событи[яйе][а-яё]*|трекинг[а-яё]*|атрибуц[а-яё]*|приоритизац[а-яё]*|гипотез[а-яё]*|эксперимент[а-яё]*|цикл[а-яё]*|скоринг[а-яё]*|bi|power\p{Zs}+bi|datalens|superset)\b"#)
    private static let trackerCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:задач[а-яё]*|таск[а-яё]*|тикет[а-яё]*|трекер[а-яё]*|бэклог[а-яё]*|спринт[а-яё]*|роадмап[а-яё]*|roadmap|jira|джир[а-яё]*)\b"#)
    private static let obsidianCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:заметк[а-яё]*|баз[а-яё]*\p{Zs}+знаний|конспект[а-яё]*|папк[а-яё]*|плагин[а-яё]*|markdown|маркдаун[а-яё]*|vault|notion|ноуш[еэ]н[а-яё]*)\b"#)
    private static let callCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:созвон[а-яё]*|встреч[а-яё]*|звон[окауеи][а-яё]*|конференц[а-яё]*|комнат[а-яё]*|ссылк[а-яё]*\p{Zs}+на|подключ[а-яё]*\p{Zs}+в|зайд[а-яё]*\p{Zs}+в|перейд[а-яё]*\p{Zs}+в|запис[ьи][а-яё]*\p{Zs}+в|контур[а-яё]*|яндекс[а-яё]*|вкс|zoom|зум[а-яё]*)\b"#)
    private static let messengerCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:мессенджер[а-яё]*|чат[а-яё]*|канал[а-яё]*|тред[а-яё]*|сообщени[а-яё]*|написа[а-яё]*\p{Zs}+в\p{Zs}+пачк[еу]|скин[а-яё]*\p{Zs}+в\p{Zs}+пачк[еу]|корпоративн[а-яё]*)\b"#)
    private static let kpCue = try! NSRegularExpression(pattern:
        #"(?i)\b(?:клиент[а-яё]*|заказчик[а-яё]*|сделк[а-яё]*|продаж[а-яё]*|презентац[а-яё]*|смет[а-яё]*|прайс[а-яё]*|договор[а-яё]*|тендер[а-яё]*|коммерческ[а-яё]*|отправи[а-яё]*|согласова[а-яё]*|подготови[а-яё]*|высла[а-яё]*)\b"#)
    private static let tolkIdiom = try! NSRegularExpression(pattern:
        #"(?i)(?:\b(?:с|со|без|нет|мало|никакого|какой|больше)\p{Zs}+толк[ау]?|\bтолку\p{Zs}+(?:нет|мало|от|с))\b"#)
    private static let nearbyCues: [String: NSRegularExpression] = [
        "Docker": dockerCue,
        "Redis": redisCue,
        "Tarantool": redisCue,
        "Wiki": wikiCue,
        "Gemini": aiModelCue,
        "Claude": aiModelCue,
        "Codex": aiModelCue,
        "Llama": aiModelCue,
        "Whisper": aiModelCue,
        "Cursor": cursorCue,
        "Rust": languageCue,
        "Swift": languageCue,
        "Ruby": languageCue,
        "Scala": languageCue,
        "Dart": languageCue,
        "Flask": languageCue,
        "Vite": devCue,
        "SOLID": devCue,
        "DRY": devCue,
        "DORA": devCue,
        "Envoy": devCue,
        "Tableau": analyticsCue,
        "Amplitude": analyticsCue,
        "Adjust": analyticsCue,
        "RICE": analyticsCue,
        "HADI": analyticsCue,
        "Linear": trackerCue,
        "Obsidian": obsidianCue,
        "Толк": callCue,
        "Телемост": callCue,
        "Пачка": messengerCue,
        "КП": kpCue,
        "white-label": try! NSRegularExpression(pattern:
            #"\b(?:продукт[а-яё]*|решени[а-яё]*|технолог[а-яё]*|бренд[а-яё]*|бизнес[а-яё]*|платформ[а-яё]*|направлени[а-яё]*|модел[а-яё]*|партн[её]р[а-яё]*|предлага[а-яё]*|products?|solutions?|services?|platforms?|brands?|business|offer[а-яёa-z]*)\b"#,
            options: .caseInsensitive)
    ]
    private static let precedingCues: [String: NSRegularExpression] = [
        "JSON": #"формат(?:а|е|ом|у)?|схем(?:а|у|ы|е|ой)|парсим|распарсить"#,
        "Kotlin": #"языке|язык|языком|код\p{Zs}+на|переписать\p{Zs}+на"#,
        "Go": #"язык(?:а|е|ом|у)?|код\p{Zs}+на|пиш[еуая][а-яё]*\p{Zs}+на|переписа[а-яё]*\p{Zs}+на|сервис[а-яё]*\p{Zs}+на|бэкенд[а-яё]*\p{Zs}+на|микросервис[а-яё]*\p{Zs}+на"#,
        "Android": #"под|для\p{Zs}+платформы|платформ[а-яё]*|верси[а-яё]*\p{Zs}+для"#,
        "LoRA": #"адаптер[а-яё]*|вес[а-яё]*|чекпоинт[а-яё]*|дообучени[а-яё]*"#,
        "CUDA": #"драйвер[а-яё]*|ядр[а-яё]*|тулкит[а-яё]*|вычислени[а-яё]*\p{Zs}+на"#,
        "QUIC": #"протокол[а-яё]*|транспорт[а-яё]*"#,
    ].mapValues { try! NSRegularExpression(pattern: #"\b(?:"# + $0 + #")\p{Zs}+\z"#, options: .caseInsensitive) }
    private static let companyCue = try? NSRegularExpression(pattern:
        #"\b(?:компани[яиюей]|компанией|компаний|корпораци[яиюей]|сервис(?:а|ом|у|е)?|платформ[аыуе]|платформой|банк(?:а|ом|у|е)?|вендор(?:а|ом|у|е)?|маркетплейс(?:а|ом|у|е)?|стартап(?:а|ом|у|е)?|продукт(?:а|ом|у|е)?|приложени[яеюем]|мессенджер(?:а|ом|у|е)?|бренд(?:а|ом|у|е)?|групп[аыуеой]|экосистем[аыуеой]|сеть|сети|ритейлер(?:а|ом|у)?|доставк[аиуеой]|company|vendor|platform)[ \u00A0]+\z"#,
        options: .caseInsensitive)
    private static let platformPreposition = try! NSRegularExpression(
        pattern: #"\b(?:в|на)[ \u00A0]+\z"#, options: .caseInsensitive)
    private static let sentenceBreaks = CharacterSet(charactersIn: ".!?…\n\r")
    private static let rereadSite = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{M}\p{N}_/@\\\-‐‑])([а-яё]{2,8}(?:[-‐‑][а-яё]{2,5})?)[\p{Zs}\-‐‑]+(?:продукт|сегмент|рынок|рынк|направлени|модел|продаж)[а-яё]*(?![\p{L}\p{M}\p{N}_/@\\])"#,
        options: .caseInsensitive)
    private static let businessCue = try! NSRegularExpression(pattern:
        #"\b(?:бизнес[а-яё]*|коммерци[а-яё]*|предпринимател[а-яё]*|корпоративн[а-яё]*|розничн[а-яё]*|оптов[а-яё]*)\b"#,
        options: .caseInsensitive)

    private let personalTerms: [String]
    private let personalKeys: Set<String>
    private let personalSpokenKeys: Set<String>
    private let preferredSpellings: [String: String]
    private let preferredNumericSpellings: [String: [String]]
    private let personalFamilies: AbbreviationFamilies
    private let personalPhrases: NSRegularExpression?

    private static let cache = BoundedCache<Data, TechnologyVocabulary>(countLimit: 16)

    static func cached(personalVocabulary: String) -> TechnologyVocabulary {
        cache.value(forKey: Data(personalVocabulary.utf8)) {
            TechnologyVocabulary(personalVocabulary: personalVocabulary)
        }
    }

    init(personalVocabulary: String) {
        personalTerms = VocabularyDictionary.entries(in: personalVocabulary).map(\.text)
        preferredSpellings = Dictionary(personalTerms.map { (Self.key($0), $0) },
                                       uniquingKeysWith: { first, _ in first })
        var numericByCanonical: [String: [String]] = [:]
        var seenNumeric: [String: Set<String>] = [:]
        for term in personalTerms {
            if let canonical = Self.canonicalNumericSpelling(term),
               seenNumeric[canonical, default: []].insert(term).inserted {
                numericByCanonical[canonical, default: []].append(term)
            }
        }
        preferredNumericSpellings = numericByCanonical
        personalKeys = Set(personalTerms.flatMap(TranscriptTerms.dictionaryForms).map(Self.key))
        personalSpokenKeys = Set(personalKeys.map(Self.spokenKey))
        personalFamilies = AbbreviationFamilies(personalVocabulary)
        let phrases = personalTerms.filter { $0.contains(where: \.isWhitespace) }
            .sorted { $0.count > $1.count }
            .map { term in
                term.split(whereSeparator: \.isWhitespace).map { word in
                    word.replacingOccurrences(of: "’", with: "'")
                        .components(separatedBy: "'")
                        .map(NSRegularExpression.escapedPattern(for:))
                        .joined(separator: "['’]")
                }.joined(separator: #"\p{Zs}+"#)
            }
        personalPhrases = phrases.isEmpty ? nil : try? NSRegularExpression(pattern:
            #"(?<![\p{L}\p{M}\p{N}_/\\@\-‐‑])(?<![\p{L}\p{M}\p{N}]['’])(?:"#
            + phrases.joined(separator: "|")
            + #")(?:['’][\p{L}]+)?(?![\p{L}\p{M}\p{N}_/\\@\-‐‑])(?!['’][\p{L}\p{M}\p{N}])"#,
            options: .caseInsensitive)
    }

    func hasPersonalSpokenSpelling(_ spelling: String) -> Bool {
        personalSpokenKeys.contains(Self.spokenKey(spelling))
    }

    func personalPhraseRanges(in text: String) -> [NSRange] {
        personalPhrases?.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range) ?? []
    }

    func apply(to text: String) -> String {
        let replacements = matches(in: text).filter { $0.replacement != nil }
        guard !replacements.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in replacements.reversed() {
            if let replacement = match.replacement { result.replaceCharacters(in: match.range, with: replacement) }
        }
        return result as String
    }

    func matches(in text: String, literalRanges: [NSRange]? = nil) -> [Match] {
        let fullRange = NSRange(text.startIndex..., in: text)
        let ns = text as NSString
        let protected = (literalRanges ?? TranscriptOrthography.literalRanges(in: text))
            + personalPhraseRanges(in: text)
        let tokens = Self.token.matches(in: text, range: fullRange).compactMap { match -> (Range<String.Index>, String)? in
            guard let range = Range(match.range, in: text) else { return nil }
            return (range, String(text[range]))
        }
        let tokenStrings = tokens.map(\.1)
        let twoGisSpellings = preferredNumericSpellings["2ГИС"] ?? []
        var found: [Match] = []
        var index = 0
        while index < tokens.count {
            let first = tokens[index].0.lowerBound
            let before = text[..<first].last
            guard before.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !Self.hyphens.contains($0) }) != false else {
                index += 1
                continue
            }
            let start = tokens[index].1.lowercased()
            let startCandidates: [String]
            if let homoglyphs = RecognitionVocabulary.mixedScriptHomoglyphVariants(of: tokens[index].1) {
                startCandidates = [start] + homoglyphs.map { $0.lowercased() }
            } else {
                startCandidates = [start]
            }
            var patterns: [Pattern] = []
            for candidateStart in startCandidates {
                patterns += (Self.index[candidateStart] ?? []).filter { !$0.vowelStem }
                if Self.mayHaveEnding(candidateStart) {
                    for (stem, _) in Self.declinedForms(candidateStart, includeDerived: true) {
                        patterns += (Self.index[stem] ?? []).filter { $0.words.count == 1 && $0.inflectable }
                    }
                }
            }
            var choices: [(match: Match, width: Int, spoken: Bool, homoglyph: Bool)] = []
            for pattern in patterns {
                let lastIndex = index + pattern.words.count - 1
                guard lastIndex < tokens.count else { continue }
                let numericSpellings = preferredNumericSpellings[pattern.term] ?? []
                let resolvedNumeric: String?
                if numericSpellings.count > 1 {
                    guard let picked = Self.resolvedNumericTerm(for: pattern, spellings: numericSpellings) else { continue }
                    resolvedNumeric = picked
                } else {
                    resolvedNumeric = numericSpellings.first
                }
                if pattern.personalOnly {
                    guard !numericSpellings.isEmpty,
                          !tokens[index...lastIndex].contains(where: { personalKeys.contains(Self.key($0.1)) }) else { continue }
                    let next = lastIndex + 1
                    if start.first?.isNumber == true, next < tokens.count,
                       Self.dataAmountNouns.contains(tokens[next].1.lowercased()),
                       Self.isSpokenGap(text[tokens[lastIndex].0.upperBound..<tokens[next].0.lowerBound]) { continue }
                }
                guard tokens[index..<lastIndex].map({ $0.1.lowercased() }).elementsEqual(pattern.words.dropLast()) else { continue }
                let rawLastToken = tokens[lastIndex].1
                let lastTokenCandidates: [String]
                if let homoglyphs = RecognitionVocabulary.mixedScriptHomoglyphVariants(of: rawLastToken) {
                    lastTokenCandidates = [rawLastToken.lowercased()] + homoglyphs.map { $0.lowercased() }
                } else {
                    lastTokenCandidates = [rawLastToken.lowercased()]
                }
                var ending: String?
                var matchedHomoglyph = false
                for (candidateIdx, lastToken) in lastTokenCandidates.enumerated() {
                    if !pattern.vowelStem && lastToken == pattern.words.last {
                        ending = ""
                        matchedHomoglyph = candidateIdx > 0
                        break
                    } else if pattern.inflectable {
                        let allowed = Self.declinedForms(lastToken, includeDerived: pattern.isAbbreviation, vowelStem: pattern.vowelStem)
                        if let suffix = allowed.first(where: { $0.0 == pattern.words.last })?.1 {
                            ending = suffix
                            matchedHomoglyph = candidateIdx > 0
                            break
                        }
                    }
                }
                guard var ending else { continue }

                let last = tokens[lastIndex].0.upperBound
                let after = text[last...].first
                guard after.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !"+#&'’".contains($0) }) != false else { continue }
                guard ending.isEmpty || after.map(Self.hyphens.contains) != true else { continue }
                let source = String(text[first..<last])
                let base = String(source.dropLast(ending.count)).trimmingCharacters(
                    in: CharacterSet(charactersIn: Self.suffixSeparators))
                if pattern.spoken {
                    let gaps = (index..<lastIndex).map { position in
                        text[tokens[position].0.upperBound..<tokens[position + 1].0.lowerBound]
                    }
                    let blockedByPersonalSpoken = hasPersonalSpokenSpelling(base)
                        && !(Self.spokenKey(base) == Self.spokenKey(pattern.term)
                             && personalKeys.contains(Self.key(pattern.term))
                             && !personalKeys.contains(Self.key(base)))
                    guard gaps.allSatisfy(Self.isSpokenGap),
                          !blockedByPersonalSpoken else { continue }
                    // Guard against matching declined ordinary Russian homonyms
                    // when no explicit company/technical cue is required.
                    if !ending.isEmpty, !pattern.requiresCompanyCue, !pattern.requiresContext {
                        let folded = source.lowercased().replacingOccurrences(of: "ё", with: "е")
                        if TranscriptTerms.isCommonRussianWord(folded)
                            || (source.first?.isUppercase == true && TranscriptTerms.isKnownEntityForm(folded)) {
                            continue
                        }
                    }
                    if pattern.term == "CX", Self.isCXCountingFollower(in: tokens, after: lastIndex, text: text) {
                        continue
                    }
                    if pattern.term == "WhatsApp" {
                        let prevWord = index > 0 ? tokens[index - 1].1 : nil
                        let gapBefore = index > 0 ? text[tokens[index - 1].0.upperBound..<first] : ""
                        let nextTok = lastIndex + 1 < tokens.count ? tokens[lastIndex + 1] : nil
                        let gapAfter = nextTok.map { text[last..<$0.0.lowerBound] } ?? ""
                        let nextFollowedByHyphen = nextTok.flatMap { text[$0.0.upperBound...].first }.map(Self.hyphens.contains) == true
                        if !nextFollowedByHyphen,
                           Self.isWhatsAppConjunctionSlip(prevWord: prevWord, gapBefore: gapBefore, nextWord: nextTok?.1, gapAfter: gapAfter) {
                            continue
                        }
                    }
                    if pattern.term == "2ГИС" {
                        let isGesA = pattern.words.last == "гес" && ending == "а"
                        let isGesaya = pattern.words.last == "гесая"
                        if isGesA || isGesaya {
                            let hasLocativePrep = index > 0
                                && Self.twoGisLocativePrepositions.contains(tokens[index - 1].1.lowercased())
                                && text[tokens[index - 1].0.upperBound..<first].allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
                            if hasLocativePrep {
                                ending = "е"
                            } else if isGesaya {
                                continue
                            }
                        }
                    }
                } else if !matchedHomoglyph, !Self.writtenMatch(base, spelling: pattern.spelling) { continue }

                let range = NSRange(first..<last, in: text)
                if pattern.spoken, pattern.words.count == 1, pattern.requiresContext {
                    let prevToken = index > 0 ? tokens[index - 1] : nil
                    let nextToken = lastIndex + 1 < tokens.count ? tokens[lastIndex + 1] : nil
                    if TranscriptTerms.isVocativePersonalAddress(
                        word: source, range: range, in: ns,
                        previousWord: prevToken?.1, previousRange: prevToken.map { NSRange($0.0, in: text) },
                        nextWord: nextToken?.1, nextRange: nextToken.map { NSRange($0.0, in: text) }
                    ) { continue }
                }
                let samePersonalTermInflected = !ending.isEmpty
                    && !pattern.spoken
                    && Self.key(base) == Self.key(pattern.term)
                    && !personalKeys.contains(Self.key(source))
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                      !personalKeys.contains(Self.key(source)),
                      (!personalKeys.contains(Self.key(base)) || samePersonalTermInflected),
                      personalFamilies.known(source).map({ Self.key($0.text) == Self.key(source) }) != true else { continue }
                if pattern.term == "XL" {
                    guard Self.isSizeRangeContext(tokens: tokenStrings, startIndex: index, endIndex: lastIndex) else { continue }
                } else {
                    guard !pattern.requiresContext
                        || (!Self.requiresNearbyContext(pattern.term) && preferredSpellings[Self.key(pattern.term)] != nil)
                        || Self.hasCue(for: pattern.term, in: text, near: range, protecting: protected) else { continue }
                }
                guard !pattern.requiresCompanyCue || Self.hasPrecedingCompanyCue(in: text, before: range, protecting: protected)
                    || (pattern.inflectable && ending == "е" && Self.hasPlatformPreposition(in: text, before: range, protecting: protected)) else { continue }
                if pattern.term == "Excel", pattern.spoken, ending.isEmpty,
                   Self.isSizeRangeContext(tokens: tokenStrings, startIndex: index, endIndex: lastIndex) {
                    let match = Match(term: "XL", range: range, ending: "", replacement: "XL")
                    choices.append((match, pattern.words.count, pattern.spoken, matchedHomoglyph))
                    continue
                }
                // A personal entry chooses the spelling; it must not disable
                // the curated pronunciations and written aliases of that term.
                let term = resolvedNumeric ?? preferredSpellings[Self.key(pattern.term)] ?? pattern.term
                // Abbreviations keep apostrophe + Russian ending (API'шкой, 2ГИС'ом);
                // non-abbreviation Latin brands stay in invariant base form (в Jira, из Kafka, на HeadHunter).
                let canonical = ending.isEmpty || !AbbreviationFamilies.isBase(term) ? term : AbbreviationFamilies.Form(base: term, ending: ending).text
                let replacement = pattern.spoken || matchedHomoglyph || !ending.isEmpty || pattern.spelling != pattern.term ? canonical : nil
                let match = Match(term: term, range: range, ending: ending, replacement: replacement)
                choices.append((match, pattern.words.count, pattern.spoken, matchedHomoglyph))
            }
            if let longest = choices.max(by: { $0.match.range.length < $1.match.range.length }) {
                let sameSpan = choices.filter { $0.match.range.length == longest.match.range.length }
                let direct = sameSpan.filter { !$0.homoglyph }
                let nonHomoglyph = direct.isEmpty ? sameSpan : direct
                let written = nonHomoglyph.filter { !$0.spoken }
                let preferred = written.isEmpty ? nonHomoglyph : written
                // An exact pronunciation wins over a shorter alias plus a
                // guessed suffix: пи оу is PO, not пи о + the ending у.
                let exact = preferred.filter { $0.match.ending.isEmpty }
                let resolved = exact.isEmpty ? preferred : exact
                if Set(resolved.map { $0.match.term }).count == 1, let choice = resolved.first {
                    found.append(choice.match)
                    index += choice.width
                    continue
                }
            }
            if !twoGisSpellings.isEmpty,
               let special = Self.matchSpecialTwoGis(
                in: text,
                tokens: tokens,
                at: index,
                spellings: twoGisSpellings,
                protected: protected,
                personalKeys: personalKeys
               ) {
                found.append(special.match)
                index += special.width
                continue
            }
            if let specialIOS = Self.matchSpecialFusedIOS(
                in: text,
                tokens: tokens,
                at: index,
                preferredSpelling: preferredSpellings["ios"] ?? "iOS",
                protected: protected,
                personalKeys: personalKeys
            ) {
                found.append(specialIOS)
                index += 1
                continue
            }
            index += 1
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    func observedTerms(in texts: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for text in texts {
            for match in matches(in: text)
            where preferredSpellings[Self.key(match.term)] == nil && seen.insert(Self.key(match.term)).inserted {
                terms.append(match.term)
                if terms.count == limit { return terms }
            }
        }
        return terms
    }

    /// Only a fresh decode may use this suggestion. The visible text and the
    /// meeting term index still require an exact spoken or written match.
    func rereadHint(in text: String) -> (term: String, range: Range<String.Index>)? {
        let full = NSRange(text.startIndex..., in: text)
        let sites = Self.rereadSite.matches(in: text, range: full)
        guard !sites.isEmpty else { return nil }
        let literals = TranscriptOrthography.literalRanges(in: text)
        let protected = literals + (personalPhrases?.matches(in: text, range: full).map(\.range) ?? [])
        let cues = Self.businessCue.matches(in: text, range: full).filter { cue in
            !literals.contains { NSIntersectionRange($0, cue.range).length > 0 }
        }
        guard !cues.isEmpty else { return nil }
        let known = matches(in: text)
        var found: (term: String, range: Range<String.Index>)?
        for site in sites {
            let span = site.range(at: 1)
            guard let range = Range(span, in: text),
                  !protected.contains(where: { NSIntersectionRange($0, site.range).length > 0 }),
                  !known.contains(where: { NSIntersectionRange($0.range, span).length > 0 }),
                  cues.contains(where: { abs($0.range.location - span.location) <= 90 }) else { continue }
            let source = String(text[range])
            let key = Self.spokenKey(source)
            guard key.count >= 5, !personalSpokenKeys.contains(key) else { continue }
            let phonetic = key.filter { $0 != "ь" && $0 != "ъ" }
            let parts = source.lowercased().split { Self.hyphens.contains($0) }
            if parts.count == 3, parts.allSatisfy({ Self.nonNumericLetterNames.contains(String($0)) }) { continue }
            let trailing = parts.dropFirst().last
            let candidates = Self.numericRereadPhonetics.compactMap { term, forms -> (String, Int)? in
                guard !personalKeys.contains(Self.key(term)), personalSpokenKeys.isDisjoint(with: forms) else { return nil }
                let distance = forms.filter { $0.first == phonetic.first }.map { SpokenVocabulary.distance(phonetic, $0) }.min()
                guard let distance else { return nil }
                if distance > 0 {
                    guard distance <= 2, let trailing, let letter = term.last, let pronunciation = Self.letterNames[letter],
                          trailing.hasPrefix(pronunciation) else { return nil }
                }
                return (term, distance)
            }.sorted { $0.1 < $1.1 }
            guard let best = candidates.first, candidates.dropFirst().first?.1 != best.1 else { continue }
            // Only a single localized site is safe to send to the verifier.
            guard found == nil else { return nil }
            found = (best.0, range)
        }
        return found
    }

    static func isCanonical(_ term: String) -> Bool {
        isCuratedTerm(term)
    }

    static func isCuratedTerm(_ term: String) -> Bool {
        (index[words(in: term).first ?? ""] ?? []).contains { $0.term == term }
    }

    static func canonicalNumericSpelling(_ term: String) -> String? {
        guard term.first?.isNumber == true, AbbreviationFamilies.isBase(term) else { return nil }
        return index[key(term)]?.first { !$0.spoken && $0.spelling == term }.map(\.term)
    }

    private static let independentCatalogForms: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        func foldForm(_ raw: String) -> String {
            raw.lowercased()
                .replacingOccurrences(of: "ё", with: "е")
                .replacingOccurrences(of: "’", with: "'")
        }
        func add(_ rawForm: String, canonicalKey: String) {
            let trimmed = rawForm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return }
            map[foldForm(trimmed), default: []].insert(canonicalKey)
            for inflection in RecognitionVocabulary.cyrillicInflectedForms(for: trimmed) {
                map[inflection, default: []].insert(canonicalKey)
            }
        }
        for line in TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard let term = fields.first, !term.isEmpty else { continue }
            let canonicalKey = foldForm(term)
            add(term, canonicalKey: canonicalKey)
            let aliases = fields.count > 2 ? fields[2].split(separator: ";").map(String.init) : []
            for alias in aliases {
                if alias.hasPrefix("=") {
                    add(String(alias.dropFirst()), canonicalKey: canonicalKey)
                } else {
                    var rest = Substring(alias)
                    while let first = rest.first, first == "~" || first == "!" {
                        rest.removeFirst()
                    }
                    add(String(rest), canonicalKey: canonicalKey)
                }
            }
        }
        return map
    }()

    /// True if `folded` matches any single-word catalog term, spoken/written
    /// alias (preserving `C#`/`C++`), or its Cyrillic case inflection whose
    /// canonical term differs from `canonicalTerm`. Keeps `c!`/`?!` homonyms
    /// (e.g. `раст`) as stop-signals against weak automatic replacement without
    /// treating them as confirmations of that brand.
    static func matchesIndependentCatalogForm(_ folded: String, excluding canonicalTerm: String) -> Bool {
        let normalized = folded.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "’", with: "'")
        guard !normalized.isEmpty, let matchedCanonicals = independentCatalogForms[normalized] else { return false }
        var excludedKeys: Set<String> = [
            canonicalTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "ё", with: "е")
                .replacingOccurrences(of: "’", with: "'")
        ]
        if let numericCanonical = canonicalNumericSpelling(canonicalTerm) {
            excludedKeys.insert(
                numericCanonical.lowercased()
                    .replacingOccurrences(of: "ё", with: "е")
                    .replacingOccurrences(of: "’", with: "'")
            )
        }
        return matchedCanonicals.contains { !excludedKeys.contains($0) }
    }

    private static let allCuratedSpokenAliasesByKey: [String: [String]] = {
        var map: [String: [String]] = [:]
        for line in TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard let term = fields.first, !term.isEmpty else { continue }
            let rawAliases = fields.count > 2 ? fields[2].split(separator: ";").map(String.init) : []
            let spoken = rawAliases.compactMap { raw -> String? in
                guard !raw.hasPrefix("=") else { return nil }
                var rest = Substring(raw)
                while let first = rest.first, first == "~" || first == "!" {
                    rest.removeFirst()
                }
                let cleaned = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                return cleaned.isEmpty ? nil : cleaned
            }
            if !spoken.isEmpty {
                map[term.lowercased().replacingOccurrences(of: "ё", with: "е")] = spoken
            }
        }
        return map
    }()

    static func curatedSpokenAliases(for term: String) -> [String] {
        allCuratedSpokenAliasesByKey[term.lowercased().replacingOccurrences(of: "ё", with: "е")] ?? []
    }

    private static func isCXCountingFollower(in tokens: [(Range<String.Index>, String)], after lastIndex: Int, text: String) -> Bool {
        let tail = text[tokens[lastIndex].0.upperBound...].drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
        if tail.first == "%" { return true }
        guard lastIndex + 1 < tokens.count else { return false }
        let gap = text[tokens[lastIndex].0.upperBound..<tokens[lastIndex + 1].0.lowerBound]
        guard gap.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }) else { return false }
        let next = tokens[lastIndex + 1].1.lowercased().replacingOccurrences(of: "ё", with: "е")
        return cxCountingExact.contains(next) || cxCountingPrefixes.contains(where: { next.hasPrefix($0) })
    }

    static func isSizeRangeContext(tokens: [String], startIndex: Int, endIndex: Int) -> Bool {
        let windowStart = max(0, startIndex - 6)
        let windowEnd = min(tokens.count, endIndex + 7)
        for idx in windowStart..<windowEnd {
            let lower = tokens[idx].lowercased().replacingOccurrences(of: "ё", with: "е")
            if spreadsheetCuePrefixes.contains(where: { lower.hasPrefix($0) }) {
                return false
            }
        }
        if startIndex > 0 {
            let prev = tokens[startIndex - 1].lowercased().replacingOccurrences(of: "ё", with: "е")
            if sizeLeadIns.contains(prev) { return true }
        }
        for idx in windowStart..<windowEnd where idx < startIndex || idx > endIndex {
            if sizeTokens.contains(tokens[idx]) {
                return true
            }
        }
        return false
    }

    static func isWhatsAppConjunctionSlip(
        prevWord: String?,
        gapBefore: Substring,
        nextWord: String?,
        gapAfter: Substring
    ) -> Bool {
        guard let prevWord, prevWord.lowercased().replacingOccurrences(of: "ё", with: "е") == "если",
              gapBefore.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }),
              let nextWord, nextWord.lowercased().replacingOccurrences(of: "ё", with: "е") == "что",
              gapAfter.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" || $0 == "," }) else {
            return false
        }
        return true
    }

    private static func resolvedTwoGisCanonical(spellings: [String], preferCyrillic: Bool) -> String? {
        guard !spellings.isEmpty else { return nil }
        if spellings.count == 1 { return spellings[0] }
        if preferCyrillic {
            if let cyr = spellings.first(where: {
                $0.unicodeScalars.contains { (0x410...0x44F).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 }
            }) {
                return cyr
            }
        }
        return spellings.first
    }

    private static func matchSpecialTwoGis(
        in text: String,
        tokens: [(Range<String.Index>, String)],
        at index: Int,
        spellings: [String],
        protected: [NSRange],
        personalKeys: Set<String>
    ) -> (match: Match, width: Int)? {
        let first = tokens[index].0.lowerBound
        let start = tokens[index].1.lowercased()
        // 1) "2G-сё" / "2G-се" (two tokens separated by hyphen/apostrophe) or "2G'се" / "2Gсе" (single token)
        if start == "2g", index + 1 < tokens.count {
            let gap = text[tokens[index].0.upperBound..<tokens[index + 1].0.lowerBound]
            let nextLower = tokens[index + 1].1.lowercased()
            if gap.count == 1, let sep = gap.first, ("'’" + Self.hyphens).contains(sep),
               nextLower == "се" || nextLower == "сё" {
                let last = tokens[index + 1].0.upperBound
                let after = text[last...].first
                if after.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !"+#&'’".contains($0) && !Self.hyphens.contains($0) }) != false {
                    let range = NSRange(first..<last, in: text)
                    let source = String(text[first..<last])
                    if !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                       !personalKeys.contains(Self.key(source)),
                       let canonical = resolvedTwoGisCanonical(spellings: spellings, preferCyrillic: true) {
                        return (Match(term: canonical, range: range, ending: "е", replacement: canonical + "'е"), 2)
                    }
                }
            }
        }
        if twoGisFusedTokens.contains(start) {
            let last = tokens[index].0.upperBound
            let after = text[last...].first
            if after.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !"+#&'’".contains($0) && !Self.hyphens.contains($0) }) != false {
                let range = NSRange(first..<last, in: text)
                let source = String(text[first..<last])
                if !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                   !personalKeys.contains(Self.key(source)),
                   let canonical = resolvedTwoGisCanonical(spellings: spellings, preferCyrillic: true) {
                    return (Match(term: canonical, range: range, ending: "е", replacement: canonical + "'е"), 1)
                }
            }
        }
        // 2) "вдвагиз" / "вдвагис" (+ regular case endings)
        if start.hasPrefix("вдвагис") || start.hasPrefix("вдвагиз") {
            let last = tokens[index].0.upperBound
            let after = text[last...].first
            if after.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !"+#&'’".contains($0) && !Self.hyphens.contains($0) }) != false {
                let rest = String(start.dropFirst())
                var resolvedEnding: String?
                if rest == "двагис" || rest == "двагиз" {
                    resolvedEnding = ""
                } else {
                    for (stem, suffix) in Self.declinedForms(rest, includeDerived: false) where stem == "двагис" || stem == "двагиз" {
                        resolvedEnding = suffix
                        break
                    }
                }
                if let ending = resolvedEnding {
                    let range = NSRange(first..<last, in: text)
                    let source = String(text[first..<last])
                    if !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                       !personalKeys.contains(Self.key(source)),
                       let canonical = resolvedTwoGisCanonical(spellings: spellings, preferCyrillic: true) {
                        let prep = tokens[index].1.first?.isUppercase == true ? "В " : "в "
                        let form = AbbreviationFamilies.Form(base: canonical, ending: ending).text
                        return (Match(term: canonical, range: range, ending: ending, replacement: prep + form), 1)
                    }
                }
            }
        }
        // 3) "над вагистой" / "над вагисте" -> "на 2ГИС'е"
        if start == "над", index + 1 < tokens.count {
            let gap = text[tokens[index].0.upperBound..<tokens[index + 1].0.lowerBound]
            let nextLower = tokens[index + 1].1.lowercased()
            if !gap.isEmpty, gap.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }),
               nextLower == "вагистой" || nextLower == "вагисте" {
                let last = tokens[index + 1].0.upperBound
                let after = text[last...].first
                if after.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !"+#&'’".contains($0) && !Self.hyphens.contains($0) }) != false {
                    let range = NSRange(first..<last, in: text)
                    let source = String(text[first..<last])
                    if !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                       !personalKeys.contains(Self.key(source)),
                       let canonical = resolvedTwoGisCanonical(spellings: spellings, preferCyrillic: true) {
                        let prep = tokens[index].1.first?.isUppercase == true ? "На " : "на "
                        return (Match(term: canonical, range: range, ending: "е", replacement: prep + canonical + "'е"), 2)
                    }
                }
            }
        }
        return nil
    }

    private static func matchSpecialFusedIOS(
        in text: String,
        tokens: [(Range<String.Index>, String)],
        at index: Int,
        preferredSpelling: String,
        protected: [NSRange],
        personalKeys: Set<String>
    ) -> Match? {
        let start = tokens[index].1.lowercased()
        guard iosFusedPrepositionTokens.contains(start) else { return nil }
        let first = tokens[index].0.lowerBound
        let last = tokens[index].0.upperBound
        let after = text[last...].first
        guard after.map({ !Self.isWordCharacter($0) && !Self.attached.contains($0) && !"+#&'’".contains($0) && !Self.hyphens.contains($0) }) != false else {
            return nil
        }
        let range = NSRange(first..<last, in: text)
        let source = String(text[first..<last])
        guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }),
              !personalKeys.contains(Self.key(source)) else { return nil }
        let prep = tokens[index].1.first?.isUppercase == true ? "По " : "по "
        return Match(term: preferredSpelling, range: range, ending: "", replacement: prep + preferredSpelling)
    }

    private static func resolvedNumericTerm(for pattern: Pattern, spellings: [String]) -> String? {
        guard spellings.count > 1 else { return spellings.first }
        let letters = pattern.words.joined().filter(\.isLetter)
        let hasLatin = letters.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
        let hasCyrillic = letters.unicodeScalars.contains {
            (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451
        }
        if hasLatin && !hasCyrillic {
            return spellings.first(where: {
                $0.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
            })
        }
        if hasLatin && hasCyrillic {
            return spellings.first
        }
        if hasCyrillic {
            let hasDigits = pattern.words.contains { $0.contains(where: \.isNumber) }
            let joined = pattern.words.joined()
            if hasDigits || joined.hasPrefix("два") || joined.hasPrefix("дву") {
                return spellings.first(where: {
                    $0.unicodeScalars.contains { (0x410...0x44f).contains($0.value) || $0.value == 0x401 || $0.value == 0x451 }
                })
            }
        }
        return nil
    }

    static func supportsEndings(for term: String) -> Bool {
        inflectableKeys.contains(key(term))
    }

    static func isHiddenFromCandidates(_ term: String) -> Bool {
        hiddenCandidateKeys.contains(key(term))
    }

    private static let hiddenCandidateKeys: Set<String> = Set(
        TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count > 1, fields[1].contains("h") else { return nil }
            return key(String(fields[0]))
        })

    /// Curated homonyms need their own context and ending rules even when the
    /// user has saved the canonical brand spelling in their dictionary.
    static func requiresCompanyContext(_ term: String) -> Bool {
        contextualCompanyKeys.contains(key(term))
    }

    /// Curated homonyms always require domain context cues, including terms
    /// saved in the user's personal dictionary.
    static func requiresNearbyContext(_ term: String) -> Bool {
        contextualNearbyKeys.contains(key(term))
    }

    private static let contextualCompanyKeys: Set<String> = Set(
        TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline).compactMap { (line: Substring) -> String? in
            let fields: [Substring] = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count > 1, fields[1].contains("c"), fields[1].contains("!") else { return nil }
            return key(String(fields[0]))
        })

    private static let contextualNearbyKeys: Set<String> = Set(
        TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline).compactMap { (line: Substring) -> String? in
            let fields: [Substring] = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count > 1, fields[1].contains("?"), fields[1].contains("!") else { return nil }
            return key(String(fields[0]))
        })

    private static let inflectableKeys: Set<String> = Set(
        TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline).compactMap { (line: Substring) -> String? in
            let fields: [Substring] = line.split(separator: "|", omittingEmptySubsequences: false)
            guard let term = fields.first, AbbreviationFamilies.isBase(String(term))
                || (fields.count > 1 && fields[1].contains("i")) else { return nil }
            return key(String(term))
        })

    private static func key(_ text: String) -> String {
        AbbreviationFamilies.key(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func mayHaveEnding(_ word: String) -> Bool {
        word.count >= 3 && (word.last.map(endingLastLetters.contains) == true || word.contains("'") || word.contains("’"))
    }

    private static func declinedForms(_ word: String, includeDerived: Bool = true, vowelStem: Bool = false) -> [(String, String)] {
        if !vowelStem, let separator = word.lastIndex(where: suffixSeparators.contains) {
            let tail = String(word[word.index(after: separator)...])
            guard let ending = AbbreviationFamilies.ending(tail, numeric: word.first?.isNumber == true, separator: word[separator]) else { return [] }
            if !includeDerived && !latinBrandCaseEndings.contains(ending) { return [] }
            return [(String(word[..<separator]), ending)]
        }
        let endings: [String]
        if vowelStem {
            endings = vowelStemEndings
        } else if includeDerived {
            endings = AbbreviationFamilies.caseEndings + AbbreviationFamilies.matchingDerivedEndings(in: word)
                + latinBrandCaseEndings.filter { !AbbreviationFamilies.caseEndings.contains($0) }
        } else {
            endings = latinBrandCaseEndings
        }
        return endings.compactMap { ending in
            guard word.count > ending.count, word.hasSuffix(ending) else { return nil }
            return (String(word.dropLast(ending.count)), ending)
        }
    }

    private static func writtenMatch(_ source: String, spelling: String) -> Bool {
        guard !source.contains(where: \.isNewline) else { return false }
        let flattened = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return spelling.contains(" ") && spelling == spelling.lowercased()
            ? flattened.lowercased() == spelling : flattened == spelling
    }

    private static func hasCue(for term: String, in text: String, near range: NSRange, protecting protected: [NSRange]) -> Bool {
        let ns = text as NSString
        let left = ns.rangeOfCharacter(from: sentenceBreaks, options: .backwards, range: NSRange(location: 0, length: range.location))
        let start = max(left.location == NSNotFound ? 0 : NSMaxRange(left), range.location - 72)
        let preceding = NSRange(location: start, length: range.location - start)
        var cues = precedingCues[term]?.matches(in: text, range: preceding) ?? []
        if let nearbyCue = nearbyCues[term] {
            let right = ns.rangeOfCharacter(from: sentenceBreaks, options: [],
                range: NSRange(location: NSMaxRange(range), length: ns.length - NSMaxRange(range)))
            let end = min(right.location == NSNotFound ? ns.length : right.location, NSMaxRange(range) + 72)
            let window = NSRange(location: start, length: end - start)
            if term == "Толк",
               tolkIdiom.matches(in: text, range: window).contains(where: { NSIntersectionRange($0.range, range).length > 0 }) {
                return false
            }
            cues += nearbyCue.matches(in: text, range: window)
        }
        return cues.contains { cue in
            (protected + [range]).allSatisfy { NSIntersectionRange($0, cue.range).length == 0 }
        }
    }

    static func hasPrecedingCompanyCue(in text: String, before range: NSRange, protecting protected: [NSRange]) -> Bool {
        let start = max(0, range.location - 32)
        guard let cue = companyCue?.firstMatch(in: text, range: NSRange(location: start, length: range.location - start)) else { return false }
        return !protected.contains { NSIntersectionRange($0, cue.range).length > 0 }
    }

    private static func hasPlatformPreposition(in text: String, before range: NSRange, protecting protected: [NSRange]) -> Bool {
        let start = max(0, range.location - 12)
        guard let cue = platformPreposition.firstMatch(in: text, range: NSRange(location: start, length: range.location - start)) else { return false }
        return !protected.contains { NSIntersectionRange($0, cue.range).length > 0 }
    }

    private static func spokenSeparator(_ character: Character) -> Bool {
        (!character.isNewline && character.isWhitespace) || hyphens.contains(character)
    }

    private static func isSpokenGap(_ gap: Substring) -> Bool {
        !gap.isEmpty && (gap.allSatisfy { $0.isWhitespace && !$0.isNewline }
            || (gap.count == 1 && gap.first.map(hyphens.contains) == true))
    }

    private static let letterNames: [Character: String] = [
        "A": "эй", "B": "би", "C": "си", "D": "ди", "E": "и", "F": "эф", "G": "джи", "H": "эйч", "I": "ай",
        "J": "джей", "K": "кей", "L": "эл", "M": "эм", "N": "эн", "O": "оу", "P": "пи", "Q": "кью", "R": "ар",
        "S": "эс", "T": "ти", "U": "ю", "V": "ви", "W": "дабл ю", "X": "икс", "Y": "вай", "Z": "зет", "2": "ту"
    ]
    private static let nonNumericLetterNames: Set<String> = Set(letterNames.filter { $0.key != "2" }.map(\.value))

    private static func words(in spelling: String) -> [String] {
        let ns = spelling as NSString
        return token.matches(in: spelling, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range).lowercased() }
    }

    /// Produce fused, spaced and partly fused forms from verified syllables.
    private static func spellings(for syllables: [String]) -> [[String]] {
        guard let first = syllables.first else { return [] }
        return syllables.dropFirst().reduce([[first]]) { prefixes, next in
            prefixes.flatMap { prefix in [prefix + [next], Array(prefix.dropLast()) + [prefix.last! + next]] }
        }
    }

    private static func spokenKey(_ text: String) -> String { key(text).filter { !spokenSeparator($0) } }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character.unicodeScalars.contains {
            CharacterSet.nonBaseCharacters.contains($0)
        }
    }

    private static let numericRereadPhonetics: [String: Set<String>] = {
        var result: [String: Set<String>] = [:]
        for patterns in index.values {
            for pattern in patterns where pattern.spoken && pattern.term.count == 3 && pattern.term.dropFirst().first == "2" {
                let joined = pattern.words.joined()
                guard joined.unicodeScalars.allSatisfy({ (0x430...0x44F).contains($0.value) || $0.value == 0x451 }) else { continue }
                result[pattern.term, default: []].insert(joined)
            }
        }
        return result
    }()

    private static let index: [String: [Pattern]] = {
        var result: [String: [Pattern]] = [:]
        for line in TechnologyVocabularyCatalog.entries.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let term = fields[0]
            let mode = fields.count > 1 ? fields[1] : ""
            let isAbbreviation = AbbreviationFamilies.isBase(term)
            let inflectable = isAbbreviation || mode.contains("i")
            let aliases = fields.count > 2 ? fields[2].split(separator: ";").map(String.init) : []
            var spoken = aliases.filter { !$0.hasPrefix("=") }.map { alias -> (syllables: [String], personalOnly: Bool, noInflect: Bool) in
                var rest = Substring(alias)
                var personalOnly = false
                var noInflect = false
                while let first = rest.first, first == "~" || first == "!" {
                    if first == "~" { personalOnly = true }
                    if first == "!" { noInflect = true }
                    rest.removeFirst()
                }
                return (syllables: rest.split(separator: " ").map(String.init), personalOnly: personalOnly, noInflect: noInflect)
            }
            if mode == "+" {
                let letters = term.compactMap { letterNames[$0] }
                if letters.count == term.count {
                    spoken.append((letters.flatMap { $0.split(separator: " ").map(String.init) }, false, false))
                }
            }
            var patterns = ([term] + aliases.filter { $0.hasPrefix("=") }.map { String($0.dropFirst()) }).map { spelling in
                Pattern(term: term, words: words(in: spelling), spelling: spelling, spoken: false, personalOnly: false,
                        requiresContext: (mode.contains("?") && spelledLikeAlias(spelling, spoken.map(\.syllables))) || term == "Go",
                        requiresCompanyCue: mode.contains("c") && spelledLikeAlias(spelling, spoken.map(\.syllables)),
                        inflectable: inflectable, isAbbreviation: isAbbreviation, vowelStem: false)
            }
            var seen = Set<[String]>()
            var seenVowelStems = Set<[String]>()
            for (syllables, personalOnly, noInflect) in spoken where syllables.count <= 8 {
                let needsCue = mode.contains("?") || (mode == "w" && syllables.joined().allSatisfy(\.isASCII))
                let aliasInflectable = inflectable && !noInflect
                for spelling in spellings(for: syllables) where seen.insert(spelling).inserted {
                    patterns.append(Pattern(term: term, words: spelling, spelling: "", spoken: true, personalOnly: personalOnly,
                                            requiresContext: needsCue,
                                            requiresCompanyCue: mode.contains("c"),
                                            inflectable: aliasInflectable, isAbbreviation: isAbbreviation, vowelStem: false))
                    // Register vowel-stripped stems for Russian -а/-я spoken brand aliases
                    // (e.g. джира -> джир + е/ы/у/ой, кафка -> кафк + и/е/у/ой, фигма -> фигм + ой/е/ы).
                    if aliasInflectable, !isAbbreviation, let last = spelling.last,
                       last.count >= 5, last.hasSuffix("а") || last.hasSuffix("я") {
                        var stemmed = spelling
                        stemmed[stemmed.count - 1] = String(last.dropLast())
                        if seenVowelStems.insert(stemmed).inserted {
                            patterns.append(Pattern(term: term, words: stemmed, spelling: "", spoken: true, personalOnly: personalOnly,
                                                    requiresContext: needsCue,
                                                    requiresCompanyCue: mode.contains("c"),
                                                    inflectable: true, isAbbreviation: false, vowelStem: true))
                        }
                    }
                }
            }
            for pattern in patterns {
                if let first = pattern.words.first { result[first, default: []].append(pattern) }
            }
        }
        return result
    }()

    private static func spelledLikeAlias(_ spelling: String, _ aliases: [[String]]) -> Bool {
        aliases.contains { $0.joined().lowercased() == spokenKey(spelling) }
    }
}

/// Structural decomposition of a glossary term into meaningful distinguishing
/// components (words across separators, attached uppercase initialisms, and
/// embedded numeric suffixes) without splitting camelCase single-word brands.
struct TermComponents {
    enum Kind: Hashable {
        case word
        case initialism
        case numeric
    }

    struct Component: Hashable {
        let raw: String
        let folded: String
        let kind: Kind
        let hasEmbeddedNumeric: Bool
    }

    private struct VariantBundle {
        let forms: Set<String>
        let keys: Set<String>
    }

    let term: String
    let components: [Component]
    let hasExplicitWordSeparator: Bool
    private let defaultExtraByComponent: [Set<String>]

    var isMultiComponent: Bool { components.count >= 2 }

    private static let componentsCache = BoundedCache<Data, TermComponents>(countLimit: 4096)
    private static let wordVariantsCache = BoundedCache<Component, VariantBundle>(countLimit: 4096)
    private static let initialismFormsCache = BoundedCache<Component, VariantBundle>(countLimit: 4096)

    static func cached(term: String) -> TermComponents {
        componentsCache.value(forKey: Data(term.utf8)) {
            TermComponents(term: term)
        }
    }

    private static let knownLeadingInitialisms: Set<String> = [
        "AI", "UI", "UX", "ML", "LLM", "DB", "OS", "API", "SQL", "SDK", "CLI",
        "CSS", "JS", "TS", "PR", "HR", "QA", "BI", "VR", "AR", "IT", "CI", "CD"
    ]
    private static let explicitSeparators = "-‐‑./"
    private static let singleDigitWords: [String: Set<String>] = [
        "0": ["0", "ноль", "нуль", "зеро", "зиро", "зироу", "zero"],
        "1": ["1", "один", "одна", "одно", "раз", "ван", "уан", "one"],
        "2": ["2", "два", "две", "двух", "дву", "ту", "two"],
        "3": ["3", "три", "трех", "фри", "three"],
        "4": ["4", "четыре", "четырех", "фор", "фо", "four"],
        "5": ["5", "пять", "файв", "five"],
        "6": ["6", "шесть", "сикс", "six"],
        "7": ["7", "семь", "севен", "сэвен", "seven"],
        "8": ["8", "восемь", "эйт", "eight"],
        "9": ["9", "девять", "найн", "nine"]
    ]
    private static let teensWords: [String: Set<String>] = [
        "10": ["10", "десять", "тен", "тэн", "ten"],
        "11": ["11", "одиннадцать", "eleven"],
        "12": ["12", "двенадцать", "twelve"],
        "13": ["13", "тринадцать", "thirteen"],
        "14": ["14", "четырнадцать", "fourteen"],
        "15": ["15", "пятнадцать", "fifteen"],
        "16": ["16", "шестнадцать", "sixteen"],
        "17": ["17", "семнадцать", "seventeen"],
        "18": ["18", "восемнадцать", "eighteen"],
        "19": ["19", "девятнадцать", "nineteen"]
    ]
    private static let tensWords: [String: Set<String>] = [
        "20": ["20", "двадцать", "твенти", "twenty"],
        "30": ["30", "тридцать", "thirty"],
        "40": ["40", "сорок", "forty"],
        "50": ["50", "пятьдесят", "fifty"],
        "60": ["60", "шестьдесят", "sixty"],
        "70": ["70", "семьдесят", "seventy"],
        "80": ["80", "восемьдесят", "eighty"],
        "90": ["90", "девяносто", "ninety"]
    ]

    init(term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        self.term = trimmed
        let rawParts = trimmed.split(whereSeparator: { $0.isWhitespace || Self.explicitSeparators.contains($0) })
            .map(String.init)
        self.hasExplicitWordSeparator = rawParts.count >= 2
        let parsedComponents = rawParts.flatMap(Self.decomposePart)
        self.components = parsedComponents
        if parsedComponents.count >= 2 {
            self.defaultExtraByComponent = Self.extraTokensByComponent(
                components: parsedComponents,
                term: trimmed,
                spokenAliases: TechnologyVocabulary.curatedSpokenAliases(for: trimmed)
            )
        } else {
            self.defaultExtraByComponent = []
        }
    }

    private static func fold(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func decomposePart(_ part: String) -> [Component] {
        guard !part.isEmpty else { return [] }
        if part.allSatisfy(\.isNumber) {
            return [Component(raw: part, folded: fold(part), kind: .numeric, hasEmbeddedNumeric: true)]
        }
        if part.count == 1 {
            let isUpper = part == part.uppercased() && part != part.lowercased()
            return [Component(raw: part, folded: fold(part), kind: isUpper ? .initialism : .word, hasEmbeddedNumeric: false)]
        }
        if AbbreviationFamilies.isBase(part) || (part.count <= 4 && part.contains(where: \.isNumber)) {
            let isAllUpper = part == part.uppercased() && part != part.lowercased()
            let isInit = isAllUpper && (1...6).contains(part.count)
            return [Component(raw: part, folded: fold(part), kind: isInit ? .initialism : .word, hasEmbeddedNumeric: part.contains(where: \.isNumber))]
        }
        if part == part.uppercased() && part != part.lowercased() {
            return [Component(raw: part, folded: fold(part), kind: .word, hasEmbeddedNumeric: part.contains(where: \.isNumber))]
        }
        if let digitIdx = part.firstIndex(where: \.isNumber) {
            let prefix = String(part[..<digitIdx])
            let suffix = String(part[digitIdx...])
            if prefix.filter(\.isLetter).count >= 3 {
                if suffix.allSatisfy(\.isNumber) {
                    return decomposePart(prefix) + [Component(raw: suffix, folded: fold(suffix), kind: .numeric, hasEmbeddedNumeric: true)]
                }
                if suffix.count <= 4 && suffix == suffix.uppercased() && suffix != suffix.lowercased() {
                    return decomposePart(prefix) + [Component(raw: suffix, folded: fold(suffix), kind: .initialism, hasEmbeddedNumeric: true)]
                }
            }
        }
        let chars = Array(part)
        var upperTailCount = 0
        for ch in chars.reversed() {
            if ch.isLetter && ch.isUppercase {
                upperTailCount += 1
            } else {
                break
            }
        }
        if upperTailCount >= 2 {
            let splitIndex = chars.count - upperTailCount
            if splitIndex > 0, chars[splitIndex - 1].isLetter && chars[splitIndex - 1].isLowercase {
                let prefix = String(chars[..<splitIndex])
                if prefix.filter(\.isLetter).count >= 3 {
                    let tail = String(chars[splitIndex...])
                    return decomposePart(prefix) + [Component(raw: tail, folded: fold(tail), kind: .initialism, hasEmbeddedNumeric: false)]
                }
            }
        }
        var upperHeadCount = 0
        for ch in chars {
            if ch.isLetter && ch.isUppercase {
                upperHeadCount += 1
            } else {
                break
            }
        }
        if upperHeadCount >= 3 {
            let head = String(chars[..<(upperHeadCount - 1)])
            let tail = String(chars[(upperHeadCount - 1)...])
            if knownLeadingInitialisms.contains(head), tail.count >= 2, tail.dropFirst().first?.isLowercase == true {
                return [Component(raw: head, folded: fold(head), kind: .initialism, hasEmbeddedNumeric: false)] + decomposePart(tail)
            }
        }
        return [Component(raw: part, folded: fold(part), kind: .word, hasEmbeddedNumeric: part.contains(where: \.isNumber))]
    }

    static func spanConfirmsAddedComponents(sourceSpan: String, term: String, spokenAliases: [String] = []) -> Bool {
        let decomposed = cached(term: term)
        guard decomposed.isMultiComponent else { return true }
        let tokens = tokenizeSpan(sourceSpan)
        guard !tokens.isEmpty else { return false }
        let extraByComponent = spokenAliases.isEmpty
            ? decomposed.defaultExtraByComponent
            : extraTokensByComponent(components: decomposed.components, term: term, spokenAliases: spokenAliases)

        if tokens.count >= 2 {
            let first = tokens[0]
            let last = tokens[tokens.count - 1]
            if AbbreviationFamilies.isRussianFunctionWord(first) {
                guard componentMatchesBoundaryFunctionWord(decomposed.components[0], token: first) else {
                    return false
                }
            }
            if AbbreviationFamilies.isRussianFunctionWord(last) {
                guard componentMatchesBoundaryFunctionWord(decomposed.components[decomposed.components.count - 1], token: last) else {
                    return false
                }
            }
            return matchMultiTokens(tokens, tokenIndex: 0, components: decomposed.components, compIndex: 0, extraByComponent: extraByComponent)
        }

        let single = tokens[0]
        let singleForms = Set([single] + RecognitionVocabulary.cyrillicBaseStems(for: single))
        for (idx, comp) in decomposed.components.enumerated() {
            if isBaseOrInflectionMatch(comp, forms: singleForms, extraTokens: extraByComponent[idx]) {
                return false
            }
        }
        return matchFusedSingleToken(single, components: decomposed.components, compIndex: 0, extraByComponent: extraByComponent)
    }

    private static func tokenizeSpan(_ sourceSpan: String) -> [String] {
        sourceSpan.split(whereSeparator: { $0.isWhitespace || explicitSeparators.contains($0) || $0 == "&" })
            .compactMap { rawPiece -> String? in
                let piece = String(rawPiece)
                let cleaned: String
                if let sep = piece.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                    let head = String(piece[..<sep])
                    let tail = String(piece[piece.index(after: sep)...])
                    if !head.isEmpty, AbbreviationFamilies.ending(tail, numeric: head.first?.isNumber == true) != nil {
                        cleaned = head
                    } else {
                        cleaned = piece
                    }
                } else {
                    cleaned = piece
                }
                let folded = fold(cleaned)
                return folded.isEmpty ? nil : folded
            }
    }

    private static func extraTokensByComponent(components: [Component], term: String, spokenAliases: [String]) -> [Set<String>] {
        var result = Array(repeating: Set<String>(), count: components.count)
        let aliases = spokenAliases.isEmpty ? TechnologyVocabulary.curatedSpokenAliases(for: term) : spokenAliases
        for alias in aliases {
            let words = alias.split(whereSeparator: { $0.isWhitespace || explicitSeparators.contains($0) })
                .map { fold(String($0)) }
                .filter { !$0.isEmpty }
            if words.count == components.count {
                for idx in components.indices {
                    result[idx].insert(words[idx])
                }
            } else if words.count > components.count, let firstWord = words.first,
                      let firstComp = components.first, firstComp.kind == .word {
                result[0].insert(firstWord)
            }
        }
        return result
    }

    private static func componentMatchesBoundaryFunctionWord(_ comp: Component, token: String) -> Bool {
        if comp.folded == token { return true }
        if comp.kind == .numeric {
            return numericMatchesTokens(comp.folded, tokens: [token][0..<1])
        }
        guard comp.kind == .initialism, let firstChar = comp.folded.first else { return false }
        if String(firstChar) == token { return true }
        if let eng = SpokenVocabulary.letterNames[firstChar], eng == token { return true }
        if let rus = SpokenVocabulary.russianInitialismLetterMap[firstChar], rus.contains(token) { return true }
        return false
    }

    private static func numericMatchesTokens(_ digits: String, tokens: ArraySlice<String>) -> Bool {
        guard !tokens.isEmpty else { return false }
        let joined = tokens.joined()
        if joined == digits { return true }
        if digits.count == 1, let words = singleDigitWords[digits] {
            return tokens.count == 1 && words.contains(tokens[tokens.startIndex])
        }
        if digits.count == 2, let teens = teensWords[digits] {
            return tokens.count == 1 && teens.contains(tokens[tokens.startIndex])
        }
        if digits.count == 2, let firstDigit = digits.first, let secondDigit = digits.last {
            let tensKey = String(firstDigit) + "0"
            let onesKey = String(secondDigit)
            if onesKey == "0", let tens = tensWords[tensKey] {
                return tokens.count == 1 && tens.contains(tokens[tokens.startIndex])
            }
            if let tens = tensWords[tensKey], let ones = singleDigitWords[onesKey] {
                if tokens.count == 2 && tens.contains(tokens[tokens.startIndex]) && ones.contains(tokens[tokens.startIndex + 1]) {
                    return true
                }
                if tokens.count == 1 && tens.contains(where: { t in ones.contains(where: { o in tokens[tokens.startIndex] == t + o }) }) {
                    return true
                }
            }
            if let firstWords = singleDigitWords[String(firstDigit)], let ones = singleDigitWords[onesKey] {
                if tokens.count == 2 && firstWords.contains(tokens[tokens.startIndex]) && ones.contains(tokens[tokens.startIndex + 1]) {
                    return true
                }
                if tokens.count == 1 && firstWords.contains(where: { f in ones.contains(where: { o in tokens[tokens.startIndex] == f + o }) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func initialismFormBundle(for comp: Component, extraTokens: Set<String>) -> VariantBundle {
        let base = initialismFormsCache.value(forKey: comp) {
            let forms = initialismForms(for: comp, extraTokens: [])
            let keys = Set(forms.map(SpokenVocabulary.phoneticKey).filter { $0.count >= 2 })
            return VariantBundle(forms: forms, keys: keys)
        }
        guard !extraTokens.isEmpty else { return base }
        var forms = base.forms
        forms.formUnion(extraTokens)
        var keys = base.keys
        for extra in extraTokens {
            let k = SpokenVocabulary.phoneticKey(extra)
            if k.count >= 2 { keys.insert(k) }
        }
        return VariantBundle(forms: forms, keys: keys)
    }

    private static func initialismForms(for comp: Component, extraTokens: Set<String>) -> Set<String> {
        var forms: Set<String> = [comp.folded, SpokenVocabulary.transliterate(comp.folded)]
        forms.formUnion(extraTokens)
        if comp.hasEmbeddedNumeric {
            var embeddedForms = [""]
            for ch in comp.folded {
                var options: [String] = [String(ch)]
                if let digitWords = singleDigitWords[String(ch)] {
                    options.append(contentsOf: digitWords)
                } else {
                    if let eng = SpokenVocabulary.letterNames[ch] { options.append(eng) }
                    if let rus = SpokenVocabulary.russianInitialismLetterMap[ch] { options.append(contentsOf: rus) }
                }
                var next: [String] = []
                for prefix in embeddedForms {
                    for opt in options {
                        next.append(prefix + opt)
                        if next.count >= 48 { break }
                    }
                    if next.count >= 48 { break }
                }
                embeddedForms = next
            }
            forms.formUnion(embeddedForms)
            return forms
        }
        var engCombos = [""]
        var rusCombos = [""]
        var spellCombos = [""]
        for ch in comp.folded {
            if let eng = SpokenVocabulary.letterNames[ch] {
                engCombos = engCombos.map { $0 + eng }
                if ch == "q" {
                    engCombos.append(contentsOf: engCombos.map { $0.replacingOccurrences(of: "кью", with: "ку") })
                }
            } else {
                engCombos = engCombos.map { $0 + String(ch) }
            }
            if let rusOpts = SpokenVocabulary.russianInitialismLetterMap[ch] {
                rusCombos = rusCombos.flatMap { p in rusOpts.map { p + $0 } }
                if rusCombos.count > 16 { rusCombos = Array(rusCombos.prefix(16)) }
            } else {
                rusCombos = rusCombos.map { $0 + String(ch) }
            }
            if let spellOpts = SpokenVocabulary.cyrillicSpellLetterMap[ch] {
                spellCombos = spellCombos.flatMap { p in spellOpts.map { p + $0 } }
                if spellCombos.count > 16 { spellCombos = Array(spellCombos.prefix(16)) }
            } else {
                spellCombos = spellCombos.map { $0 + String(ch) }
            }
        }
        forms.formUnion(engCombos)
        forms.formUnion(rusCombos)
        if comp.folded.count >= 2 {
            forms.formUnion(spellCombos)
        }
        if comp.folded == "sql" {
            forms.formUnion(["сиквел", "эскьюэл", "эскуэл", "кьюэл", "куэл", "скл"])
        }
        return forms
    }

    private static func wordVariantBundle(for comp: Component, extraTokens: Set<String>) -> VariantBundle {
        let base = wordVariantsCache.value(forKey: comp) {
            let variants = wordVariants(for: comp, extraTokens: [])
            let keys = Set(variants.map(SpokenVocabulary.phoneticKey).filter { !$0.isEmpty })
            return VariantBundle(forms: variants, keys: keys)
        }
        guard !extraTokens.isEmpty else { return base }
        var variants = base.forms
        variants.formUnion(extraTokens)
        var keys = base.keys
        for extra in extraTokens {
            let k = SpokenVocabulary.phoneticKey(extra)
            if !k.isEmpty { keys.insert(k) }
        }
        return VariantBundle(forms: variants, keys: keys)
    }

    private static func wordVariants(for comp: Component, extraTokens: Set<String>) -> Set<String> {
        var variants: Set<String> = [comp.folded]
        variants.formUnion(extraTokens)
        variants.formUnion(SpokenVocabulary.phoneticVariants(for: comp.raw).map(fold))
        variants.formUnion(RecognitionVocabulary.cyrillicInflectedForms(for: comp.raw))
        if comp.folded == "postgre" {
            variants.formUnion(["постгрес", "postgres", "постгре"])
        }
        return variants
    }

    private static func isBaseOrInflectionMatch(_ comp: Component, forms: Set<String>, extraTokens: Set<String>) -> Bool {
        switch comp.kind {
        case .numeric:
            return forms.contains { numericMatchesTokens(comp.folded, tokens: [$0][0..<1]) }
        case .initialism:
            let expected = initialismFormBundle(for: comp, extraTokens: extraTokens).forms
            return !forms.isDisjoint(with: expected)
        case .word:
            let bundle = wordVariantBundle(for: comp, extraTokens: extraTokens)
            if !forms.isDisjoint(with: bundle.forms) { return true }
            let compKeys = bundle.keys.filter { $0.count >= 2 }
            let formKeys = Set(forms.map(SpokenVocabulary.phoneticKey).filter { $0.count >= 2 })
            return !compKeys.isDisjoint(with: formKeys)
        }
    }

    private static func componentMatchesSlice(_ comp: Component, slice: ArraySlice<String>, extraTokens: Set<String>) -> Bool {
        guard !slice.isEmpty else { return false }
        switch comp.kind {
        case .numeric:
            return numericMatchesTokens(comp.folded, tokens: slice)
        case .initialism:
            let bundle = initialismFormBundle(for: comp, extraTokens: extraTokens)
            let expected = bundle.forms
            let joined = slice.joined()
            if expected.contains(joined) { return true }
            if comp.hasEmbeddedNumeric {
                let digits = String(comp.folded.filter(\.isNumber))
                guard !digits.isEmpty,
                      slice.indices.contains(where: { idx in
                          numericMatchesTokens(digits, tokens: slice[idx...idx])
                      }) || expected.contains(joined) else { return false }
                return expected.contains(joined)
            }
            if slice.count == 1 {
                let stems = RecognitionVocabulary.cyrillicBaseStems(for: joined)
                if stems.contains(where: expected.contains) { return true }
            }
            let joinedKey = SpokenVocabulary.phoneticKey(joined)
            if comp.folded.count >= 2, joinedKey.count >= 2 {
                if bundle.keys.contains(joinedKey) { return true }
            }
            return false
        case .word:
            guard slice.count == 1 || (slice.count == 2 && !slice.contains(where: { AbbreviationFamilies.isRussianFunctionWord($0) })) else { return false }
            let tok = slice.count == 1 ? slice[slice.startIndex] : slice.joined()
            let bundle = wordVariantBundle(for: comp, extraTokens: extraTokens)
            let variants = bundle.forms
            let tokForms = slice.count == 1
                ? Set([tok] + RecognitionVocabulary.cyrillicBaseStems(for: tok))
                : Set([tok])
            if !tokForms.isDisjoint(with: variants) { return true }
            if tokForms.contains(where: { tf in
                variants.contains { cv in min(tf.count, cv.count) >= 4 && (tf.hasPrefix(cv) || cv.hasPrefix(tf)) }
            }) { return true }
            let compKeys = bundle.keys
            let tokKeys = Set(tokForms.map(SpokenVocabulary.phoneticKey).filter { !$0.isEmpty })
            if !tokKeys.isDisjoint(with: compKeys) { return true }
            for tk in tokKeys where tk.count >= 4 {
                for ck in compKeys where ck.count >= 4 && tk.first == ck.first && abs(tk.count - ck.count) <= 1 {
                    if SpokenVocabulary.distance(tk, ck) <= 1 { return true }
                }
            }
            return false
        }
    }

    private static func matchMultiTokens(
        _ tokens: [String],
        tokenIndex: Int,
        components: [Component],
        compIndex: Int,
        extraByComponent: [Set<String>]
    ) -> Bool {
        if compIndex == components.count {
            return tokenIndex == tokens.count
        }
        guard tokenIndex < tokens.count else { return false }
        let comp = components[compIndex]
        let maxWidth: Int
        switch comp.kind {
        case .word: maxWidth = min(2, tokens.count - tokenIndex)
        case .numeric: maxWidth = min(2, tokens.count - tokenIndex)
        case .initialism: maxWidth = min(4, tokens.count - tokenIndex)
        }
        guard maxWidth >= 1 else { return false }
        for width in 1...maxWidth {
            let end = tokenIndex + width
            if componentMatchesSlice(comp, slice: tokens[tokenIndex..<end], extraTokens: extraByComponent[compIndex]) {
                if matchMultiTokens(tokens, tokenIndex: end, components: components, compIndex: compIndex + 1, extraByComponent: extraByComponent) {
                    return true
                }
            }
        }
        return false
    }

    private static func matchFusedSingleToken(
        _ remainder: String,
        components: [Component],
        compIndex: Int,
        extraByComponent: [Set<String>]
    ) -> Bool {
        if compIndex == components.count {
            return remainder.isEmpty
        }
        guard !remainder.isEmpty else { return false }
        let comp = components[compIndex]
        if compIndex == components.count - 1 {
            if comp.kind == .initialism && comp.folded.count == 1 && remainder.count == 1 {
                return false
            }
            return componentMatchesSlice(comp, slice: [remainder][0..<1], extraTokens: extraByComponent[compIndex])
        }
        let chars = Array(remainder)
        let minPrefix = comp.folded.count == 1 ? 1 : 2
        guard chars.count > minPrefix else { return false }
        for split in minPrefix..<chars.count {
            let prefix = String(chars[..<split])
            let suffix = String(chars[split...])
            if componentMatchesSlice(comp, slice: [prefix][0..<1], extraTokens: extraByComponent[compIndex]) {
                if matchFusedSingleToken(suffix, components: components, compIndex: compIndex + 1, extraByComponent: extraByComponent) {
                    return true
                }
            }
        }
        return false
    }
}
