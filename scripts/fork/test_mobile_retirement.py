#!/usr/bin/env python3
"""Exercise the fork mobile aggregate without running platform builds."""
import os
from pathlib import Path
import subprocess
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / '.github/workflows/mobile-app-checks.yml'


class MobileRetirementTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.jobs = yaml.safe_load(WORKFLOW.read_text())['jobs']
        cls.script = cls.jobs['mobile-release-eligibility']['steps'][0]['run']

    def test_android_jobs_retired_shared_jobs_retained(self):
        for name in ('android-compile-smoke', 'android-unit-tests', 'android-emulator-checks'):
            self.assertNotIn(name, self.jobs)
            self.assertNotIn(name + '-merge-group', self.jobs)
        for name in ('analyze-and-test', 'ios-compile-check', 'journeys-hermetic'):
            self.assertIn(name, self.jobs)
            self.assertIn(name + '-merge-group', self.jobs)

    def run_gate(self, event, missing=None):
        env = dict(os.environ, EVENT_NAME=event, CHANGES_RESULT='skipped' if event == 'merge_group' else 'success',
                   FULL_CI='true', HAS_DART='true', DART_EXPECTED='true', HAS_GENERATED='true',
                   HAS_JOURNEYS='true', HAS_ANDROID='false', HAS_IOS='true', GENERATED_EXPECTED='true',
                   JOURNEYS_EXPECTED='true', IOS_EXPECTED='true', DART_TIMEZONE_EXPECTED='true')
        for name in ('GENERATED_FILES', 'ANALYZE_AND_TEST', 'JOURNEYS', 'IOS_COMPILE',
                     'DART_TIMEZONE_KIRITIMATI', 'DART_TIMEZONE_PAGO_PAGO'):
            env[name + '_RESULT'] = 'success'
        for name in ('GENERATED_FILES', 'ANALYZE_AND_TEST', 'JOURNEYS_HERMETIC', 'IOS_COMPILE_CHECK'):
            env['MG_' + name + '_SCOPE_READY'] = 'true'
            env['MG_' + name + '_SELECTED'] = 'true'
            env['MG_' + name + '_RESULT'] = 'success'
        for lane in ('GENERATED', 'DART', 'JOURNEYS', 'IOS'):
            env['MG_SCOPE_RUN_' + lane] = 'true'
        if missing:
            env[missing] = 'skipped'
        return subprocess.run(['bash', '-c', self.script], env=env, capture_output=True, text=True)

    def test_selected_apple_and_dart_are_required(self):
        for event in ('pull_request', 'schedule', 'merge_group'):
            with self.subTest(event=event):
                self.assertEqual(self.run_gate(event).returncode, 0)
                prefix = 'MG_' if event == 'merge_group' else ''
                ios = prefix + ('IOS_COMPILE_CHECK_RESULT' if prefix else 'IOS_COMPILE_RESULT')
                dart = prefix + 'ANALYZE_AND_TEST_RESULT'
                self.assertNotEqual(self.run_gate(event, ios).returncode, 0)
                self.assertNotEqual(self.run_gate(event, dart).returncode, 0)


if __name__ == '__main__':
    unittest.main()
