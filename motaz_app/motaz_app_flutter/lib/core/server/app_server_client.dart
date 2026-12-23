import 'package:motaz_app_client/motaz_app_client.dart' as api;
import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart'
    as auth;

import '../auth/app_auth_session_manager.dart';
import '../logging/app_logger.dart';

/// Keeps the SDK's one-time 401 retry tied to the session of each request.
class AppServerClient extends api.Client {
  AppServerClient(
    super.host, {
    super.connectionTimeout,
    super.streamingConnectionTimeout,
    super.onSucceededCall,
    super.onFailedCall,
  });

  @override
  Future<T> callServerEndpoint<T>(
    String endpoint,
    String method,
    Map<String, dynamic> args, {
    bool authenticated = true,
  }) {
    // These app endpoints do not need a session, even when their generated
    // client methods use the SDK's default authenticated flag.
    final needsAuth =
        authenticated &&
        !((endpoint == 'emailIdp' && method == 'login') ||
            (endpoint == 'auth' &&
                (method == 'hasOwnerAccount' || method == 'registerOwner')) ||
            (endpoint == 'health' &&
                (method == 'ping' || method == 'serverFingerprint')));
    Future<T> send() => super.callServerEndpoint<T>(
      endpoint,
      method,
      Map.of(args),
      authenticated: needsAuth,
    );

    final manager = authKeyProvider;
    if (manager is! AppAuthSessionManager) return send();
    return manager.runRequest(() async {
      T response;
      try {
        response = await send();
      } catch (error) {
        if (endpoint == 'jwtRefresh' && method == 'refreshAccessToken') {
          final reason = switch (error) {
            auth.RefreshTokenExpiredException() => 'expired',
            auth.RefreshTokenInvalidSecretException() => 'invalid-secret',
            auth.RefreshTokenNotFoundException() => 'not-found',
            auth.RefreshTokenMalformedException() => 'malformed',
            _ => 'unavailable',
          };
          AppLogger.auth.warning('Sync credential refresh failed ($reason).');
        }
        rethrow;
      }
      final rejected = switch (response) {
        api.PushResponse(errorCode: 'UNAUTHENTICATED') ||
        api.DeviceRegistrationResponse(
          errorMessage: 'Authentication required',
        ) ||
        api.AttachmentUploadApproval(
          rejectionReason: 'Authentication required',
        ) ||
        api.AttachmentConfirmResponse(
          errorMessage: 'Authentication required',
        ) ||
        api.ConflictResolutionResponse(
          errorMessage: 'Authentication required',
        ) => true,
        _ => false,
      };
      if (needsAuth &&
          rejected &&
          await manager.refreshAuthKey() == api.RefreshAuthKeyResult.success) {
        response = await send();
      }
      return response;
    }, authenticated: needsAuth);
  }
}
