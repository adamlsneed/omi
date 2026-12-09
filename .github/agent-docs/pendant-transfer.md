# Pendant transfer windows (fork preservation contract)

The December 5, 2026 physical-device incident reproduced a full-ring download
aborting at the client's 30-minute deadline while Bluetooth remained connected.
Only about 15% of the requested records had reached durable phone storage. The
legacy ring frontier was not acknowledged, so subsequent attempts could repeat
already-saved audio. Raising the deadline or deleting duplicate files does not
remove that failure class.

## Behavior that upstream merges must preserve

- Request a positive, bounded number of ring records per transfer window. Keep a
  finite backlog target; concurrent new recording must not turn a drain into an
  unbounded read.
- Validate the window's begin/end sequence, declared count and reassembly before
  reporting success. Flush and index its complete audio records durably before
  issuing the existing guarded ADVANCE.
- Require a successful advance/progress result before proceeding to another
  window. Refused or ambiguous writes, missing data, failed persistence and
  inconsistent device replies must not authorize skipping records.
- Preserve account, connection-epoch, ring-identity and cancellation guards at
  asynchronous boundaries. Legacy sequence numbers are not unconditional
  cross-reconnect authority.
- Distinguish a completed window from the completed backlog. Neither the virtual
  WAL nor the UI may report all device audio transferred after only one window.
- Keep previously received files and partial-window recovery intact. Do not
  clear the pendant, edit checkpoints manually, drop duplicates or discard old
  recordings to make the queue appear empty.

Prefer an upstream equivalent when it proves these behaviors; do not retain a
fork implementation merely for its symbol names. Never resolve conflicts by
blanket-taking a version that restores an all-ring request or weakens the safety
assertions.

## Where the code stands (December 8 upstream sync)

Upstream now reads custody firmware (a ring id plus the app-ack reclaim
capability) in its own bounded windows of `ringReadWindowRecords`. Firmware
without phone-owned reclaim, including CV1 3.0.24 (caps 0, no ring id), still
got one unbounded read upstream. The fork's `_drainAnonymousWindows` in
`app/lib/services/wals/ring_storage_sync.dart` reads that snapshot in the same
bounded windows: each window must prove its READ_BEGIN start, flush durably and
take an anonymous ADVANCE, and only a fresh INFO reporting the read pointer at
exactly the acknowledged position authorizes the next window. 3.0.20/3.0.21
legacy framing keeps the single read. Upstream's
`app/test/unit/ring_windowed_sync_test.dart` pins the single caps-0 read, so that one
expectation carries a fork comment; its fakes and those of other upstream ring
suites must move INFO's read pointer on a successful ADVANCE, as the pendant
does.

## Required regression verification

In the hermetic Flutter configuration, before applying device signing inputs:

```bash
cd app
bash test.sh test/services/wals/ring_storage_window_test.dart
```

Run this named suite after every upstream merge, even when automatic changed-path
selection would omit it. A missing/renamed suite is a failing gate until the
replacement command and failure-class artifact are updated together. The suite
also participates in the normal full Flutter test discovery in Mobile App Checks;
this focused command does not replace that CI lane or adjacent capture tests.

Verify bounded multi-window completion, restart after an acknowledged window,
partial-window replay without skipping, failed durability/ACK, malformed DONE,
overwrite races, account/connection fencing and cancellation. Preserve legitimate
existing protocol/custody tests. A passing text-presence audit is not behavioral
verification.

## Physical acceptance

Preserve the recordings and install the signed update without uninstalling the
app. Observe durable audio followed by successful guarded advances and subsequent
windows starting beyond acknowledged data. Separate read-frontier movement caused
by overwrite from successful reclaim by comparing the dropped counter. Phone
upload acceptance and final cloud job completion are separate gates. Do not claim
that the entire historical backlog or Watch installation is verified from an
embedded bundle, a successful phone launch or one successful window.
