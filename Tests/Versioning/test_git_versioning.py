import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
HELPER_PLISTS = ('Resources/PisaMCP-Info.plist', 'Resources/PisaMCPAgent-Info.plist')


def _executable_temp_dir():
    with tempfile.TemporaryDirectory() as probe_dir:
        probe = pathlib.Path(probe_dir) / 'hook-probe.sh'
        probe.write_text('#!/bin/sh\nexit 0\n')
        os.chmod(probe, 0o755)
        if os.access(probe, os.X_OK):
            return None
    fallback = ROOT / 'build/tmp'
    fallback.mkdir(parents=True, exist_ok=True)
    return str(fallback)


class GitVersioningTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=_executable_temp_dir())
        self.addCleanup(self.temp.cleanup)
        self.repo = pathlib.Path(self.temp.name).resolve()
        self.git('init', '-q', '-b', 'master')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.invalid')
        (self.repo / 'Resources').mkdir()
        (self.repo / 'Resources/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString': '0.4.5', 'CFBundleVersion': '45'}))
        for rel in HELPER_PLISTS:
            (self.repo / rel).write_bytes(plistlib.dumps({
                'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)',
                'CFBundleName': pathlib.Path(rel).stem,
                'CFBundleShortVersionString': '0.4.5',
                'CFBundleVersion': '45',
            }))
        (self.repo / 'file').write_text('first')
        shutil.copy(ROOT / '.gitattributes', self.repo / '.gitattributes')
        self.git('add', '.')
        self.git('commit', '-qm', 'initial')
        shutil.copytree(ROOT / 'scripts/versioning', self.repo / 'scripts/versioning')
        subprocess.run([sys.executable, str(self.repo / 'scripts/versioning/install.py')], cwd=self.repo, check=True, capture_output=True)

    def git(self, *args):
        return subprocess.run(['git', *args], cwd=self.repo, check=True, capture_output=True, text=True).stdout.strip()

    def version(self, rev='HEAD', rel='Resources/Info.plist'):
        data = subprocess.run(['git', 'show', f'{rev}:{rel}'], cwd=self.repo, check=True, capture_output=True).stdout
        p = plistlib.loads(data)
        return p['CFBundleShortVersionString'], p['CFBundleVersion']

    def write_plist(self, version, build, rel='Resources/Info.plist'):
        path = self.repo / rel
        data = plistlib.loads(path.read_bytes())
        data['CFBundleShortVersionString'] = version
        data['CFBundleVersion'] = str(build)
        path.write_bytes(plistlib.dumps(data))

    def run_check(self, *args, cwd=None):
        return subprocess.run(
            [sys.executable, '-B', str(ROOT / 'scripts/versioning/check.py'), *args],
            cwd=cwd or self.repo,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_every_commit_advances_both(self):
        for patch in (6, 7):
            (self.repo / 'file').write_text(str(patch))
            self.git('add', 'file')
            self.git('commit', '-qm', 'change')
            self.assertEqual(self.version(), (f'0.4.{patch}', str(40 + patch)))
            self.assertEqual(plistlib.loads((self.repo / 'Resources/Info.plist').read_bytes())['CFBundleVersion'], str(40 + patch))

    def test_parallel_branch_uses_next_known_number(self):
        self.git('branch', 'other')
        (self.repo / 'file').write_text('branch one')
        self.git('add', 'file')
        self.git('commit', '-qm', 'branch one')
        self.git('checkout', '-q', 'other')
        (self.repo / 'file').write_text('branch two')
        self.git('add', 'file')
        self.git('commit', '-qm', 'branch two')
        self.assertEqual(self.version(), ('0.4.7', '47'))

    def test_automatic_merge_advances_version(self):
        self.git('checkout', '-qb', 'feature')
        (self.repo / 'feature').write_text('one')
        self.git('add', 'feature')
        self.git('commit', '-qm', 'feature')
        self.git('checkout', '-q', 'master')
        (self.repo / 'main').write_text('two')
        self.git('add', 'main')
        self.git('commit', '-qm', 'main')
        result = subprocess.run(['git', 'merge', '--no-edit', 'feature'], cwd=self.repo, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('git merge --no-commit', result.stderr)
        self.git('commit', '-qm', 'merge')
        self.assertEqual(self.version(), ('0.4.8', '48'))

    def test_recognition_hook_checks_staged_contents_and_runs_scaling(self):
        for name in ("pretest.py", "check-recognition-perf.py"):
            shutil.copy(ROOT / "scripts" / name, self.repo / "scripts" / name)
        source = self.repo / "Sources/PisaCore/RecognitionContext.swift"
        source.parent.mkdir(parents=True)
        source.write_text("let approved = true\n")
        transcriber = self.repo / "Sources/Pisa/Transcriber.swift"
        transcriber.parent.mkdir()
        transcriber.write_text("let approved = true\n")
        self.git("add", "scripts/pretest.py", "scripts/check-recognition-perf.py", "Sources")
        swift = self.repo / "swift"
        swift.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$SWIFT_LOG"\n')
        swift.chmod(0o755)
        log = self.repo / "swift.log"
        env = dict(os.environ, PATH=f"{self.repo}:{os.environ['PATH']}", SWIFT_LOG=str(log))
        log_arguments = ["test", "--filter", "RecognitionScalingPerformanceTests"]
        first = self.commit_recognition(env, "add checks")
        self.assertEqual(log.read_text().splitlines(), log_arguments, first.stderr)

        # A clean working file must not hide a violation staged in the index.
        log.unlink()
        source.write_text("for term in terms { terms.filter(matches) }\n")
        self.git("add", "Sources")
        source.write_text("let approved = true\n")
        bad = self.commit_recognition(env, "reject staged regression", check=False)
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("no-nested-term-scan", bad.stdout + bad.stderr)
        self.assertEqual(source.read_text(), "let approved = true\n")
        self.assertFalse(log.exists())

        # Force the Swift side to fail with a good staged source, then verify the
        # hook propagates the failure before the automatic version bump.
        source.write_text("let approved = false\n")
        self.git("add", "Sources")
        source.write_text("for term in terms { terms.filter(matches) }\n")
        swift.write_text('#!/bin/sh\ncat Sources/PisaCore/RecognitionContext.swift > "$SWIFT_LOG"\nexit 19\n')
        before = self.version()
        failed = self.commit_recognition(env, "reject scaling regression", check=False)
        self.assertNotEqual(failed.returncode, 0)
        self.assertEqual(log.read_text(), "let approved = false\n")
        self.assertEqual(self.version(), before)

    def commit_recognition(self, env, message, check=True):
        return subprocess.run(["git", "commit", "-qm", message], cwd=self.repo, env=env,
                              check=check, capture_output=True, text=True)

    def test_unstaged_plist_edits_survive(self):
        p = self.repo / 'Resources/Info.plist'
        data = plistlib.loads(p.read_bytes())
        data['CustomUnstaged'] = 'keep me'
        p.write_bytes(plistlib.dumps(data))
        (self.repo / 'file').write_text('change')
        self.git('add', 'file')
        self.git('commit', '-qm', 'change')
        self.assertEqual(self.version(), ('0.4.6', '46'))
        self.assertEqual(plistlib.loads(p.read_bytes())['CustomUnstaged'], 'keep me')
        self.assertNotIn('CustomUnstaged', plistlib.loads(subprocess.run(['git', 'show', 'HEAD:Resources/Info.plist'], cwd=self.repo, check=True, capture_output=True).stdout))

    def test_major_and_minor_jumps_preserve_staged_version_and_advance_build(self):
        self.write_plist('0.9.152', 666)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '--no-verify', '-qm', 'baseline 0.9.152')

        # Major jump: 0.9.152 (666) -> stage 1.0.0 -> lands at 1.0.0 (667)
        self.write_plist('1.0.0', 666)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '-qm', 'release 1.0.0')
        self.assertEqual(self.version(), ('1.0.0', '667'))

        # Subsequent commit after 1.0.0 auto-bumps to 1.0.1 (668)
        (self.repo / 'file').write_text('after 1.0.0')
        self.git('add', 'file')
        self.git('commit', '-qm', 'post 1.0.0')
        self.assertEqual(self.version(), ('1.0.1', '668'))

        # Minor jump: 1.0.1 (668) -> stage 1.1.0 -> lands at 1.1.0 (669)
        self.write_plist('1.1.0', 668)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '-qm', 'release 1.1.0')
        self.assertEqual(self.version(), ('1.1.0', '669'))

        # Subsequent commit after 1.1.0 auto-bumps to 1.1.1 (670)
        (self.repo / 'file').write_text('after 1.1.0')
        self.git('add', 'file')
        self.git('commit', '-qm', 'post 1.1.0')
        self.assertEqual(self.version(), ('1.1.1', '670'))

    def test_parallel_branch_guard_prevents_regression_below_higher_branch(self):
        self.write_plist('0.9.152', 666)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '--no-verify', '-qm', 'baseline 0.9.152')
        self.git('branch', 'branch_b')
        self.git('branch', 'branch_c')

        # Branch A advances to 1.0.0 (667)
        self.write_plist('1.0.0', 666)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '-qm', 'branch A 1.0.0')
        self.assertEqual(self.version(), ('1.0.0', '667'))

        # Branch B at 0.9.152 stages a normal change -> bumps to 1.0.1 (668)
        self.git('checkout', '-q', 'branch_b')
        (self.repo / 'file').write_text('branch b normal change')
        self.git('add', 'file')
        self.git('commit', '-qm', 'branch B change')
        self.assertEqual(self.version(), ('1.0.1', '668'))

        # Branch C at 0.9.152 stages 0.10.0 (< 1.0) -> bumps to 1.0.2 (669)
        self.git('checkout', '-q', 'branch_c')
        self.write_plist('0.10.0', 666)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '-qm', 'branch C 0.10.0')
        self.assertEqual(self.version(), ('1.0.2', '669'))

    def test_helper_plists_stay_synchronized_across_bumps(self):
        (self.repo / 'file').write_text('helper sync')
        self.git('add', 'file')
        self.git('commit', '-qm', 'bump with helper plists')
        self.assertEqual(self.version(), ('0.4.6', '46'))
        for rel in HELPER_PLISTS:
            self.assertEqual(self.version(rel=rel), ('0.4.6', '46'))
            worktree = plistlib.loads((self.repo / rel).read_bytes())
            self.assertEqual((worktree['CFBundleShortVersionString'], worktree['CFBundleVersion']), ('0.4.6', '46'))

        self.write_plist('1.2.0', 46)
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '-qm', 'minor bump')
        self.assertEqual(self.version(), ('1.2.0', '47'))
        for rel in HELPER_PLISTS:
            self.assertEqual(self.version(rel=rel), ('1.2.0', '47'))

    def test_real_repository_plists_are_synchronized(self):
        result = self.run_check('--root', str(ROOT), cwd=ROOT)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_check_rejects_4b93f55_mismatch_in_worktree_and_index(self):
        self.write_plist('1.0.40', 709, rel='Resources/Info.plist')
        for rel in HELPER_PLISTS:
            self.write_plist('1.0.39', 708, rel=rel)

        worktree_res = self.run_check('--root', str(self.repo))
        self.assertNotEqual(worktree_res.returncode, 0)
        for rel in ('Resources/Info.plist', *HELPER_PLISTS):
            self.assertIn(rel, worktree_res.stderr)
        self.assertIn('1.0.40 (709)', worktree_res.stderr)
        self.assertIn('1.0.39 (708)', worktree_res.stderr)

        self.git('add', 'Resources')
        staged_res = self.run_check('--staged', '--root', str(self.repo))
        self.assertNotEqual(staged_res.returncode, 0)
        for rel in ('Resources/Info.plist', *HELPER_PLISTS):
            self.assertIn(rel, staged_res.stderr)

    def test_check_sync_aligns_helpers_to_info_plist(self):
        self.write_plist('1.0.40', 709, rel='Resources/Info.plist')
        for rel in HELPER_PLISTS:
            self.write_plist('1.0.39', 708, rel=rel)

        sync_res = self.run_check('--sync', '--root', str(self.repo))
        self.assertEqual(sync_res.returncode, 0, sync_res.stderr)
        self.assertEqual(self.run_check('--root', str(self.repo)).returncode, 0)
        for rel in HELPER_PLISTS:
            data = plistlib.loads((self.repo / rel).read_bytes())
            self.assertEqual((data['CFBundleShortVersionString'], data['CFBundleVersion']), ('1.0.40', '709'))

    def test_bump_aligns_previously_desynchronized_helpers(self):
        self.write_plist('1.0.40', 709, rel='Resources/Info.plist')
        for rel in HELPER_PLISTS:
            self.write_plist('1.0.39', 708, rel=rel)
        self.git('add', 'Resources')
        self.git('commit', '--no-verify', '-qm', 'simulate 4b93f55 desync')

        (self.repo / 'file').write_text('after desync')
        self.git('add', 'file')
        self.git('commit', '-qm', 'next commit heals helpers')

        for rel in ('Resources/Info.plist', *HELPER_PLISTS):
            self.assertEqual(self.version(rel=rel), ('1.0.41', '710'))
            worktree = plistlib.loads((self.repo / rel).read_bytes())
            self.assertEqual((worktree['CFBundleShortVersionString'], worktree['CFBundleVersion']), ('1.0.41', '710'))

    def test_bump_fails_when_helper_plist_is_missing(self):
        self.git('rm', '-q', 'Resources/PisaMCP-Info.plist')
        (self.repo / 'file').write_text('missing helper')
        self.git('add', 'file')
        before = self.version()
        failed = subprocess.run(['git', 'commit', '-qm', 'should fail'], cwd=self.repo, capture_output=True, text=True)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn('Missing helper plist', failed.stderr)
        self.assertEqual(self.version(), before)

    def test_installed_hook_prefers_worktree_scripts_over_stale_git_copy(self):
        stale_bump = self.repo / '.git/pisa-versioning/bump.py'
        stale_bump.write_text('import sys\nsys.exit("stale copy must not execute")\n')
        stale_check = self.repo / '.git/pisa-versioning/check.py'
        stale_check.write_text('import sys\nsys.exit("stale check must not execute")\n')

        # Upgrading an existing legacy merge driver config must also succeed cleanly.
        legacy_driver = f"python3 {self.repo / '.git/pisa-versioning/merge_plist.py'} %O %A %B"
        self.git('config', 'merge.pisa-plist.driver', legacy_driver)
        subprocess.run([sys.executable, str(self.repo / 'scripts/versioning/install.py')], cwd=self.repo, check=True, capture_output=True)
        stale_bump.write_text('import sys\nsys.exit("stale copy must not execute")\n')
        stale_check.write_text('import sys\nsys.exit("stale check must not execute")\n')

        (self.repo / 'file').write_text('worktree hook test')
        self.git('add', 'file')
        self.git('commit', '-qm', 'use worktree scripts')
        for rel in ('Resources/Info.plist', *HELPER_PLISTS):
            self.assertEqual(self.version(rel=rel), ('0.4.6', '46'))

if __name__ == '__main__':
    unittest.main()
