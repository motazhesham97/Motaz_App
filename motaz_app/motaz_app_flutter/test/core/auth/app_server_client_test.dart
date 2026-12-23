import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/auth/app_auth_session_manager.dart';
import 'package:motaz_app_flutter/core/auth/shared_preferences_auth_storage.dart';
import 'package:motaz_app_flutter/core/server/app_server_client.dart';
import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryAuthStorage implements ClientAuthSuccessStorage {
  _MemoryAuthStorage(this.session);

  AuthSuccess? session;

  @override
  Future<AuthSuccess?> get() async => session;

  @override
  Future<void> set(AuthSuccess? authInfo) async => session = authInfo;
}

void main() {
  test(
    'vault migration never restores an obsolete token after logout',
    () async {
      SharedPreferences.setMockInitialValues({'key': 'old'});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      const vault = FlutterSecureStorage();
      final storage = SharedPreferencesAuthStorage(prefs, vault: vault);
      expect(await storage.get('key'), 'old');
      expect(await vault.read(key: 'key'), 'old');
      expect(prefs.containsKey('key'), isFalse);
      await storage.set('key', 'new');
      await prefs.setString('key', 'old');
      expect(await storage.get('key'), 'new');
      await storage.set('key', null);
      expect(await storage.get('key'), isNull);
    },
  );

  for (final revoked in [false, true]) {
    test(
      'device session survives a lost response and checks 401 (revoked: $revoked)',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final client = AppServerClient('http://127.0.0.1:${server.port}/');
        addTearDown(client.close);
        final storage = _MemoryAuthStorage(
          AuthSuccess(
            authStrategy: 'session',
            authUserId: UuidValue.fromString(
              'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11',
            ),
            token: 'device-key',
            scopeNames: {},
          ),
        );
        final manager = AppAuthSessionManager(
          caller: Caller(client),
          storage: storage,
        );
        client.authKeyProvider = manager;
        final calls = <String>[];
        final headers = <String?>[];
        server.listen((request) async {
          calls.add(request.uri.path);
          headers.add(request.headers.value(HttpHeaders.authorizationHeader));
          await request.drain<void>();
          final response = request.response;
          if (calls.length == 1) {
            final socket = await response.detachSocket(writeHeaders: false);
            socket.destroy();
            return;
          }
          if (calls.length == 2) {
            response.write(jsonEncode('pong'));
          } else if (request.uri.path == '/health') {
            response.statusCode = HttpStatus.unauthorized;
          } else if (calls.length == 4) {
            response.write(jsonEncode(!revoked));
          } else {
            response.write('null');
          }
          await response.close();
        });
        await expectLater(client.health.authenticatedPing(), throwsA(anything));
        expect(storage.session?.token, 'device-key');
        expect(await client.health.authenticatedPing(), 'pong');
        await expectLater(
          client.health.authenticatedPing(),
          throwsA(
            revoked
                ? isA<AuthSessionRejected>()
                : isA<AuthSessionTemporarilyUnavailable>(),
          ),
        );
        expect(storage.session == null, revoked);
        if (!revoked) {
          expect(await manager.signOutDevice(), isTrue);
          expect(storage.session, isNull);
        }
        expect(calls, [
          '/health',
          '/health',
          '/health',
          '/serverpod_auth_core.status',
          if (!revoked) '/serverpod_auth_core.status',
        ]);
        expect(headers, everyElement('Bearer device-key'));
      },
    );
  }

  for (final acceptsRefreshedAccess in [true, false]) {
    test(
      'HTTP 401 rotates once (fresh access accepted: $acceptsRefreshedAccess)',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final original = AuthSuccess(
          authStrategy: 'jwt',
          authUserId: UuidValue.fromString(
            'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11',
          ),
          token: 'original-access',
          tokenExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          refreshToken: 'original-refresh',
          scopeNames: {},
        );
        final rotated = original.copyWith(
          token: 'fresh-access',
          refreshToken: 'fresh-refresh',
        );
        final client = AppServerClient('http://127.0.0.1:${server.port}/');
        addTearDown(client.close);
        final storage = _MemoryAuthStorage(original);
        final session = AppAuthSessionManager(
          caller: Caller(client),
          storage: storage,
        );
        client.authKeyProvider = session;
        final calls = <(String, String?)>[];
        server.listen((request) async {
          final path = request.uri.path;
          final header = request.headers.value(HttpHeaders.authorizationHeader);
          calls.add((path, header));
          await request.drain<void>();
          final response = request.response;
          if (path == '/jwtRefresh') {
            response.write(jsonEncode(rotated.toJson()));
          } else if (header == 'Bearer fresh-access' &&
              acceptsRefreshedAccess) {
            response.write(jsonEncode('pong'));
          } else {
            response.statusCode = HttpStatus.unauthorized;
          }
          await response.close();
        });

        final ping = client.health.authenticatedPing();
        if (acceptsRefreshedAccess) {
          expect(await ping, 'pong');
        } else {
          await expectLater(ping, throwsA(isA<ServerpodClientUnauthorized>()));
        }
        expect(calls, [
          ('/health', 'Bearer original-access'),
          ('/jwtRefresh', null),
          ('/health', 'Bearer fresh-access'),
        ]);
        expect(storage.session?.token, rotated.token);
      },
    );
  }
}
