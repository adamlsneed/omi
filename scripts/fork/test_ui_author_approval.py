#!/usr/bin/env python3
"""Run unchanged UI approval contracts against the inert, source-bound archive."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / '.github/scripts'))
from fork_policy import upstream_base
from check_required_contexts import UI, validate


def main():
    errors = validate(ROOT, upstream_base(ROOT) or '')
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    with tempfile.TemporaryDirectory(prefix='fork-ui-approval-') as tmp:
        snapshot = Path(tmp)
        shutil.copytree(ROOT / '.github/scripts', snapshot / '.github/scripts')
        workflows = snapshot / '.github/workflows'
        workflows.mkdir(parents=True)
        shutil.copyfile(ROOT / '.github/disabled-workflows' / UI, workflows / UI)
        return subprocess.run(['node', '--test', str(snapshot / '.github/scripts/tests/ui-author-approval.test.cjs')],
                              cwd=snapshot).returncode


if __name__ == '__main__':
    raise SystemExit(main())
