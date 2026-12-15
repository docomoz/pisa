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
            case .empty: return "Введите слово или название"
            case .invalid: return "Запись должна содержать буквы и не должна содержать запятые, точки с запятой или переносы строк"
            case .duplicate: return "Такая запись уже есть в словаре"
            case .stale: return "Словарь изменился. Выберите запись заново."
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
