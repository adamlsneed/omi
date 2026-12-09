// Corroborates a persisted ring file against positioned device reads.
// Fences pending transport commands before custody promotion.

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:omi/services/devices/connectors/device_connection.dart';
import 'package:omi/services/devices/ring_protocol.dart';
import 'package:omi/services/wals/ring_drain_policy.dart';
import 'package:omi/services/wals/wal_frame_encoder.dart';

final Expando<Map<int, Object>> _pendingCommands = Expando<Map<int, Object>>();

bool corroborationCommandPending(DeviceConnection device, int epoch) => _pendingCommands[device]?[epoch] != null;

/// Read-only corroboration, never permission on its own to advance or update an index.
/// The caller owns the reader; call only after the previous command has settled and its listener is detached.
Future<bool> verifyPrewrittenRingFile(
    {required DeviceConnection device,
    required int epoch,
    required int ringId,
    required int start,
    required List<int> frameCounts,
    required File file,
    required String expectedSha256,
    required bool Function() current,
    required RingInfo snapshot}) async {
  if (start < 0 ||
      frameCounts.isEmpty ||
      frameCounts.length > 4096 ||
      frameCounts.any((n) => n < 0 || n > RingProtocol.recordSize) ||
      snapshot.ringId != ringId ||
      snapshot.packetSize != RingProtocol.recordSize ||
      start < snapshot.readSeq ||
      start + frameCounts.length > snapshot.writeSeq ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha256)) return false;
  final counts = List<int>.unmodifiable(frameCounts);
  bool live() =>
      current() && device.ringCustodyEpoch == epoch && (device.ringEffectiveCaps & RingProtocol.capAppAckReclaim) != 0;
  Future<bool> unchangedRing() async {
    if (!live()) return false;
    final now = await device.getRingInfo();
    return live() &&
        now != null &&
        now.ringId == ringId &&
        now.readSeq == snapshot.readSeq &&
        now.writeSeq >= snapshot.writeSeq &&
        now.droppedPackets == snapshot.droppedPackets &&
        now.packetSize == snapshot.packetSize;
  }

  RandomAccessFile? reader;
  try {
    if (!await unchangedRing() ||
        !live() ||
        (await sha256.bind(file.openRead()).first).toString() != expectedSha256 ||
        !live()) return false;
    reader = await file.open(mode: FileMode.read);
    for (var i = 0; i < counts.length; i++) {
      if (!live()) return false;
      final seq = start + i;
      final record = await _readOne(device, seq, live);
      if (!live() || record == null) return false;
      final frames = decodeCustodyRingAudio(record.sublist(RingProtocol.timestampBytes), reservedLastByte: true);
      if (frames.length != counts[i]) return false;
      final source = encodeWalFrames(frames);
      final saved = await reader.read(source.length);
      if (!live() || saved.length != source.length) return false;
      for (var k = 0; k < source.length; k++) {
        if (source[k] != saved[k]) return false;
      }
    }
    if ((await reader.read(1)).isNotEmpty || !live() || !await unchangedRing()) return false;
    return (await sha256.bind(file.openRead()).first).toString() == expectedSha256 && live();
  } catch (_) {
    return false;
  } finally {
    await reader?.close();
  }
}

Future<List<int>?> _readOne(DeviceConnection device, int seq, bool Function() live) async {
  final epoch = device.ringCustodyEpoch;
  final fences = _pendingCommands[device] ??= <int, Object>{};
  if (!live() || fences.containsKey(epoch)) return null;
  final token = Object();
  fences[epoch] = token;
  void release() {
    if (identical(fences[epoch], token)) fences.remove(epoch);
  }

  final reply = Completer<List<int>?>();
  bool retired = false, issued = false, began = false, success = false;
  bool currentRead() => !retired && live() && device.ringCustodyEpoch == epoch;
  void fail() {
    if (!reply.isCompleted) reply.complete(null);
  }

  final bytes = <int>[];
  StreamSubscription? sub;
  Future<bool>? command;
  Future<void> cleanUp() async {
    try {
      await sub?.cancel();
      // A timeout ends the caller, not the native write. No replacement reader
      // may share this epoch before the command and its cleanup really settle.
      final pending = command;
      if (pending != null && !success) {
        try {
          await pending;
        } catch (_) {/* the command may have reached the radio */}
        if (device.ringCustodyEpoch == epoch && !await device.stopStorageSync()) return;
      }
      release();
    } catch (_) {/* Unknown STOP or listener state: require a new connection epoch. */}
  }

  try {
    sub = await device.getBleStorageBytesListener(onStorageBytesReceived: (packet) {
      if (reply.isCompleted || packet.isEmpty || !issued) return;
      if (!currentRead()) {
        fail();
        return;
      }
      final op = packet.first;
      if (op == RingProtocol.notifyReadBegin) {
        final hdr = RingProtocol.parseReadBeginNotification(packet);
        if (began || hdr == null || hdr.transferStartSeq != seq || hdr.packetCount != 1) {
          fail();
          return;
        }
        began = true;
      } else if (op == RingProtocol.notifyData) {
        if (!began || bytes.length + packet.length - 1 > RingProtocol.recordSize) {
          fail();
          return;
        }
        bytes.addAll(packet.skip(1));
      } else if (op == RingProtocol.notifyDone) {
        final end = RingProtocol.parseDoneNotification(packet);
        if (!began || bytes.length != RingProtocol.recordSize || end == null || !end.isOk || end.nextSeq != seq + 1) {
          fail();
          return;
        }
        reply.complete(List<int>.unmodifiable(bytes));
      }
    });
    if (sub == null || !live()) return null;
    sub.onDone(fail);
    sub.onError((Object e, StackTrace s) {
      fail();
    });
    if (!currentRead()) return null;
    issued = true;
    command = Future.sync(() => device.readRingFromSeq(seq, packetCount: 1, canStart: currentRead));
    final accepted = await command.timeout(const Duration(seconds: 15));
    if (!accepted || !currentRead()) return null;
    final result = await reply.future.timeout(const Duration(seconds: 15), onTimeout: () => null);
    success = result != null && currentRead();
    return success ? result : null;
  } on TimeoutException {
    return null;
  } finally {
    retired = true;
    fail();
    final cleanup = cleanUp();
    // Never charge a second deadline to a timed-out write. Successful reads
    // detach before the next record; failed ones retain sole cleanup ownership.
    if (success || !issued) await cleanup;
  }
}
