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
