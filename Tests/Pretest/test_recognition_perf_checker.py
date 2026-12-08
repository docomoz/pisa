import re
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest


CHECKER = Path(__file__).resolve().parents[2] / "scripts/check-recognition-perf.py"


class RecognitionPerfCheckerTests(unittest.TestCase):
    def assert_check(self, source, *findings, filename="RecognitionContext.swift"):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / filename
            path.write_text(textwrap.dedent(source).lstrip("\n"), encoding="utf-8")
            result = subprocess.run([sys.executable, str(CHECKER), str(path)],
                                    capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, int(bool(findings)), result.stdout + result.stderr)
        actual = re.findall(r"^.+:(\d+): ([a-z-]+) — .+$", result.stdout, flags=re.M)
        self.assertEqual(actual, [(str(line), rule) for line, rule in findings], result.stdout)

    def test_nested_term_scans_in_loops_and_closures(self):
        self.assert_check("""
            for term in parsed.all {
                for entry in numericTerms where entry.term != term {
                    check(entry)
                }
                let match = entries.contains(where: { $0.term == term })
            }
            terms.filter { term in
                lexicon.lazy.filter(isRelated).contains(term)
            }
        """, (2, "no-nested-term-scan"), (5, "no-nested-term-scan"),
            (8, "no-nested-term-scan"))

    def test_independent_scans_and_member_lookups_are_allowed(self):
        self.assert_check("""
            for term in terms {
                words.filter { sharesPrefix(term, $0) }
                lookup.contains(term)
            }
            parsed.all.contains(where: matches)
            numericTerms.filter(eligible)
        """)

    def test_contains_requires_top_level_folded_argument_in_iterators(self):
        self.assert_check("""
            for text in texts {
                RecognitionVocabulary.contains(term, in: makeText(foldedText: text))
            }
            texts.first(where: { RecognitionVocabulary.contains(term, in: $0) })
            texts.allSatisfy { RecognitionVocabulary.contains(term, in: $0) }
        """, (2, "no-unfolded-contains-in-loop"), (4, "no-unfolded-contains-in-loop"),
            (5, "no-unfolded-contains-in-loop"))

    def test_contains_with_folded_argument_and_outside_loop(self):
        self.assert_check("""
            RecognitionVocabulary.contains(term, in: text)
            texts.filter {
                RecognitionVocabulary.contains(
                    term, in: $0, foldedText: fold($0)
                )
            }
        """)

    def test_heavy_constructors_in_iterator_closures(self):
        self.assert_check("""
            turns.map { AbbreviationFamilies($0.vocabulary) }
            turns.compactMap(transform: { SpokenVocabulary($0.vocabulary) })
            turns.flatMap { TechnologyVocabulary.init($0.vocabulary).entries }
            turns.first(where: { (try? NSRegularExpression(pattern: $0)) != nil })
            turns.contains { RecognitionContext.explicitFormIndex(for: $0).isEmpty }
            while hasNext() { _ = SpokenVocabulary(next()) }
        """, *((line, "no-heavy-ctor-in-loop") for line in range(1, 7)))

    def test_one_time_initializers_and_cache_factories(self):
        self.assert_check("""
            struct ParsedTerms {
                init(_ terms: [String]) {
                    expressions = terms.compactMap { try? NSRegularExpression(pattern: $0) }
                }
            }
            static func preparedVocabulary(for vocabulary: String) -> PreparedVocabulary {
                if let hit = cache.object(forKey: vocabulary) { return hit }
                let entries = terms.map { AbbreviationFamilies($0) }
                let built = PreparedVocabulary(entries)
                cache.setObject(built, forKey: vocabulary)
                return built
            }
            let cache: NSCache<NSString, PreparedVocabulary> = {
                let cache = NSCache<NSString, PreparedVocabulary>()
                seeds.forEach { cache.setObject(SpokenVocabulary($0), forKey: $0) }
                return cache
            }()
            let compiled = try NSRegularExpression(pattern: pattern)
            xs.contains(SpokenVocabulary(vocabulary))
        """)

    def test_other_initializers_and_unrelated_cache_use_are_checked(self):
        self.assert_check("""
            struct Pipeline {
                init(_ turns: [Turn]) {
                    entries = turns.map { SpokenVocabulary($0.vocabulary) }
                }
            }
            func uncached(vocabulary: String) {
                turns.map { SpokenVocabulary($0.vocabulary) }
                cache.setObject(value, forKey: key)
            }
        """, (3, "no-heavy-ctor-in-loop"), (7, "no-heavy-ctor-in-loop"))

    def test_full_segment_scans_are_file_specific(self):
        snippet = """
            targets.map { target in
                segments.filter { $0.start < target.start }
                byStart.contains(where: { $0.id == target.id })
                byEnd.contains(target)
            }
            let relevant = segments.filter(isRelevant)
        """
        for filename in ("RecognitionContext.swift", "Transcriber.swift"):
            with self.subTest(filename=filename):
                self.assert_check(snippet, *((line, "no-full-segment-scan-in-loop") for line in (2, 3, 4)),
                                  filename=filename)
        self.assert_check(snippet, filename="RecognitionConsensus.swift")

    def test_opt_out_is_local_and_needs_a_real_comment_with_a_reason(self):
        self.assert_check("""
            for term in terms {
                // perf-checked: inputs are capped by the caller
                terms.filter(matches)
                terms.filter(alsoMatches) // perf-checked: spans are capped
                terms.filter(reallyMatches) // perf-checked:
                terms.filter(nested) + "// perf-checked: string"
                terms.filter(next)
            }
        """, *((line, "no-nested-term-scan") for line in (5, 6, 7)))

    def test_comments_strings_regex_literals_and_braces_are_ignored(self):
        self.assert_check('''
            /* for term in terms { /* terms.filter( */ } */
            let prose = #"terms.filter { SpokenVocabulary($0) }"#
            let docs = """
                for term in terms { terms.filter(isRelated) }
                """
            let raw = #"\\#(nested("terms.filter { NSRegularExpression("))"#
            let regex = #/terms.filter { NSRegularExpression( /#
            // for term in terms {
            let outside = SpokenVocabulary(vocabulary)
            for term in terms {
                let braces = "}{"
                check(term)
            }
            let regex = /[{}]/
            let after = SpokenVocabulary(vocabulary)
        ''')

    def test_old_has_glossary_anchored_candidate_rebuild(self):
        self.assert_check("""
            func hasGlossaryAnchoredCandidate() -> Bool {
                for i in source.indices {
                    for width in 1...3 {
                        if numericTerms.contains(where: { entry in
                            let matches = allTerms.filter { accepts($0, entry) }
                            return matches.isEmpty
                        }) { return true }
                    }
                }
                return false
            }
        """, (5, "no-nested-term-scan"), filename="RussianRecognition.swift")
        self.assert_check("""
            func hasGlossaryAnchoredCandidate() -> Bool {
                let parsed = parsedTerms(for: vocabulary)
                for i in source.indices {
                    let matches = glossarySpanMatches(source[i], matchers: parsed.allMatchers)
                    if parsed.numericTerms.contains(where: { matches.allows($0.term) }) {
                        return true
                    }
                }
                return false
            }
        """, filename="RussianRecognition.swift")


if __name__ == "__main__":
    unittest.main()
