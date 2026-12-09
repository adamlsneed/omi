#!/usr/bin/env python3
"""Validate live fork issuers and the separately archived upstream UI shape."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / '.github/scripts'))
from check_required_check_triggers import check_workflows  # noqa: E402

MISSING_ARCHIVED_UI = "Missing PR or merge-group workflow for required context 'UI author approval'"
UI = 'ui-author-approval.yml'


def validate(root: Path, upstream: str) -> list[str]:
    try:
        origin = subprocess.check_output(['git', 'remote', 'get-url', 'origin'], cwd=root, text=True).strip().removesuffix('.git')
    except (OSError, subprocess.CalledProcessError):
        return ['cannot identify fork origin']
    if origin not in {'https://github.com/adamlsneed/omi', 'git@github.com:adamlsneed/omi'}:
        return ['not the approved fork repository']
    if not re.fullmatch(r'[0-9a-f]{40}', upstream):
        return ['invalid integrated upstream commit']
    archive = root / '.github/disabled-workflows' / UI
    if not archive.is_file():
        return ['missing archived upstream UI workflow']
    try:
        source = subprocess.check_output(['git', 'show', f'{upstream}:.github/workflows/{UI}'], cwd=root)
    except (OSError, subprocess.CalledProcessError):
        return ['cannot read integrated upstream UI workflow']
    if archive.read_bytes() != source:
        return ['archived UI workflow differs from integrated upstream']
    live = root / '.github/workflows'
    findings = check_workflows(live)
    if findings.count(MISSING_ARCHIVED_UI) != 1:
        return findings or ['archived UI workflow unexpectedly active']
    findings.remove(MISSING_ARCHIVED_UI)
    with tempfile.TemporaryDirectory(prefix='fork-required-contexts-') as temporary:
        snapshot = Path(temporary)
        for workflow in live.glob('*.yml'):
            shutil.copyfile(workflow, snapshot / workflow.name)
        shutil.copyfile(archive, snapshot / UI)
        findings.extend(f'upstream shape: {error}' for error in check_workflows(snapshot))
    return findings


def main() -> int:
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--upstream')
    parser.add_argument('--checker', default='.github/scripts/check_required_check_triggers.py')
    parser.add_argument('--tests', action='store_true')
    args = parser.parse_args()
    if args.checker != '.github/scripts/check_required_check_triggers.py' or not (ROOT / args.checker).is_file():
        parser.error('the upstream required-context checker is missing or changed')
    if args.upstream is None:
        from fork_policy import upstream_base
        args.upstream = upstream_base(ROOT)
    errors = validate(ROOT, args.upstream or '')
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    if args.tests:
        with tempfile.TemporaryDirectory(prefix='fork-required-context-tests-') as temporary:
            snapshot = Path(temporary)
            scripts = snapshot / '.github/scripts'
            workflows = snapshot / '.github/workflows'
            scripts.mkdir(parents=True)
            shutil.copytree(ROOT / '.github/workflows', workflows)
            shutil.copyfile(ROOT / '.github/disabled-workflows' / UI, workflows / UI)
            for name in ('check_required_check_triggers.py', 'test_check_required_check_triggers.py'):
                shutil.copyfile(ROOT / '.github/scripts' / name, scripts / name)
            result = subprocess.run([sys.executable, str(scripts / 'test_check_required_check_triggers.py')], cwd=snapshot)
            if result.returncode:
                return result.returncode
    print('Validated live fork issuers and source-bound inert upstream UI shape')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
