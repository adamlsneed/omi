// Find matching sound captured independently by two CV1s during offline recording.
// Keep the second copy in Local Recordings and process unmatched records normally.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:opus_flutter/opus_flutter.dart' as opus_flutter;

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:omi/utils/audio/wal_wav_worker.dart';
import 'package:omi/utils/logger.dart';

typedef Cv1AudioSignal = ({Float64List bands, Int16List pcm});
typedef Cv1AudioCandidate = ({String path, int offset, int frames});
typedef _Comparison = ({List<List<int>> audio, List<Cv1AudioCandidate> candidates});
typedef Cv1Chunk = ({int records, int frames, bool held});

/// One reader, one account. Split only at whole record boundaries so both
/// pendants keep their own durable bytes, sequence proofs and retry receipts.
class Cv1AudioOverlap {
  Cv1AudioOverlap({this.compare = _inWorker});

  final Future<List<bool>> Function(List<List<int>>, List<Cv1AudioCandidate>) compare;
  final _pending = <Cv1Chunk>[];

  static Future<List<bool>> _inWorker(List<List<int>> audio, List<Cv1AudioCandidate> candidates) =>
      compute(_compare, (audio: audio, candidates: candidates));

  Future<Cv1Chunk> take(LocalWalSync ledger, Wal source, int start, List<List<int>> audio, List<int> counts,
      {required int generation}) async {
    if (_pending.isNotEmpty) return _pending.removeLast();
    final unchanged = (records: counts.length, frames: audio.length, held: false);
    if (source.codec != BleAudioCodec.opusFS320 || audio.length < 50 || start <= 0) return unchanged;
    try {
      final prefs = SharedPreferencesUtil();
      final uid = prefs.uid;
      if (uid.isEmpty || prefs.btDevices.length < 2) return unchanged;
      final from = start - 2;
      final to = start + (audio.length / 50).ceil() + 2;
      final active = await ledger.getAllWals();
      final cold = ledger is LocalWalSyncImpl && ledger.hasColdHistory
          ? await ledger.coldPlaybackCandidates(null, uid, startSeconds: from, endSeconds: to)
          : const <Wal>[];
      final candidates = <Cv1AudioCandidate>[];
      for (final other in active.followedBy(cold)) {
        if (other.ownerUid != uid ||
            other.storage != WalStorage.disk ||
            other.originalStorage != WalStorage.sdcard ||
            other.device.isEmpty ||
            other.device.toUpperCase() == source.device.toUpperCase() ||
            other.codec != source.codec ||
            other.clockRun != null ||
            other.holdForUser ||
            !const {WalStatus.synced, WalStatus.uploaded, WalStatus.miss}.contains(other.status) ||
            other.timerStart >= to ||
            other.timerStart + other.seconds + 1 <= from ||
            other.totalFrames < 50 ||
            other.totalFrames > 3500) {
          continue;
        }
        final path = await Wal.getFilePath(other.filePath);
        if (path != null) candidates.add((path: path, offset: other.timerStart - start, frames: other.totalFrames));
        if (candidates.length == 6) break;
      }
      if (candidates.isEmpty || ledger.sessionGeneration != generation || prefs.uid != uid) return unchanged;
      final matches = await compare(audio, candidates);
      if (ledger.sessionGeneration != generation || prefs.uid != uid || !matches.contains(true)) return unchanged;
      _pending.addAll(partition(counts, matches).reversed);
      return _pending.removeLast();
    } catch (error) {
      Logger.debug('CV1 audio comparison unavailable: ${error.runtimeType}');
      return unchanged;
    }
  }

  @visibleForTesting
  static List<Cv1Chunk> partition(List<int> counts, List<bool> matches) {
    final runs = <Cv1Chunk>[];
    var offset = 0;
    for (final count in counts) {
      final held = count > 0 && !matches.getRange(offset, offset + count).contains(false);
      offset += count;
      if (runs.isEmpty || runs.last.held != held) {
        runs.add((records: 1, frames: count, held: held));
      } else {
        final prev = runs.removeLast();
        runs.add((records: prev.records + 1, frames: prev.frames + count, held: held));
      }
    }
    return runs;
  }
}

Future<List<bool>> _compare(_Comparison input) async {
  initOpus(await opus_flutter.load());
  return compareCv1Audio(input.audio, input.candidates);
}

@visibleForTesting
Future<List<bool>> compareCv1Audio(List<List<int>> packetsToCheck, List<Cv1AudioCandidate> candidates) async {
  final audio = _features(packetsToCheck);
  final matches = List<bool>.filled(packetsToCheck.length, false);
  for (final candidate in candidates) {
    final file = File(candidate.path);
    if (!await file.exists() || await file.length() > 1024 * 1024) continue;
    final packets = await readLengthPrefixedFrames(file.openRead()).toList();
    if (packets.length != candidate.frames) continue;
    markCv1Matches(audio, _features(packets), candidate.offset, matches);
    if (!matches.contains(false)) break;
  }
  return matches;
}

/// Two independent microphones do not produce byte-identical Opus packets.
/// Compare changes in low, middle and high frequency energy every 10 ms.
/// The three Haar bands are normalized separately to tolerate gain differences.
Cv1AudioSignal _features(List<List<int>> packets) {
  final decoder = SimpleOpusDecoder(sampleRate: 16000, channels: 1);
  final result = Float64List(packets.length * 6);
  final samples = Int16List(packets.length * 320);
  var index = 0;
  try {
    for (final packet in packets) {
      if (packet.isEmpty) throw const FormatException();
      final pcm = decoder.decode(input: packet is Uint8List ? packet : Uint8List.fromList(packet));
      if (pcm.length != 320) throw const FormatException();
      samples.setAll(index ~/ 6 * 320, pcm);
      for (var start = 0; start < pcm.length; start += 160) {
        var high = 0, mid = 0, low = 0;
        for (var i = start; i < start + 160; i += 4) {
          final a = pcm[i] + pcm[i + 1], b = pcm[i + 2] + pcm[i + 3];
          final c = pcm[i] - pcm[i + 1], d = pcm[i + 2] - pcm[i + 3];
          low += (a + b) * (a + b);
          mid += (a - b) * (a - b);
          high += c * c + d * d;
        }
        result[index++] = math.log(1 + low);
        result[index++] = math.log(1 + mid);
        result[index++] = math.log(1 + high);
      }
    }
  } finally {
    decoder.destroy();
  }
  return (bands: result, pcm: samples);
}

/// Require sustained, varying content in every band. Flat audio and ambiguous
/// boundaries remain eligible for transcription. A clock match alone proves nothing.
@visibleForTesting
void markCv1Matches(Cv1AudioSignal audio, Cv1AudioSignal reference, int offsetSeconds, List<bool> matches) {
  const window = 100;
  final end = audio.bands.length ~/ 3 - window;
  for (var start = 0; start <= end; start = math.min(end, start + window ~/ 2)) {
    final expected = start - offsetSeconds * 100;
    final last = math.min(reference.bands.length ~/ 3 - window, expected + 200);
    for (var pos = math.max(0, expected - 200); pos <= last; pos++) {
      if (!_aligned(audio.bands, reference.bands, start * 3, pos * 3)) continue;
      if (!_sameWaveform(audio.pcm, reference.pcm, start * 160, pos * 160)) continue;
      matches.fillRange(start ~/ 2, (start + window) ~/ 2, true);
      break;
    }
    if (start == end) break;
  }
}

bool _aligned(Float64List a, Float64List b, int i, int j) {
  for (var band = 0; band < 3; band++) {
    var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0;
    for (var n = band; n < 300; n += 3) {
      final p = a[i + n], q = b[j + n];
      x += p;
      y += q;
      xx += p * p;
      yy += q * q;
      xy += p * q;
    }
    final vx = xx - x * x / 100, vy = yy - y * y / 100;
    if (vx < 40 || vy < 40 || xy - x * y / 100 < 0.85 * math.sqrt(vx * vy)) return false;
  }
  return true;
}

// Two conversations can follow the same loudness pattern. Confirm the actual
// waveform at a common microphone delay in both halves of the second. The
// energy scan already located the nearest 10 ms, so search one tick either side.
bool _sameWaveform(Int16List a, Int16List b, int start, int target) {
  for (var lag = -160; lag <= 160; lag++) {
    bool matchesHalf(int base) {
      var xx = 0, yy = 0, xy = 0;
      for (var i = base + 160; i < base + 8000 - 160; i += 16) {
        final x = a[start + i], y = b[target + i + lag];
        xx += x * x;
        yy += y * y;
        xy += x * y;
      }
      return xx > 0 && yy > 0 && xy > 0.5 * math.sqrt(xx.toDouble() * yy);
    }

    if (matchesHalf(0) && matchesHalf(8000)) return true;
  }
  return false;
}
