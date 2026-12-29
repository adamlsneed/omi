import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/utils/debug_log_manager.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/models/sync_state.dart';
import 'package:omi/services/devices/connectors/device_connection.dart';
import 'package:omi/services/devices/ring_protocol.dart';
import 'package:omi/services/wals/pendant_ring_custody.dart';
import 'package:omi/services/wals/ring_storage_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';

// Exercise the production parser, file flush and WAL registration transaction.
// No transport, credentials, hosted API, or device participates in this suite.
class _Listener implements IWalSyncListener {
  @override
  void onWalUpdated() {}
  @override
  void onWalSynced(Wal wal, {ServerConversation? conversation}) {}
}

class _Progress implements IWalSyncProgressListener {
  final values = <double>[];

  @override
  void onWalSyncedProgress(double percentage,
      {double? speedKBps,
      SyncPhase? phase,
      int? currentFile,
      int? totalFiles,
      int? uploadedBytes,
      int? totalBytesToUpload}) {
    values.add(percentage);
  }
}

// Timers are virtual, while actual file flushes still complete on the real I/O
// event loop. Do not advance virtual time while waiting for those writes.
Future<void> _pumpIo(FakeAsync clock, bool Function() settled) async {
  final deadline = Stopwatch()..start();
  while (deadline.elapsed < const Duration(seconds: 15)) {
    clock.flushMicrotasks();
    clock.elapse(Duration.zero);
    if (settled()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  throw StateError('Virtual-clock transfer did not settle its real file I/O');
}

class _Local implements LocalWalSync {
  @override
  int sessionGeneration = 1;
  bool failIndex = false;
  bool admit = true;
  bool durable = true;
  Future<void> Function()? onIndex;
  Future<void> Function()? onProof;
  final added = <Wal>[];

  @override
  Future<bool> ensureStorageAdmission({required int bytes, required int admittedGeneration}) async =>
      admit && admittedGeneration == sessionGeneration;
  @override
  void releaseStorageAdmission(int bytes) {}
  @override
  Future<void> addExternalWal(Wal wal, {required int admittedGeneration}) async {
    await onIndex?.call();
    if (failIndex || admittedGeneration != sessionGeneration) throw StateError('index refused');
    added.add(wal);
  }

  @override
  Future<bool> hasDurableWal(Wal wal, {required int admittedGeneration}) async {
    await onProof?.call();
    return durable && added.contains(wal) && admittedGeneration == sessionGeneration;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Card implements DeviceConnection {
  _Card({this.readSeq = 5, required this.writeSeq, this.caps = 0});
  int readSeq;
  int writeSeq;
  int dropped = 0;
  int caps;
  int epoch = 1;
  int infoCalls = 0;
  int stops = 0;
  int? ack = RingProtocol.ackOk;
  bool applyAdvance = true;
  Future<void> Function(int)? beforeInfo;
  Future<void> Function(int)? beforeAck;
  Future<void> Function(int, int)? onRead;
  final requests = <({int start, int? count})>[];
  final advances = <int>[];
  final advanceIds = <int?>[];
  final streams = <StreamController<List<int>>>[];
  void Function(List<int>)? receive;

  RingInfo get info => RingInfo(
        readSeq: readSeq,
        writeSeq: writeSeq,
        capacityPackets: 20000,
        droppedPackets: dropped,
        packetSize: 444,
        advertisedCaps: caps,
        contractVersion: caps == 0 ? 0 : 1,
        ringId: caps == 0 ? null : 42,
      );
  @override
  Future<RingInfo?> getRingInfo() async {
    await beforeInfo?.call(++infoCalls);
    return info;
  }

  @override
  Future<RingStatus?> getRingStatus() async =>
      RingStatus(usedBytes: 0, unreadPackets: writeSeq - readSeq, freeBytes: 0, rtcValid: 1);
  @override
  Future<void> get ringCustodyReady => Future.value();
  @override
  int get ringCustodyEpoch => epoch;
  @override
  int get ringEffectiveCaps => caps;
  @override
  RingInfo? get lastRingInfo => info;
  @override
  bool get ringLivePersistEnabled => false;
  @override
  Future<bool> stopStorageSync() async {
    stops++;
    return true;
  }

  @override
  Future<StreamSubscription?> getBleStorageBytesListener({
    required void Function(List<int>) onStorageBytesReceived,
  }) async {
    receive = onStorageBytesReceived;
    final stream = StreamController<List<int>>.broadcast();
    streams.add(stream);
    return stream.stream.listen((_) {});
  }

  @override
  Future<bool> readRingFromSeq(int startSeq, {int? packetCount, bool Function()? canStart}) async {
    if (canStart?.call() == false) return false;
    requests.add((start: startSeq, count: packetCount));
    final count = packetCount ?? writeSeq - startSeq;
    if (onRead != null) {
      await onRead!(startSeq, count);
    } else {
      await deliver(startSeq, count);
    }
    return true;
  }

  Future<void> deliver(int start, int count, {bool done = true, int? delivered}) async {
    receive!(_begin(start, count));
    for (var i = 0; i < (delivered ?? count); i++) {
      receive!(_record(start + i));
    }
    // Let all accepted notifications pass through the real serialization queue.
    await Future<void>.delayed(Duration.zero);
    if (done) receive!(_done(start + count));
  }

  @override
  Future<RingCommandAck?> advanceRingCustody(int newReadSeq,
      {required int expectedEpoch, required int? expectedRingId}) async {
    advances.add(newReadSeq);
    advanceIds.add(expectedRingId);
    await beforeAck?.call(newReadSeq);
    if (applyAdvance && ack == RingProtocol.ackOk) readSeq = newReadSeq;
    return ack == null ? null : RingCommandAck(status: ack!);
  }

  Future<void> close() async {
    for (final stream in streams) {
      await stream.close();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<int> _begin(int seq, int count) => (ByteData(13)
      ..setUint8(0, RingProtocol.notifyReadBegin)
      ..setUint64(1, seq, Endian.big)
      ..setUint32(9, count, Endian.big))
    .buffer
    .asUint8List();
List<int> _done(int seq) => (ByteData(10)
      ..setUint8(0, RingProtocol.notifyDone)
      ..setUint64(2, seq, Endian.big))
    .buffer
    .asUint8List();
List<int> _record(int seq) => [
      RingProtocol.notifyData,
      ...(ByteData(4)..setUint32(0, 1700000000 + seq ~/ 50, Endian.big)).buffer.asUint8List(),
      2,
      seq & 255,
      (seq >> 8) & 255,
      ...List.filled(437, 0),
    ];

const _w = ringReadWindowRecords;
const _end = 5 + _w;
const _last = _end + 3;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _Local local;
  late _Card card;
  late Wal wal;
  late RingStorageSyncImpl sync;
  late PendantRingCustody custody;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ring_windows_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => directory.path);
    local = _Local();
    card = _Card(readSeq: 5, writeSeq: 5 + _w + 3, caps: 0);
    wal = Wal(
        timerStart: 1000,
        codec: BleAudioCodec.opus,
        seconds: 82,
        status: WalStatus.miss,
        storage: WalStorage.sdcard,
        device: 'fixture',
        storageTotalBytes: (_w + 3) * 444);
    custody = PendantRingCustody(walValidator: (ref) async {
      final path = await Wal.getFilePath(ref.fileName);
      return path != null && await File(path).exists() && await File(path).length() == ref.bytes;
    });
    sync = RingStorageSyncImpl(_Listener())
      ..testConnection = card
      ..testCustody = custody
      ..setLocalSync(local)
      ..setDevice(BtDevice(id: 'fixture', name: 'Fixture', type: DeviceType.omi, rssi: -40))
      // A device change resets the WAL list, so seed it afterwards.
      ..testWals = [wal];
  });
  tearDown(() async {
    await sync.stop();
    await card.close();
    await custody.flush();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    await directory.delete(recursive: true);
  });

  test('switch during read admission cannot transfer B into A or advance either recorder', () async {
    card.writeSeq = 8;
    final transfer = sync.syncAll();
    sync.setDevice(BtDevice(id: 'second', name: 'Fixture', type: DeviceType.omi, rssi: -40));
    await transfer;
    expect(card.requests, isEmpty);
    expect(card.advances, isEmpty);
    expect(local.added, isEmpty);
    expect(wal.status, WalStatus.miss);
  });

  test('two same-model recorders keep identical timestamps and sequence ranges separate', () async {
    card.writeSeq = 8;
    await sync.syncWal(wal: wal);
    final second = _Card(writeSeq: 8);
    addTearDown(second.close);
    sync
      ..setDevice(BtDevice(id: 'second', name: 'Fixture', type: DeviceType.omi, rssi: -40))
      ..testConnection = second;
    await expectLater(sync.syncWal(wal: wal), throwsStateError);
    expect(second.requests, isEmpty);
    final other = Wal(
        timerStart: wal.timerStart,
        codec: wal.codec,
        seconds: wal.seconds,
        status: WalStatus.miss,
        storage: WalStorage.sdcard,
        device: 'second');
    await sync.syncWal(wal: other);
    expect(card.advances, [8]);
    expect(second.advances, [8]);
    expect(local.added.map((w) => w.device), ['fixture', 'second']);
    expect(local.added.first.timerStart, local.added.last.timerStart);
    expect(local.added.first.filePath, isNot(local.added.last.filePath));
    expect(local.added.first.id, isNot(local.added.last.id));
  });

  test('never requests an unbounded READ; drains every bounded window before marking the whole WAL synced', () async {
    final statusesAtAck = <WalStatus>[];
    card.beforeAck = (_) async {
      statusesAtAck.add(wal.status);
    };
    await sync.syncWal(wal: wal);
    expect(card.requests, [(start: 5, count: _w), (start: _end, count: 3)]);
    expect(card.advances, [_end, _last]);
    expect(statusesAtAck, everyElement(WalStatus.miss));
    expect(local.added.fold<int>(0, (n, w) => n + w.totalFrames), _w + 3);
    expect(wal.status, WalStatus.synced);
    expect(card.readSeq, _last);
  });

  test('syncAll also waits for the whole initial snapshot; new writes are not chased', () async {
    card.beforeAck = (_) async {
      card.writeSeq += 7;
    };
    await sync.syncAll();
    expect(card.requests, [(start: 5, count: _w), (start: _end, count: 3)]);
    expect(wal.status, WalStatus.synced);
    expect(card.readSeq, _last);
    expect(card.writeSeq, greaterThan(card.readSeq));
  });

  test('syncAll never publishes completed download after the next window disconnects', () async {
    final progress = _Progress();
    card.onRead = (start, count) async {
      if (card.requests.length == 2) {
        await card.streams.last.close();
      } else {
        await card.deliver(start, count);
      }
    };
    await sync.syncAll(progress: progress);
    expect(wal.status, WalStatus.miss);
    expect(card.advances, [_end]);
    expect(card.requests, hasLength(2));
    expect(progress.values, isNot(contains(1.0)));
    expect(local.added.fold<int>(0, (n, w) => n + w.totalFrames), _w);
  });

  test('full receive progress stays below completion until durable proof and frontier confirmation', () async {
    card.writeSeq = 7;
    final progress = _Progress();
    final proofEntered = Completer<void>();
    final releaseProof = Completer<void>();
    local.onProof = () async {
      if (!proofEntered.isCompleted) proofEntered.complete();
      await releaseProof.future;
    };
    Timer? delivery;
    card.onRead = (start, count) async {
      delivery = Timer(const Duration(milliseconds: 250), () {
        unawaited(card.deliver(start, count));
      });
    };
    final transfer = sync.syncAll(progress: progress);
    try {
      await proofEntered.future.timeout(const Duration(seconds: 10));
      expect(progress.values, isNotEmpty);
      expect(progress.values, isNot(contains(1.0)));
      expect(card.advances, isEmpty);
      releaseProof.complete();
      await transfer;
      expect(progress.values.last, 1.0);
      expect(card.advances, [7]);
      expect(wal.status, WalStatus.synced);
    } finally {
      if (!releaseProof.isCompleted) releaseProof.complete();
      await transfer;
      delivery?.cancel();
    }
  });

  test('window deadlines reset across a drain longer than thirty virtual minutes', () async {
    final clock = FakeAsync();
    const windows = 17;
    card.writeSeq = card.readSeq + windows * ringReadWindowRecords;
    final timers = <Timer>[];
    card.onRead = (start, count) async {
      // Return the command immediately, just like the real transport. DATA
      // arrives later, after production has installed its completion deadline.
      card.receive!(_begin(start, count));
      card.receive!(_record(start));
      var sent = 1;
      timers.add(Timer.periodic(const Duration(seconds: 10), (timer) {
        final end = timer.tick == 11 ? count : (count * timer.tick ~/ 11);
        while (sent < end) {
          card.receive!(_record(start + sent++));
        }
        if (sent == count) {
          timer.cancel();
          card.receive!(_done(start + count));
        }
      }));
    };
    Object? failure;
    var finished = false;
    clock.run((_) {
      sync.syncWal(wal: wal).then<void>((_) {
        finished = true;
      }, onError: (Object e) {
        failure = e;
        finished = true;
      });
    });
    try {
      for (var window = 0; window < windows; window++) {
        await _pumpIo(clock, () => finished || card.requests.length == window + 1);
        expect(failure, isNull);
        expect(finished, isFalse);
        for (var tick = 0; tick < 11; tick++) {
          clock.elapse(const Duration(seconds: 10));
          await _pumpIo(clock, () => clock.microtaskCount == 0);
        }
        await _pumpIo(clock, () => finished || card.advances.length == window + 1);
        expect(failure, isNull);
      }
      await _pumpIo(clock, () => finished);
      expect(clock.elapsed, greaterThan(const Duration(minutes: 30)));
      expect(failure, isNull);
      expect(card.requests, hasLength(windows));
      expect(card.advances, hasLength(windows));
      expect(wal.status, WalStatus.synced);
    } finally {
      for (final timer in timers) {
        timer.cancel();
      }
    }
  });

  test('DATA silence ends a bounded window without ADVANCE; partial files survive fresh-INFO retry', () async {
    final clock = FakeAsync();
    card.writeSeq = card.readSeq + ringReadWindowRecords;
    Timer? data;
    card.onRead = (start, count) async {
      card.receive!(_begin(start, count));
      var sent = 0;
      data = Timer.periodic(const Duration(seconds: 1), (timer) {
        card.receive!(_record(start + sent++));
        // The pendant goes quiet partway through the window.
        if (sent == 120) timer.cancel();
      });
    };
    Object? failure;
    var finished = false;
    clock.run((_) {
      sync.syncWal(wal: wal).then<void>((_) {
        finished = true;
      }, onError: (Object e) {
        failure = e;
        finished = true;
      });
    });
    try {
      await _pumpIo(clock, () => card.requests.isNotEmpty);
      clock.elapse(const Duration(seconds: 120));
      await _pumpIo(clock, () => clock.microtaskCount == 0);
      expect(finished, isFalse, reason: 'steady DATA keeps the bounded window open');
      clock.elapse(const Duration(seconds: 16));
      await _pumpIo(clock, () => finished);
      expect(failure, isNotNull);
      expect(card.stops, greaterThan(0));
      expect(card.advances, isEmpty);
      expect(wal.status, WalStatus.miss);
      expect(local.added, isNotEmpty);
      final original = File((await Wal.getFilePath(local.added.first.filePath))!);
      final bytes = await original.readAsBytes();
      data?.cancel();
      card.onRead = null;
      card.epoch++;
      await sync.syncWal(wal: wal);
      expect(card.requests.map((r) => r.start), [5, 5]);
      expect(card.advances, [5 + ringReadWindowRecords]);
      expect(await original.readAsBytes(), bytes);
      expect(wal.status, WalStatus.synced);
    } finally {
      data?.cancel();
    }
  });

  test('disconnect after an acknowledged window resumes from device INFO, not the old start', () async {
    card.onRead = (start, count) async {
      if (card.requests.length == 2) {
        await card.streams.last.close();
      } else {
        await card.deliver(start, count);
      }
    };
    await expectLater(sync.syncWal(wal: wal), throwsException);
    expect(card.advances, [_end]);
    expect(wal.status, WalStatus.miss);
    card.epoch++;
    card.onRead = null;
    await sync.syncWal(wal: wal);
    expect(card.requests.map((r) => r.start), [5, _end, _end]);
    expect(local.added.fold<int>(0, (n, w) => n + w.totalFrames), _w + 3);
    expect(wal.status, WalStatus.synced);
  });

  test('partial window retry preserves files and rereads unacknowledged records without skipping', () async {
    card.writeSeq = 8;
    card.onRead = (start, count) async {
      await card.deliver(start, count, delivered: 2, done: false);
      await card.streams.last.close();
    };
    await expectLater(sync.syncWal(wal: wal), throwsException);
    expect(card.advances, isEmpty);
    expect(local.added.single.totalFrames, 2);
    final original = File((await Wal.getFilePath(local.added.single.filePath))!);
    final bytes = await original.readAsBytes();
    card.epoch++;
    card.onRead = null;
    await sync.syncWal(wal: wal);
    expect(card.requests.map((r) => r.start), [5, 5]);
    expect(card.advances, [8]);
    expect(await original.readAsBytes(), bytes);
    expect(local.added.fold<int>(0, (n, w) => n + w.totalFrames), 5);
  });

  for (final failure in ['admission', 'index', 'proof']) {
    test('$failure failure never ADVANCEs even after a clean bounded DONE', () async {
      card.writeSeq = 7;
      local.admit = failure != 'admission';
      local.failIndex = failure == 'index';
      local.durable = failure != 'proof';
      await expectLater(sync.syncWal(wal: wal), throwsException);
      expect(card.advances, isEmpty);
      expect(wal.status, WalStatus.miss);
      expect(card.readSeq, 5);
    });
  }

  for (final ack in <int?>[RingProtocol.ackInvalidCommand, null]) {
    test('failed or timed-out ACK ($ack) stops after one window, not whole-WAL success', () async {
      card.ack = ack;
      await expectLater(sync.syncWal(wal: wal), throwsException);
      expect(card.requests, hasLength(1));
      expect(wal.status, WalStatus.miss);
      expect(card.readSeq, 5);
    });
  }

  for (final fault in [
    'missing_begin',
    'begin_count',
    'begin_start',
    'truncated_begin',
    'done_frontier',
    'short_done',
    'partial_record',
    'extra_record',
    'zero_progress'
  ]) {
    test('$fault fails closed with no ADVANCE', () async {
      card.writeSeq = 7;
      card.onRead = (start, count) async {
        if (fault == 'truncated_begin') {
          card.receive!([RingProtocol.notifyReadBegin]);
        } else if (fault != 'missing_begin') {
          card.receive!(_begin(
              fault == 'begin_start' ? start + 1 : start,
              fault == 'begin_count'
                  ? count + 1
                  : fault == 'zero_progress'
                      ? 0
                      : count));
        }
        if (fault != 'zero_progress') {
          card.receive!(_record(start));
          card.receive!(_record(start + 1));
        }
        if (fault == 'extra_record') card.receive!(_record(start + 2));
        if (fault == 'partial_record') card.receive!([RingProtocol.notifyData, 1, 2, 3]);
        card.receive!(fault == 'short_done'
            ? [RingProtocol.notifyDone]
            : _done(fault == 'done_frontier'
                ? start + 1
                : fault == 'zero_progress'
                    ? start
                    : start + count));
      };
      await expectLater(sync.syncWal(wal: wal), throwsException);
      expect(card.advances, isEmpty);
      expect(wal.status, WalStatus.miss);
    });
  }

  test('ACK success without forward progress in fresh INFO does not loop or mark complete', () async {
    card.applyAdvance = false;
    await expectLater(sync.syncWal(wal: wal), throwsException);
    expect(card.requests, hasLength(1));
    expect(card.advances, [_end]);
    expect(wal.status, WalStatus.miss);
  });

  test('overwrite between windows stops at the last proven frontier without skipping the gap', () async {
    card.beforeInfo = (call) async {
      if (card.advances.isNotEmpty) {
        card.readSeq = _end + 1;
        card.dropped++;
      }
    };
    await expectLater(sync.syncWal(wal: wal), throwsException);
    expect(card.requests, hasLength(1));
    expect(card.advances, [_end]);
    expect(wal.status, WalStatus.miss);
  });

  test('overwrite racing READ clamps BEGIN: no release of unproven records', () async {
    card.onRead = (start, count) async {
      card.readSeq = start + 1;
      await card.deliver(start + 1, count - 1);
    };
    await expectLater(sync.syncWal(wal: wal), throwsException);
    expect(card.advances, isEmpty);
    expect(wal.status, WalStatus.miss);
  });

  for (final boundary in ['info', 'index', 'proof', 'ack', 'recheck']) {
    for (final invalidation in ['epoch', 'account', 'cancel']) {
      test('$invalidation across $boundary await cannot continue or complete the snapshot', () async {
        card.writeSeq = 7;
        void invalidate() {
          if (invalidation == 'epoch') card.epoch++;
          if (invalidation == 'account') local.sessionGeneration++;
          if (invalidation == 'cancel') sync.cancelSync();
        }

        if (boundary == 'info' || boundary == 'recheck') {
          card.beforeInfo = (call) async {
            if (call == (boundary == 'info' ? 1 : 2)) invalidate();
          };
        } else if (boundary == 'index') {
          local.onIndex = () async {
            invalidate();
          };
        } else if (boundary == 'proof') {
          local.onProof = () async {
            invalidate();
          };
        } else {
          card.beforeAck = (_) async {
            invalidate();
          };
        }
        await expectLater(sync.syncWal(wal: wal), throwsException);
        expect(wal.status, WalStatus.miss);
        if (boundary != 'ack' && boundary != 'recheck') expect(card.advances, isEmpty);
        expect(card.requests.length, lessThanOrEqualTo(1));
      });
    }
  }

  test('modern custody still uses ring-scoped advances through all windows', () async {
    card.caps = RingProtocol.capMaskV1;
    await sync.syncWal(wal: wal);
    expect(card.requests, [(start: 5, count: _w), (start: _end, count: 3)]);
    expect(card.advances, containsAllInOrder([_end, _last]));
    expect(card.advanceIds, everyElement(42));
    expect(local.added.fold<int>(0, (n, w) => n + w.totalFrames), _w + 3);
    expect(wal.status, WalStatus.synced);
  });

  test('modern live-durable records remain deduped without weakening window completion', () async {
    card.caps = RingProtocol.capMaskV1;
    card.writeSeq = 8;
    await custody.beginConnection('fixture', 1, card.info, effectiveCaps: card.caps);
    custody.setLivePersistEnabled('fixture', 1, true);
    custody.observeLiveMark('fixture', 1, const LiveMarkNotification(ringId: 42, ringSeq: 5, liveIndex: 0));
    expect(custody.observeLiveFrame('fixture', 1, 0, 0), isNotNull);
    expect(custody.observeLiveFrame('fixture', 1, 1, 0), isNotNull);
    custody.observeLiveMark('fixture', 1, const LiveMarkNotification(ringId: 42, ringSeq: 7, liveIndex: 2));
    final original = File('${directory.path}/live.bin');
    await original.writeAsBytes([2, 5, 0, 2, 6, 0], flush: true);
    await custody.recordDurableLiveFrames(
        'fixture', 1, 0, 2, const CustodyWalRef(fileName: 'live.bin', bytes: 6, frames: 2, liveRingId: 42));
    expect(await custody.isDurableLiveRecord('fixture', 42, 5), isTrue);
    await sync.syncWal(wal: wal);
    // The two live-durable records are released without being read again.
    expect(card.requests, [(start: 7, count: 1)]);
    expect(local.added.single.totalFrames, 1);
    expect(card.advances.last, 8);
    expect(card.advanceIds, everyElement(42));
    expect(await original.readAsBytes(), [2, 5, 0, 2, 6, 0]);
    expect(wal.status, WalStatus.synced);
  });

  test('window diagnostics report counts and frontiers, never device/account/ring identifiers', () async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await DebugLogManager.setEnabled(true);
    addTearDown(() => DebugLogManager.setEnabled(false));
    await DebugLogManager.clear();
    await sync.syncWal(wal: wal);
    wal.status = WalStatus.miss;
    card.writeSeq++;
    card.ack = null;
    await expectLater(sync.syncWal(wal: wal), throwsException);
    List<Map<String, dynamic>> events = [];
    for (var attempt = 0; attempt < 100 && events.length < 6; attempt++) {
      final file = await DebugLogManager.getLogFile();
      events = (await file!.readAsLines())
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .where((event) => event['type'] == 'ring_transfer_window')
          .toList();
      if (events.length < 6) await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(events.map((event) => event['action']), ['start', 'completed', 'start', 'completed', 'start', 'abort']);
    expect(events[1]['received_records'], _w);
    expect(events[1]['proven_seq'], _end);
    expect(events[1]['confirmed_read_seq'], _end);
    expect(events[3]['received_records'], 3);
    expect(events.last['reason'], 'window_unconfirmed');
    for (final event in events) {
      expect(event['requested_records'], inInclusiveRange(1, _w));
      expect(event.keys, isNot(contains('device')));
      expect(event.keys, isNot(contains('ring_id')));
      expect(event.keys, isNot(contains('uid')));
      expect(jsonEncode(event), isNot(contains('fixture')));
    }
    await DebugLogManager.clear();
  });

  test('legacy resume never trusts an in-memory old sequence after reconnect/reset', () async {
    card.writeSeq = 7;
    await sync.syncWal(wal: wal);
    wal.status = WalStatus.miss;
    card.epoch++;
    card.readSeq = 1;
    card.writeSeq = 3;
    await sync.syncWal(wal: wal);
    expect(card.requests.map((r) => r.start), [5, 1]);
    expect(card.advances, [7, 3]);
  });
}
