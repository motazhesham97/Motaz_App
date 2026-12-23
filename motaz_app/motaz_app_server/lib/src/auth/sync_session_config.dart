import 'package:serverpod_auth_core_server/serverpod_auth_core_server.dart';

/// First builder issues new logins. Keep the JWT manager available for
/// previously issued tokens and the existing refresh endpoint.
List<TokenManagerBuilder> syncSessionManagers({
  required String? sessionPepper,
  required JwtConfig jwt,
}) {
  if (sessionPepper == null) return [jwt];
  if (sessionPepper.trim().length < 32) {
    throw StateError(
      'SERVERPOD_SERVER_SIDE_SESSION_KEY_HASH_PEPPER is too short',
    );
  }
  return [
    ServerSideSessionsConfig(
      sessionKeyHashPepper: sessionPepper,
      defaultSessionInactivityTimeout: const Duration(days: 90),
    ),
    jwt,
  ];
}
