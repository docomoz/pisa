#!/usr/bin/env python3
"""Install shared Git hooks for all worktrees in this clone."""
import os
import shutil
import shlex
import subprocess
import sys
from pathlib import Path

root = Path(subprocess.check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip())
common = Path(subprocess.check_output(['git', 'rev-parse', '--git-common-dir'], text=True).strip())
if not common.is_absolute():
    common = (Path.cwd() / common).resolve()
custom = subprocess.run(['git', 'config', '--get', 'core.hooksPath'], capture_output=True, text=True)
if custom.returncode == 0:
    sys.exit('A custom core.hooksPath is already configured; integrate the version hook there manually.')
hooks = common / 'hooks'
hooks.mkdir(exist_ok=True)
marker = '# Pisa automatic version hook'
for name in ('pre-commit', 'pre-merge-commit'):
    target = hooks / name
    if target.exists() and not any(known in target.read_text() for known in (marker, '# Pisya automatic version hook')):
        sys.exit(f'Refusing to overwrite existing hook: {target}')
install_dir = common / 'pisa-versioning'
install_dir.mkdir(exist_ok=True)
for script in ('bump.py', 'check.py', 'merge_plist.py'):
    shutil.copy2(root / 'scripts/versioning' / script, install_dir / script)
driver = (
    'sh -c \'top=$(git rev-parse --show-toplevel 2>/dev/null || pwd); '
    'script="$top/scripts/versioning/merge_plist.py"; '
    '[ -f "$script" ] || script="$1"; '
    'exec python3 "$script" "$2" "$3" "$4"\' _ '
    + shlex.quote(str(install_dir / 'merge_plist.py'))
    + ' %O %A %B'
)


def is_known_driver(value):
    if value == driver:
        return True
    if not (value.startswith('python3 ') and value.endswith(' %O %A %B')):
        return False
    parts = shlex.split(value)
    return len(parts) == 5 and Path(parts[1]).resolve() == (install_dir / 'merge_plist.py').resolve()


existing = subprocess.run(['git', 'config', '--get', 'merge.pisa-plist.driver'], capture_output=True, text=True)
if existing.returncode == 0 and not is_known_driver(existing.stdout.strip()):
    sys.exit('A different pisa-plist merge driver is already configured.')
subprocess.run(['git', 'config', 'merge.pisa-plist.driver', driver], check=True)
for name in ('pre-commit', 'pre-merge-commit'):
    target = hooks / name

    if name == 'pre-merge-commit':
        target.write_text('#!/bin/sh\n' + marker + '\necho "Pisa: use git merge --no-commit, then git commit, so the version can advance." >&2\nexit 1\n')
    else:
        target.write_text(
            '#!/bin/sh\n'
            + marker
            + '\nset -e\n'
            'top=$(git rev-parse --show-toplevel 2>/dev/null || pwd)\n'
            'cd "$top"\n'
            'common=$(git rev-parse --git-common-dir)\n'
            'if [ -f "$top/scripts/check-recognition-perf.py" ]; then\n'
            '    python3 "$top/scripts/pretest.py" --staged-recognition\n'
            'fi\n'
            'bump="$top/scripts/versioning/bump.py"\n'
            '[ -f "$bump" ] || bump="$common/pisa-versioning/bump.py"\n'
            'python3 "$bump"\n'
            'check="$top/scripts/versioning/check.py"\n'
            '[ -f "$check" ] || check="$common/pisa-versioning/check.py"\n'
            'if [ -f "$check" ]; then\n'
            '    exec python3 "$check" --staged --root "$top"\n'
            'fi\n'
        )
    os.chmod(target, 0o755)
print('Pisa version hooks installed for this clone and its worktrees.')
