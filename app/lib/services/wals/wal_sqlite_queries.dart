// Reads resident and recent WAL rows for the active accounts and pages older
// recordings directly from SQLite so the UI need not load the entire history.
part of 'wal_sqlite_store.dart';

extension WalSqliteQueries on WalSqliteStore {
  List<Map<String, dynamic>> _payloads(ResultSet rows) =>
      [for (final row in rows) jsonDecode(row['payload_json'] as String) as Map<String, dynamic>];

  /// The rows the UI isolate holds: every resident row of [ownerUids] (null
  /// matches unstamped legacy rows), plus, per owner, the newest
  /// [recentTerminal] terminal rows and, when given, every terminal row that
  /// started at or after [recentSince]. Each branch is an index range on
  /// `(owner_uid, resident, timer_start DESC)`: no sort, no table scan.
  List<Map<String, dynamic>> workingSet({
    required List<String?> ownerUids,
    int recentTerminal = 200,
    int? recentSince,
  }) {
    final since = recentSince ?? 1 << 62;
    final resident = _db.prepare('SELECT payload_json FROM wals WHERE owner_uid IS ? AND resident=1');
    final recent =
        _db.prepare('SELECT payload_json FROM wals WHERE owner_uid IS ? AND resident=0 AND timer_start >= ?');
    final newest = _db.prepare('SELECT payload_json FROM wals WHERE owner_uid IS ? AND resident=0 AND timer_start < ? '
        'ORDER BY timer_start DESC LIMIT ?');
    try {
      return [
        for (final owner in ownerUids.toSet()) ...[
          ..._payloads(resident.select([owner])),
          if (recentSince != null) ..._payloads(recent.select([owner, since])),
          ..._payloads(newest.select([owner, since, recentTerminal])),
        ],
      ];
    } finally {
      resident.dispose();
      recent.dispose();
      newest.dispose();
    }
  }

  /// The cold boundary of a load that keeps the newest [recentTerminal]
  /// non-resident rows: the timer_start of the [recentTerminal]-th newest one.
  /// Cold history is every non-resident row that started strictly before it.
  /// Null when there are no more than [recentTerminal] such rows: nothing is cold.
  int? coldBefore(int recentTerminal) {
    if (recentTerminal <= 0) return null;
    final rows = _db.select(
        'SELECT timer_start FROM wals WHERE resident=0 ORDER BY timer_start DESC LIMIT 1 OFFSET ?', [recentTerminal]);
    if (rows.isEmpty) return null;
    // The (N+1)-th newest exists, so the N-th newest bounds the kept window.
    final kept = _db.select('SELECT timer_start FROM wals WHERE resident=0 ORDER BY timer_start DESC LIMIT 1 OFFSET ?',
        [recentTerminal - 1]);
    final boundary = kept.single['timer_start'] as int;
    // Rows tied with the boundary stay warm; cold only when something is strictly older.
    final older = _db.select('SELECT 1 FROM wals WHERE resident=0 AND timer_start < ? LIMIT 1', [boundary]);
    return older.isEmpty ? null : boundary;
  }

  /// The UI isolate's working set: every resident row plus every non-resident
  /// row at or after [coldBefore] (all rows when null), in insertion order.
  List<Map<String, dynamic>> warmRows(int? coldBefore) {
    if (coldBefore == null) return allRows();
    return _payloads(_db.select(
        'SELECT seq, payload_json FROM wals WHERE resident=1 '
        'UNION ALL SELECT seq, payload_json FROM wals WHERE resident=0 AND timer_start >= ? ORDER BY seq',
        [coldBefore]));
  }

  /// Cold rows (non-resident, started before [coldBefore]) matching [where],
  /// newest first, with their row keys. [where] and [args] are fixed SQL
  /// fragments built by [WalColdQuery]; nothing here interpolates row data.
  /// Rows keyed in [exclude] are left out in SQL, before any payload is decoded.
  List<(String, Map<String, dynamic>)> coldRows(
    int coldBefore, {
    String where = '',
    List<Object?> args = const [],
    int? limit,
    Iterable<String> exclude = const [],
  }) {
    final (notExcluded, excludeArgs) = _notExcluded(exclude);
    final rows = _db.select(
        'SELECT row_key, payload_json FROM wals WHERE resident=0 AND timer_start < ?$notExcluded'
        '${where.isEmpty ? '' : ' AND ($where)'} ORDER BY timer_start DESC, row_key DESC'
        '${limit == null ? '' : ' LIMIT $limit'}',
        [coldBefore, ...excludeArgs, ...args]);
    return [
      for (final row in rows)
        (row['row_key'] as String, jsonDecode(row['payload_json'] as String) as Map<String, dynamic>),
    ];
  }

  /// Sign-out: stamps [uid] on cold rows with no owner, as the ledger stamps the
  /// rows it holds, so the next account cannot admit them. Native batch receipts
  /// (never admitted without an owner) and rows in [exclude] (the ledger's own) keep
  /// no owner. A terminal row whose stamped identity is already taken is a twin of
  /// that account's row (same file or device slot): only the twin's row goes, its
  /// file stays with the row that owns it, so no later stamp, load, warm promotion
  /// or JSON export can hand it to another account. Each row keeps its insertion
  /// order. Returns the rows stamped or collapsed. A null [coldBefore] stamps every
  /// ownerless row, warm and resident too (a sign-out the next launch completes).
  int stampOwnerlessCold(int? coldBefore, String uid, {Set<String> exclude = const {}, int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() {
      if (!authoritative) throw WalSqliteNotAuthoritative();
      final rows = coldBefore == null
          ? _db.select('SELECT row_key, seq, payload_json FROM wals WHERE owner_uid IS NULL')
          : _db.select(
              'SELECT row_key, seq, payload_json FROM wals WHERE resident=0 AND timer_start < ? AND owner_uid IS NULL',
              [coldBefore]);
      final taken = _db.prepare('SELECT 1 FROM wals WHERE row_key=?');
      final delete = _db.prepare('DELETE FROM wals WHERE row_key=?');
      final upsert = _db.prepare(WalSqliteStore._upsertSql);
      var stamped = 0;
      try {
        for (final row in rows) {
          final key = row['row_key'] as String;
          if (exclude.contains(key)) continue;
          final payload = jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
          final file = payload['file_path'];
          if (file is String && file.split('/').last.startsWith('audio_omibatch')) continue;
          payload['owner_uid'] = uid;
          final next = WalSqliteStore.rowKey(payload);
          delete.execute([key]);
          stamped++;
          if (taken.select([next]).isNotEmpty) continue;
          upsert.execute(WalSqliteStore._columns(next, payload, jsonEncode(payload), now, row['seq'] as int));
        }
      } finally {
        taken.dispose();
        delete.dispose();
        upsert.dispose();
      }
      if (stamped > 0) _bumpGeneration();
      return stamped;
    });
  }

  /// Paths outside a cleanup's memory snapshot. Include every owner and
  /// resident status, even rows committed by another engine after load.
  Iterable<String> unloadedFilePaths(List<String> shadow) {
    final (where, args) = _notExcluded(shadow);
    return _db
        .select('SELECT file_path FROM wals WHERE file_path IS NOT NULL$where', args)
        .map((row) => row['file_path'] as String);
  }

  /// Cold rows naming each of [basenames] (keyed by [walStoredFileKey] with [foldCase]), counted per name.
  /// [exclude] row keys (rows the caller already holds) do not count.
  Map<String, int> coldFileReferences(int coldBefore, Set<String> basenames,
      {Iterable<String> exclude = const [], bool foldCase = true}) {
    final counts = <String, int>{};
    if (basenames.isEmpty) return counts;
    final (notExcluded, excludeArgs) = _notExcluded(exclude);
    final rows = _db.select(
        'SELECT file_path FROM wals WHERE resident=0 AND timer_start < ? AND file_path IS NOT NULL$notExcluded',
        [coldBefore, ...excludeArgs]);
    for (final row in rows) {
      final name = walStoredFileKey((row['file_path'] as String).split('/').last, foldCase: foldCase);
      if (!basenames.contains(name)) continue;
      counts.update(name, (n) => n + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  /// An anti-join on [exclude] row keys, bound as one JSON array: rows the
  /// caller already holds are skipped by SQLite, never decoded.
  static (String, List<Object?>) _notExcluded(Iterable<String> exclude) => exclude.isEmpty
      ? ('', const [])
      : (' AND row_key NOT IN (SELECT value FROM json_each(?))', [jsonEncode(exclude.toList())]);

  /// Candidate payloads only. Reserve aliases across owners with a covering
  /// file-path index scan, including rows outside the loaded working set.
  List<Map<String, dynamic>> retainedCopies(int cutoff) {
    final seen = <String>{}, shared = <String>{};
    for (final row in _db.select('SELECT file_path FROM wals WHERE file_path IS NOT NULL')) {
      final name = (row['file_path'] as String).split('/').last.toLowerCase();
      if (!seen.add(name)) shared.add(name);
    }
    // Clearing file_path moves a row to its device coordinates. Never let a
    // colliding identity overwrite another recording, including a prior clear.
    final occupied = {for (final r in _db.select('SELECT row_key FROM wals WHERE file_path IS NULL')) r['row_key']};
    final rows = _payloads(_db.select(
        "SELECT payload_json FROM wals WHERE status='synced' AND storage='disk' "
        "AND hold_for_user=0 AND file_path IS NOT NULL AND synced_at>0 AND synced_at<=? ORDER BY synced_at",
        [cutoff]));
    return [
      for (final row in rows)
        if (!shared.contains((row['file_path'] as String).split('/').last.toLowerCase()) &&
            occupied.add(WalSqliteStore.rowKey({...row, 'file_path': null})))
          row,
    ];
  }

  /// Every row in insertion order, as the JSON index held them.
  List<Map<String, dynamic>> allRows() => _payloads(_db.select('SELECT payload_json FROM wals ORDER BY seq'));

  /// Every row with its key, in [allRows] order.
  List<(String, Map<String, dynamic>)> allKeyedRows() => [
        for (final row in _db.select('SELECT row_key, payload_json FROM wals ORDER BY seq'))
          (row['row_key'] as String, jsonDecode(row['payload_json'] as String) as Map<String, dynamic>),
      ];

  List<Map<String, dynamic>> byWalId(String walId) =>
      _payloads(_db.select('SELECT payload_json FROM wals WHERE wal_id=?', [walId]));

  List<Map<String, dynamic>> byFilePath(String filePath) =>
      _payloads(_db.select('SELECT payload_json FROM wals WHERE file_path=?', [filePath]));

  /// Whether a row names [name] as its whole file path or as that path's basename
  /// (a row may keep an old container's absolute path to the same file).
  bool namesFile(String name) => _db.select(
      "SELECT 1 FROM wals WHERE file_path=?1 OR substr(file_path, -length(?1) - 1)='/' || ?1 LIMIT 1",
      [name]).isNotEmpty;

  List<Map<String, dynamic>> byConversation(String conversationId) =>
      _payloads(_db.select('SELECT payload_json FROM wals WHERE conversation_id=?', [conversationId]));

  /// Every file name any row references, across all owners: the orphan
  /// census and receipt purges must never treat an indexed file as unindexed.
  Set<String> referencedBasenames({Set<String> exceptOwners = const {}}) {
    final rows = _db.select('SELECT owner_uid, file_path FROM wals WHERE file_path IS NOT NULL');
    return {
      for (final row in rows)
        if (!exceptOwners.contains(row['owner_uid'])) (row['file_path'] as String).split('/').last.toLowerCase(),
    };
  }

  Map<String, int> statusCounts() => {
        for (final row in _db.select('SELECT status, COUNT(*) n FROM wals GROUP BY status'))
          row['status'] as String: row['n'] as int,
      };

  // Pendant ring custody checkpoints, one row per device, replacing the
  // per-device JSON files rewritten through a temp file on every save.
  void putCustodyCheckpoint(String deviceId, int version, Map<String, dynamic> payload, {int? nowMs}) => _db.execute(
      'INSERT OR REPLACE INTO pendant_custody_checkpoints(device_id, version, payload_json, updated_at) VALUES(?,?,?,?)',
      [deviceId, version, jsonEncode(payload), nowMs ?? DateTime.now().millisecondsSinceEpoch]);

  /// Imports a checkpoint read from the JSON file unless a newer row exists.
  void importCustodyCheckpoint(String deviceId, int version, Map<String, dynamic> payload, {int? nowMs}) => _db.execute(
      'INSERT OR IGNORE INTO pendant_custody_checkpoints(device_id, version, payload_json, updated_at) '
      'VALUES(?,?,?,?)',
      [deviceId, version, jsonEncode(payload), nowMs ?? DateTime.now().millisecondsSinceEpoch]);

  Map<String, dynamic>? custodyCheckpoint(String deviceId) {
    final rows = _db.select('SELECT payload_json FROM pendant_custody_checkpoints WHERE device_id=?', [deviceId]);
    return rows.isEmpty ? null : jsonDecode(rows.single['payload_json'] as String) as Map<String, dynamic>;
  }

  Map<String, Map<String, dynamic>> allCustodyCheckpoints() => {
        for (final row in _db.select('SELECT device_id, payload_json FROM pendant_custody_checkpoints'))
          row['device_id'] as String: jsonDecode(row['payload_json'] as String) as Map<String, dynamic>,
      };

  void deleteCustodyCheckpoint(String deviceId) =>
      _db.execute('DELETE FROM pendant_custody_checkpoints WHERE device_id=?', [deviceId]);
}

/// Convenience for callers holding live rows.
extension WalSqliteRows on WalSqliteStore {
  List<Wal> workingSetWals({required List<String?> ownerUids, int recentTerminal = 200, int? recentSince}) => [
        for (final row in workingSet(ownerUids: ownerUids, recentTerminal: recentTerminal, recentSince: recentSince))
          Wal.fromJson(row),
      ];
}
