import Foundation

/// Shared by bounded audio repairs; callers supply a normalized word key.
enum RecognitionNegation {
    private static let russian: Set<String> = [
        "не", "нет", "ни", "без", "нельзя", "никогда", "никто", "никого", "никому", "никем",
        "ничто", "ничего", "ничему", "ничем", "нигде", "никак", "никуда", "ниоткуда",
        "нисколько", "нискольких", "нискольким", "нисколькими", "некого", "некому", "некем",
        "нечего", "нечему", "нечем", "негде", "некуда", "неоткуда", "незачем", "некогда",
        "ничей", "ничья", "ничье", "ничьи", "ничьего", "ничьей", "ничьему", "ничьим", "ничьих", "ничьими", "ничью"
    ]
    private static let adjectiveEndings: Set<String> = ["ой", "ого", "ому", "им", "ом", "ая", "ую", "ое", "ие", "их", "ими"]
    private static let english: Set<String> = [
        "not", "never", "none", "nor", "without", "nothing", "cannot", "neither", "nobody", "nowhere", "noone"
    ]

    static func isRussian(_ word: String) -> Bool {
        russian.contains(word)
            || (word.hasPrefix("никак") && adjectiveEndings.contains(String(word.dropFirst(5))))
    }

    static func isEnglish(_ word: String) -> Bool { english.contains(word) || word.hasSuffix("n't") }
}

/// Keep lexical quantities unchanged even when both decoders miss them.
enum RecognitionNumeral {
    private static let english: Set<String> = [
        "zero", "nought", "naught", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million", "billion", "trillion", "hundreds", "thousands", "millions",
        "billions", "trillions", "dozen", "dozens", "half", "halves", "quarter", "quarters", "double", "triple",
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
        "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth",
        "nineteenth", "twentieth", "thirtieth", "fortieth", "fiftieth", "sixtieth", "seventieth", "eightieth",
        "ninetieth", "hundredth", "thousandth", "millionth", "billionth", "trillionth"
    ]
    private static let russianCardinals: Set<String> = [
        "один", "одна", "одно", "одни", "одного", "одной", "одному", "одним", "одном", "одну", "одною", "одних", "одними",
        "два", "две", "двух", "двум", "двумя", "три", "трех", "трем", "тремя", "сто", "ста", "сот", "стами", "стах",
        "четыре", "четырех", "четырем", "четырьмя", "пять", "пяти", "пятью", "шесть", "шести", "шестью",
        "семь", "семи", "семью", "восемь", "восьми", "восемью", "восьмью", "девять", "девяти", "девятью",
        "сорок", "сорока", "оба", "обе", "обоих", "обеих", "обоим", "обеим", "обоими", "обеими",
        "полтора", "полторы", "полутора", "треть", "трети", "третью", "третей", "третям", "третями", "третях",
        "четверть", "четверти", "четвертью", "четвертей", "четвертям", "четвертями", "четвертях"
    ]
    private static let russianCardinalStems = Dictionary(grouping: [
        "нол", "нул", "десят", "одиннадц", "двенадц", "тринадц", "четырнадц", "пятнадц", "шестнадц", "семнадц",
        "восемнадц", "девятнадц", "двадц", "тридц", "пятьдесят", "пятидесят", "шестьдесят", "шестидесят",
        "семьдесят", "семидесят", "восемьдесят", "восьмидесят", "девяност", "двести", "двухсот", "двумст",
        "двумяст", "триста", "трехсот", "тремст", "тремяст", "четырест", "четырехсот", "четыремст", "четырьмяст",
        "пятьсот", "пятисот", "пятист", "пятьюст", "шестьсот", "шестисот", "шестист", "шестьюст",
        "семьсот", "семисот", "семист", "семьюст", "восемьсот", "восьмисот", "восьмист", "восемьюст",
        "девятьсот", "девятисот", "девятист", "девятьюст", "тысяч", "миллион", "миллиард", "триллион",
        "половин", "двое", "двоих", "двоим", "трое", "троих", "троим",
        "четверо", "четверых", "четверым", "пятеро", "пятерых", "пятерым", "шестеро", "шестерых", "шестерым",
        "семеро", "семерых", "семерым", "восьмеро", "восьмерых", "восьмерым", "девятеро", "девятерых", "девятерым"
    ], by: { $0.prefix(2) })
    private static let russianOrdinalStems = Dictionary(grouping: [
        "перв", "втор", "трет", "четверт", "пят", "шест", "седьм", "восьм", "девят", "сот"
    ], by: { $0.prefix(2) })
    private static let russianOrdinalEndings: Set<Substring> = [
        "ый", "ой", "ий", "ая", "ья", "ое", "ье", "ые", "ьи", "ого", "ьего", "ому", "ьему", "ым", "ьим",
        "ом", "ьем", "ую", "ью", "ых", "ьих", "ыми", "ьими", "ьей", "ою", "ьею"
    ]

    static func isEnglish(_ word: String) -> Bool { english.contains(word) }

    static func isRussianCardinal(_ word: String) -> Bool {
        if russianCardinals.contains(word) { return true }
        guard let stems = russianCardinalStems[word.prefix(2)] else { return false }
        let folded = word.contains("ё") ? word.replacingOccurrences(of: "ё", with: "е") : word
        return russianCardinals.contains(folded) || stems.contains(where: folded.hasPrefix)
    }

    static func isRussian(_ word: String) -> Bool {
        if isRussianCardinal(word) { return true }
        guard let stems = russianOrdinalStems[word.prefix(2)] else { return false }
        let folded = word.contains("ё") ? word.replacingOccurrences(of: "ё", with: "е") : word
        return stems.contains { folded.hasPrefix($0) && russianOrdinalEndings.contains(folded.dropFirst($0.count)) }
    }

    static func isProtected(_ word: String) -> Bool {
        word.contains(where: \.isNumber) || isEnglish(word) || isRussian(word)
    }
}

struct RecognitionAcousticResult: Codable, Equatable {
    let text: String
    let words: [RecognitionTimedWord]

    /// Put an isolated read's word times back on its parent audio interval.
    func offsettingWords(by offset: Double) -> Self {
        guard offset != 0 else { return self }
        return Self(text: text, words: words.map {
            RecognitionTimedWord(text: $0.text, start: $0.start + offset, end: $0.end + offset)
        })
    }
}

struct RecognitionTimedWord: Equatable, Codable {
    let text: String
    let start: Double
    let end: Double
}

enum RecognitionTimedWords {
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)?"#)

    static func tokenRanges(in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    static func key(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "’", with: "'")
    }

    /// Unchanged tokens keep their own intervals. A changed run shares the
    /// source interval between the immediately surrounding unchanged tokens.
    static func alignment(from source: [String], to destination: [String]) -> [(Range<Int>, Range<Int>)] {
        if source == destination { return source.indices.map { ($0..<($0 + 1), $0..<($0 + 1)) } }
        let difference = destination.difference(from: source)
        let removed = Set(difference.removals.map { change in
            switch change { case .remove(let index, _, _), .insert(let index, _, _): return index }
        })
        let inserted = Set(difference.insertions.map { change in
            switch change { case .remove(let index, _, _), .insert(let index, _, _): return index }
        })
        let matches = zip(source.indices.filter { !removed.contains($0) },
                          destination.indices.filter { !inserted.contains($0) })
        var result: [(Range<Int>, Range<Int>)] = []
        var old = 0
        var new = 0
        for (left, right) in matches {
            if old != left || new != right { result.append((old..<left, new..<right)) }
            old = left + 1
            new = right + 1
            result.append((left..<old, right..<new))
        }
        if old != source.count || new != destination.count {
            result.append((old..<source.count, new..<destination.count))
        }
        return result
    }

    static func normalizationRuns(in text: String, source: [Range<String.Index>], destination: [String],
                                  normalize: (String) -> String) -> [(Range<Int>, Range<Int>)] {
        let sourceKeys = source.map { key(String(text[$0])) }
        return alignment(from: sourceKeys, to: destination).flatMap { old, new in
            guard old.count > 1, new.count > 1 else { return [(old, new)] }
            // A diff groups adjacent replacements without a shared word. Use
            // the same normalizer to recover the boundaries within that run.
            var parts: [(Range<Int>, Range<Int>)] = []
            var left = old.lowerBound
            var right = new.lowerBound
            while left < old.upperBound, right < new.upperBound {
                var match: (Int, Int)?
                for count in 1...min(6, old.upperBound - left) {
                    let span = source[left].lowerBound..<source[left + count - 1].upperBound
                    let normalized = normalize(String(text[span]))
                    let keys = tokenRanges(in: normalized).map { key(String(normalized[$0])) }
                    let end = right + keys.count
                    guard !keys.isEmpty, end <= new.upperBound, destination[right..<end].elementsEqual(keys)
                    else { continue }
                    match = (left + count, end)
                    break
                }
                guard let (nextLeft, nextRight) = match else { return [(old, new)] }
                parts.append((left..<nextLeft, right..<nextRight))
                left = nextLeft
                right = nextRight
            }
            return left == old.upperBound && right == new.upperBound ? parts : [(old, new)]
        }
    }

    /// Align only when every reconstructed token word matches the text. A token
    /// may contain several words: those words share its conservative interval.
    static func map(text: String, tokens: [String], timestamps: [Double], duration: Double) -> [RecognitionTimedWord] {
        guard duration.isFinite, duration > 0, !tokens.isEmpty,
              tokens.count == timestamps.count, timestamps.allSatisfy(\.isFinite),
              zip(timestamps, timestamps.dropFirst()).allSatisfy({ $0 <= $1 }) else { return [] }
        var joined = ""
        var spans: [NSRange] = []
        spans.reserveCapacity(tokens.count)
        var location = 0
        for token in tokens {
            let piece = token.replacingOccurrences(of: "▁", with: " ")
            let length = piece.utf16.count
            joined += piece
            spans.append(NSRange(location: location, length: length))
            location += length
        }
        let source = pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        let decoded = pattern.matches(in: joined, range: NSRange(location: 0, length: (joined as NSString).length))
        guard !source.isEmpty, source.count == decoded.count else { return [] }
        let input = text as NSString, reconstructed = joined as NSString
        let bounded = timestamps.map { min(duration, max(0, $0)) }
        var result: [RecognitionTimedWord] = []
        result.reserveCapacity(source.count)
        var spanCursor = 0
        for (actual, tokenWord) in zip(source, decoded) {
            let word = input.substring(with: actual.range)
            let wordRange = tokenWord.range
            guard word.lowercased() == reconstructed.substring(with: wordRange).lowercased() else { return [] }
            while spanCursor < spans.count, NSMaxRange(spans[spanCursor]) <= wordRange.location {
                spanCursor += 1
            }
            // A token can cover several words, so retain the first possible
            // overlap for the next word. Empty tokens still occupy time slots.
            var scan = spanCursor
            var first: Int?
            var last: Int?
            while scan < spans.count, spans[scan].location < NSMaxRange(wordRange) {
                if NSIntersectionRange(spans[scan], wordRange).length > 0 {
                    if first == nil { first = scan }
                    last = scan
                }
                scan += 1
            }
            guard let first, let last else { return [] }
            let end = last + 1 < bounded.count ? bounded[last + 1] : duration
            result.append(RecognitionTimedWord(text: word, start: bounded[first], end: max(bounded[first], end)))
        }
        return result
    }
}

/// A padded decode can mistake the beginning of a neighboring word for a
/// short particle. Only the words independently heard inside the turn survive.
struct RecognitionTrailingFragment {
    let prefix: String
    let paddedWords: [String]

    static func rereadRanges(source: String, speechStart: Double, duration: Double, sampleCount: Int)
        -> (exact: Range<Int>, retainingLeadingAudio: Range<Int>)? {
        guard (0.35..<2).contains(duration), (2...6).contains(RussianRecognition.words(source).count),
              let core = SpeechCoverage.unpaddedShortTurn(start: speechStart, duration: duration, sampleCount: sampleCount)
        else { return nil }
        return (core, 0..<core.upperBound)
    }

    init?(source: String, acoustic: RecognitionAcousticResult, core: Range<Int>, sampleCount: Int) {
        guard let match = Self.sourcePattern.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let prefixRange = Range(match.range(at: 1), in: source), let fragment = Range(match.range(at: 2), in: source),
              let last = acoustic.words.last, core.upperBound <= sampleCount else { return nil }
        let heard = RussianRecognition.words(acoustic.text)
        let prefix = String(source[prefixRange]), end = Double(core.upperBound) / 16000
        guard heard == acoustic.words.map({ $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") }),
              heard.dropLast().elementsEqual(RussianRecognition.words(prefix)), let word = heard.last,
              word.count >= 4, word.first == source[fragment].lowercased().first,
              word.unicodeScalars.allSatisfy({ (0x430...0x44F).contains($0.value) }), !AbbreviationFamilies.isRussianFunctionWord(word),
              last.start.isFinite, last.end.isFinite,
              last.start >= end - 0.16, last.start < end,
              last.end >= end + 0.06, last.end <= Double(sampleCount) / 16000 + 0.001,
              last.end - end >= (last.end - last.start) / 3 else { return nil }
        self.prefix = prefix
        paddedWords = heard
    }

    private static let sourcePattern = try! NSRegularExpression(pattern: #"(?i)^([а-яё]+(?: [а-яё]+){0,4}) ([а-яё]{1,2})$"#)

    func matchesCore(_ text: String?) -> Bool {
        text.map(RussianRecognition.words) == Array(paddedWords.dropLast())
    }

    func confirmedText(padded: String, paddedLanguage: String?, exact: String, exactLanguage: String?) -> String? {
        guard paddedLanguage?.lowercased() == "russian", exactLanguage?.lowercased() == "russian",
              RussianRecognition.words(padded) == paddedWords, matchesCore(exact) else { return nil }
        return prefix
    }
}


/// Local evidence only: never feeds inferred names back into an ASR prompt.
struct MeetingTermRecovery {
    private static let tokens = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)?"#)
    private let names: [String: String]
    private let explicit: Set<String>
    private let aliases: [String: [(words: [String], spelling: String)]]
    private let spokenNames: [String: [String]]
    private let explicitSpellings: [String: String]
    private let localAliases: [String: [(words: [String], spelling: String)]]
    private let localNames: Set<String>
    private let ambiguousReadings: Set<String>
    private let candidateSpellings: [String: Set<String>]
    private let protectedLatinStems: Set<String>
    private let hasCatalogLatinStem: (String) -> Bool

    init(turns: [(id: UUID, primary: String, independent: String)], vocabulary: String,
         curatedAliases: @escaping (String) -> [String] = { _ in [] }) {
        let explicitWords = Self.words(vocabulary)
        explicit = Set(explicitWords.map(Self.key))
        explicitSpellings = Dictionary(explicitWords.map { (Self.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let prepared = turns.map { turn in
            let ranges = Self.tokenRanges(turn.primary)
            let raw = ranges.map { String(turn.primary[$0]) }, keys = raw.map(Self.key)
            let literals = Self.literalFlags(turn.primary, ranges: ranges)
            let same = turn.primary == turn.independent
            let independentRanges = same ? [] : Self.tokenRanges(turn.independent)
            return (turn: turn, ranges: ranges, raw: raw, keys: keys,
                heard: same ? keys : independentRanges.map { Self.key(String(turn.independent[$0])) },
                literals: literals, heardLiterals: same ? literals : Self.literalFlags(turn.independent, ranges: independentRanges),
                same: same)
        }
        protectedLatinStems = Set(explicitWords.map(Self.key))
        hasCatalogLatinStem = { !curatedAliases($0).isEmpty }
        let primaryNames = Set(prepared.flatMap { item in
            item.raw.indices.compactMap { i in !item.literals[i] && Self.isNameWord(item.raw[i]) ? item.raw[i] : nil }
        })
        var indexed: [String: [(words: [String], spelling: String)]] = [:]
        for name in primaryNames.union(explicitWords) {
            for alias in curatedAliases(name) {
                let words = Self.words(alias).map(Self.key)
                if let first = words.first { indexed[first, default: []].append((words, name)) }
            }
        }
        aliases = indexed.mapValues { entries in
            let grouped = Dictionary(grouping: entries, by: { $0.words.joined(separator: " ") })
            return grouped.values.compactMap { same -> (words: [String], spelling: String)? in
                guard Set(same.map { Self.key($0.spelling) }).count == 1 else { return nil }
                return same.sorted { $0.spelling < $1.spelling }.first
            }.sorted { $0.words.count == $1.words.count ? $0.spelling < $1.spelling : $0.words.count > $1.words.count }
        }
        var spokenIndex: [String: [String]] = [:]
        for entry in aliases.values.joined() {
            spokenIndex[Self.key(entry.spelling), default: []].append(entry.words.joined())
        }
        spokenNames = spokenIndex
        var support: [String: Set<UUID>] = [:]
        var spellings: [String: String] = [:]
        for item in prepared {
            let heard: Set<String>
            if item.same { heard = Set(item.keys.indices.filter { !item.heardLiterals[$0] }.map { item.keys[$0] }) }
            else {
                let raw = item.heard.map { RecognitionTimedWord(text: $0, start: 0, end: 0) }
                heard = Set(Self.canonicalReadings(raw, aliases: aliases).filter { reading in
                    reading.raw.allSatisfy { !item.heardLiterals[$0] }
                }.map { Self.key($0.word.text) })
            }
            for i in item.raw.indices where !item.literals[i] {
                let word = item.raw[i]
                guard primaryNames.contains(word) else { continue }
                let folded = item.keys[i]
                guard heard.contains(folded) else { continue }
                support[folded, default: []].insert(item.turn.id)
                spellings[folded] = explicitSpellings[folded] ?? word
            }
        }
        names = spellings.filter { support[$0.key, default: []].count >= 2 }

        // Learn only bounded, actually aligned readings of names already present
        // in primary speech. Two distinct turns must agree on the same reading.
        // These aliases NEVER grant the legacy automatic-accept privilege.
        let explicitMap = explicitSpellings
        var readings: [String: (spelling: String, words: [String], ids: Set<UUID>)] = [:]
        for item in prepared {
            // Single-token exact agreement already belongs to legacy evidence.
            // Only a two-word name needs a new identity alias in unchanged turns.
            if item.same && !item.raw.indices.dropFirst().contains(where: {
                Self.isNameWord(item.raw[$0 - 1]) && Self.isNameWord(item.raw[$0])
            }) { continue }
            let turn = item.turn, ranges = item.ranges, raw = item.raw
            let source = item.keys, heard = item.heard
            let positions = Self.positions(heard), sourcePositions = Self.positions(source)
            let literals = item.literals, heardLiterals = item.heardLiterals
            var i = 0
            while i < raw.count {
                guard Self.isNameWord(raw[i]), !literals[i] else { i += 1; continue }
                var end = i + 1
                if end < raw.count, Self.isNameWord(raw[end]), !literals[end],
                   turn.primary[ranges[i].upperBound..<ranges[end].lowerBound].allSatisfy({ $0 == " " }) {
                    end += 1
                }
                let span = i..<end
                if let match = Self.aligned(span, source: source, other: heard, positions: positions, sourcePositions: sourcePositions),
                   (1...3).contains(match.count),
                   heard[match].allSatisfy({ Self.isSpokenWord($0) }),
                   match.allSatisfy({ !heardLiterals[$0] }) {
                    let spelling = raw[span].map { explicitMap[Self.key($0)] ?? $0 }.joined(separator: " ")
                    let reading = Array(heard[match])
                    let id = Self.key(spelling) + "\n" + reading.joined(separator: " ")
                    if readings[id] == nil { readings[id] = (spelling, reading, []) }
                    readings[id]?.ids.insert(turn.id)
                }
                i = end
            }
        }
        var local = aliases
        var supported: Set<String> = Set(names.keys)
        for entry in readings.values where entry.ids.count >= 2 {
            supported.insert(Self.key(entry.spelling))
            local[entry.words[0], default: []].append((entry.words, entry.spelling))
        }
        // A pronunciation shared by different names is not independent evidence.
        localAliases = local.mapValues { entries in
            Dictionary(grouping: entries, by: { $0.words.joined(separator: " ") }).values.compactMap { same in
                guard Set(same.map { Self.key($0.spelling) }).count == 1 else { return nil }
                return same.first
            }.sorted { $0.words.count > $1.words.count }
        }
        localNames = supported
        var candidateIndex: [String: Set<String>] = [:]
        for (first, entries) in localAliases {
            for entry in entries where supported.contains(Self.key(entry.spelling)) {
                candidateIndex[first, default: []].insert(entry.spelling)
            }
        }
        for name in supported where !name.contains(" ") { candidateIndex[name, default: []].insert(name) }
        candidateSpellings = candidateIndex
        ambiguousReadings = Set(Dictionary(grouping: (indexed.values.flatMap { $0 } + local.values.flatMap { $0 }),
            by: { $0.words.joined(separator: " ") }).filter {
                Set($0.value.map { Self.key($0.spelling) }).count > 1
            }.keys)
    }

    private static func canonicalWords(_ input: [RecognitionTimedWord],
        aliases: [String: [(words: [String], spelling: String)]]) -> [RecognitionTimedWord] {
        canonicalReadings(input, aliases: aliases).map(\.word)
    }

    private static func canonicalReadings(_ input: [RecognitionTimedWord],
        aliases: [String: [(words: [String], spelling: String)]]) -> [(word: RecognitionTimedWord, raw: Range<Int>)] {
        let keys = input.map { key($0.text) }
        var result: [(word: RecognitionTimedWord, raw: Range<Int>)] = [], index = 0
        while index < input.count {
            if let alias = aliases[keys[index]]?.first(where: { entry in
                index + entry.words.count <= keys.count
                    && keys[index..<(index + entry.words.count)].elementsEqual(entry.words)
            }) {
                result.append((.init(text: alias.spelling, start: input[index].start,
                    end: input[index + alias.words.count - 1].end), index..<(index + alias.words.count)))
                index += alias.words.count
            } else { result.append((input[index], index..<(index + 1))); index += 1 }
        }
        return result
    }

    struct Proposal {
        let source: String
        let range: Range<String.Index>
        let replacement: String
        let audio: Range<Double>
        let repeatedName: Bool
        var requiresRussianConfirmation = false

        func confirmed(by isolated: String, language: String? = nil) -> Bool {
            (!requiresRussianConfirmation || language?.lowercased() == "russian")
                && SelfKey.words(isolated) == SelfKey.words(replacement)
        }

        var text: String { source.replacingCharacters(in: range, with: replacement) }
    }
    // Keep normalization identical for evidence, target timing and isolated reads.
    private enum SelfKey {
        static func key(_ text: String) -> String { MeetingTermRecovery.key(text) }
        static func words(_ text: String) -> [String] { MeetingTermRecovery.words(text).map(key) }
    }

    func proposals(text: String, acoustic: RecognitionAcousticResult, duration: Double) -> [Proposal] {
        guard mayPropose(text: text, acoustic: acoustic), duration.isFinite, duration > 0,
              acoustic.words.map({ Self.key($0.text) }) == Self.words(acoustic.text).map(Self.key) else { return [] }
        let mixed = Self.hasMixedToken(text)
        if mixed {
            let legacy = legacyProposals(text: text, acoustic: acoustic, duration: duration)
            if !legacy.isEmpty { return legacy }
        }
        let local = localProposals(text: text, acoustic: acoustic, duration: duration)
        if !local.isEmpty { return local }
        guard mixed else { return [] }
        let anchored = mixedProposals(text: text, acoustic: acoustic, duration: duration)
        if !anchored.isEmpty { return anchored }
        let isolated = singleWordTransliterationProposal(text: text, acoustic: acoustic, duration: duration)
        if !isolated.isEmpty { return isolated }
        return foreignSwitchProposal(text: text, acoustic: acoustic, duration: duration).map { [$0] } ?? []
    }

    private func legacyProposals(text: String, acoustic: RecognitionAcousticResult, duration: Double) -> [Proposal] {
        guard duration.isFinite, duration > 0 else { return [] }
        let matches = Self.tokens.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let ranges = matches.compactMap { Range($0.range, in: text) }
        let source = ranges.map { Self.key(String(text[$0])) }
        let readings = Self.canonicalReadings(acoustic.words, aliases: aliases)
        let timed = readings.map(\.word)
        let heard = timed.map { Self.key($0.text) }
        guard source.count >= 3, source.count == heard.count,
              acoustic.words.map({ Self.key($0.text) }) == Self.words(acoustic.text).map(Self.key) else { return [] }
        let differences = source.indices.filter { source[$0] != heard[$0] }
        guard differences.count == 1, let i = differences.first else { return [] }
        var result: [Proposal] = []
        do {
            let raw = String(text[ranges[i]])
            guard Self.isMixed(raw), !explicit.contains(source[i]), !Self.protectsMeaning(source[i]),
                  !Self.isLiteral(text, range: ranges[i]), !Self.isEnding(raw) else { return [] }
            let candidate = timed[i].text
            guard !Self.isMixed(candidate), candidate.allSatisfy(\.isLetter),
                  !Self.protectsMeaning(heard[i]), !Self.containsProtectedReading(acoustic.words[readings[i].raw]),
                  !candidate.isEmpty, Self.hasFragment(raw, in: candidate) else { return [] }
            let word = timed[i]
            // Require actual bounded word timing and adjacent independent anchors.
            guard Self.validTarget(acoustic.words, range: readings[i].raw, duration: duration),
                  word.start.isFinite, word.end.isFinite, word.start >= 0,
                  word.end > word.start, word.end <= duration,
                  word.end - word.start <= 2.5,
                  (i == 0 || timed[i - 1].end <= word.start + 0.05),
                  (i + 1 == heard.count || timed[i + 1].start >= word.end - 0.05) else { return [] }
            let replacement = explicitSpellings[heard[i]] ?? names[heard[i]] ?? candidate
            // Explicit spellings protect matching words; inferred spellings never override them.
            let repeated = names[heard[i]] != nil && !explicit.contains(heard[i])
                && Self.confirmsNameFragments(raw, spelling: replacement, aliases: spokenNames)
            result.append(Proposal(source: text, range: ranges[i], replacement: replacement,
                audio: max(0, word.start - 0.08)..<min(duration, word.end + 0.08), repeatedName: repeated))
        }
        return result
    }

    private static func tokenRanges(_ text: String) -> [Range<String.Index>] {
        tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }
    private static func positions(_ keys: [String]) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for (i, key) in keys.enumerated() { result[key, default: []].append(i) }
        return result
    }

    private static func nameCount(_ name: String, in tokens: [String], positions: [String: [Int]]) -> Int {
        let parts = key(name).split(separator: " ").map(String.init)
        guard let first = parts.first, (1...2).contains(parts.count) else { return 0 }
        let starts = positions[first, default: []]
        if parts.count == 1 { return starts.count }
        return starts.reduce(into: 0) { count, i in
            if i + 1 < tokens.count && tokens[i + 1] == parts[1] { count += 1 }
        }
    }

    private struct WordPair: Hashable {
        let first: String
        let second: String
    }

    private static func adjacentPositions(_ keys: [String]) -> [WordPair: [Int]] {
        var result: [WordPair: [Int]] = [:]
        for i in keys.indices.dropLast() {
            result[WordPair(first: keys[i], second: keys[i + 1]), default: []].append(i)
        }
        return result
    }

    private static func alignedRepeatedName(at index: Int, heard: [String], source: [String],
                                            heardPairs: [WordPair: [Int]], sourcePairs: [WordPair: [Int]]) -> Range<Int>? {
        func anchor(_ start: Int) -> Int? {
            let pair = WordPair(first: heard[start], second: heard[start + 1])
            guard heardPairs[pair]?.count == 1, let hits = sourcePairs[pair], hits.count == 1 else { return nil }
            return hits[0]
        }
        let start: Int
        if index == 0 { start = 0 }
        else if index == 1, neutralEdges.contains(heard[0]), source.first == heard.first { start = 1 }
        else if index >= 2, let left = anchor(index - 2) { start = left + 2 }
        else { return nil }
        let end: Int
        if index == heard.count - 1 { end = source.count }
        else if index + 2 < heard.count, let right = anchor(index + 1) { end = right }
        else { return nil }
        return start < end ? start..<end : nil
    }
    // A broad cheap gate is intentional: a purely Cyrillic damaged span cannot
    // be identified as a name until independent evidence has been indexed.
    static func hasCandidate(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x400...0x52f).contains($0.value) }
    }

    static func hasNameAnchor(_ text: String) -> Bool {
        tokenRanges(text).contains { isNameWord(String(text[$0])) }
    }

    private static func literalFlags(_ text: String, ranges: [Range<String.Index>]) -> [Bool] {
        var flags = Array(repeating: false, count: ranges.count)
        var cursor = text.startIndex, quoted = false
        for (i, range) in ranges.enumerated() {
            while cursor < range.upperBound {
                if text[cursor] == "`" { quoted.toggle() }
                if cursor >= range.lowerBound && quoted { flags[i] = true }
                cursor = text.index(after: cursor)
            }
        }
        // Scan whitespace chunks once, rather than rescanning the entire prefix
        // for every rejected candidate in a long turn.
        var token = 0
        for chunk in text.split(whereSeparator: \.isWhitespace) {
            let raw = String(chunk), trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: ",.!?…()«»"))
            let literal = trimmed.contains(".") || raw.contains { ":/\\@_`=<>[]{}".contains($0) }
            while token < ranges.count && ranges[token].lowerBound < chunk.endIndex {
                if literal { flags[token] = true }
                token += 1
            }
        }
        return flags
    }

    private static func validTarget(_ words: [RecognitionTimedWord], range: Range<Int>, duration: Double) -> Bool {
        guard !range.isEmpty else { return false }
        for i in range {
            let word = words[i]
            guard word.start.isFinite, word.end.isFinite, word.start >= 0,
                  word.end > word.start, word.end <= duration,
                  (i == range.lowerBound || words[i - 1].end <= word.start + 0.05) else { return false }
        }
        let first = words[range.lowerBound], last = words[range.upperBound - 1]
        if range.lowerBound > 0 {
            let end = words[range.lowerBound - 1].end
            guard end.isFinite, end <= first.start + 0.05 else { return false }
        }
        if range.upperBound < words.count {
            let start = words[range.upperBound].start
            guard start.isFinite, start >= last.end - 0.05 else { return false }
        }
        return true
    }

    private static let protectedWords: Set<String> = ["не", "нет", "ни", "нельзя", "без", "да", "ага", "угу", "ок", "но", "или"]
    private static let neutralEdges: Set<String> = ["э", "эм", "uh", "um"]
    private static func protectsNegation(_ word: String) -> Bool {
        word == "no" || RecognitionNegation.isRussian(word) || RecognitionNegation.isEnglish(word)
    }

    private static func protectsMeaning(_ word: String) -> Bool {
        word.split(whereSeparator: \.isWhitespace).contains { part in
            let key = String(part)
            return protectedWords.contains(key) || protectsNegation(key) || RecognitionNumeral.isProtected(key)
        }
    }

    private static func containsProtectedReading(_ words: ArraySlice<RecognitionTimedWord>) -> Bool {
        words.contains { Self.protectsMeaning(Self.key($0.text)) }
    }
    private static func isNameWord(_ word: String) -> Bool {
        word.count >= 3 && word.first?.isUppercase == true
            && word.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
    }
    private static func isSpokenWord(_ word: String) -> Bool {
        word.count >= 2 && word.allSatisfy(\.isLetter) && !protectsMeaning(word)
    }
    /// A unique adjacent anchor on each side; at an utterance edge require two
    /// consecutive anchors on the other side. Only neutral hesitation may differ
    /// before a leading name. No edit distance, dictionary guessing or cross-clause join.
    private static func aligned(_ span: Range<Int>, source: [String], other: [String],
                                positions: [String: [Int]], sourcePositions: [String: [Int]]) -> Range<Int>? {
        guard !other.isEmpty else { return nil }
        func unique(_ key: String) -> Int? {
            guard sourcePositions[key]?.count == 1,
                  let hits = positions[key], hits.count == 1 else { return nil }
            return hits[0]
        }
        let leading = span.lowerBound <= 1 && source[..<span.lowerBound].allSatisfy(neutralEdges.contains)
        if leading, span.upperBound + 1 < source.count,
           let right = unique(source[span.upperBound]), right + 1 < other.count,
           other[right + 1] == source[span.upperBound + 1] {
            let start = other.first.map(neutralEdges.contains) == true ? 1 : 0
            return start < right ? start..<right : nil
        }
        if span.lowerBound > 0, span.upperBound < source.count,
           let left = unique(source[span.lowerBound - 1]), let right = unique(source[span.upperBound]), left + 1 < right {
            return (left + 1)..<right
        }
        if span.upperBound == source.count, span.lowerBound >= 2,
           let left = unique(source[span.lowerBound - 1]), left > 0,
           other[left - 1] == source[span.lowerBound - 2], left + 1 < other.count {
            return (left + 1)..<other.count
        }
        return nil
    }

    private func localProposals(text: String, acoustic: RecognitionAcousticResult, duration: Double) -> [Proposal] {
        guard !localNames.isEmpty else { return [] }
        let ranges = Self.tokenRanges(text), source = ranges.map { Self.key(String(text[$0])) }
        let readings = Self.canonicalReadings(acoustic.words, aliases: localAliases)
        let timed = readings.map(\.word)
        let heard = timed.map { Self.key($0.text) }, positions = Self.positions(source)
        let heardPositions = Self.positions(heard), literals = Self.literalFlags(text, ranges: ranges)
        let repeated = Set(heardPositions.compactMap { name, hits -> String? in
            guard hits.count > 1, localNames.contains(name) else { return nil }
            let written = Self.nameCount(name, in: source, positions: positions)
            return written > 0 && written < hits.count ? name : nil
        })
        let sourcePairs = repeated.isEmpty ? [:] : Self.adjacentPositions(source)
        let heardPairs = repeated.isEmpty ? [:] : Self.adjacentPositions(heard)
        var result: [Proposal] = []
        for i in timed.indices where localNames.contains(heard[i]) {
            // Locate this independently heard name in primary via its unedited
            // local anchors, reversing the same bounded alignment operation.
            let aligned = Self.aligned(i..<(i + 1), source: heard, other: source, positions: positions, sourcePositions: heardPositions)
            let repeatedSpan = aligned == nil && repeated.contains(heard[i])
                ? Self.alignedRepeatedName(at: i, heard: heard, source: source, heardPairs: heardPairs, sourcePairs: sourcePairs)
                : nil
            guard let span = aligned ?? repeatedSpan,
                  (1...3).contains(span.count),
                  source[span] != [heard[i]][...],
                  span.allSatisfy({ !explicit.contains(source[$0]) && !Self.protectsMeaning(source[$0])
                    && !literals[$0] && !Self.isEnding(String(text[ranges[$0]])) }),
                  span.allSatisfy({ String(text[ranges[$0]]).unicodeScalars.contains { (0x400...0x52f).contains($0.value) }
                      && String(text[ranges[$0]]).allSatisfy(\.isLetter) }),
                  span.dropFirst().allSatisfy({ text[ranges[$0 - 1].upperBound..<ranges[$0].lowerBound].allSatisfy(\.isWhitespace) })
            else { continue }
            let word = timed[i]
            guard !Self.protectsMeaning(heard[i]), !Self.containsProtectedReading(acoustic.words[readings[i].raw]),
                  Self.validTarget(acoustic.words, range: readings[i].raw, duration: duration),
                  word.end - word.start <= 2.5,
                  (i == 0 || timed[i - 1].end <= word.start + 0.05),
                  (i + 1 == timed.count || timed[i + 1].start >= word.end - 0.05) else { continue }
            result.append(Proposal(source: text, range: ranges[span.lowerBound].lowerBound..<ranges[span.upperBound - 1].upperBound,
                replacement: word.text, audio: max(0, word.start - 0.08)..<min(duration, word.end + 0.08), repeatedName: false))
            if result.count > 1 { return [] }
        }
        return result
    }

    /// General mixed-script correction still needs an independently timed word
    /// at a uniquely anchored location AND an exact, unprompted verifier read.
    /// A shared letter or a dictionary spelling alone can never accept it.
    private func mixedProposals(text: String, acoustic: RecognitionAcousticResult, duration: Double) -> [Proposal] {
        guard Self.hasMixedToken(text) else { return [] }
        let ranges = Self.tokenRanges(text), source = ranges.map { Self.key(String(text[$0])) }
        let readings = Self.canonicalReadings(acoustic.words, aliases: localAliases)
        let timed = readings.map(\.word)
        let heard = timed.map { Self.key($0.text) }, positions = Self.positions(heard)
        let sourcePositions = Self.positions(source), literals = Self.literalFlags(text, ranges: ranges)
        var result: [Proposal] = []
        for i in source.indices where Self.isMixed(source[i]) {
            guard !literals[i], !explicit.contains(source[i]), !Self.protectsMeaning(source[i]), !Self.isEnding(String(text[ranges[i]])),
                  String(text[ranges[i]]).allSatisfy(\.isLetter),
                  let match = Self.aligned(i..<(i + 1), source: source, other: heard,
                      positions: positions, sourcePositions: sourcePositions), match.count == 1,
                  let j = match.first, Self.isSpokenWord(heard[j]), !Self.isMixed(heard[j]),
                  !ambiguousReadings.contains(heard[j]),
                  heard[j].unicodeScalars.contains(where: { (0x400...0x52f).contains($0.value) }),
                  !explicit.contains(heard[j]), !Self.containsProtectedReading(acoustic.words[readings[j].raw]),
                  Self.validTarget(acoustic.words, range: readings[j].raw, duration: duration),
                  timed[j].end - timed[j].start <= 2.5 else { continue }
            result.append(Proposal(source: text, range: ranges[i], replacement: timed[j].text,
                audio: max(0, timed[j].start - 0.08)..<min(duration, timed[j].end + 0.08), repeatedName: false))
            if result.count > 1 { return [] }
        }
        return result
    }

    /// Only one independently localized word can bind one damaged token without
    /// neighboring anchors. The complete spelling must agree: a long unchanged
    /// Cyrillic tail and an exact standard transliteration of the entire prefix.
    /// This grants eligibility only; an isolated unprompted verifier is mandatory.
    private func singleWordTransliterationProposal(text: String, acoustic: RecognitionAcousticResult,
                                                  duration: Double) -> [Proposal] {
        guard acoustic.words.count == 1, duration <= 4 else { return [] }
        let ranges = Self.tokenRanges(text), source = ranges.map { Self.key(String(text[$0])) }
        let mixed = ranges.indices.filter { Self.isMixed(source[$0]) }
        guard ranges.count <= 8, mixed.count == 1, let i = mixed.first,
              !source.contains(where: Self.protectsNegation),
              !explicit.contains(source[i]), !Self.protectsMeaning(source[i]), !Self.literalFlags(text, ranges: ranges)[i],
              !Self.isEnding(String(text[ranges[i]])),
              Self.validTarget(acoustic.words, range: 0..<1, duration: duration) else { return [] }
        let raw = String(text[ranges[i]])
        let prefix = String(raw.prefix(while: { $0.isASCII && $0.isLetter }))
        let suffix = String(raw.dropFirst(prefix.count))
        // Acronyms, camel-case IT spellings and short grammatical endings are
        // deliberately excluded. Never reinterpret a known explicit/catalog stem.
        guard prefix.count >= 3, suffix.count >= 5,
              prefix.unicodeScalars.allSatisfy({ (97...122).contains($0.value) }),
              !protectedLatinStems.contains(prefix), !hasCatalogLatinStem(prefix),
              suffix.unicodeScalars.allSatisfy({ (0x430...0x44f).contains($0.value) || $0.value == 0x451 }) else { return [] }
        let word = acoustic.words[0], candidate = Self.key(word.text)
        guard word.end - word.start <= 2.5, !explicit.contains(candidate), !Self.protectsMeaning(candidate),
              candidate.unicodeScalars.allSatisfy({ (0x430...0x44f).contains($0.value) || $0.value == 0x451 }),
              candidate.hasSuffix(suffix), candidate.count > suffix.count else { return [] }
        let head = String(candidate.dropLast(suffix.count))
        // No edit distance, diacritic folding, partial match or pronunciation guess.
        guard head.applyingTransform(.toLatin, reverse: false)?.lowercased() == prefix else { return [] }
        return [Proposal(source: text, range: ranges[i], replacement: word.text,
            audio: max(0, word.start - 0.08)..<min(duration, word.end + 0.08), repeatedName: false)]
    }

    private static let correspondingNo: Set<String> = ["нет", "не", "но", "ну"]

    private static func russianWord(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x430...0x44f).contains($0.value) || $0.value == 0x451 }
    }

    private static func latinWord(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (97...122).contains($0) }
    }

    private static func uniquePair(_ first: String, _ second: String, in words: [String]) -> Int? {
        var hit: Int?
        for i in words.indices.dropLast() where words[i] == first && words[i + 1] == second {
            guard hit == nil else { return nil }
            hit = i
        }
        return hit
    }

    /// A punctuation-heavy Latin run adjoining one broken mixed token may be a
    /// false language switch. Cut out only the span heard by the independent
    /// Russian recognizer, with stable contiguous words beyond the cut.
    private func foreignSwitchProposal(text: String, acoustic: RecognitionAcousticResult, duration: Double) -> Proposal? {
        let ranges = Self.tokenRanges(text)
        let raw = ranges.map { String(text[$0]) }
        let source = raw.map(Self.key)
        let mixed = source.indices.filter { Self.isMixed(source[$0]) }
        guard mixed.count == 1, let split = mixed.first, split + 2 < source.count,
              raw[split].allSatisfy(\.isLetter), !Self.isEnding(raw[split]) else { return nil }
        var lower = split
        while lower > 0 && Self.latinWord(source[lower - 1]) { lower -= 1 }
        guard (3...7).contains(split - lower) else { return nil }
        let span = lower..<(split + 1)
        let literals = Self.literalFlags(text, ranges: ranges)
        guard span.allSatisfy({ !literals[$0] && !explicit.contains(source[$0]) && !localNames.contains(source[$0])
            && !RecognitionNegation.isEnglish(source[$0]) && !hasCatalogLatinStem(source[$0]) }),
              span.dropFirst().allSatisfy({ raw[$0] == source[$0] }),
              raw[lower] == source[lower] || raw[lower].dropFirst() == source[lower].dropFirst() else { return nil }
        let latinParts = source[split].split(whereSeparator: { !$0.isASCII || !$0.isLetter })
        guard !latinParts.contains(where: {
            let part = String($0)
            return self.protectedLatinStems.contains(part) || self.localNames.contains(part) || self.hasCatalogLatinStem(part)
        }) else { return nil }

        var commas = 0
        for i in span.dropFirst() {
            let gap = text[ranges[i - 1].upperBound..<ranges[i].lowerBound].trimmingCharacters(in: .whitespaces)
            if gap == "," { commas += 1 }
            else if !gap.isEmpty { return nil }
        }
        let after = text[ranges[split].upperBound..<ranges[span.upperBound].lowerBound]
        guard commas >= 2, ["", ","].contains(after.trimmingCharacters(in: .whitespaces)) else { return nil }

        let heard = acoustic.words.map { Self.key($0.text) }
        func anchor(at i: Int) -> Int? {
            let first = source[i], second = source[i + 1]
            guard Self.russianWord(first), Self.russianWord(second),
                  max(first.count, second.count) >= 4, Self.uniquePair(first, second, in: source) == i else { return nil }
            return Self.uniquePair(first, second, in: heard)
        }
        guard let end = anchor(at: span.upperBound) else { return nil }
        let start: Int
        if lower == 0 {
            guard text[..<ranges[lower].lowerBound].allSatisfy(\.isWhitespace),
                  acoustic.words.first?.start ?? .infinity <= 0.6 else { return nil }
            start = 0
        } else {
            guard lower >= 2, let before = anchor(at: lower - 2),
                  text[ranges[lower - 1].upperBound..<ranges[lower].lowerBound].allSatisfy({ $0.isWhitespace || ",.!?…".contains($0) })
            else { return nil }
            start = before + 2
        }
        guard end > start else { return nil }
        let target = start..<end
        guard (2...8).contains(target.count), abs(target.count - span.count) <= 2,
              heard[target].allSatisfy({ Self.russianWord($0) && !explicit.contains($0) }),
              !heard[target].contains(where: RecognitionNumeral.isProtected),
              heard[target].filter({
                  $0.count >= 4 && TranscriptTerms.isCommonRussianWord($0.replacingOccurrences(of: "ё", with: "е"))
              }).count >= 2,
              Self.validTarget(acoustic.words, range: target, duration: duration) else { return nil }

        let no = span.filter { source[$0] == "no" }.map { start + $0 - lower }
        let negative = target.filter { RecognitionNegation.isRussian(heard[$0]) }
        guard no.count <= 1, negative.allSatisfy(no.contains),
              no.allSatisfy({ target.contains($0) && Self.correspondingNo.contains(heard[$0]) }) else { return nil }

        let first = acoustic.words[start], last = acoustic.words[end - 1]
        let beforeAudio = start > 0 ? acoustic.words[start - 1].end : 0
        let afterAudio = acoustic.words[end].start
        guard first.start >= beforeAudio, last.end <= afterAudio,
              last.end - first.start >= 0.45, last.end - first.start <= 3.6,
              target.dropFirst().allSatisfy({ acoustic.words[$0].start - acoustic.words[$0 - 1].end <= 0.25 }) else { return nil }
        let numerals = span.filter { RecognitionNumeral.isProtected(source[$0]) }
        guard numerals.count <= 1, numerals.allSatisfy({ index in
            let aligned = start + index - lower
            return target.contains(aligned) && RecognitionNumeral.isEnglish(source[index])
                && TranscriptTerms.isCommonRussianWord(heard[aligned])
                && SpokenVocabulary.matchesExactEnglishPronunciation(source[index], cyrillic: heard[aligned])
        }) else { return nil }
        let evidenceRanges = Self.tokenRanges(acoustic.text)
        guard evidenceRanges.count == heard.count, evidenceRanges[target].map({ Self.key(String(acoustic.text[$0])) })
            .elementsEqual(heard[target]) else { return nil }
        let reading = acoustic.text[evidenceRanges[start].lowerBound..<evidenceRanges[end - 1].upperBound]
        guard reading.allSatisfy({ $0.isLetter || $0.isWhitespace || $0 == "," }) else { return nil }
        let startsSentence = lower == 0 || text[ranges[lower - 1].upperBound..<ranges[lower].lowerBound]
            .contains(where: { ".!?…".contains($0) })
        let replacement = startsSentence ? reading.prefix(1).uppercased() + reading.dropFirst() : String(reading)
        // For a possible number homophone, let the independent verifier hear
        // all the disputed audio before the first acoustic token.
        let audioStart = numerals.isEmpty ? max(beforeAudio, first.start - 0.05) : beforeAudio
        return Proposal(source: text, range: ranges[lower].lowerBound..<ranges[split].upperBound,
            replacement: replacement, audio: audioStart..<min(afterAudio, last.end + 0.05),
            repeatedName: false, requiresRussianConfirmation: true)
    }

    /// Production gate: no regex/timing alignment for ordinary Russian turns.
    /// Existing word readings index the only names that can be investigated.
    func mayPropose(text: String, acoustic: RecognitionAcousticResult) -> Bool {
        if Self.hasMixedToken(text) { return true }
        var seen: Set<String> = [], source: [String] = [], positions: [String: [Int]] = [:]
        var independentCounts: [String: Int]?
        var prepared = false
        for word in acoustic.words {
            let first = word.text.lowercased()
            guard seen.insert(first).inserted, let spellings = candidateSpellings[first], spellings.count <= 8 else { continue }
            if !prepared {
                source = text.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() }
                positions = Self.positions(source)
                prepared = true
            }
            for spelling in spellings {
                let written = Self.nameCount(spelling, in: source, positions: positions)
                if written == 0 { return true }
                if independentCounts == nil {
                    independentCounts = Self.canonicalWords(acoustic.words, aliases: localAliases).reduce(into: [:]) {
                        $0[Self.key($1.text), default: 0] += 1
                    }
                }
                if independentCounts?[Self.key(spelling), default: 0] ?? 0 > written { return true }
            }
        }
        return false
    }

    static func hasMixedToken(_ text: String) -> Bool {
        var latin = false, cyrillic = false
        for character in text {
            if !character.isLetter { latin = false; cyrillic = false; continue }
            for scalar in character.unicodeScalars {
                latin = latin || (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
                cyrillic = cyrillic || (0x400...0x52f).contains(scalar.value)
            }
            if latin && cyrillic { return true }
        }
        return false
    }

    private static func words(_ text: String) -> [String] {
        tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }
    private static func key(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "’", with: "'") }
    private static func isMixed(_ text: String) -> Bool {
        text.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
            && text.unicodeScalars.contains { (0x400...0x52f).contains($0.value) }
    }
    private static func isLiteral(_ text: String, range: Range<String.Index>) -> Bool {
        let left = text[..<range.lowerBound].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        let right = text[range.upperBound...].firstIndex(where: \.isWhitespace) ?? text.endIndex
        let chunk = text[left..<right].trimmingCharacters(in: CharacterSet(charactersIn: ",.!?…()«»"))
        return chunk.contains(".") || text[left..<right].contains { ":/\\@_`=<>[]{}".contains($0) }
            || text[..<range.lowerBound].filter { $0 == "`" }.count % 2 == 1
    }
    private static func isEnding(_ text: String) -> Bool {
        if text.contains("'") || text.contains("’") { return true }
        let suffix = String(text.lowercased().reversed().prefix(while: { !$0.isASCII }).reversed())
        return ["ов", "ом", "е", "а", "у", "ы", "ки", "кой", "ам", "ами", "ах", "ный", "ная", "ные"].contains(suffix)
    }
    private static func confirmsNameFragments(_ damaged: String, spelling: String,
        aliases: [String: [String]]) -> Bool {
        let lower = key(damaged)
        let prefix = String(lower.prefix(while: { !$0.isASCII }))
        let suffix = String(lower.reversed().prefix(while: { !$0.isASCII }).reversed())
        let spellingKey = key(spelling)
        // A shared Latin tail alone is insufficient to identify a repeated name.
        // Require the Cyrillic part to agree with a curated pronunciation too.
        return aliases[spellingKey, default: []].contains { spoken in
            return (prefix.count >= 2 && spoken.hasPrefix(prefix))
                || (suffix.count >= 2 && spoken.hasSuffix(suffix))
        }
    }

    private static func hasFragment(_ damaged: String, in candidate: String) -> Bool {
        let lower = key(damaged), target = key(candidate)
        let latin = lower.split(whereSeparator: { !$0.isASCII || !$0.isLetter })
        if latin.contains(where: { $0.count >= 2 && target.contains($0) }) { return true }
        let suffix = String(lower.reversed().prefix(while: { !$0.isASCII }).reversed())
        return suffix.count >= 3 && target.hasSuffix(suffix)
    }
}
