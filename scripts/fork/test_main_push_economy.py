import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('economy', ROOT / 'scripts/fork/check_main_push_economy.py')
economy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(economy)


class ArchivedEconomyTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.live = self.root / '.github/workflows'
        self.live.mkdir(parents=True)
        self.archive = self.root / '.github/disabled-workflows' / economy.ARCHIVE
        self.archive.parent.mkdir()
        self.archive.write_bytes(b'upstream source')
        patch = mock.patch.object(economy.subprocess, 'check_output', return_value=b'upstream source')
        patch.start()
        self.addCleanup(patch.stop)

    def test_accepts_exact_archive(self):
        self.assertEqual(economy.validate(self.root, 'a' * 40), (self.live, self.archive))

    def test_missing_reactivated_changed_or_invalid_rejected(self):
        self.archive.unlink()
        with self.assertRaisesRegex(ValueError, 'missing archived'):
            economy.validate(self.root, 'a' * 40)
        self.archive.write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError, 'differs'):
            economy.validate(self.root, 'a' * 40)
        (self.live / economy.ARCHIVE).write_bytes(b'active')
        with self.assertRaisesRegex(ValueError, 'unexpectedly active'):
            economy.validate(self.root, 'a' * 40)
        with self.assertRaisesRegex(ValueError, 'invalid integrated'):
            economy.validate(self.root, 'bad')


if __name__ == '__main__':
    unittest.main()
