"""The November 9 approval must not admit modified source or new findings."""
import contextlib
import io
import subprocess
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check_speaker_label_interpolation as speaker
import check_product_file_line_count_ratchet as size
import fork_sync_acceptance


def blob(source):
    raw = source.encode()
    return hashlib.sha1(b'blob ' + str(len(raw)).encode() + b'\0' + raw).hexdigest()


class ApprovedSnapshotTests(unittest.TestCase):
    def test_december_sync_acceptance_is_bound_to_base_revision_path_and_bytes(self):
        path = 'backend/utils/example.py'
        source = '# line\n' * 1501
        entry = {'blob': blob(source), 'base_lines': 1500, 'candidate_lines': 1501}
        snapshot = {'base': 'base', 'upstream': 'upstream', 'paths': {path: entry}}
        with patch('fork_sync_acceptance.ACCEPTANCE', {'december_8_line_count': snapshot}):
            accepted = fork_sync_acceptance.accepted_sync_size
            self.assertEqual(accepted(path, source.encode(), 'base', 'upstream'), entry)
            self.assertFalse(accepted(path, (source + '# extra\n').encode(), 'base', 'upstream'))
            self.assertFalse(accepted('backend/utils/unlisted.py', source.encode(), 'base', 'upstream'))
            self.assertFalse(accepted(path, source.encode(), 'other-base', 'upstream'))
            self.assertFalse(accepted(path, source.encode(), 'base', 'other-upstream'))
            self.assertFalse(accepted(path, source.encode(), 'base', None))

    def test_december_22_acceptances_do_not_transfer(self):
        policy = fork_sync_acceptance
        row = policy.ACCEPTANCE['december_22_sync']
        root = Path(__file__).resolve().parents[2]
        path = row['speaker']['path']
        source = subprocess.check_output(['git', 'show', row['upstream'] + ':' + path], cwd=root)
        with patch('fork_policy.upstream_base', return_value=row['upstream']) as integrated:
            self.assertEqual(policy.accepted_outline_speaker(root, path, source, row['base']), row['speaker'])
            self.assertFalse(policy.accepted_outline_speaker(root, path, source + b' ', row['base']))
            self.assertFalse(policy.december_22_snapshot(root, row['upstream']))
            integrated.return_value = row['base']
            self.assertFalse(policy.accepted_outline_speaker(root, path, source, row['base']))
            self.assertFalse(policy.accepted_sync_firestore(root, row['base']))

    def test_sync_flags_require_all_review_inputs_and_only_listed_diagnostics(self):
        policy = fork_sync_acceptance
        row = policy.ACCEPTANCE['december_22_sync']
        review = row['flag_reviews']
        with tempfile.TemporaryDirectory() as tmp, patch.object(policy, 'december_22_snapshot', return_value=row):
            root = Path(tmp)
            (root / 'config').mkdir()
            for name in review['blobs']:
                source = subprocess.check_output(['git', 'show', row['upstream'] + ':' + name])
                (root / name).write_bytes(source)
            findings = policy.accepted_flag_findings(root, row['base'])
            self.assertEqual(len(findings), 85)
            self.assertNotIn('unlisted review', findings)
            for name in review['blobs']:
                path = root / name
                source = path.read_bytes()
                path.write_bytes(source + b' ')
                self.assertFalse(policy.accepted_flag_findings(root, row['base']))
                path.write_bytes(source)

    def test_fidelity_findings_require_matching_checker_tests_and_diagnostics(self):
        policy = fork_sync_acceptance
        row = policy.ACCEPTANCE['december_22_sync']
        root = Path(__file__).resolve().parents[2]
        review = row['test_fidelity']
        inputs = set(review['blobs'])
        with patch.object(policy, 'december_22_snapshot', return_value=row):
            with tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp)
                for name in inputs:
                    (folder / name).parent.mkdir(parents=True, exist_ok=True)
                    (folder / name).write_bytes(subprocess.check_output(['git', 'show', row['upstream'] + ':' + name], cwd=root))
                def findings(paths):
                    return policy.exact_findings(folder, row['base'], 'test_fidelity', paths)
                self.assertEqual(findings(inputs), set(review['errors']))
                self.assertFalse(findings(inputs | {'backend/tests/new.py'}))
                self.assertNotIn('another diagnostic', findings(inputs))
                (folder / 'backend/scripts/check_test_fidelity_diff.py').write_bytes(b'changed')
                self.assertFalse(findings(inputs))

    def test_speaker_acceptance_is_exact_and_still_reported(self):
        path = 'backend/utils/example.py'
        source = 'label = f"{speaker_id}"\n'
        entry = {'blob': blob(source), 'expressions': ['f"{speaker_id}"']}
        with patch('fork_sync_acceptance.ACCEPTANCE', {'speaker': {path: entry}}):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(speaker.regressions(path, '', source), [])
            self.assertIn('remains unresolved', output.getvalue())
            for changed in [source + '\n', source + 'other = f"{speaker_id}"\n', source.replace('label', 'other')]:
                self.assertTrue(speaker.regressions(path, '', changed))
            self.assertTrue(speaker.regressions('backend/utils/unlisted.py', '', source))
        with patch('fork_sync_acceptance.ACCEPTANCE', {'speaker': {path: dict(entry, expressions=[])}}):
            self.assertTrue(speaker.regressions(path, '', source))

    def test_line_count_acceptance_does_not_admit_mutations(self):
        path = 'backend/utils/example.py'
        source = '# line\n' * 1501
        entry = {'blob': blob(source), 'base_lines': 1500, 'candidate_lines': 1501}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            file = root / path
            file.parent.mkdir(parents=True)
            with patch('fork_sync_acceptance.ACCEPTANCE', {'line_count': {path: entry}}), patch.object(size, 'source_count_at_ref', return_value=1500):
                file.write_text(source)
                self.assertEqual(size.evaluate_changes(root, 'base', {path}, {}), [])
                for changed in [source + '# extra\n', source.replace('# line', '# other', 1)]:
                    file.write_text(changed)
                    self.assertTrue(size.evaluate_changes(root, 'base', {path}, {}))
                file.write_text(source)
                with patch.object(size, 'source_count_at_ref', return_value=1499):
                    self.assertTrue(size.evaluate_changes(root, 'base', {path}, {}))


    def test_line_count_uses_candidate_tree_bytes_not_working_copy(self):
        path = 'backend/utils/example.py'
        source = '# line\n' * 1501
        entry = {'blob': blob(source), 'base_lines': 1500, 'candidate_lines': 1501}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            def git(*args):
                return subprocess.check_output(
                    ['git', '-c', 'core.hooksPath=/dev/null', '-c', 'user.name=Fixture',
                     '-c', 'user.email=fixture@example.com', *args], cwd=root,
                    env=size.clean_git_env(), text=True, stderr=subprocess.DEVNULL,
                ).strip()
            git('init', '-q')
            file = root / path
            file.parent.mkdir(parents=True)
            file.write_text('# line\n' * 1500)
            git('add', '.')
            git('commit', '-qm', 'base')
            base = git('rev-parse', 'HEAD')
            file.write_text(source)
            git('add', '.')
            git('commit', '-qm', 'candidate')
            candidate = git('rev-parse', 'HEAD')
            with patch('fork_sync_acceptance.ACCEPTANCE', {'line_count': {path: entry}}):
                file.write_text(source + '# extra\n')
                self.assertEqual(size.evaluate_changes(root, base, {path}, {}, candidate_ref=candidate), [])
                git('add', '.')
                git('commit', '-qm', 'changed candidate')
                file.write_text(source)
                self.assertTrue(size.evaluate_changes(root, base, {path}, {}, candidate_ref='HEAD'))
                unlisted = 'backend/utils/unlisted.py'
                (root / unlisted).write_text(source)
                self.assertTrue(size.evaluate_changes(root, base, {unlisted}, {}))


class DecemberFirestoreAcceptanceTests(unittest.TestCase):
    def test_firestore_acceptance_is_bound_to_base_and_every_site_byte(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                return subprocess.check_output(
                    ['git', '-c', 'core.hooksPath=/dev/null', '-c', 'user.name=Fixture',
                     '-c', 'user.email=fixture@example.com', *args], cwd=root, text=True,
                    stderr=subprocess.DEVNULL).strip()

            git('init', '-q')
            git('commit', '-q', '--allow-empty', '-m', 'base')
            base = git('rev-parse', 'HEAD')
            git('commit', '-q', '--allow-empty', '-m', 'other')
            other = git('rev-parse', 'HEAD')
            (root / 'a.py').write_text('a\n')
            (root / 'b.py').write_text('b\n')
            snapshot = {
                'approval': 'approved', 'base': base,
                'collections': {'x_jobs': {'sites': {'a.py': blob('a\n'), 'b.py': blob('b\n')}}},
                'dynamic': {"a.py::f'{ns}_jobs'": {'blob': blob('a\n')}},
            }
            accepted = fork_sync_acceptance.accepted_sync_firestore
            with patch('fork_sync_acceptance.ACCEPTANCE', {'december_9_firestore': snapshot}):
                self.assertEqual(set(accepted(root, base)), {'x_jobs', "a.py::f'{ns}_jobs'"})
                self.assertEqual(accepted(root, other), {})
                self.assertEqual(accepted(root, 'missing-ref'), {})
                (root / 'b.py').write_text('b changed\n')
                self.assertEqual(set(accepted(root, base)), {"a.py::f'{ns}_jobs'"})
                (root / 'a.py').write_text('a changed\n')
                self.assertEqual(accepted(root, base), {})
            with patch('fork_sync_acceptance.ACCEPTANCE', {}):
                self.assertEqual(accepted(root, base), {})


class DecemberSyncGateTests(unittest.TestCase):
    def test_evaluator_fails_closed_for_revision_path_bytes_and_endpoints(self):
        source = b'# line\n' * 1501
        path = 'backend/utils/example.py'
        digest = fork_sync_acceptance.hashlib.sha1(
            b'blob ' + str(len(source)).encode() + b'\0' + source
        ).hexdigest()
        snapshot = {'base': 'base', 'upstream': 'upstream', 'paths': {
            path: {'blob': digest, 'base_lines': 1500, 'candidate_lines': 1501}
        }}

        class Result:
            stdout = source

        def evaluate(base='base', revision='upstream', name=path, raw=source, base_count=1500):
            Result.stdout = raw
            with patch.object(size, 'source_count_at_ref', side_effect=[1501, base_count]), \
                 patch.object(size.subprocess, 'run', return_value=Result()), \
                 contextlib.redirect_stdout(io.StringIO()):
                return size.evaluate_changes(
                    Path('.'), base, {name}, {}, candidate_ref='candidate', sync_revision=revision
                )

        with patch.object(fork_sync_acceptance, 'ACCEPTANCE', {'december_8_line_count': snapshot}):
            self.assertEqual(evaluate(), [])
            self.assertTrue(evaluate(revision='different'))
            self.assertTrue(evaluate(base='different'))
            self.assertTrue(evaluate(name='backend/utils/unlisted.py'))
            self.assertTrue(evaluate(raw=source.replace(b'line', b'xxxx', 1)))
            self.assertTrue(evaluate(base_count=1499))



class OutlineAcceptanceTests(unittest.TestCase):
    def test_frozen_context_and_exact_two_expressions(self):
        import ast
        from collections import Counter
        root = Path(__file__).resolve().parents[2]
        row = fork_sync_acceptance.ACCEPTANCE['december_8_outline_speaker']
        path = row['path']
        raw = subprocess.check_output(['git', 'show', row['upstream'] + ':' + path], cwd=root)
        def context(base=None, descends=True, origin='https://github.com/adamlsneed/omi.git'):
            def git(args, **kwargs):
                command = args[1:]
                if command == ['remote', 'get-url', 'origin']:
                    return origin
                if command == ['rev-parse', 'testbase^{commit}']:
                    return base or row['base']
                if command == ['rev-parse', row['head'] + '^']:
                    return row['base']
                if command == ['rev-parse', row['upstream'] + ':' + path]:
                    return row['blob']
                raise AssertionError(command)

            class Ancestry:
                returncode = 0 if descends else 1

            def ancestry(args, **kwargs):
                if args[1:3] != ['merge-base', '--is-ancestor'] or args[3:] not in ([row['head'], 'HEAD'], [row['upstream'], 'HEAD']):
                    raise AssertionError(args)
                return Ancestry()
            stack = contextlib.ExitStack()
            stack.enter_context(patch('subprocess.check_output', side_effect=git))
            stack.enter_context(patch('subprocess.run', side_effect=ancestry))
            return stack
        with context():
            accepted = fork_sync_acceptance.accepted_outline_speaker(root, path, raw, 'testbase')
            self.assertEqual(len(accepted['expressions']), 2)
            self.assertEqual(speaker.regressions(path, '', raw.decode(), snapshot=accepted), [])
            self.assertFalse(fork_sync_acceptance.accepted_outline_speaker(root, path, raw + b'\n', 'testbase'))
            self.assertFalse(fork_sync_acceptance.accepted_outline_speaker(root, path + '.copy', raw, 'testbase'))
        with context(base='a' * 40):
            self.assertFalse(fork_sync_acceptance.accepted_outline_speaker(root, path, raw, 'testbase'))
        with context(descends=False):
            self.assertFalse(fork_sync_acceptance.accepted_outline_speaker(root, path, raw, 'testbase'))
        with context(origin='https://github.com/other/omi'):
            self.assertFalse(fork_sync_acceptance.accepted_outline_speaker(root, path, raw, 'testbase'))
        expected = Counter(ast.dump(ast.parse(x, mode='eval').body, include_attributes=False) for x in row['expressions'])
        self.assertEqual(sum(expected.values()), 2)
        source = '\n'.join(['def demo(lines, group, tz, text, segment):', '    text = segment.speaker_id'] + ['    x = ' + row['expressions'][0]] * 2)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(len(speaker.regressions(path, '', source, snapshot=row)), 1)


if __name__ == '__main__':
    unittest.main()
