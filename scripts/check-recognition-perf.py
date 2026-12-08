#!/usr/bin/env python3
"""Flag expensive work nested in Swift recognition loops."""
import argparse
from bisect import bisect_right
from dataclasses import dataclass
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
from pretest import is_recognition_core_file


ROOT = Path(__file__).resolve().parents[1]
TERMS = {"allTerms", "terms", "numericTerms", "nonNumericTerms", "entries", "lexicon"}
ITERATORS = {"map", "filter", "contains", "first", "allSatisfy", "compactMap", "flatMap", "forEach"}
PREPARED_TYPES = {"ParsedTerms", "PreparedVocabulary", "PreparedLexicon", "CompiledGlossaryMatcher"}
HEAVY_TYPES = {"AbbreviationFamilies", "SpokenVocabulary", "TechnologyVocabulary", "NSRegularExpression"}
SEGMENT_FILES = {"RecognitionContext.swift", "Transcriber.swift"}
TOKEN = re.compile(r'//|/\*|#+(?=["/])|"|\$?\w+|[^\s]')
BLOCK_MARKER = re.compile(r"/\*|\*/")
OPT_OUT = re.compile(r"//\s*perf-checked:\s*\S")
RULES = {
    "no-nested-term-scan": "Move the dictionary scan out of the outer term loop or use a prepared index.",
    "no-unfolded-contains-in-loop": "Compute foldedText once per text and pass it to RecognitionVocabulary.contains.",
    "no-heavy-ctor-in-loop": "Prepare or retrieve the dictionary index or regex before iterating.",
    "no-full-segment-scan-in-loop": "Use a bounded segment lookup or build an index before iterating.",
}


def comment_end(source, start, opening):
    if opening == "//":
        end = source.find("\n", start + 2)
        return len(source) if end < 0 else end
    cursor = start + 2
    depth = 1
    while marker := BLOCK_MARKER.search(source, cursor):
        cursor = marker.end()
        depth += 1 if marker[0] == "/*" else -1
        if not depth:
            return cursor
    return len(source)


def interpolation_end(source, cursor):
    depth = 1
    while match := TOKEN.search(source, cursor):
        token = match[0]
        cursor = match.end()
        if token in {"//", "/*"}:
            cursor = comment_end(source, match.start(), token)
        elif token == '"' or token.startswith("#") and token != "#":
            cursor = literal_end(source, match.start(), "" if token == '"' else token)
        elif token == "(":
            depth += 1
        elif token == ")":
            depth -= 1
            if not depth:
                return cursor
    return len(source)


def literal_end(source, start, hashes):
    quote = start + len(hashes)
    if source[quote] == "/":
        closing = "/" + hashes
    else:
        closing = ('"""' if source.startswith('"""', quote) else '"') + hashes
    cursor = quote + (3 if closing.startswith('"""') else 1)
    escape = "\\" + hashes
    while cursor < len(source):
        if closing.startswith('"') and source.startswith(escape + "(", cursor):
            cursor = interpolation_end(source, cursor + len(escape) + 1)
        elif source.startswith(escape, cursor):
            cursor += len(escape) + 1
        elif source.startswith(closing, cursor):
            return cursor + len(closing)
        else:
            cursor += 1
    return len(source)


def tokenize(source):
    """Keep offsets while dropping Swift comments and literals."""
    tokens, offsets, opt_outs = [], [], []
    cursor = 0
    while match := TOKEN.search(source, cursor):
        token = match[0]
        cursor = match.end()
        if token in {"//", "/*"}:
            cursor = comment_end(source, match.start(), token)
            if token == "//" and OPT_OUT.match(source[match.start():cursor]):
                opt_outs.append(match.start())
        elif token == '"' or token.startswith("#") and token != "#":
            cursor = literal_end(source, match.start(), "" if token == '"' else token)
            tokens.append("<literal>")
            offsets.append(match.start())
        elif token == "/" and tokens and tokens[-1] in {"=", "(", ",", ":", "return"} and (
                bare_regex := re.match(r"/(?=\S)(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n])+/",
                                       source[match.start():])):
            cursor = match.start() + bare_regex.end()
            tokens.append("<literal>")
            offsets.append(match.start())
        else:
            tokens.append(token)
            offsets.append(match.start())
    return tokens, offsets, opt_outs


@dataclass(frozen=True)
class Scope:
    start: int
    end: int
    term: bool = False


class Scan:
    def __init__(self, tokens):
        self.tokens = tokens
        self.pairs = {}
        openings = []
        for i, token in enumerate(tokens):
            if token in {"(", "[", "{"}:
                openings.append((token, i))
            elif openings and {"(": ")", "[": "]", "{": "}"}[openings[-1][0]] == token:
                _, start = openings.pop()
                self.pairs[start] = i
        self.exempt = []
        self.loops = []
        self.term_scans = set()

    def top_level(self, start, end):
        while start < end:
            yield start
            start = self.pairs.get(start, start) + 1

    def term_collection_start(self, end):
        while end >= 2 and self.tokens[end - 1] == "." and self.tokens[end] in {"lazy", "values", "indices"}:
            end -= 2
        if self.tokens[end] in TERMS:
            return end
        if self.tokens[max(0, end - 2):end + 1] == ["parsed", ".", "all"]:
            return end - 2
        return None

    def body(self, start):
        for i in self.top_level(start, len(self.tokens)):
            if self.tokens[i] in {"}", ";"}:
                break
            if self.tokens[i] == "{":
                return i
        return None

    def add_loop(self, body, term=False, start=None):
        if body in self.pairs:
            self.loops.append(Scope(body + 1 if start is None else start, self.pairs[body], term))

    def classify_loop(self, i):
        tokens = self.tokens
        kind = tokens[i]
        body = self.body(i + 1)
        if body is None:
            return
        if kind != "for":
            self.add_loop(body)
            return
        binding = next((p for p in self.top_level(i + 1, body) if tokens[p] == "in"), None)
        if binding is None:
            return  # 'for' is also an argument label.
        where = next((p for p in self.top_level(binding + 1, body) if tokens[p] == "where"), body)
        collection = list(self.top_level(binding + 1, where))
        # A wrapper such as Array(terms) or zip(terms, readings) still
        # iterates over the dictionary if that is a direct argument.
        if len(collection) == 2 and tokens[collection[1]] == "(":
            collection = list(self.top_level(collection[1] + 1, self.pairs[collection[1]]))
        term = any(self.term_collection_start(p) is not None for p in collection)
        if term:
            self.term_scans.add(i)
        self.add_loop(body, term, where + 1 if where < body else None)

    def classify_iterator(self, i):
        tokens = self.tokens
        receiver = self.term_collection_start(i - 2) if i >= 2 else None
        args = i + 1
        closures = []
        if args in self.pairs and tokens[args] == "(":
            end = self.pairs[args]
            closures.extend(p for p in self.top_level(args + 1, end) if tokens[p] == "{")
            predicate = bool(closures) or tokens[args + 1:args + 3] == ["where", ":"]
            # With parentheses, a following brace may be an if/guard body.
            if tokens[i] == "contains" and not predicate:
                return
        elif tokens[args:args + 1] == ["{"]:
            closures.append(args)
        else:
            return
        if receiver is not None:
            self.term_scans.add(receiver)
        for closure in closures:
            self.add_loop(closure, receiver is not None)

    def classify_cache(self, i):
        tokens = self.tokens
        body = self.body(i + 1)
        if body not in self.pairs:
            return
        end = self.pairs[body]
        if tokens[i] in {"struct", "class"} and tokens[i + 1] in PREPARED_TYPES:
            for member in self.top_level(body + 1, end):
                if tokens[member] == "init" and tokens[member + 1] in {"(", "?", "!"}:
                    initializer = self.body(member + 1)
                    if initializer in self.pairs:
                        self.exempt.append(Scope(initializer + 1, self.pairs[initializer]))
        elif tokens[i] == "func":
            implementation = tokens[body + 1:end]
            # A cache factory both reads and publishes a prepared result.
            # A general function that merely accesses a cache remains checked.
            signature = tokens[i:body]
            cache_factory = "NSCache" in signature or (
                (PREPARED_TYPES.intersection(signature) or tokens[i + 1].startswith("cached"))
                and "object" in implementation and "setObject" in implementation
            )
            if cache_factory:
                self.exempt.append(Scope(body + 1, end))
        elif tokens[i] in {"let", "var"} and "NSCache" in tokens[i:body]:
            if tokens[body - 1] == "=" and tokens[end + 1:end + 2] == ["("]:
                self.exempt.append(Scope(body + 1, end))

    def has_folded_text(self, args):
        return any(self.tokens[i:i + 2] == ["foldedText", ":"] for i in
                   self.top_level(args + 1, self.pairs.get(args, args)))

    def findings(self, segment_file):
        tokens = self.tokens
        for i, token in enumerate(tokens):
            previous = tokens[i - 1] if i else None
            if token in {"for", "while", "repeat"} and previous not in {".", "("} and tokens[i + 1:i + 2] != [":"]:
                self.classify_loop(i)
            elif previous == "." and token in ITERATORS:
                self.classify_iterator(i)
            elif token in {"struct", "class", "func"} or (
                    token in {"let", "var"} and tokens[i + 2:i + 4] == [":", "NSCache"]):
                self.classify_cache(i)
        events = {}
        for scopes, kind in ((self.loops, "loop"), (self.exempt, "cache"),
                             ([scope for scope in self.loops if scope.term], "term")):
            for scope in scopes:
                events.setdefault(scope.start, []).append((kind, 1))
                events.setdefault(scope.end, []).append((kind, -1))
        active = dict.fromkeys(("loop", "cache", "term"), 0)
        for i, token in enumerate(tokens):
            for kind, delta in events.get(i, ()):
                active[kind] += delta
            if active["term"] and i in self.term_scans:
                yield i, "no-nested-term-scan"
            if not active["loop"]:
                continue
            if tokens[i:i + 4] == ["RecognitionVocabulary", ".", "contains", "("] and not self.has_folded_text(i + 3):
                yield i, "no-unfolded-contains-in-loop"
            if not active["cache"] and (
                    token in HEAVY_TYPES and (tokens[i + 1:i + 2] == ["("]
                                             or tokens[i + 1:i + 4] == [".", "init", "("])
                    or tokens[i:i + 4] == ["RecognitionContext", ".", "explicitFormIndex", "("]):
                yield i, "no-heavy-ctor-in-loop"
            if segment_file and (tokens[i:i + 3] in (["segments", ".", "filter"],
                    ["byStart", ".", "contains"], ["byEnd", ".", "contains"])
                    and tokens[i + 3:i + 4] in (["("], ["{"])):
                yield i, "no-full-segment-scan-in-loop"


def findings(path):
    source = path.read_text(encoding="utf-8")
    newlines = [match.start() for match in re.finditer("\n", source)]
    tokens, offsets, opt_outs = tokenize(source)
    suppressed = set()
    for offset in opt_outs:
        row = bisect_right(newlines, offset)
        suppressed.add(row + 1)
        line_start = newlines[row - 1] + 1 if row else 0
        if not source[line_start:offset].strip():
            suppressed.add(row + 2)
    for token, rule in Scan(tokens).findings(path.name in SEGMENT_FILES):
        line = bisect_right(newlines, offsets[token]) + 1
        if line not in suppressed:
            yield line, rule


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="*", type=Path)
    args = parser.parse_args()
    paths = args.files or [
        *sorted(path for path in (ROOT / "Sources/PisaCore").rglob("*.swift")
                if is_recognition_core_file(path.name)),
        ROOT / "Sources/Pisa/Transcriber.swift",
    ]
    failed = False
    for path in paths:
        path = path.resolve()
        display = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
        try:
            for line, rule in findings(path):
                print(f"{display}:{line}: {rule} — {RULES[rule]}")
                failed = True
        except (OSError, UnicodeError) as error:
            print(f"{display}:1: read-error — {error}")
            failed = True
    if not failed:
        print(f"Recognition performance check passed ({len(paths)} files).")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
