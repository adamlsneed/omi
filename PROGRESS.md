# Omi progress, 2026-12-22

## Done
- Merged BasedHardware fcfadfea0d in fork PR #186 at d665f2fee8. All 372 preflight checks passed. Sunday updates automatically recheck inherited findings.
- Published and verified notarized desktop 0.1.24, Homebrew and Sparkle. Omi Dev runs the merged source and resumed capture. iPhone 1.0.543 (1011) installed and verified running.

## In progress
- Signed Watch 1011 is included on the phone. Adam can install it from the phone. Physical installation, recording and background Idea and Task saves remain unverified.

## Next
- Compare new upstream source with the release and device receipts in /Users/adam/dev/omi-artifacts/sync-20261222/OUTCOME.md. Use build 1012 for the next mobile update.

## Blockers
- Watch rejected direct Bluetooth verification (1035). The Mac agent dependency audit reported 17 findings, including two critical. Review the proposed major dependency upgrade separately.
