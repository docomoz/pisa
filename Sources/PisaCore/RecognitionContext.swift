import Foundation

/// A first-pass snapshot. Re-decoded segments never become evidence for their neighbors.
struct RecognitionContext {
    struct Neighbors {
        var preceding: [String]
        var following: [String]
    }

    struct Retry {
        let hints: String
        let context: String
        fileprivate let terms: [String]
        let established: Set<String>
        fileprivate let phoneticTerms: Set<String>
        fileprivate let neighbors: Neighbors
        fileprivate let endingSites: [String: String]
        fileprivate let competingEndings: Set<String>
        fileprivate let sharedNameTerms: Set<String>
        let glossaryNearMissTerms: Set<String>
        let acronymNearMissTerms: Set<String>
        let learnedHintTerms: Set<String>
        fileprivate let learnedHintSourcesByTerm: [String: Set<String>]
        fileprivate let explicitNumericTerms: Set<String>
        fileprivate let explicitInflectedTerms: Set<String>
        fileprivate let explicitCanonicalByForm: [String: Set<String>]

        func matchesLearnedHint(_ text: String, for term: String) -> Bool {
            guard let sources = learnedHintSourcesByTerm[term], !sources.isEmpty else { return false }
            let key = LearnedTermHints.normalizedKey(text)
            if sources.contains(key) { return true }
            if let apos = text.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                let tail = String(text[text.index(after: apos)...])
                if AbbreviationFamilies.ending(tail, numeric: false) != nil {
                    return sources.contains(LearnedTermHints.normalizedKey(String(text[..<apos])))
                }
            }
            return false
        }

        var plannedTerms: [String] { terms }
        var hasEndingSites: Bool { !endingSites.isEmpty }
        var hasLatinInitialismTerm: Bool { terms.contains(where: RecognitionContext.isLatinInitialism) }
        var hasEstablishedTerms: Bool { !established.isEmpty }
        var hasLearnedHints: Bool { !learnedHintTerms.isEmpty }
        var hasAcronymNearMisses: Bool { !acronymNearMissTerms.isEmpty }

        func touchesTrailingWords(in original: String, corroboration: String?, trailingCount: Int = 3) -> Bool {
            let words = RecognitionContext.tokens(original)
            guard !words.isEmpty else { return false }
            let tailStart = words[max(0, words.count - trailingCount)].range.lowerBound
            return targetSpans(in: original, corroboration: corroboration).contains { $0.upperBound > tailStart }
        }

        func containsTermInTail(_ text: String, trailingWords: Int = 12) -> Bool {
            let toks = RecognitionContext.tokens(text)
            guard !toks.isEmpty else { return false }
            let start = max(0, toks.count - trailingWords)
            let slice = String(text[toks[start].range.lowerBound..<toks[toks.count - 1].range.upperBound])
            let folded = slice.lowercased().replacingOccurrences(of: "ё", with: "е")
            return terms.contains { RecognitionVocabulary.contains($0, in: slice, foldedText: folded) }
        }

        /// Small source intervals for an optional acoustic recheck. These
        /// ranges point into `original` and never authorize a text change.
        func targetSpans(in original: String, corroboration: String?) -> [Range<String.Index>] {
            RecognitionContext.targetSpans(in: original, corroboration: corroboration, retry: self)
        }

        func canDisambiguateInitialismEnding(in original: String) -> Bool {
            RecognitionContext.initialismEndingSite(in: original, retry: self) != nil
        }

        func canProbePhoneticBoundary(in original: String, corroboration: String) -> Bool {
            terms.contains { term in
                phoneticTerms.contains(term) && RecognitionContext.isLatinInitialism(term)
                    && !RecognitionContext.phoneticBoundarySites(in: original, corroboration: corroboration, term: term).isEmpty
            }
        }

        func hasEstablishedAcousticTerm(in text: String) -> Bool {
            terms.contains { established.contains($0) && RecognitionVocabulary.contains($0, in: text) } // perf-checked: existing tech debt — retry verifies established terms
        }

        func isNeighborEcho(_ text: String) -> Bool {
            let decoded = RussianRecognition.words(text)
            let nearby = (neighbors.preceding + neighbors.following).map(RussianRecognition.words)
            for words in nearby {
                let width = min(7, min(words.count, decoded.count))
                guard width >= 5 else { continue }
                for start in 0...(words.count - width) {
                    let excerpt = words[start..<(start + width)]
                    if decoded.starts(with: excerpt) || decoded.suffix(width).elementsEqual(excerpt) { return true }
                }
            }
            return false
        }
    }

    private final class ElidedInitialismProfile {
        let term: String
        let isEligible: Bool
        let skeletons: [String]
        let phoneticKeys: [[UInt32]]

        init(term: String, isEligible: Bool, skeletons: [String], phoneticKeys: [[UInt32]]) {
            self.term = term
            self.isEligible = isEligible
            self.skeletons = skeletons
            self.phoneticKeys = phoneticKeys
        }
    }

    private static let elidedInitialismProfileCache: NSCache<NSString, ElidedInitialismProfile> = {
        let cache = NSCache<NSString, ElidedInitialismProfile>()
        cache.countLimit = 2048
        return cache
    }()

    private static func cachedElidedInitialismProfile(for term: String) -> ElidedInitialismProfile {
        let key = term as NSString
        if let cached = elidedInitialismProfileCache.object(forKey: key) { return cached }
        let built = computeElidedInitialismProfile(for: term)
        elidedInitialismProfileCache.setObject(built, forKey: key)
        return built
    }

    private final class PreparedLexicon {
        struct Entry {
            let term: String
            let wordCount: Int
            let termLetterCount: Int
            let hintForms: [String]
            let isLatinInitialism: Bool
            let canBeSharedName: Bool
            let hasNumericForms: Bool
            let isNearMissEligible: Bool
            let requiresEstablishmentForNearMiss: Bool
            let consonantSkeleton: String
            let consonantSkeletons: [String]
            let twoConsonantSkeleton: String?
            let establishAnyOf: [String]
            let establishAllOf: [String]
            let hasEstablishPrecheck: Bool
            let termDataKey: Data
            let termComponents: TermComponents
            let containsTerm: RecognitionVocabulary.ContainsTerm
            let isLatinPlainWord: Bool
            let elidedProfile: ElidedInitialismProfile
            let hintPhoneticScalars: [[[UInt32]]]
            let hintFirstScalars: Set<UInt32>

            var isElidedInitialismEligible: Bool { elidedProfile.isEligible }
            var elidedInitialismSkeletons: [String] { elidedProfile.skeletons }
            var elidedInitialismPhoneticKeys: [[UInt32]] { elidedProfile.phoneticKeys }

            func mightEstablish(inFolded folded: String) -> Bool {
                guard hasEstablishPrecheck else { return true }
                if !establishAnyOf.isEmpty {
                    return establishAnyOf.contains(where: folded.contains)
                }
                return establishAllOf.allSatisfy(folded.contains)
            }
        }

        let entries: [Entry]
        let entriesByTerm: [String: Entry]
        let rawTerms: [String]
        let termSet: Set<String>
        let nearMissByFirstConsonant: [Character: [Entry]]
        let twoConsonantEntries: [String: [Entry]]
        let elidedInitialismEntries: [Entry]
        let elidedInitialismByBucket: [Character: [Entry]]
        let nearMissMaxWidth: Int
        let inflectedTerms: Set<String>
        let canonicalByForm: [String: Set<String>]
        let entriesByTriggerToken: [String: [Entry]]
        let establishedAcronymEntries: [Entry]

        static func makeEntry(_ term: String) -> Entry {
            let wc = RecognitionContext.tokens(term).count
            let hint = RecognitionContext.hintForms(for: term)
            let latinInit = RecognitionContext.isLatinInitialism(term)
            let sharedName = RecognitionContext.canBeSharedName(term)
            let numeric = RecognitionVocabulary.numericForms(for: term) != nil
            let nearEligible: Bool
            let requiresEstabForNearMiss: Bool
            let skel: String
            let skels: [String]
            let twoSkel: String?
            if latinInit && term.count >= 3 {
                let initSkel = RecognitionContext.spokenInitialismSkeleton(term)
                nearEligible = initSkel.count >= 4
                requiresEstabForNearMiss = nearEligible
                skel = nearEligible ? initSkel : ""
                skels = nearEligible ? [initSkel] : []
                twoSkel = nil
            } else {
                let baseEligible = RecognitionContext.isGlossaryNearMissEligible(term)
                let baseSkels = baseEligible ? RecognitionContext.termNearMissSkeletons(for: term) : []
                let primary = baseSkels.first ?? ""
                if baseEligible && primary.count >= 3 {
                    nearEligible = true
                    requiresEstabForNearMiss = false
                    skel = primary
                    skels = baseSkels
                    twoSkel = nil
                } else if baseEligible,
                          !term.contains(where: \.isWhitespace),
                          RecognitionContext.isRussianWord(term),
                          term != term.uppercased(),
                          term.filter(\.isLetter).count >= 5 {
                    let rawSkel = RecognitionContext.consonantSkeleton(term)
                    if rawSkel.count == 2 {
                        nearEligible = true
                        requiresEstabForNearMiss = false
                        skel = rawSkel
                        skels = []
                        twoSkel = rawSkel
                    } else {
                        nearEligible = false
                        requiresEstabForNearMiss = false
                        skel = ""
                        skels = []
                        twoSkel = nil
                    }
                } else {
                    nearEligible = false
                    requiresEstabForNearMiss = false
                    skel = ""
                    skels = []
                    twoSkel = nil
                }
            }
            let pre = RecognitionVocabulary.establishPrecheckKeys(for: term)
            let termComp = TermComponents.cached(term: term)
            let isLatinPlain = !numeric && !latinInit && term.unicodeScalars.allSatisfy {
                (65...90).contains($0.value) || (97...122).contains($0.value) || $0.value == 45
            }
            let formScalars: [[[UInt32]]] = (!hint.isEmpty && !numeric)
                ? hint.map { form in
                    RecognitionContext.phoneticKeys(form, term: term).map { RecognitionContext.scalarArray($0) }
                }
                : []
            var firstScalars: Set<UInt32> = []
            for keyGroup in formScalars {
                for sc in keyGroup where sc.count >= 4 {
                    firstScalars.insert(sc[0])
                }
            }
            let elidedProfile = RecognitionContext.cachedElidedInitialismProfile(for: term)
            return Entry(
                term: term, wordCount: wc, termLetterCount: term.filter(\.isLetter).count,
                hintForms: hint, isLatinInitialism: latinInit,
                canBeSharedName: sharedName, hasNumericForms: numeric,
                isNearMissEligible: nearEligible,
                requiresEstablishmentForNearMiss: requiresEstabForNearMiss,
                consonantSkeleton: skel,
                consonantSkeletons: skels,
                twoConsonantSkeleton: twoSkel,
                establishAnyOf: pre?.anyOf ?? [],
                establishAllOf: pre?.allOf ?? [],
                hasEstablishPrecheck: pre != nil,
                termDataKey: Data(term.utf8),
                termComponents: termComp,
                containsTerm: RecognitionVocabulary.ContainsTerm(term),
                isLatinPlainWord: isLatinPlain,
                elidedProfile: elidedProfile,
                hintPhoneticScalars: formScalars,
                hintFirstScalars: firstScalars
            )
        }

        init(_ vocabulary: String) {
            let raw = RecognitionContext.terms(in: vocabulary)
            rawTerms = raw
            termSet = Set(raw)
            var built: [Entry] = []
            built.reserveCapacity(raw.count)
            var byTerm: [String: Entry] = [:]
            var byFirst: [Character: [Entry]] = [:]
            var byTwoConsonant: [String: [Entry]] = [:]
            var elidedEntries: [Entry] = []
            var byElidedBucket: [Character: [Entry]] = [:]
            var maxW = 0
            for term in raw {
                let entry = Self.makeEntry(term)
                built.append(entry)
                if byTerm[term] == nil {
                    byTerm[term] = entry
                }
                if entry.isNearMissEligible {
                    var seenBuckets: Set<Character> = []
                    for skel in entry.consonantSkeletons {
                        if let bucket = RecognitionContext.articulatoryBucketKey(skel), seenBuckets.insert(bucket).inserted {
                            byFirst[bucket, default: []].append(entry)
                        }
                    }
                    if let twoSkel = entry.twoConsonantSkeleton {
                        byTwoConsonant[twoSkel, default: []].append(entry)
                    }
                    let clamped = max(1, min(3, entry.wordCount))
                    maxW = max(maxW, clamped == 1 ? (entry.twoConsonantSkeleton != nil && entry.consonantSkeletons.isEmpty ? 1 : 2) : clamped)
                }
                if entry.isElidedInitialismEligible {
                    elidedEntries.append(entry)
                    var seenElidedBuckets: Set<Character> = []
                    for skel in entry.elidedInitialismSkeletons {
                        if let bucket = RecognitionContext.articulatoryBucketKey(skel), seenElidedBuckets.insert(bucket).inserted {
                            byElidedBucket[bucket, default: []].append(entry)
                        }
                    }
                    maxW = max(maxW, 1)
                }
            }
            entries = built
            entriesByTerm = byTerm
            nearMissByFirstConsonant = byFirst
            twoConsonantEntries = byTwoConsonant
            elidedInitialismEntries = elidedEntries
            elidedInitialismByBucket = byElidedBucket
            nearMissMaxWidth = maxW
            let formIndex = RecognitionContext.explicitFormIndex(for: raw)
            inflectedTerms = formIndex.inflectedTerms
            canonicalByForm = formIndex.canonicalByForm
            var byTrigger: [String: [Entry]] = [:]
            var acronymEntries: [Entry] = []
            for entry in built {
                if entry.isLatinInitialism && entry.term.count >= 3 {
                    acronymEntries.append(entry)
                }
                var triggers: Set<String> = []
                if let firstWord = entry.term.split(whereSeparator: \.isWhitespace).first {
                    triggers.insert(RecognitionVocabulary.fold(String(firstWord)))
                }
                if AbbreviationFamilies.isBase(entry.term) {
                    for alias in AbbreviationFamilies.aliases(for: entry.term) {
                        triggers.insert(RecognitionVocabulary.fold(alias))
                    }
                }
                for inf in RecognitionVocabulary.cyrillicInflectedForms(for: entry.term) {
                    triggers.insert(inf)
                }
                for trigger in triggers where !trigger.isEmpty {
                    byTrigger[trigger, default: []].append(entry)
                }
            }
            entriesByTriggerToken = byTrigger
            establishedAcronymEntries = acronymEntries
        }
    }

    private static let preparedLexiconCache: NSCache<NSData, PreparedLexicon> = {
        let cache = NSCache<NSData, PreparedLexicon>()
        cache.countLimit = 64
        return cache
    }()

    private static func preparedLexicon(for vocabulary: String) -> PreparedLexicon {
        let key = Data(vocabulary.utf8) as NSData
        if let cached = preparedLexiconCache.object(forKey: key) { return cached }
        let built = PreparedLexicon(vocabulary)
        preparedLexiconCache.setObject(built, forKey: key)
        return built
    }

    private final class Turn {
        let segment: TranscriptSegment
        let rawIndependent: String?
        lazy var plainText = RecognitionContext.withoutLiterals(segment.text)
        lazy var normalizedFolded = plainText.lowercased().replacingOccurrences(of: "ё", with: "е")
        lazy var wordPairs = RecognitionContext.wordPairs(in: segment.text)
        lazy var exactMentions = RecognitionContext.tokens(plainText).map(\.text)
        lazy var exactMentionsSet = Set(exactMentions)
        lazy var head = RecognitionContext.excerpt(segment.text, plainText: plainText, useTail: false)
        lazy var tail = RecognitionContext.excerpt(segment.text, plainText: plainText, useTail: true)
        private var establishedTerms: [Data: Bool] = [:]
        private var cachedObservedTechTerms: [String]?
        private var cachedNormalizedIndependent: (vocabKey: Data, text: String, folded: String)?
        private var independentEstablishedTerms: [Data: Bool] = [:]

        init(_ segment: TranscriptSegment, rawIndependent: String? = nil) {
            self.segment = segment
            self.rawIndependent = rawIndependent
        }

        func observedTechTerms(using spokenVocabulary: SpokenVocabulary) -> [String] {
            if let cachedObservedTechTerms { return cachedObservedTechTerms }
            let found = spokenVocabulary.observedTechnologyTerms(in: segment.text, limit: 8)
            cachedObservedTechTerms = found
            return found
        }

        func establishes(_ entry: PreparedLexicon.Entry) -> Bool {
            if let known = establishedTerms[entry.termDataKey] { return known }
            guard entry.mightEstablish(inFolded: normalizedFolded) else {
                establishedTerms[entry.termDataKey] = false
                return false
            }
            let established = RecognitionContext.establishesTerm(entry.term, in: plainText)
            establishedTerms[entry.termDataKey] = established
            return established
        }

        func establishesInIndependent(_ entry: PreparedLexicon.Entry, using spokenVocabulary: SpokenVocabulary, vocabKey: Data) -> Bool {
            guard let rawIndependent, !rawIndependent.isEmpty else { return false }
            let normalized: String
            let folded: String
            if let cached = cachedNormalizedIndependent, cached.vocabKey == vocabKey {
                if let known = independentEstablishedTerms[entry.termDataKey] { return known }
                normalized = cached.text
                folded = cached.folded
            } else {
                let plain = RecognitionContext.withoutLiterals(RecognitionContext.acousticText(rawIndependent))
                normalized = spokenVocabulary.apply(to: plain)
                folded = normalized.lowercased().replacingOccurrences(of: "ё", with: "е")
                cachedNormalizedIndependent = (vocabKey, normalized, folded)
                independentEstablishedTerms.removeAll(keepingCapacity: true)
            }
            guard entry.mightEstablish(inFolded: folded) else {
                independentEstablishedTerms[entry.termDataKey] = false
                return false
            }
            let established = RecognitionContext.establishesTerm(entry.term, in: normalized)
            independentEstablishedTerms[entry.termDataKey] = established
            return established
        }
    }

    private final class MeetingEstablishedCache {
        private var cache: [Data: Set<String>] = [:]

        func terms(for lexicon: PreparedLexicon, key: Data, turns: [Turn]) -> Set<String> {
            if let cached = cache[key] { return cached }
            guard !turns.isEmpty, !lexicon.entriesByTriggerToken.isEmpty else {
                cache[key] = []
                return []
            }
            var turnCounts: [String: Int] = [:]
            for turn in turns {
                var seenInTurn: Set<String> = []
                for mention in turn.exactMentions {
                    let base: Substring
                    if let apos = mention.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                        base = mention[..<apos]
                    } else {
                        base = Substring(mention)
                    }
                    let folded = RecognitionVocabulary.fold(String(base))
                    guard let candidates = lexicon.entriesByTriggerToken[folded] else { continue }
                    for entry in candidates where !seenInTurn.contains(entry.term) {
                        if turn.establishes(entry) {
                            seenInTurn.insert(entry.term)
                            turnCounts[entry.term, default: 0] += 1
                        }
                    }
                }
            }
            let established = Set(turnCounts.compactMap { $0.value >= 2 ? $0.key : nil })
            cache[key] = established
            return established
        }
    }

    private let byStart: [Turn]
    private let byEnd: [Turn]
    private let turnsByID: [UUID: Turn]
    private let meetingEstablishedCache = MeetingEstablishedCache()

    func meetingEstablishedTerms(vocabulary: String) -> [String] {
        guard !vocabulary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let lexicon = Self.preparedLexicon(for: vocabulary)
        let established = meetingEstablishedCache.terms(for: lexicon, key: Data(vocabulary.utf8), turns: byStart)
        return lexicon.rawTerms.filter { established.contains($0) }
    }

    init(segments: [TranscriptSegment], preceding: [TranscriptSegment] = [],
         independentBySegmentID: [UUID: String] = [:]) {
        let current = Set(segments.map(\.id))
        let turns = segments.map { Turn($0, rawIndependent: independentBySegmentID[$0.id]) }
        byStart = turns.sorted { $0.segment.start < $1.segment.start }
        byEnd = (turns + preceding.filter { !current.contains($0.id) }.map { Turn($0, rawIndependent: independentBySegmentID[$0.id]) })
            .sorted { $0.segment.end < $1.segment.end }
        turnsByID = Dictionary(turns.map { ($0.segment.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Cached per-turn technology vocabulary expansion: avoids rescanning the
    /// same neighboring segments up to 20 times across Phase B and Phase C.
    func contextualVocabulary(for target: TranscriptSegment, independent: String?,
                              baseVocabulary: String, spokenVocabulary: SpokenVocabulary) -> (vocabulary: String, extraTerms: [String]) {
        var seen = Set<String>()
        var extra: [String] = []
        func collect(_ terms: [String]) {
            for term in terms {
                guard extra.count < 8 else { return }
                let k = term.lowercased()
                if seen.insert(k).inserted { extra.append(term) }
            }
        }
        if let turn = turnsByID[target.id] {
            collect(turn.observedTechTerms(using: spokenVocabulary))
        } else {
            collect(spokenVocabulary.observedTechnologyTerms(in: target.text, limit: 8))
        }
        if extra.count < 8, let independent, !independent.isEmpty {
            collect(spokenVocabulary.observedTechnologyTerms(in: independent, limit: 8 - extra.count))
        }
        if extra.count < 8 {
            let earlier = endingAtOrBefore(target.start).lazy
                .filter { $0.segment.id != target.id && $0.segment.end >= target.start - 45 }
                .prefix(4)
            let later = startingAtOrAfter(target.end).lazy
                .filter { $0.segment.id != target.id && $0.segment.start <= target.end + 45 }
                .prefix(4)
            for turn in earlier {
                collect(turn.observedTechTerms(using: spokenVocabulary))
                if extra.count >= 8 { break }
            }
            if extra.count < 8 {
                for turn in later {
                    collect(turn.observedTechTerms(using: spokenVocabulary))
                    if extra.count >= 8 { break }
                }
            }
        }
        guard !extra.isEmpty else { return (baseVocabulary, []) }
        let base = baseVocabulary.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = base.isEmpty ? extra.joined(separator: ", ") : base + ", " + extra.joined(separator: ", ")
        return (combined, extra)
    }

    private func partition(_ turns: [Turn], before: (TranscriptSegment) -> Bool) -> Int {
        var lower = 0
        var upper = turns.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if before(turns[middle].segment) { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    private func endingAtOrBefore(_ time: Double) -> ReversedCollection<ArraySlice<Turn>> {
        byEnd[..<partition(byEnd) { $0.end <= time }].reversed()
    }

    private func startingAtOrAfter(_ time: Double) -> ArraySlice<Turn> {
        byStart[partition(byStart) { $0.start < time }...]
    }

    struct OverlappingWord {
        static let padding = 0.08
        fileprivate let source: String
        fileprivate let background: String

        fileprivate static func folded(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }

        /// A multilingual reading can confirm a name or foreign word even if
        /// the decoder changes its accents or makes a small spelling error.
        func confirmsSource(_ text: String) -> Bool {
            let source = Self.folded(source)
            let words = RussianRecognition.words(Self.folded(text))
            return words.contains(source) || words.joined().difference(from: source).count <= 2
        }

        /// Only accept different endings of the same attested adjective.
        /// The bundled forms work offline without macOS language assets.
        private static func agreesOnWord(_ left: String, _ right: String) -> Bool {
            if left == right { return true }
            let stem = left.dropLast(2)
            guard stem.count >= 4, stem == right.dropLast(2) else { return false }
            let leftEnding = String(left.suffix(2)), rightEnding = String(right.suffix(2))
            let genderEndings = [["ий", "яя", "ее"], ["ый", "ая", "ое"], ["ой", "ая", "ое"]]
            return genderEndings.contains { endings in
                endings.contains(leftEnding) && endings.contains(rightEnding)
                    && endings.allSatisfy { TranscriptTerms.isCommonRussianWord(String(stem) + $0) }
            }
        }

        /// Treat other plausible case or number endings in the ongoing voice
        /// as a veto. A shared stem alone never authorizes replacing a word.
        private static func possibleBackgroundWord(_ left: String, _ right: String) -> Bool {
            let shared = zip(left, right).prefix { $0 == $1 }.count
            return shared >= 4 && max(left.count, right.count) - shared <= 4
        }

        /// The word has to be audible in isolation. The small margin may
        /// clarify an inflection or add one preposition from the ongoing turn.
        /// That extra word never enters the transcript.
        func acousticWord(core: String, padded: String) -> String? {
            let exact = RussianRecognition.words(core), wide = RussianRecognition.words(padded)
            guard exact.count == 1, let word = wide.last, word.count >= 5,
                  wide.count == 1 || (wide.count == 2 && AbbreviationFamilies.isRussianFunctionWord(wide[0])),
                  TranscriptTerms.isCommonRussianWord(exact[0]), TranscriptTerms.isCommonRussianWord(word),
                  Self.agreesOnWord(exact[0], word),
                  !RussianRecognition.words(background).contains(where: { Self.possibleBackgroundWord($0, word) }) else { return nil }
            return word
        }

        func confirmedText(word: String, core: String, padded: String) -> String? {
            guard RussianRecognition.words(core) == [word], RussianRecognition.words(padded) == [word] else { return nil }
            let text = padded.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = text.first, first.isLetter,
                  text.allSatisfy({ $0.isLetter || ".!?…".contains($0) }) else { return nil }
            let result = first.uppercased() + text.dropFirst()
            return result.last?.isLetter == true ? result + "." : result
        }
    }

    func overlappingWord(for target: TranscriptSegment, vocabulary: String) -> OverlappingWord? {
        let duration = target.end - target.start
        guard target.speakerEvidenceIsMixed == true, (0.35...1.5).contains(duration),
              let track = target.audioFile, !track.contains("-mic."),
              target.text.range(of: #"^\p{Latin}[\p{Latin}\p{M}]{4,24}[.!?…]?$"#, options: .regularExpression) != nil else { return nil }
        let token = target.text.prefix(while: { $0.isLetter })
        guard token.contains(where: { !$0.isASCII }), !token.dropFirst().contains(where: \.isUppercase) else { return nil }
        let source = OverlappingWord.folded(String(token))
        func containsSource(_ text: String) -> Bool {
            text.range(of: source, options: [.diacriticInsensitive, .caseInsensitive]) != nil
                && RussianRecognition.words(OverlappingWord.folded(text)).contains(source)
        }
        guard !containsSource(vocabulary) else { return nil }
        let start = target.start - OverlappingWord.padding, end = target.end + OverlappingWord.padding
        let overlapping = byEnd[partition(byEnd) { $0.end <= start }...].map(\.segment).filter {
            $0.id != target.id && $0.audioFile == track && $0.start < end
        }
        guard overlapping.count == 1, let background = overlapping.first,
              isAutomaticSpeakerName(target.speaker) || target.speaker.caseInsensitiveCompare(background.speaker) != .orderedSame,
              background.start <= start, background.end >= end, BackchannelLanguage.isRussianContext(background.text),
              !byEnd.contains(where: { $0.segment.id != target.id && (containsSource($0.segment.text) || containsSource($0.segment.speaker)) }),
              !containsSource(target.speaker) else { return nil }
        return OverlappingWord(source: source, background: background.text)
    }

    /// For one short word, padding may change the language even when the
    /// isolated turn is empty or cut in the middle of a syllable.
    struct TimedReply {
        fileprivate let source: String
        fileprivate let hasLeft: Bool
        fileprivate let hasRight: Bool
        fileprivate let previouslyConfirmed: Bool

        func canUseIsolated(_ text: String) -> Bool {
            let words = RussianRecognition.words(text)
            return words.count == 1 || (words.isEmpty && ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(source))
        }

        struct Word {
            fileprivate let text: String
            fileprivate let key: String
            fileprivate let left: [String]
            fileprivate let right: [String]
            fileprivate let name: Bool
            fileprivate let needsBoth: Bool

            func isConfirmed(in reading: String) -> Bool {
                let words = RussianRecognition.words(reading)
                let positions = words.indices.filter { words[$0] == key }
                guard positions.count == 1, let i = positions.first else { return false }
                if name {
                    let tokens = RecognitionContext.tokens(reading)
                    guard tokens.indices.contains(i), tokens[i].key == key,
                          reading[tokens[i].range.upperBound...].first == "," else { return false }
                    let before = reading[..<tokens[i].range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard before.last.map({ ".!?…".contains($0) }) ?? true else { return false }
                }
                // A neighbor's inflection or an additional conjunction can
                // differ. Locate the same word between anchors on both sides.
                func anchored(_ expected: [String], _ nearby: ArraySlice<String>) -> Bool {
                    expected.contains { $0.count >= 3 && TranscriptTerms.isCommonRussianWord($0)
                        && !AbbreviationFamilies.isRussianFunctionWord($0) && nearby.contains($0) }
                }
                let before = words[..<i].suffix(4), after = words[(i + 1)...].prefix(4)
                if left.isEmpty { return after.starts(with: right.prefix(2)) && anchored(right, after) }
                if right.isEmpty { return before.suffix(2).elementsEqual(left.suffix(2)) && anchored(left, before) }
                return anchored(left, before) && anchored(right, after)
            }
        }

        func candidate(acoustic: RecognitionAcousticResult, interval: Range<Double>, isolated: String) -> Word? {
            let keys = RussianRecognition.words(acoustic.text)
            guard keys == acoustic.words.map({ $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") }) else { return nil }
            let inside = acoustic.words.indices.filter {
                let word = acoustic.words[$0]
                return word.start >= interval.lowerBound - 0.12 && word.start < interval.upperBound - 0.02
                    && word.end > interval.lowerBound && word.end > word.start
            }
            guard inside.count == 1, let i = inside.first else { return nil }
            let key = keys[i]
            let name = TranscriptTerms.isKnownEntityForm(key)
            guard keys.filter({ $0 == key }).count == 1, TranscriptTerms.isCommonRussianWord(key) || name,
                  !RecognitionConsensus.isNumberWord(key) else { return nil }
            // Some initial syllables lie outside the diarized audio. A clipped
            // Russian reading can support a word's stem or ending, never a
            // competing complete dictionary word.
            let exact = RussianRecognition.words(isolated)
            let original = RussianRecognition.words(source)
            let spelling = original.last?.replacingOccurrences(of: "і", with: "и")
            let incomplete = exact.count == 1 && exact[0].count >= 3 && !TranscriptTerms.isCommonRussianWord(exact[0])
                && (key.hasPrefix(exact[0]) || key.hasSuffix(exact[0]) ||
                    (exact[0].count >= 4 && key.contains(String(exact[0].dropLast()))))
            guard exact == [key] || incomplete || (exact.isEmpty && spelling == key) else { return nil }
            let left = hasLeft ? Array(keys[..<i].suffix(4)) : [], right = hasRight ? Array(keys[(i + 1)...].prefix(4)) : []
            let oneSided = left.isEmpty || right.isEmpty
            guard !oneSided || (exact == [key] && max(left.count, right.count) >= 2) else { return nil }
            if original.count == 1, let latin = original.first, latin.count >= 3,
               latin.allSatisfy(\.isASCII),
               let roman = key.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) {
                // Retain an unknown brand transcribed phonetically. A known
                // personal name must instead be heard as a Russian address.
                let sameName = SpokenVocabulary.distance(roman, latin.replacingOccurrences(of: "x", with: "ks")) <= 1
                guard name == sameName else { return nil }
            } else if name { return nil }
            guard !name || (exact == [key] && !right.isEmpty) else { return nil }
            let recognized = acoustic.words[i].text
            let punctuation = source.last.flatMap { ".!?…".contains($0) ? String($0) : nil } ?? "."
            let capitalized = recognized.prefix(1).uppercased() + String(recognized.dropFirst())
            return Word(text: capitalized + punctuation,
                        key: key, left: left, right: right, name: name, needsBoth: oneSided || name || previouslyConfirmed)
        }

        func retainsSource(_ reading: String) -> Bool {
            let original = RussianRecognition.words(source)
            let words = RussianRecognition.words(reading)
            guard let foreign = original.last else { return false }
            return words.contains { $0.compare(foreign, options: .diacriticInsensitive) == .orderedSame }
        }

        func confirmedText(_ word: Word, verifier: String, language: String?, primary: () -> String) -> String? {
            guard language?.lowercased() == "russian", !retainsSource(verifier) else { return nil }
            let confirmed = word.isConfirmed(in: verifier)
            if word.needsBoth && !confirmed { return nil }
            if !word.needsBoth && confirmed { return word.text }
            let widePrimary = primary()
            return !retainsSource(widePrimary) && word.isConfirmed(in: widePrimary) ? word.text : nil
        }
    }

    func timedReply(for target: TranscriptSegment, vocabulary: String) -> TimedReply? {
        let duration = target.end - target.start
        guard (0.2...2).contains(duration), let track = target.audioFile else { return nil }
        let words = RussianRecognition.words(target.text)
        let latin = words.count == 1 && BackchannelLanguage.isLatinSpeech(target.text)
            && (BackchannelLanguage.shouldRecheckLexical(target.text, duration: duration, vocabulary: vocabulary)
                || BackchannelLanguage.shouldVerifyShortScript(target.text, duration: duration, vocabulary: vocabulary))
            && BackchannelLanguage.russianSpelling(ofFiller: target.text) == nil
            && !TechnologyVocabulary.isCanonical(String(target.text.prefix(while: \.isLetter)))
        guard latin || BackchannelLanguage.shortMixedFragment(target.text, duration: duration, vocabulary: vocabulary) else { return nil }
        let left = endingAtOrBefore(target.start).lazy.prefix(while: { $0.segment.end >= target.start - 3.5 })
            .first(where: { $0.segment.audioFile == track })
        let right = startingAtOrAfter(target.end).lazy.prefix(while: { $0.segment.start <= target.end + 3.5 })
            .first(where: { $0.segment.audioFile == track })
        func russian(_ turn: Turn?) -> Bool {
            guard let turn, turn.segment.independentRecognitionLanguage != false else { return false }
            let text = turn.plainText, words = RussianRecognition.words(text)
            return BackchannelLanguage.isRussianContext(text) || ((2...3).contains(words.count)
                && words.allSatisfy(TranscriptTerms.isCommonRussianWord) && words.contains(where: { $0.count >= 4 }))
        }
        let hasLeft = russian(left), hasRight = russian(right)
        func absent(_ turn: Turn?) -> Bool { turn == nil || turn?.segment.text == "Неразборчиво" }
        guard hasLeft || hasRight, hasLeft || absent(left), hasRight || absent(right),
              !byEnd[partition(byEnd) { $0.end <= target.start }...].contains(where: {
                  $0.segment.id != target.id && $0.segment.audioFile == track && $0.segment.start < target.end
              }) else { return nil }
        return TimedReply(source: target.text, hasLeft: hasLeft, hasRight: hasRight,
                          previouslyConfirmed: target.independentRecognitionLanguage == true)
    }

    struct GlossaryClause {
        let unprotectedWords: Set<String>
        let glossaryWords: Set<String>

        func revisedText(isolated: String, language: String?, acoustic: RecognitionAcousticResult,
                         interval: Range<Double>, widePrimary: String) -> String? {
            guard language?.lowercased() == "russian", ParakeetRecognitionPolicy.hasRussianTextEvidence(isolated),
                  ParakeetRecognitionPolicy.hasRussianTextEvidence(widePrimary),
                  [isolated, acoustic.text, widePrimary].allSatisfy({
                      unprotectedWords.isDisjoint(with: RussianRecognition.words($0))
                  }) else { return nil }
            // The Russian acoustic model must have actually heard words in
            // this turn. Nearby Russian speakers alone cannot disprove a quote.
            let heard = acoustic.words.filter {
                interval.lowerBound - 0.1 <= $0.start && $0.start < interval.upperBound && $0.end > interval.lowerBound
            }.map(\.text)
            guard !heard.isEmpty, heard.allSatisfy(ParakeetRecognitionPolicy.hasRussianTextEvidence) else { return nil }
            let localized = heard.joined(separator: " ")
            if let agreed = BackchannelLanguage.agreedRussianText(isolated, corroboration: localized) { return agreed }
            let acousticKeys = RussianRecognition.words(localized)
            let core = RussianRecognition.words(isolated), wide = RussianRecognition.words(widePrimary)
            // A Russian-only model can spell a spoken product name in
            // Cyrillic. Require the full mixed sentence in the other two
            // models, and a local phonetic match at each glossary position.
            guard core.count == acousticKeys.count, core.contains(where: glossaryWords.contains),
                  wide.indices.filter({ wide[$0...].starts(with: core) }).count == 1,
                  core.indices.allSatisfy({ i in
                      if core[i] == acousticKeys[i] { return true }
                      guard glossaryWords.contains(core[i]), core[i].count >= 3,
                            let latin = acousticKeys[i].applyingTransform(.toLatin, reverse: false)?
                                .applyingTransform(.stripDiacritics, reverse: false) else { return false }
                      return SpokenVocabulary.distance(core[i], latin) <= 1
                  }) else { return "Неразборчиво" }
            return isolated
        }
    }

    func glossaryClause(for target: TranscriptSegment, vocabulary: @autoclosure () -> String) -> GlossaryClause? {
        guard let track = target.audioFile,
              let words = BackchannelLanguage.glossaryClauseWords(target.text, duration: target.end - target.start,
                  vocabulary: vocabulary()) else { return nil }
        let previous = endingAtOrBefore(target.start).prefix { $0.segment.end >= target.start - 5 }
            .first { $0.segment.audioFile == track }?.segment
        let next = startingAtOrAfter(target.end).prefix { $0.segment.start <= target.end + 5 }
            .first { $0.segment.audioFile == track }?.segment
        guard let previous, let next, [previous, next].allSatisfy({
            $0.independentRecognitionLanguage != false && BackchannelLanguage.isRussianContext($0.text)
        }), !byEnd[partition(byEnd) { $0.end <= target.start }...].contains(where: {
            $0.segment.id != target.id && $0.segment.audioFile == track && $0.segment.start < target.end
        }) else { return nil }
        return GlossaryClause(unprotectedWords: words.free, glossaryWords: words.glossary)
    }

    struct ShortReplyAnchor {
        let start: Double
        let end: Double
        fileprivate let preceding: [String]
        fileprivate let following: [String]

        // The isolated Russian recognizer must hear the reply itself. The
        // multilingual decoder must independently put it before the known
        // opening of the next turn, without a language or vocabulary prompt.
        func candidate(isolated: String, wide: String, language: String?) -> String? {
            let exact = RussianRecognition.words(isolated), heard = RussianRecognition.words(wide)
            guard language?.lowercased() == "russian", (1...3).contains(exact.count),
                  exact.allSatisfy({ TranscriptTerms.isCommonRussianWord($0) || AbbreviationFamilies.isRussianFunctionWord($0) }),
                  exact.contains(where: TranscriptTerms.isCommonRussianWord),
                  !following.starts(with: exact), heard.starts(with: exact),
                  heard.dropFirst(exact.count).starts(with: following.prefix(3)) else { return nil }
            let clean = isolated.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = clean.first, first.isLetter,
                  clean.dropLast().allSatisfy({ $0.isLetter || $0.isWhitespace || $0 == "," || $0 == "-" }),
                  clean.last?.isLetter == true || clean.last.map({ ".!?".contains($0) }) == true else { return nil }
            return first.uppercased() + clean.dropFirst() + (clean.last?.isLetter == true ? "." : "")
        }

        // The following voice alone could bias language detection. Listen
        // from the opposite direction too, ending before that voice starts.
        func confirmsPreceding(_ candidate: String, wide: String, language: String?) -> Bool {
            let heard = RussianRecognition.words(wide)
            let reply = RussianRecognition.words(candidate)
            guard language?.lowercased() == "russian", !reply.isEmpty,
                  heard.suffix(reply.count).elementsEqual(reply), !preceding.suffix(reply.count).elementsEqual(reply)
            else { return false }
            let tail = Array(heard.dropLast(reply.count).suffix(9))
            return zip(tail, tail.dropFirst()).contains { [$0, $1].elementsEqual(preceding.suffix(2)) }
        }
    }

    func shortReplyAnchor(for target: TranscriptSegment, vocabulary: String) -> ShortReplyAnchor? {
        let duration = target.end - target.start
        guard (0.2...3).contains(duration), let track = target.audioFile else { return nil }
        let incomplete = duration <= 1.5 && BackchannelLanguage.isIncompleteLatinReply(target.text, vocabulary: vocabulary)
        let disputed = target.independentRecognitionLanguage == false && BackchannelLanguage.isLatinSpeech(target.text)
            && BackchannelLanguage.russianSpelling(ofFiller: target.text) == nil
            && (BackchannelLanguage.shouldRecheckLexical(target.text, duration: duration, vocabulary: vocabulary)
                || BackchannelLanguage.shouldVerifyShortScript(target.text, duration: duration, vocabulary: vocabulary))
        guard incomplete || disputed else { return nil }
        let following = startingAtOrAfter(target.end).lazy.prefix { $0.segment.start <= target.end + 5 }
            .first { $0.segment.audioFile == track }?.segment
        guard let following, BackchannelLanguage.isRussianContext(following.text),
              following.independentRecognitionLanguage != false, following.start - target.end > 0.25,
              let previous = endingAtOrBefore(target.start).lazy.prefix(while: { $0.segment.end >= target.start - 20 })
                .first(where: { $0.segment.audioFile == track })?.segment,
              previous.independentRecognitionLanguage != false, BackchannelLanguage.isRussianContext(previous.text),
              target.start - previous.end > 0.35
              else { return nil }
        let source = RussianRecognition.words(target.text)
        let anchors = RussianRecognition.words(previous.text) + RussianRecognition.words(following.text)
        guard !anchors.contains(where: source.contains),
              !byStart.contains(where: { $0.segment.id != target.id && $0.segment.audioFile == track
                  && $0.segment.start < target.end && $0.segment.end > target.start }) else { return nil }
        return ShortReplyAnchor(start: max(previous.end - 6, previous.start), end: min(following.start + 5, following.end),
                              preceding: RussianRecognition.words(previous.text),
                              following: RussianRecognition.words(following.text))
    }

    func neighbors(around target: TranscriptSegment) -> Neighbors {
        let previous = endingAtOrBefore(target.start).lazy.prefix(while: { $0.segment.end >= target.start - 60 })
            .filter { $0.segment.id != target.id }
            .compactMap(\.tail)
            .prefix(5)
        let next = startingAtOrAfter(target.end).lazy.prefix(while: { $0.segment.start <= target.end + 45 })
            .filter { $0.segment.id != target.id }
            .compactMap(\.head)
            .prefix(4)
        return Neighbors(preceding: previous.reversed(), following: Array(next))
    }

    private static func hasMatchingSpeakerEmbedding(_ seg: TranscriptSegment, target: TranscriptSegment,
                                                    minSpeakerSimilarity: Float) -> Bool? {
        guard let a = seg.embedding, let b = target.embedding, !a.isEmpty, !b.isEmpty else { return nil }
        guard a.count == b.count else { return false }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        let denom = sqrt(na) * sqrt(nb)
        return denom > 1e-6 && (dot / denom) >= minSpeakerSimilarity
    }

    private static func isSameSpeakerCandidate(_ seg: TranscriptSegment, for target: TranscriptSegment,
                                               isMic: Bool, targetHasEmbedding: Bool,
                                               minSpeakerSimilarity: Float) -> Bool {
        if isMic {
            guard seg.speakerEvidenceIsMixed != true, target.speakerEvidenceIsMixed != true else { return false }
            let segHasEmbedding = seg.embedding.map { !$0.isEmpty } ?? false
            if segHasEmbedding || targetHasEmbedding {
                return hasMatchingSpeakerEmbedding(seg, target: target, minSpeakerSimilarity: minSpeakerSimilarity) ?? false
            }
            if seg.speaker == "Я" && target.speaker == "Я" { return true }
            return seg.speaker == target.speaker && !isAutomaticSpeakerName(seg.speaker) && seg.speaker != "Собеседник"
        }
        if let matched = hasMatchingSpeakerEmbedding(seg, target: target, minSpeakerSimilarity: minSpeakerSimilarity) {
            return matched
        }
        return seg.speaker == target.speaker && !isAutomaticSpeakerName(seg.speaker) && seg.speaker != "Собеседник"
    }

    private static func trailingRussianTail(from prior: TranscriptSegment, maxWords: Int) -> String? {
        let plain = withoutLiterals(prior.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = tokens(plain)
        guard words.count >= 4, isMostlyRussian(words) else { return nil }
        let startIdx = max(0, words.count - maxWords)
        let slice = String(plain[words[startIdx].range.lowerBound..<words[words.count - 1].range.upperBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return slice.isEmpty ? nil : slice
    }

    /// Precomputed per-track `(end, index)` index for `previousSameSpeakerTail`,
    /// reading live segment text and language mutations across Phase C1 jobs.
    struct PreviousSameSpeakerTailIndex {
        private let indicesByTrack: [String: [Int]]

        init(segments: [TranscriptSegment]) {
            var grouped: [String: [Int]] = [:]
            for idx in segments.indices {
                guard let track = segments[idx].audioFile else { continue }
                grouped[track, default: []].append(idx)
            }
            for track in grouped.keys {
                grouped[track]?.sort { lhs, rhs in
                    let leftEnd = segments[lhs].end, rightEnd = segments[rhs].end
                    if leftEnd != rightEnd { return leftEnd < rightEnd }
                    return lhs < rhs
                }
            }
            self.indicesByTrack = grouped
        }

        func tail(before target: TranscriptSegment, in segments: [TranscriptSegment],
                  maxGap: Double = 5.0, maxWords: Int = 16,
                  minSpeakerSimilarity: Float = 0.72) -> String? {
            guard let track = target.audioFile,
                  let trackIndices = indicesByTrack[track], !trackIndices.isEmpty else { return nil }
            let isMic = track.contains("-mic.")
            let targetHasEmbedding = target.embedding.map { !$0.isEmpty } ?? false
            let maxEnd = target.start + 0.05
            let minEnd = target.start - maxGap
            var lo = 0, hi = trackIndices.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if segments[trackIndices[mid]].end <= maxEnd {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            var bestIndex: Int?
            var bestEnd = -Double.infinity
            var pos = lo - 1
            while pos >= 0 {
                let idx = trackIndices[pos]
                let seg = segments[idx]
                if seg.end < minEnd - 1e-12 { break }
                if bestIndex != nil && seg.end < bestEnd { break }
                if seg.id != target.id,
                   target.start - seg.end <= maxGap,
                   seg.independentRecognitionLanguage != false,
                   RecognitionContext.isSameSpeakerCandidate(seg, for: target, isMic: isMic,
                       targetHasEmbedding: targetHasEmbedding, minSpeakerSimilarity: minSpeakerSimilarity) {
                    bestIndex = idx
                    bestEnd = seg.end
                }
                pos -= 1
            }
            guard let bestIndex else { return nil }
            return RecognitionContext.trailingRussianTail(from: segments[bestIndex], maxWords: maxWords)
        }
    }

    /// Brief trailing excerpt (12–16 words) of the immediately preceding turn
    /// by the same speaker within `maxGap` seconds for Phase C Qwen continuity.
    static func previousSameSpeakerTail(before target: TranscriptSegment, in segments: [TranscriptSegment],
                                        maxGap: Double = 5.0, maxWords: Int = 16,
                                        minSpeakerSimilarity: Float = 0.72) -> String? {
        guard let track = target.audioFile else { return nil }
        let isMic = track.contains("-mic.")
        let targetHasEmbedding = target.embedding.map { !$0.isEmpty } ?? false
        var bestPrior: TranscriptSegment?
        for seg in segments {
            guard seg.id != target.id, seg.audioFile == track,
                  seg.end <= target.start + 0.05, target.start - seg.end <= maxGap,
                  seg.independentRecognitionLanguage != false,
                  isSameSpeakerCandidate(seg, for: target, isMic: isMic,
                      targetHasEmbedding: targetHasEmbedding, minSpeakerSimilarity: minSpeakerSimilarity) else { continue }
            if let current = bestPrior {
                if current.end < seg.end { bestPrior = seg }
            } else {
                bestPrior = seg
            }
        }
        guard let prior = bestPrior else { return nil }
        return trailingRussianTail(from: prior, maxWords: maxWords)
    }

    private func nearbyTurns(for target: TranscriptSegment) -> [Turn] {
        let previous = endingAtOrBefore(target.start).lazy.prefix(while: { $0.segment.end >= target.start - 120 }).prefix(40)
        let next = startingAtOrAfter(target.end).lazy.prefix(while: { $0.segment.start <= target.end + 120 }).prefix(40)
        return (Array(previous) + Array(next)).filter { $0.segment.id != target.id && $0.segment.independentRecognitionLanguage != false }
    }

    private static func joinedInPhrase(_ first: Token, _ second: Token, in text: String) -> Bool {
        let separator = text[first.range.upperBound..<second.range.lowerBound]
        return !separator.isEmpty && separator.allSatisfy { $0.isWhitespace && !$0.isNewline }
    }

    private static func localPhrases(at index: Int, key: String, words: [Token], in text: String) -> Set<String> {
        var phrases = Set<String>()
        if index > 0, joinedInPhrase(words[index - 1], words[index], in: text) {
            phrases.insert(words[index - 1].key + " " + key)
        }
        if index + 1 < words.count, joinedInPhrase(words[index], words[index + 1], in: text) {
            phrases.insert(key + " " + words[index + 1].key)
        }
        return phrases
    }

    private static func wordPairs(in text: String) -> Set<String> {
        let words = tokens(text)
        let literals = TranscriptOrthography.literalRanges(in: text)
        return Set(zip(words, words.dropFirst()).compactMap { first, second in
            guard joinedInPhrase(first, second, in: text),
                  [first, second].allSatisfy({ isRussianWord($0.text) && $0.key.count >= 4 && !markers.contains($0.key) }),
                  !literals.contains(where: {
                      NSIntersectionRange($0, NSRange(first.range.lowerBound..<second.range.upperBound, in: text)).length > 0
                  }) else { return nil }
            return first.key + " " + second.key
        })
    }

    /// Count a phrase once per frozen turn, even when it repeats within that turn.
    func establishedPhrases(around target: TranscriptSegment) -> Set<String> {
        Self.establishedPhrases(in: nearbyTurns(for: target))
    }

    private static func establishedPhrases(in turns: [Turn], matching candidates: Set<String>? = nil) -> Set<String> {
        var seen = Set<String>(), repeated = Set<String>()
        var counted = Set<UUID>()
        for turn in turns where counted.insert(turn.segment.id).inserted {
            let phrases = candidates.map { turn.wordPairs.intersection($0) } ?? turn.wordPairs
            repeated.formUnion(seen.intersection(phrases))
            seen.formUnion(phrases)
        }
        return repeated
    }

    struct RecurringWord {
        fileprivate let original: String
        fileprivate let range: Range<String.Index>
        fileprivate let key: String
        fileprivate let left: [String]
        fileprivate let right: [String]
        fileprivate let requiredPhrases: Set<String>

        func confirmedText(language: String?, reread: String) -> String? {
            guard language?.lowercased() == "russian" else { return nil }
            let words = RecognitionContext.tokens(reread)
            let sites = RecognitionContext.matches(in: words, left: left, right: right, maximumWidth: 1)
            guard sites.count == 1, let site = sites.first, words[site.lowerBound].key == key,
                  RecognitionContext.safe(site, in: words, text: reread) else { return nil }
            if !requiredPhrases.isEmpty, requiredPhrases.isDisjoint(with:
                RecognitionContext.localPhrases(at: site.lowerBound, key: key, words: words, in: reread)) { return nil }
            return original.replacingCharacters(in: range, with: words[site.lowerBound].text)
        }
    }

    /// An unfamiliar word in running Russian can be a misspelling of a term
    /// used elsewhere. Locate a reread using the independent audio first.
    func recurringWord(for target: TranscriptSegment, independent: String, vocabulary: String) -> RecurringWord? {
        guard target.text != independent else { return nil }
        let source = Self.tokens(target.text), heard = Self.tokens(independent)
        guard source.count == heard.count, source.count >= 4, Self.isMostlyRussian(source) else { return nil }
        let changed = source.indices.filter { source[$0].key != heard[$0].key }
        guard (1...2).contains(changed.count) else { return nil }

        lazy var neighbors = nearbyTurns(for: target)
        lazy var lexicon = Self.terms(in: vocabulary)
        var result: RecurringWord?
        for index in changed {
            let old = source[index], new = heard[index], span = index..<(index + 1)
            guard old.text == old.text.lowercased(), Self.isRussianWord(old.text), Self.isRussianWord(new.text),
                  min(old.key.count, new.key.count) >= 5, abs(old.key.count - new.key.count) <= 2,
                  let distance = Self.phoneticDistance(old.key, new.key, term: new.key), distance <= 2,
                  let (left, right) = Self.anchors(around: span, in: source),
                  Self.matches(in: source, left: left, right: right, maximumWidth: 1) == [span],
                  changed.count == 1 || Self.matches(in: heard, left: left, right: right, maximumWidth: 1) == [span],
                  Self.safe(span, in: source, text: target.text), Self.safe(span, in: heard, text: independent)
            else { continue }

            var witnesses = Set<UUID>()
            for turn in neighbors where turn.exactMentions.contains(where: { $0.caseInsensitiveCompare(new.text) == .orderedSame }) {
                witnesses.insert(turn.segment.id)
                if witnesses.count == 2 { break }
            }
            guard witnesses.count == 2, Self.preservesTerms(source, span, text: target.text, lexicon: lexicon) else { continue }
            var requiredPhrases = Set<String>()
            if changed.count > 1 || TranscriptTerms.isCommonRussianWord(old.key) {
                // The recurring expression must also be a continuous phrase at
                // this exact site in both decodes, and again in the fresh reread.
                let proposed = Self.localPhrases(at: index, key: new.key, words: source, in: target.text)
                    .intersection(Self.localPhrases(at: index, key: new.key, words: heard, in: independent))
                guard !proposed.isEmpty else { continue }
                let existing = Self.localPhrases(at: index, key: old.key, words: source, in: target.text)
                let established = Self.establishedPhrases(in: neighbors, matching: proposed.union(existing))
                requiredPhrases = proposed.intersection(established)
                guard !requiredPhrases.isEmpty, established.isDisjoint(with: existing) else { continue }
            }
            guard result == nil else { return nil }
            result = RecurringWord(original: target.text, range: old.range, key: new.key, left: left, right: right,
                                   requiredPhrases: requiredPhrases)
        }
        return result
    }

    struct Continuation {
        let segment: TranscriptSegment
        let suffix: String
        fileprivate let unchangedPrefix: String

        func splice(_ revised: String) -> String? {
            guard revised.hasSuffix(suffix), revised.hasPrefix(unchangedPrefix) else { return nil }
            return String(revised.dropLast(suffix.count))
        }
    }

    /// A short, same-track continuation can supply the missing right anchor.
    /// The appended text is used for alignment and must survive any splice unchanged.
    func continuation(after target: TranscriptSegment) -> Continuation? {
        guard let track = target.audioFile,
              let next = startingAtOrAfter(target.end).lazy.prefix(while: { $0.segment.start <= target.end + 0.35 })
                .map(\.segment)
                .first(where: { $0.audioFile == track && $0.id != target.id }) else { return nil }
        let words = Self.tokens(next.text)
        guard words.count >= 3, Self.isMostlyRussian(Array(words.prefix(3))) else { return nil }
        let prefix = next.text[..<words[2].range.upperBound]
        guard prefix.count <= 90, !prefix.contains(where: \.isNewline),
              Self.withoutLiterals(String(prefix)) == prefix else { return nil }
        let source = Self.tokens(target.text)
        guard source.count >= 5 else { return nil }
        return Continuation(segment: next, suffix: " " + prefix,
                            unchangedPrefix: String(target.text[..<source[source.count - 3].range.lowerBound]))
    }

    func plan(for target: TranscriptSegment, independent: String?, vocabulary: String,
              spokenVocabulary: SpokenVocabulary, neighbors knownNeighbors: Neighbors? = nil,
              extraTerms: [String] = [], normalizedAcoustic: String? = nil) -> Retry? {
        let source = Self.withoutLiterals(target.text)
        let words = Self.tokens(source)
        guard words.count >= 4, Self.isMostlyRussian(words) else { return nil }
        let sourceFolded = source.lowercased().replacingOccurrences(of: "ё", with: "е")
        let rawAcoustic = Self.withoutLiterals(Self.acousticText(independent ?? ""))
        lazy var rawAcousticFolded = rawAcoustic.lowercased().replacingOccurrences(of: "ё", with: "е")
        lazy var rawAcousticWords = Self.tokens(rawAcoustic)
        let acoustic = normalizedAcoustic ?? spokenVocabulary.apply(to: rawAcoustic)
        let acousticFolded = acoustic.lowercased().replacingOccurrences(of: "ё", with: "е")
        let acousticWords = Self.tokens(acoustic)
        let shared = Set(words.map(\.key)).intersection(acousticWords.map(\.key))
        let observed = (words + acousticWords).filter { token in
            // Agreeing ordinary words are poor candidates for a speculative
            // retry. A mixed-script or Latin acronym can still encode a case.
            !shared.contains(token.key)
                || Self.isWrittenInitialism(token.text)
                || Self.isNumericAcronymCandidateToken(token.text)
        }
        let earlier = endingAtOrBefore(target.start).lazy.prefix(while: { $0.segment.end >= target.start - 300 })
        let later = startingAtOrAfter(target.end).lazy.prefix(while: { $0.segment.start <= target.end + 300 })
        func distance(_ segment: TranscriptSegment) -> Double {
            max(target.start - segment.end, segment.start - target.end)
        }
        let surrounding = (Array(earlier.prefix(40)) + Array(later.prefix(40))).filter { $0.segment.id != target.id }
        let entityContext = surrounding.filter { distance($0.segment) <= 120 }
        let nearbyContext45 = surrounding.filter { distance($0.segment) <= 45 }
        let targetWordTexts = Set(words.map(\.text))
        func surroundingMentionsContains(_ term: String) -> Bool {
            surrounding.contains { $0.exactMentionsSet.contains(term) }
        }
        let baseLexicon = Self.preparedLexicon(for: vocabulary)
        let meetingEstablished = meetingEstablishedCache.terms(
            for: baseLexicon,
            key: Data(vocabulary.utf8),
            turns: byStart
        )
        let extraEntries: [PreparedLexicon.Entry]
        if extraTerms.isEmpty {
            extraEntries = []
        } else {
            var seenLower = Set(baseLexicon.rawTerms.map { $0.lowercased() })
            extraEntries = extraTerms.compactMap { rawTerm in
                let trimmed = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seenLower.insert(trimmed.lowercased()).inserted else { return nil }
                return PreparedLexicon.makeEntry(trimmed)
            }
        }
        let allEntries = extraEntries.isEmpty ? baseLexicon.entries : (baseLexicon.entries + extraEntries)
        let nearMissMaxWidth: Int
        if extraEntries.isEmpty {
            nearMissMaxWidth = baseLexicon.nearMissMaxWidth
        } else {
            var maxW = baseLexicon.nearMissMaxWidth
            for entry in extraEntries where entry.isNearMissEligible {
                let clamped = max(1, min(3, entry.wordCount))
                maxW = max(maxW, clamped == 1 ? 2 : clamped)
            }
            nearMissMaxWidth = maxW
        }
        func isEstablished(_ entry: PreparedLexicon.Entry) -> Bool {
            meetingEstablished.contains(entry.term)
                || entityContext.contains { $0.establishes(entry) }
                || (entry.mightEstablish(inFolded: sourceFolded) && Self.establishesTerm(entry.term, in: source))
        }
        func isEstablishedNearby45s(_ entry: PreparedLexicon.Entry) -> Bool {
            nearbyContext45.contains { $0.establishes(entry) }
                || (entry.mightEstablish(inFolded: sourceFolded) && Self.establishesTerm(entry.term, in: source))
        }
        func establishedMentionsContains(_ term: String) -> Bool {
            meetingEstablished.contains(term) || targetWordTexts.contains(term) || surroundingMentionsContains(term)
        }
        // Agreement can hide a shared name error after a prompt-free primary
        // decode. Only a unique, anchored near-miss of an explicitly listed,
        // locally established name may schedule more audio; it is not evidence
        // that the glossary form was spoken.
        var sharedNames: [String: String] = [:]
        var sharedNearMisses: [String: Range<Int>] = [:]
        var sourceCandidatesBySpan: [Range<Int>: Set<String>] = [:]
        let targetWords = source == target.text ? words : Self.tokens(target.text)
        let acousticKeysSet = Set(acousticWords.map(\.key))
        let hasInteriorSharedRussianToken = targetWords.count >= 5 && targetWords[2..<(targetWords.count - 2)].contains {
            Self.isRussian($0) && $0.text.count >= 3 && acousticKeysSet.contains($0.key)
        }
        if hasInteriorSharedRussianToken {
            for entry in allEntries where entry.canBeSharedName && isEstablished(entry) {
                if let span = Self.sharedEstablishedNameSpan(in: target.text, source: targetWords,
                        corroboration: acoustic, acoustic: acousticWords, term: entry.term) {
                    sharedNames[entry.term] = targetWords[span.lowerBound].text
                }
            }
        }
        let sharedNameCounts = Dictionary(grouping: sharedNames, by: { $0.value.lowercased() })
        sharedNames = sharedNames.filter { sharedNameCounts[$0.value.lowercased()]?.count == 1 }

        // Detect rare user-glossary near-misses in O(W) by scanning only rare
        // non-dictionary spans once per utterance and matching bucketed skeletons.
        if nearMissMaxWidth > 0, !targetWords.isEmpty {
            let targetLiterals = TranscriptOrthography.literalRanges(in: target.text)
            let acousticLiterals = TranscriptOrthography.literalRanges(in: acoustic)
            var nearbyElidableTerms: Set<String> = []
            if !baseLexicon.elidedInitialismEntries.isEmpty || extraEntries.contains(where: \.isElidedInitialismEligible) {
                for entry in baseLexicon.elidedInitialismEntries where isEstablishedNearby45s(entry) {
                    nearbyElidableTerms.insert(entry.term)
                }
                for entry in extraEntries where entry.isElidedInitialismEligible && isEstablishedNearby45s(entry) {
                    nearbyElidableTerms.insert(entry.term)
                }
            }
            let hasNearbyElidableInitialisms = !nearbyElidableTerms.isEmpty
            var matchesByTerm: [String: [Range<Int>]] = [:]
            for start in targetWords.indices {
                for width in 1...min(nearMissMaxWidth, targetWords.count - start) {
                    let end = start + width
                    let span = start..<end
                    // Cheap dictionary filter BEFORE literal/regex/skeleton work.
                    let prevVowelKey: String?
                    let isNormalSingle: Bool
                    let canCheckElided: Bool
                    if width == 1 {
                        let key = targetWords[start].key
                        if hasNearbyElidableInitialisms, start > 0 {
                            let gap = target.text[targetWords[start - 1].range.upperBound..<targetWords[start].range.lowerBound]
                            if !gap.isEmpty, gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                               Self.endsWithRussianVowel(targetWords[start - 1].key) {
                                prevVowelKey = targetWords[start - 1].key
                            } else {
                                prevVowelKey = nil
                            }
                        } else {
                            prevVowelKey = nil
                        }
                        isNormalSingle = !TranscriptTerms.isCommonRussianWord(key)
                            && !AbbreviationFamilies.isRussianFunctionWord(key)
                            && !TranscriptTerms.isKnownEntityForm(key)
                        canCheckElided = hasNearbyElidableInitialisms
                            && prevVowelKey != nil
                            && !AbbreviationFamilies.isRussianFunctionWord(key)
                            && !TranscriptTerms.hasRussianSurnameEnding(key)
                            && targetWords[start].text.filter(\.isLetter).count >= 4
                            && targetWords[start].text != targetWords[start].text.uppercased()
                            && (!TranscriptTerms.isKnownEntityForm(key) || targetWords[start].text.first?.isUppercase == true)
                        guard isNormalSingle || canCheckElided else { continue }
                    } else {
                        prevVowelKey = nil
                        isNormalSingle = true
                        canCheckElided = false
                        guard span.contains(where: {
                            !TranscriptTerms.isCommonRussianWord(targetWords[$0].key)
                                && !AbbreviationFamilies.isRussianFunctionWord(targetWords[$0].key)
                        }) else { continue }
                    }
                    let spanRange = Self.range(in: targetWords, span)
                    let spanText = String(target.text[spanRange])
                    guard spanText.filter(\.isLetter).count >= 3 else { continue }
                    let before = target.text[..<spanRange.lowerBound].last
                    let after = target.text[spanRange.upperBound...].first
                    guard ![before, after].compactMap({ $0 }).contains(where: { "/\\_@".contains($0) }) else { continue }
                    guard Self.safe(span, in: targetWords, text: target.text, literals: targetLiterals) else { continue }
                    var anchorCache: (left: [String], right: [String], valid: Bool)?
                    if isNormalSingle, let skeletonsAndProtected = Self.nearMissSkeletonsIfNonProtected(for: spanText) {
                        let skeletons = skeletonsAndProtected.skeletons
                        let spanHasProtectedCommon = skeletonsAndProtected.hasProtectedCommon
                        let twoConsonantSkel = width == 1 ? Self.consonantSkeleton(spanText) : ""
                        let hasTwoConsonantCandidates = width == 1 && twoConsonantSkel.count == 2
                            && (!baseLexicon.twoConsonantEntries.isEmpty || !extraEntries.isEmpty)
                        if !skeletons.isEmpty || hasTwoConsonantCandidates {
                            var candidateEntries: [PreparedLexicon.Entry] = []
                            var seenBuckets: Set<Character> = []
                            for skel in skeletons {
                                if let bucket = Self.articulatoryBucketKey(skel), seenBuckets.insert(bucket).inserted {
                                    if let bucketEntries = baseLexicon.nearMissByFirstConsonant[bucket] {
                                        candidateEntries.append(contentsOf: bucketEntries)
                                    }
                                    for entry in extraEntries where entry.isNearMissEligible
                                        && entry.consonantSkeletons.contains(where: { Self.articulatoryBucketKey($0) == bucket }) {
                                        candidateEntries.append(entry)
                                    }
                                }
                            }
                            if hasTwoConsonantCandidates {
                                if let twoEntries = baseLexicon.twoConsonantEntries[twoConsonantSkel] {
                                    candidateEntries.append(contentsOf: twoEntries)
                                }
                                for entry in extraEntries where entry.twoConsonantSkeleton == twoConsonantSkel {
                                    candidateEntries.append(entry)
                                }
                            }
                            for entry in candidateEntries {
                                let twc = max(1, min(3, entry.wordCount))
                                let widthAllowed = twc == 1 ? (width == 1 || width == 2) : (width == 1 || width == twc)
                                guard widthAllowed else { continue }
                                if entry.requiresEstablishmentForNearMiss {
                                    guard !span.contains(where: {
                                              TranscriptTerms.isKnownEntityForm(targetWords[$0].key)
                                                  || TranscriptTerms.hasRussianSurnameEnding(targetWords[$0].key)
                                          }),
                                          (Self.phoneticDistance(spanText, entry.term, term: entry.term) ?? Int.max) <= 2,
                                          isEstablished(entry) else { continue }
                                } else {
                                    guard !entry.containsTerm.matches(in: source, foldedText: sourceFolded) else { continue }
                                }
                                let matchedSkeleton: Bool
                                if entry.twoConsonantSkeleton != nil {
                                    matchedSkeleton = width == 1 && Self.isTwoConsonantCyrillicNearMiss(spanText, term: entry.term)
                                } else {
                                    let pre = entry.consonantSkeletons
                                    var ok = false
                                    for termSkel in pre where !spanHasProtectedCommon {
                                        if skeletons.contains(where: { skel in
                                            Self.phoneticSkeletonMatches(
                                                skel,
                                                termSkeleton: termSkel,
                                                spanText: spanText,
                                                term: entry.term,
                                                termLetters: entry.termLetterCount,
                                                allowWiderDistance: false,
                                                requireNonCommon: false
                                            )
                                        }) {
                                            ok = true
                                            break
                                        }
                                    }
                                    matchedSkeleton = ok
                                }
                                guard matchedSkeleton,
                                      !span.contains(where: { Self.isTermForm(targetWords[$0].text, of: entry.term) }),
                                      !Self.isTermForm(spanText, of: entry.term),
                                      Self.isSpanCompatibleWithGlossaryTerm(
                                          spanText,
                                          term: entry.term,
                                          explicitInflectedTerms: baseLexicon.inflectedTerms,
                                          explicitCanonicalByForm: baseLexicon.canonicalByForm,
                                          decomposed: entry.termComponents
                                      ) else { continue }
                                sourceCandidatesBySpan[span, default: []].insert(entry.term)
                                if anchorCache == nil {
                                    if let (left, right) = Self.anchors(around: span, in: targetWords),
                                       left.count + right.count >= 3,
                                       Self.matches(in: targetWords, left: left, right: right) == [span] {
                                        anchorCache = (left, right, true)
                                    } else {
                                        anchorCache = ([], [], false)
                                    }
                                }
                                guard let anchors = anchorCache, anchors.valid else { continue }
                                if !acousticWords.isEmpty {
                                    let aligned = Self.matches(in: acousticWords, left: anchors.left, right: anchors.right)
                                    guard aligned.count == 1, let heardSpan = aligned.first,
                                          Self.safe(heardSpan, in: acousticWords, text: acoustic, literals: acousticLiterals) else { continue }
                                    let heardSpanText = String(acoustic[Self.range(in: acousticWords, heardSpan)])
                                    let heardMatches = Self.isGlossaryNearMissMatch(
                                        heardSpanText,
                                        term: entry.term,
                                        explicitInflectedTerms: baseLexicon.inflectedTerms,
                                        explicitCanonicalByForm: baseLexicon.canonicalByForm
                                    ) || (width == 1 && heardSpan.count == 2 && acousticWords[heardSpan.lowerBound].key == "и"
                                        && Self.isGlossaryNearMissMatch(
                                            acousticWords[heardSpan.lowerBound + 1].text,
                                            term: entry.term,
                                            explicitInflectedTerms: baseLexicon.inflectedTerms,
                                            explicitCanonicalByForm: baseLexicon.canonicalByForm
                                        ))
                                    guard heardMatches else { continue }
                                }
                                if !matchesByTerm[entry.term, default: []].contains(span) {
                                    matchesByTerm[entry.term, default: []].append(span)
                                }
                            }
                        }
                    }
                    if canCheckElided, let prevVowelKey {
                        let elidedBuckets = Self.elidedLookupBuckets(for: targetWords[start].key)
                        var elidedCandidates: [PreparedLexicon.Entry] = []
                        var seenElidedTerms: Set<String> = []
                        for bucket in elidedBuckets {
                            if let bucketEntries = baseLexicon.elidedInitialismByBucket[bucket] {
                                for entry in bucketEntries where nearbyElidableTerms.contains(entry.term)
                                    && seenElidedTerms.insert(entry.term).inserted {
                                    elidedCandidates.append(entry)
                                }
                            }
                        }
                        for entry in extraEntries where entry.isElidedInitialismEligible
                            && nearbyElidableTerms.contains(entry.term)
                            && seenElidedTerms.insert(entry.term).inserted {
                            elidedCandidates.append(entry)
                        }
                        let tokenKey = targetWords[start].key
                        let tokenIsCommonLowercase = TranscriptTerms.isCommonRussianWord(tokenKey)
                            && targetWords[start].text.first?.isUppercase != true
                        let tokenLetterCount = targetWords[start].text.filter(\.isLetter).count
                        for entry in elidedCandidates {
                            guard !Self.isTermForm(spanText, of: entry.term),
                                  Self.isElidedInitialismNearMissMatch(
                                      spanText,
                                      previousWordKey: prevVowelKey,
                                      profile: entry.elidedProfile,
                                      hasSpanDisagreement: !acousticWords.isEmpty
                                  ),
                                  Self.isSpanCompatibleWithGlossaryTerm(
                                      spanText,
                                      term: entry.term,
                                      explicitInflectedTerms: baseLexicon.inflectedTerms,
                                      explicitCanonicalByForm: baseLexicon.canonicalByForm,
                                      decomposed: entry.termComponents
                                  ) else { continue }
                            sourceCandidatesBySpan[span, default: []].insert(entry.term)
                            if anchorCache == nil {
                                if let (left, right) = Self.anchors(around: span, in: targetWords),
                                   left.count + right.count >= 3,
                                   Self.matches(in: targetWords, left: left, right: right) == [span] {
                                    anchorCache = (left, right, true)
                                } else {
                                    anchorCache = ([], [], false)
                                }
                            }
                            guard let anchors = anchorCache, anchors.valid else { continue }
                            if !acousticWords.isEmpty {
                                let aligned = Self.matches(in: acousticWords, left: anchors.left, right: anchors.right)
                                guard aligned.count == 1, let heardSpan = aligned.first,
                                      Self.safe(heardSpan, in: acousticWords, text: acoustic, literals: acousticLiterals) else { continue }
                                let heardSpanText = String(acoustic[Self.range(in: acousticWords, heardSpan)])
                                let heardKey = heardSpanText.lowercased().replacingOccurrences(of: "ё", with: "е")
                                let spanDisagrees = heardKey != tokenKey
                                if tokenIsCommonLowercase && tokenLetterCount < 5 && !spanDisagrees {
                                    continue
                                }
                                let heardMatches = Self.isTermForm(heardSpanText, of: entry.term)
                                    || Self.isElidedInitialismNearMissMatch(
                                        heardSpanText,
                                        previousWordKey: prevVowelKey,
                                        profile: entry.elidedProfile,
                                        allowLowercaseEntity: true,
                                        hasSpanDisagreement: spanDisagrees
                                    )
                                guard heardMatches else { continue }
                            }
                            if !matchesByTerm[entry.term, default: []].contains(span) {
                                matchesByTerm[entry.term, default: []].append(span)
                            }
                        }
                    }
                }
            }
            for (term, spans) in matchesByTerm where spans.count == 1 {
                sharedNearMisses[term] = spans[0]
            }
        }
        let nearMissCounts = Dictionary(grouping: sharedNearMisses, by: \.value)
        sharedNearMisses = sharedNearMisses.filter {
            nearMissCounts[$0.value]?.count == 1 && (sourceCandidatesBySpan[$0.value]?.count ?? 0) <= 1
        }
        let hasHyphen = source.contains { "-‐‑".contains($0) }
        let families = RecognitionVocabulary.abbreviationFamilies(for: vocabulary)

        // Recover 1-edit / dropped-letter typos of established Latin acronyms
        // (e.g. HRPP/HRP -> HRBP, RD -> RND, DAO -> DAU) via focused Qwen audio
        // confirmation. Unprompted first-pass acoustic evidence (GigaAM) within
        // the ±120s entity window can also establish an acronym that the primary
        // pass consistently misspelled (e.g. DAO when GigaAM heard «Дау» -> DAU).
        var acronymNearMisses: [String: Range<Int>] = [:]
        var acousticallyEstablishedAcronyms: Set<String> = []
        let candidateAcronymEntries = baseLexicon.establishedAcronymEntries
            + extraEntries.filter { $0.isLatinInitialism && $0.term.count >= 3 }
        if !candidateAcronymEntries.isEmpty && !targetWords.isEmpty {
            let targetLiterals = TranscriptOrthography.literalRanges(in: target.text)
            let vocabKey = Data(vocabulary.utf8)
            var activeAcronyms: [PreparedLexicon.Entry]?
            var acousticEstablishedSet: Set<String> = []
            var matchesByAcronym: [String: [Range<Int>]] = [:]
            var matchedTermsBySpan: [Range<Int>: Set<String>] = [:]
            for idx in targetWords.indices {
                let tokenText = targetWords[idx].text
                guard Self.isPotentialLatinAcronymNearMissToken(tokenText) else { continue }
                let span = idx..<(idx + 1)
                guard Self.safe(span, in: targetWords, text: target.text, literals: targetLiterals) else { continue }
                if activeAcronyms == nil {
                    var eligible: [PreparedLexicon.Entry] = []
                    for entry in candidateAcronymEntries {
                        if isEstablished(entry) {
                            eligible.append(entry)
                        } else if entry.containsTerm.matches(in: acoustic, foldedText: acousticFolded)
                            || entityContext.contains(where: { $0.establishesInIndependent(entry, using: spokenVocabulary, vocabKey: vocabKey) }) {
                            eligible.append(entry)
                            acousticEstablishedSet.insert(entry.term)
                        }
                    }
                    activeAcronyms = eligible
                }
                guard let establishedOrAcoustic = activeAcronyms, !establishedOrAcoustic.isEmpty else { break }
                for entry in establishedOrAcoustic where Self.isLatinAcronymNearMiss(tokenText, of: entry.term, families: families) {
                    matchedTermsBySpan[span, default: []].insert(entry.term)
                    guard let (left, right) = Self.anchors(around: span, in: targetWords),
                          left.count + right.count >= 2,
                          Self.matches(in: targetWords, left: left, right: right) == [span] else { continue }
                    matchesByAcronym[entry.term, default: []].append(span)
                }
            }
            for (term, spans) in matchesByAcronym {
                if let uniqueSpan = spans.first(where: { (matchedTermsBySpan[$0]?.count ?? 0) == 1 }) {
                    acronymNearMisses[term] = uniqueSpan
                    if acousticEstablishedSet.contains(term) {
                        acousticallyEstablishedAcronyms.insert(term)
                    }
                }
            }
        }

        // Acoustic-verified learned correction hints: trigger a focused audio
        // re-read whenever a previously bound ASR error reoccurs. Homonym hints
        // require the target term to be established in the meeting or acoustic disagreement.
        var learnedHintSourcesByTerm: [String: Set<String>] = [:]
        if spokenVocabulary.hasLearnedHints && !targetWords.isEmpty {
            let hits = spokenVocabulary.learnedHintHits(in: target.text)
            if !hits.isEmpty {
                let allEntriesByTerm = Dictionary(allEntries.map { ($0.term, $0) }, uniquingKeysWith: { first, _ in first })
                let targetLiterals = TranscriptOrthography.literalRanges(in: target.text)
                for hit in hits {
                    guard let entry = allEntriesByTerm[hit.target],
                          let hitRange = Range(hit.range, in: target.text) else { continue }
                    let matchingIndices = targetWords.indices.filter { targetWords[$0].range.overlaps(hitRange) }
                    guard let firstIdx = matchingIndices.first, let lastIdx = matchingIndices.last else { continue }
                    let span = firstIdx..<(lastIdx + 1)
                    guard Self.safe(span, in: targetWords, text: target.text, literals: targetLiterals),
                          let (left, right) = Self.anchors(around: span, in: targetWords),
                          left.count + right.count >= 2,
                          Self.matches(in: targetWords, left: left, right: right) == [span] else { continue }
                    let allowed: Bool
                    if hit.isNonLexical {
                        allowed = true
                    } else if isEstablished(entry) {
                        allowed = true
                    } else if !acousticWords.isEmpty {
                        let aligned = Self.matches(in: acousticWords, left: left, right: right)
                        if aligned.count == 1, let heardSpan = aligned.first {
                            allowed = acousticWords[heardSpan].map(\.key) != targetWords[span].map(\.key)
                        } else {
                            allowed = false
                        }
                    } else {
                        allowed = false
                    }
                    guard allowed else { continue }
                    let key = LearnedTermHints.normalizedKey(hit.observed)
                    learnedHintSourcesByTerm[hit.target, default: []].insert(key)
                    if let apos = hit.observed.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                        learnedHintSourcesByTerm[hit.target, default: []].insert(
                            LearnedTermHints.normalizedKey(String(hit.observed[..<apos]))
                        )
                    }
                }
            }
        }
        struct ObservedTokenPhonetics {
            let text: String
            let folded: String
            let tokenCount: Int
            let isFilteredCommon: Bool
            let scalarKeys: [[UInt32]]
        }
        let observedPhonetics: [ObservedTokenPhonetics] = observed.map { token in
            let tokCount = Self.tokens(token.text).count
            let foldedFirst = token.text.lowercased().replacingOccurrences(of: "ё", with: "е")
            let filteredCommon = TranscriptTerms.isCommonRussianWord(foldedFirst)
                || AbbreviationFamilies.isRussianFunctionWord(foldedFirst)
                || TranscriptTerms.isKnownEntityForm(foldedFirst)
            let keys = Self.phoneticKeys(token.text, term: "").map(Self.scalarArray)
            return ObservedTokenPhonetics(text: token.text, folded: foldedFirst, tokenCount: tokCount, isFilteredCommon: filteredCommon, scalarKeys: keys)
        }
        var observedFirstScalars: Set<UInt32> = []
        for obs in observedPhonetics {
            for k in obs.scalarKeys where k.count >= 4 {
                observedFirstScalars.insert(k[0])
            }
        }
        var selected: [(term: String, forms: [String], established: Bool, strength: Int)] = []
        var endingSites: [String: String] = [:]
        for entry in allEntries {
            let term = entry.term
            let normalizedHeard = entry.containsTerm.matches(in: acoustic, foldedText: acousticFolded)
            let heard: Bool
            if normalizedHeard, !rawAcoustic.isEmpty, entry.termComponents.isMultiComponent,
               !entry.containsTerm.matches(in: rawAcoustic, foldedText: rawAcousticFolded) {
                heard = Self.rawAcousticConfirmsAddedComponents(
                    for: term,
                    in: rawAcoustic,
                    words: rawAcousticWords,
                    explicitInflectedTerms: baseLexicon.inflectedTerms,
                    explicitCanonicalByForm: baseLexicon.canonicalByForm
                )
            } else {
                heard = normalizedHeard
            }
            let missing = heard && (!entry.containsTerm.matches(in: source, foldedText: sourceFolded)
                || Self.occurrenceCount(of: term, width: entry.wordCount, in: acoustic, words: acousticWords)
                    > Self.occurrenceCount(of: term, width: entry.wordCount, in: source, words: words))
            let hasTruncatedHyphenatedEnding = hasHyphen && independent != nil && entry.isLatinInitialism
                && words.indices.dropLast().contains { idx in
                    words[idx].text == term
                        && (1...2).contains(words[idx + 1].text.count)
                        && words[idx + 1].text.allSatisfy(\.isLowercase)
                        && Self.isRussianWord(words[idx + 1].text)
                        && AbbreviationFamilies.ending(words[idx + 1].text, numeric: false) == nil
                        && source[words[idx].range.upperBound..<words[idx + 1].range.lowerBound].count == 1
                        && source[words[idx].range.upperBound..<words[idx + 1].range.lowerBound].allSatisfy(AbbreviationFamilies.hyphens.contains)
                }
            let fused = (hasHyphen && independent != nil && !heard
                && source.range(of: NSRegularExpression.escapedPattern(for: term) + "[-‐‑][а-яё]+",
                                options: [.regularExpression, .caseInsensitive]) != nil)
                || hasTruncatedHyphenatedEnding
            let hasNearMiss = sharedNearMisses[term] != nil
            let hasAcronymNearMiss = acronymNearMisses[term] != nil
            let hasLearnedHint = learnedHintSourcesByTerm[term] != nil
            let forms = entry.hintForms
            guard missing || fused || hasNearMiss || hasAcronymNearMiss || hasLearnedHint || !forms.isEmpty else { continue }
            var cachedEstablished: Bool?
            func resolvedEstablished() -> Bool {
                if let cachedEstablished { return cachedEstablished }
                let value = isEstablished(entry)
                cachedEstablished = value
                return value
            }
            let near: [(String, Int)]
            let canSkipObservedForms = !entry.hasNumericForms
                && (observedPhonetics.isEmpty || entry.hintFirstScalars.isDisjoint(with: observedFirstScalars))
            if forms.isEmpty || (canSkipObservedForms && sharedNames[term] == nil) {
                near = []
            } else {
                var termFormCache: [String: Bool]?
                var compatibilityCache: [String: Bool]?
                var pairs: [(String, Int)]?
                let maxTokens = entry.isLatinInitialism ? 2 : 1
                let maximumDistance = (entry.hasNumericForms || entry.isLatinInitialism) ? 3 : 2
                func isNonTerm(_ token: ObservedTokenPhonetics) -> Bool {
                    if !entry.hasNumericForms && token.tokenCount < entry.wordCount { return true }
                    if entry.hasEstablishPrecheck && !entry.mightEstablish(inFolded: token.folded) { return true }
                    if let cached = termFormCache?[token.text] { return cached }
                    let nonTerm = !Self.isTermForm(token.text, of: term)
                    if termFormCache == nil { termFormCache = [:] }
                    termFormCache?[token.text] = nonTerm
                    return nonTerm
                }
                for (formIndex, form) in forms.enumerated() {
                    var bestScore: Int?
                    let formScalarKeys = !entry.hasNumericForms && formIndex < entry.hintPhoneticScalars.count
                        ? entry.hintPhoneticScalars[formIndex] : []
                    for token in observedPhonetics {
                        let score: Int
                        if entry.hasNumericForms {
                            guard let s = Self.phoneticScore(token.text, form, term: term) else { continue }
                            score = s
                        } else {
                            guard (1...maxTokens).contains(token.tokenCount) else { continue }
                            if !entry.isLatinInitialism && entry.isLatinPlainWord && token.isFilteredCommon { continue }
                            let tokKeys = token.text == term
                                ? Self.phoneticKeys(token.text, term: term).map(Self.scalarArray)
                                : token.scalarKeys
                            var minDist: Int?
                            for a in tokKeys where a.count >= 4 {
                                let aFirst = a[0]
                                let aCount = a.count
                                for b in formScalarKeys where b.count >= 4 && b[0] == aFirst && abs(aCount - b.count) <= maximumDistance {
                                    let d = Self.scalarEditDistance(a, b, maxDist: maximumDistance)
                                    if d <= maximumDistance {
                                        minDist = minDist.map { min($0, d) } ?? d
                                    }
                                }
                            }
                            guard let s = minDist else { continue }
                            score = s
                        }
                        guard isNonTerm(token) else { continue }
                        let ok: Bool
                        if let cached = compatibilityCache?[token.text] {
                            ok = cached
                        } else {
                            ok = Self.isSpanCompatibleWithGlossaryTerm(
                                token.text,
                                term: term,
                                explicitInflectedTerms: baseLexicon.inflectedTerms,
                                explicitCanonicalByForm: baseLexicon.canonicalByForm,
                                decomposed: entry.termComponents
                            )
                            if compatibilityCache == nil { compatibilityCache = [:] }
                            compatibilityCache?[token.text] = ok
                        }
                        if ok {
                            bestScore = bestScore.map { min($0, score) } ?? score
                        }
                    }
                    if let shared = sharedNames[term], let score = Self.phoneticScore(shared, form, term: term) {
                        bestScore = bestScore.map { min($0, score) } ?? score
                    }
                    if let bestScore {
                        if pairs == nil { pairs = [] }
                        pairs?.append((form, bestScore))
                    }
                }
                near = pairs?.sorted { $0.1 < $1.1 } ?? []
            }
            let endingSite = entry.isLatinInitialism ? words.first {
                Self.endingStem($0.text) == term && ($0.text == term + "М" || surroundingMentionsContains(term))
            } : nil
            if let endingSite { endingSites[endingSite.text] = term }
            let numericConflict = entry.hasNumericForms && resolvedEstablished() && words.contains { token in
                forms.contains { Self.numericEndingConflict(token.text, form: $0, term: term) }
            }
            let phoneticBoundary = entry.isLatinInitialism && establishedMentionsContains(term)
                && !Self.phoneticBoundarySites(in: source, corroboration: acoustic, term: term).isEmpty
            let compatible = near.filter { form, score in
                score == 0
                    || resolvedEstablished()
                    || (entry.hasNumericForms && words.contains { Self.isBareNumericStem($0.text, form: form, term: term) }
                        && acousticWords.contains { Self.hearsNumericPrefix($0.text, form: form, term: term) })
                    || (entry.hasNumericForms && score <= 1 && AbbreviationFamilies.isBase(term) && words.contains { token in
                        !Self.isTermForm(token.text, of: term)
                            && !families.isExplicit(token.text)
                            && !families.isExplicit(String(token.text.prefix(while: { $0 != "'" && $0 != "’" })))
                            && AbbreviationFamilies.isNumericAcronymNearMiss(
                                token.text, of: AbbreviationFamilies.Form(base: term, ending: ""), allowEndingMismatch: true)
                    })
            }.prefix(2).map(\.0)
            guard missing || fused || hasNearMiss || hasAcronymNearMiss || hasLearnedHint || !compatible.isEmpty || endingSite != nil || numericConflict || phoneticBoundary else { continue }
            let established = resolvedEstablished() || acousticallyEstablishedAcronyms.contains(term)
            var hints = compatible
            if numericConflict {
                hints += forms.filter { form in words.contains { Self.numericEndingConflict($0.text, form: form, term: term) } }
            }
            if endingSite != nil { hints.append(term + "'ем") }
            selected.append((term, hints, established, (missing ? 4 : 0) + (hasLearnedHint ? 3 : 0) + (established ? 2 : 0) + (hasAcronymNearMiss ? 2 : 0) + (fused || hasNearMiss ? 1 : 0)))
        }
        let focused = selected.sorted { $0.strength > $1.strength }.prefix(4)
        guard !focused.isEmpty else { return nil }
        let neighbors = knownNeighbors ?? neighbors(around: target)
        var inserted = Set<String>()
        let hints = focused.flatMap { [$0.term] + $0.forms }.filter { inserted.insert($0).inserted }.joined(separator: ", ")
        let context = [hints, neighbors.preceding.joined(separator: "\n"), neighbors.following.joined(separator: "\n")]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let endingTerms = Set(endingSites.values).intersection(focused.map(\.term))
        var competingEndings = Set<String>()
        if !endingTerms.isEmpty {
            endingSites = endingSites.filter { endingTerms.contains($0.value) && surroundingMentionsContains($0.value) }
            competingEndings = Self.initialismSpellings(surrounding.map { $0.segment.text } + baseLexicon.rawTerms + extraEntries.map(\.term))
        }
        let decodingTerms = Self.preparedLexicon(for: spokenVocabulary.decodingVocabulary).termSet
        let explicitNumeric = Set(focused.map(\.term).filter {
            decodingTerms.contains($0) && RecognitionVocabulary.numericForms(for: $0) != nil
        })
        let phoneticTermsValue = Set(focused.map(\.term).filter { establishedMentionsContains($0) })
        let focusedTermSet = Set(focused.map(\.term))
        let focusedLearnedHints = learnedHintSourcesByTerm.filter { focusedTermSet.contains($0.key) }
        return Retry(hints: hints, context: context, terms: focused.map(\.term),
                     established: Set(focused.filter(\.established).map(\.term)),
                     phoneticTerms: phoneticTermsValue, neighbors: neighbors,
                     endingSites: endingSites, competingEndings: competingEndings,
                     sharedNameTerms: Set(sharedNames.keys).intersection(focusedTermSet),
                     glossaryNearMissTerms: Set(sharedNearMisses.keys).intersection(focusedTermSet),
                     acronymNearMissTerms: Set(acronymNearMisses.keys).intersection(focusedTermSet),
                     learnedHintTerms: Set(focusedLearnedHints.keys),
                     learnedHintSourcesByTerm: focusedLearnedHints,
                     explicitNumericTerms: explicitNumeric,
                     explicitInflectedTerms: baseLexicon.inflectedTerms,
                     explicitCanonicalByForm: baseLexicon.canonicalByForm)
    }

    private static func canBeSharedName(_ term: String) -> Bool {
        term.count >= 5 && term == term.capitalized && isRussianWord(term)
    }

    private static func sharedEstablishedNameSpan(in original: String, source: [Token], corroboration: String,
                                                  acoustic: [Token], term: String) -> Range<Int>? {
        guard canBeSharedName(term) else { return nil }
        let forms = hintForms(for: term)
        let candidates = source.indices.filter { index in
            let token = source[index], span = index..<(index + 1)
            guard !isTermForm(token.text, of: term), isRussian(token),
                  safe(span, in: source, text: original),
                  forms.contains(where: { (phoneticScore(token.text, $0, term: term) ?? Int.max) <= 1 }),
                  let (left, right) = anchors(around: span, in: source),
                  left.count == 2, right.count == 2,
                  matches(in: source, left: left, right: right) == [span] else { return false }
            // Bare paths/handles must not become speculative name candidates.
            let before = original[..<token.range.lowerBound].last
            let after = original[token.range.upperBound...].first
            guard ![before, after].compactMap({ $0 }).contains(where: { "/\\_@".contains($0) }) else { return false }
            let matches = matches(in: acoustic, left: left, right: right)
            guard matches.count == 1, let heard = matches.first, heard.count == 1,
                  acoustic[heard.lowerBound].key == token.key,
                  safe(heard, in: acoustic, text: corroboration) else { return false }
            return true
        }
        guard candidates.count == 1, let index = candidates.first else { return nil }
        return index..<(index + 1)
    }

    private static func isGlossaryNearMissEligible(_ term: String) -> Bool {
        let letters = term.filter(\.isLetter)
        guard letters.count >= 4, !AbbreviationFamilies.isBase(term) else { return false }
        let folded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
        return !TranscriptTerms.isCommonRussianWord(folded)
            && !TranscriptTerms.isKnownEntityForm(folded)
            && !AbbreviationFamilies.isRussianFunctionWord(folded)
    }

    private static let elidableInitialismFirstConsonants: [Character: String] = [
        "L": "л", "Л": "л",
        "M": "м", "М": "м",
        "N": "н", "Н": "н",
        "F": "ф", "Ф": "ф",
        "R": "р", "Р": "р",
        "S": "с", "С": "с"
    ]

    private static let elidedInitialismLetterReadings: [Character: [String]] = [
        "A": ["эй"], "B": ["би", "бэ"], "C": ["си", "цэ"], "D": ["ди", "дэ"], "E": ["и"],
        "F": ["эф"], "G": ["джи", "гэ"], "H": ["эйч", "аш"], "I": ["ай"], "J": ["джей"],
        "K": ["кей", "ка"], "L": ["эл"], "M": ["эм"], "N": ["эн"], "O": ["оу", "о"],
        "P": ["пи", "пэ"], "Q": ["кью", "ку"], "R": ["эр", "ар"], "S": ["эс"], "T": ["ти", "тэ"],
        "U": ["ю", "у"], "V": ["ви", "вэ"], "W": ["даблъю", "вэ"], "X": ["икс"], "Y": ["вай"], "Z": ["зет", "зэ"],
        "А": ["а"], "Б": ["бэ"], "В": ["вэ"], "Г": ["гэ"], "Д": ["дэ"], "Е": ["е"], "Ё": ["е"],
        "Ж": ["жэ"], "З": ["зэ"], "И": ["и"], "Й": ["и"], "К": ["ка"], "Л": ["эл"], "М": ["эм"],
        "Н": ["эн"], "О": ["о"], "П": ["пэ"], "Р": ["эр"], "С": ["эс"], "Т": ["тэ"], "У": ["у"],
        "Ф": ["эф"], "Х": ["ха"], "Ц": ["цэ"], "Ч": ["че"], "Ш": ["ша"], "Щ": ["ща"], "Э": ["э"],
        "Ю": ["ю"], "Я": ["я"]
    ]

    private static func voicingFoldedConsonantSkeleton(_ raw: String) -> String {
        let base = consonantSkeleton(raw)
        let fold: [Character: Character] = ["б": "п", "г": "к", "д": "т", "з": "с", "в": "ф", "ж": "ш"]
        var result = ""
        result.reserveCapacity(base.count)
        for ch in base {
            let norm = fold[ch] ?? ch
            if result.last != norm { result.append(norm) }
        }
        return result
    }

    private static func endsWithRussianVowel(_ key: String) -> Bool {
        guard let last = key.last else { return false }
        return "аеиоуыэюя".contains(last)
    }

    static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }

    private static func computeElidedInitialismProfile(for term: String) -> ElidedInitialismProfile {
        guard (3...4).contains(term.count),
              term.allSatisfy(\.isLetter),
              term == term.uppercased(),
              let firstChar = term.first,
              let firstConsonant = elidableInitialismFirstConsonants[firstChar] else {
            return ElidedInitialismProfile(term: term, isEligible: false, skeletons: [], phoneticKeys: [])
        }
        let isLatin = isLatinInitialism(term)
        if !isLatin {
            guard !term.contains(where: { $0.isASCII }) else {
                return ElidedInitialismProfile(term: term, isEligible: false, skeletons: [], phoneticKeys: [])
            }
            let folded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            guard !TranscriptTerms.isCommonRussianWord(folded),
                  !TranscriptTerms.isKnownEntityForm(folded),
                  !AbbreviationFamilies.isRussianFunctionWord(folded) else {
                return ElidedInitialismProfile(term: term, isEligible: false, skeletons: [], phoneticKeys: [])
            }
        }
        var tailCombos = [""]
        for ch in term.dropFirst() {
            guard let choices = elidedInitialismLetterReadings[ch] else {
                return ElidedInitialismProfile(term: term, isEligible: false, skeletons: [], phoneticKeys: [])
            }
            var next: [String] = []
            for prefix in tailCombos {
                for choice in choices {
                    next.append(prefix + choice)
                    if next.count >= 8 { break }
                }
                if next.count >= 8 { break }
            }
            tailCombos = next
        }
        var forms: [String] = []
        for tail in tailCombos {
            forms.append(firstConsonant + tail)
            forms.append(tail)
        }
        var seenSkeletons: Set<String> = []
        var skeletons: [String] = []
        var seenKeys: Set<String> = []
        var phoneticKeyArrays: [[UInt32]] = []
        func collapseAdjacentDuplicateVowels(_ key: String) -> String {
            var out = ""
            out.reserveCapacity(key.count)
            var prev: Character?
            for ch in key {
                if "аиу".contains(ch), ch == prev { continue }
                out.append(ch)
                prev = ch
            }
            return out
        }
        for form in forms {
            let skel = voicingFoldedConsonantSkeleton(form)
            guard skel.count >= 2 else { continue }
            if seenSkeletons.insert(skel).inserted {
                skeletons.append(skel)
            }
            for rawKey in phoneticKeys(form, term: "") {
                for key in [rawKey, collapseAdjacentDuplicateVowels(rawKey)]
                where key.count >= 3 && seenKeys.insert(key).inserted {
                    phoneticKeyArrays.append(scalarArray(key))
                }
            }
        }
        return ElidedInitialismProfile(
            term: term,
            isEligible: !skeletons.isEmpty && !phoneticKeyArrays.isEmpty,
            skeletons: skeletons,
            phoneticKeys: phoneticKeyArrays
        )
    }

    private static func elidedLookupBuckets(for key: String) -> [Character] {
        var candidates = [key]
        for ending in nearMissCaseEndings where key.hasSuffix(ending) && key.count >= ending.count + 3 {
            candidates.append(String(key.dropLast(ending.count)))
        }
        var seen: Set<Character> = []
        var buckets: [Character] = []
        for candidate in candidates {
            let skel = voicingFoldedConsonantSkeleton(candidate)
            if skel.count >= 2, let bucket = articulatoryBucketKey(skel), seen.insert(bucket).inserted {
                buckets.append(bucket)
            }
        }
        return buckets
    }

    private static func isElidedInitialismNearMissMatch(
        _ spanText: String,
        previousWordKey: String?,
        profile: ElidedInitialismProfile,
        allowLowercaseEntity: Bool = false,
        hasSpanDisagreement: Bool = false
    ) -> Bool {
        guard profile.isEligible,
              let previousWordKey,
              endsWithRussianVowel(previousWordKey) else { return false }
        let spanWords = tokens(spanText)
        guard spanWords.count == 1 else { return false }
        let tok = spanWords[0]
        let key = tok.key
        let letterCount = tok.text.filter(\.isLetter).count
        guard letterCount >= 4,
              tok.text != tok.text.uppercased(),
              !AbbreviationFamilies.isRussianFunctionWord(key),
              !TranscriptTerms.hasRussianSurnameEnding(key),
              !isTermForm(tok.text, of: profile.term) else { return false }
        let isEntity = TranscriptTerms.isKnownEntityForm(key)
        let isCommon = TranscriptTerms.isCommonRussianWord(key)
        if isEntity && !allowLowercaseEntity {
            guard tok.text.first?.isUppercase == true else { return false }
        }
        if isCommon && tok.text.first?.isUppercase != true && !hasSpanDisagreement && letterCount < 5 {
            return false
        }
        var candidates = [key]
        for ending in nearMissCaseEndings where key.hasSuffix(ending) && key.count >= ending.count + 3 {
            candidates.append(String(key.dropLast(ending.count)))
        }
        for candidate in candidates {
            let candSkel = voicingFoldedConsonantSkeleton(candidate)
            guard candSkel.count >= 2, let candBucket = articulatoryBucketKey(candSkel) else { continue }
            let candKeys = phoneticKeys(candidate, term: "").map(scalarArray)
            for termSkel in profile.skeletons where articulatoryBucketKey(termSkel) == candBucket {
                let skelDist = editDistance(candSkel, termSkel)
                if isCommon {
                    guard skelDist == 0 else { continue }
                } else {
                    guard skelDist <= 1 else { continue }
                    if termSkel.count == 2, !isSubsequence(termSkel, of: candSkel) {
                        continue
                    }
                }
                let maxPhoneticDist = isCommon ? 1 : 2
                for ck in candKeys where ck.count >= 3 {
                    for tk in profile.phoneticKeys where tk[0] == ck[0] {
                        if scalarEditDistance(ck, tk, maxDist: maxPhoneticDist) <= maxPhoneticDist {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    private static let nearMissCaseEndings = [
        "ами", "ями", "ам", "ах", "ям", "ях", "ою", "ею", "ой", "ей", "ов", "ом", "ем", "а", "у", "е", "ы", "и", "ю"
    ]
    private static let leadingYBeforeConsonant = try! NSRegularExpression(pattern: #"(?<![a-z])y(?=[bcdfghjklmnpqrstvwxz])"#)

    static func consonantSkeleton(_ raw: String) -> String {
        var value = raw.lowercased().replacingOccurrences(of: "ё", with: "е")
        if value.utf8.contains(where: { (97...122).contains($0) }) {
            value = leadingYBeforeConsonant.stringByReplacingMatches(
                in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "в"
            )
            for (from, to) in [("tion", "шн"), ("sh", "ш"), ("ch", "ч"), ("ph", "ф"), ("th", "т"), ("wh", "в"),
                               ("qu", "кв"), ("ck", "к"), ("dge", "дж"), ("ge", "дж"), ("j", "дж"),
                               ("ce", "се"), ("ci", "си"), ("cy", "си"), ("x", "кс")] {
                value = value.replacingOccurrences(of: from, with: to)
            }
            let letters = Dictionary(uniqueKeysWithValues: zip(Array("abcdefghijklmnopqrstuvwyz"), Array("абкдефгхийклмнопкрстуввиз")))
            value = value.map { String(letters[$0] ?? $0) }.joined()
        }
        value = value.replacingOccurrences(of: "ц", with: "тс")
        var result = ""
        for ch in value where ch.isLetter {
            if "аеёиоуыэюяьъй".contains(ch) { continue }
            let norm: Character = ch == "з" ? "с" : ch
            if result.last != norm { result.append(norm) }
        }
        return result.replacingOccurrences(of: "нтс", with: "нс")
    }

    private static func termNearMissSkeletons(for term: String) -> [String] {
        let primary = consonantSkeleton(term)
        guard primary.count >= 3 else { return [] }
        var skeletons = [primary]
        let lower = term.lowercased()
        if lower.hasPrefix("y"), let second = lower.dropFirst().first,
           "bcdfghjklmnpqrstvwxz".contains(second), primary.first == "в" {
            let vowelY = String(primary.dropFirst())
            if vowelY.count >= 4 { skeletons.append(vowelY) }
        }
        return skeletons
    }

    private static func spokenInitialismSkeleton(_ term: String) -> String {
        guard isLatinInitialism(term), term.count >= 3 else { return "" }
        let spoken = term.compactMap { initialismSounds[$0]?.first }.joined()
        return consonantSkeleton(spoken)
    }

    static func articulatoryBucketKey(_ skeleton: String) -> Character? {
        guard let first = skeleton.first else { return nil }
        return RussianLexicon.articulatoryConsonantSkeleton(String(first)).first ?? first
    }

    private static func nearMissSkeletonsIfNonProtected(for spanText: String) -> (skeletons: [String], hasProtectedCommon: Bool)? {
        let skels = nearMissSkeletons(for: spanText)
        let twoSkel = consonantSkeleton(spanText)
        guard !skels.isEmpty || twoSkel.count == 2 else { return nil }
        return (skels, hasProtectedCommonSpan(spanText))
    }

    static func nearMissSkeletons(for text: String) -> [String] {
        var candidates = [text]
        let lower = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        for ending in nearMissCaseEndings where lower.hasSuffix(ending) && lower.count >= ending.count + 3 {
            candidates.append(String(lower.dropLast(ending.count)))
        }
        var seen: Set<String> = []
        var skeletons: [String] = []
        for candidate in candidates {
            for form in [candidate, SpokenVocabulary.expandSpokenCyrillicInitialisms(in: candidate, allowSingleToken: true)] {
                let skel = consonantSkeleton(form)
                if skel.count >= 3, seen.insert(skel).inserted {
                    skeletons.append(skel)
                }
            }
        }
        // Hyphenated or mixed-case Latin ASR splits (e.g. Deep-C -> дипси -> дпс,
        // D-PC -> диписи -> дпс) pronounce letter names like C as «си» rather than «к».
        if text.contains(where: { "-‐‑".contains($0) })
            || text.dropFirst().contains(where: { ("A"..."Z").contains($0) }) {
            let hasLatin = text.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
            if hasLatin {
                for variant in SpokenVocabulary.phoneticVariants(for: text).prefix(4) {
                    let skel = consonantSkeleton(variant)
                    if skel.count >= 3, seen.insert(skel).inserted {
                        skeletons.append(skel)
                    }
                }
            }
        }
        return skeletons
    }

    private static func articulatorySkeleton(_ skel: String) -> String {
        var folded = String(skel.map { ch -> Character in
            switch ch {
            case "б", "в": return "Б"
            case "р", "л": return "Л"
            default: return ch
            }
        })
        folded = folded.replacingOccurrences(of: "ЛдБ", with: "ЛБ")
        folded = folded.replacingOccurrences(of: "тЛ", with: "КЛ")
        folded = folded.replacingOccurrences(of: "кЛ", with: "КЛ")
        return folded
    }

    private static func hasProtectedCommonSpan(_ spanText: String) -> Bool {
        let spanTokens = tokens(spanText)
        guard !spanTokens.isEmpty else { return true }
        if spanTokens.count == 1 {
            let key = spanTokens[0].key
            return TranscriptTerms.isCommonRussianWord(key)
                || TranscriptTerms.isKnownEntityForm(key)
                || AbbreviationFamilies.isRussianFunctionWord(key)
        }
        let hasNonCommon = spanTokens.contains {
            !TranscriptTerms.isCommonRussianWord($0.key) && !AbbreviationFamilies.isRussianFunctionWord($0.key)
        }
        let allCommonOrEntity = spanTokens.allSatisfy {
            TranscriptTerms.isCommonRussianWord($0.key)
                || TranscriptTerms.isKnownEntityForm($0.key)
                || AbbreviationFamilies.isRussianFunctionWord($0.key)
        }
        return !hasNonCommon || allCommonOrEntity
    }

    typealias ExplicitFormIndex = (inflectedTerms: Set<String>, canonicalByForm: [String: Set<String>])

    static func explicitFormIndex(for terms: [String]) -> ExplicitFormIndex {
        var inflected: Set<String> = []
        var byForm: [String: Set<String>] = [:]
        for rawTerm in terms {
            let foldedTerm = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "ё", with: "е")
                .replacingOccurrences(of: "’", with: "'")
            guard !foldedTerm.isEmpty else { continue }
            inflected.insert(foldedTerm)
            byForm[foldedTerm, default: []].insert(foldedTerm)
            for form in RecognitionVocabulary.cyrillicInflectedForms(for: rawTerm) {
                inflected.insert(form)
                byForm[form, default: []].insert(foldedTerm)
            }
        }
        return (inflected, byForm)
    }

    private static let splitCyrillicFunctionParts: Set<String> = ["с", "в", "к", "у", "о", "и", "а"]

    static func isSpanCompatibleWithGlossaryTerm(
        _ spanText: String,
        term: String,
        explicitInflectedTerms: Set<String> = [],
        explicitCanonicalByForm: [String: Set<String>] = [:],
        decomposed precomputed: TermComponents? = nil
    ) -> Bool {
        let spanWords = tokens(spanText)
        guard !spanWords.isEmpty else { return false }

        let decomposed = precomputed ?? TermComponents.cached(term: term)
        let spokenAliases = TechnologyVocabulary.curatedSpokenAliases(for: term)
        if decomposed.isMultiComponent {
            guard TermComponents.spanConfirmsAddedComponents(
                sourceSpan: spanText,
                term: term,
                spokenAliases: spokenAliases
            ) else { return false }
        } else if spanWords.count >= 2 {
            let termWords = tokens(term)
            let firstKey = spanWords[0].key
            let lastKey = spanWords[spanWords.count - 1].key
            let allowInitialismEdge = spanWords.count >= 3
                && decomposed.components.count == 1
                && decomposed.components[0].kind == .initialism
                && spanWords.count == decomposed.components[0].folded.count
            if spanWords.count == 2 {
                if spanWords.contains(where: { AbbreviationFamilies.isRussianFunctionWord($0.key) }),
                   !(termWords.count == 2 && termWords[0].key == firstKey && termWords[1].key == lastKey) {
                    let isSplitCyrillicTerm: Bool = {
                        guard termWords.count == 1,
                              isRussianWord(term),
                              term.filter(\.isLetter).count >= 5,
                              isRussianWord(spanWords[0].text),
                              isRussianWord(spanWords[1].text) else { return false }
                        let oovKey: String
                        if splitCyrillicFunctionParts.contains(lastKey) {
                            oovKey = firstKey
                        } else if splitCyrillicFunctionParts.contains(firstKey) {
                            oovKey = lastKey
                        } else {
                            return false
                        }
                        guard !splitCyrillicFunctionParts.contains(oovKey),
                              !AbbreviationFamilies.isRussianFunctionWord(oovKey),
                              !TranscriptTerms.isCommonRussianWord(oovKey),
                              !TranscriptTerms.isKnownEntityForm(oovKey),
                              !TranscriptTerms.hasRussianSurnameEnding(oovKey),
                              !explicitInflectedTerms.contains(oovKey),
                              !isTermForm(oovKey, of: term),
                              !TechnologyVocabulary.matchesIndependentCatalogForm(oovKey, excluding: term) else {
                            return false
                        }
                        return RecognitionVocabulary.cyrillicInflectedForms(for: term).contains(firstKey + lastKey)
                    }()
                    if !isSplitCyrillicTerm {
                        return false
                    }
                }
            } else if !allowInitialismEdge {
                if AbbreviationFamilies.isRussianFunctionWord(firstKey), termWords.first?.key != firstKey {
                    return false
                }
                if AbbreviationFamilies.isRussianFunctionWord(lastKey), termWords.last?.key != lastKey {
                    return false
                }
            }
        }

        if spanWords.count == 1, !isTermForm(spanText, of: term) {
            let foldedWord = spanWords[0].key
            let foldedTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "ё", with: "е")
                .replacingOccurrences(of: "’", with: "'")
            var candidateForms = Set([foldedWord] + RecognitionVocabulary.cyrillicBaseStems(for: foldedWord))
            if let sep = foldedWord.lastIndex(where: { $0 == "'" || $0 == "’" }) {
                let head = String(foldedWord[..<sep])
                if !head.isEmpty {
                    candidateForms.insert(head)
                    for stem in RecognitionVocabulary.cyrillicBaseStems(for: head) {
                        candidateForms.insert(stem)
                    }
                }
            }
            for form in candidateForms {
                if explicitInflectedTerms.contains(form) {
                    let canonicals = explicitCanonicalByForm[form] ?? []
                    if canonicals.isEmpty || canonicals.contains(where: { $0 != foldedTerm }) {
                        return false
                    }
                }
                if TechnologyVocabulary.matchesIndependentCatalogForm(form, excluding: term) {
                    return false
                }
            }
        }

        return true
    }

    private static func rawAcousticConfirmsAddedComponents(
        for term: String,
        in rawAcoustic: String,
        words: [Token],
        explicitInflectedTerms: Set<String>,
        explicitCanonicalByForm: [String: Set<String>]
    ) -> Bool {
        guard !words.isEmpty else { return false }
        let termWidth = max(1, tokens(term).count)
        let maxWidth = min(words.count, max(4, termWidth + 2))
        let spokenAliases = TechnologyVocabulary.curatedSpokenAliases(for: term)
        for start in words.indices {
            for width in 1...min(maxWidth, words.count - start) {
                let span = start..<(start + width)
                let spanText = String(rawAcoustic[range(in: words, span)])
                if isTermForm(spanText, of: term) {
                    return true
                }
                if TermComponents.spanConfirmsAddedComponents(
                    sourceSpan: spanText,
                    term: term,
                    spokenAliases: spokenAliases
                ) && isSpanCompatibleWithGlossaryTerm(
                    spanText,
                    term: term,
                    explicitInflectedTerms: explicitInflectedTerms,
                    explicitCanonicalByForm: explicitCanonicalByForm
                ) {
                    return true
                }
            }
        }
        return false
    }

    private static func nearMissSkeletonMatches(_ skel: String, termSkeleton: String, spanText: String, term: String,
                                                allowWiderDistance: Bool = false, requireNonCommon: Bool = true,
                                                explicitInflectedTerms: Set<String> = [],
                                                explicitCanonicalByForm: [String: Set<String>] = [:]) -> Bool {
        guard isSpanCompatibleWithGlossaryTerm(
            spanText,
            term: term,
            explicitInflectedTerms: explicitInflectedTerms,
            explicitCanonicalByForm: explicitCanonicalByForm
        ) else { return false }
        return phoneticSkeletonMatches(skel, termSkeleton: termSkeleton, spanText: spanText, term: term,
                                      allowWiderDistance: allowWiderDistance, requireNonCommon: requireNonCommon)
    }

    private static func twoConsonantVowelSlots(_ folded: String) -> (prefix: String, middle: String, suffix: String)? {
        func vowelClass(_ ch: Character) -> Character? {
            switch ch {
            case "а", "я": return "A"
            case "е", "э", "и": return "E"
            case "о", "у", "ю": return "O"
            case "ы": return "Y"
            case "й": return "J"
            default: return nil
            }
        }
        var prefix = ""
        var middle = ""
        var suffix = ""
        var consonants = 0
        var lastConsonant: Character?
        for ch in folded {
            if ch == "ь" || ch == "ъ" { continue }
            if let cls = vowelClass(ch) {
                switch consonants {
                case 0: prefix.append(cls)
                case 1: middle.append(cls)
                default: suffix.append(cls)
                }
            } else {
                let norm: Character = ch == "з" ? "с" : ch
                if norm != lastConsonant {
                    consonants += 1
                    lastConsonant = norm
                    if consonants > 2 { return nil }
                }
            }
        }
        guard consonants == 2 else { return nil }
        return (prefix, middle, suffix)
    }

    static func isTwoConsonantCyrillicNearMiss(_ text: String, term: String) -> Bool {
        let termFolded = term.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
        let textFolded = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
        guard termFolded.count >= 5, textFolded.count >= 5,
              isRussianWord(termFolded), isRussianWord(textFolded),
              term != term.uppercased(), text != text.uppercased(),
              abs(textFolded.count - termFolded.count) <= 2,
              !TranscriptTerms.isCommonRussianWord(termFolded),
              !TranscriptTerms.isKnownEntityForm(termFolded),
              !TranscriptTerms.isCommonRussianWord(textFolded),
              !AbbreviationFamilies.isRussianFunctionWord(textFolded),
              !TranscriptTerms.isKnownEntityForm(textFolded),
              !TranscriptTerms.hasRussianSurnameEnding(textFolded),
              !isTermForm(text, of: term) else { return false }
        let termSkel = consonantSkeleton(termFolded)
        let textSkel = consonantSkeleton(textFolded)
        guard termSkel.count == 2, textSkel == termSkel,
              let termSlots = twoConsonantVowelSlots(termFolded),
              let candSlots = twoConsonantVowelSlots(textFolded) else { return false }
        guard candSlots.prefix.count <= 1, termSlots.prefix.count <= 1,
              termSlots.prefix.isEmpty || !candSlots.prefix.isEmpty,
              candSlots.middle.isEmpty == termSlots.middle.isEmpty,
              candSlots.suffix.isEmpty == termSlots.suffix.isEmpty else { return false }
        let prefixDist = SpokenVocabulary.distance(candSlots.prefix, termSlots.prefix)
        let middleDist = SpokenVocabulary.distance(candSlots.middle, termSlots.middle)
        let suffixDist = SpokenVocabulary.distance(candSlots.suffix, termSlots.suffix)
        guard prefixDist == 0 || middleDist == 0 else { return false }
        guard prefixDist + middleDist + suffixDist <= 2 else { return false }
        if !termSlots.middle.isEmpty {
            guard middleDist <= 1,
                  !Set(candSlots.middle).isDisjoint(with: Set(termSlots.middle)) else { return false }
        }
        if !termSlots.suffix.isEmpty {
            guard suffixDist <= 1 else { return false }
            if middleDist > 0 {
                let vowelClasses: Set<Character> = ["A", "E", "O", "Y"]
                let candVowels = Set(candSlots.suffix.filter(vowelClasses.contains))
                let termVowels = Set(termSlots.suffix.filter(vowelClasses.contains))
                guard !candVowels.isDisjoint(with: termVowels) else { return false }
            }
            if termSlots.suffix.last == "J", candSlots.suffix.last != "J" && middleDist > 0 {
                return false
            }
        }
        return true
    }

    private static func phoneticSkeletonMatches(_ skel: String, termSkeleton: String, spanText: String, term: String,
                                                 termLetters providedTermLetters: Int? = nil,
                                                 allowWiderDistance: Bool, requireNonCommon: Bool) -> Bool {
        let termLetters = providedTermLetters ?? term.filter(\.isLetter).count
        if termLetters >= 5 {
            guard articulatoryBucketKey(skel) == articulatoryBucketKey(termSkeleton) else { return false }
        } else {
            guard skel.first == termSkeleton.first else { return false }
        }
        if requireNonCommon && hasProtectedCommonSpan(spanText) { return false }
        let candidateCount = skel.count, termCount = termSkeleton.count
        let minSkel = min(candidateCount, termCount)
        if termLetters >= 5 && minSkel >= 3 && candidateCount == termCount
            && skel.dropFirst() == termSkeleton.dropFirst()
            && spanText != spanText.uppercased() {
            return true
        }
        if termLetters >= 8 && term.contains(where: \.isWhitespace),
           let last = termSkeleton.last, "тд".contains(last),
           minSkel >= 3 && skel == String(termSkeleton.dropLast()) {
            return true
        }
        // A 4-consonant dictionary brand (>= 6 letters, e.g. DeepSeek -> дпск)
        // can lose one trailing consonant in a non-lexical Latin/hyphenated ASR
        // split (Deep-C, D-PC, DPS -> дпс/дпк). Require exact 4->3 drop with
        // intact leading 2-consonant onset (so дпс matches DeepSeek дпск without
        // colliding with DevOps двпс or 6-consonant Дептранс дптрнс).
        if termLetters >= 6, termCount == 4, candidateCount == 3,
           skel.prefix(2) == termSkeleton.prefix(2),
           isSubsequence(skel, of: termSkeleton),
           isNonLexicalLatinNearMissSpan(spanText, excluding: term) {
            return true
        }
        if termLetters < 6 || minSkel < 4 {
            guard spanText != spanText.uppercased() else { return false }
            return skel.elementsEqual(termSkeleton)
        }
        let maxDist = allowWiderDistance ? 2 : (minSkel >= 6 ? 2 : 1)
        if abs(candidateCount - termCount) <= maxDist,
           scalarEditDistance(scalarArray(skel), scalarArray(termSkeleton), maxDist: maxDist) <= maxDist { return true }
        if minSkel >= 5, skel.last == termSkeleton.last, spanText.filter(\.isLetter).count >= 7 {
            let foldedCandidate = articulatorySkeleton(skel), foldedTerm = articulatorySkeleton(termSkeleton)
            let maxFoldedDist = allowWiderDistance ? 2 : 1
            return abs(foldedCandidate.count - foldedTerm.count) <= maxFoldedDist
                && scalarEditDistance(scalarArray(foldedCandidate), scalarArray(foldedTerm), maxDist: maxFoldedDist) <= maxFoldedDist
        }
        return false
    }

    static func isGlossaryNearMissMatch(_ text: String, term: String,
                                        explicitInflectedTerms: Set<String> = [],
                                        explicitCanonicalByForm: [String: Set<String>] = [:]) -> Bool {
        guard isSpanCompatibleWithGlossaryTerm(
            text,
            term: term,
            explicitInflectedTerms: explicitInflectedTerms,
            explicitCanonicalByForm: explicitCanonicalByForm
        ) else { return false }
        let latinInit = isLatinInitialism(term)
        let termSkeletons = latinInit ? [spokenInitialismSkeleton(term)].filter { !$0.isEmpty } : termNearMissSkeletons(for: term)
        if termSkeletons.isEmpty {
            return !latinInit && isTwoConsonantCyrillicNearMiss(text, term: term)
        }
        if latinInit, (phoneticDistance(text, term, term: term) ?? Int.max) > 2 {
            return false
        }
        let candidateSkeletons = nearMissSkeletons(for: text)
        return termSkeletons.contains { termSkeleton in
            candidateSkeletons.contains { skel in
                nearMissSkeletonMatches(
                    skel,
                    termSkeleton: termSkeleton,
                    spanText: text,
                    term: term,
                    explicitInflectedTerms: explicitInflectedTerms,
                    explicitCanonicalByForm: explicitCanonicalByForm
                )
            }
        }
    }

    static func isNumericPhoneticLatinMatch(_ text: String, term: String) -> Bool {
        guard text.first?.isNumber != true,
              let numerals = RecognitionVocabulary.numericForms(for: term) else { return false }
        let latin = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !latin.isEmpty, latin.unicodeScalars.contains(where: { (65...90).contains($0.value) || (97...122).contains($0.value) }) else { return false }
        let digits = String(term.prefix(while: \.isNumber))
        let skel = consonantSkeleton(latin)
        guard skel.count >= 3 else { return false }
        for numeral in numerals {
            for alias in AbbreviationFamilies.aliases(for: term) {
                let targetSkel = consonantSkeleton(numeral + String(alias.dropFirst(digits.count)))
                if skel == targetSkel { return true }
                if targetSkel.count >= 4, skel.count + 1 == targetSkel.count,
                   String(targetSkel.dropFirst()) == skel { return true }
                if min(skel.count, targetSkel.count) >= 4,
                   skel.last == targetSkel.last,
                   SpokenVocabulary.distance(skel, targetSkel) <= 1 { return true }
            }
        }
        return false
    }

    static func isVocabularyPhoneticMatch(_ text: String, term: String, requireNonCommon: Bool = false,
                                          explicitTerms: [String] = []) -> Bool {
        isVocabularyPhoneticMatch(text, term: term, requireNonCommon: requireNonCommon,
                                  formIndex: explicitFormIndex(for: explicitTerms),
                                  termSkeletons: vocabularyTermSkeletons(for: term),
                                  candidateSkeletons: nearMissSkeletons(for: text))
    }

    static func vocabularyTermSkeletons(for term: String) -> [String] {
        isLatinInitialism(term) ? [spokenInitialismSkeleton(term)].filter { !$0.isEmpty } : termNearMissSkeletons(for: term)
    }

    static func isVocabularyPhoneticMatch(_ text: String, term: String, requireNonCommon: Bool = false,
                                          formIndex: ExplicitFormIndex, termSkeletons: [String],
                                          candidateSkeletons: [String]) -> Bool {
        if termSkeletons.isEmpty {
            return !isLatinInitialism(term)
                && isTwoConsonantCyrillicNearMiss(text, term: term)
                && isSpanCompatibleWithGlossaryTerm(text, term: term, explicitInflectedTerms: formIndex.inflectedTerms,
                                                    explicitCanonicalByForm: formIndex.canonicalByForm)
        }
        // The span guard is independent of the skeleton pair. Only evaluate it
        // once and only when a pair can pass the same phonetic checks.
        guard termSkeletons.contains(where: { termSkeleton in
            candidateSkeletons.contains { skel in
                phoneticSkeletonMatches(
                    skel,
                    termSkeleton: termSkeleton,
                    spanText: text,
                    term: term,
                    allowWiderDistance: true,
                    requireNonCommon: requireNonCommon
                )
            }
        }) else { return false }
        return isSpanCompatibleWithGlossaryTerm(text, term: term, explicitInflectedTerms: formIndex.inflectedTerms,
                                                explicitCanonicalByForm: formIndex.canonicalByForm)
    }

    private static func sharedGlossaryNearMissSpan(in original: String, source: [Token], corroboration: String,
                                                   acoustic: [Token], term: String,
                                                   explicitInflectedTerms: Set<String> = [],
                                                   explicitCanonicalByForm: [String: Set<String>] = [:],
                                                   allowElidedInitialism: Bool = false) -> Range<Int>? {
        let latinInit = isLatinInitialism(term)
        let elidedProfile = allowElidedInitialism ? cachedElidedInitialismProfile(for: term) : nil
        let allowElided = allowElidedInitialism && (elidedProfile?.isEligible ?? false)
        let twoConsonantEligible = !latinInit && !term.contains(where: \.isWhitespace)
            && isGlossaryNearMissEligible(term) && isRussianWord(term)
            && term != term.uppercased() && term.filter(\.isLetter).count >= 5
            && consonantSkeleton(term).count == 2
        guard isGlossaryNearMissEligible(term) || (latinInit && spokenInitialismSkeleton(term).count >= 4) || allowElided else { return nil }
        let termWordCount = max(1, min(3, tokens(term).count))
        let widths = (twoConsonantEligible || allowElided) ? [1] : (termWordCount == 1 ? [1, 2] : [1, termWordCount])
        var found: [Range<Int>] = []
        for start in source.indices {
            for width in widths {
                let end = start + width
                guard end <= source.count else { continue }
                let span = start..<end
                guard safe(span, in: source, text: original) else { continue }
                let spanRange = range(in: source, span)
                let spanText = String(original[spanRange])
                guard spanText.filter(\.isLetter).count >= 3,
                      !isTermForm(spanText, of: term),
                      isSpanCompatibleWithGlossaryTerm(
                          spanText,
                          term: term,
                          explicitInflectedTerms: explicitInflectedTerms,
                          explicitCanonicalByForm: explicitCanonicalByForm
                      ) else { continue }
                let before = original[..<spanRange.lowerBound].last
                let after = original[spanRange.upperBound...].first
                guard ![before, after].compactMap({ $0 }).contains(where: { "/\\_@".contains($0) }) else { continue }
                var matchedElided = false
                var elidedPrevKey: String?
                if width == 1, allowElided, let elidedProfile, start > 0 {
                    let gap = original[source[start - 1].range.upperBound..<source[start].range.lowerBound]
                    if !gap.isEmpty, gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                       endsWithRussianVowel(source[start - 1].key),
                       isElidedInitialismNearMissMatch(
                           spanText,
                           previousWordKey: source[start - 1].key,
                           profile: elidedProfile,
                           hasSpanDisagreement: !acoustic.isEmpty
                       ) {
                        matchedElided = true
                        elidedPrevKey = source[start - 1].key
                    }
                }
                if !matchedElided {
                    // Reject ordinary Russian words / common everyday phrases (negative controls).
                    if width == 1 {
                        let key = source[start].key
                        guard !TranscriptTerms.isCommonRussianWord(key),
                              !AbbreviationFamilies.isRussianFunctionWord(key),
                              !TranscriptTerms.isKnownEntityForm(key) else { continue }
                    } else {
                        guard span.contains(where: {
                            !TranscriptTerms.isCommonRussianWord(source[$0].key)
                                && !AbbreviationFamilies.isRussianFunctionWord(source[$0].key)
                        }) else { continue }
                    }
                    if latinInit {
                        guard !span.contains(where: {
                            isTermForm(source[$0].text, of: term)
                                || TranscriptTerms.isKnownEntityForm(source[$0].key)
                                || TranscriptTerms.hasRussianSurnameEnding(source[$0].key)
                        }) else { continue }
                    }
                    guard isGlossaryNearMissMatch(
                        spanText,
                        term: term,
                        explicitInflectedTerms: explicitInflectedTerms,
                        explicitCanonicalByForm: explicitCanonicalByForm
                    ) else { continue }
                }
                guard let (left, right) = anchors(around: span, in: source),
                      left.count + right.count >= 3,
                      matches(in: source, left: left, right: right) == [span] else { continue }
                if !acoustic.isEmpty {
                    let aligned = matches(in: acoustic, left: left, right: right)
                    guard aligned.count == 1, let heardSpan = aligned.first,
                          safe(heardSpan, in: acoustic, text: corroboration) else { continue }
                    let heardSpanText = String(corroboration[range(in: acoustic, heardSpan)])
                    let spanDisagrees = heardSpanText.lowercased().replacingOccurrences(of: "ё", with: "е") != source[start].key
                    let isCommonLowercase = TranscriptTerms.isCommonRussianWord(source[start].key)
                        && source[start].text.first?.isUppercase != true
                    if matchedElided && isCommonLowercase && source[start].text.filter(\.isLetter).count < 5 && !spanDisagrees {
                        continue
                    }
                    let heardMatches = (matchedElided && elidedProfile != nil && (
                        isTermForm(heardSpanText, of: term)
                            || isElidedInitialismNearMissMatch(
                                heardSpanText,
                                previousWordKey: elidedPrevKey,
                                profile: elidedProfile!,
                                allowLowercaseEntity: true,
                                hasSpanDisagreement: spanDisagrees
                            )
                    )) || isGlossaryNearMissMatch(
                        heardSpanText,
                        term: term,
                        explicitInflectedTerms: explicitInflectedTerms,
                        explicitCanonicalByForm: explicitCanonicalByForm
                    ) || (width == 1 && heardSpan.count == 2 && acoustic[heardSpan.lowerBound].key == "и"
                        && isGlossaryNearMissMatch(
                            acoustic[heardSpan.lowerBound + 1].text,
                            term: term,
                            explicitInflectedTerms: explicitInflectedTerms,
                            explicitCanonicalByForm: explicitCanonicalByForm
                        ))
                    guard heardMatches else { continue }
                }
                found.append(span)
            }
        }
        return found.count == 1 ? found.first : nil
    }

    private static func targetSpans(in original: String, corroboration: String?, retry: Retry) -> [Range<String.Index>] {
        let corroboration = corroboration.map(acousticText)
        let source = tokens(original), acoustic = tokens(corroboration ?? "")
        let shared = Set(source.map(\.key)).intersection(acoustic.map(\.key))
        let retryFamilies = retry.acronymNearMissTerms.isEmpty
            ? nil : AbbreviationFamilies(retry.terms.joined(separator: ", "))
        var choices: [Range<Int>: Int] = [:]
        for term in retry.terms {
            let forms = hintForms(for: term)
            if retry.sharedNameTerms.contains(term), let corroboration,
               let span = sharedEstablishedNameSpan(in: original, source: source, corroboration: corroboration,
                   acoustic: acoustic, term: term) {
                choices[span] = 1
            }
            if retry.glossaryNearMissTerms.contains(term), let corroboration,
               let span = sharedGlossaryNearMissSpan(in: original, source: source, corroboration: corroboration,
                   acoustic: acoustic, term: term,
                   explicitInflectedTerms: retry.explicitInflectedTerms,
                   explicitCanonicalByForm: retry.explicitCanonicalByForm,
                   allowElidedInitialism: retry.established.contains(term)) {
                choices[span] = min(choices[span] ?? Int.max, 2)
            }
            if retry.acronymNearMissTerms.contains(term), let retryFamilies {
                for index in source.indices where isLatinAcronymNearMiss(source[index].text, of: term, families: retryFamilies) {
                    choices[index..<(index + 1)] = min(choices[index..<(index + 1)] ?? Int.max, 1)
                }
            }
            if retry.learnedHintTerms.contains(term) {
                for start in source.indices {
                    for width in 1...min(3, source.count - start) {
                        let span = start..<(start + width)
                        let spanText = String(original[range(in: source, span)])
                        if retry.matchesLearnedHint(spanText, for: term) {
                            choices[span] = min(choices[span] ?? Int.max, 1)
                        }
                    }
                }
            }
            if retry.phoneticTerms.contains(term), isLatinInitialism(term), let corroboration {
                for span in phoneticBoundarySites(in: original, corroboration: corroboration, term: term) {
                    choices[span] = 1
                }
            }
            for index in source.indices {
                let token = source[index]
                if isLatinInitialism(term), token.text == term, index + 1 < source.count,
                   isRussian(source[index + 1]), original[token.range.upperBound..<source[index + 1].range.lowerBound].contains(where: { "-‐‑".contains($0) }) {
                    choices[index..<(index + 2)] = 0
                    continue
                }
                if retry.endingSites[token.text] == term || (retry.established.contains(term)
                    && forms.contains { numericEndingConflict(token.text, form: $0, term: term) }) {
                    choices[index..<(index + 1)] = 1
                    continue
                }
                guard (!shared.contains(token.key)
                    || isWrittenInitialism(token.text)
                    || isNumericAcronymCandidateToken(token.text)),
                      !isTermForm(token.text, of: term),
                      isSpanCompatibleWithGlossaryTerm(
                          token.text,
                          term: term,
                          explicitInflectedTerms: retry.explicitInflectedTerms,
                          explicitCanonicalByForm: retry.explicitCanonicalByForm
                      ) else { continue }
                for form in forms {
                    guard let score = phoneticScore(token.text, form, term: term),
                          score == 0
                            || retry.established.contains(term)
                            || (isBareNumericStem(token.text, form: form, term: term)
                                && acoustic.contains { hearsNumericPrefix($0.text, form: form, term: term) })
                            || (score <= 1 && AbbreviationFamilies.isBase(term) && term.first?.isNumber == true
                                && AbbreviationFamilies.isNumericAcronymNearMiss(
                                    token.text, of: AbbreviationFamilies.Form(base: term, ending: ""), allowEndingMismatch: true)) else { continue }
                    let span = index..<(index + 1)
                    choices[span] = min(choices[span] ?? Int.max, 2 + score)
                }
            }
            if let corroboration {
                for start in acoustic.indices {
                    for end in (start + 1)...min(acoustic.count, start + 3) {
                        let span = start..<end
                        guard isTermForm(String(corroboration[range(in: acoustic, span)]), of: term),
                              safe(span, in: acoustic, text: corroboration),
                              let (left, right) = anchors(around: span, in: acoustic),
                              matches(in: acoustic, left: left, right: right) == [span] else { continue }
                        let aligned = matches(in: source, left: left, right: right)
                        if aligned.count == 1, let old = aligned.first {
                            if !isTermForm(String(original[range(in: source, old)]), of: term) {
                                choices[old] = min(choices[old] ?? Int.max, 1)
                            }
                        } else if aligned.isEmpty, start > 0 {
                            let modSpan = (start - 1)..<end
                            if safe(modSpan, in: acoustic, text: corroboration),
                               let (mLeft, mRight) = anchors(around: modSpan, in: acoustic),
                               matches(in: acoustic, left: mLeft, right: mRight) == [modSpan] {
                                let mAligned = matches(in: source, left: mLeft, right: mRight, maximumWidth: 4)
                                if mAligned.count == 1, let mOld = mAligned.first, mOld.count >= 2,
                                   RussianRecognition.areHomophonousGenderModifiers(source[mOld.lowerBound].key, acoustic[start - 1].key) {
                                    let tailOld = (mOld.lowerBound + 1)..<mOld.upperBound
                                    if !isTermForm(String(original[range(in: source, tailOld)]), of: term) {
                                        choices[mOld] = min(choices[mOld] ?? Int.max, 1)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let ranked = choices.filter { safe($0.key, in: source, text: original) }.sorted { a, b in
            a.value == b.value ? a.key.lowerBound < b.key.lowerBound : a.value < b.value
        }
        var selected: [Range<Int>] = []
        for choice in ranked where !selected.contains(where: { $0.overlaps(choice.key) }) {
            selected.append(choice.key)
            if selected.count == 3 { break }
        }
        return selected.map { range(in: source, $0) }
    }

    static func revisedText(original: String, candidate: String, corroboration: String?,
                            retry: Retry, vocabulary: String, candidateIsAcoustic: Bool = true,
                            boundaryEvidence: [String] = [], rawCorroboration: String? = nil) -> String? {
        guard !retry.isNeighborEcho(candidate), MeetingSpeechText.accepts(candidate) else { return nil }
        let acoustic = corroboration.map { text in
            acousticText(text).replacingOccurrences(of: #"(?i)(?<![\p{L}\p{N}])э(?:[-‐‑]э)+(?![\p{L}\p{N}])"#,
                                      with: " ", options: .regularExpression)
        }
        let rawAcoustic = rawCorroboration.map { text in
            acousticText(text).replacingOccurrences(of: #"(?i)(?<![\p{L}\p{N}])э(?:[-‐‑]э)+(?![\p{L}\p{N}])"#,
                                      with: " ", options: .regularExpression)
        }
        let source = tokens(original), decoded = tokens(candidate), evidence = tokens(acoustic ?? "")
        let rawEvidence = tokens(rawAcoustic ?? "")
        guard isMostlyRussian(source), isMostlyRussian(decoded) else { return nil }
        let prepared = preparedLexicon(for: vocabulary)
        let lexicon = prepared.rawTerms
        let families = RecognitionVocabulary.abbreviationFamilies(for: vocabulary)
        var edits: [(Range<String.Index>, String)] = []
        for start in decoded.indices {
            for end in (start + 1)...min(decoded.count, start + 3) {
                let span = start..<end
                let candidateRange = range(in: decoded, span)
                let candidateForm = String(candidate[candidateRange])
                guard safe(span, in: decoded, text: candidate) else { continue }
                let exactTerm = retry.terms.first {
                    isTermForm(candidateForm, of: $0)
                        || termWithLeadingWord(candidateForm, term: $0, atStart: start == 0)
                        || (span.count >= 2 && decoded[start].text == $0 && isLatinInitialism($0))
                }
                let nearMissTerm: String?
                if exactTerm == nil, candidateIsAcoustic, span.count == 1 {
                    nearMissTerm = retry.terms.first {
                        retry.glossaryNearMissTerms.contains($0)
                            && unstressedVowelVocabularyForm(candidateForm, of: $0) != nil
                    }
                } else {
                    nearMissTerm = nil
                }
                let contraction = exactTerm == nil && nearMissTerm == nil && candidateIsAcoustic && span.count == 1
                    ? contractedNumericForm(candidateForm, lexicon: lexicon) : nil
                let conjunctionTerm: String?
                if exactTerm == nil && nearMissTerm == nil && contraction == nil && span.count == 2,
                   decoded[start].key == "и" {
                    let gap = candidate[decoded[start].range.upperBound..<decoded[start + 1].range.lowerBound]
                    if !gap.isEmpty, gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }) {
                        conjunctionTerm = retry.terms.first {
                            retry.glossaryNearMissTerms.contains($0) && isTermForm(decoded[start + 1].text, of: $0)
                        }
                    } else {
                        conjunctionTerm = nil
                    }
                } else {
                    conjunctionTerm = nil
                }
                let modTerm: String?
                if exactTerm == nil && nearMissTerm == nil && contraction == nil && conjunctionTerm == nil && span.count == 2,
                   ["это", "эта", "некое", "некая", "наше", "наша", "ваше", "ваша"].contains(decoded[start].key) {
                    let gap = candidate[decoded[start].range.upperBound..<decoded[start + 1].range.lowerBound]
                    if !gap.isEmpty, gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }) {
                        modTerm = retry.terms.first { isTermForm(decoded[start + 1].text, of: $0) }
                    } else {
                        modTerm = nil
                    }
                } else {
                    modTerm = nil
                }
                guard let term = exactTerm ?? nearMissTerm ?? contraction?.term ?? conjunctionTerm ?? modTerm,
                      retry.terms.contains(term) else { continue }
                let proposed = contraction?.form ?? candidateForm
                let normalizedTarget = nearMissTerm.flatMap { unstressedVowelVocabularyForm(proposed, of: $0) } ?? proposed
                guard let (rawLeft, rawRight) = anchors(around: span, in: decoded),
                      matches(in: decoded, left: rawLeft, right: rawRight) == [span] else { continue }
                let maximumWidth = modTerm != nil ? 4 : 3
                var left = rawLeft
                var right = rawRight
                var exactSource = matches(in: source, left: left, right: right, maximumWidth: maximumWidth)
                var narrowedThreeWordBracket = false
                if exactSource.isEmpty, candidateIsAcoustic, left.count == 2, right.count == 2 {
                    let narrowedPairs: [([String], [String])] = [
                        (Array(left.dropFirst()), right),
                        (left, Array(right.dropLast()))
                    ]
                    for (nLeft, nRight) in narrowedPairs {
                        guard matches(in: decoded, left: nLeft, right: nRight) == [span] else { continue }
                        let nSource = matches(in: source, left: nLeft, right: nRight, maximumWidth: maximumWidth)
                        guard nSource.count == 1 else { continue }
                        let nEvidence = matches(in: evidence, left: nLeft, right: nRight)
                        guard nEvidence.count == 1 else { continue }
                        left = nLeft
                        right = nRight
                        exactSource = nSource
                        narrowedThreeWordBracket = true
                        break
                    }
                }
                if exactSource.isEmpty, right.isEmpty, left.count >= 2, end == decoded.count,
                   (conjunctionTerm != nil || retry.glossaryNearMissTerms.contains(term)),
                   candidate.trimmingCharacters(in: .whitespacesAndNewlines).last.map({ ".!?…".contains($0) }) == true {
                    let sourceKeys = source.map(\.key)
                    let leftEnds = sourceKeys.indices.compactMap { i -> Int? in
                        guard i + left.count <= sourceKeys.count,
                              sourceKeys[i..<(i + left.count)].elementsEqual(left) else { return nil }
                        return i + left.count
                    }
                    if leftEnds.count == 1, let oldStart = leftEnds.first {
                        for oldWidth in 1...min(2, source.count - oldStart) {
                            let oldEnd = oldStart + oldWidth
                            guard oldEnd + 2 <= source.count else { continue }
                            let afterOld = original[source[oldEnd - 1].range.upperBound..<source[oldEnd].range.lowerBound]
                            guard afterOld.contains(where: { ".!?…".contains($0) }) else { continue }
                            let sentenceRight = Array(source[oldEnd..<(oldEnd + 2)].map(\.key))
                            if matches(in: source, left: left, right: sentenceRight, maximumWidth: maximumWidth) == [oldStart..<oldEnd] {
                                right = sentenceRight
                                exactSource = [oldStart..<oldEnd]
                                break
                            }
                        }
                    }
                }
                let needsFlexion = exactSource.isEmpty && candidateIsAcoustic
                let matchesInSource = needsFlexion
                    ? matches(in: source, left: left, right: right, maximumWidth: maximumWidth, allowingAdjacentFlexion: true)
                    : exactSource
                guard (narrowedThreeWordBracket
                       || (uniqueBoundaryAnchor(left: left, right: right, in: source, allowingFlexion: needsFlexion)
                           && uniqueBoundaryAnchor(left: left, right: right, in: decoded)
                           && uniqueBoundaryAnchor(left: left, right: right, in: evidence))),
                      matchesInSource.count == 1, let old = matchesInSource.first,
                      safe(old, in: source, text: original),
                      preservesTerms(source, old, text: original, lexicon: lexicon, replacing: term) else { continue }
                let sourceRange = range(in: source, old)
                let previous = String(original[sourceRange])
                guard previous != normalizedTarget else { continue }
                let writtenPrefix = String(previous.prefix { $0.isNumber || $0.isUppercase })
                let isNumericNearMiss = previous.first?.isNumber == true
                    && RecognitionVocabulary.numericForms(for: term) != nil
                    && !families.isExplicit(writtenPrefix)
                    && !families.isExplicit(previous)
                    && AbbreviationFamilies.parse(proposed, as: term).map({
                        let allowMismatch = AbbreviationFamilies.isNumericAcronymNearMiss(
                            previous, of: AbbreviationFamilies.Form(base: term, ending: ""), allowEndingMismatch: false)
                        return AbbreviationFamilies.isNumericAcronymNearMiss(previous, of: $0, allowEndingMismatch: allowMismatch)
                    }) == true
                let prevSourceKey: String?
                if old.lowerBound > 0 {
                    let gap = original[source[old.lowerBound - 1].range.upperBound..<source[old.lowerBound].range.lowerBound]
                    if !gap.isEmpty, gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                       endsWithRussianVowel(source[old.lowerBound - 1].key) {
                        prevSourceKey = source[old.lowerBound - 1].key
                    } else {
                        prevSourceKey = nil
                    }
                } else {
                    prevSourceKey = nil
                }
                let elidedProfile = prepared.entriesByTerm[term]?.elidedProfile
                let activeElidedProfile: ElidedInitialismProfile? = (
                    retry.established.contains(term)
                        && retry.glossaryNearMissTerms.contains(term)
                        && elidedProfile?.isEligible == true
                        && prevSourceKey != nil
                ) ? elidedProfile : nil
                let hasAcousticDisagreement = source.map(\.key) != evidence.map(\.key)
                let isAcronymNearMiss = candidateIsAcoustic
                    && retry.acronymNearMissTerms.contains(term)
                    && retry.established.contains(term)
                    && isLatinAcronymNearMiss(previous, of: term, families: families)
                let isLearnedHint = candidateIsAcoustic
                    && retry.learnedHintTerms.contains(term)
                    && retry.matchesLearnedHint(previous, for: term)
                let isNearMissCandidate = isNumericNearMiss
                    || isAcronymNearMiss
                    || isLearnedHint
                    || nearMissTerm != nil
                    || (retry.glossaryNearMissTerms.contains(term) && candidateIsAcoustic && (
                        isGlossaryNearMissMatch(
                            previous,
                            term: term,
                            explicitInflectedTerms: prepared.inflectedTerms,
                            explicitCanonicalByForm: prepared.canonicalByForm
                        ) || (activeElidedProfile.map {
                            isElidedInitialismNearMissMatch(
                                previous,
                                previousWordKey: prevSourceKey,
                                profile: $0,
                                hasSpanDisagreement: hasAcousticDisagreement
                            )
                        } ?? false)
                    ))
                    || (RecognitionVocabulary.numericForms(for: term) != nil && isNumericPhoneticLatinMatch(previous, term: term))
                if !isNearMissCandidate, left.count == 1 || right.count == 1 {
                    // One nearby anchor must not turn two recognizable names
                    // into a different person merely because a retry agrees.
                    let limit = RecognitionVocabulary.numericForms(for: term) != nil ? 3 : 2
                    guard let distance = phoneticDistance(previous, proposed, term: term), distance <= limit else { continue }
                }
                // A prompted retry must not erase an ending already heard in
                // the first pass when the verifier only recognizes the stem.
                let inflected = #"[\p{L}\p{N}]+['’][\p{L}]+"#
                if previous.range(of: inflected, options: .regularExpression) != nil,
                   proposed.range(of: inflected, options: .regularExpression) == nil { continue }
                var evidenceLeft = left
                var evidenceRight = right
                var matchesInEvidence = matches(in: evidence, left: evidenceLeft, right: evidenceRight)
                if matchesInEvidence.isEmpty, left.count == 2, right.count == 2, !needsFlexion {
                    let narrowedPairs: [([String], [String])] = [
                        (Array(left.dropFirst()), right),
                        (left, Array(right.dropLast()))
                    ]
                    for (nLeft, nRight) in narrowedPairs {
                        guard matches(in: decoded, left: nLeft, right: nRight) == [span],
                              matches(in: source, left: nLeft, right: nRight, maximumWidth: maximumWidth) == [old] else { continue }
                        let nEvidence = matches(in: evidence, left: nLeft, right: nRight)
                        if nEvidence.count == 1 {
                            evidenceLeft = nLeft
                            evidenceRight = nRight
                            matchesInEvidence = nEvidence
                            break
                        }
                    }
                }
                var preserveSourceFlexionAnchor = false
                if needsFlexion, matchesInEvidence.isEmpty, candidateIsAcoustic,
                   Self.isTruncatedHyphenatedInitialism(previous, proposed: proposed, term: term),
                   let (sLeft, sRight) = anchors(around: old, in: source),
                   matches(in: source, left: sLeft, right: sRight, maximumWidth: maximumWidth) == [old] {
                    let sourceEvidence = matches(in: evidence, left: sLeft, right: sRight)
                    if sourceEvidence.count == 1 {
                        evidenceLeft = sLeft
                        evidenceRight = sRight
                        matchesInEvidence = sourceEvidence
                        preserveSourceFlexionAnchor = true
                    }
                }
                let heard = acoustic.flatMap { text -> String? in
                    guard matchesInEvidence.count == 1, let heardSpan = matchesInEvidence.first,
                          safe(heardSpan, in: evidence, text: text) else { return nil }
                    return String(text[range(in: evidence, heardSpan)])
                }
                let rawHeard: String? = rawAcoustic.flatMap { rawText in
                    let matchesInRaw = matches(in: rawEvidence, left: evidenceLeft, right: evidenceRight)
                    guard matchesInRaw.count == 1, let rawSpan = matchesInRaw.first,
                          safe(rawSpan, in: rawEvidence, text: rawText) else { return nil }
                    return String(rawText[range(in: rawEvidence, rawSpan)])
                }
                let technologyConfirmed: Bool
                if candidateIsAcoustic, span.count == 1, proposed == candidateForm, old.count == 1,
                   rawCorroboration == nil,
                   let corroboration, let acoustic, corroboration == acoustic,
                   let heardSpan = matchesInEvidence.first, heard != nil,
                   !TranscriptTerms.isKnownEntityForm(source[old.lowerBound].key),
                   !TranscriptTerms.isCommonRussianWord(source[old.lowerBound].key),
                   isGlossaryNearMissMatch(
                       previous,
                       term: term,
                       explicitInflectedTerms: prepared.inflectedTerms,
                       explicitCanonicalByForm: prepared.canonicalByForm
                   ) {
                    technologyConfirmed = RecognitionConsensus.confirmsTechnologySpelling(
                        proposed, at: range(in: evidence, heardSpan), in: acoustic)
                } else {
                    technologyConfirmed = false
                }
                let literalSafeEnding = ordinaryNumericSpan(sourceRange, in: original)
                    && ordinaryNumericSpan(candidateRange, in: candidate)
                    && matchesInEvidence.first.map { match in
                        ordinaryNumericSpan(range(in: evidence, match), in: acoustic ?? "")
                    } == true
                let complementaryEnding = candidateIsAcoustic && retry.explicitNumericTerms.contains(term)
                    && literalSafeEnding
                    && primarySupportsNumericEnding(previous: previous, proposed: proposed, heard: heard,
                                                    term: term, lexicon: lexicon)
                if !complementaryEnding {
                    if old.count > 1, RecognitionConsensus.isNumberWord(source[old.lowerBound].key) { continue }
                    if previous.first?.isNumber == true, RecognitionVocabulary.numericForms(for: term) != nil {
                        guard AbbreviationFamilies.aliases(for: term).contains(writtenPrefix) || isNumericNearMiss else { continue }
                    }
                }
                if contraction != nil {
                    guard let heard, (isTermForm(heard, of: term) && equivalentForm(heard, proposed, term: term))
                            || hearsNumericPrefix(heard, form: proposed, term: term) else { continue }
                }
                let confirmations = boundaryEvidence.compactMap { text -> String? in
                    guard !retry.isNeighborEcho(text), MeetingSpeechText.accepts(text) else { return nil }
                    let words = tokens(text)
                    let aligned = matches(in: words, left: left, right: right)
                    guard aligned.count == 1, let match = aligned.first, safe(match, in: words, text: text) else { return nil }
                    return String(text[range(in: words, match)])
                }
                let replacement: String?
                if let modTerm {
                    guard old.count >= 2,
                          RussianRecognition.areHomophonousGenderModifiers(source[old.lowerBound].key, decoded[start].key),
                          let heard else { continue }
                    let heardTokens = tokens(heard)
                    guard heardTokens.count == 2,
                          heardTokens[0].key == decoded[start].key,
                          isTermForm(heardTokens[1].text, of: modTerm),
                          equivalentForm(heardTokens[1].text, decoded[start + 1].text, term: modTerm) else { continue }
                    let oldTail = (old.lowerBound + 1)..<old.upperBound
                    let oldTailText = String(original[range(in: source, oldTail)])
                    guard !oldTail.contains(where: {
                              TranscriptTerms.isKnownEntityForm(source[$0].key)
                                  || TranscriptTerms.hasRussianSurnameEnding(source[$0].key)
                          }),
                          (phoneticDistance(oldTailText, decoded[start + 1].text, term: modTerm).map { $0 <= 3 } ?? false)
                              || RussianRecognition.isPhoneticTermMisrecognition(oldTailText, of: modTerm) else { continue }
                    replacement = proposed
                } else if termWithLeadingWord(proposed, term: term, atStart: left.isEmpty), let heard,
                   rawCorroboration == nil || (rawHeard.map { termWithLeadingWord($0, term: term, atStart: left.isEmpty) && RussianRecognition.words($0) == RussianRecognition.words(proposed) } ?? false),
                   termWithLeadingWord(heard, term: term, atStart: left.isEmpty),
                   RussianRecognition.words(heard) == RussianRecognition.words(proposed),
                   closeLeadingTermEdit(previous: previous, proposed: proposed, term: term) {
                    replacement = proposed
                } else {
                    replacement = supportedEdit(previous: previous, proposed: proposed, heard: heard,
                        term: term, established: retry.established.contains(term), candidateIsAcoustic: candidateIsAcoustic,
                        phoneticBoundaryEstablished: retry.phoneticTerms.contains(term), boundaryEvidence: confirmations,
                        complementaryNumericEnding: complementaryEnding,
                        glossaryNearMiss: retry.glossaryNearMissTerms.contains(term),
                        acronymNearMiss: isAcronymNearMiss,
                        learnedHint: isLearnedHint,
                        technologyConfirmed: technologyConfirmed,
                        rawHeard: rawHeard,
                        hasSeparateRawCorroboration: rawCorroboration != nil,
                        explicitInflectedTerms: prepared.inflectedTerms,
                        explicitCanonicalByForm: prepared.canonicalByForm,
                        elidedProfile: activeElidedProfile,
                        previousPrecedingWordKey: prevSourceKey)
                }
                guard var replacement else { continue }
                var editRange = sourceRange
                if needsFlexion && !preserveSourceFlexionAnchor {
                    guard let heard, heard.lowercased() == proposed.lowercased() || technologyConfirmed,
                          !source[old].contains(where: { RecognitionConsensus.isSensitiveAtCut($0.key) }),
                          rawCorroboration == nil,
                          let acoustic, corroboration == acoustic, matchesInEvidence.count == 1, let heardSpan = matchesInEvidence.first,
                          let flexion = agreedAdjacentFlexion(original: original, source: source, old: old,
                              candidate: candidate, decoded: decoded, span: span,
                              acoustic: acoustic, evidence: evidence, heard: heardSpan, lexicon: lexicon) else { continue }
                    editRange = flexion.range
                    replacement = flexion.before + replacement + flexion.after
                }
                if !edits.contains(where: { $0.0 == editRange && $0.1 == replacement }) {
                    edits.append((editRange, replacement))
                }
            }
        }
        // Independent occurrences can be supported in the same utterance.
        // Reject competing proposals for one interval, rather than discarding
        // every valid correction merely because there are two of them.
        let ordered = edits.sorted { $0.0.lowerBound < $1.0.lowerBound }
        guard (1...3).contains(ordered.count),
              zip(ordered, ordered.dropFirst()).allSatisfy({ $0.0.upperBound <= $1.0.lowerBound }) else { return nil }
        var revised = original
        for (range, replacement) in ordered.reversed() { revised.replaceSubrange(range, with: replacement) }
        return revised
    }

    /// Some acoustic outputs join an acronym to its case ending with a hyphen.
    /// Normalize only a complete explicit base; a truncated 2G stays 2G.
    private static func acousticVocabularyText(_ text: String, vocabulary: String) -> String {
        var result = acousticText(text)
        for term in terms(in: vocabulary) where AbbreviationFamilies.isBase(term) {
            let aliases = AbbreviationFamilies.aliases(for: term).map(NSRegularExpression.escapedPattern).joined(separator: "|")
            let endings = AbbreviationFamilies.caseEndings.joined(separator: "|")
            let pattern = #"(?i)(?<![\p{L}\p{N}])("# + aliases + ")[-‐‑](" + endings + #")(?![\p{L}\p{N}])"#
            result = result.replacingOccurrences(of: pattern, with: "$1'$2", options: .regularExpression)
        }
        return RecognitionVocabulary.apply(to: result, vocabulary: vocabulary)
    }

    /// A nearby word can also be malformed, so immediate anchors need not
    /// match. Two independent decodes must agree on the exact dictionary form;
    /// unique unchanged word pairs on both sides locate its phonetic source.
    /// Only that source interval changes; skipped surrounding words survive.
    static func revisedAnchoredDictionaryText(original: String, candidate: String, corroboration: String,
                                               retry: Retry, vocabulary: String, candidateFromIndependentAudio: Bool = false,
                                               rawCorroboration: String? = nil) -> String? {
        guard !retry.isNeighborEcho(candidate), MeetingSpeechText.accepts(candidate), MeetingSpeechText.accepts(corroboration) else { return nil }
        let candidate = candidateFromIndependentAudio ? acousticVocabularyText(candidate, vocabulary: vocabulary) : candidate
        let acoustic = acousticVocabularyText(corroboration, vocabulary: vocabulary)
        let rawAcoustic = rawCorroboration.map { acousticVocabularyText($0, vocabulary: vocabulary) }
        let source = tokens(original), proposed = tokens(candidate), evidence = tokens(acoustic)
        let rawEvidence = tokens(rawAcoustic ?? "")
        guard isMostlyRussian(source), isMostlyRussian(proposed) else { return nil }
        let prepared = preparedLexicon(for: vocabulary)
        let lexicon = prepared.rawTerms
        func anchorWordKey(_ key: String) -> String {
            switch key {
            case "эта": return "это"
            case "некое": return "некая"
            case "наше": return "наша"
            case "ваше": return "ваша"
            default: return key
            }
        }
        func pairs(_ words: [Token], text: String, span: Range<Int>, before: Bool, stoppingAt term: String) -> Set<String> {
            guard words.count >= 2 else { return [] }
            var result: Set<String> = []
            let indices = before
                ? Array(stride(from: span.lowerBound - 2, through: max(0, span.lowerBound - 7), by: -1))
                : Array(stride(from: span.upperBound, through: min(words.count - 2, span.upperBound + 5), by: 1))
            for index in indices {
                if isTermForm(words[index].text, of: term) || isTermForm(words[index + 1].text, of: term) {
                    break
                }
                let separator = text[words[index].range.upperBound..<words[index + 1].range.lowerBound]
                guard !separator.isEmpty, separator.allSatisfy({ $0.isWhitespace && !$0.isNewline }) else { continue }
                let keys = [anchorWordKey(words[index].key), anchorWordKey(words[index + 1].key)]
                // Uniqueness belongs to the complete bounded alignment below;
                // an ordinary pair can repeat elsewhere in a long utterance.
                result.insert(keys.joined(separator: " "))
            }
            return result
        }
        var revisions: [String] = []
        for start in proposed.indices {
            for width in [1, 3] where start + width <= proposed.count {
                let span = start..<(start + width)
                let proposedRange = range(in: proposed, span)
                let phrase = String(candidate[proposedRange])
                guard phrase.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || ",-'’".contains($0) }),
                      span.allSatisfy({ safe($0..<($0 + 1), in: proposed, text: candidate) }) else { continue }
                let targetTerm: String?
                if width == 1 {
                    targetTerm = retry.terms.first(where: {
                        retry.established.contains($0)
                            && (RecognitionVocabulary.numericForms(for: $0) != nil
                                || (isLatinInitialism($0) && $0.count >= 3)
                                || $0.filter(\.isLetter).count >= 5)
                            && isTermForm(proposed[span.upperBound - 1].text, of: $0)
                    })
                } else {
                    targetTerm = retry.terms.first(where: {
                        retry.established.contains($0)
                            && RecognitionVocabulary.numericForms(for: $0) != nil
                            && isTermForm(proposed[span.upperBound - 1].text, of: $0)
                    })
                }
                guard let targetTerm else { continue }
                let isNumericTerm = RecognitionVocabulary.numericForms(for: targetTerm) != nil
                var replacing: Set<String> = [targetTerm]
                var leadingTerm: String?
                if width == 3 {
                    guard boundaryPrepositions.contains(proposed[start + 1].key),
                          let firstTerm = lexicon.first(where: { $0 != targetTerm && isTermForm(proposed[start].text, of: $0) }) else { continue }
                    replacing.insert(firstTerm)
                    leadingTerm = firstTerm
                }
                let keys = proposed[span].map(\.key)
                guard evidence.count >= width else { continue }
                let observed = (0...(evidence.count - width)).compactMap { index -> (start: Int, boundaryVaries: Bool)? in
                    if evidence[index..<(index + width)].map(\.key) == keys { return (index, false) }
                    // A first-pass acoustic spelling can resolve a split case
                    // ending/preposition only when the other decoder retains
                    // both exact names and the same numeric case ending.
                    guard candidateFromIndependentAudio, width == 3, let leadingTerm,
                          isTermForm(evidence[index].text, of: leadingTerm),
                          evidence[index + 2].key == proposed[start + 2].key,
                          evidence[index + 1].key.count <= 3,
                          !boundaryPrepositions.contains(evidence[index + 1].key), !markers.contains(evidence[index + 1].key),
                          let distance = phoneticDistance(String(acoustic[range(in: evidence, index..<(index + 2))]),
                              String(candidate[range(in: proposed, start..<(start + 2))]), term: targetTerm), distance <= 1 else { return nil }
                    return (index, true)
                }
                let proposedLeft = pairs(proposed, text: candidate, span: span, before: true, stoppingAt: targetTerm)
                let proposedRight = pairs(proposed, text: candidate, span: span, before: false, stoppingAt: targetTerm)
                let anchoredObservations = observed.compactMap { observation -> (observation: (start: Int, boundaryVaries: Bool), left: Set<String>, right: Set<String>)? in
                    let heardStart = observation.start
                    let heardSpan = heardStart..<(heardStart + width)
                    guard heardSpan.allSatisfy({ safe($0..<($0 + 1), in: evidence, text: acoustic) }) else { return nil }
                    let left = proposedLeft.intersection(pairs(evidence, text: acoustic, span: heardSpan, before: true, stoppingAt: targetTerm))
                    let right = proposedRight.intersection(pairs(evidence, text: acoustic, span: heardSpan, before: false, stoppingAt: targetTerm))
                    guard !left.isEmpty, !right.isEmpty else { return nil }
                    return (observation, left, right)
                }
                guard anchoredObservations.count == 1, let matched = anchoredObservations.first else { continue }
                let observation = matched.observation
                let left = matched.left
                let right = matched.right
                let heardSpan = observation.start..<(observation.start + width)
                let heardPhrase = String(acoustic[range(in: evidence, heardSpan)])
                let effectiveRawHeardPhrase: String?
                if let rawAcoustic {
                    var rawMatches: [Range<Int>] = []
                    for rawStart in rawEvidence.indices {
                        for rawWidth in 1...3 where rawStart + rawWidth <= rawEvidence.count {
                            let rawSpan = rawStart..<(rawStart + rawWidth)
                            guard rawSpan.allSatisfy({ safe($0..<($0 + 1), in: rawEvidence, text: rawAcoustic) }),
                                  !left.isDisjoint(with: pairs(rawEvidence, text: rawAcoustic, span: rawSpan, before: true, stoppingAt: targetTerm)),
                                  !right.isDisjoint(with: pairs(rawEvidence, text: rawAcoustic, span: rawSpan, before: false, stoppingAt: targetTerm)) else { continue }
                            rawMatches.append(rawSpan)
                        }
                    }
                    effectiveRawHeardPhrase = rawMatches.count == 1 ? String(rawAcoustic[range(in: rawEvidence, rawMatches[0])]) : nil
                } else {
                    effectiveRawHeardPhrase = heardPhrase
                }
                if TermComponents.cached(term: targetTerm).isMultiComponent {
                    let spokenAliases = TechnologyVocabulary.curatedSpokenAliases(for: targetTerm)
                    guard let rawPhrase = effectiveRawHeardPhrase,
                          isTermForm(rawPhrase, of: targetTerm)
                              || (TermComponents.spanConfirmsAddedComponents(
                                      sourceSpan: rawPhrase,
                                      term: targetTerm,
                                      spokenAliases: spokenAliases
                                  ) && isSpanCompatibleWithGlossaryTerm(
                                      rawPhrase,
                                      term: targetTerm,
                                      explicitInflectedTerms: prepared.inflectedTerms,
                                      explicitCanonicalByForm: prepared.canonicalByForm
                                  )) else {
                        continue
                    }
                }
                var matches: [Range<Int>] = []
                for oldStart in source.indices {
                    for oldWidth in 1...3 where oldStart + oldWidth <= source.count {
                        let old = oldStart..<(oldStart + oldWidth)
                        let previous = String(original[range(in: source, old)])
                        guard safe(old, in: source, text: original), previous != phrase,
                              !RecognitionConsensus.isNumberWord(source[oldStart].key),
                              !source[old].contains(where: { $0.text.first?.isNumber == true }),
                              (isNumericTerm || !source[old].contains(where: {
                                  TranscriptTerms.isKnownEntityForm($0.key) || TranscriptTerms.hasRussianSurnameEnding($0.key)
                              })),
                              !(width == 3 && source[old].contains(where: {
                                  boundaryPrepositions.contains($0.key) && $0.key != proposed[start + 1].key
                              })),
                              !left.isDisjoint(with: pairs(source, text: original, span: old, before: true, stoppingAt: targetTerm)),
                              !right.isDisjoint(with: pairs(source, text: original, span: old, before: false, stoppingAt: targetTerm)),
                              !lexicon.contains(where: { other in
                                  !replacing.contains(other)
                                      && !replacing.contains(where: { RecognitionVocabulary.contains(other, in: $0) }) // perf-checked: existing tech debt — splice checks replacement text
                                      && RecognitionVocabulary.contains(other, in: previous) // perf-checked: existing tech debt — splice checks the preceding text
                              }),
                              let distance = phoneticDistance(previous, phrase, term: targetTerm), distance <= (width == 1 ? 3 : 1) else { continue }
                        if oldWidth >= 2 {
                            let prevTokens = tokens(previous)
                            let phraseTokens = tokens(phrase)
                            if prevTokens.count >= 2 {
                                if AbbreviationFamilies.isRussianFunctionWord(prevTokens[0].key),
                                   phraseTokens.first?.key != prevTokens[0].key { continue }
                                if AbbreviationFamilies.isRussianFunctionWord(prevTokens[prevTokens.count - 1].key),
                                   phraseTokens.last?.key != prevTokens[prevTokens.count - 1].key { continue }
                            }
                        }
                        if !isTermForm(previous, of: targetTerm),
                           !isSpanCompatibleWithGlossaryTerm(
                               previous,
                               term: targetTerm,
                               explicitInflectedTerms: prepared.inflectedTerms,
                               explicitCanonicalByForm: prepared.canonicalByForm
                           ) {
                            guard let rawPhrase = effectiveRawHeardPhrase, isTermForm(rawPhrase, of: targetTerm) else { continue }
                        }
                        if observation.boundaryVaries {
                            guard oldWidth == 2, distance == 0,
                                  original[source[oldStart].range.upperBound..<source[oldStart + 1].range.lowerBound]
                                    .contains(where: { "-‐‑".contains($0) }) else { continue }
                        }
                        matches.append(old)
                    }
                }
                guard matches.count == 1, let old = matches.first else { continue }
                var revision = original
                revision.replaceSubrange(range(in: source, old), with: phrase)
                revisions.append(revision)
            }
        }
        return mergeIndependentRevisions(original: original, revisions: revisions)
    }

    static func canReviseTechnicalTerm(original: String, corroboration: String, term: String,
                                       sourceRange: Range<String.Index>, vocabulary: String) -> Bool {
        technicalTermEvidence(original: original, corroboration: corroboration, term: term,
            sourceRange: sourceRange, vocabulary: vocabulary) != nil
    }

    private static func technicalTermEvidence(original: String, corroboration: String, term: String,
                                              sourceRange: Range<String.Index>, vocabulary: String)
        -> (left: [String], right: [String])? {
        guard MeetingSpeechText.accepts(corroboration) else { return nil }
        let source = tokens(original), evidence = tokens(corroboration)
        let indices = source.indices.filter { sourceRange.overlaps(source[$0].range) }
        guard let first = indices.first, let last = indices.last, indices.count <= 3,
              range(in: source, first..<(last + 1)) == sourceRange,
              source[first...last].allSatisfy({ isRussianWord($0.text) }),
              safe(first..<(last + 1), in: source, text: original),
              let (left, right) = anchors(around: first..<(last + 1), in: source),
              matches(in: source, left: left, right: right) == [first..<(last + 1)] else { return nil }
        let observed = matches(in: evidence, left: left, right: right)
        guard observed.count == 1, let heard = observed.first, heard.count == 1,
              safe(heard, in: evidence, text: corroboration) else { return nil }
        let spelling = evidence[heard.lowerBound].text
        guard !terms(in: vocabulary).contains(where: { $0 != term && isTermForm(spelling, of: $0) }) else { return nil }
        let letters: [Character] = Array(spelling)
        let expected: [Character] = Array(term)
        let same = RecognitionVocabulary.contains(term, in: spelling)
        var compatibleLetters: Bool = letters.count == expected.count && spelling == spelling.uppercased()
        var differences: Int = 0
        if compatibleLetters {
            for index in letters.indices {
                let observedLetter: Character = letters[index]
                let expectedLetter: Character = expected[index]
                if observedLetter != expectedLetter {
                    differences += 1
                    if observedLetter != "T" || expectedLetter != "2" {
                        compatibleLetters = false
                        break
                    }
                }
            }
        }
        let digitSound: Bool = compatibleLetters && differences == 1
        return same || digitSound ? (left, right) : nil
    }

    /// The caller nominates a rare Cyrillic spelling using the bounded domain
    /// lexicon. A fresh single-term prompt may repair only that exact interval,
    /// with unchanged unique anchors and a compatible independent observation.
    static func revisedTechnicalTerm(original: String, candidate: String, corroboration: String,
                                      term: String, sourceRange: Range<String.Index>, vocabulary: String) -> String? {
        guard MeetingSpeechText.accepts(candidate),
              let (left, right) = technicalTermEvidence(original: original, corroboration: corroboration, term: term,
                  sourceRange: sourceRange, vocabulary: vocabulary) else { return nil }
        let proposed = tokens(candidate)
        let found = matches(in: proposed, left: left, right: right)
        guard found.count == 1, let replacementSpan = found.first,
              safe(replacementSpan, in: proposed, text: candidate) else { return nil }
        let replacement = String(candidate[range(in: proposed, replacementSpan)])
        guard replacement == term else { return nil }
        var result = original
        result.replaceSubrange(sourceRange, with: replacement)
        return result
    }

    static func isWordRichShortTurn(_ text: String, duration: Double) -> Bool {
        (0.85..<2).contains(duration) && (4...6).contains(RussianRecognition.words(text).count)
    }

    /// Every input was independently checked against the same frozen source.
    /// Combining intervals does not make one correction evidence for another.
    /// A broader verified interval may preserve an earlier replacement at the
    /// same source edge. Conflicting overlapping alternatives keep the first.
    static func mergeIndependentRevisions(original: String, revisions: [String]) -> String? {
        var edits: [(Range<String.Index>, String)] = []
        let characters = Array(original)
        func wordCharacter(_ value: Character) -> Bool {
            value.isLetter || value.isNumber || "_'’".contains(value)
                || value.unicodeScalars.contains(where: CharacterSet.nonBaseCharacters.contains)
        }
        func preservesPrefix(_ spelling: String, in replacement: String) -> Bool {
            guard !spelling.isEmpty, replacement.hasPrefix(spelling) else { return false }
            return replacement.dropFirst(spelling.count).first.map { !wordCharacter($0) } ?? true
        }
        func preservesSuffix(_ spelling: String, in replacement: String) -> Bool {
            guard !spelling.isEmpty, replacement.hasSuffix(spelling) else { return false }
            return replacement.dropLast(spelling.count).last.map { !wordCharacter($0) } ?? true
        }
        for revision in revisions where revision != original {
            var prefix = zip(original, revision).prefix { $0 == $1 }.count
            var suffix = zip(original.dropFirst(prefix).reversed(), revision.dropFirst(prefix).reversed())
                .prefix { $0 == $1 }.count
            // Keep the complete earlier spelling, including any unchanged
            // case ending that character-level differences would trim away.
            while prefix > 0, prefix < characters.count,
                  wordCharacter(characters[prefix - 1]), wordCharacter(characters[prefix]) { prefix -= 1 }
            while suffix > 0, characters.count - suffix > 0,
                  wordCharacter(characters[characters.count - suffix - 1]), wordCharacter(characters[characters.count - suffix]) { suffix -= 1 }
            let lower = original.index(original.startIndex, offsetBy: prefix)
            let upper = original.index(original.endIndex, offsetBy: -suffix)
            let range = lower..<upper
            guard !range.isEmpty else { continue }
            let replacement = String(revision.dropFirst(prefix).dropLast(suffix))
            let overlaps = edits.indices.filter { edits[$0].0.overlaps(range) }
            guard overlaps.allSatisfy({ index in
                let (previous, spelling) = edits[index]
                guard range != previous, range.lowerBound <= previous.lowerBound,
                      range.upperBound >= previous.upperBound else { return false }
                return (range.lowerBound == previous.lowerBound && preservesPrefix(spelling, in: replacement))
                    || (range.upperBound == previous.upperBound && preservesSuffix(spelling, in: replacement))
            }) else { continue }
            for index in overlaps.reversed() { edits.remove(at: index) }
            edits.append((range, replacement))
        }
        guard !edits.isEmpty else { return nil }
        var result = original
        for (range, replacement) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }

    static func wordRichShortTurn(original: String, candidate: String, corroboration: String,
                                  duration: Double, vocabulary: String) -> String? {
        guard isWordRichShortTurn(original, duration: duration) else { return nil }
        return RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: corroboration, vocabulary: vocabulary, allowShortTurn: true)
    }

    private static func termWithLeadingWord(_ text: String, term: String, atStart: Bool) -> Bool {
        let words = tokens(text)
        guard words.count >= 2, let first = words.first else { return false }
        let isName = atStart && first.text == first.text.capitalized && first.text.count >= 2
            && isRussianWord(first.text) && term == term.capitalized && isRussianWord(term)
        let isPreposition = isLatinInitialism(term) && boundaryPrepositions.contains(first.key)
        guard isName || isPreposition else { return false }
        let separator = text[first.range.upperBound..<words[1].range.lowerBound]
        return !separator.isEmpty && separator.allSatisfy { $0.isWhitespace && !$0.isNewline }
            && isTermForm(String(text[words[1].range.lowerBound...]), of: term)
    }

    private static func closeLeadingTermEdit(previous: String, proposed: String, term: String) -> Bool {
        let old = tokens(previous), new = tokens(proposed)
        guard let first = old.first, let leading = new.first else { return false }
        if isLatinInitialism(term), boundaryPrepositions.contains(leading.key) {
            // Preserve a competing written acronym or a different preposition.
            guard !old.contains(where: { token in
                token.text.count >= 2 && token.text == token.text.uppercased()
                    && token.text.allSatisfy(\.isLetter) && token.text != term
            }), !boundaryPrepositions.contains(first.key) || first.key == leading.key else { return false }
            let oldCore = first.key == leading.key ? old.dropFirst().map(\.text).joined(separator: " ") : previous
            return phoneticDistance(oldCore, term, term: term).map { $0 <= 2 } ?? false
        }
        // A normal pair of names is meaningful text, even if another
        // acoustically similar person is in the glossary.
        guard !old.dropFirst().contains(where: { token in
            isRussianWord(token.text) && token.text == token.text.capitalized
                && !new.contains(where: { $0.key == token.key })
        }) else { return false }
        if old.count == 2, first.key == leading.key {
            return phoneticDistance(old[1].text, new[1].text, term: term).map { $0 <= 2 } ?? false
        }
        // A split name can cross word boundaries, but must retain its audible
        // onset and remain close over the whole span.
        let previousKeys = phoneticKeys(previous, term: term), proposedKeys = phoneticKeys(proposed, term: term)
        return previousKeys.contains { before in
            proposedKeys.contains { after in
                guard before.prefix(3) == after.prefix(3), min(before.count, after.count) >= 6 else { return false }
                let distance = editDistance(before, after)
                return distance <= 6 && distance * 2 <= max(before.count, after.count)
            }
        }
    }

    private static func uniqueBoundaryAnchor(left: [String], right: [String], in words: [Token],
                                             allowingFlexion: Bool = false) -> Bool {
        guard left.count <= 1 || right.count <= 1 else { return true }
        let anchor = left.count <= 1 ? right : left
        let keys = words.map(\.key)
        return anchor.count == 3 && keys.indices.filter { start in
            keys[start...].starts(with: anchor) { word, expected in
                word == expected || (allowingFlexion && RecognitionConsensus.isFlexionAnchor(word, expected))
            }
        }.count == 1
    }

    /// At a cut, require three independently heard words to the right and
    /// the closest word to the left. Only a terminal term may be replaced.
    static func revisedAcrossBoundary(original: String, candidate: String, corroboration: String,
                                      continuation: Continuation, retry: Retry, vocabulary: String) -> String? {
        guard !retry.isNeighborEcho(candidate), MeetingSpeechText.accepts(candidate),
              MeetingSpeechText.accepts(corroboration) else { return nil }
        let source = tokens(original)
        let joined = tokens(original + continuation.suffix)
        let proposed = tokens(candidate), acoustic = tokens(corroboration)
        let right = tokens(continuation.suffix).map(\.key)
        let lexicon = terms(in: vocabulary)
        guard source.count >= 4, right.count == 3 else { return nil }
        func anchored(_ text: String, words: [Token], left: [String]) -> String? {
            let ranges = matches(in: words, left: left, right: right)
            guard ranges.count == 1, let span = ranges.first, safe(span, in: words, text: text) else { return nil }
            return String(text[range(in: words, span)])
        }
        func termForm(_ value: String, term: String) -> String? {
            let words = tokens(value)
            let prefix = words.first?.key == "и" && words.count > 1 ? "и " : ""
            let core = prefix.isEmpty ? value : String(value[words[1].range.lowerBound...])
            let canonical = RecognitionVocabulary.apply(to: core, vocabulary: term)
            return isTermForm(canonical, of: term) ? prefix + canonical : nil
        }
        var edits: [(Range<String.Index>, String)] = []
        for width in 1...3 {
            let old = (source.count - width)..<source.count
            let left = [source[old.lowerBound - 1].key]
            guard matches(in: joined, left: left, right: right) == [old],
                  safe(old, in: source, text: original),
                  let suggestion = anchored(candidate, words: proposed, left: left),
                  let heard = anchored(corroboration, words: acoustic, left: left) else { continue }
            for term in retry.terms {
                guard let replacement = termForm(suggestion, term: term), let observed = termForm(heard, term: term),
                      RussianRecognition.words(replacement) == RussianRecognition.words(observed),
                      preservesTerms(source, old, text: original, lexicon: lexicon, replacing: term) else { continue }
                let span = range(in: source, old)
                let previous = String(original[span])
                let addsConjunction = replacement.hasPrefix("и ")
                guard addsConjunction || !previous.hasPrefix("и ") else { continue }
                let previousCore = previous.hasPrefix("и ") ? String(previous.dropFirst(2)) : previous
                let replacementCore = addsConjunction ? String(replacement.dropFirst(2)) : replacement
                guard let distance = phoneticDistance(previousCore, replacementCore, term: term), distance <= 3 else { continue }
                if previous != replacement { edits.append((span, replacement)) }
            }
        }
        guard edits.count == 1, let (span, replacement) = edits.first else { return nil }
        var result = original
        result.replaceSubrange(span, with: replacement)
        return result
    }

    /// The first pass can preserve the initialism while the independently
    /// re-decoded audio preserves the adjacent preposition and Russian word.
    static func reconcileObservedInitialismBoundary(original: String, independent: String,
                                                      retry: Retry, vocabulary: String) -> String? {
        let source = tokens(original), evidence = tokens(independent)
        guard source.count >= 6, isMostlyRussian(source), isMostlyRussian(evidence),
              MeetingSpeechText.accepts(independent) else { return nil }
        let lexicon = terms(in: vocabulary)
        var edits: [(Range<String.Index>, String)] = []
        for index in 2..<(source.count - 3) {
            let first = source[index], suffix = source[index + 1]
            let term = first.text
            let join = original[first.range.upperBound..<suffix.range.lowerBound]
            let span = index..<(index + 2)
            guard isLatinInitialism(term), retry.terms.contains(term), lexicon.contains(term),
                  isRussianWord(suffix.text), join.count == 1, let hyphen = join.first, "-‐‑".contains(hyphen),
                  safe(span, in: source, text: original), preservesTerms(source, span, text: original, lexicon: lexicon, replacing: term),
                  let (left, right) = anchors(around: span, in: source), matches(in: source, left: left, right: right) == [span] else { continue }
            let aligned = matches(in: evidence, left: left, right: right)
            guard aligned.count == 1, let heard = aligned.first, heard.count == 2,
                  safe(heard, in: evidence, text: independent) else { continue }
            let preposition = evidence[heard.lowerBound], word = evidence[heard.lowerBound + 1]
            let separator = independent[preposition.range.upperBound..<word.range.lowerBound]
            guard boundaryPrepositions.contains(preposition.key), isRussianWord(word.text), !separator.isEmpty,
                  separator.allSatisfy({ $0.isWhitespace && !$0.isNewline }),
                  let suffixDistance = phoneticDistance(suffix.text, word.text, term: term), suffixDistance <= 3 else { continue }
            let sourceRange = range(in: source, span)
            let replacement = term + " " + preposition.text + " " + word.text
            guard let distance = phoneticDistance(String(original[sourceRange]), replacement, term: term), distance <= 3 else { continue }
            edits.append((sourceRange, replacement))
        }
        guard edits.count == 1, let (range, replacement) = edits.first else { return nil }
        var revised = original
        revised.replaceSubrange(range, with: replacement)
        return revised
    }

    private static let boundaryPrepositions: Set<String> = ["в", "во", "к", "ко", "с", "со", "у", "о", "об", "на", "за", "по", "для", "про"]

    /// Both unprompted observations must come from differently bounded audio
    /// windows. They attest to the letters; the established term supplies spelling.
    static func disambiguateInitialismEnding(original: String, candidate: String, unprompted: [String],
                                             retry: Retry, vocabulary: String) -> String? {
        guard unprompted.count == 2, !retry.isNeighborEcho(candidate),
              let site = initialismEndingSite(in: original, retry: retry),
              !hasLetterDictation(candidate), unprompted.allSatisfy({ !hasLetterDictation($0) }) else { return nil }
        let lexicon = terms(in: vocabulary)
        let source = tokens(original), proposed = tokens(candidate)
        let combined = site.term + "M", replacement = site.term + "'ем"
        guard !initialismSpellings(lexicon).contains(combined),
              preservesTerms(source, site.span, text: original, lexicon: lexicon, replacing: site.term),
              MeetingSpeechText.accepts(candidate), isMostlyRussian(proposed) else { return nil }
        let candidateMatches = matches(in: proposed, left: site.left, right: site.right, maximumWidth: max(3, site.term.count))
        guard candidateMatches.count == 1, let matched = candidateMatches.first,
              spellsInitialismEnding(candidate, words: proposed[matched], term: site.term, replacement: replacement),
              safe(matched, in: proposed, text: candidate),
              !hasCompetingInitialism(combined, in: proposed, outside: matched),
              unprompted.allSatisfy({ hearsSeparateInitialismLetters($0, site: site) }) else { return nil }
        var revised = original
        revised.replaceSubrange(range(in: source, site.span), with: replacement)
        return revised
    }

    private static func spellsInitialismEnding(_ text: String, words: ArraySlice<Token>, term: String, replacement: String) -> Bool {
        if words.count == 1 { return words.first?.text == replacement }
        let letters = term.map(String.init)
        guard words.count == letters.count, words.dropLast().map(\.text) == Array(letters.dropLast()),
              let last = letters.last, words.last?.text == last + "'ем" else { return false }
        return zip(words, words.dropFirst()).allSatisfy { left, right in
            let separator = text[left.range.upperBound..<right.range.lowerBound]
            return !separator.isEmpty && separator.allSatisfy { $0.isWhitespace && !$0.isNewline }
        }
    }

    private struct InitialismEndingSite {
        let term: String
        let span: Range<Int>
        let left: [String]
        let right: [String]
    }

    private static func initialismEndingSite(in original: String, retry: Retry) -> InitialismEndingSite? {
        guard !retry.endingSites.isEmpty, !hasLetterDictation(original),
              !(retry.neighbors.preceding + retry.neighbors.following).contains(where: hasLetterDictation) else { return nil }
        let source = tokens(original)
        guard source.count >= 5, isMostlyRussian(source) else { return nil }
        var sites: [InitialismEndingSite] = []
        for index in 2..<(source.count - 2) {
            let text = source[index].text
            guard let term = retry.endingSites[text] else { continue }
            let combined = term + "M"
            let span = index..<(index + 1)
            guard !retry.competingEndings.contains(combined),
                  !hasCompetingInitialism(combined, in: source, outside: span),
                  !hasDirectLetterDictation(before: source[index].range.lowerBound, in: original),
                  safe(span, in: source, text: original),
                  let (left, right) = anchors(around: span, in: source), matches(in: source, left: left, right: right) == [span] else { continue }
            sites.append(InitialismEndingSite(term: term, span: span, left: left, right: right))
        }
        return sites.count == 1 ? sites.first : nil
    }

    private static func endingStem(_ text: String) -> String? {
        guard text.hasSuffix("М"), text == text.uppercased(), text.allSatisfy(\.isLetter),
              let stem = String(text.dropLast()).applyingTransform(.toLatin, reverse: false),
              isLatinInitialism(stem) else { return nil }
        return stem
    }

    private static func hearsSeparateInitialismLetters(_ text: String, site: InitialismEndingSite) -> Bool {
        let evidence = tokens(text)
        let expected = site.term.map(String.init)
        guard MeetingSpeechText.accepts(text), isMostlyRussian(evidence) else { return false }
        let aligned = matches(in: evidence, left: site.left, right: site.right, maximumWidth: expected.count + 1)
        guard aligned.count == 1, let span = aligned.first, span.count == expected.count + 1,
              let last = evidence[span].last, ["M", "m", "М", "м"].contains(last.text),
              evidence[span].dropLast().map(\.text) == expected,
              !hasCompetingInitialism(site.term + "M", in: evidence, outside: span) else { return false }
        let letterRange = range(in: evidence, span)
        guard !TranscriptOrthography.literalRanges(in: text).contains(where: {
            NSIntersectionRange($0, NSRange(letterRange, in: text)).length > 0
        }) else { return false }
        return zip(evidence[span], evidence[span].dropFirst()).allSatisfy { left, right in
            let separator = text[left.range.upperBound..<right.range.lowerBound]
            return !separator.isEmpty && separator.allSatisfy { $0.isWhitespace && !$0.isNewline }
        }
    }

    private static let initialismHomoglyphs: [Character: Character] = [
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P",
        "С": "C", "Т": "T", "У": "Y", "Х": "X", "І": "I", "Ј": "J", "Ѕ": "S",
    ]

    private static func foldedInitialism(_ text: String) -> String {
        String(text.prefix(while: { $0 != "'" && $0 != "’" }).uppercased().map { initialismHomoglyphs[$0] ?? $0 })
    }

    private static func hasCompetingInitialism(_ combined: String, in words: [Token], outside span: Range<Int>) -> Bool {
        words.indices.contains { !span.contains($0) && foldedInitialism(words[$0].text) == combined }
    }

    private static func initialismSpellings(_ texts: [String]) -> Set<String> {
        Set(texts.flatMap(tokens).map { foldedInitialism($0.text) }.filter {
            (3...7).contains($0.count) && $0.utf8.allSatisfy { (65...90).contains($0) }
        })
    }

    private static let letterDictation = try! NSRegularExpression(pattern:
        #"(?i)\b(?:по\s+буквам|продиктуй(?:те)?|(?:введи(?:те)?|нажми(?:те)?|набери(?:те)?|напечатай(?:те)?)\b[^\n.!?…]{0,60}\b(?:клавиш\p{L}*|букв(?:а|у|ы|ами|ах|ам)|символ\p{L}*|enter|esc(?:ape)?|shift|ctrl|alt|tab|backspace))\b"#)

    private static func hasLetterDictation(_ text: String) -> Bool {
        letterDictation.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let directLetterDictation = try! NSRegularExpression(pattern:
        #"(?i)\b(?:введи|набери|нажми|напечатай|напиши|вставь|впиши|продиктуй)(?:те)?\b[\p{Zs}\t,:—–-]*(?:(?:пожалуйста|сейчас|затем|сначала)\b[\p{Zs}\t,:—–-]*){0,2}$"#)

    private static func hasDirectLetterDictation(before target: String.Index, in text: String) -> Bool {
        directLetterDictation.firstMatch(in: text, range: NSRange(text.startIndex..<target, in: text)) != nil
    }

    static func reconcilePhoneticBoundary(original: String, corroboration: String, unprompted: [String],
                                          retry: Retry, vocabulary: String) -> String? {
        guard unprompted.count == 2, unprompted.allSatisfy({ !retry.isNeighborEcho($0) }) else { return nil }
        let source = tokens(original), acoustic = tokens(corroboration), lexicon = terms(in: vocabulary)
        var edits: [(Range<String.Index>, String)] = []
        for term in retry.terms where retry.phoneticTerms.contains(term) && isLatinInitialism(term) {
            let leads = phoneticKeys(term, term: term).filter { $0.count >= 2 && isRussianWord($0) }
            for span in phoneticBoundarySites(in: original, corroboration: corroboration, term: term) {
                guard preservesTerms(source, span, text: original, lexicon: lexicon, replacing: term),
                      let (left, right) = anchors(around: span, in: source) else { continue }
                let aligned = matches(in: acoustic, left: left, right: right)
                guard aligned.count == 1, let heard = aligned.first, heard.count == 2,
                      safe(heard, in: acoustic, text: corroboration) else { continue }
                let prep = acoustic[heard.lowerBound], word = acoustic[heard.lowerBound + 1]
                let observations = unprompted.compactMap { text -> String? in
                    let words = tokens(text), aligned = matches(in: words, left: left, right: right)
                    guard aligned.count == 1, let match = aligned.first, safe(match, in: words, text: text) else { return nil }
                    return String(text[range(in: words, match)])
                }
                guard observations.count == 2, observations.allSatisfy({
                    phoneticBoundary($0, term: term, preposition: prep.text, word: word.text, sameInitial: false)
                }), observations.contains(where: { text in
                    phoneticKeys(text, term: term).contains { observed in
                        leads.contains { observed.hasPrefix($0) && observed.count >= $0.count + 3 }
                    }
                }) else { continue }
                edits.append((range(in: source, span), term + " " + prep.text + " " + word.text))
            }
        }
        guard edits.count == 1, let (span, replacement) = edits.first else { return nil }
        var result = original
        result.replaceSubrange(span, with: replacement)
        return result
    }

    /// A contextual phonetic match can schedule a probe. It cannot supply
    /// the missing acronym when the independent recognizer heard only the preposition.
    private static func phoneticBoundarySites(in original: String, corroboration: String, term: String) -> [Range<Int>] {
        let source = tokens(original), acoustic = tokens(corroboration)
        guard acoustic.count >= 6 else { return [] }
        return (2..<(acoustic.count - 3)).compactMap { index in
            let span = index..<(index + 2)
            let preposition = acoustic[index], word = acoustic[index + 1]
            guard boundaryPrepositions.contains(preposition.key), isRussianWord(word.text),
                  safe(span, in: acoustic, text: corroboration),
                  let (left, right) = anchors(around: span, in: acoustic),
                  matches(in: acoustic, left: left, right: right) == [span] else { return nil }
            let aligned = matches(in: source, left: left, right: right)
            guard aligned.count == 1, let old = aligned.first, old.count <= 2,
                  safe(old, in: source, text: original),
                  phoneticBoundary(String(original[range(in: source, old)]), term: term,
                                   preposition: preposition.text, word: word.text) else { return nil }
            return old
        }
    }

    private static func phoneticBoundary(_ previous: String, term: String, preposition: String, word: String,
                                         sameInitial: Bool = true) -> Bool {
        let old = tokens(previous)
        guard old.count <= 2, let tail = old.last, isRussianWord(tail.text), tail.key != word.lowercased(),
              let tailDistance = phoneticDistance(tail.text, preposition + " " + word, term: term, sameInitial: false),
              tailDistance <= 4,
              let distance = phoneticDistance(previous, term + " " + preposition + " " + word, term: term, sameInitial: sameInitial) else { return false }
        return distance <= 3
    }

    private static func ordinaryNumericSpan(_ range: Range<String.Index>, in text: String) -> Bool {
        let literalMarkers = "/\\@_#~`"
        let before = text[..<range.lowerBound].last
        let after = text[range.upperBound...].first
        return !(before.map { literalMarkers.contains($0) } ?? false)
            && !(after.map { literalMarkers.contains($0) } ?? false)
            && !text[range].contains(where: literalMarkers.contains)
    }

    /// The first pass already supplies the ending; the independent decode
    /// supplies the complete number and base. A fresh acoustic candidate must
    /// confirm that same ending. Only a single doubled stem consonant may be
    /// removed, never arbitrary phonetic substitutions or numeral changes.
    private static func primarySupportsNumericEnding(previous: String, proposed: String, heard: String?,
                                                       term: String, lexicon: [String]) -> Bool {
        guard let numerals = RecognitionVocabulary.numericForms(for: term), let heard,
              let proposedForm = AbbreviationFamilies.parse(RecognitionVocabulary.apply(to: proposed, vocabulary: term), as: term),
              AbbreviationFamilies.caseEndings.contains(proposedForm.ending),
              let heardForm = AbbreviationFamilies.parse(RecognitionVocabulary.apply(to: heard, vocabulary: term), as: term),
              heardForm.ending.isEmpty,
              !lexicon.contains(where: { $0 != term && isTermForm(previous, of: $0) }),
              previous.allSatisfy({ $0.isLetter || $0.isNumber || " \t-‐‑'’".contains($0) }) else { return false }
        let digits = String(term.prefix(while: \.isNumber))
        let prefixes = ([digits] + numerals).sorted { $0.count > $1.count }
        let lower = previous.lowercased()
        let ending = proposedForm.ending
        let aliases = AbbreviationFamilies.aliases(for: term).map { String($0.dropFirst(digits.count)).lowercased() }
        for prefix in prefixes where lower.hasPrefix(prefix) {
            var tail = String(lower.dropFirst(prefix.count))
            tail = tail.trimmingCharacters(in: CharacterSet(charactersIn: " \t-‐‑"))
            guard tail.hasSuffix(ending) else { continue }
            var stem = String(tail.dropLast(ending.count))
            if stem.last == "'" || stem.last == "’" { stem.removeLast() }
            if aliases.contains(stem) { return true }
            let letters = Array(stem)
            guard letters.count >= 2 else { continue }
            for index in 1..<letters.count where letters[index] == letters[index - 1]
                && "бвгджзйклмнпрстфхцчшщbcdfghjklmnpqrstvwxyz".contains(letters[index]) {
                var shortened = letters
                shortened.remove(at: index)
                if aliases.contains(String(shortened)) { return true }
            }
        }
        return false
    }

    private static func unstressedVowelVocabularyForm(_ proposed: String, of term: String) -> String? {
        let foldedProposed = proposed.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !TranscriptTerms.isCommonRussianWord(foldedProposed),
              !TranscriptTerms.isKnownEntityForm(foldedProposed) else { return nil }
        let inflections = RecognitionVocabulary.cyrillicInflections(of: term)
        guard !inflections.isEmpty else { return nil }
        let stemCount = term.hasSuffix("а") || term.hasSuffix("ь") ? term.count - 1 : term.count
        let proposedChars = Array(foldedProposed)
        var matched: [String] = []
        for form in inflections {
            let foldedForm = form.lowercased().replacingOccurrences(of: "ё", with: "е")
            let formChars = Array(foldedForm)
            guard proposedChars.count == formChars.count, proposedChars.count >= stemCount else { continue }
            // Preserve the exact case ending while allowing unstressed а<->о or е<->и in the stem.
            guard proposedChars[stemCount...] == formChars[stemCount...] else { continue }
            var stemMatch = true
            for idx in 0..<stemCount {
                let a: Character = proposedChars[idx]
                let b: Character = formChars[idx]
                if a == b { continue }
                let ao = (a == "а" && b == "о") || (a == "о" && b == "а")
                let ei = (a == "е" && b == "и") || (a == "и" && b == "е")
                if !ao && !ei {
                    stemMatch = false
                    break
                }
            }
            if stemMatch { matched.append(form) }
        }
        return matched.count == 1 ? matched.first : nil
    }

    private static func supportedEdit(previous: String, proposed: String, heard: String?, term: String,
                                      established: Bool, candidateIsAcoustic: Bool,
                                      phoneticBoundaryEstablished: Bool, boundaryEvidence: [String],
                                      complementaryNumericEnding: Bool, glossaryNearMiss: Bool = false,
                                      acronymNearMiss: Bool = false,
                                      learnedHint: Bool = false,
                                      technologyConfirmed: Bool = false,
                                      rawHeard: String? = nil,
                                      hasSeparateRawCorroboration: Bool = false,
                                      explicitInflectedTerms: Set<String> = [],
                                      explicitCanonicalByForm: [String: Set<String>] = [:],
                                      elidedProfile: ElidedInitialismProfile? = nil,
                                      previousPrecedingWordKey: String? = nil) -> String? {
        let normalizedProposed: String
        if isTermForm(proposed, of: term) {
            normalizedProposed = proposed
        } else if glossaryNearMiss, candidateIsAcoustic,
                  let form = unstressedVowelVocabularyForm(proposed, of: term) {
            normalizedProposed = form
        } else {
            normalizedProposed = proposed
        }
        let proposedToks = tokens(normalizedProposed)
        if glossaryNearMiss, candidateIsAcoustic, proposedToks.count == 2, proposedToks[0].key == "и",
           isTermForm(proposedToks[1].text, of: term), let heard {
            let heardToks = tokens(heard)
            guard heardToks.count == 2, heardToks[0].key == "и" else { return nil }
            let coreProposed = proposedToks[1].text
            let coreHeard = heardToks[1].text
            guard isGlossaryNearMissMatch(
                      previous,
                      term: term,
                      explicitInflectedTerms: explicitInflectedTerms,
                      explicitCanonicalByForm: explicitCanonicalByForm
                  ),
                  isTermForm(coreHeard, of: term)
                    || isGlossaryNearMissMatch(
                        coreHeard,
                        term: term,
                        explicitInflectedTerms: explicitInflectedTerms,
                        explicitCanonicalByForm: explicitCanonicalByForm
                    ) else { return nil }
            return "и " + coreProposed
        }
        if isTermForm(normalizedProposed, of: term) {
            let canonical = RecognitionVocabulary.numericForms(for: term) != nil
                ? RecognitionVocabulary.apply(to: normalizedProposed, vocabulary: term) : normalizedProposed
            if learnedHint, candidateIsAcoustic {
                return canonical
            }
            if acronymNearMiss, candidateIsAcoustic, established {
                return canonical
            }
            guard let heard else { return nil }
            let effectiveRawHeard = hasSeparateRawCorroboration ? rawHeard : heard
            let previousTokens = tokens(previous)
            let proposedTokens = tokens(canonical)
            if previousTokens.count >= 2 {
                let firstPrev = previousTokens[0].key
                let lastPrev = previousTokens[previousTokens.count - 1].key
                if AbbreviationFamilies.isRussianFunctionWord(firstPrev),
                   proposedTokens.first?.key != firstPrev {
                    return nil
                }
                if AbbreviationFamilies.isRussianFunctionWord(lastPrev),
                   proposedTokens.last?.key != lastPrev {
                    return nil
                }
            }
            if TermComponents.cached(term: term).isMultiComponent {
                let spokenAliases = TechnologyVocabulary.curatedSpokenAliases(for: term)
                guard let rawEvidence = effectiveRawHeard,
                      isTermForm(rawEvidence, of: term)
                          || (TermComponents.spanConfirmsAddedComponents(
                                  sourceSpan: rawEvidence,
                                  term: term,
                                  spokenAliases: spokenAliases
                              ) && isSpanCompatibleWithGlossaryTerm(
                                  rawEvidence,
                                  term: term,
                                  explicitInflectedTerms: explicitInflectedTerms,
                                  explicitCanonicalByForm: explicitCanonicalByForm
                              )) else {
                    return nil
                }
            }
            if !isTermForm(previous, of: term),
               !isSpanCompatibleWithGlossaryTerm(
                   previous,
                   term: term,
                   explicitInflectedTerms: explicitInflectedTerms,
                   explicitCanonicalByForm: explicitCanonicalByForm
               ) {
                guard let rawEvidence = effectiveRawHeard, isTermForm(rawEvidence, of: term) else {
                    return nil
                }
            }
            if technologyConfirmed { return canonical }
            if isTermForm(heard, of: term) {
                if equivalentForm(heard, canonical, term: term) || complementaryNumericEnding {
                    return canonical
                }
                if candidateIsAcoustic, Self.isTruncatedHyphenatedInitialism(previous, proposed: canonical, term: term) {
                    return canonical
                }
                return nil
            }
            if glossaryNearMiss, candidateIsAcoustic {
                let spanDisagrees = tokens(heard).map(\.key) != tokens(previous).map(\.key)
                let prevMatched = isGlossaryNearMissMatch(
                    previous,
                    term: term,
                    explicitInflectedTerms: explicitInflectedTerms,
                    explicitCanonicalByForm: explicitCanonicalByForm
                ) || (elidedProfile.map {
                    isElidedInitialismNearMissMatch(
                        previous,
                        previousWordKey: previousPrecedingWordKey,
                        profile: $0,
                        hasSpanDisagreement: spanDisagrees
                    )
                } ?? false)
                let heardMatched = isGlossaryNearMissMatch(
                    heard,
                    term: term,
                    explicitInflectedTerms: explicitInflectedTerms,
                    explicitCanonicalByForm: explicitCanonicalByForm
                ) || (elidedProfile.map {
                    isElidedInitialismNearMissMatch(
                        heard,
                        previousWordKey: previousPrecedingWordKey,
                        profile: $0,
                        allowLowercaseEntity: true,
                        hasSpanDisagreement: spanDisagrees
                    )
                } ?? false)
                if prevMatched && heardMatched {
                    return canonical
                }
            }
            // Neither the first-pass wording nor a text proposal can replace
            // an independent observation of the ambiguous span.
            guard candidateIsAcoustic,
                  RecognitionVocabulary.numericForms(for: term) != nil || isLatinInitialism(term),
                  let score = phoneticScore(heard, canonical, term: term, allowOmittedNumeral: false) else { return nil }
            let complementary = isBareNumericStem(previous, form: canonical, term: term)
                && hearsNumericPrefix(heard, form: canonical, term: term)
            let numericNearMissAgreed = score <= 1
                && AbbreviationFamilies.isBase(term)
                && term.first?.isNumber == true
                && AbbreviationFamilies.parse(canonical, as: term).map({ targetForm in
                    let allowPrevMismatch = previous != heard
                        && AbbreviationFamilies.isNumericAcronymNearMiss(
                            previous, of: AbbreviationFamilies.Form(base: term, ending: ""), allowEndingMismatch: false)
                    let allowHeardMismatch = previous != heard
                        && AbbreviationFamilies.isNumericAcronymNearMiss(
                            heard, of: AbbreviationFamilies.Form(base: term, ending: ""), allowEndingMismatch: false)
                    return AbbreviationFamilies.isNumericAcronymNearMiss(previous, of: targetForm, allowEndingMismatch: allowPrevMismatch)
                        && AbbreviationFamilies.isNumericAcronymNearMiss(heard, of: targetForm, allowEndingMismatch: allowHeardMismatch)
                }) == true
            return score == 0 || established || complementary || numericNearMissAgreed ? canonical : nil
        }

        // A fused spelling can preserve the initialism and blur the preposition.
        // Only join it to words from the same anchored interval of the other decode.
        guard let heard, isLatinInitialism(term) else { return nil }
        if phoneticBoundaryEstablished, !previous.hasPrefix(term) {
            let proposedWords = tokens(proposed), heardWords = tokens(heard)
            guard proposedWords.count == 3, proposedWords[0].text == term,
                  boundaryPrepositions.contains(proposedWords[1].key), isRussianWord(proposedWords[2].text),
                  phoneticBoundary(previous, term: term, preposition: proposedWords[1].text,
                                   word: proposedWords[2].text) else { return nil }
            let phrase = proposedWords.map(\.key)
            let heardExactly = heardWords.count == 3 && heardWords[0].text == term && heardWords.map(\.key) == phrase
            let heardTail = heardWords.map(\.key).elementsEqual(phrase.dropFirst())
            func exact(_ value: String) -> Bool {
                let observed = tokens(value)
                return observed.first?.text == term && observed.map(\.key) == phrase
            }
            let confirmedTwice = boundaryEvidence.count == 2 && boundaryEvidence.contains(where: exact)
                && boundaryEvidence.allSatisfy { value in
                    exact(value) || phoneticBoundary(value, term: term, preposition: proposedWords[1].text,
                                                     word: proposedWords[2].text, sameInitial: false)
                }
            guard heardExactly || (candidateIsAcoustic && heardTail && confirmedTwice) else { return nil }
            return proposed
        }
        guard previous.hasPrefix(term),
              let join = previous.dropFirst(term.count).first, "-‐‑".contains(join) else { return nil }
        let tail = RussianRecognition.words(proposed).dropFirst()
        let heardWords = RussianRecognition.words(heard)
        guard !tail.isEmpty, heardWords.count == 2, let preposition = heardWords.first,
              boundaryPrepositions.contains(preposition), tail.elementsEqual(heardWords) || tail.elementsEqual(heardWords.dropFirst()) else { return nil }
        let replacement = term + " " + heard
        guard let distance = phoneticDistance(previous, replacement, term: term), distance <= 3 else { return nil }
        return replacement
    }

    private static func excerpt(_ text: String, plainText: String, useTail: Bool) -> String? {
        guard !text.contains("<|"), !text.contains("|>") else { return nil }
        let words = plainText.split(whereSeparator: \.isWhitespace)
        guard words.count >= 3 else { return nil }
        var selected: [Substring] = []
        var remaining = 160
        for word in useTail ? Array(words.reversed()) : words {
            guard word.count <= remaining else { break }
            selected.append(word)
            remaining -= word.count + 1
        }
        let excerpt = (useTail ? selected.reversed() : selected).joined(separator: " ")
        return MeetingSpeechText.accepts(excerpt) ? excerpt : nil
    }

    private static func withoutLiterals(_ text: String) -> String {
        let clean = NSMutableString(string: text)
        for range in TranscriptOrthography.literalRanges(in: text).reversed() {
            clean.replaceCharacters(in: range, with: " ")
        }
        return clean as String
    }

    /// The acoustic model supplies narrative quotation punctuation itself.
    /// It must not hide the words it heard. Only that evidence is unquoted;
    /// literals in the original transcript and proposed text stay protected.
    private static func acousticText(_ text: String) -> String {
        guard text.contains(where: { $0 == "«" || $0 == "»" || $0 == "“" || $0 == "”" }) else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            if ch == "«" || ch == "»" || ch == "“" || ch == "”" {
                out.append(" ")
            } else {
                out.append(ch)
            }
        }
        return out
    }

    fileprivate struct Token {
        let text: String
        let key: String
        let range: Range<String.Index>
    }

    private static let markers: Set<String> = ["не", "ни", "нет", "нельзя", "никогда", "никто", "ничего", "нигде", "никак", "без", "или", "либо", "да", "ага", "угу"]

    private static func terms(in vocabulary: String) -> [String] {
        vocabulary.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("<|") && !$0.contains("|>") }
    }

    private static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        RecognitionVocabulary.scanWordTokens(in: text) { word, _, range in
            result.append(Token(text: word, key: word.lowercased().replacingOccurrences(of: "ё", with: "е"), range: range))
        }
        return result
    }

    private static func isRussian(_ token: Token) -> Bool {
        token.text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    private static func isRussianWord(_ text: String) -> Bool {
        text.lowercased().unicodeScalars.allSatisfy { (0x0430...0x044f).contains($0.value) || $0.value == 0x0451 }
    }

    private static func isMostlyRussian(_ tokens: [Token]) -> Bool {
        tokens.filter(isRussian).count * 2 > tokens.count
    }

    private static func anchors(around span: Range<Int>, in words: [Token]) -> ([String], [String])? {
        let left = Array(words[..<span.lowerBound].suffix(words.count - span.upperBound <= 1 ? 3 : 2).map(\.key))
        let right = Array(words[span.upperBound...].prefix(span.lowerBound <= 1 ? 3 : 2).map(\.key))
        guard (left.count == 2 && right.count == 2) || (left.count == 3 && right.isEmpty)
                || (right.count == 3 && left.isEmpty) || (left.count == 1 && right.count == 3)
                || (left.count == 3 && right.count == 1) else { return nil }
        return (left, right)
    }

    private static func matches(in words: [Token], left: [String], right: [String], maximumWidth: Int = 3,
                                allowingAdjacentFlexion: Bool = false) -> [Range<Int>] {
        let keys = words.map(\.key)
        func differences(_ span: ArraySlice<String>, from anchor: [String], adjacent: Int) -> Int? {
            var changed = 0
            for (index, pair) in zip(span, anchor).enumerated() where pair.0 != pair.1 {
                guard allowingAdjacentFlexion, index == adjacent,
                      RecognitionConsensus.isFlexionAnchor(pair.0, pair.1) else { return nil }
                changed += 1
            }
            return changed
        }
        return words.indices.flatMap { start -> [Range<Int>] in
            guard start >= left.count, (!left.isEmpty || start == 0),
                  let leftChanges = differences(keys[(start - left.count)..<start], from: left, adjacent: left.count - 1) else { return [] }
            return (start + 1...min(start + maximumWidth, keys.count)).compactMap { end in
                guard end + right.count <= keys.count, (!right.isEmpty || end == keys.count),
                      let rightChanges = differences(keys[end..<(end + right.count)], from: right, adjacent: 0),
                      leftChanges + rightChanges <= 1 else { return nil }
                return start..<end
            }
        }
    }

    private static func agreedAdjacentFlexion(original: String, source: [Token], old: Range<Int>,
                                             candidate: String, decoded: [Token], span: Range<Int>,
                                             acoustic: String, evidence: [Token], heard: Range<Int>,
                                             lexicon: [String]) -> (range: Range<String.Index>, before: String, after: String)? {
        for before in [true, false] {
            let a = before ? old.lowerBound - 1 : old.upperBound
            let b = before ? span.lowerBound - 1 : span.upperBound
            let c = before ? heard.lowerBound - 1 : heard.upperBound
            guard source.indices.contains(a), decoded.indices.contains(b), evidence.indices.contains(c),
                  RecognitionConsensus.isFlexionAnchor(source[a].text, decoded[b].text),
                  decoded[b].text == evidence[c].text,
                  RecognitionConsensus.preservesYo(from: source[a].text, in: decoded[b].text),
                  preservesTerms(source, a..<(a + 1), text: original, lexicon: lexicon),
                  preservesTerms(decoded, b..<(b + 1), text: candidate, lexicon: lexicon),
                  preservesTerms(evidence, c..<(c + 1), text: acoustic, lexicon: lexicon) else { continue }
            let oldSpan = before ? a..<old.upperBound : old.lowerBound..<(a + 1)
            let newSpan = before ? b..<span.upperBound : span.lowerBound..<(b + 1)
            let heardSpan = before ? c..<heard.upperBound : heard.lowerBound..<(c + 1)
            guard safe(oldSpan, in: source, text: original), safe(newSpan, in: decoded, text: candidate),
                  safe(heardSpan, in: evidence, text: acoustic) else { continue }
            let replaced = range(in: source, old)
            let gap = before ? source[a].range.upperBound..<replaced.lowerBound : replaced.upperBound..<source[a].range.lowerBound
            guard !original[gap].isEmpty,
                  original[gap].allSatisfy({ $0.isWhitespace && !$0.isNewline }) else { continue }
            return (range(in: source, oldSpan),
                    before ? decoded[b].text + original[gap] : "",
                    before ? "" : original[gap] + decoded[b].text)
        }
        return nil
    }

    private static func range(in words: [Token], _ span: Range<Int>) -> Range<String.Index> {
        words[span.lowerBound].range.lowerBound..<words[span.upperBound - 1].range.upperBound
    }

    private static func safe(_ span: Range<Int>, in words: [Token], text: String, literals: [NSRange]? = nil) -> Bool {
        let range = range(in: words, span)
        let nsRange = NSRange(range, in: text)
        let activeLiterals = literals ?? TranscriptOrthography.literalRanges(in: text)
        guard !activeLiterals.contains(where: { NSIntersectionRange($0, nsRange).length > 0 }),
              text[range].allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-‐‑'’".contains($0) }),
              words[span].allSatisfy({ !$0.key.allSatisfy(\.isNumber) && !markers.contains($0.key) }) else { return false }
        let neighbors = words[max(0, span.lowerBound - 2)..<min(words.count, span.upperBound + 2)]
        guard neighbors.filter(isRussian).count >= 2 else { return false }
        for index in span where !isRussian(words[index]) {
            let lower = max(0, index - 2), upper = min(words.count, index + 3)
            for start in lower..<min(index + 1, upper - 2) where start + 2 >= index {
                if words[start..<(start + 3)].allSatisfy({ $0.text.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) } }) {
                    return false
                }
            }
        }
        return true
    }

    private static func preservesTerms(_ words: [Token], _ span: Range<Int>, text: String,
                                       lexicon: [String], replacing term: String? = nil) -> Bool {
        for other in lexicon where other != term {
            if let term, !term.isEmpty, RecognitionVocabulary.contains(other, in: term) { // perf-checked: existing tech debt — glossary overlap checks other terms
                continue
            }
            let width = tokens(other).count
            guard width > 0, width <= words.count else { continue }
            for start in max(0, span.lowerBound - width + 1)...min(span.upperBound - 1, words.count - width) {
                let wordSpan = start..<(start + width)
                if isTermForm(String(text[range(in: words, wordSpan)]), of: other) { return false }
            }
        }
        return true
    }

    private static func occurrenceCount(of term: String, width: Int? = nil, in text: String, words: [Token]) -> Int {
        let width = width ?? tokens(term).count
        guard width > 0, words.count >= width else { return 0 }
        return (0...(words.count - width)).filter { start in
            RecognitionVocabulary.contains(term, in: String(text[range(in: words, start..<(start + width))])) // perf-checked: existing tech debt — span matching folds each candidate
        }.count
    }

    private static func isTermForm(_ value: String, of term: String) -> Bool {
        let canonical = RecognitionVocabulary.apply(to: value, vocabulary: term)
        return tokens(canonical).count == tokens(term).count && RecognitionVocabulary.contains(term, in: canonical)
    }

    private static let numericEndings = ["ами", "ом", "ам", "ах", "ов", "а", "у", "е", "ы"]

    /// Some decodes retain an exact uppercase stem while dropping a vowel from
    /// the numeral before it. This is a local candidate, never an orthography rule.
    private static func contractedNumericForm(_ value: String, lexicon: [String]) -> (term: String, form: String)? {
        guard value.contains(where: \.isLowercase), value.dropFirst().contains(where: \.isUppercase) else { return nil }
        let vowels = "аеёиоуыэюя"
        let proposals = Set(lexicon).compactMap { term -> (term: String, form: String, base: String)? in
            guard let numerals = RecognitionVocabulary.numericForms(for: term) else { return nil }
            let acronym = String(term.drop(while: \.isNumber))
            guard let stem = value.range(of: acronym) else { return nil }
            let prefix = value[..<stem.lowerBound]
            guard prefix.count >= 2, prefix != prefix.uppercased() else { return nil }
            let suffix = value[stem.upperBound...]
            let ending = suffix.first == "'" || suffix.first == "’" ? suffix.dropFirst() : suffix
            guard suffix.isEmpty || numericEndings.contains(String(ending)) else { return nil }
            let folded = prefix.lowercased().replacingOccurrences(of: "ё", with: "е")
            let reduced = numerals.contains { numeral in
                guard numeral.count == folded.count + 1 else { return false }
                return numeral.indices.contains { index in
                    guard vowels.contains(numeral[index]) else { return false }
                    var shortened = numeral
                    shortened.remove(at: index)
                    return shortened.replacingOccurrences(of: "ё", with: "е") == folded
                }
            }
            guard reduced else { return nil }
            return (term, ending.isEmpty ? term : term + "'" + ending, String(value[..<stem.upperBound]))
        }
        guard proposals.count == 1, let proposal = proposals.first,
              !lexicon.contains(where: { $0 != proposal.term &&
                  ($0.caseInsensitiveCompare(proposal.base) == .orderedSame || isTermForm(value, of: $0)) }) else { return nil }
        return (proposal.term, proposal.form)
    }

    private static func establishesTerm(_ term: String, in text: String) -> Bool {
        if RecognitionVocabulary.contains(term, in: RecognitionVocabulary.apply(to: text, vocabulary: term)) { return true }
        // Product variants can retain the exact digit and acronym but glue a
        // lowercase descriptor to it. A longer uppercase acronym is separate.
        guard RecognitionVocabulary.numericForms(for: term) != nil, term.drop(while: \.isNumber).count >= 3 else { return false }
        let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: term) + #"\p{Ll}{2,}(?![\p{L}\p{N}])"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func equivalentForm(_ first: String, _ second: String, term: String) -> Bool {
        let left = RecognitionVocabulary.apply(to: first, vocabulary: term)
        let right = RecognitionVocabulary.apply(to: second, vocabulary: term)
        return RussianRecognition.words(left) == RussianRecognition.words(right)
    }

    private static let initialismSounds: [Character: [String]] = [
        "0": ["ноль", "зиро"], "1": ["один", "ван"], "2": ["два", "ту"], "3": ["три"], "4": ["четыре", "фор"],
        "5": ["пять", "файв"], "6": ["шесть", "сикс"], "7": ["семь", "севен"], "8": ["восемь", "эйт"], "9": ["девять", "найн"],
        "A": ["эй"], "B": ["би"], "C": ["си"], "D": ["ди"], "E": ["и"], "F": ["эф"], "G": ["джи"], "H": ["эйч"], "I": ["ай"],
        "J": ["джей"], "K": ["кей"], "L": ["эл"], "M": ["эм"], "N": ["эн"], "O": ["оу"], "P": ["пи"], "Q": ["кью"], "R": ["ар"],
        "S": ["эс"], "T": ["ти"], "U": ["ю"], "V": ["ви"], "W": ["даблъю"], "X": ["икс"], "Y": ["вай"], "Z": ["зед"],
    ]

    private static let commonTwoLetterLatinTokens: Set<String> = [
        "AM", "AN", "AS", "AT", "BE", "BY", "DO", "EU", "GO", "HE", "IF", "IN",
        "IO", "IP", "IS", "IT", "ME", "MY", "NO", "OF", "OK", "ON", "OR", "OS",
        "PC", "SO", "TO", "TV", "UK", "UP", "US", "WE"
    ]

    private static func isPotentialLatinAcronymNearMissToken(_ text: String) -> Bool {
        let base: Substring
        if let apos = text.lastIndex(where: { $0 == "'" || $0 == "’" }) {
            let tail = String(text[text.index(after: apos)...])
            guard AbbreviationFamilies.ending(tail, numeric: false) != nil else { return false }
            base = text[..<apos]
        } else {
            base = Substring(text)
        }
        return (2...7).contains(base.count) && base.allSatisfy { ("A"..."Z").contains($0) }
    }

    static func isNonLexicalLatinNearMissSpan(_ spanText: String, excluding term: String = "") -> Bool {
        var latinCount = 0
        for scalar in spanText.unicodeScalars {
            let v = scalar.value
            if (65...90).contains(v) || (97...122).contains(v) {
                latinCount += 1
            } else if (0x400...0x4FF).contains(v) {
                return false
            }
        }
        guard latinCount >= 3 else { return false }
        let trimmed = spanText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard !TranscriptTerms.isLatinStopword(lower),
              !commonTwoLetterLatinTokens.contains(trimmed.uppercased()),
              !TechnologyVocabulary.isCuratedTerm(trimmed),
              !TechnologyVocabulary.matchesIndependentCatalogForm(lower, excluding: term) else {
            return false
        }
        return true
    }

    private static func isTruncatedHyphenatedInitialism(_ previous: String, proposed: String, term: String) -> Bool {
        guard isLatinInitialism(term),
              previous.hasPrefix(term),
              let sepIndex = previous.index(previous.startIndex, offsetBy: term.count, limitedBy: previous.endIndex),
              sepIndex < previous.endIndex,
              AbbreviationFamilies.hyphens.contains(previous[sepIndex]) else { return false }
        let tail = String(previous[previous.index(after: sepIndex)...])
        guard (1...2).contains(tail.count),
              tail.allSatisfy(\.isLowercase),
              isRussianWord(tail),
              AbbreviationFamilies.ending(tail, numeric: false) == nil,
              let parsed = AbbreviationFamilies.parse(proposed, as: term),
              !parsed.ending.isEmpty,
              parsed.ending.hasSuffix(tail) else { return false }
        return true
    }

    static func isLatinAcronymNearMiss(_ source: String, of term: String, families: AbbreviationFamilies) -> Bool {
        guard isLatinInitialism(term), (3...6).contains(term.count),
              !TranscriptTerms.isLatinStopword(term.lowercased()) else { return false }
        let srcBase: String
        if let apos = source.lastIndex(where: { $0 == "'" || $0 == "’" }) {
            let tail = String(source[source.index(after: apos)...])
            guard AbbreviationFamilies.ending(tail, numeric: false) != nil else { return false }
            srcBase = String(source[..<apos])
        } else {
            srcBase = source
        }
        guard (2...7).contains(srcBase.count),
              srcBase != term,
              srcBase.allSatisfy({ ("A"..."Z").contains($0) }),
              !commonTwoLetterLatinTokens.contains(srcBase),
              !TranscriptTerms.isLatinStopword(srcBase.lowercased()),
              !families.isExplicit(srcBase),
              !TechnologyVocabulary.isCuratedTerm(srcBase),
              !TechnologyVocabulary.matchesIndependentCatalogForm(srcBase, excluding: term) else {
            return false
        }
        if srcBase.count >= 3 {
            guard editDistance(srcBase, term) == 1 else { return false }
            return srcBase.first == term.first || srcBase.last == term.last
        }
        // Single dropped internal letter for a 3-letter established acronym (e.g. RD -> RND).
        return term.count == 3 && srcBase.first == term.first && srcBase.last == term.last
    }

    private static func isLatinInitialism(_ term: String) -> Bool {
        (2...6).contains(term.count) && term.allSatisfy { ("A"..."Z").contains($0) && initialismSounds[$0] != nil }
    }

    private static func isWrittenInitialism(_ text: String) -> Bool {
        (2...6).contains(text.count) && text.allSatisfy(\.isLetter) && text == text.uppercased()
            && text.utf8.contains { (65...90).contains($0) }
    }

    private static func isNumericAcronymCandidateToken(_ text: String) -> Bool {
        let base = text.prefix(while: { $0 != "'" && $0 != "’" })
        let digits = base.prefix(while: \.isNumber)
        let letters = base.dropFirst(digits.count)
        return !digits.isEmpty && letters.count >= 2 && letters.allSatisfy { $0.isLetter && $0.isUppercase }
    }

    private static func hintForms(for term: String) -> [String] {
        if RecognitionVocabulary.numericForms(for: term) != nil { return ["ом", "е", "а", "у", ""].map { $0.isEmpty ? term : term + "'" + $0 } }
        if isLatinInitialism(term) {
            return ["ем", "ом", "е", "ки", ""].map { $0.isEmpty ? term : term + "'" + $0 }
        }
        // A known Cyrillic name may have a consonant omitted in its current
        // decode. Derived case forms can locate a reread, but never authorize
        // fuzzy replacement: supportedEdit still requires an exact independent
        // observation for ordinary names.
        if term.count >= 5, term == term.capitalized, isRussianWord(term) {
            return RecognitionVocabulary.cyrillicInflections(of: term)
        }
        let letters = term.filter(\.isLetter)
        guard letters.count >= 4, term != term.uppercased(), !term.contains(where: \.isWhitespace) else { return [] }
        let folded = term.lowercased().replacingOccurrences(of: "ё", with: "е")
        let cyrillicParts = term.split(separator: "-", omittingEmptySubsequences: false)
        if (1...2).contains(cyrillicParts.count),
           cyrillicParts.allSatisfy({ !$0.isEmpty && isRussianWord(String($0)) }),
           !TranscriptTerms.isCommonRussianWord(folded),
           !TranscriptTerms.isKnownEntityForm(folded),
           !AbbreviationFamilies.isRussianFunctionWord(folded) {
            let inflections = RecognitionVocabulary.cyrillicInflections(of: term)
            return inflections.isEmpty ? [term] : inflections
        }
        if term.unicodeScalars.allSatisfy({ (65...90).contains($0.value) || (97...122).contains($0.value) || $0.value == 45 }) {
            return [term]
        }
        return []
    }

    private static let latinToCyrillicCharMap: [Character: Character] = Dictionary(
        uniqueKeysWithValues: zip(Array("abcdefghijklmnopqrstuvwyz"), Array("абкдефгхийклмнопкрстуввиз"))
    )

    private static func transliterateLatinToCyrillic(_ text: String) -> String {
        var value = text.lowercased()
        guard value.utf8.contains(where: { $0 >= 97 && $0 <= 122 }) else { return value }
        for (from, to) in [("tion", "шн"), ("sh", "ш"), ("ch", "ч"), ("ph", "ф"), ("th", "т"), ("qu", "кв"),
                           ("ou", "ау"), ("au", "ау"), ("ck", "к"), ("dge", "дж"), ("ge", "дж"), ("j", "дж"),
                           ("ce", "се"), ("ci", "си"), ("cy", "си"), ("x", "кс")] {
            value = value.replacingOccurrences(of: from, with: to)
        }
        if value.hasSuffix("e"), value.count >= 4 { value.removeLast() }
        return value.map { String(latinToCyrillicCharMap[$0] ?? $0) }.joined()
    }

    private static func scalarArray(_ text: String) -> [UInt32] {
        var result: [UInt32] = []
        result.reserveCapacity(text.unicodeScalars.count)
        for s in text.unicodeScalars { result.append(s.value) }
        return result
    }

    private static func scalarEditDistance(_ first: [UInt32], _ second: [UInt32], maxDist: Int) -> Int {
        let n = first.count
        let m = second.count
        if abs(n - m) > maxDist { return maxDist + 1 }
        if n == 0 { return m }
        if m == 0 { return n }
        var row = Array(0...m)
        for i in 0..<n {
            let x = first[i]
            var prevDiag = row[0]
            row[0] = i + 1
            var minVal = row[0]
            for j in 0..<m {
                let up = row[j + 1]
                let val = min(prevDiag + (x == second[j] ? 0 : 1), min(up + 1, row[j] + 1))
                prevDiag = up
                row[j + 1] = val
                if val < minVal { minVal = val }
            }
            if minVal > maxDist { return maxDist + 1 }
        }
        return row[m]
    }

    private static func phoneticKeys(_ text: String, term: String) -> Set<String> {
        let parts = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let pronunciations = parts.map { word -> [String] in
            if word == term, let numerals = RecognitionVocabulary.numericForms(for: term) {
                return numerals.map { $0 + term.drop(while: \.isNumber) }
            }
            let wordString = String(word)
            let latin = word.applyingTransform(.toLatin, reverse: false) ?? wordString
            var options = [wordString]
            if word == word.uppercased(), (2...6).contains(latin.count), latin.allSatisfy({ initialismSounds[$0] != nil }),
               !(wordString.first?.isNumber == true && wordString.prefix(while: { $0 != "'" && $0 != "’" }).drop(while: \.isNumber).filter(\.isLetter).count < 2) {
                var combos = [""]
                for ch in latin {
                    guard let choices = initialismSounds[ch] else { continue }
                    combos = combos.flatMap { prefix in choices.map { prefix + $0 } }
                    if combos.count > 16 { combos = Array(combos.prefix(16)) }
                }
                options.append(contentsOf: combos)
            } else if !isLatinInitialism(term),
                      wordString.unicodeScalars.allSatisfy({ (65...90).contains($0.value) || (97...122).contains($0.value) }) {
                options.append(transliterateLatinToCyrillic(wordString))
            }
            let expanded = SpokenVocabulary.expandSpokenCyrillicInitialisms(in: wordString, allowSingleToken: true)
            if expanded != wordString {
                options.append(expanded)
            }
            return options
        }
        let alternatives = pronunciations.reduce([""]) { accumulated, next in
            accumulated.flatMap { prefix in next.map { prefix + $0 } }
        }
        let folded: [Character: Character] = ["о": "а", "ы": "и", "э": "и", "е": "и", "ё": "и", "г": "к", "д": "т", "з": "с", "б": "п", "в": "ф"]
        return Set(alternatives.map { value in
            String(value.lowercased().filter { !"ьъй".contains($0) }.map { folded[$0] ?? $0 })
        })
    }

    private static func phoneticDistance(_ first: String, _ second: String, term: String, sameInitial: Bool = true) -> Int? {
        if AbbreviationFamilies.isBase(term), term.first?.isNumber == true {
            if let targetForm = AbbreviationFamilies.parse(second, as: term),
               AbbreviationFamilies.isNumericAcronymNearMiss(first, of: targetForm, allowEndingMismatch: false) {
                return 1
            }
            if let targetForm = AbbreviationFamilies.parse(first, as: term),
               AbbreviationFamilies.isNumericAcronymNearMiss(second, of: targetForm, allowEndingMismatch: false) {
                return 1
            }
            let firstTrimmed = first.trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
            let secondTrimmed = second.trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
            if firstTrimmed.first?.isNumber == true && secondTrimmed.first?.isNumber == true {
                let firstDigits = firstTrimmed.prefix(while: \.isNumber)
                let secondDigits = secondTrimmed.prefix(while: \.isNumber)
                guard firstDigits == secondDigits else { return nil }
                return firstTrimmed.lowercased() == secondTrimmed.lowercased() ? 0 : nil
            }
        }
        let left = phoneticKeys(first, term: term), right = phoneticKeys(second, term: term)
        return left.flatMap { a in right.compactMap { b in
            guard min(a.count, b.count) >= 4, !sameInitial || a.first == b.first else { return nil }
            return editDistance(a, b)
        } }.min()
    }

    private static func editDistance(_ first: String, _ second: String) -> Int {
        var row = Array(0...second.count)
        for (index, x) in first.enumerated() {
            var next = [index + 1]
            for (j, y) in second.enumerated() {
                next.append(min(row[j] + (x == y ? 0 : 1), row[j + 1] + 1, next[j] + 1))
            }
            row = next
        }
        return row[second.count]
    }

    private static func isBareNumericStem(_ text: String, form: String, term: String) -> Bool {
        guard RecognitionVocabulary.numericForms(for: term) != nil else { return false }
        let acronym = String(term.drop(while: \.isNumber)).lowercased()
        let ending = form.split(separator: "'").dropFirst().first.map(String.init) ?? ""
        return text.lowercased() == acronym + ending
    }

    private static func hearsNumericPrefix(_ text: String, form: String, term: String) -> Bool {
        guard let numerals = RecognitionVocabulary.numericForms(for: term),
              let score = phoneticScore(text, form, term: term, allowOmittedNumeral: false), score <= 2 else { return false }
        let acronym = String(term.drop(while: \.isNumber)).lowercased()
        let ending = form.split(separator: "'").dropFirst().first.map(String.init) ?? ""
        let stem = text.lowercased().replacingOccurrences(of: "ё", with: "е").dropLast(ending.count)
        let prefixes = numerals.map { $0.replacingOccurrences(of: "ё", with: "е") }
        if prefixes.contains(where: { stem.count > $0.count && stem.hasPrefix($0) }) { return true }

        // If the verifier kept the complete acronym, permit one phoneme of
        // reduction in the numeral. An ordinary fused affirmation is separate.
        guard stem.hasSuffix(acronym) else { return false }
        let prefix = String(stem.dropLast(acronym.count))
        guard prefix.count >= 2, !markers.contains(prefix) else { return false }
        let heard = phoneticKeys(prefix, term: term)
        return prefixes.contains { numeral in
            phoneticKeys(numeral, term: term).contains { key in
                heard.contains { $0.first == key.first && editDistance($0, key) <= 1 }
            }
        }
    }

    private static func numericEndingConflict(_ text: String, form: String, term: String) -> Bool {
        guard RecognitionVocabulary.numericForms(for: term) != nil,
              let ending = form.split(separator: "'").dropFirst().first,
              let heard = numericEndings.first(where: text.lowercased().hasSuffix), heard != ending,
              let distance = phoneticDistance(String(text.dropLast(heard.count)), term, term: term) else { return false }
        return distance <= 2
    }

    private static func phoneticScore(_ first: String, _ second: String, term: String, allowOmittedNumeral: Bool = true) -> Int? {
        let tokenCount = tokens(first).count
        let maxTokens = isLatinInitialism(term) ? 2 : 1
        guard !hintForms(for: term).isEmpty, (1...maxTokens).contains(tokenCount) else { return nil }
        let numeral = RecognitionVocabulary.numericForms(for: term) != nil
        if numeral {
            guard tokenCount == 1 else { return nil }
            let normalized = first.lowercased().replacingOccurrences(of: "ё", with: "е")
            let ending = second.split(separator: "'").dropFirst().first.map(String.init)
            let acronym = String(term.drop(while: \.isNumber)).lowercased()
            let heard = normalized.hasSuffix(acronym) ? nil : numericEndings.first(where: normalized.hasSuffix)
            guard ending == heard else { return nil }
            // A bare stem can justify a retry, but it cannot corroborate that
            // the numeral was spoken, even if the full entity occurs nearby.
            if normalized == acronym + (ending ?? "") { return allowOmittedNumeral ? 2 : nil }
        }
        if !numeral && !isLatinInitialism(term) && term.unicodeScalars.allSatisfy({ (65...90).contains($0.value) || (97...122).contains($0.value) || $0.value == 45 }) {
            let foldedFirst = first.lowercased().replacingOccurrences(of: "ё", with: "е")
            if TranscriptTerms.isCommonRussianWord(foldedFirst)
                || AbbreviationFamilies.isRussianFunctionWord(foldedFirst)
                || TranscriptTerms.isKnownEntityForm(foldedFirst) {
                return nil
            }
        }
        let maximumDistance = numeral || isLatinInitialism(term) ? 3 : 2
        guard let distance = phoneticDistance(first, second, term: term), distance <= maximumDistance else { return nil }
        return distance
    }
}

extension RecognitionContext {
    /// Decode context on the same physical channel, then return only the timed
    /// words belonging to this turn. Neighbors can schedule a read, not supply
    /// replacement words. Unprompted multilingual evidence protects switches.
    struct ContextualScriptRepair {
        let source: String
        let terms: [String]
        let scriptMismatch: Bool
        let protectedKeys: Set<String>
        let writtenKeys: Set<String>

        private static func letterRun(_ words: ArraySlice<Token>, term: String) -> Bool {
            guard (2...term.count).contains(words.count), words.allSatisfy({ $0.text.count <= 4 && ($0.text.count == 1 || $0.text != $0.text.uppercased()) }) else { return false }
            let spelling = words.map(\.key).joined().replacingOccurrences(of: "і", with: "и")
            var endings: Set<String> = [spelling]
            for letter in term {
                guard let sounds = RecognitionContext.initialismSounds[letter] else { return false }
                var forms: Set<String> = [String(letter).lowercased()]
                for sound in sounds {
                    forms.insert(sound)
                    // A clipped consonant may replace the letter name ("ти" → "т").
                    if sound.count == 2, sound.last == "и" { forms.insert(String(sound.prefix(1))) }
                }
                endings = Set(endings.flatMap { rest in
                    forms.compactMap { rest.hasPrefix($0) ? String(rest.dropFirst($0.count)) : nil }
                })
                if endings.isEmpty { return false }
            }
            return endings.contains("")
        }

        fileprivate static func runs(in words: [Token], text: String, term: String) -> [Range<Int>] {
            guard words.count >= 2 else { return [] }
            return (0..<(words.count - 1)).flatMap { start -> [Range<Int>] in
                (2...min(term.count, words.count - start)).compactMap { length in
                    let span = start..<start + length
                    guard letterRun(words[span], term: term),
                          text[RecognitionContext.range(in: words, span)].allSatisfy({
                              $0.isLetter || $0.isWhitespace || $0 == "-"
                          }) else { return nil }
                    return span
                }
            }
        }

        private func normalized(_ text: String) -> [String] {
            var words = RecognitionContext.tokens(text)
            for term in terms {
                let matches = Self.runs(in: words, text: text, term: term)
                guard matches.count == 1, let match = matches.first else { continue }
                let range = RecognitionContext.range(in: words, match)
                words.replaceSubrange(match, with: [Token(text: term, key: term.lowercased(), range: range)])
            }
            return words.map(\.key)
        }

        private static func containsOnce(_ phrase: [String], in text: [String]) -> Bool {
            guard !phrase.isEmpty, phrase.count <= text.count else { return false }
            return (0...(text.count - phrase.count)).filter { text[$0..<($0 + phrase.count)].elementsEqual(phrase) }.count == 1
        }

        struct IsolatedReading: Codable, Equatable {
            let acoustic: RecognitionAcousticResult
            let verifier: String
            let language: String?
        }

        /// Two timed, independently supported spans can straddle a garbled
        /// word boundary. Preserve the uncertainty between them.
        func timedFragments(acoustic: RecognitionAcousticResult, target: Range<Double>, primary: String,
                            verifier: String, language: String?, exact: () -> IsolatedReading?,
                            exactPrimary: () -> String) -> String? {
            let old = RecognitionContext.tokens(source)
            guard scriptMismatch, terms.isEmpty, language?.lowercased() == "russian", old.count >= 3,
                  RussianRecognition.isCyrillicSpeech(source),
                  TranscriptOrthography.literalRanges(in: source).isEmpty,
                  !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(verifier),
                  let final = old.last, ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(final.text),
                  final.text == final.text.lowercased() else { return nil }

            let words = acoustic.words, tokens = RecognitionContext.tokens(acoustic.text)
            let inside = words.indices.filter { words[$0].start >= target.lowerBound - 0.15
                && words[$0].end > target.lowerBound && words[$0].start < target.upperBound - 0.03 }
            guard tokens.map(\.text) == words.map(\.text), let first = inside.first, let last = inside.last,
                  inside.count >= 4, words[first].start <= target.lowerBound + 0.3,
                  words[last].start >= target.lowerBound, last + 3 < words.count,
                  words[last + 1].start >= target.upperBound else { return nil }
            let noun = tokens[last].key
            func fold(_ text: String) -> String {
                text.replacingOccurrences(of: "і", with: "и").replacingOccurrences(of: "є", with: "е")
            }
            // Never split an arbitrary compound on a substring. The original
            // must retain the entire inflected ending, including its last letter.
            guard noun.count >= 7, RecognitionContext.isRussianWord(noun), fold(final.key).hasSuffix(noun),
                  !protectedKeys.contains(noun), !TranscriptTerms.isKnownEntityForm(noun) else { return nil }
            let following = Array(tokens[(last + 1)...(last + 3)].map(\.key))
            func beforeNeighbor(_ text: String) -> [String]? {
                let all = normalized(text)
                guard Self.containsOnce(following, in: all),
                      let i = all.indices.first(where: { all[$0...].starts(with: following) }), i > 0 else { return nil }
                return Array(all[..<i])
            }
            // An unstressed vowel can disappear inside a decoder's fused
            // token. Its full ending and all other letters must survive. Only
            // corroboration uses this comparison, never the displayed spelling.
            func supportsEnding(_ token: String?) -> Bool {
                guard let token else { return false }
                if token.hasSuffix(noun) { return true }
                for i in noun.indices.dropFirst().dropLast(4) where "аеёиоуыэюя".contains(noun[i]) {
                    var shortened = noun
                    shortened.remove(at: i)
                    if token.hasSuffix(shortened) { return true }
                }
                return false
            }
            guard let widePrimary = beforeNeighbor(primary), widePrimary.last == noun,
                  let wideVerifier = beforeNeighbor(verifier), supportsEnding(wideVerifier.last),
                  let core = exact(), core.language?.lowercased() == "russian",
                  !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(core.verifier) else { return nil }
            let narrow = core.acoustic.words, local = RecognitionContext.tokens(core.acoustic.text)
            let checked = normalized(core.verifier)
            guard local.map(\.text) == narrow.map(\.text), local.last?.key == noun, local.count >= 4,
                  let end = narrow.last, abs(end.start - (words[last].start - target.lowerBound)) <= 0.18,
                  end.start >= 0, end.end <= (target.upperBound - target.lowerBound) + 0.03,
                  (target.upperBound - target.lowerBound) - end.end <= 0.25, supportsEnding(checked.last) else { return nil }
            let keys = inside.map { tokens[$0].key }
            let limit = min(keys.count - 2, local.count - 2, old.count - 1)
            guard limit >= 2, let count = (2...limit).reversed().first(where: { n in
                let prefix = Array(keys.prefix(n))
                return checked.starts(with: prefix) && local.prefix(n).map(\.key) == prefix
                    && [widePrimary, wideVerifier].allSatisfy { reading in
                        guard Self.containsOnce(prefix, in: reading),
                              let i = reading.indices.first(where: { reading[$0...].starts(with: prefix) }) else { return false }
                        return reading.count - i >= n + 1 && abs(reading.count - i - keys.count) <= 3
                    } && (0..<n).allSatisfy { i in
                        let sourceWord = old[i].key, word = keys[i]
                        let close = ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(sourceWord)
                            && min(sourceWord.count, word.count) >= 4 && fold(sourceWord).prefix(3) == word.prefix(3)
                            && RecognitionContext.editDistance(fold(sourceWord), word) <= 2
                        return (sourceWord == word || close) && abs(narrow[i].start - (words[first + i].start - target.lowerBound)) <= 0.18
                    }
            }) else { return nil }

            let heardDuration = narrow[count - 1].end - narrow[0].start + end.end - end.start
            guard heardDuration * 3 >= (end.end - narrow[0].start) * 2 else { return nil }
            let primaryTokens = RecognitionContext.tokens(exactPrimary())
            guard let spelling = primaryTokens.last?.key, fold(spelling).hasSuffix(noun) else { return nil }
            let compound = fold(final.key)
            if compound != noun, fold(spelling) == compound,
               wideVerifier.last == compound || checked.last == compound { return nil }
            // A separate short word before the ending is carried over only
            // when the multilingual decoders also agree on that word boundary.
            let pair = Array(keys.suffix(2))
            let carryPrevious = AbbreviationFamilies.isRussianFunctionWord(pair[0])
                && Array(local.suffix(2).map(\.key)) == pair
                && [widePrimary, wideVerifier, checked].allSatisfy { $0.suffix(2).elementsEqual(pair) }
                && abs(narrow[local.count - 2].start - (words[last - 1].start - target.lowerBound)) <= 0.18
            let closing = carryPrevious ? (last - 1)...last : last...last
            let outputKeys = Array(keys.prefix(count)) + tokens[closing].map(\.key)
            func protected(_ key: String) -> Bool {
                protectedKeys.contains(key) || RecognitionContext.markers.contains(key) || key == "ні"
                    || RecognitionConsensus.isSensitiveAtCut(key)
            }
            let omitted = local[count..<(local.count - closing.count)]
            let expected = outputKeys.filter(protected)
            guard [old.map(\.key), local.map(\.key), checked, primaryTokens.map(\.key)].allSatisfy({ $0.filter(protected) == expected }),
                  !old[count...].contains(where: { $0.text.first?.isUppercase == true }),
                  [primaryTokens, RecognitionContext.tokens(core.verifier)].allSatisfy({ reading in
                      !reading.dropFirst(count).contains(where: { $0.text.first?.isUppercase == true })
                  }), !omitted.contains(where: { word in word.text.first?.isUppercase == true
                      || (word.key.count >= 3 && (checked.contains(word.key) || primaryTokens.contains(where: { $0.key == word.key }))) }) else { return nil }
            // Do not erase an intelligible content word while eliding the gap.
            // Exact same-language readings veto dropping even a short particle.
            let gap = old[count..<old.count - 1]
            guard gap.allSatisfy({ word in
                word.key.count <= 2 && !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(word.key)
                    && !checked.contains(word.key) && !local.contains(where: { $0.key == word.key })
            }), source[old[count - 1].range.upperBound..<final.range.lowerBound].allSatisfy({
                $0.isLetter || $0.isWhitespace || "-‐‑".contains($0)
            }) else { return nil }
            let span = RecognitionContext.range(in: tokens, first..<(first + count))
            var opening = String(acoustic.text[span])
            if source.first?.isUppercase == true { opening = opening.prefix(1).uppercased() + String(opening.dropFirst()) }
            let ending = RecognitionContext.range(in: tokens, closing.lowerBound..<(last + 1))
            return opening + "… " + String(acoustic.text[ending]) + String(source[final.range.upperBound...])
        }

        /// Recover only the beginning of a turn. Agreement later in a padded
        /// window can come from the next utterance, even on the same channel.
        func timedPrefix(acoustic: RecognitionAcousticResult, target: Range<Double>, primary: String,
                         verifier: String, language: String?, exact: () -> IsolatedReading?,
                         exactPrimary: () -> String, trimmedPrimary: ((Double) -> String?)? = nil,
                         boundedVerifier: (text: String, language: String?)? = nil) -> String? {
            let original = RecognitionContext.tokens(source)
            let initialisms = original.indices.filter { RecognitionContext.isLatinInitialism(original[$0].text) }
            let speech = NSMutableString(string: source)
            for i in initialisms.reversed() { speech.replaceCharacters(in: NSRange(original[i].range, in: source), with: " ") }
            guard scriptMismatch, terms.isEmpty, language?.lowercased() == "russian",
                  RussianRecognition.isCyrillicSpeech(speech as String),
                  !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(verifier) else { return nil }
            let tokens = RecognitionContext.tokens(acoustic.text)
            guard tokens.map(\.text) == acoustic.words.map(\.text),
                  let first = acoustic.words.firstIndex(where: {
                      $0.start >= target.lowerBound - 0.15 && $0.end > target.lowerBound
                  }), acoustic.words[first].start <= target.lowerBound + 0.3 else { return nil }
            let indices = acoustic.words.indices[first...].prefix { acoustic.words[$0].start < target.upperBound - 0.03 }
            let keys = indices.map { tokens[$0].key }
            let wide = [normalized(primary), normalized(verifier)]
            guard keys.count >= 2, let width = (2...keys.count).reversed().first(where: { count in
                let prefix = Array(keys.prefix(count))
                return prefix.allSatisfy(RecognitionContext.isRussianWord) && wide.allSatisfy { Self.containsOnce(prefix, in: $0) }
            }), let core = exact(), core.language?.lowercased() == "russian",
                  !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(core.verifier),
                  !BackchannelLanguage.confirmsCyrillicSource(original: source, reread: core.verifier, language: core.language)
            else { return nil }
            let narrow = core.acoustic.words, narrowKeys = normalized(core.acoustic.text)
            guard !narrow.isEmpty, RecognitionContext.tokens(core.acoustic.text).map(\.text) == narrow.map(\.text) else { return nil }
            let checked = normalized(core.verifier)
            let bounded = boundedVerifier.flatMap { reading -> [String]? in
                guard reading.language?.lowercased() == "russian",
                      !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(reading.text) else { return nil }
                return normalized(reading.text)
            }
            var independentPrimary: [String]?
            var reframedPrimary: [String]?
            func supports(_ i: Int, in reading: [String]) -> Bool {
                // An exact crop can omit its first short word. Anchor each
                // match with an adjacent word, allowing a one-word displacement.
                for a in [i - 1, i] where a >= 0 && a + 1 < width {
                    let pair = Array(keys[a...a+1])
                    if Self.containsOnce(pair, in: reading), reading.indices.contains(where: {
                        abs($0 - a) <= 1 && reading[$0...].starts(with: pair)
                    }) { return true }
                }
                return false
            }
            var count = 0
            for i in 0..<width {
                let word = acoustic.words[first + i], middle = (word.start + word.end) / 2 - target.lowerBound
                let sites = narrow.indices.filter { abs((narrow[$0].start + narrow[$0].end) / 2 - middle) <= 0.25 }
                let same = sites.contains { narrowKeys[$0] == keys[i] }
                let qwen = supports(i, in: checked)
                if !same || !qwen {
                    if independentPrimary == nil { independentPrimary = normalized(exactPrimary()) }
                    if !supports(i, in: independentPrimary ?? []) {
                        // A small change at the far end can flip Parakeet's script
                        // for the entire turn. Cut once at an acoustic word onset
                        // after the agreed prefix, keeping all of its samples.
                        guard independentPrimary?.contains(where: ParakeetRecognitionPolicy.hasDistinctCyrillicLetters) == true,
                              independentPrimary != original.map(\.key),
                              let boundary = narrow.last?.start, boundary < target.upperBound - target.lowerBound,
                              boundary >= acoustic.words[first + width - 1].end - target.lowerBound else { break }
                        if reframedPrimary == nil {
                            let reread = trimmedPrimary?(boundary) ?? ""
                            reframedPrimary = ParakeetRecognitionPolicy.hasRussianTextEvidence(reread)
                                && !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(reread) ? normalized(reread) : []
                        }
                        if !supports(i, in: reframedPrimary ?? []) {
                            guard let bounded, width >= 5 else { break }
                            if same {
                                // The source and both acoustic windows keep the onset;
                                // the exact multilingual crop can clip its first syllable.
                                let old = original.indices.contains(i) ? original[i].key : ""
                                let firstWord = i == 0 && old == keys[i] && AbbreviationFamilies.isRussianFunctionWord(old)
                                let clippedWord = i == 1 && ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(old)
                                    && old.prefix(3) == keys[i].prefix(3) && RecognitionContext.editDistance(old, keys[i]) <= 2
                                    && checked.first.map { $0.count >= 3 && $0.prefix(3) == keys[i].prefix(3)
                                        && RecognitionContext.editDistance($0, keys[i]) <= 2 } == true
                                guard firstWord || clippedWord, bounded.starts(with: keys.prefix(3)),
                                      !protectedKeys.contains(old), !TranscriptTerms.isKnownEntityForm(old) else { break }
                            } else {
                                // Two non-forced verifier windows must contain the
                                // same five-word site as both other wide decoders.
                                // The exact timed acoustic neighbours are checked below.
                                guard i >= 2, i + 2 < width, qwen,
                                      !TranscriptTerms.isKnownEntityForm(keys[i]), !RecognitionConsensus.isNumberWord(keys[i]),
                                      !RecognitionContext.markers.contains(keys[i]) else { break }
                                let site = Array(keys[(i - 2)...(i + 2)])
                                guard Self.containsOnce(site, in: checked), Self.containsOnce(site, in: bounded) else { break }
                            }
                        }
                    }
                }
                if !same {
                    guard qwen, keys[i].count >= 4, i > 0, i + 1 < keys.count, sites.contains(where: { j in
                        j > 0 && j + 1 < narrow.count && narrowKeys[j - 1] == keys[i - 1] && narrowKeys[j + 1] == keys[i + 1]
                            && narrowKeys[j].count == keys[i].count && narrowKeys[j].prefix(2) == keys[i].prefix(2)
                            && RecognitionContext.editDistance(keys[i], narrowKeys[j]) <= 2
                    }) else { break }
                }
                count += 1
            }
            let kept = Array(keys.prefix(count))
            guard count >= 2 else { return nil }
            let common = min(count, original.count)
            let edits = (0..<common).filter { i in
                let old = original[i].key
                let folded = old.replacingOccurrences(of: "і", with: "и").replacingOccurrences(of: "є", with: "е")
                    .replacingOccurrences(of: "ї", with: "и")
                return ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(old) && min(old.count, kept[i].count) >= 3
                    && !protectedKeys.contains(old) && !TranscriptTerms.isKnownEntityForm(old)
                    && RecognitionContext.editDistance(folded, kept[i]) <= min(2, kept[i].count / 2)
            }
            guard let edit = edits.first else { return nil }
            if !initialisms.isEmpty {
                let keptSurfaces = Array(indices.prefix(count).map { tokens[$0].text })
                return prefixBeforeInitialisms(original: original, initialisms: initialisms, kept: kept,
                    keptSurfaces: keptSurfaces, edits: edits, acoustic: narrowKeys, verifier: checked)
            }
            let last = first + count - 1
            let strong = count >= 4 && count * 3 >= max(original.count, narrow.count) * 2
                && acoustic.words[last].end - max(target.lowerBound, acoustic.words[first].start)
                    >= (target.upperBound - target.lowerBound) * 2 / 3
            if strong, count < narrow.count, count <= original.count + 3 {
                let names = Set(original.enumerated().filter { i, token in
                    token.text.first?.isUppercase == true && (i > 0 || TranscriptTerms.isKnownEntityForm(token.key)
                        || (token.key.count >= 3 && !TranscriptTerms.isCommonRussianWord(token.key)))
                }.map { $0.element.key })
                let important: (String) -> Bool = { key in
                    protectedKeys.contains(key) || names.contains(key) || RecognitionContext.markers.contains(key)
                        || key == "ні" || RecognitionConsensus.isNumberWord(key) || key.contains(where: \.isNumber)
                }
                let old = original.map(\.key), attested = Set(wide.flatMap { $0 } + checked + narrowKeys)
                let retain = old.filter { important($0) || ($0.count >= 3 && attested.contains($0)) }
                var remaining = kept[...]
                guard old.filter(important) == kept.filter(important) else { return nil }
                for word in retain {
                    guard let index = remaining.firstIndex(of: word) else { return nil }
                    remaining = remaining[remaining.index(after: index)...]
                }
                let range = RecognitionContext.range(in: tokens, first..<(last + 1))
                var prefix = String(acoustic.text[range])
                if source.first?.isUppercase == true { prefix = prefix.prefix(1).uppercased() + prefix.dropFirst() }
                return prefix + "…"
            }
            // A short opening licenses a spelling edit only at its own source
            // position. Keep the rest, even if the two wider decoders diverge.
            guard edits.count == 1, count <= original.count,
                  (0..<count).allSatisfy({ $0 == edit || original[$0].key == kept[$0] }),
                  !RecognitionContext.markers.contains(kept[edit]), !RecognitionConsensus.isNumberWord(kept[edit]),
                  original[edit].text.first?.isLowercase == true else { return nil }
            return source.replacingCharacters(in: original[edit].range, with: tokens[first + edit].text.lowercased())
        }

        /// Spelling evidence for the opening is independent of the rendering
        /// of a following abbreviation. Keep all words after that site verbatim.
        private func prefixBeforeInitialisms(original: [Token], initialisms: [Int], kept: [String],
                                             keptSurfaces: [String], edits: [Int],
                                             acoustic: [String], verifier: [String]) -> String? {
            guard let first = initialisms.first, let last = initialisms.last, kept.count == first, first >= 3,
                  initialisms == Array(first...last), last + 2 < original.count,
                  Self.containsOnce(kept, in: acoustic), Self.containsOnce(kept, in: verifier) else { return nil }
            let tail = Array(original[(last + 1)...].map(\.key))
            func acronymReading(_ words: [String]) -> [String]? {
                guard let left = words.indices.first(where: { words[$0...].starts(with: kept) }) else { return nil }
                let start = left + kept.count
                let ends = words.indices.filter { i in
                    i > start && i + tail.count <= words.count && words[i] == tail[0]
                        && words[i + tail.count - 1] == tail.last
                        && zip(words[i..<(i + tail.count)], tail).filter({ $0.0 == $0.1 }).count * 2 > tail.count
                }
                guard ends.count == 1, let end = ends.first, end - start <= (last - first + 1) * 3 + 1 else { return nil }
                return Array(words[start..<end])
            }
            guard let heard = acronymReading(acoustic), let checked = acronymReading(verifier) else { return nil }
            // A neighboring short pronoun may use a shared alphabet. It still
            // needs agreement at this position and a visibly damaged neighbor.
            let changes = kept.indices.filter { original[$0].key != kept[$0] }
            guard changes.allSatisfy({ i in
                (edits.contains(i) || (original[i].key.count <= 3
                    && (AbbreviationFamilies.isRussianFunctionWord(kept[i]) || ["я", "ты", "мы", "вы", "он", "она", "они"].contains(kept[i]))
                    && edits.contains(where: { abs($0 - i) == 1 }) && RecognitionContext.editDistance(original[i].key, kept[i]) == 1))
                    && !protectedKeys.contains(original[i].key) && !RecognitionContext.markers.contains(original[i].key)
                    && !RecognitionConsensus.isNumberWord(original[i].key) && !RecognitionContext.markers.contains(kept[i])
                    && !RecognitionConsensus.isNumberWord(kept[i])
                    && (i == 0 || original[i].text.first?.isUppercase != true)
            }) else { return nil }
            let result = NSMutableString(string: source)
            // A disputed original spelling stays when explicitly saved or
            // independently heard. Elide only the unidentified written tokens.
            var missing: Range<Int>?
            for i in initialisms.reversed() {
                let key = original[i].key
                if !writtenKeys.contains(key), !heard.contains(key), !checked.contains(key) {
                    missing = i..<(missing?.upperBound ?? i + 1)
                } else if let gap = missing {
                    result.replaceCharacters(in: NSRange(RecognitionContext.range(in: original, gap), in: source), with: "…")
                    missing = nil
                }
            }
            if let gap = missing { result.replaceCharacters(in: NSRange(RecognitionContext.range(in: original, gap), in: source), with: "…") }
            for i in changes.reversed() {
                let surface = keptSurfaces[i].lowercased()
                let word = original[i].text.first?.isUppercase == true
                    ? surface.prefix(1).uppercased() + surface.dropFirst()
                    : surface
                result.replaceCharacters(in: NSRange(original[i].range, in: source), with: word)
            }
            return result as String
        }

        // The acoustic decoder can skip a short word beside a run of spelled
        // letters. Keep it only if both multilingual reads agree on the full
        // phrase. A one-letter competing abbreviation does not change the
        // term backed by the timed acoustic word, source letters and primary.
        private func restoredModifier(phrase: String, primary: [String], verifier: String) -> String? {
            guard terms.count == 1, let term = terms.first else { return nil }
            let words = RecognitionContext.tokens(phrase), keys = words.map(\.key), base = term.lowercased()
            guard let t = words.firstIndex(where: { $0.text == term }), t > 0, t + 1 < words.count,
                  keys.filter({ $0 == base }).count == 1, keys.count >= 3 else { return nil }
            let variants = Set(RecognitionContext.tokens(verifier).map(\.text).filter {
                RecognitionContext.isLatinInitialism($0) && RecognitionContext.editDistance($0, term) == 1
            })
            var checked = normalized(verifier)
            for i in checked.indices where variants.contains(checked[i].uppercased()) { checked[i] = base }
            let modifiers = primary.indices.compactMap { i -> String? in
                guard primary[i] == base, i > 0 else { return nil }
                let word = primary[i - 1]
                guard RecognitionContext.isRussianWord(word), TranscriptTerms.isCommonRussianWord(word),
                      (2...10).contains(word.count), !RecognitionContext.markers.contains(word), word != "вряд",
                      word != keys[t - 1] else { return nil }
                var expanded = keys
                expanded.insert(word, at: t)
                guard Self.containsOnce(expanded, in: primary), Self.containsOnce(expanded, in: checked) else { return nil }
                return word
            }
            guard modifiers.count == 1, let modifier = modifiers.first else { return nil }
            var result = phrase
            result.insert(contentsOf: modifier + " ", at: words[t].range.lowerBound)
            return result
        }

        private func anchoredWord(sourceTokens: [Token], timed: ArraySlice<RecognitionTimedWord>,
                                  primary: [String], verifier: [String],
                                  confirm: (Range<Double>) -> (text: String, language: String?)?) -> String? {
            let distinctive = sourceTokens.indices.filter { ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(sourceTokens[$0].text) }
            guard distinctive.count == 1, let pos = distinctive.first, pos >= 2, pos + 2 < sourceTokens.count else { return nil }
            let old = sourceTokens[pos], sourceKeys = sourceTokens.map(\.key)
            guard old.text.first?.isLowercase == true, !protectedKeys.contains(old.key) else { return nil }
            let left = sourceKeys[(pos - 2)..<pos], right = sourceKeys[(pos + 1)...(pos + 2)]
            func site(in keys: [String]) -> Int? {
                guard keys.count >= 5 else { return nil }
                let matches = (2..<(keys.count - 2)).filter { i in
                    keys[(i - 2)..<i].elementsEqual(left) && keys[(i + 1)...(i + 2)].elementsEqual(right)
                }
                return matches.count == 1 ? matches.first : nil
            }
            let acoustic = timed.map { $0.text.lowercased().replacingOccurrences(of: "ё", with: "е") }
            guard site(in: sourceKeys) == pos, let center = site(in: acoustic),
                  let p = site(in: primary), let v = site(in: verifier) else { return nil }
            let word = acoustic[center], i = timed.startIndex + center
            guard primary[p] == word, verifier[v] == word, RecognitionContext.isRussianWord(word),
                  !RecognitionContext.markers.contains(word), word.count >= 4, old.key.prefix(4) == word.prefix(4),
                  RecognitionContext.editDistance(old.key, word) <= 2 else { return nil }
            let start = timed[i - 1].start, end = timed[i + 1].end
            guard start.isFinite, end.isFinite, end > start, let local = confirm(start..<end),
                  local.language?.lowercased() == "russian", !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(local.text),
                  Self.containsOnce(Array(acoustic[(center - 1)...(center + 1)]), in: normalized(local.text)) else { return nil }
            return source.replacingCharacters(in: old.range, with: timed[i].text.lowercased())
        }

        func revised(acoustic: RecognitionAcousticResult, target: Range<Double>,
                     primary: String, verifier: String, language: String?,
                     isolated: (text: String, language: String?)? = nil,
                     confirmWord: ((Range<Double>) -> (text: String, language: String?)?)? = nil) -> String? {
            guard language?.lowercased() == "russian", !acoustic.words.isEmpty,
                  target.lowerBound.isFinite, target.upperBound.isFinite else { return nil }
            if let isolated, let detected = isolated.language?.lowercased(),
               !detected.isEmpty, detected != "russian" { return nil }
            if let isolated, BackchannelLanguage.confirmsCyrillicSource(original: source,
                reread: isolated.text, language: isolated.language) { return nil }
            let tokens = RecognitionContext.tokens(acoustic.text)
            guard tokens.map(\.text) == acoustic.words.map(\.text) else { return nil }
            // RNNT token emission can precede the diarized onset by a fraction
            // of a second; a word must also extend into the actual speech.
            let indices = acoustic.words.indices.filter {
                let word = acoustic.words[$0]
                return word.start >= target.lowerBound - 0.25 && word.start < target.upperBound - 0.03
                    && word.end > target.lowerBound
            }
            guard let first = indices.first, let last = indices.last, indices.count == last - first + 1 else { return nil }
            let span = first..<(last + 1)
            let phrase = String(acoustic.text[RecognitionContext.range(in: tokens, span)])
            let keys = normalized(phrase)
            let checked = normalized(verifier), multilingual = normalized(primary)
            let originals = normalized(source)
            let isolatedAgreement = isolated.map { reading in
                reading.language?.lowercased() == "russian" && originals.count == keys.count
                    && normalized(reading.text) == keys
            } ?? false
            let supported = Self.containsOnce(keys, in: checked) || isolatedAgreement
            let negations = RecognitionContext.markers
            let anchored = originals.contains { old in keys.contains { new in
                let folded = old.replacingOccurrences(of: "і", with: "и")
                return (folded.count >= 3 && folded == new)
                    || (min(folded.count, new.count) >= 4 && folded.prefix(4) == new.prefix(4))
            } }
            let completed = scriptMismatch && !supported
                ? restoredModifier(phrase: phrase, primary: multilingual, verifier: verifier) : nil
            // Collapse letter runs before comparing lengths. A clipped decode can
            // agree verbatim across models while omitting part of the turn.
            if scriptMismatch, anchored, originals.filter(negations.contains) == keys.filter(negations.contains),
               originals.filter(protectedKeys.contains) == keys.filter(protectedKeys.contains),
               keys.count >= 2, keys.count * 3 >= originals.count * 2, keys.count <= originals.count + 3,
               !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(phrase),
               completed != nil || supported || (Self.containsOnce(keys, in: multilingual)
                    && !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(verifier)
                    && !terms.isEmpty),
               RussianRecognition.words(source) != keys {
                var result = completed ?? phrase
                if source.first?.isUppercase == true, let first = result.first, first.isLowercase {
                    result = first.uppercased() + result.dropFirst()
                }
                if let last = source.last, ".!?…".contains(last) { result.append(last) }
                return result
            }
            let sourceTokens = RecognitionContext.tokens(source)
            if scriptMismatch, terms.isEmpty, let confirmWord,
               let word = anchoredWord(sourceTokens: sourceTokens, timed: acoustic.words[span],
                                       primary: multilingual, verifier: checked, confirm: confirmWord) { return word }
            // The rest of the sentence can disagree while the locally spelled
            // acronym is independently supported at this time.
            guard terms.count == 1, let term = terms.first, tokens[span].filter({ $0.text == term }).count == 1,
                  normalized(primary).contains(term.lowercased()) || checked.contains(term.lowercased()),
                  let match = Self.runs(in: sourceTokens, text: source, term: term).first else { return nil }
            return source.replacingCharacters(in: RecognitionContext.range(in: sourceTokens, match), with: term)
        }
    }

    func scriptRepair(for target: TranscriptSegment, vocabulary: @autoclosure () -> String, neighbors knownNeighbors: Neighbors? = nil) -> ContextualScriptRepair? {
        let text = target.text, duration = target.end - target.start
        guard (0.45...9).contains(duration), !Self.hasLetterDictation(text),
              TranscriptOrthography.literalRanges(in: text).isEmpty, !text.contains(where: \.isNumber) else { return nil }
        let words = Self.tokens(text)
        guard (2...18).contains(words.count) else { return nil }
        let script = ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(text)
        // An independent multilingual reading of the isolated turn already
        // confirmed this spelling. Neighbors can be in a different language.
        if script, target.independentRecognitionLanguage == true || target.speakerEvidenceIsMixed == true
            || byEnd[partition(byEnd) { $0.end <= target.start }...].contains(where: {
                $0.segment.id != target.id && $0.segment.audioFile == target.audioFile && $0.segment.start < target.end
            }) { return nil }
        let split = zip(words, words.dropFirst()).contains { a, b in
            min(a.text.count, b.text.count) == 1 && max(a.text.count, b.text.count) <= 3
                && (a.text.first?.isUppercase == true || b.text.first?.isUppercase == true)
        }
        guard script || split else { return nil }
        let nearby = knownNeighbors ?? neighbors(around: target)
        let excerpts = nearby.preceding + nearby.following
        guard excerpts.contains(where: BackchannelLanguage.isRussianContext),
              !excerpts.contains(where: Self.hasLetterDictation) else { return nil }
        let dictionary = Self.terms(in: vocabulary())
        let possible = Set(dictionary + excerpts.flatMap { Self.tokens($0).map(\.text) })
        let terms = possible.filter { $0.count >= 3 && Self.isLatinInitialism($0)
            && ContextualScriptRepair.runs(in: words, text: text, term: $0).count == 1 }
        guard terms.count <= 1, script || terms.count == 1 else { return nil }
        let sourceKeys = words.map(\.key)
        let writtenTerms = dictionary.flatMap { term -> [String] in
            let keys = Self.tokens(term).map(\.key)
            return !keys.isEmpty && keys.count <= sourceKeys.count && (0...(sourceKeys.count - keys.count)).contains { offset in
                sourceKeys[offset..<(offset + keys.count)].elementsEqual(keys)
            } ? keys : []
        }
        // Preserve names even when they have never appeared in the dictionary.
        let latinWords = words.filter { $0.text.range(of: #"\p{Latin}"#, options: .regularExpression) != nil }
        return ContextualScriptRepair(source: text, terms: Array(terms), scriptMismatch: script,
                                      protectedKeys: Set(writtenTerms + latinWords.map(\.key)), writtenKeys: Set(writtenTerms))
    }
}

extension RecognitionContext.ContextualScriptRepair {
    /// A false start before a compound can send the exact Russian utterance into
    /// another script. Confirm the complete compound and noun in one bounded
    /// reread. The adjoining clause must already be audible on the exact turn.
    func timedCompound(acoustic: RecognitionAcousticResult, target: Range<Double>, primary: String,
                       verifier: String, language: String?, exact: () -> IsolatedReading?,
                       bounded: (Range<Double>) -> (acoustic: String, primary: String, verifier: String, language: String?)?) -> String? {
        let old = RecognitionContext.tokens(source), speech = RecognitionContext.tokens(primary)
        guard scriptMismatch, terms.isEmpty, language?.lowercased() == "russian",
              RussianRecognition.isCyrillicSpeech(source), (7...18).contains(old.count),
              ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(old[0].text),
              !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(primary + verifier),
              !source.contains(where: { "!?…—–".contains($0) }),
              old.allSatisfy({ !protectedKeys.contains($0.key) }),
              let ending = old.last, ending.text == ending.text.lowercased(),
              !TranscriptTerms.isCommonRussianWord(ending.key), !RecognitionConsensus.isSensitiveAtCut(ending.key)
        else { return nil }

        let restart = old[0].key.replacingOccurrences(of: "і", with: "и").replacingOccurrences(of: "є", with: "е")
        guard restart.count >= 5, !RecognitionConsensus.isSensitiveAtCut(restart),
              old[1].key.hasPrefix(String(restart.dropLast(1))), old[1].text == old[1].text.lowercased() else { return nil }
        let tail = old[3..<(old.count - 1)].map(\.key)
        let sites = speech.indices.filter { i in
            guard i + 2 + tail.count <= speech.count else { return false }
            let compound = speech[i].key, noun = speech[i + 1].key
            return Self.sameCompoundStem(compound, old[1].key) && noun.count >= 4
                && SpokenVocabulary.distance(noun, old[2].key) <= 1
                && [compound, noun].allSatisfy { TranscriptTerms.isCommonRussianWord($0) && !RecognitionConsensus.isSensitiveAtCut($0) }
                && primary[speech[i].range.upperBound..<speech[i + 1].range.lowerBound].allSatisfy({ $0 == " " })
                && speech[(i + 2)..<(i + 2 + tail.count)].map(\.key) == tail
        }
        guard sites.count == 1, let i = sites.first else { return nil }
        let reading = Array(speech[i..<(i + 2 + tail.count)])
        let pair = reading.prefix(2).map(\.key), keys = reading.map(\.key)
        let wideCheck = RecognitionContext.tokens(verifier)
        let wideMatches = Self.compoundRanges(keys, in: verifier, splitAt: [0, keys.count - 1])
        func canElide(_ word: RecognitionContext.Token) -> Bool {
            !RecognitionConsensus.isSensitiveAtCut(word.key)
                && !(word.text.first?.isUppercase == true && word.text.dropFirst().contains(where: \.isLowercase))
        }
        guard reading.allSatisfy({ $0.text.dropFirst().allSatisfy({ !$0.isUppercase }) }),
              i + reading.count < speech.count, canElide(speech[i + reading.count]),
              wideMatches.count == 1, let matched = wideMatches.first, matched.upperBound < wideCheck.count,
              canElide(wideCheck[matched.upperBound]),
              let isolated = exact(), isolated.language?.lowercased() == "russian",
              !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(isolated.verifier) else { return nil }

        let narrow = isolated.acoustic.words, wide = acoustic.words
        guard narrow.count == old.count, Self.sameCompoundStem(pair[0], narrow[1].text.lowercased()),
              narrow[2].text.lowercased() == pair[1],
              Self.sameCompoundStem(old[1].key, narrow[1].text.lowercased()),
              narrow[0].text.lowercased().hasPrefix(String(restart.dropLast(1))),
              ![primary, verifier, isolated.verifier, isolated.acoustic.text].contains(where: {
                  RussianRecognition.words($0).contains(ending.key)
              }) else { return nil }

        // Wide and exact acoustic words must occupy the same position. At
        // most the spelling of an already present loanword may change scripts.
        let wideStarts = wide.indices.filter { j in
            j >= 3 && j + keys.count < wide.count && keys.indices.allSatisfy { k in
                let wideWord = wide[j + k], localWord = narrow[k + 1]
                guard wideWord.start >= target.lowerBound - 0.12, wideWord.end <= target.upperBound + 0.12,
                      abs(wideWord.start - target.lowerBound - localWord.start) <= 0.16 else { return false }
                let local = Self.compoundSound(localWord.text), broad = Self.compoundSound(wideWord.text)
                if k == 0 { return Self.sameCompoundStem(pair[0], wideWord.text.lowercased()) }
                guard local == Self.compoundSound(keys[k]) else { return false }
                if local == broad { return true }
                return k == keys.count - 1 && localWord.text.allSatisfy({ $0.isASCII && $0.isLetter })
                    && local.count >= 5 && broad.count == local.count && local.dropLast() == broad.dropLast()
                    && ["bp", "pb", "td", "dt", "kg", "gk"].contains(String(local.suffix(1)) + String(broad.suffix(1)))
            }
        }
        guard wideStarts.count == 1, let j = wideStarts.first,
              wide[j - 1].start <= target.lowerBound + 0.2, wide[j - 1].end >= target.lowerBound,
              wide[j - 1].text.lowercased().hasPrefix(String(restart.dropLast(1))) else { return nil }

        // Verify the exact clause as well. A phonetic variant of its final
        // loanword is acceptable only with an exact transliteration in GigaAM
        // and the entire same spelling (possibly split) in both wide reads.
        let check = RecognitionContext.tokens(isolated.verifier)
        let anchors = Self.compoundRanges(Array(tail.dropLast()), in: isolated.verifier, splitAt: [])
        guard anchors.count == 1, let anchor = anchors.first, anchor.upperBound < check.count,
              let term = tail.last else { return nil }
        guard anchor.upperBound + 1 < check.count, canElide(check[anchor.upperBound + 1]) else { return nil }
        let heardTerm = check[anchor.upperBound].key
        if heardTerm != term {
            guard narrow[old.count - 2].text.allSatisfy({ $0.isASCII && $0.isLetter }),
                  term.count >= 5, heardTerm.prefix(2) == term.prefix(2), heardTerm.suffix(3) == term.suffix(3),
                  SpokenVocabulary.distance(heardTerm, term) <= 2 else { return nil }
        }

        // Keep two timed words before the false start for context and stop
        // at the next token's onset, including the pause after the noun.
        let left = wide[j - 3].start, right = wide[j + 2].start
        let context = wide[(j - 3)..<(j - 1)].map { $0.text.lowercased() }
        guard left < target.lowerBound, left < right, right <= target.upperBound, right - left <= 6,
              context.contains(where: { $0.count >= 4 }),
              let extra = bounded(left..<right), extra.language?.lowercased() == "russian",
              [extra.acoustic, extra.primary, extra.verifier].allSatisfy({ text in
                  guard !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(text) else { return false }
                  let matches = Self.compoundRanges(pair, in: text, splitAt: [0])
                  let local = RecognitionContext.tokens(text).map(\.key)
                  guard matches.count == 1, let match = matches.first, match.upperBound == local.count,
                        local.starts(with: context), (context.count...context.count + 1).contains(match.lowerBound) else { return false }
                  return match.lowerBound == context.count || local[context.count].hasPrefix(String(restart.dropLast(1)))
              }) else { return nil }
        let range = reading[0].range.lowerBound..<reading[reading.count - 1].range.upperBound
        return "… " + String(primary[range]) + "…"
    }

    private static func sameCompoundStem(_ a: String, _ b: String) -> Bool {
        let length = min(a.count, b.count)
        return length >= 7 && abs(a.count - b.count) <= 2 && a.prefix(length - 1) == b.prefix(length - 1)
    }

    private static func compoundSound(_ text: String) -> String {
        (text.applyingTransform(.toLatin, reverse: false) ?? text)
            .folding(options: .diacriticInsensitive, locale: nil).lowercased()
    }

    /// Join at most two tokens to confirm a word already supplied in full.
    /// Never join across a quote, pause, clause boundary or hyphenated phrase
    /// when its complete lexical form differs from the reference.
    private static func compoundRanges(_ keys: [String], in text: String, splitAt: Set<Int>) -> [Range<Int>] {
        let words = RecognitionContext.tokens(text)
        return words.indices.compactMap { start in
            var j = start
            for (k, key) in keys.enumerated() {
                guard j < words.count else { return nil }
                if k == 1, splitAt.contains(0),
                   !text[words[j - 1].range.upperBound..<words[j].range.lowerBound].allSatisfy({ $0 == " " }) { return nil }
                if words[j].key == key { j += 1; continue }
                guard splitAt.contains(k), j + 1 < words.count, min(words[j].key.count, words[j + 1].key.count) >= 2,
                      words[j].key + words[j + 1].key == key,
                      text[words[j].range.upperBound..<words[j + 1].range.lowerBound].allSatisfy({ $0 == " " || "-‐‑".contains($0) })
                else { return nil }
                j += 2
            }
            return start..<j
        }
    }
}
