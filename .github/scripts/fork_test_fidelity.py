"""Run the unmodified backend test checker at its adoption boundary on first import."""
import argparse
from pathlib import Path
import subprocess
import sys

from fork_policy import first_rule_base, verify_backend
from fork_sync_acceptance import exact_findings

CHECK = 'backend/scripts/check_test_fidelity_diff.py'
ADOPTION_PARENT = '059753c17b06bddcbd64c228044c2ed27d1e57ad'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    base = first_rule_base(root, args.base, ADOPTION_PARENT, CHECK)
    if base != ADOPTION_PARENT:
        return subprocess.call([sys.executable, CHECK, '--base', base], cwd=root)
    verify_backend(root)
    result = subprocess.run([sys.executable, CHECK, '--base', base], cwd=root, stdout=subprocess.PIPE, text=True)
    findings = result.stdout.splitlines()
    inputs = {CHECK, *(line.partition(':')[0] for line in findings)}
    if (result.returncode == 1 and findings and len(set(findings)) == len(findings)
            and set(findings) == exact_findings(root, args.base, 'test_fidelity', inputs)):
        for line in findings:
            print(f'WARN: inherited test debt at upstream adoption comparison: {line}')
        return 0
    print(result.stdout, end='')
    return result.returncode


if __name__ == '__main__':
    sys.exit(main())
