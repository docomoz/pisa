#!/usr/bin/env python3
"""Keep font, leading and tracking together in the shared text styles."""
import os
from pathlib import Path
import re
import sys

def compact_actions_in_form_rows(source):
    markers = re.compile(
        r'(?P<row>\bHStack\s*(?:\([^{}]*\))?\s*(?=\{))'
        r'|(?P<field>\bFormTextField\s*\('
        r'|\bSearchField\s*\((?![^()]*\bcompact:\s*true))'
        r'|(?P<button>\.actionButton\([^()]*\bsize:\s*\.small\b)'
        r'|(?P<brace>[{}])'
    )
    scopes = []
    next_is_row = False
    for match in markers.finditer(source):
        if match.lastgroup == 'row':
            next_is_row = True
        elif match[0] == '{':
            scopes.append({'field': False, 'buttons': []} if next_is_row else None)
            next_is_row = False
        elif match[0] == '}':
            if scopes:
                row = scopes.pop()
                if row is not None and row['field']:
                    yield from row['buttons']
        elif scopes and scopes[-1] is not None:
            row = scopes[-1]
            if match.lastgroup == 'field':
                row['field'] = True
            else:
                row['buttons'].append(match)


def _matching_forward(text, start, open_char, close_char):
    depth = 0
    for idx in range(start, len(text)):
        ch = text[idx]
        if ch == open_char:
            depth += 1
        elif ch == close_char:
            depth -= 1
            if depth == 0:
                return idx + 1
    return len(text)


def _matching_backward(text, close_idx, open_char, close_char):
    depth = 0
    for idx in range(close_idx, -1, -1):
        ch = text[idx]
        if ch == close_char:
            depth += 1
        elif ch == open_char:
            depth -= 1
            if depth == 0:
                return idx
    return 0


def _modifier_chain_has_focusable_false(source, match):
    chain_start = match.start()
    pos = match.start()
    while pos > 0:
        while pos > 0 and source[pos - 1].isspace():
            pos -= 1
        if pos == 0:
            break
        if source[pos - 1] == '}':
            pos = _matching_backward(source, pos - 1, '{', '}')
            while pos > 0 and source[pos - 1].isspace():
                pos -= 1
            if pos > 0 and source[pos - 1] == ')':
                pos = _matching_backward(source, pos - 1, '(', ')')
        elif source[pos - 1] == ')':
            pos = _matching_backward(source, pos - 1, '(', ')')
        else:
            break
        while pos > 0 and source[pos - 1].isspace():
            pos -= 1
        ident_end = pos
        while pos > 0 and (source[pos - 1].isalnum() or source[pos - 1] == '_'):
            pos -= 1
        if pos == ident_end or pos == 0 or source[pos - 1] != '.':
            break
        pos -= 1
        chain_start = pos

    chain_end = match.end()
    pos = match.end()
    n = len(source)
    while pos < n:
        while pos < n and source[pos].isspace():
            pos += 1
        if pos >= n or source[pos] != '.':
            break
        pos += 1
        ident_start = pos
        while pos < n and (source[pos].isalnum() or source[pos] == '_'):
            pos += 1
        if pos == ident_start:
            break
        while pos < n and source[pos].isspace():
            pos += 1
        if pos < n and source[pos] == '(':
            pos = _matching_forward(source, pos, '(', ')')
            while pos < n and source[pos].isspace():
                pos += 1
        if pos < n and source[pos] == '{':
            pos = _matching_forward(source, pos, '{', '}')
        chain_end = pos

    return bool(re.search(r'\.focusable\(\s*false\s*\)', source[chain_start:chain_end]))


def bare_plain_buttons(source):
    for match in re.finditer(r'\.buttonStyle\(\s*(?:\.plain|PlainButtonStyle\(\s*\))\s*\)', source):
        if not _modifier_chain_has_focusable_false(source, match):
            yield match


def form_suggestion_overlays_missing_tab_order(source):
    for match in re.finditer(r'\bFormSuggestionOverlay(?:\s*\.init)?\s*\(', source):
        open_idx = match.end() - 1
        close_idx = _matching_forward(source, open_idx, '(', ')')
        args = source[open_idx + 1:max(open_idx + 1, close_idx - 1)]
        depth = 0
        top_level_chars = []
        for ch in args:
            if ch in '([{':
                depth += 1
            elif ch in ')]}':
                depth = max(0, depth - 1)
            elif depth == 0:
                top_level_chars.append(ch)
        if not re.search(r'\btabOrder\s*:', ''.join(top_level_chars)):
            yield match


root = Path(__file__).resolve().parents[1]
paths = [Path(value) for value in sys.argv[1:]] or sorted((root / 'Sources/Pisa').glob('*.swift'))
failures = []
for path in paths:
    parts = Path(os.path.abspath(path)).parts
    if any(parts[i:i + 2] == ('Tests', 'PisaTests') for i in range(len(parts) - 1)):
        continue
    in_pisa_sources = any(parts[i:i + 2] == ('Sources', 'Pisa') for i in range(len(parts) - 1))
    if (
        in_pisa_sources
        and path.name.endswith(('Tests.swift', 'Diagnostics.swift', 'Benchmark.swift', 'Preview.swift'))
        and path.name != 'AudioPreview.swift'
    ):
        failures.append(
            f'{path}:1: error: Self-tests, previews, diagnostics and benchmarks belong in Tests/PisaTests, not in the release Pisa target'
        )
        continue
    # Definitions live here.
    if path.name == 'AppTypography.swift':
        continue
    raw_source = path.read_text()
    if in_pisa_sources and path.name == 'Launcher.swift':
        for match in re.finditer(
            r'(?P<comment>//[^\n]*|/\*[\s\S]*?\*/)|(?P<string>"""[\s\S]*?"""|"(?:\\.|[^"\\])*")',
            raw_source,
        ):
            literal = match.group('string')
            if literal and re.search(r'--[^\s"\']*(?:test|preview|diagnostics|benchmark)', literal, re.IGNORECASE):
                line = raw_source.count('\n', 0, match.start()) + 1
                failures.append(
                    f'{path}:{line}: error: Test and preview CLI flags belong in Tests/PisaTests/TestLauncher.swift, not in Sources/Pisa/Launcher.swift'
                )
    # Preserve newlines for diagnostics while ignoring strings and comments.
    source = re.sub(r'"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/',
                    lambda match: '\n' * match[0].count('\n'), raw_source)
    rules = [
        (r'\b(?:NSFont|Font)\s*(?:\(|\.\w+\s*\()|\.appFont\s*\(', 'Use PisaDesign.Typography'),
        (r'\.font\(\s*\.', 'Use a named typography role'),
        (r'\.padding\((?![^)]*PisaDesign\.Spacing)[^)]*\)', 'Use PisaDesign.Spacing'),
        (r'\bfont\((?!\s*PisaDesign\.Typography\.Icon\.)[^)]*\)', 'Use textStyle so font and leading cannot diverge'),
        (r'\.(?:lineSpacing|tracking)\(', 'Leading and tracking belong to the shared text style'),
        (r'\bspacing:\s*(?!PisaDesign\b|subtitle\b)[0-9.-]+', 'Use PisaDesign.Spacing'),
        (r'SectionHeading\([^\n]*\bsize:', 'Choose a SectionHeading.Style'),
    ]
    if in_pisa_sources:
        rules.extend([
            (r'\.preferredColorScheme\(\s*(?:ColorScheme)?\.(?:light|dark)\s*\)',
             'Use the shared Pisa appearance preference'),
            (r'\.appearance\s*=\s*NSAppearance\(\s*named:\s*\.(?:aqua|darkAqua)\s*\)',
             'Use the shared Pisa appearance preference for AppKit windows'),
        ])
    if path.name != 'Appearance.swift':
        rules.append((r'\bPisaDesign\.Typography\.smallButton\b', 'Let the action button choose its label size'))
        rules.append((r'\bColor\s*\(\s*white:', 'Use PisaDesign.Colors instead of raw achromatic gray'))
        rules.append((r'\bColor\.black\.opacity\(', 'Use PisaDesign.Colors neutral tokens instead of raw black alpha'))
    for match in compact_actions_in_form_rows(source):
        line = source.count('\n', 0, match.start()) + 1
        failures.append(f'{path}:{line}: error: Use a regular action button next to a form field')
    if in_pisa_sources:
        if path.name not in ('Appearance.swift', 'ScreenTypography.swift'):
            for match in bare_plain_buttons(source):
                line = source.count('\n', 0, match.start()) + 1
                failures.append(
                    f'{path}:{line}: error: Use .shapeAwarePlainButton(...) or .actionButton(...) instead of bare .buttonStyle(.plain) so keyboard focus stays visible (or mark non-focusable buttons with .focusable(false))'
                )
        for match in form_suggestion_overlays_missing_tab_order(source):
            line = source.count('\n', 0, match.start()) + 1
            failures.append(
                f'{path}:{line}: error: Pass tabOrder: to FormSuggestionOverlay so Tab leaves suggestions in logical form order'
            )
    for pattern, message in rules:
        for match in re.finditer(pattern, source):
            line = source.count('\n', 0, match.start()) + 1
            failures.append(f'{path}:{line}: error: {message}')
if failures:
    print('\n'.join(failures), file=sys.stderr)
    sys.exit(1)
print('Design system check passed: shared typography, spacing and appearance')
