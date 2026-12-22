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
    snapshot = ACCEPTANCE.get('december_22_sync', {})
    if not snapshot or base != snapshot.get('base'):
        snapshot = ACCEPTANCE.get('december_8_line_count', {})
    if base != snapshot.get('base') or upstream != snapshot.get('upstream'):
        return {}
    entry = snapshot.get('paths', {}).get(path, {})
    digest = hashlib.sha1(b'blob ' + str(len(source)).encode() + b'\0' + source).hexdigest()
    return entry if entry.get('blob') == digest else {}


def december_22_snapshot(root: Path, base: str) -> dict:
    import subprocess
    from fork_policy import git, upstream_base

    snapshot = ACCEPTANCE.get('december_22_sync', {})
    try:
        if (snapshot and git(root, 'rev-parse', f'{base}^{{commit}}') == snapshot['base']
                and upstream_base(root) == snapshot['upstream']):
            return snapshot
    except (OSError, subprocess.SubprocessError):
        pass
    return {}


def accepted_sync_firestore(root: Path, base: str) -> dict[str, str]:
    """Budget exemptions for Adam's December 9 approval: exact base, exact upstream site bytes."""
    import subprocess

    snapshot = december_22_snapshot(root, base) or ACCEPTANCE.get('december_9_firestore', {})
    try:
        resolved = subprocess.check_output(
            ['git', 'rev-parse', f'{base}^{{commit}}'], cwd=root, text=True, stderr=subprocess.DEVNULL
        ).strip()
    except (OSError, subprocess.SubprocessError):
        return {}
    if not snapshot or resolved != snapshot.get('base'):
        return {}

    def exact(path: str, expected: str) -> bool:
        try:
            source = (root / path).read_bytes()
        except OSError:
            return False
        return hashlib.sha1(b'blob ' + str(len(source)).encode() + b'\0' + source).hexdigest() == expected

    reason = snapshot['approval']
    accepted = {
        name: reason
        for name, entry in snapshot.get('collections', {}).items()
        if entry.get('sites') and all(exact(path, digest) for path, digest in entry['sites'].items())
    }
    accepted.update(
        (key, reason)
        for key, entry in snapshot.get('dynamic', {}).items()
        if exact(key.partition('::')[0], entry.get('blob', ''))
    )
    return accepted


def accepted_outline_speaker(root: Path, path: str, source: bytes, base: str) -> dict:
    """Accept only Adam's two expressions in the exact frozen fork integration."""
    import subprocess

    current = ACCEPTANCE.get('december_22_sync', {}).get('speaker', {})
    if path == current.get('path') and december_22_snapshot(root, base):
        return accepted_entry('december_22_sync', 'speaker', source)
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
        # Fix commits on the sync branch, the PR's synthetic merge and the main push all descend from both.
        for ancestor in (snapshot['head'], snapshot['upstream']):
            if subprocess.run(['git', 'merge-base', '--is-ancestor', ancestor, 'HEAD'], cwd=root).returncode:
                return {}
        return snapshot
    except (KeyError, OSError, subprocess.SubprocessError):
        return {}


def accepted_flag_findings(root: Path, base: str) -> set[str]:
    return exact_findings(root, base, 'flag_reviews', {'config/feature-flags.yaml', 'config/feature-flag-registry-rulings.json',
                      'config/feature-flag-admission-baseline.json'})


def exact_findings(root: Path, base: str, name: str, inputs: set[str]) -> set[str]:
    review = december_22_snapshot(root, base).get(name, {})
    blobs = review.get('blobs', {})
    if not inputs or set(blobs) != inputs:
        return set()
    try:
        for path, expected in blobs.items():
            source = (root / path).read_bytes()
            if hashlib.sha1(b'blob ' + str(len(source)).encode() + b'\0' + source).hexdigest() != expected:
                return set()
    except OSError:
        return set()
    return set(review.get('errors', []))
