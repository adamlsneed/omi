"""Explicit sync acceptances; changed blobs receive normal checks."""
import hashlib
import json
from pathlib import Path

ACCEPTANCE = json.loads(Path(__file__).with_suffix('.json').read_text())


def accepted_entry(kind: str, path: str, source: bytes) -> dict:
    entry = ACCEPTANCE.get(kind, {}).get(path, {})
    digest = hashlib.sha1(b'blob ' + str(len(source)).encode() + b'\0' + source).hexdigest()
    return entry if entry.get('blob') == digest else {}


def accepted_sync_size(path: str, source: bytes, base: str, upstream: str | None) -> dict:
    snapshot = ACCEPTANCE.get('december_8_line_count', {})
    if base != snapshot.get('base') or upstream != snapshot.get('upstream'):
        return {}
    entry = snapshot.get('paths', {}).get(path, {})
    digest = hashlib.sha1(b'blob ' + str(len(source)).encode() + b'\0' + source).hexdigest()
    return entry if entry.get('blob') == digest else {}


def accepted_outline_speaker(root: Path, path: str, source: bytes, base: str) -> dict:
    """Accept only Adam's two expressions in the exact frozen fork integration."""
    import subprocess

    snapshot = ACCEPTANCE.get('december_8_outline_speaker', {})
    digest = hashlib.sha1(b'blob ' + str(len(source)).encode() + b'\0' + source).hexdigest()
    if path != snapshot.get('path') or digest != snapshot.get('blob'):
        return {}

    def git(*args):
        return subprocess.check_output(['git', *args], cwd=root, text=True, stderr=subprocess.DEVNULL).strip()

    try:
        if git('remote', 'get-url', 'origin').removesuffix('.git') not in {
            'https://github.com/adamlsneed/omi', 'git@github.com:adamlsneed/omi',
        }:
            return {}
        if git('rev-parse', f'{base}^{{commit}}') != snapshot['base']:
            return {}
        if git('rev-parse', f"{snapshot['head']}^") != snapshot['base']:
            return {}
        if git('rev-parse', f"{snapshot['upstream']}:{path}") != snapshot['blob']:
            return {}
        head = git('rev-parse', 'HEAD')
        if head == snapshot['head']:
            if git('rev-parse', 'MERGE_HEAD') != snapshot['upstream']:
                return {}
            if git('merge-base', 'HEAD', 'origin/main') != snapshot['base']:
                return {}
        elif git('show', '-s', '--format=%P', 'HEAD').split() != [snapshot['head'], snapshot['upstream']]:
            return {}
        elif subprocess.run(['git', 'diff', '--quiet', 'HEAD', '--'], cwd=root).returncode:
            return {}
        return snapshot
    except (KeyError, OSError, subprocess.SubprocessError):
        return {}
