#!/usr/bin/env python3
"""Verify RU/EN .strings localization files have valid syntax, exact key parity,
matching printf format specifiers, and cover every literal L(...)/Lfmt(...)/PisaL10n.tr(...)/PisaL10n.fmt(...)
call across Sources/."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOCALIZABLE_RU = ROOT / "Sources/PisaCore/Resources/ru.lproj/Localizable.strings"
LOCALIZABLE_EN = ROOT / "Sources/PisaCore/Resources/en.lproj/Localizable.strings"
PAIRS = [
    (LOCALIZABLE_RU, LOCALIZABLE_EN),
    (
        ROOT / "Resources/ru.lproj/InfoPlist.strings",
        ROOT / "Resources/en.lproj/InfoPlist.strings",
    ),
]

ENTRY_RE = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')
COMMENT_BLOCK_RE = re.compile(r"/\*.*?\*/", re.DOTALL)
FORMAT_RE = re.compile(r"%(?:\d+\$)?(?:ll|l|h)?[@diuoxXfFeEgGcCsSp]")
SWIFT_CALL_RE = re.compile(
    r'(?:(?<![A-Za-z0-9_])(?:L|Lfmt)|PisaL10n\.(?:tr|fmt))\s*\(\s*"((?:[^"\\]|\\.)*)"'
)


def decode_strings_escapes(raw: str) -> str:
    return (
        raw.replace(r"\n", "\n")
        .replace(r"\t", "\t")
        .replace(r"\"", '"')
        .replace(r"\\", "\\")
    )


def decode_swift_escapes(raw: str) -> str:
    # Handle Swift \u{XXXX} escapes as well as standard \n, \t, \", \\
    out = re.sub(
        r"\\u\{([0-9A-Fa-f]+)\}",
        lambda m: chr(int(m.group(1), 16)),
        raw,
    )
    return decode_strings_escapes(out)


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
        key = decode_strings_escapes(m.group(1))
        value = decode_strings_escapes(m.group(2))
        if key in entries:
            raise ValueError(f"{path.relative_to(ROOT)}:{lineno}: duplicate key {key!r}")
        entries[key] = value
    return entries


def format_tokens(value: str) -> list[str]:
    cleaned = value.replace("%%", "")
    return sorted(FORMAT_RE.findall(cleaned))


def scan_swift_keys() -> dict[str, list[str]]:
    found: dict[str, list[str]] = {}
    sources_root = ROOT / "Sources"
    for swift_file in sorted(sources_root.rglob("*.swift")):
        rel = str(swift_file.relative_to(ROOT))
        text = swift_file.read_text(encoding="utf-8")
        for m in SWIFT_CALL_RE.finditer(text):
            raw = m.group(1)
            if r"\(" in raw:
                continue  # dynamic interpolation, not a static key
            key = decode_swift_escapes(raw)
            found.setdefault(key, []).append(rel)
    return found


def main() -> int:
    errors: list[str] = []
    total_keys = 0
    ru_localizable: dict[str, str] = {}
    en_localizable: dict[str, str] = {}

    for ru_path, en_path in PAIRS:
        try:
            ru = parse_strings(ru_path)
            en = parse_strings(en_path)
        except Exception as exc:
            errors.append(str(exc))
            continue

        if ru_path == LOCALIZABLE_RU:
            ru_localizable = ru
            en_localizable = en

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

    referenced = scan_swift_keys()
    for key, files in sorted(referenced.items()):
        if key not in ru_localizable:
            errors.append(f"Sources ({files[0]}): key missing from ru.lproj/Localizable.strings: {key!r}")
        if key not in en_localizable:
            errors.append(f"Sources ({files[0]}): key missing from en.lproj/Localizable.strings: {key!r}")

    if errors:
        for err in errors:
            print("ERROR:", err, file=sys.stderr)
        return 1

    print(
        f"Localization check passed ({len(PAIRS)} tables, {total_keys} keys, {len(referenced)} referenced keys in Sources/)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
