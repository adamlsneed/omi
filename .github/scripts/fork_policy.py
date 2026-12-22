"""Verify inherited source before applying the fork's upstream mirror policy."""

import argparse
from pathlib import Path
import subprocess

FORK_URLS = {'https://github.com/adamlsneed/omi', 'git@github.com:adamlsneed/omi'}
BACKEND_EXCEPTIONS = {}


def git(root, *args):
    return subprocess.check_output(['git', *args], cwd=root, text=True, stderr=subprocess.PIPE).strip()


def upstream_base(root):
    if not (root / '.git').exists():
        return None
    origin = subprocess.run(['git', 'remote', 'get-url', 'origin'], cwd=root, capture_output=True, text=True)
    if origin.stdout.strip().removesuffix('.git') not in FORK_URLS:
        return None
    incoming = subprocess.run(['git', 'rev-parse', '-q', '--verify', 'MERGE_HEAD'],
                              cwd=root, capture_output=True, text=True)
    if incoming.returncode == 0:
        revision = incoming.stdout.strip()
        ancestor = subprocess.run(['git', 'merge-base', '--is-ancestor', revision, 'upstream/main'], cwd=root)
        if ancestor.returncode == 0:
            return revision
    return git(root, 'merge-base', 'HEAD', 'upstream/main')


def mirrors_upstream(root, path):
    base = upstream_base(root)
    if base is None:
        return False
    try:
        original = git(root, 'rev-parse', f'{base}:{path}')
        current = git(root, 'hash-object', '--', path)
    except subprocess.CalledProcessError:
        return False
    return original == current


def first_rule_base(root, base, adoption, *paths):
    """For an exact imported registry, start a new ratchet at its upstream adoption.

    The fork's original base still applies to local edits, missing history and
    subsequent integrations. Never move an existing ratchet forward.
    """
    try:
        if git(root, 'rev-parse', f'{base}^{{commit}}') != '1137b791b8d2f7ccb04988d6bf7ba11faf0acfc5':
            return base
        if upstream_base(root) != 'fcfadfea0dfd12327ce41fe34fa7b55c88e06053':
            return base
        if not all(mirrors_upstream(root, path) for path in paths):
            return base
        return git(root, 'rev-parse', f'{adoption}^{{commit}}')
    except (OSError, subprocess.SubprocessError):
        return base


def verify_backend(root, cached=False):
    base = upstream_base(root)
    if base is None:
        raise ValueError('Backend mirror verification requires the adamlsneed/omi fork.')
    options = ['--cached'] if cached else []
    result = subprocess.run(
        ['git', 'diff', *options, '--quiet', base, '--', 'backend/',
         *(f':(exclude){path}' for path in BACKEND_EXCEPTIONS)], cwd=root,
    )
    if result.returncode:
        raise ValueError('Backend differs from upstream outside the approved test-only exceptions.')
    for path, (upstream_blob, approved_blob) in BACKEND_EXCEPTIONS.items():
        original = git(root, 'rev-parse', f'{base}:{path}')
        current = git(root, 'rev-parse', f':{path}') if cached else git(root, 'hash-object', '--', path)
        if current == original:
            continue
        if (original, current) != (upstream_blob, approved_blob):
            raise ValueError(f'Unapproved backend test bytes: {path}')
    print(f'Verified upstream backend mirror and approved test-only exceptions ({base}).')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cached', action='store_true')
    args = parser.parse_args()
    verify_backend(Path(__file__).resolve().parents[2], cached=args.cached)
