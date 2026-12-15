#!/usr/bin/env python3
"""Verify or synchronize bundle versions across Info.plist and MCP helper plists."""
from __future__ import annotations

import argparse
from pathlib import Path
import plistlib
import subprocess
import sys

VERSIONING_DIR = Path(__file__).resolve().parent
if str(VERSIONING_DIR) not in sys.path:
    sys.path.insert(0, str(VERSIONING_DIR))

from bump import FILE, HELPER_PLISTS, numbers, replace  # noqa: E402

PLISTS = (FILE, *HELPER_PLISTS)


def default_root() -> Path:
    result = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        check=False,
    )
    if result.returncode == 0 and result.stdout.strip():
        return Path(result.stdout.strip()).resolve()
    return Path(__file__).resolve().parents[2]


def format_version(version_tuple: tuple[int, int, int], build: int) -> str:
    return f"{version_tuple[0]}.{version_tuple[1]}.{version_tuple[2]} ({build})"


def read_worktree_versions(root: Path) -> tuple[dict[str, tuple[tuple[int, int, int], int]], list[str]]:
    versions: dict[str, tuple[tuple[int, int, int], int]] = {}
    errors: list[str] = []
    for rel in PLISTS:
        path = root / rel
        if not path.is_file():
            errors.append(f"{rel}: missing in worktree")
            continue
        try:
            versions[rel] = numbers(path.read_bytes())
        except (OSError, KeyError, ValueError, plistlib.InvalidFileException) as exc:
            errors.append(f"{rel}: invalid plist version ({exc})")
    return versions, errors


def read_staged_versions(root: Path) -> tuple[dict[str, tuple[tuple[int, int, int], int]], list[str]]:
    versions: dict[str, tuple[tuple[int, int, int], int]] = {}
    errors: list[str] = []
    for rel in PLISTS:
        result = subprocess.run(
            ["git", "-C", str(root), "show", f":{rel}"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        if result.returncode != 0:
            errors.append(f"{rel}: missing in git index")
            continue
        try:
            versions[rel] = numbers(result.stdout)
        except (KeyError, ValueError, plistlib.InvalidFileException) as exc:
            errors.append(f"{rel}: invalid plist version in index ({exc})")
    return versions, errors


def sync_worktree(root: Path) -> None:
    main_path = root / FILE
    if not main_path.is_file():
        raise ValueError(f"{FILE}: missing in worktree")
    version_tuple, build = numbers(main_path.read_bytes())
    version_str = f"{version_tuple[0]}.{version_tuple[1]}.{version_tuple[2]}"
    build_str = str(build)
    for rel in HELPER_PLISTS:
        helper_path = root / rel
        if not helper_path.is_file():
            raise ValueError(f"{rel}: missing in worktree")
        updated = replace(helper_path.read_bytes(), version_str, build_str)
        helper_path.write_bytes(updated)


def verify(root: Path, *, staged: bool = False) -> int:
    versions, errors = read_staged_versions(root) if staged else read_worktree_versions(root)
    distinct = set(versions.values())
    if not errors and len(distinct) == 1:
        return 0

    location = "git index" if staged else str(root)
    print(f"Pisa plist version mismatch or invalid metadata ({location}):", file=sys.stderr)
    for rel in PLISTS:
        if rel in versions:
            print(f"  - {rel}: {format_version(*versions[rel])}", file=sys.stderr)
    for error in errors:
        print(f"  - {error}", file=sys.stderr)
    print(
        "Fix: run `python3 scripts/versioning/check.py --sync` (or stage synchronized plists) "
        "and ensure hooks are installed via `python3 scripts/versioning/install.py`.",
        file=sys.stderr,
    )
    return 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, help="Repository or worktree root (defaults to current git root).")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--staged", action="store_true", help="Read version plists from the git index.")
    mode.add_argument("--sync", action="store_true", help="Sync helper plists in the worktree to Resources/Info.plist.")
    args = parser.parse_args(argv)

    root = args.root.resolve() if args.root else default_root()
    if args.sync:
        try:
            sync_worktree(root)
        except (OSError, KeyError, ValueError, plistlib.InvalidFileException) as exc:
            print(f"Could not sync Pisa helper plists: {exc}", file=sys.stderr)
            return 1
    return verify(root, staged=args.staged)


if __name__ == "__main__":
    raise SystemExit(main())
