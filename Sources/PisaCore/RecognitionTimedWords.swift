import Foundation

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
        for token in tokens {
            let piece = token.replacingOccurrences(of: "▁", with: " ")
            let location = (joined as NSString).length
            joined += piece
            spans.append(NSRange(location: location, length: (piece as NSString).length))
        }
        let source = pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        let decoded = pattern.matches(in: joined, range: NSRange(location: 0, length: (joined as NSString).length))
        guard !source.isEmpty, source.count == decoded.count else { return [] }
        let input = text as NSString, reconstructed = joined as NSString
        let bounded = timestamps.map { min(duration, max(0, $0)) }
        var result: [RecognitionTimedWord] = []
        for (actual, tokenWord) in zip(source, decoded) {
            let word = input.substring(with: actual.range)
            guard word.lowercased() == reconstructed.substring(with: tokenWord.range).lowercased() else { return [] }
            let indexes = spans.indices.filter { NSIntersectionRange(spans[$0], tokenWord.range).length > 0 }
            guard let first = indexes.first, let last = indexes.last else { return [] }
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

    init(turns: [(id: UUID, primary: String, independent: String)], vocabulary: String,
         curatedAliases: (String) -> [String] = { _ in [] }) {
        let explicitWords = Self.words(vocabulary)
        explicit = Set(explicitWords.map(Self.key))
        explicitSpellings = Dictionary(explicitWords.map { (Self.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let primaryNames = Set(turns.flatMap { Self.words($0.primary) }.filter { word in
            word.count >= 3 && word.first?.isUppercase == true
                && word.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (97...122).contains($0.value) }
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
        for turn in turns {
            let raw = Self.words(turn.independent).map { RecognitionTimedWord(text: $0, start: 0, end: 0) }
            let heard = Set(Self.canonicalWords(raw, aliases: aliases).map { Self.key($0.text) })
            for word in Self.words(turn.primary) where primaryNames.contains(word) {
                let folded = Self.key(word)
                guard heard.contains(folded) else { continue }
                support[folded, default: []].insert(turn.id)
                spellings[folded] = explicitSpellings[folded] ?? word
            }
        }
        names = spellings.filter { support[$0.key, default: []].count >= 2 }
    }

    private static func canonicalWords(_ input: [RecognitionTimedWord],
        aliases: [String: [(words: [String], spelling: String)]]) -> [RecognitionTimedWord] {
        let keys = input.map { key($0.text) }
        var result: [RecognitionTimedWord] = [], index = 0
        while index < input.count {
            if let alias = aliases[keys[index]]?.first(where: { entry in
                index + entry.words.count <= keys.count
                    && keys[index..<(index + entry.words.count)].elementsEqual(entry.words)
            }) {
                result.append(.init(text: alias.spelling, start: input[index].start,
                    end: input[index + alias.words.count - 1].end))
                index += alias.words.count
            } else { result.append(input[index]); index += 1 }
        }
        return result
    }

    struct Proposal {
        let source: String
        let range: Range<String.Index>
        let replacement: String
        let audio: Range<Double>
        let repeatedName: Bool

        func confirmed(by isolated: String) -> Bool {
            SelfKey.words(isolated) == [SelfKey.key(replacement)]
        }

        var text: String { source.replacingCharacters(in: range, with: replacement) }
    }
    // Keep normalization identical for evidence, target timing and isolated reads.
    private enum SelfKey {
        static func key(_ text: String) -> String { MeetingTermRecovery.key(text) }
        static func words(_ text: String) -> [String] { MeetingTermRecovery.words(text).map(key) }
    }

    func proposals(text: String, acoustic: RecognitionAcousticResult, duration: Double) -> [Proposal] {
        guard duration.isFinite, duration > 0 else { return [] }
        let matches = Self.tokens.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let ranges = matches.compactMap { Range($0.range, in: text) }
        let source = ranges.map { Self.key(String(text[$0])) }
        let timed = Self.canonicalWords(acoustic.words, aliases: aliases)
        let heard = timed.map { Self.key($0.text) }
        guard source.count >= 3, source.count == heard.count,
              acoustic.words.map({ Self.key($0.text) }) == Self.words(acoustic.text).map(Self.key) else { return [] }
        let differences = source.indices.filter { source[$0] != heard[$0] }
        guard differences.count == 1, let i = differences.first else { return [] }
        var result: [Proposal] = []
        do {
            let raw = String(text[ranges[i]])
            guard Self.isMixed(raw), !explicit.contains(source[i]),
                  !Self.isLiteral(text, range: ranges[i]), !Self.isEnding(raw) else { return [] }
            let candidate = timed[i].text
            guard !Self.isMixed(candidate), candidate.allSatisfy(\.isLetter),
                  !candidate.isEmpty, Self.hasFragment(raw, in: candidate) else { return [] }
            let word = timed[i]
            // Require actual bounded word timing and adjacent independent anchors.
            guard word.start.isFinite, word.end.isFinite, word.start >= 0,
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

    static func hasMixedToken(_ text: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter }).contains { isMixed(String($0)) }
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
