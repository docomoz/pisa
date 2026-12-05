#!/usr/bin/env python3
"""Install verified public model files. Run outside the offline application."""
import argparse, hashlib, json, os, pathlib, subprocess, sys, urllib.request

CONSTRAINED_MEMORY_BYTES = 12 * 1024**3


def detect_memory_profile():
    if sys.platform != 'darwin':
        return 'standard'
    try:
        output = subprocess.check_output(['sysctl', '-n', 'hw.memsize'], text=True, timeout=5)
        return 'constrained' if int(output.strip()) < CONSTRAINED_MEMORY_BYTES else 'standard'
    except (OSError, subprocess.SubprocessError, ValueError):
        return 'standard'


def select_manifest(entries, profile):
    return [item for item in entries if item.get('memoryProfile') in (None, profile)]


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''): value.update(chunk)
    return value.hexdigest()


def main():
    parser = argparse.ArgumentParser(description='Install verified public model files.')
    parser.add_argument('--memory-profile', choices=('standard', 'constrained'), default=None,
                        help='Override memory profile selection (defaults to automatic detection).')
    args = parser.parse_args()
    profile = args.memory_profile or detect_memory_profile()

    root = pathlib.Path.home() / 'Library/Containers/com.docomoz.pisa/Data/Library/Application Support/Pisa/Models'
    entries = json.loads((pathlib.Path(__file__).parent / 'models.json').read_text())
    manifest = select_manifest(entries, profile)
    for item in manifest:
        destination = root / item['path']
        destination.parent.mkdir(parents=True, exist_ok=True)
        if destination.exists() and digest(destination) == item['sha256']:
            print('Ready:', item['path']); continue
        partial = destination.with_name(destination.name + '.download')
        print('Downloading:', item['path'], flush=True)
        try:
            with urllib.request.urlopen(item['url'], timeout=120) as response, partial.open('wb') as output:
                while chunk := response.read(1024 * 1024): output.write(chunk)
            if digest(partial) != item['sha256']:
                raise RuntimeError('Checksum mismatch: ' + item['path'])
            os.replace(partial, destination)
        except Exception:
            partial.unlink(missing_ok=True); raise
    print('Models installed. Restart Pisa.')


if __name__ == '__main__':
    main()
