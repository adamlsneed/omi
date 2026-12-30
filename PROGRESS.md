# Omi progress, 2026-12-30

## Done
- Bounded DevKit storage retries, preserved the last accepted offset on failure, and stopped false completion after short reads. Seven worker scenarios passed with a simulated card and connected peer, including sanitizer runs.
- Fixed mobile uploads splitting into one request per file. The selector and drain ignore mobile file tokens while keeping different pendants separate. The original seven failing cases passed in the focused 63-test run.
- Merged #188 and installed iPhone build 1012. Both CV1s stay saved with one live input. Matching offline recordings stay available for review. Removed both stale Mac Nano PR body overrides.
- Merged #189 and verified 3.0.26+stop2 running on both devices. The original retained its entire pre-update queue and three samples matched. Verified 13 held recordings from the new CV1 in Omi.
- Merged #190 and verified tagged firmware discovery on iPhone build 1013. Short Bluetooth reads averaged 30.0 kB/s with the other CV1 live and 43.9 kB/s with it disconnected.

## In progress
- The last verified iPhone build is 1013. The mobile upload fix is pending device delivery. Private receipts are in /Users/adam/dev/omi-artifacts/two-recorders-20261229/cv1-delivery/.

## Next
- Verify interrupted transfers on a physical DevKit when available. No firmware was flashed.
- Include the batching fix in the next requested iPhone install and verify mobile upload grouping.
- Check normal transfer completion and matching versus distinct conversations across both devices during the wearer trial. Full original-device backup deferred at Adam's request.
- Resume the independent December 27 sync from /Users/adam/dev/omi-artifacts/sync-20261227/OUTCOME.md.

## Blockers
- Sustained transfer speed and cloud completion are unverified. The December 27 sync has independent CI budget, signing and device blockers.
