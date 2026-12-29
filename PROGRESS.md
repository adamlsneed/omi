# Omi progress, 2026-12-29

## Done
- Added CV1 switching, independent transfer and upload tracking, and on-phone matching for overlapping offline audio. Held matches remain in Local Recordings. Reduced iOS bridge calls and packet copying.
- Verified the picker with two simulated CV1s and tested independent Opus encodes. Mac Nano's local Codex and Claude configs no longer require a missing PR body file.

## In progress
- Changes are on codex/two-recorders, separate from the unfinished upstream sync in .worktrees/sync-20261227. Simulator screenshots and parser timings are in /Users/adam/dev/omi-artifacts/two-recorders-20261229.

## Next
- Verify both physical CV1s on iPhone, including interrupted transfers, overlapping and distinct conversations, upload completion and sustained speed. Preserve existing phone data.
- Resume the separate December 27 sync from /Users/adam/dev/omi-artifacts/sync-20261227/OUTCOME.md.

## Blockers
- No physical two-recorder test or phone rollout yet. The December 27 sync has independent CI budget, signing and device blockers.
