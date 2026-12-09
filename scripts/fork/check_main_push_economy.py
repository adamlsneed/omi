#!/usr/bin/env python3
"""Run the upstream economy contract against live workflows and one inert archive."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = 'runtime_image_contracts.yml'


def validate(root, upstream):
    if not re.fullmatch(r'[0-9a-f]{40}', upstream or ''):
        raise ValueError('invalid integrated upstream revision')
    live = root / '.github/workflows'
    archive = root / '.github/disabled-workflows' / ARCHIVE
    if (live / ARCHIVE).exists():
        raise ValueError('archived runtime workflow unexpectedly active')
    if not archive.is_file():
        raise ValueError('missing archived runtime workflow')
    source = subprocess.check_output(['git', 'show', f'{upstream}:.github/workflows/{ARCHIVE}'], cwd=root)
    if archive.read_bytes() != source:
        raise ValueError('archived runtime workflow differs from integrated upstream')
    return live, archive


def main():
    sys.path.insert(0, str(ROOT / '.github/scripts'))
    from fork_policy import upstream_base
    try:
        live, archive = validate(ROOT, upstream_base(ROOT))
        with tempfile.TemporaryDirectory(prefix='fork-main-push-economy-') as tmp:
            snapshot = Path(tmp)
            scripts = snapshot / '.github/scripts'
            scripts.mkdir(parents=True)
            workflows = snapshot / '.github/workflows'
            shutil.copytree(live, workflows)
            shutil.copyfile(archive, workflows / ARCHIVE)
            test = scripts / 'test_main_push_ci_economy.py'
            shutil.copyfile(ROOT / '.github/scripts' / test.name, test)
            return subprocess.run([sys.executable, str(test)], cwd=snapshot).returncode
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        print(f'main-push economy validation: {exc}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
