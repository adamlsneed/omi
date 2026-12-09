"""Run the actual fork workflow shell with only disposable local Git remotes."""

from pathlib import Path
import os, subprocess, tempfile, unittest, shutil
import yaml

ROOT = Path(__file__).resolve().parents[2]
WF = Path(".github/workflows/backend-unit-tests.yml")
RESTORE = "Restore archived contracts in disposable fork runner checkout"


class ForkRestoreTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = Path(self.tmp.name)
        self.up = self.d / "up"
        self.fork = self.d / "fork"
        self.job = self.d / "job"
        self.out = self.d / "outputs"
        self.env = {
            "PATH": os.environ["PATH"],
            "HOME": str(self.d),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_ALLOW_PROTOCOL": "file",
            "GIT_TERMINAL_PROMPT": "0",
            "GITHUB_OUTPUT": str(self.out),
            "PYTHONDONTWRITEBYTECODE": "1",
            "GIT_CONFIG_COUNT": "3",
            "GIT_CONFIG_KEY_0": "url." + self.up.as_uri() + ".insteadOf",
            "GIT_CONFIG_VALUE_0": "https://github.com/BasedHardware/omi.git",
            "GIT_CONFIG_KEY_1": "user.name",
            "GIT_CONFIG_VALUE_1": "Test",
            "GIT_CONFIG_KEY_2": "user.email",
            "GIT_CONFIG_VALUE_2": "test@invalid",
        }
        self.git(self.d, "init", "-q", "-b", "main", str(self.up))
        active = self.up / ".github/workflows"
        active.mkdir(parents=True)
        (active / "keep.yml").write_text("upstream contract\n")
        self.commit(self.up)
        self.base = self.git(self.up, "rev-parse", "HEAD")
        self.git(self.d, "clone", "-q", self.up.as_uri(), str(self.fork))
        archived = self.fork / ".github/disabled-workflows"
        archived.mkdir()
        (self.fork / ".github/workflows/keep.yml").rename(archived / "keep.yml")
        (archived / "retired.yml").write_text("must remain archived\n")
        guard = Path("scripts/fork/check-logging-entrypoints.py")
        (self.fork / guard).parent.mkdir(parents=True)
        shutil.copyfile(ROOT / guard, self.fork / guard)
        self.commit(self.fork)
        self.git(
            self.d, "clone", "-q", "--depth", "1", self.fork.as_uri(), str(self.job)
        )
        self.head = self.git(self.job, "rev-parse", "HEAD")
        self.assertEqual(
            self.git(self.job, "rev-parse", "--is-shallow-repository"), "true"
        )
        doc = yaml.load((ROOT / WF).read_text(), Loader=yaml.BaseLoader)
        self.jobs = doc["jobs"]
        self.tier = self.jobs["ci-tier"]
        self.planner = next(
            s for s in self.tier["steps"] if s.get("id") == "fork-upstream"
        )

    def git(self, wd, *args):
        return subprocess.check_output(
            ["git", *args], cwd=wd, env=self.env, text=True, stderr=subprocess.PIPE
        ).strip()

    def commit(self, wd):
        self.git(wd, "add", ".")
        self.git(wd, "commit", "-qm", "fixture")

    def runstep(self, cmd, wd, **extra):
        return subprocess.run(
            ["bash", "-ec", cmd],
            cwd=wd,
            env=self.env | extra,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=20,
        )

    def plan(self):
        proc = self.runstep(self.planner["run"], self.fork)
        self.assertEqual(proc.returncode, 0, proc.stdout)
        pairs = dict(line.split("=", 1) for line in self.out.read_text().splitlines())
        self.assertEqual(pairs, {"base": self.base, "head": self.head})
        return {"FORK_UPSTREAM_BASE": pairs["base"], "FORK_SOURCE_HEAD": pairs["head"]}

    def restore(self, job, params):
        step = next(s for s in self.jobs[job]["steps"] if s.get("name") == RESTORE)
        self.assertEqual(
            step["env"],
            {
                "FORK_UPSTREAM_BASE": "${{ needs.ci-tier.outputs.fork_upstream_base }}",
                "FORK_SOURCE_HEAD": "${{ needs.ci-tier.outputs.fork_source_head }}",
            },
        )
        return self.runstep(step["run"], self.job, **params)

    def test_both_consumers_restore_exact_base_even_if_upstream_changes(self):
        params = self.plan()
        (self.up / ".github/workflows/retired.yml").write_text("newer")
        (self.up / ".github/workflows/keep.yml").unlink()
        self.commit(self.up)
        for job in ("backend-unit-shard", "backend-unit-guardrails"):
            path = self.job / ".github/workflows/keep.yml"
            result = self.restore(job, params)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertEqual(path.read_text(), "upstream contract\n")
            self.assertFalse((path.parent / "retired.yml").exists())
            path.unlink()

    def test_missing_malformed_wrong_head_or_unknown_object_fails_closed(self):
        params = self.plan()
        for key, value in [
            ("FORK_UPSTREAM_BASE", ""),
            ("FORK_UPSTREAM_BASE", "not-a-sha"),
            ("FORK_UPSTREAM_BASE", "0" * 40),
            ("FORK_SOURCE_HEAD", self.base),
            ("FORK_SOURCE_HEAD", ""),
        ]:
            for job in ("backend-unit-shard", "backend-unit-guardrails"):
                with self.subTest(job=job, key=key, value=value):
                    result = self.restore(job, params | {key: value})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse((self.job / ".github/workflows/keep.yml").exists())

    def test_empty_authoritative_tree_fails_closed(self):
        params = self.plan()
        (self.up / ".github/workflows/keep.yml").unlink()
        self.commit(self.up)
        empty = self.git(self.up, "rev-parse", "HEAD")
        result = self.restore(
            "backend-unit-shard", params | {"FORK_UPSTREAM_BASE": empty}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("inventory is empty", result.stdout)

    def test_planner_rejects_unrelated_history(self):
        self.git(self.up, "checkout", "--orphan", "unrelated")
        self.git(self.up, "commit", "-qm", "unrelated")
        self.git(self.up, "branch", "-M", "main")
        result = self.runstep(self.planner["run"], self.fork)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.out.exists())


if __name__ == "__main__":
    unittest.main()
