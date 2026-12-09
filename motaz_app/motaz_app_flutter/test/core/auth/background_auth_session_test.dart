import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_client/motaz_app_client.dart' as api;
import 'package:motaz_app_flutter/core/auth/app_auth_session_manager.dart';
import 'package:motaz_app_flutter/core/auth/auth_session_guard.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart';

class _Storage implements KeyValueStorage {
  final values = <String, String>{};
  @override
  Future<String?> get(String key) async => values[key];
  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _Client extends api.Client {
  _Client() : super('http://unused.invalid/');
  final started = Completer<void>();
  final refresh = Completer<AuthSuccess>();
  int refreshCalls = 0;
  Completer<void>? logout;
  final logoutStarted = Completer<void>();
  @override
  Future<T> callServerEndpoint<T>(
    String endpoint,
    String method,
    Map<String, dynamic> args, {
    bool authenticated = true,
  }) async {
    if (method == 'refreshAccessToken') {
      refreshCalls++;
      if (!started.isCompleted) {
        started.complete();
      }
      return await refresh.future as T;
    }
    if (method == 'isSignedIn') {
      return true as T;
    }
    if (method == 'signOutDevice') {
      logoutStarted.complete();
      await logout?.future;
      return null as T;
    }
    throw StateError('Unexpected call: $endpoint.$method');
  }
}

AuthSuccess _session(String token, {bool expired = false}) => AuthSuccess(
  authStrategy: 'jwt',
  token: token,
  refreshToken: 'refresh-$token',
  tokenExpiresAt: expired
      ? DateTime.utc(2020)
      : DateTime.now().toUtc().add(const Duration(hours: 1)),
  authUserId: UuidValue.fromString('a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'),
  scopeNames: {},
);

void main() {
  late Directory directory;
  late AppDatabase firstDb;
  late AppDatabase secondDb;
  late _Client firstClient;
  late _Client secondClient;
  late AppAuthSessionManager first;
  late AppAuthSessionManager second;
  late ClientAuthSuccessStorage storage;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fastika-auth-race-');
    final file = File('${directory.path}/test.db');
    firstDb = AppDatabase(NativeDatabase(file));
    secondDb = AppDatabase(NativeDatabase(file));
    storage = KeyValueClientAuthSuccessStorage(keyValueStorage: _Storage());
    await storage.set(_session('original', expired: true));
    firstClient = _Client();
    secondClient = _Client();
    first = AppAuthSessionManager(
      caller: Caller(firstClient),
      storage: storage,
      guard: AuthSessionGuard(database: firstDb),
    );
    second = AppAuthSessionManager(
      caller: Caller(secondClient),
      storage: storage,
      guard: AuthSessionGuard(database: secondDb),
    );
    firstClient.authKeyProvider = first;
    secondClient.authKeyProvider = second;
    await first.restore();
    await second.restore();
  });
  tearDown(() async {
    firstClient.close();
    secondClient.close();
    await firstDb.close();
    await secondDb.close();
    await directory.delete(recursive: true);
  });

  test(
    'foreground and background automatic headers share one persisted refresh lock',
    () async {
      final firstHeader = first.authHeaderValue;
      await firstClient.started.future;
      final secondHeader = second.authHeaderValue;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(secondClient.refreshCalls, 0);
      firstClient.refresh.complete(_session('rotated'));
      expect(await firstHeader, 'Bearer rotated');
      expect(await secondHeader, 'Bearer rotated');
      expect(secondClient.refreshCalls, 0);
      expect((await storage.get())?.refreshToken, 'refresh-rotated');
    },
  );

  test(
    'UI timeout does not release the refresh lease before the real request completes',
    () async {
      final timedOut = expectLater(
        first.validateAuthentication(
          timeout: const Duration(milliseconds: 100),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await firstClient.started.future;
      await timedOut;
      final next = second.validateAuthentication();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(secondClient.refreshCalls, 0);
      firstClient.refresh.complete(_session('after-timeout'));
      await next;
      expect(first.isAuthenticated, isTrue);
      expect(second.authInfo?.token, 'after-timeout');
      expect(secondClient.refreshCalls, 0);
    },
  );

  test(
    'an old rejection cannot remove credentials saved by another engine',
    () async {
      final validation = expectLater(
        first.validateAuthentication(),
        throwsA(isA<AuthSessionTemporarilyUnavailable>()),
      );
      await firstClient.started.future;
      await second.updateSignedInUser(_session('new-login'));
      firstClient.refresh.completeError(RefreshTokenNotFoundException());
      await validation;
      expect((await storage.get())?.token, 'new-login');
      expect(second.isAuthenticated, isTrue);
    },
  );

  test(
    'a late successful refresh cannot undo logout in another engine',
    () async {
      final validation = expectLater(
        first.validateAuthentication(),
        throwsA(isA<AuthSessionTemporarilyUnavailable>()),
      );
      await firstClient.started.future;
      await second.signOutDevice();
      firstClient.refresh.complete(_session('late-result'));
      await validation;
      expect(await storage.get(), isNull);
      expect(second.isAuthenticated, isFalse);
    },
  );

  test(
    'logout clears locally before the server responds and never deletes a subsequent login',
    () async {
      secondClient.logout = Completer<void>();
      final signingOut = second.signOutDevice();
      await secondClient.logoutStarted.future;
      expect(await storage.get(), isNull);
      await first.updateSignedInUser(_session('new-after-logout'));
      secondClient.logout!.complete();
      await signingOut;
      expect((await storage.get())?.token, 'new-after-logout');
    },
  );
}
