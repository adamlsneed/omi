# Omi progress, 2026-12-29

## Done
- Merged #188 and installed iPhone build 1012. Both CV1s stay saved with one live input. Matching offline recordings stay available for review. Removed both stale Mac Nano PR body overrides.
- Merged #189 and verified 3.0.26+stop2 running on both devices. The original retained its entire pre-update queue and three samples matched. Verified 13 held recordings from the new CV1 in Omi.
- Reproduced the app rejecting tagged revisions and fixed storage discovery and legacy protections. Short Bluetooth reads averaged 30.0 kB/s with the other CV1 live and 43.9 kB/s with it disconnected.

## In progress
- Verify the storage fix on iPhone with the original CV1 selected. Private receipts are in /Users/adam/dev/omi-artifacts/two-recorders-20261229/cv1-delivery/.

## Next
- Check normal transfer completion and matching versus distinct conversations across both devices during the wearer trial. Full original-device backup deferred at Adam's request.
- Resume the independent December 27 sync from /Users/adam/dev/omi-artifacts/sync-20261227/OUTCOME.md.

## Blockers
- Sustained transfer speed and cloud completion are unverified. The December 27 sync has independent CI budget, signing and device blockers.
