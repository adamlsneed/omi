#!/usr/bin/env python3
"""Check real manifest selection retains shared and Apple coverage."""
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / '.github/scripts'))
from run_checks import load_manifest, resolve_checks

RETIRED = {
    'android-emulator-acceptance-contract', 'android-foreground-service-start-contract',
    'android-gradle-r8-heap-contract', 'android-gradle-repository-retry-contract',
    'android-maven-central-mirror-contract', 'android-fgs-probe-runner-contract',
    'kotlin-plugin-mirror-contract', 'mobile-ci-ndk-installer', 'play-internal-publish-contract',
}


class MobileSelectionTest(unittest.TestCase):
    def test_real_selector(self):
        manifest = load_manifest(ROOT / '.github/checks-manifest.yaml')
        self.assertTrue(RETIRED.isdisjoint({c.id for c in manifest.checks}))
        paths = ['app/android/app/build.gradle', 'app/lib/main.dart',
                 'app/ios/Runner/AppDelegate.swift', 'app/ios/WatchApp/WatchApp.swift']
        for files in ([paths[0]], paths):
            checks = {c.id for c in resolve_checks(manifest, files, 'local', platform='macos')}
            self.assertTrue(RETIRED.isdisjoint(checks))
        checks = {c.id for c in resolve_checks(manifest, paths, 'local', platform='macos')}
        self.assertTrue({'mobile-ux-contract', 'ios-app-group-identity',
                         'ios-watch-recording-recovery', 'ios-swiftlint'} <= checks)


if __name__ == '__main__':
    unittest.main()
