import 'dart:async';

import '../database/app_database.dart';
import '../database/database_execution_lease.dart';

class AuthSessionTemporarilyUnavailable implements Exception {
  const AuthSessionTemporarilyUnavailable();

  @override
  String toString() => 'Auth validation deferred: session is temporarily busy.';
}

class AuthSessionGuard {
  AuthSessionGuard({AppDatabase? database})
    : refresh = SessionMutex(
        database == null
            ? null
            : DatabaseExecutionLease(database, name: 'auth.refresh'),
      ),
      storage = SessionMutex(
        database == null
            ? null
            : DatabaseExecutionLease(database, name: 'auth.storage'),
      );

  final SessionMutex refresh;
  final SessionMutex storage;
}

class SessionMutex {
  SessionMutex(this._lease);

  final DatabaseExecutionLease? _lease;
  final Object _zoneKey = Object();
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) async {
    if (Zone.current[_zoneKey] == this) {
      return action();
    }
    final previous = _tail;
    final completed = Completer<void>();
    _tail = completed.future;
    await previous;
    var acquired = false;
    try {
      final lease = _lease;
      if (lease != null) {
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (!(acquired = await lease.acquire())) {
          if (DateTime.now().isAfter(deadline)) {
            throw const AuthSessionTemporarilyUnavailable();
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      return await runZoned(action, zoneValues: {_zoneKey: this});
    } finally {
      try {
        if (acquired) {
          await _lease!.release();
        }
      } finally {
        completed.complete();
      }
    }
  }

  Future<bool> isOwner() async => _lease == null || await _lease.isOwner();
}
