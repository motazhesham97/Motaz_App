import 'dart:async';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'app_database.dart';

/// A database lease also serializes independent foreground/background engines.
class DatabaseExecutionLease {
  DatabaseExecutionLease(
    this.db, {
    DateTime Function()? now,
    this.name = 'sync',
  }) : _now = now ?? DateTime.now;

  final AppDatabase db;
  final DateTime Function() _now;
  final String name;
  final String _owner = const Uuid().v4();
  Timer? _heartbeat;

  Future<bool> acquire() async {
    await db.customStatement('''
CREATE TABLE IF NOT EXISTS local_sync_lease (
  lease_key TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  expires_at INTEGER NOT NULL
)
''');
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS local_sync_runtime(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    final now = _now().millisecondsSinceEpoch;
    await db.customStatement(
      'INSERT INTO local_sync_lease(lease_key, owner, expires_at) VALUES(?, ?, ?) '
      'ON CONFLICT(lease_key) DO UPDATE SET owner = excluded.owner, '
      'expires_at = excluded.expires_at WHERE local_sync_lease.expires_at <= ?',
      [name, _owner, now + const Duration(minutes: 3).inMilliseconds, now],
    );
    final owned = await isOwner();
    if (owned) {
      _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
        unawaited(_renew().catchError((Object _) {}));
      });
    }
    return owned;
  }

  Future<bool> isOwner() async {
    final row = await db
        .customSelect(
          'SELECT owner, expires_at FROM local_sync_lease WHERE lease_key = ?',
          variables: [Variable(name)],
        )
        .getSingleOrNull();
    if (row == null) {
      return false;
    }
    return row.read<String>('owner') == _owner &&
        row.read<int>('expires_at') > _now().millisecondsSinceEpoch;
  }

  Future<void> _renew() async {
    await db.customStatement(
      'UPDATE local_sync_lease SET expires_at = ? WHERE lease_key = ? AND owner = ?',
      [
        _now().add(const Duration(minutes: 3)).millisecondsSinceEpoch,
        name,
        _owner,
      ],
    );
  }

  Future<void> release() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    await db.customStatement(
      'DELETE FROM local_sync_lease WHERE lease_key = ? AND owner = ?',
      [name, _owner],
    );
  }

  Future<DateTime?> readCheckpoint(String key) async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS local_sync_runtime(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    final row = await db
        .customSelect(
          'SELECT value FROM local_sync_runtime WHERE key = ?',
          variables: [Variable(key)],
        )
        .getSingleOrNull();
    return DateTime.tryParse(row?.read<String>('value') ?? '');
  }

  Future<void> saveCheckpoint(String key, DateTime date) => db.customStatement(
    'INSERT INTO local_sync_runtime(key, value) VALUES(?, ?) '
    'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    [key, date.toIso8601String()],
  );

  Future<void> clearCheckpoints() =>
      db.customStatement('DELETE FROM local_sync_runtime');
}
