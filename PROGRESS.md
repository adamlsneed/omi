# Omi progress, 2026-12-29

## Done
- Merged #188 and installed Omi 1.0.543 build 1012 on Adam’s iPhone. Verified the running app and signed embedded Watch companion. Added CV1 switching, independent transfer and upload tracking, and on-phone matching for overlapping offline audio. Held matches remain in Local Recordings. Reduced iOS bridge calls and packet copying.
- Verified the picker with two simulated CV1s and tested independent Opus encodes. Mac Nano's local Codex and Claude configs no longer require a missing PR body file.
- Fixed CV1 STOP during queued and card-pending reads and removed a copy per Bluetooth DATA packet. Host, sanitizer and baseline checks passed. Built 3.0.26+stop2 locally without publishing or flashing it.

## In progress
- The physical CV1 trial uses the current recorder firmware. Build receipts, signed phone archive, simulator screenshots and parser timings are in /Users/adam/dev/omi-artifacts/two-recorders-20261229.

## Next
- Verify both physical CV1s on iPhone, including interrupted transfers, overlapping and distinct conversations, upload completion and sustained speed. Preserve existing phone data.
- Resume the separate December 27 sync from /Users/adam/dev/omi-artifacts/sync-20261227/OUTCOME.md.

## Blockers
- Physical two-recorder results and on-device firmware validation are outstanding. The December 27 sync has independent CI budget, signing and device blockers.
