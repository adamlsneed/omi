// Exercise cross-recorder overlap with independent Opus encodes and actual WAL files.
// The synthetic input contains no user audio.
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:omi/services/wals/cv1_audio_overlap.dart';
import 'package:omi/services/wals/wal_frame_encoder.dart';

List<Uint8List> _encode(int seed, {double gain = 1, int frames = 200, int? pattern}) {
  final encoder = SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.voip);
  final random = Random(seed);
  final envelope = Random(pattern ?? seed);
  final noise = Random(seed + gain.hashCode);
  final data = <Uint8List>[];
  try {
    var scale = 0.0;
    for (var i = 0; i < frames; i++) {
      if (i.isEven) scale = pow(10, envelope.nextDouble() * 1.3).toDouble() * gain * 400;
      final samples = Int16List.fromList(
          List.generate(320, (_) => (scale * (random.nextDouble() - 0.5) + noise.nextDouble() * 15).round()));
      data.add(encoder.encode(input: samples));
    }
  } finally {
    encoder.destroy();
  }
  return data;
}

class _Ledger implements LocalWalSync {
  final files = <Wal>[];
  @override
  int sessionGeneration = 1;
  @override
  Future<List<Wal>> getAllWals() async => files;
  @override
  Future<bool> ensureStorageAdmission({required int bytes, required int admittedGeneration}) async => true;
  @override
  Future<void> addExternalWal(Wal wal, {required int admittedGeneration}) async {
    wal.ownerUid = SharedPreferencesUtil().uid;
    files.add(wal);
  }

  @override
  Future<bool> hasDurableWal(Wal wal, {required int admittedGeneration}) async => files.contains(wal);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = [
    if (Platform.environment['OMI_TEST_OPUS_LIBRARY'] != null) Platform.environment['OMI_TEST_OPUS_LIBRARY']!,
    '/opt/homebrew/lib/libopus.dylib',
    '/usr/lib/x86_64-linux-gnu/libopus.so.0',
    '/usr/lib/aarch64-linux-gnu/libopus.so.0',
  ].where((path) => File(path).existsSync()).firstOrNull;

  setUpAll(() {
    if (library != null) initOpus(DynamicLibrary.open(library) as dynamic);
  });

  test('independent Opus encodings match across clock skew, different audio at the same time stays separate', () async {
    final dir = await Directory.systemTemp.createTemp('cv1_overlap_');
    addTearDown(() => dir.delete(recursive: true));
    final first = _encode(1);
    final second = _encode(1, gain: 0.55);
    expect(second, isNot(equals(first)));
    final path = '${dir.path}/reference.bin';
    await File(path).writeAsBytes(encodeWalFrames(first), flush: true);
    final reference = (path: path, offset: 0, frames: first.length);
    expect(await compareCv1Audio(_encode(2), [reference]), everyElement(false));
    expect(await compareCv1Audio(_encode(2, pattern: 1), [reference]), everyElement(false));
    expect(await compareCv1Audio(second, [(path: path, offset: 1, frames: first.length)]), everyElement(true));
    expect(await compareCv1Audio(second, [(path: path, offset: 20, frames: first.length)]), everyElement(false));
    final partial = [...second.take(100), ..._encode(3, frames: 100)];
    final result = await compareCv1Audio(partial, [reference]);
    expect(result.take(100), everyElement(true));
    expect(result.skip(100), everyElement(false));
    await File(path).writeAsBytes(encodeWalFrames(first.take(110)));
    expect(await compareCv1Audio(second, [reference]), everyElement(false));
  }, skip: library == null ? 'requires libopus' : false);

  test('the second CV1 keeps matching audio locally with separate custody and skips automatic upload', () async {
    final dir = await Directory.systemTemp.createTemp('cv1_pair_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await dir.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({'uid': 'owner'});
    await SharedPreferencesUtil.init();
    for (final id in ['first', 'second']) {
      await SharedPreferencesUtil().btDeviceSet(BtDevice(id: id, name: 'Omi', type: DeviceType.omi, rssi: -50));
    }
    const start = 1800000000;
    Wal source(String id) => Wal(
        device: id,
        timerStart: start,
        codec: BleAudioCodec.opusFS320,
        storage: WalStorage.sdcard,
        status: WalStatus.miss,
        seconds: 4);
    final ledger = _Ledger();
    final first = await ledger.persistDeviceChunk(
        source: source('first'),
        frames: _encode(7),
        timerStart: start,
        admittedGeneration: 1,
        nextCollisionSequence: () => 1);
    final second = _encode(7, gain: 0.65);
    final overlap = Cv1AudioOverlap(compare: compareCv1Audio);
    Future<Cv1Chunk> check(String id) =>
        overlap.take(ledger, source(id), start, second, [50, 50, 50, 50], generation: 1);
    expect((await check('first')).held, isFalse);
    first.ownerUid = 'other-account';
    expect((await check('second')).held, isFalse);
    first.ownerUid = 'owner';
    final decision = await check('second');
    expect(decision, (records: 4, frames: 200, held: true));
    final copy = await ledger.persistDeviceChunk(
        source: source('second'),
        frames: second,
        timerStart: start,
        admittedGeneration: 1,
        holdForUser: decision.held,
        nextCollisionSequence: () => 1);
    expect(copy.filePath, isNot(first.filePath));
    expect(first.processing, WalProcessing.cloud);
    expect(Wal.fromJson(copy.toJson()).processing, WalProcessing.userHeld);
    expect(await File((await Wal.getFilePath(copy.filePath))!).readAsBytes(), encodeWalFrames(second));
  }, skip: library == null ? 'requires libopus' : false);

  test('flat sound never proves a match and a partial record remains eligible', () {
    final flat = (bands: Float64List(1200), pcm: Int16List(64000));
    final matches = List.filled(200, false);
    markCv1Matches(flat, flat, 0, matches);
    expect(matches, everyElement(false));
    matches.fillRange(45, 150, true);
    expect(Cv1AudioOverlap.partition([40, 10, 50, 50, 50], matches), [
      (records: 2, frames: 50, held: false),
      (records: 2, frames: 100, held: true),
      (records: 1, frames: 50, held: false),
    ]);
  });
}
