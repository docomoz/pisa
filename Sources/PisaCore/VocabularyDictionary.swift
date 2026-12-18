import Foundation

/// Range-based changes keep the user's original separators and surrounding text intact.
public enum VocabularyDictionary {
    private static let separators = CharacterSet(charactersIn: ",;\r\n")
    private static let entryExpression = try! NSRegularExpression(pattern: "[^,;\\r\\n]+")

    public struct Entry: Identifiable, Equatable, Sendable {
        public let text: String
        public var id: Int { range.location }
        fileprivate let source: String
        fileprivate let range: NSRange
    }

    public struct Batch: Sendable {
        public let additions: [String]
        public let duplicates: [String]
        public let invalid: [String]
        public let emptyCount: Int
        public let vocabulary: String
    }

    public struct ListDraftAnalysis: Sendable, Equatable {
        public let resolvedTerms: [String]
        public let invalidTerms: [String]
        public let added: Int
        public let removed: Int
        public let duplicates: Int
        public let hasChanges: Bool

        public init(
            resolvedTerms: [String],
            invalidTerms: [String],
            added: Int,
            removed: Int,
            duplicates: Int,
            hasChanges: Bool
        ) {
            self.resolvedTerms = resolvedTerms
            self.invalidTerms = invalidTerms
            self.added = added
            self.removed = removed
            self.duplicates = duplicates
            self.hasChanges = hasChanges
        }
    }

    public struct Removal: Sendable {
        public let vocabulary: String
        private let range: NSRange
        private let removed: String

        fileprivate init(vocabulary: String, range: NSRange, removed: String) {
            self.vocabulary = vocabulary
            self.range = range
            self.removed = removed
        }

        public func restoring(in current: String) throws -> String {
            // The shared add operation replaces a whitespace-only dictionary with
            // the first term. Restore its original spacing before those new terms.
            if !vocabulary.isEmpty,
               vocabulary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !current.utf8.starts(with: vocabulary.utf8),
               !VocabularyDictionary.entries(in: current).isEmpty {
                let restored = NSMutableString(string: vocabulary)
                restored.insert(removed, at: range.location)
                return (restored as String) + "\n" + current
            }
            try VocabularyDictionary.requireSnapshot(vocabulary, in: current)
            let result = NSMutableString(string: current)
            // A sole removed entry leaves an empty string. A new addition then has no
            // separator; insert one so undo cannot accidentally join the two terms.
            let needsSeparator = range.location == (vocabulary as NSString).length &&
                current.utf8.count > vocabulary.utf8.count &&
                !VocabularyDictionary.startsWithSeparator(String(decoding: current.utf8.dropFirst(vocabulary.utf8.count), as: UTF8.self)) &&
                !VocabularyDictionary.endsWithSeparator(removed)
            result.insert(removed + (needsSeparator ? "\n" : ""), at: range.location)
            return result as String
        }
    }

    public enum Failure: LocalizedError {
        case empty, invalid, duplicate, stale

        public var errorDescription: String? {
            switch self {
            case .empty: return PisaL10n.tr("Введите слово или название")
            case .invalid: return PisaL10n.tr("Запись должна содержать буквы и не должна содержать запятые, точки с запятой или переносы строк")
            case .duplicate: return PisaL10n.tr("Такая запись уже есть в словаре")
            case .stale: return PisaL10n.tr("Словарь изменился. Выберите запись заново.")
            }
        }
    }

    public static func matchingEntry(for input: String, in vocabulary: String) -> Entry? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let canonical = TranscriptTerms.dictionaryTerm(trimmed)
        let allEntries = entries(in: vocabulary)
        let canonicalKey = literalKey(canonical)
        if let exact = allEntries.first(where: { literalKey($0.text) == canonicalKey }) {
            return exact
        }
        let trimmedKey = literalKey(trimmed)
        if trimmedKey != canonicalKey,
           let literal = allEntries.first(where: { literalKey($0.text) == trimmedKey }) {
            return literal
        }
        if let known = AbbreviationFamilies(vocabulary).known(canonical), !known.ending.isEmpty {
            let baseKey = literalKey(known.base)
            return allEntries.first { literalKey($0.text) == baseKey }
        }
        return nil
    }

    public static func entries(in vocabulary: String) -> [Entry] {
        return entryExpression.matches(in: vocabulary, range: NSRange(vocabulary.startIndex..., in: vocabulary)).compactMap { match in
            guard let rawRange = Range(match.range, in: vocabulary) else { return nil }
            let raw = vocabulary[rawRange]
            guard let first = raw.firstIndex(where: { !$0.isWhitespace }),
                  let last = raw.lastIndex(where: { !$0.isWhitespace }) else { return nil }
            let range = first..<vocabulary.index(after: last)
            return Entry(text: String(vocabulary[range]), source: vocabulary, range: NSRange(range, in: vocabulary))
        }
    }

    /// Validates one explicit entry without changing its spelling or abbreviation form.
    public static func validatedText(_ input: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        guard text.rangeOfCharacter(from: separators) == nil,
              text.rangeOfCharacter(from: .newlines) == nil,
              isValidCanonicalTerm(TranscriptTerms.dictionaryTerm(text)) else { throw Failure.invalid }
        return text
    }

    public static func replacing(_ entry: Entry, with input: String, in vocabulary: String) throws -> String {
        try requireSnapshot(entry.source, in: vocabulary)
        let replacement = try validatedText(input)
        if replacement.utf8.elementsEqual(entry.text.utf8) { return vocabulary }
        let remaining = NSMutableString(string: vocabulary)
        remaining.replaceCharacters(in: entry.range, with: "")
        let withoutSelected = remaining as String
        // Explicit edits retain their full spelling; shared family rules may
        // normalize an inflected form before testing membership.
        let literalKey = literalKey(replacement)
        guard !entries(in: withoutSelected).contains(where: { self.literalKey($0.text) == literalKey }) else {
            throw Failure.duplicate
        }
        guard TranscriptTerms.adding(replacement, to: withoutSelected) != withoutSelected else { throw Failure.duplicate }
        let result = NSMutableString(string: vocabulary)
        result.replaceCharacters(in: entry.range, with: replacement)
        return result as String
    }

    public static func removing(_ entry: Entry, from vocabulary: String) throws -> Removal {
        try requireSnapshot(entry.source, in: vocabulary)
        let result = NSMutableString(string: vocabulary)
        result.replaceCharacters(in: entry.range, with: "")
        return Removal(vocabulary: result as String, range: entry.range, removed: entry.text)
    }

    public static func preview(_ input: String, vocabulary: String) -> Batch {
        var current = vocabulary
        var currentHasContent = !vocabulary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var state = TranscriptTerms.DictionaryAdditions(vocabulary)
        var additions: [String] = []
        var duplicates: [String] = []
        var invalid: [String] = []
        var emptyCount = 0
        for part in input.components(separatedBy: separators) {
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { emptyCount += 1; continue }
            let canonical = TranscriptTerms.dictionaryTerm(text)
            guard isValidCanonicalTerm(canonical) else { invalid.append(text); continue }
            if let added = state.termToAdd(canonical: canonical) {
                if !currentHasContent {
                    current = added
                    currentHasContent = true
                } else {
                    current += (current.hasSuffix("\n") ? "" : "\n") + added
                }
                state.record(added)
                additions.append(added)
            } else {
                duplicates.append(text)
            }
        }
        return Batch(additions: additions, duplicates: duplicates, invalid: invalid, emptyCount: emptyCount, vocabulary: current)
    }

    public static func analyzeListDraft(current: [String], draft: String) -> ListDraftAnalysis {
        let existingExact = Set(current)
        var resolved: [String] = []
        var seenState = TranscriptTerms.DictionaryAdditions("")
        var resolvedIndexByKey: [String: Int] = [:]
        var invalid: [String] = []
        var dupes = 0

        for part in draft.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let canonical = TranscriptTerms.dictionaryTerm(trimmed)
            guard isValidCanonicalTerm(canonical) else {
                invalid.append(trimmed)
                continue
            }
            if existingExact.contains(trimmed) {
                let candidateKey = literalKey(trimmed)
                if let existingIndex = resolvedIndexByKey[candidateKey] {
                    dupes += 1
                    if !existingExact.contains(resolved[existingIndex]) {
                        resolved[existingIndex] = trimmed
                        seenState.record(trimmed)
                    }
                } else {
                    resolvedIndexByKey[candidateKey] = resolved.count
                    resolved.append(trimmed)
                    seenState.record(trimmed)
                }
            } else {
                guard let addedTerm = seenState.termToAdd(canonical: canonical) else {
                    dupes += 1
                    continue
                }
                let candidateKey = literalKey(addedTerm)
                if resolvedIndexByKey[candidateKey] != nil {
                    dupes += 1
                } else {
                    resolvedIndexByKey[candidateKey] = resolved.count
                    resolved.append(addedTerm)
                    seenState.record(addedTerm)
                }
            }
        }

        let currentSet = Set(current)
        let nextSet = Set(resolved)
        let added = nextSet.subtracting(currentSet).count
        let removed = currentSet.subtracting(nextSet).count
        let hasChanges = currentSet != nextSet || !invalid.isEmpty
        return ListDraftAnalysis(
            resolvedTerms: resolved,
            invalidTerms: invalid,
            added: added,
            removed: removed,
            duplicates: dupes,
            hasChanges: hasChanges
        )
    }

    private static func isValidCanonicalTerm(_ canonical: String) -> Bool {
        canonical.contains(where: \.isLetter)
            && canonical.rangeOfCharacter(from: separators) == nil
            && canonical.rangeOfCharacter(from: .newlines) == nil
    }

    private static func literalKey(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func requireSnapshot(_ snapshot: String, in current: String) throws {
        guard current.utf8.starts(with: snapshot.utf8) else { throw Failure.stale }
        guard current.utf8.count != snapshot.utf8.count else { return }
        let suffix = String(decoding: current.utf8.dropFirst(snapshot.utf8.count), as: UTF8.self)
        guard snapshot.isEmpty || endsWithSeparator(snapshot) || startsWithSeparator(suffix) else { throw Failure.stale }
    }

    private static func startsWithSeparator(_ text: String) -> Bool {
        text.unicodeScalars.first.map(separators.contains) ?? false
    }

    private static func endsWithSeparator(_ text: String) -> Bool {
        text.unicodeScalars.last.map(separators.contains) ?? false
    }
}

/// Persists observed ASR misrecognitions mapped to explicit user dictionary terms.
/// Hints never perform blind text replacement: they prioritize Qwen prompts, trigger
/// focused audio re-reads when safe, and rank Term Review dictionary suggestions.
public enum LearnedTermHints {
    public static let maxHintsPerTerm = 16
    public static let maxTotalHints = 256

    public static func normalizedKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "‑", with: "-")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// True when the observed span is not an ordinary Russian word, function word,
    /// or known person/place entity — so scheduling an audio re-read has minimal noise.
    public static func isSafeNonLexicalHint(_ observed: String) -> Bool {
        let key = normalizedKey(observed)
        guard !key.isEmpty else { return false }
        let words = key.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }
        if words.count == 1 {
            let base = stripApostropheEnding(words[0])
            return !AbbreviationFamilies.isRussianFunctionWord(base)
                && !AbbreviationFamilies.isRussianNumeralHomograph(base)
                && !TranscriptTerms.isCommonRussianWord(base)
                && !TranscriptTerms.isKnownEntityForm(base)
                && !TranscriptTerms.hasRussianSurnameEnding(base)
        }
        return words.contains { word in
            let base = stripApostropheEnding(word)
            return !AbbreviationFamilies.isRussianFunctionWord(base)
                && !TranscriptTerms.isCommonRussianWord(base)
                && !TranscriptTerms.isKnownEntityForm(base)
        }
    }

    public static func recording(
        observed: [String],
        as replacement: String,
        vocabulary: String,
        in current: [String: [String]]
    ) -> [String: [String]] {
        guard let target = VocabularyDictionary.matchingEntry(for: replacement, in: vocabulary)?.text else {
            return current
        }
        let targetKey = normalizedKey(target)
        let targetIsBase = AbbreviationFamilies.isBase(target)
        let targetInflections = Set(RecognitionVocabulary.cyrillicInflectedForms(for: target))
        let targetFamily = targetIsBase ? AbbreviationFamilies(target) : nil
        let allEntries = VocabularyDictionary.entries(in: vocabulary)
        let explicitKeys = Set(allEntries.map { normalizedKey($0.text) })

        var updated = pruned(current, vocabulary: vocabulary)
        var targetList = updated[target] ?? []
        var seenInTarget = Set(targetList.map(normalizedKey))

        for raw in observed {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let cleaned: String
            if targetIsBase, let apos = trimmed.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                let tail = String(trimmed[trimmed.index(after: apos)...])
                if AbbreviationFamilies.ending(tail, numeric: target.first?.isNumber == true) != nil {
                    cleaned = String(trimmed[..<apos]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    cleaned = trimmed
                }
            } else {
                cleaned = trimmed
            }
            let key = normalizedKey(cleaned)
            let words = key.split(separator: " ")
            guard (1...3).contains(words.count),
                  (2...48).contains(cleaned.count),
                  cleaned.filter(\.isLetter).count >= 2,
                  !cleaned.allSatisfy(\.isNumber),
                  key != targetKey,
                  !targetInflections.contains(key),
                  targetFamily?.known(cleaned) == nil,
                  !explicitKeys.contains(key) else { continue }
            if words.count == 1 {
                let single = String(words[0])
                guard !AbbreviationFamilies.isRussianFunctionWord(single),
                      !AbbreviationFamilies.isRussianNumeralHomograph(single) else { continue }
            }
            // Re-binding an observed spelling moves it to the new target cleanly.
            for (existingTarget, forms) in updated where existingTarget != target {
                let filtered = forms.filter { normalizedKey($0) != key }
                if filtered.count != forms.count {
                    updated[existingTarget] = filtered.isEmpty ? nil : filtered
                }
            }
            if seenInTarget.insert(key).inserted {
                targetList.append(cleaned)
            }
        }
        if targetList.count > maxHintsPerTerm {
            targetList = Array(targetList.suffix(maxHintsPerTerm))
        }
        if !targetList.isEmpty {
            updated[target] = targetList
        }
        return enforcingTotalLimit(updated)
    }

    public static func pruned(_ hints: [String: [String]], vocabulary: String) -> [String: [String]] {
        guard !hints.isEmpty else { return [:] }
        let entries = VocabularyDictionary.entries(in: vocabulary)
        guard !entries.isEmpty else { return [:] }
        var canonicalByKey: [String: String] = [:]
        for entry in entries {
            let k = normalizedKey(entry.text)
            if canonicalByKey[k] == nil { canonicalByKey[k] = entry.text }
        }
        let explicitKeys = Set(canonicalByKey.keys)
        var result: [String: [String]] = [:]
        for (rawTarget, forms) in hints {
            guard let canonical = canonicalByKey[normalizedKey(rawTarget)] else { continue }
            let targetKey = normalizedKey(canonical)
            var seen = Set((result[canonical] ?? []).map(normalizedKey))
            var kept = result[canonical] ?? []
            for form in forms {
                let key = normalizedKey(form)
                guard !key.isEmpty, key != targetKey, !explicitKeys.contains(key), seen.insert(key).inserted else { continue }
                kept.append(form)
                if kept.count >= maxHintsPerTerm { break }
            }
            if !kept.isEmpty {
                result[canonical] = kept
            }
        }
        return enforcingTotalLimit(result)
    }

    public static func invertedIndex(_ hints: [String: [String]], vocabulary: String) -> [String: [String]] {
        let active = pruned(hints, vocabulary: vocabulary)
        guard !active.isEmpty else { return [:] }
        var index: [String: [String]] = [:]
        for target in active.keys.sorted() {
            for form in active[target] ?? [] {
                let key = normalizedKey(form)
                guard !key.isEmpty else { continue }
                if !(index[key]?.contains(target) ?? false) {
                    index[key, default: []].append(target)
                }
            }
        }
        return index
    }

    private static func stripApostropheEnding(_ word: String) -> String {
        guard let apos = word.lastIndex(where: { $0 == "'" || $0 == "’" }) else { return word }
        let tail = String(word[word.index(after: apos)...])
        guard AbbreviationFamilies.ending(tail, numeric: false) != nil else { return word }
        return String(word[..<apos])
    }

    private static func enforcingTotalLimit(_ hints: [String: [String]]) -> [String: [String]] {
        var total = hints.values.reduce(0) { $0 + $1.count }
        guard total > maxTotalHints else { return hints }
        var result = hints
        let sortedKeys = result.keys.sorted()
        while total > maxTotalHints {
            var trimmedAny = false
            for key in sortedKeys where total > maxTotalHints {
                guard var list = result[key], list.count > 1 else { continue }
                list.removeFirst()
                result[key] = list
                total -= 1
                trimmedAny = true
            }
            if !trimmedAny {
                if let first = result.keys.sorted().first, let removed = result.removeValue(forKey: first) {
                    total -= removed.count
                } else {
                    break
                }
            }
        }
        return result
    }
}
