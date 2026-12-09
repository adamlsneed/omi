import importlib.util
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('fork_required_contexts', ROOT / 'scripts/fork/check_required_contexts.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ForkRequiredContextsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        shutil.copytree(ROOT / '.github/workflows', self.root / '.github/workflows')
        archive = self.root / '.github/disabled-workflows'
        archive.mkdir()
        self.ui = archive / module.UI
        shutil.copyfile(ROOT / '.github/disabled-workflows' / module.UI, self.ui)
        self.source = self.ui.read_bytes()
        self.origin = 'https://github.com/adamlsneed/omi.git'
        def git(args, **kwargs):
            if args[1:4] == ['remote', 'get-url', 'origin']:
                return self.origin
            return self.source
        self.git = mock.patch.object(module.subprocess, 'check_output', side_effect=git)
        self.git.start()
        self.addCleanup(self.git.stop)

    def test_live_and_inert_shapes(self):
        self.assertEqual(module.validate(self.root, 'a' * 40), [])

    def test_wrong_repository_is_rejected(self):
        self.origin = 'https://github.com/other/omi.git'
        self.assertIn('not the approved fork repository', module.validate(self.root, 'a' * 40))

    def test_missing_archive_is_rejected(self):
        self.ui.unlink()
        self.assertIn('missing archived upstream UI workflow', module.validate(self.root, 'a' * 40))

    def test_missing_active_peer_is_rejected(self):
        (self.root / '.github/workflows/backend-unit-tests.yml').unlink()
        self.assertTrue(any('Backend unit suite' in error for error in module.validate(self.root, 'a' * 40)))

    def test_wrong_source_and_malformed_revision_are_rejected(self):
        self.ui.write_bytes(self.source + b'\n')
        self.assertIn('archived UI workflow differs from integrated upstream', module.validate(self.root, 'a' * 40))
        self.assertIn('invalid integrated upstream commit', module.validate(self.root, 'bad'))


if __name__ == '__main__':
    unittest.main()
