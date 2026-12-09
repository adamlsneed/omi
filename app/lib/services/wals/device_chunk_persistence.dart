part of 'local_wal_sync.dart';

/// Custody of drained pendant audio, decided once at persist time (a mode switch never rewrites
/// it). Chunks are phone-only under on-device STT, except during the short window after the user
/// confirms a manual cloud Sync, so audio that Sync drains also goes to the cloud. In memory only:
/// after a restart the window is closed, which keeps audio on the phone (the safe side).
abstract final class DrainedAudioCustody {
  static const cloudSyncWindow = Duration(minutes: 15);
  static DateTime? _cloudUntil;

  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static void confirmCloudSync() => _cloudUntil = now().add(cloudSyncWindow);

  static bool phoneOnlyAtPersist() {
    final until = _cloudUntil;
    return SharedPreferencesUtil().onDeviceSttSelected && (until == null || !now().isBefore(until));
  }

  @visibleForTesting
  static void debugReset() {
    _cloudUntil = null;
    now = DateTime.now;
  }
}

/// All device drains use this transaction: admission, identical length-prefixed
/// bytes, flushed file, indexed WAL, then proof of durability before device ACK.
/// Naming callbacks preserve the producer's existing collision sequence.
/// New default collision names keep the capture timestamp as the last token,
/// which is the server's filename wire contract. Existing files are untouched.
extension DeviceChunkPersistence on LocalWalSync {
  Future<Wal> persistEmptyRingRecords(
      {required Wal source,
      required int ringId,
      required int start,
      required int end,
      required int admittedGeneration}) async {
    if (end <= start) throw StateError('empty marker interval');
    final owner = SharedPreferencesUtil().uid;
    if (owner.isEmpty || sessionGeneration != admittedGeneration) {
      throw StateError('empty marker has no current owner');
    }
    final data = utf8.encode(jsonEncode({
      'kind': 'empty_ring_records_v1',
      'device': source.device,
      'ring': ringId,
      'start': start,
      'end': end,
      'owner': owner
    }));
    if (!await ensureStorageAdmission(bytes: data.length, admittedGeneration: admittedGeneration)) {
      throw StateError('empty marker storage refused');
    }
    final dir = await getApplicationDocumentsDirectory();
    final name = 'custody_empty_${const Uuid().v4()}.ring-empty';
    try {
      await File('${dir.path}/$name').writeAsBytes(data, flush: true);
      final marker = Wal(
          codec: source.codec,
          timerStart: source.timerStart,
          seconds: 0,
          totalFrames: 0,
          filePath: name,
          storage: WalStorage.disk,
          status: WalStatus.synced,
          ownerUid: owner,
          device: source.device,
          downloadRingId: ringId,
          downloadSeqStart: start,
          downloadSeqEnd: end,
          ringPosition:
              WalSourcePositions.enabled ? WalRingPosition(ringId, start, 0, List.filled(end - start, 0)) : null,
          downloadFileBytes: data.length,
          fileSha256: sha256.convert(data).toString());
      await addExternalWal(marker, admittedGeneration: admittedGeneration);
      if (!await hasDurableWal(marker, admittedGeneration: admittedGeneration)) {
        throw StateError('empty marker index not durable');
      }
      return marker;
    } catch (_) {
      releaseStorageAdmission(data.length);
      rethrow;
    }
  }

  Future<Wal> persistDeviceChunk({
    required Wal source,
    required List<List<int>> frames,
    required int timerStart,
    required int admittedGeneration,
    required int Function() nextCollisionSequence,
    String? clockRun,
    String Function()? fileName,
    BleAudioCodec? codec,
    int? seconds,
    int? channel,
    int? sampleRate,
    String? deviceModel,
    WalStorage originalStorage = WalStorage.sdcard,
    int? downloadRingId,
    int? downloadSeqStart,
    int? downloadSeqEnd,
    List<int>? recordFrameCounts,
    String? recordingSessionId,
    // Phone-only custody for audio the on-device runner transcribes. Both fields are stamped so
    // repairLegacyImportedCustody keeps the flag and no upload path ever selects the chunk.
    bool phoneOnly = false,
  }) async {
    if (frames.isEmpty) throw StateError('refusing to persist an empty chunk');
    final data = encodeWalFrames(frames);
    if (!await ensureStorageAdmission(bytes: data.length, admittedGeneration: admittedGeneration)) {
      throw StateError('storage admission refused (cap/disk reserve)');
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      var name = fileName?.call() ?? source.getFileNameByTimeStarts(timerStart, clockRun: clockRun) as String;
      if (fileName != null) {
        while (await File('${dir.path}/$name').exists()) {
          name = fileName();
        }
      } else if (await File('${dir.path}/$name').exists()) {
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        final timestampSeparator = stem.lastIndexOf('_');
        final prefix = stem.substring(0, timestampSeparator);
        final timestamp = stem.substring(timestampSeparator + 1);
        do {
          final nonce = nextCollisionSequence();
          name = const bool.fromEnvironment('OMI_DEVICE_COLLISION_TIMESTAMP_LAST_OFF')
              ? '${stem}_u$nonce$ext'
              : '${deviceClockCollisionPrefix(prefix, nonce)}_$timestamp$ext';
        } while (await File('${dir.path}/$name').exists());
      }
      await File('${dir.path}/$name').writeAsBytes(data, flush: true);
      PhoneWorkCounters.walWritten += data.length;
      final fps = source.codec.getFramesPerSecond();
      final wal = Wal(
          codec: codec ?? source.codec,
          channel: channel ?? source.channel,
          sampleRate: sampleRate ?? source.sampleRate,
          timerStart: timerStart,
          filePath: name,
          storage: WalStorage.disk,
          status: WalStatus.miss,
          device: source.device,
          deviceModel: deviceModel ?? source.deviceModel,
          seconds: seconds ?? (fps > 0 ? frames.length ~/ fps : 0),
          totalFrames: frames.length,
          originalStorage: originalStorage,
          recordingSessionId: recordingSessionId,
          downloadRingId: downloadRingId,
          downloadSeqStart: downloadSeqStart,
          downloadSeqEnd: downloadSeqEnd,
          ringPosition: downloadRingId != null && recordFrameCounts != null && WalSourcePositions.enabled
              ? WalRingPosition(downloadRingId, downloadSeqStart!, 0, recordFrameCounts)
              : null,
          downloadFileBytes: downloadRingId != null ? data.length : null,
          fileSha256: sha256.convert(data).toString(),
          clockRun: clockRun,
          onDeviceOnly: phoneOnly,
          capturedOnDeviceOnly: phoneOnly ? true : null);
      await addExternalWal(wal, admittedGeneration: admittedGeneration);
      if (!await hasDurableWal(wal, admittedGeneration: admittedGeneration)) {
        throw StateError('WAL not durable after registration');
      }
      return wal;
    } catch (_) {
      releaseStorageAdmission(data.length);
      rethrow;
    }
  }
}

/// Experimental ledger write only. Callers must bind corroborate/current to the admitted
/// source, epoch and immutable range. This helper cannot send a release command.
extension CandidateOwnerPromotion on LocalWalSyncImpl {
  Future<bool> persistCorroboratedChunk(Wal wal, CustodyWalRef ref, List<int> frameCounts, int generation,
      bool Function() current, Future<bool> Function() corroborate) async {
    final counts = List<int>.unmodifiable(frameCounts),
        owner = ref.ownerUid,
        start = ref.downloadSeqStart,
        end = ref.downloadSeqEnd,
        ring = ref.downloadRingId;
    if (owner == null ||
        owner.isEmpty ||
        owner == 'legacy' ||
        ring == null ||
        ring == 0 ||
        start == null ||
        start < 0 ||
        end == null ||
        end <= start ||
        end - start != counts.length ||
        counts.length > 4096 ||
        counts.any((n) => n < 0 || n > 444) ||
        counts.fold<int>(0, (a, b) => a + b) != ref.frames ||
        ref.frames <= 0 ||
        ref.bytes <= 0 ||
        path.basename(ref.fileName) != ref.fileName ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(ref.fileSha256 ?? '')) return false;
    bool live() =>
        _isCurrent(generation) && _currentWalOwnerUid() == owner && current() && _activeWals.containsIdentity(wal);
    bool matches(Wal w) =>
        w.id == wal.id &&
        w.ownerUid == owner &&
        w.storage == WalStorage.disk &&
        w.status != WalStatus.corrupted &&
        w.device == ref.downloadDeviceId &&
        w.filePath == ref.fileName &&
        w.fileSha256 == ref.fileSha256 &&
        w.totalFrames == ref.frames;
    bool plain(Wal w) =>
        matches(w) &&
        w.downloadRingId == null &&
        w.downloadSeqStart == null &&
        w.downloadSeqEnd == null &&
        w.downloadFileBytes == null &&
        w.ringPosition == null;
    if (!live() || !plain(wal) || !await corroborate() || !live()) return false;
    return _enqueueBuffer(() async {
      if (!live() || !plain(wal) || !await hasDurableWal(wal, admittedGeneration: generation) || !live()) return false;
      final rows = (await WalFileManager.loadIndexedWals()).where((r) => r.filePath == ref.fileName).toList();
      if (!live() || rows.length != 1 || !plain(rows.single)) return false;
      final resolved = await Wal.getFilePath(ref.fileName);
      if (resolved == null || !live()) return false;
      final f = File(resolved);
      if (await f.length() != ref.bytes ||
          (await sha256.bind(f.openRead()).first).toString() != ref.fileSha256 ||
          !live() ||
          !plain(wal)) return false;
      wal
        ..downloadRingId = ring
        ..downloadSeqStart = start
        ..downloadSeqEnd = end
        ..downloadFileBytes = ref.bytes;
      if (WalSourcePositions.enabled) wal.ringPosition = WalRingPosition(ring, start, 0, counts);
      bool accepted = false;
      try {
        if (!await _saveWalsToFile(generation) || !live()) return false;
        final saved = (await WalFileManager.loadIndexedWals()).where((r) => r.filePath == ref.fileName).toList();
        if (!live() ||
            saved.length != 1 ||
            !matches(saved.single) ||
            saved.single.downloadSeqStart != start ||
            saved.single.downloadSeqEnd != end ||
            saved.single.downloadRingId != ring ||
            saved.single.downloadFileBytes != ref.bytes) return false;
        accepted = await walFileManagerCustodyValidator(ref) && live();
        return accepted;
      } catch (_) {
        return false;
      } finally {
        if (!accepted &&
            _isCurrent(generation) &&
            _currentWalOwnerUid() == owner &&
            _activeWals.containsIdentity(wal)) {
          wal
            ..downloadRingId = null
            ..downloadSeqStart = null
            ..downloadSeqEnd = null
            ..downloadFileBytes = null
            ..ringPosition = null;
          try {
            await _saveWalsToFile(generation);
          } catch (_) {/* Index inventory retains the unpositioned retry. */}
        }
      }
    });
  }
}
