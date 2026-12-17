#!/usr/bin/env python3
"""Run the project's deterministic checks without installing or opening user data."""
from __future__ import annotations

import argparse
from dataclasses import dataclass, replace
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from typing import Callable, Sequence
import uuid


ROOT = Path(__file__).resolve().parents[1]
EXIT_CODES = {"PASS": 0, "FAIL": 1, "BLOCKED": 2}
GENERATED_ROOTS = {"build", ".build", "DerivedData"}
GENERATED_NAMES = {"__pycache__", ".pytest_cache", "node_modules"}
SOURCE_DIRECTORIES = {"Sources", "Tests", "scripts", ".github", ".agents", "docs", "website"}
RECOGNITION_PERF_PREFIXES = ("Recognition", "Russian", "Transcript", "SpokenVocabulary", "TechnologyVocabulary")
RECOGNITION_PERF_FILES = {
    "AbbreviationFamilies.swift", "BackchannelLanguage.swift", "ParakeetRecognitionPolicy.swift",
    "VocabularyDictionary.swift", "SpeechChunking.swift", "SpeechCoverage.swift",
    "SpeakerClustering.swift", "SpeakerTurnPartition.swift",
}
RECOGNITION_CHECKER = "scripts/check-recognition-perf.py"
RECOGNITION_SCALING_SUITE = "RecognitionScalingPerformanceTests"
CORE_PATHS = ("Sources/PisaCore/", "Sources/PisaMCP/", "Sources/PisaMCPAgent/", "Tests/PisaCoreTests/")
BUILD_FILES = {"Package.swift", "project.yml", "Pisa.xcodeproj/project.pbxproj",
               "dependencies.resolved.json", ".gitmodules"}
CHECK_PATHS = {
    "design-system": ("Sources/Pisa/",),
    "versioning": (
        "scripts/versioning/",
        "Tests/Versioning/",
        ".gitattributes",
        "Resources/Info.plist",
        "Resources/PisaMCP-Info.plist",
        "Resources/PisaMCPAgent-Info.plist",
    ),
    "pretest-runner": ("scripts/pretest.py", ".github/workflows/pretest.yml", "Tests/Pretest/", RECOGNITION_CHECKER),
    "website": ("website/", "docs/migration.md"),
}
CORE_TEST_ALIASES = {
    "TranscriptionStatus.swift": "TranscriptionProgressTests.swift",
    "TranscriptionProgress.swift": "TranscriptionProgressTests.swift",
    "TranscriptLink.swift": "TranscriptNavigationTests.swift",
    "SegmentAudioRange.swift": "TranscriptNavigationTests.swift",
    "LibrarySearchIndex.swift": "MeetingSearchTests.swift",
    "MeetingSearch.swift": "MeetingSearchTests.swift",
    "VoiceNameDraft.swift": "InterfacePresentationRegressionTests.swift",
    "MCPClientConfiguration.swift": "MCPContextTests.swift",
    "MCP.swift": "MCPContextTests.swift",
    "MCPHTTP.swift": "MCPHTTPTests.swift",
    "AppDistribution.swift": "TranscriptLinkTests.swift",
    "MCPSnapshot.swift": "MCPSnapshotTests.swift",
    "MCPXPC.swift": "MCPTransportTests.swift",
}


@dataclass(frozen=True)
class Check:
    id: str
    command: tuple[str, ...]
    files: tuple[str, ...] = ()
    tools: tuple[str, ...] = ()
    portable: bool = True
    macos: bool = False
    gui: bool = False
    native: bool = False


@dataclass(frozen=True)
class Capabilities:
    macos: bool
    gui: bool
    tools: frozenset[str]


@dataclass(frozen=True)
class Execution:
    returncode: int | None
    seconds: float
    timed_out: bool = False
    unavailable: bool = False


def is_recognition_core_file(name: str) -> bool:
    return name.endswith(".swift") and (name in RECOGNITION_PERF_FILES or name.startswith(RECOGNITION_PERF_PREFIXES))


def is_recognition_source(path: str) -> bool:
    return path == "Sources/Pisa/Transcriber.swift" or (
        path.startswith("Sources/PisaCore/") and is_recognition_core_file(Path(path).name)
    )


def default_checks() -> tuple[Check, ...]:
    python = sys.executable
    native = (
        ("quit-shortcut", "QuitShortcutProbe", ("QuitShortcut",), ()),
        ("status-menu", "StatusBarMenuProbe",
         ("Appearance", "AppTypography", "ScreenTypography", "SlimScrollbars", "LaunchAtLogin", "StatusBarController"),
         ("Models", "MeetingTitles", "LiveTranscriptionSchedule")),
        ("interface-controls", "InterfaceControlsProbe",
         ("Appearance", "AppTypography", "ScreenTypography", "DesignComponents", "SlimScrollbars", "SettingsSectionPicker"),
         ("Models", "MeetingTitles", "LiveTranscriptionSchedule")),
    )
    return (
        Check("diff-check", ("git", "diff", "--check", "HEAD"), tools=("git",)),
        Check("version-sync", (python, "-B", "scripts/versioning/check.py"),
              files=("scripts/versioning/check.py", "scripts/versioning/bump.py",
                     "Resources/Info.plist", "Resources/PisaMCP-Info.plist", "Resources/PisaMCPAgent-Info.plist")),
        Check("design-system", (python, "scripts/check-design-system.py"),
              files=("scripts/check-design-system.py",)),
        Check("recognition-perf", (python, RECOGNITION_CHECKER), files=(RECOGNITION_CHECKER,)),
        Check("versioning", (python, "-B", "-m", "unittest", "discover", "-s", "Tests/Versioning", "-v"),
              files=("Tests/Versioning/test_git_versioning.py",), tools=("git",)),
        Check("pretest-runner", (python, "-B", "-m", "unittest", "discover", "-s", "Tests/Pretest", "-v"),
              files=("Tests/Pretest/test_pretest.py",), tools=("git",)),
        Check("website", ("npm", "--prefix", "website", "test"),
              files=("website/package.json",), tools=("npm", "node")),
        Check("swift-core", ("swift", "test"), files=("Package.swift",),
              tools=("swift",), portable=False, macos=True),
        *(Check("native-" + name, ("bash", f"Tests/Native/run-{name}-test.sh"),
                files=("Tests/Native/common.sh",
                       f"Tests/Native/run-{name}-test.sh", f"Tests/Native/{probe}.swift",
                       *(f"Sources/Pisa/{source}.swift" for source in app_sources),
                       *(f"Sources/PisaCore/{source}.swift" for source in core_sources)),
                tools=("bash", "swiftc", "xcrun"), portable=False, macos=True, gui=True, native=True)
          for name, probe, app_sources, core_sources in native),
    )


def changed_checks(repo: Path, base: str, plan: Sequence[Check]) -> tuple[str, tuple[Check, ...]]:
    diff = subprocess.check_output(
        ["git", "diff", "--no-renames", "--numstat", "-z", base, "HEAD", "--"], cwd=repo)
    changes = {}
    for record in filter(None, diff.split(b"\0")):
        added, deleted, path = record.split(b"\t", 2)
        changes[os.fsdecode(path)] = sum(int(count) for count in (added, deleted) if count != b"-")

    full = (bool(BUILD_FILES.intersection(changes))
            or any(path.startswith(("Vendor/", "patches/", "Pisa.xcodeproj/")) for path in changes))
    scope = "full" if full else "targeted"
    checks = []
    for check in plan:
        if check.id == "diff-check":
            checks.append(replace(check, command=("git", "diff", "--check", base, "HEAD", "--")))
        elif check.id == "version-sync":
            checks.append(check)
        elif full:
            checks.append(check)
        elif check.id == "swift-core":
            core_changes = [path for path in changes if path.startswith(CORE_PATHS)]
            if len(core_changes) >= 8:
                checks.append(check)
            elif core_changes:
                checks.append(focused_core_check(repo, changes, check))
        elif check.id == "design-system" and not set(check.files).intersection(changes):
            sources = sorted(path for path in changes if path.startswith("Sources/Pisa/")
                             and path.endswith(".swift") and (repo / path).is_file())
            if sources:
                checks.append(replace(check, command=check.command + tuple(sources)))
        elif check.id == "recognition-perf" and RECOGNITION_CHECKER not in changes:
            sources = sorted(path for path in changes if is_recognition_source(path) and (repo / path).is_file())
            if sources:
                checks.append(replace(check, command=check.command + tuple(sources)))
        elif set(check.files).intersection(changes) or any(
                path.startswith(CHECK_PATHS.get(check.id, ())) for path in changes):
            checks.append(check)
    return scope, tuple(checks)


def focused_core_check(repo: Path, changes: dict[str, int], check: Check) -> Check:
    test_root = repo / "Tests/PisaCoreTests"
    matching_names = set()
    for path in changes:
        if path.startswith(CORE_PATHS[:-1]):
            name = Path(path).name
            matching_names.add(CORE_TEST_ALIASES.get(name, Path(path).stem + "Tests.swift"))
            if path.startswith("Sources/PisaCore/") and is_recognition_core_file(name):
                matching_names.add(RECOGNITION_SCALING_SUITE + ".swift")
    if any(path.startswith(("Sources/PisaMCP/", "Sources/PisaMCPAgent/")) for path in changes):
        matching_names.add("MCPTransportTests.swift")
    suites = set()
    for test in test_root.glob("*.swift"):
        if test.name in matching_names or test.relative_to(repo).as_posix() in changes:
            suites.update(re.findall(r"^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b", test.read_text(), re.M))
    if suites:
        pattern = r"^(PisaCoreTests\.)?(" + "|".join(re.escape(suite) for suite in sorted(suites)) + ")/"
        return replace(check, id="swift-core-focused", command=("swift", "test", "--filter", pattern))
    return replace(check, id="swift-core-build", command=("swift", "build", "--build-tests"))


def check_staged_recognition(repo: Path) -> int:
    """Check the index used by git commit, including partial commits."""
    def git_paths(command: str, *args: str) -> set[str]:
        output = subprocess.check_output(["git", command, "-z", *args], cwd=repo)
        return {os.fsdecode(path) for path in output.split(b"\0") if path}

    staged = git_paths("diff", "--cached", "--no-renames", "--name-only")
    sources = sorted(path for path in staged if is_recognition_source(path))
    scaling_test = "Tests/PisaCoreTests/" + RECOGNITION_SCALING_SUITE + ".swift"
    run_scaling = any(path.startswith("Sources/PisaCore/") for path in sources) or scaling_test in staged
    run_checker = bool(sources) or RECOGNITION_CHECKER in staged
    if not (run_scaling or run_checker):
        return 0

    inputs = ("Package.swift", "Sources/PisaCore", "Sources/PisaMCP", "Sources/PisaMCPAgent", "Tests/PisaCoreTests",
              "Sources/Pisa/Transcriber.swift", "scripts/pretest.py", RECOGNITION_CHECKER)
    indexed = git_paths("ls-files", *inputs)

    def verify(root: Path) -> int:
        if run_checker:
            files = [] if RECOGNITION_CHECKER in staged else [path for path in sources if path in indexed]
            if files or RECOGNITION_CHECKER in staged:
                status = subprocess.call([sys.executable, RECOGNITION_CHECKER, *files], cwd=root)
                if status:
                    return status
        if run_scaling:
            return subprocess.call(["swift", "test", "--filter", RECOGNITION_SCALING_SUITE], cwd=root)
        return 0

    # Reuse the local SwiftPM build when it represents the index. Otherwise
    # export only the package and checker inputs, leaving local edits intact.
    dirty = git_paths("diff", "--no-renames", "--name-only", "--", *inputs)
    untracked = git_paths("ls-files", "--others", "--", *inputs)
    if not (dirty or untracked):
        return verify(repo)
    with tempfile.TemporaryDirectory(prefix="pisa-recognition-") as directory:
        subprocess.run(["git", "checkout-index", "-z", "--stdin", "--prefix=" + directory + "/"],
                       cwd=repo, input=b"".join(os.fsencode(path) + b"\0" for path in sorted(indexed)), check=True)
        return verify(Path(directory))


def detect_capabilities(repo: Path) -> Capabilities:
    macos = platform.system() == "Darwin"
    gui = False
    if macos:
        try:
            # A GUI bootstrap domain and the same logged-in console user are required.
            # Do not query applications, recordings, settings or accessibility permissions.
            console_user = os.stat("/dev/console").st_uid
            if console_user == os.getuid() and console_user != 0:
                gui = subprocess.run(
                    ["/bin/launchctl", "print", f"gui/{os.getuid()}"], cwd=repo,
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL, timeout=5, check=False,
                ).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            pass
    names = {name for check in default_checks() for name in check.tools}
    return Capabilities(macos, gui, frozenset(name for name in names if shutil.which(name)))


def prerequisite(check: Check, repo: Path, capabilities: Capabilities) -> tuple[str, str] | None:
    missing_files = [name for name in check.files if not (repo / name).is_file()]
    if missing_files:
        return "FAIL", "Required check files are missing: " + ", ".join(missing_files)
    missing = [name for name in check.tools if name not in capabilities.tools]
    reasons = []
    if check.macos and not capabilities.macos:
        reasons.append("macOS is required")
    if missing:
        reasons.append("missing tools: " + ", ".join(missing))
    if check.gui and not capabilities.gui:
        reasons.append("an active GUI session for the current user is required")
    return ("BLOCKED", "; ".join(reasons)) if reasons else None


def command_environment() -> dict[str, str]:
    env = dict(os.environ)
    xcode_developer = Path("/Applications/Xcode.app/Contents/Developer")
    if platform.system() == "Darwin" and "DEVELOPER_DIR" not in env and xcode_developer.is_dir():
        try:
            probe = subprocess.run(
                ["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
                check=False,
            )
            if probe.returncode != 0:
                env["DEVELOPER_DIR"] = str(xcode_developer)
        except (OSError, subprocess.TimeoutExpired):
            env["DEVELOPER_DIR"] = str(xcode_developer)
    return env


def run_command(check: Check, repo: Path, logs: Path, timeout: float) -> Execution:
    started = time.monotonic()
    with (logs / "stdout.log").open("wb") as stdout, (logs / "stderr.log").open("wb") as stderr:
        try:
            process = subprocess.Popen(check.command, cwd=repo, env=command_environment(),
                                       stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                                       start_new_session=True)
        except OSError as error:
            stderr.write(f"Cannot start check: {error}\n".encode())
            return Execution(None, time.monotonic() - started, unavailable=True)
        timed_out = False
        try:
            process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            # Terminate the entire group, including a compiler or test child process.
            for sig in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(process.pid, sig)
                except ProcessLookupError:
                    pass
                except PermissionError as error:
                    # A group signal can be denied after its leader has exited.
                    # Keep the timeout a failure and record incomplete group cleanup.
                    stderr.write(f"Cannot signal process group {process.pid} with {sig.name}: {error}\n".encode())
                    try:
                        process.send_signal(sig)
                    except ProcessLookupError:
                        pass
                if sig == signal.SIGTERM:
                    try:
                        process.wait(timeout=0.5)
                    except subprocess.TimeoutExpired:
                        pass
            process.wait()
            stderr.write(f"\nPretest timeout after {timeout:g} seconds\n".encode())
    return Execution(process.returncode, time.monotonic() - started, timed_out=timed_out)


def _included(path: str, tracked: bool, report_directory: str | None) -> bool:
    parts = Path(path).parts
    if not parts or parts[0] in GENERATED_ROOTS or any(part in GENERATED_NAMES for part in parts):
        return False
    # Most of website/dist is source-controlled input, not generated output.
    if parts[:3] in (("website", "dist", "server"), ("website", "dist", ".openai")) or parts[-1] == ".DS_Store":
        return False
    if report_directory and (path == report_directory or path.startswith(report_directory + "/")):
        return False
    return tracked or parts[0] in SOURCE_DIRECTORIES or (
        len(parts) == 1 and Path(path).suffix in {".swift", ".py", ".sh", ".md", ".json", ".yml", ".yaml", ".toml"}
    )


def snapshot_sources(repo: Path, run_directory: Path) -> dict:
    """Record hashes only. Never persist diffs, source contents or environment values."""
    def git(*args: str) -> bytes:
        return subprocess.run(["git", *args], cwd=repo, stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=30, check=True).stdout

    head = git("rev-parse", "HEAD").decode().strip()
    try:
        report_directory = run_directory.relative_to(repo).as_posix()
    except ValueError:
        report_directory = None
    index_records = git("ls-files", "--stage", "-z").split(b"\0")
    index = []
    tracked = {os.fsdecode(path) for path in git("ls-tree", "-r", "--name-only", "-z", "HEAD").split(b"\0") if path}
    for record in filter(None, index_records):
        path = os.fsdecode(record.split(b"\t", 1)[1])
        tracked.add(path)
        if _included(path, True, report_directory):
            index.append(record)
    paths = set(os.fsdecode(p) for p in git("diff", "--name-only", "-z", "HEAD").split(b"\0") if p)
    paths.update(os.fsdecode(p) for p in git("ls-files", "--modified", "--deleted", "--others",
                                            "--exclude-standard", "-z").split(b"\0") if p)
    paths = sorted(path for path in paths if _included(path, path in tracked, report_directory))
    hashes = {}
    for path in paths:
        file = repo / path
        try:
            info = file.lstat()
        except FileNotFoundError:
            hashes[path] = {"kind": "deleted"}
            continue
        if stat.S_ISLNK(info.st_mode):
            # Hash the link itself; do not follow it into user data outside the repo.
            payload = os.fsencode(os.readlink(file))
            digest = hashlib.sha256(payload).hexdigest()
            kind = "symlink"
        elif stat.S_ISREG(info.st_mode):
            digest_builder = hashlib.sha256()
            with file.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest_builder.update(chunk)
            digest = digest_builder.hexdigest()
            kind = "file"
        else:
            hashes[path] = {"kind": "non-regular", "mode": stat.S_IMODE(info.st_mode)}
            continue
        hashes[path] = {"kind": kind, "sha256": digest, "mode": stat.S_IMODE(info.st_mode)}
    # Per-file diff hashes avoid command length limits and do not materialize a patch.
    diff_hash = hashlib.sha256()
    for path in paths:
        if path in tracked:
            diff_hash.update(os.fsencode(path) + b"\0")
            diff_hash.update(git("diff", "--no-ext-diff", "--no-textconv", "--binary", "HEAD", "--", path))
    source = {"head": head, "index_sha256": hashlib.sha256(b"\0".join(index)).hexdigest(),
              "dirty_diff_sha256": diff_hash.hexdigest(), "changed_files": hashes}
    source["fingerprint"] = hashlib.sha256(json.dumps(source, sort_keys=True).encode()).hexdigest()
    return source


def overall_status(statuses: Sequence[str]) -> str:
    if not statuses or "FAIL" in statuses:
        return "FAIL"
    return "BLOCKED" if "BLOCKED" in statuses else "PASS"


def write_report(report: dict, directory: Path) -> None:
    (directory / "summary.json").write_text(json.dumps(report, ensure_ascii=True, indent=2) + "\n")
    scope_descriptions = {
        "full": "All required checks are included; unavailable checks block the gate.",
        "portable": "Portable scope excludes Swift and native macOS UI checks. It is not a full Pretest pass.",
        "targeted": "Only checks selected for the changed files are included.",
    }
    lines = [f"# Pretest: {report['status']}", "", f"Scope: **{report['scope']}**", "",
             scope_descriptions[report["scope"]],
             "", f"Source HEAD: `{(report['source_integrity']['before'] or {}).get('head', 'unavailable')}`", "",
             "| Check | Status | Seconds | Evidence |", "|---|---|---:|---|"]
    for result in report["checks"]:
        log = result["stdout_log"]
        error = result["stderr_log"]
        lines.append(f"| {result['id']} | {result['status']} | {result['seconds']:.2f} | "
                     f"[stdout]({log}) · [stderr]({error}) |")
    lines += ["", f"Source integrity: **{report['source_integrity']['status']}**", "",
              report["source_integrity"]["reason"], ""]
    if report["outside_scope"]:
        lines += ["Outside the requested scope: " + ", ".join(report["outside_scope"]), ""]
    for result in report["checks"]:
        lines += [f"## {result['id']}", "", f"`{shlex.join(result['command'])}`", "", result["reason"], ""]
    lines += ["Source snapshots contain hashes only. Generated build output is excluded.", ""]
    (directory / "report.md").write_text("\n".join(lines))


def run_suite(repo: Path, output_root: Path, *, portable: bool = False, timeout: float = 600,
              changed_from: str | None = None, only: Sequence[str] | None = None,
              checks: Sequence[Check] | None = None, capabilities: Capabilities | None = None,
              command_runner: Callable = run_command, snapshotter: Callable = snapshot_sources,
              progress: Callable | None = None) -> dict:
    repo = repo.resolve()
    plan = tuple(default_checks() if checks is None else checks)
    scope, selected = select_checks(repo, plan, portable, changed_from, only=only)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:8]
    directory = output_root.resolve() / stamp
    directory.mkdir(parents=True)
    caps = capabilities if capabilities is not None else detect_capabilities(repo)
    integrity = {"status": "BLOCKED", "reason": "Source identity could not be recorded.", "before": None, "after": None}
    try:
        integrity["before"] = snapshotter(repo, directory)
    except (OSError, subprocess.SubprocessError):
        pass
    results = []
    for check in selected:  # Native probes must never contend for the GUI.
        if check.id in {"native-interface-controls", "native-status-menu"}:
            check = replace(check, command=check.command + ("--render", str(directory / "renders" / check.id)))
        if progress:
            progress(f"RUN     {check.id}")
        logs = directory / "checks" / check.id
        logs.mkdir(parents=True)
        for name in ("stdout.log", "stderr.log"):
            (logs / name).touch()
        row = {"id": check.id, "command": list(check.command), "cwd": str(repo), "seconds": 0.0,
               "returncode": None, "timed_out": False, "stdout_log": f"checks/{check.id}/stdout.log",
               "stderr_log": f"checks/{check.id}/stderr.log"}
        issue = prerequisite(check, repo, caps)
        if issue:
            row["status"], row["reason"] = issue
            (logs / "stderr.log").write_text(row["reason"] + "\n")
        else:
            result = command_runner(check, repo, logs, timeout)
            row.update(seconds=round(result.seconds, 3), returncode=result.returncode, timed_out=result.timed_out)
            if result.timed_out:
                row.update(status="FAIL", reason=f"Exceeded {timeout:g} seconds; the process group was terminated.")
            elif result.unavailable:
                row.update(status="BLOCKED", reason="The check executable could not be started; see stderr.")
            elif result.returncode == 0:
                row.update(status="PASS", reason="Command completed successfully.")
            elif check.native and result.returncode == 77:
                row.update(status="BLOCKED", reason="The native probe reported unavailable prerequisites (exit 77); see stderr.")
            else:
                row.update(status="FAIL", reason=f"Command exited with status {result.returncode}; see logs.")
        results.append(row)
        if progress:
            progress(f"{row['status']:7} {row['id']}: {row['reason']}")
    try:
        integrity["after"] = snapshotter(repo, directory)
    except (OSError, subprocess.SubprocessError):
        pass
    if integrity["before"] is not None and integrity["after"] is not None:
        stable = integrity["before"] == integrity["after"]
        integrity.update(status="PASS" if stable else "FAIL", reason=(
            "HEAD, index, dirty diff and changed source hashes are unchanged."
            if stable else "Sources changed during the run. Results do not certify the final sources; rerun Pretest."))
    status = overall_status([row["status"] for row in results] + [integrity["status"]]) if results else "FAIL"
    report = {"schema_version": 1, "status": status, "exit_code": EXIT_CODES[status],
              "scope": scope, "created_at": stamp,
              "directory": str(directory), "timeout_seconds": timeout, "checks": results,
              "outside_scope": [check.id for check in plan if check.id not in {item.id for item in selected}],
              "source_integrity": integrity}
    write_report(report, directory)
    return report


def select_checks(repo: Path, plan: Sequence[Check], portable: bool,
                  changed_from: str | None, only: Sequence[str] | None = None) -> tuple[str, tuple[Check, ...]]:
    if changed_from is not None:
        scope, selected = changed_checks(repo, changed_from, plan)
    elif portable:
        scope, selected = "portable", tuple(check for check in plan if check.portable)
    else:
        scope, selected = "full", tuple(plan)
    if only:
        only_set = set(only)
        unknown = sorted(only_set - {check.id for check in plan})
        if unknown:
            raise ValueError("Unknown check id(s): " + ", ".join(unknown))
        selected = tuple(check for check in selected if check.id in only_set)
        scope = "targeted"
    return scope, selected


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--portable", action="store_true", help="Run only portable checks; does not certify native UI or Swift.")
    mode.add_argument("--changed-from", metavar="COMMIT", help="Select checks for changes from this commit to HEAD.")
    mode.add_argument("--staged-recognition", action="store_true", help="Check staged recognition changes before Git commits.")
    parser.add_argument("--only", action="append", metavar="CHECK_ID", help="Run only the specified check IDs (repeatable).")
    parser.add_argument("--list", action="store_true", help="List the selected checks without running them or writing reports.")
    parser.add_argument("--output-dir", type=Path, default=ROOT / "build/pretest", help="Parent directory for unique run reports.")
    parser.add_argument("--timeout", type=float, default=600, help="Maximum seconds per check (default: 600).")
    args = parser.parse_args(argv)
    if not 0 < args.timeout < float("inf"):
        parser.error("--timeout must be a finite positive number")
    if args.changed_from is not None and not (
            len(args.changed_from) == 40 and all(char in "0123456789abcdef" for char in args.changed_from)):
        parser.error("--changed-from requires a full Git commit SHA")
    if args.only and args.staged_recognition:
        parser.error("--only cannot be combined with --staged-recognition")
    if args.only:
        known_ids = {check.id for check in default_checks()}
        unknown = sorted(set(args.only) - known_ids)
        if unknown:
            parser.error("unknown --only check id(s): " + ", ".join(unknown))
    if args.staged_recognition:
        return check_staged_recognition(ROOT)
    if args.list:
        scope, selected = select_checks(ROOT, default_checks(), args.portable, args.changed_from, only=args.only)
        print("Scope: " + ("portable (Swift and native UI excluded)" if args.portable and not args.only else scope))
        for check in selected:
            print(f"{check.id}: {shlex.join(check.command)}")
        return 0
    report = run_suite(ROOT, args.output_dir, portable=args.portable, changed_from=args.changed_from, only=args.only,
                       timeout=args.timeout, progress=lambda message: print(message, flush=True))
    print(f"{report['source_integrity']['status']:7} source-integrity: {report['source_integrity']['reason']}")
    print(f"Pretest {report['scope']}: {report['status']}; report: {report['directory']}/report.md")
    return report["exit_code"]


if __name__ == "__main__":
    raise SystemExit(main())
