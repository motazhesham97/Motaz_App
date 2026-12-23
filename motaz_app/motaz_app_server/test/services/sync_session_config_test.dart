import 'package:motaz_app_server/src/auth/sync_session_config.dart';
import 'package:serverpod_auth_core_server/serverpod_auth_core_server.dart';
import 'package:test/test.dart';

void main() {
  final jwt = JwtConfig(
    algorithm: JwtAlgorithm.hmacSha512(SecretKey('test-only-signing-key')),
    refreshTokenHashPepper: 'test-only-refresh-pepper',
  );

  test('deploying before the session secret does not break JWT clients', () {
    expect(syncSessionManagers(sessionPepper: null, jwt: jwt), [jwt]);
    expect(
      () => syncSessionManagers(sessionPepper: 'short', jwt: jwt),
      throwsStateError,
    );
  });

  test('new sessions slide with use while existing JWTs remain supported', () {
    final managers = syncSessionManagers(
      sessionPepper: 'test-only-session-pepper-not-for-production',
      jwt: jwt,
    );
    final sessions = managers.first as ServerSideSessionsConfig;
    expect(sessions.defaultSessionLifetime, isNull);
    expect(sessions.defaultSessionInactivityTimeout, const Duration(days: 90));
    expect(managers.last, same(jwt));
  });
}
