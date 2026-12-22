#!/usr/bin/env python3
"""Run deployment shape contracts with source-bound workflows in an inert tree."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CASES = {
    'superseded': ('.github/scripts/test_superseded_auto_deploys.py', ('gcp_day3_reengagement_email_job_auto_dev.yml',)),
    'direct': ('.github/scripts/check-direct-backend-production-admission.py', ('gcp_backend_listen_helm.yml',)),
    'direct-tests': ('.github/scripts/test_check_direct_backend_production_admission.py', ('gcp_backend_listen_helm.yml',)),
    'source-tests': ('.github/scripts/test_check_backend_deploy_source_admission.py', ('gcp_backend_auto_dev.yml',)),
}


def validate(root, upstream, names):
    if not re.fullmatch(r'[0-9a-f]{40}', upstream or ''):
        raise ValueError('invalid integrated upstream revision')
    for name in names:
        active = root / '.github/workflows' / name
        archive = root / '.github/disabled-workflows' / name
        if active.exists():
            raise ValueError(f'{name}: archived workflow unexpectedly active')
        if not archive.is_file():
            raise ValueError(f'{name}: missing archive')
        original = subprocess.check_output(['git', 'show', f'{upstream}:.github/workflows/{name}'], cwd=root)
        if archive.read_bytes() != original:
            raise ValueError(f'{name}: archive differs from upstream')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('case', choices=CASES)
    parser.add_argument('script', help='the exact registered upstream contract')
    args = parser.parse_args()
    sys.path.insert(0, str(ROOT / '.github/scripts'))
    from fork_policy import upstream_base
    script, names = CASES[args.case]
    if args.script != script:
        parser.error('registered upstream contract does not match case')
    try:
        validate(ROOT, upstream_base(ROOT), names)
        with tempfile.TemporaryDirectory(prefix='omi-deploy-contract-') as tmp:
            snapshot = Path(tmp)
            shutil.copytree(ROOT / '.github', snapshot / '.github')
            if args.case == 'source-tests':
                values = Path('backend/charts/backend-secrets/prod_omi_backend_secrets_values.yaml')
                (snapshot / values).parent.mkdir(parents=True)
                shutil.copyfile(ROOT / values, snapshot / values)
                verifier = Path('backend/scripts/verify_k8s_secret_keys.py')
                (snapshot / verifier).parent.mkdir(parents=True)
                shutil.copyfile(ROOT / verifier, snapshot / verifier)
            for name in names:
                shutil.copyfile(snapshot / '.github/disabled-workflows' / name, snapshot / '.github/workflows' / name)
            return subprocess.run([sys.executable, str(snapshot / script)], cwd=snapshot).returncode
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        print(f'archive contract setup: {exc}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
