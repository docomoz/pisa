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
    for pattern, message in rules:
        for match in re.finditer(pattern, source):
            line = source.count('\n', 0, match.start()) + 1
            failures.append(f'{path}:{line}: error: {message}')
if failures:
    print('\n'.join(failures), file=sys.stderr)
    sys.exit(1)
print('Design system check passed: shared typography, spacing and appearance')
