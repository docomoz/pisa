#!/usr/bin/env python3
"""Verify RU/EN .strings localization files have valid syntax, exact key parity,
and matching printf format specifiers."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAIRS = [
    (
        ROOT / "Sources/PisaCore/Resources/ru.lproj/Localizable.strings",
        ROOT / "Sources/PisaCore/Resources/en.lproj/Localizable.strings",
    ),
    (
        ROOT / "Resources/ru.lproj/InfoPlist.strings",
        ROOT / "Resources/en.lproj/InfoPlist.strings",
    ),
]

ENTRY_RE = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')
COMMENT_BLOCK_RE = re.compile(r"/\*.*?\*/", re.DOTALL)
FORMAT_RE = re.compile(r"%(?:\d+\$)?(?:ll|l|h)?[@diuoxXfFeEgGcCsSp]")


def parse_strings(path: pathlib.Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    stripped = COMMENT_BLOCK_RE.sub("", text)
    entries: dict[str, str] = {}
    for lineno, line in enumerate(stripped.splitlines(), start=1):
        s = line.strip()
        if not s or s.startswith("//"):
            continue
        m = ENTRY_RE.match(line)
        if not m:
            raise ValueError(f"{path.relative_to(ROOT)}:{lineno}: invalid .strings line: {line!r}")
        key, value = m.group(1), m.group(2)
        if key in entries:
            raise ValueError(f"{path.relative_to(ROOT)}:{lineno}: duplicate key {key!r}")
        entries[key] = value
    return entries


def format_tokens(value: str) -> list[str]:
    cleaned = value.replace("%%", "")
    return sorted(FORMAT_RE.findall(cleaned))


def main() -> int:
    errors: list[str] = []
    total_keys = 0
    for ru_path, en_path in PAIRS:
        try:
            ru = parse_strings(ru_path)
            en = parse_strings(en_path)
        except Exception as exc:
            errors.append(str(exc))
            continue

        total_keys += len(ru)
        missing_in_en = sorted(set(ru) - set(en))
        extra_in_en = sorted(set(en) - set(ru))
        for k in missing_in_en:
            errors.append(f"{en_path.relative_to(ROOT)}: missing key {k!r}")
        for k in extra_in_en:
            errors.append(f"{en_path.relative_to(ROOT)}: extra key not in ru {k!r}")

        for k in sorted(set(ru) & set(en)):
            if not en[k].strip():
                errors.append(f"{en_path.relative_to(ROOT)}: empty translation for {k!r}")
            ru_fmt = format_tokens(ru[k])
            en_fmt = format_tokens(en[k])
            if ru_fmt != en_fmt:
                errors.append(
                    f"{en_path.relative_to(ROOT)}: format specifier mismatch for {k!r}: ru={ru_fmt} vs en={en_fmt}"
                )

    if errors:
        for err in errors:
            print("ERROR:", err, file=sys.stderr)
        return 1

    print(f"Localization check passed ({len(PAIRS)} tables, {total_keys} keys).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
