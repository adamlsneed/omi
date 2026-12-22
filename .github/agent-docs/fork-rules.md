# Fork rules (adamlsneed/omi)

This repository is a soft fork of BasedHardware/Omi that tracks upstream one way:
upstream changes are merged in regularly; nothing flows back.

- Never deploy fork-owned backends (Python, Rust, pusher, agent-proxy, GKE). The fork
  runs against BasedHardware's hosted services; `backend/` production code is pulled as an exact mirror
  and never deployed. No backend exceptions remain. Upstream workflows that deploy on push to `main` live in
  `.github/disabled-workflows/` (see its README) or are disabled in the repository's
  Actions settings.
- Push, merge, and open PRs only against `adamlsneed` remotes, never BasedHardware.
  Upstream sync is one-way: `BasedHardware/Omi` into `adamlsneed/omi`.
- GitHub Actions is off for the whole fork (repository setting, December 9, 2026, at
  Adam's request, after GitHub paused fork runs for usage scale). Nothing runs on PRs or
  pushes; the local pre-push gate is the verification of record. Do not re-enable
  Actions unless Adam asks.
- Never push directly to `main`. Land through a PR with a regular merge (never squash);
  once a change is verified, merging needs no per-change approval.
- Desktop releases are cut manually: `cd desktop/macos && ./release.sh --bump`
  (notarized build, GitHub Release on `adamlsneed/omi`, Homebrew cask bump). Merging
  `desktop/**` to `main` ships nothing by itself. Full guide: `desktop/macos/RELEASE.md`.
- `RELEASEWITHBACKEND` is unavailable in this fork.
- Adam's standing preference (October 30, 2026): do not build, deploy, debug or
  require Android verification unless he explicitly requests it. Fork mobile CI
  skips Android compilation, JVM tests and emulator acceptance, including nightly
  runs. Keep iOS and shared Flutter verification enabled.
- Upstream sync and the release that follows it: `.github/agent-docs/upstream-sync.md`.
- Building and installing the iPhone app: `.github/agent-docs/ios-install.md`.
- Redeploying Adam's local Omi Dev Mac app from `main`: `scripts/fork/redeploy-omi-dev.sh`
  (usage and rollback in its header; runs as step 8 of the upstream sync).

The pre-commit hook and CI verify backend bytes against the integrated upstream
revision using `.github/scripts/fork_policy.py`, preserving upstream formatting.
Every backend byte must match the integrated upstream revision. The November 9
sync retired the October 25 test-only exception for
`backend/tests/unit/test_edit_tools_resilience.py`: upstream now scopes its fakes
with `stub_modules` and `load_module_fresh`. The mirror regression suite rejects
both arbitrary edits and the formerly approved exception blob.

Backend tests run through `scripts/fork/backend-test-env.sh`, which preloads real
Jinja2 and registers the Watch task writer from `scripts/fork/watch-task-source.json`
when collecting the upstream task-intelligence contract tests. The additive
registration extends only `mobile_manual`; upstream inventory bytes, writer
scanning, validation and test assertions remain unchanged. Explicit-path fixture
loads are unchanged. `scripts/fork/test-backend-support.sh` runs the original
sanitization and contract tests with regressions for missing Watch registration,
unregistered writers, stale anchors and real template rendering. Local pre-push,
ratchet checks and backend unit CI use this environment. The fork module-isolation
adapter runs the unchanged upstream checker without an extra allowlist entry.
The sanitization test now uses upstream's import helper, which replaces Jinja2
unconditionally. The fork pytest collector restores the preloaded real Jinja2
after collecting that module; the combined regression suite proves original
sanitization assertions and real template rendering still pass together.

For a manual full suite:

```bash
bash scripts/fork/backend-test-env.sh
```

The logging-entrypoint and runtime-image third-party guards run unchanged against disposable snapshots with
archived deployment definitions restored locally. Its first adoption uses the
imported migration inventory when the fork base predates that
schema; subsequent runs compare with the fork base. Fixtures retain the logging
and missing-workflow rejection checks. This never enables a GitHub workflow.

Backend unit planning resolves the integrated upstream commit in its full-history
checkout and passes that commit and source HEAD to shallow test jobs. Each job
validates both hashes, fetches only that commit and restores only workflow paths
present in its tree. `scripts/fork/test_archived_workflow_restore.py` checks both
consumers and failure cases using disposable Git repositories.

The nightly calls backend test workflows even when their standalone Actions entry
is disabled. Those jobs restore archived workflow definitions only inside the
runner's disposable checkout, limited to definitions still present in the
integrated upstream revision, preserving the upstream test assertions without
publishing or enabling a deployment workflow. Backend formatting in CI uses the
same blob-pinned mirror verifier as pre-commit (`.github/scripts/fork_policy.py`).
Lifecycle baseline exemptions require exact upstream file bytes. Overdue feature
flag reviews are reported as upstream-owned warnings only while the entire
registry matches the integrated upstream revision; fork registry edits retain
the normal review deadline gate. Schema, coverage and rendered-doc checks remain
mandatory in both cases. CI fetches upstream ancestry to identify the integrated
revision rather than treating a newer upstream head as the mirror baseline.

Adam approved a one-time November 9, 2026 sync baseline in
`.github/scripts/fork_sync_acceptance.json`: one existing upstream raw-speaker
finding and 47 existing oversized-file changes. The checks report accepted debt
and require exact Git blob bytes, the specific speaker fingerprint, and exact
size endpoints. Changed or unlisted source receives the normal checks; future
upstream revisions receive no automatic acceptance. This does not remediate the
hosted speaker defect or permit backend edits/deployment. Expansion requires
explicit authorization. Regression coverage: `test_fork_sync_acceptance.py` in
`.github/scripts/`, registered for both local and CI lanes.

Adam separately approved the 73 exact feature-flag deadline-transition diagnostics
in the same snapshot manifest. Acceptance requires the pinned registry blob and
individual diagnostic text, and reports each as upstream-owned debt. Schema,
source coverage, rendered documentation, overdue-review handling, and unlisted
errors retain their existing rules. Editing registry bytes disables this acceptance.

For the December 8 sync, Adam separately approved 48 exact backend line-count
changes for base 8125373907a8ab7d68256dc648422f72cff45e97 and upstream
1d68e5b33b2e270c85b1b0aa5d4cdb128f2a437d. The manifest pins each path, blob,
and size endpoints. Other source, base or upstream revisions remain subject to
the normal gate; this changes neither the backend mirror rule nor other checks.

On December 9, 2026 Adam approved three further findings for that same sync, each
pinned in the manifest: the five upstream pipeline-lab speaker expressions (path,
blob and expression), the 17 upstream Firestore budget findings
(`december_9_firestore`: base plus every site's blob), and the app/desktop
oversized files at their final merged bytes (added to `december_8_line_count`).
The outline speaker acceptance follows its pinned base, bytes and ancestry, so fix
commits, the PR's synthetic merge and the main push qualify while later syncs do not.

The December 22 integration uses fork base 1137b791b8 and BasedHardware
fcfadfea0d. Adam approved the enumerated file growth, simulator speaker
expression, three export collection expressions and 85 flag review diagnostics in the
`december_22_sync` inventory. The two new client files were split to meet
the normal limit. New Firestore retention and PostHog keep-list rules use
their upstream adoption parents for exact imported registries. The flag
admission baseline uses its original upstream seed. Local edits and later
integrations retain normal comparisons. The new storage and backend test
checks compare from the first upstream main merges that introduced them.
The eight remaining test diagnostics reproduce on the upstream checkout.
Report them only for this exact mirror, checker, test blobs and diagnostics.
The original checker runs unchanged.

## Standing sync approval from December 22, 2026

For each future sync, automatically inventory inherited file growth on the
backend and existing clients, raw speaker expressions, Firestore collection
findings and flag rollout, admission, deadline or owner backlog diagnostics.
Adam authorizes fresh entries for those findings without further prompts.
Verify provenance against the frozen BasedHardware commit, bind the fork
base, upstream SHA, exact file blobs and diagnostics or size endpoints, and
run the checks and rejection tests. Keep the backend byte-identical. For a
merged client file, confirm the increase came from upstream and pin the
final merged bytes. Repair fork regressions. Never carry pins to other bytes
or change hosted flags. Other policies and release checks still apply.
