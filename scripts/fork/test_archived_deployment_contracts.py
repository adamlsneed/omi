#!/usr/bin/env python3
"""Reject missing, altered, or activated inert deployment workflows."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('archive_contracts', ROOT / 'scripts/fork/check_archived_deployment_contracts.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ArchiveContractTests(unittest.TestCase):
    def test_source_and_inactive_binding(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = root / '.github/disabled-workflows/required.yml'
            archive.parent.mkdir(parents=True)
            live = root / '.github/workflows/required.yml'
            live.parent.mkdir()
            with mock.patch.object(module.subprocess, 'check_output', return_value=b'original'):
                with self.assertRaisesRegex(ValueError, 'missing archive'):
                    module.validate(root, 'a' * 40, ('required.yml',))
                archive.write_bytes(b'original')
                module.validate(root, 'a' * 40, ('required.yml',))
                archive.write_bytes(b'changed')
                with self.assertRaisesRegex(ValueError, 'differs'):
                    module.validate(root, 'a' * 40, ('required.yml',))
                archive.write_bytes(b'original')
                live.write_bytes(b'original')
                with self.assertRaisesRegex(ValueError, 'unexpectedly active'):
                    module.validate(root, 'a' * 40, ('required.yml',))
                with self.assertRaisesRegex(ValueError, 'invalid integrated'):
                    module.validate(root, 'wrong', ('required.yml',))


if __name__ == '__main__':
    unittest.main()
