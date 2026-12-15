#!/usr/bin/env python3
"""Advance the version in the index without staging other worktree changes."""
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

FILE = 'Resources/Info.plist'
HELPER_PLISTS = (
    'Resources/PisaMCPAgent-Info.plist',
    'Resources/PisaMCP-Info.plist',
)

def git(*args, input=None, check=True):
    return subprocess.run(['git', *args], input=input, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=check).stdout

def numbers(data):
    info = plistlib.loads(data)
    version = str(info['CFBundleShortVersionString'])
    match = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)', version)
    build = str(info['CFBundleVersion'])
    if not match or not re.fullmatch(r'\d+', build):
        raise ValueError('Version must be major.minor.patch and build must be an integer')
    return tuple(map(int, match.groups())), int(build)

def replace(data, version, build):
    # Preserve formatting and every unrelated property, including unstaged edits.
    for key, value in [('CFBundleShortVersionString', version), ('CFBundleVersion', build)]:
        pattern = rb'(<key>\s*' + key.encode() + rb'\s*</key>\s*<string>)[^<]*(</string>)'
        data, count = re.subn(pattern, lambda m: m[1] + value.encode() + m[2], data, count=1)
        if count != 1:
            raise ValueError(f'Could not update {key} in the XML plist')
    plistlib.loads(data)
    return data

def main():
    staged = git('show', ':' + FILE)
    staged_version, staged_build = numbers(staged)
    existing_versions = []
    refs = git('for-each-ref', '--format=%(refname)', 'refs/heads', 'refs/remotes', 'refs/tags').decode().splitlines()
    for ref in refs + ['HEAD']:
        result = subprocess.run(['git', 'show', f'{ref}:{FILE}'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if result.returncode == 0:
            try:
                existing_versions.append(numbers(result.stdout))
            except (ValueError, KeyError, plistlib.InvalidFileException):
                continue
    all_builds = [staged_build] + [b for _, b in existing_versions]
    build = max(all_builds) + 1
    if existing_versions:
        max_existing = max(v for v, _ in existing_versions)
        if (staged_version[0], staged_version[1]) > (max_existing[0], max_existing[1]):
            new_version = f'{staged_version[0]}.{staged_version[1]}.{staged_version[2]}'
        else:
            version = max([staged_version] + [v for v, _ in existing_versions])
            new_version = f'{version[0]}.{version[1]}.{version[2] + 1}'
    else:
        new_version = f'{staged_version[0]}.{staged_version[1]}.{staged_version[2] + 1}'
    new_index = replace(staged, new_version, str(build))
    path = Path(FILE)
    worktree = path.read_bytes()
    new_worktree = replace(worktree, new_version, str(build))
    obj = git('hash-object', '-w', '--stdin', input=new_index).decode().strip()
    git('update-index', '--cacheinfo', '100644', obj, FILE)
    path.write_bytes(new_worktree)
    for helper in HELPER_PLISTS:
        staged_helper = subprocess.run(['git', 'show', ':' + helper], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if staged_helper.returncode != 0:
            raise ValueError(f'Missing helper plist in git index: {helper}')
        new_helper_index = replace(staged_helper.stdout, new_version, str(build))
        helper_obj = git('hash-object', '-w', '--stdin', input=new_helper_index).decode().strip()
        git('update-index', '--cacheinfo', '100644', helper_obj, helper)
        helper_path = Path(helper)
        if not helper_path.is_file():
            raise ValueError(f'Missing helper plist in worktree: {helper}')
        helper_worktree = helper_path.read_bytes()
        helper_path.write_bytes(replace(helper_worktree, new_version, str(build)))

    expected = (tuple(map(int, new_version.split('.'))), build)
    for rel in (FILE, *HELPER_PLISTS):
        index_numbers = numbers(git('show', ':' + rel))
        worktree_numbers = numbers(Path(rel).read_bytes())
        if index_numbers != expected or worktree_numbers != expected:
            raise ValueError(
                f'Version verification failed for {rel}: '
                f'index={index_numbers}, worktree={worktree_numbers}, expected={expected}'
            )
    print(f'Pisa version: {new_version} ({build})', file=sys.stderr)

if __name__ == '__main__':
    try:
        main()
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError, plistlib.InvalidFileException) as exc:
        print(f'Could not advance Pisa version: {exc}', file=sys.stderr)
        sys.exit(1)
