#!/usr/bin/env python3
"""Static contracts for retained shared mobile and iOS CI infrastructure."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = REPO_ROOT / ".github" / "workflows" / "mobile-app-checks.yml"


IOS_COLD_PATH_TIMEOUT_MINUTES = 50
ANALYZE_AND_TEST_TIMEOUT_MINUTES = 50



def load_workflow() -> dict:
    doc = yaml.safe_load(WORKFLOW_PATH.read_text(encoding="utf-8"))
    # PyYAML (YAML 1.1) parses the bare `on:` key as boolean True.
    if isinstance(doc, dict) and "on" not in doc and True in doc:
        doc["on"] = doc.pop(True)
    return doc




class MobileCIInfraGuardTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.doc = load_workflow()
        cls.jobs = cls.doc["jobs"]

    def test_required_mobile_aggregate_runs_on_merge_group_and_uses_full_group_diff(self) -> None:
        self.assertEqual(self.doc["on"]["merge_group"], {"types": ["checks_requested"]})
        action = (REPO_ROOT / ".github/actions/detect-changes/action.yml").read_text(encoding="utf-8")
        self.assertIn("github.event.merge_group.base_sha", action)
        self.assertIn("PUSH_BEFORE_SHA: ${{ github.event.before }}", action)
        self.assertIn("DIFF_BASE=\"$PUSH_BEFORE_SHA\"", action)
        self.assertIn("DIFF_BASE=\"$MERGE_GROUP_BASE_SHA\"", action)
        self.assertIn('DIFF_SPEC="$DIFF_BASE..HEAD"', action)
        self.assertIn('FILES=$(scripts/changed-files "$DIFF_SPEC")', action)
        self.assertEqual(
            self.jobs["mobile-release-eligibility"]["if"],
            "${{ always() && (github.event_name != 'pull_request' || !cancelled()) }}",
        )

    def test_merge_group_work_self_scopes_and_release_gate_fails_closed(self) -> None:
        variant_to_pr = {
            "generated-files-merge-group": "generated-files",
            "analyze-and-test-merge-group": "analyze-and-test",
            "journeys-hermetic-merge-group": "journeys-hermetic",
            "ios-compile-check-merge-group": "ios-compile-check",
        }
        for variant, pr_job in variant_to_pr.items():
            with self.subTest(job=variant):
                job = self.jobs[variant]
                expected_if = "github.event_name == 'merge_group'"
                self.assertEqual(job["if"], expected_if)
                self.assertNotIn("needs", job)
                checkout = next(i for i, step in enumerate(job["steps"]) if step.get("uses") == "actions/checkout@v7")
                scope = next(i for i, step in enumerate(job["steps"]) if step.get("id") == "merge_group_scope")
                self.assertEqual(job["steps"][scope]["uses"], "./.github/actions/detect-changes")
                self.assertIn("selector", job["steps"][scope]["with"])
                self.assertEqual(scope, checkout + 1)
                self.assertIs(job["steps"][scope].get("continue-on-error"), True)
                self.assertTrue(all("selected != 'false'" in str(step.get("if", "")) for step in job["steps"][scope + 1:] if "selected" in str(step.get("if", ""))))
                self.assertEqual(self.jobs[pr_job]["needs"], "changes")
                self.assertIn("github.event_name != 'merge_group'", self.jobs[pr_job]["if"])

        gate = self.jobs["mobile-release-eligibility"]
        self.assertTrue(set(variant_to_pr) <= set(gate["needs"]))
        source = (REPO_ROOT / ".github/workflows/mobile-app-checks.yml").read_text(encoding="utf-8")
        gate_source = source.split("  mobile-release-eligibility:\n", 1)[1].split("  post-merge-failure-issues:\n", 1)[0]
        self.assertIn('if [[ "$CHANGES_RESULT" != skipped ]]', gate_source)
        for retired in ("android-compile-smoke", "android-unit-tests", "android-emulator-checks"):
            for name in (retired, retired + "-merge-group"):
                self.assertNotIn(name, self.jobs)
                self.assertNotIn(name, gate["needs"])
        self.assertIn('if [[ "$scope_ready" != true ]]', gate_source)
        self.assertIn('if [[ "$selected" != true && "$selected" != false ]]', gate_source)
        self.assertIn('if [[ "$result" != success ]]', gate_source)

        scope_action = yaml.safe_load(
            (REPO_ROOT / ".github/actions/detect-changes/action.yml").read_text(encoding="utf-8")
        )
        selection = next(step for step in scope_action["runs"]["steps"] if step.get("id") == "selection")
        self.assertIn('echo "Merge-group CI tier is unknown', selection["run"])
        self.assertIn('echo "selected=$selected"', selection["run"])
        self.assertIn("exit 1", selection["run"])

        dart_steps = self.jobs["analyze-and-test-merge-group"]["steps"]
        wal_receipt_test = next(step for step in dart_steps if step["name"] == "Exercise live WAL receipt kill switch")
        self.assertEqual(
            wal_receipt_test.get("if"),
            "${{ github.event_name != 'merge_group' || steps.merge_group_scope.outputs.selected != 'false' }}",
        )

        ios_steps = self.jobs["ios-compile-check-merge-group"]["steps"]
        fetch_index = next(i for i, step in enumerate(ios_steps) if step.get("name") == "Fetch iOS manifest base history")
        manifest_index = next(
            i for i, step in enumerate(ios_steps) if step.get("name") == "Run macOS-scoped iOS manifest checks"
        )
        self.assertLess(fetch_index, manifest_index)
        self.assertIn("steps.merge_group_scope.outputs.selected != 'false'", ios_steps[fetch_index]["if"])
        self.assertIn("git fetch --unshallow --filter=blob:none", ios_steps[fetch_index]["run"])

    def test_mobile_merge_group_scope_resolves_from_a_depth_one_checkout(self) -> None:
        def git(cwd: Path, *args: str) -> str:
            return subprocess.check_output(["git", "-C", str(cwd), *args], text=True).strip()

        with tempfile.TemporaryDirectory() as temp_dir:
            temp = Path(temp_dir)
            source = temp / "source"
            source.mkdir()
            git(source, "init", "-b", "main")
            identity = ("-c", "user.name=Mobile Scope Test", "-c", "user.email=mobile-scope@example.invalid")

            # Keep the real predictor inside the fixture repository. Its base
            # reader uses `git show`; running it from REPO_ROOT would ask a
            # partial clone to fetch this fixture's synthetic base SHA.
            for relative in (
                "scripts/changed-files",
                "scripts/pre_push_ci_prediction.py",
                ".github/scripts/plan-desktop-release.py",
                "desktop/macos/scripts/desktop_flow_contract.py",
            ):
                destination = source / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(REPO_ROOT / relative, destination)
            (source / "scripts/changed-files").chmod(0o755)
            git(source, "add", ".")

            git(source, *identity, "commit", "--allow-empty", "-m", "base")
            base_sha = git(source, "rev-parse", "HEAD")
            git(source, "checkout", "-b", "change")
            changed = source / "app/lib/probe.dart"
            changed.parent.mkdir(parents=True)
            changed.write_text("void probe() {}\n", encoding="utf-8")
            git(source, "add", ".")
            git(source, *identity, "commit", "-m", "app change")
            git(source, "checkout", "-b", "merge", base_sha)
            git(source, *identity, "merge", "--no-ff", "change", "-m", "merge group")

            checkout = temp / "checkout"
            subprocess.run(
                ["git", "clone", "--no-local", "--depth=1", "--branch=merge", str(source), str(checkout)],
                check=True,
                capture_output=True,
                text=True,
                timeout=15,
            )
            self.assertEqual(git(checkout, "rev-parse", "--is-shallow-repository"), "true")

            detect_action = yaml.safe_load(
                (REPO_ROOT / ".github/actions/detect-changes/action.yml").read_text(encoding="utf-8")
            )
            detect = next(
                step["run"]
                for step in detect_action["runs"]["steps"]
                if step["name"] == "Get changed files"
            )
            selection = next(
                step["run"]
                for step in detect_action["runs"]["steps"]
                if step.get("id") == "selection"
            )
            output = temp / "github-output"
            env = dict(
                os.environ,
                EVENT_NAME="merge_group",
                MERGE_GROUP_BASE_SHA=base_sha,
                GITHUB_OUTPUT=str(output),
            )
            detect = detect.replace("${{ github.event_name }}", "merge_group")
            subprocess.run(["bash", "-e", "-c", detect], cwd=checkout, env=env, check=True, timeout=15)
            self.assertEqual(git(checkout, "rev-parse", "--is-shallow-repository"), "true")

            detected = dict(line.split("=", 1) for line in output.read_text(encoding="utf-8").splitlines())
            self.assertEqual(detected["diff_base"], base_sha)
            self.assertEqual(detected["has_app_dart"], "true")
            env.update(
                FULL_CI="true",
                HAS_FLUTTER_GENERATED=detected["has_flutter_generated"],
                HAS_APP_DART=detected["has_app_dart"],
                HAS_APP_JOURNEYS=detected["has_app_journeys_pr"],
                HAS_APP_ANDROID=detected["has_app_android_pr"],
                HAS_APP_IOS=detected["has_app_ios_compile"],
                SELECTOR="dart",
            )
            subprocess.run(["bash", "-e", "-c", selection], cwd=checkout, env=env, check=True, timeout=15)
            self.assertIn("selected=true", output.read_text(encoding="utf-8").splitlines())





    def test_ios_compile_timeout_covers_the_measured_cold_path(self) -> None:
        timeout = self.jobs["ios-compile-check"]["timeout-minutes"]
        self.assertEqual(
            IOS_COLD_PATH_TIMEOUT_MINUTES,
            timeout,
            "iOS Compile Check's ceiling must stay above the measured cold path (39:25 real "
            "steps + ~1 min post-job cache save, run 39634604539 attempt 1) or a healthy "
            "cold job is cancelled after every real step passes; re-measure before changing",
        )

    def test_analyze_and_test_timeout_covers_the_measured_ceiling(self) -> None:
        timeout = self.jobs["analyze-and-test"]["timeout-minutes"]
        self.assertEqual(
            ANALYZE_AND_TEST_TIMEOUT_MINUTES,
            timeout,
            "Dart Analyze & Tests' ceiling must stay above the measured path "
            "(32:48-39:26 whole job on 2026-12-02 runs 46847539169, 46850536550, "
            "46883833443 and 46948021123 attempt 2; the 40-minute cap cancelled "
            "four attempts at 40:11-40:30 after the suite had already printed "
            "'All tests passed'), or a healthy suite is reported as failed by "
            "Mobile Release Eligibility until a rerun comes in under the cap; "
            "re-measure before changing",
        )



if __name__ == "__main__":
    unittest.main()
