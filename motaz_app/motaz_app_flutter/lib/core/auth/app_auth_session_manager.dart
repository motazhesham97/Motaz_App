import 'dart:async';

import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart';

import '../logging/app_logger.dart';
import 'auth_session_guard.dart';
import 'local_owner_access.dart';
export 'auth_session_guard.dart' show AuthSessionTemporarilyUnavailable;

class _SessionOperation {
  _SessionOperation(this.revision, this.expected);
  final int revision;
  AuthSuccess? expected;
}

class AuthSessionRejected implements Exception {
  const AuthSessionRejected();
}

class _AuthenticatedRequest {
  _AuthenticatedRequest(this.revision);
  final int revision;
  AuthSuccess? sent;
  bool recovered = false;
}

class AppAuthSessionManager extends ClientAuthSessionManager {
  AppAuthSessionManager({
    required super.caller,
    required super.storage,
    AuthSessionGuard? guard,
    this.localOwner,
  }) : _guard = guard ?? AuthSessionGuard();

  final AuthSessionGuard _guard;
  final LocalOwnerAccess? localOwner;
  final Object _operationKey = Object();
  final Object _skipRefreshKey = Object();
  final Object _logoutHeaderKey = Object();
  final Object _requestKey = Object();
  int _sessionRevision = 0;
  JwtAuthKeyProvider? _jwtProvider;

  _SessionOperation? get _operation =>
      Zone.current[_operationKey] as _SessionOperation?;
  bool get _isStale =>
      _operation != null && _operation!.revision != _sessionRevision;
  _AuthenticatedRequest? get _request =>
      Zone.current[_requestKey] as _AuthenticatedRequest?;

  Future<T> runRequest<T>(
    Future<T> Function() action, {
    required bool authenticated,
  }) => runZoned(
    action,
    zoneValues: {
      _requestKey: authenticated
          ? _AuthenticatedRequest(_sessionRevision)
          : null,
      if (!authenticated) _skipRefreshKey: true,
    },
  );

  static bool _sameSession(AuthSuccess? first, AuthSuccess? second) =>
      first?.token == second?.token &&
      first?.refreshToken == second?.refreshToken;

  @override
  ClientAuthKeyProvider? get authKeyProviderDelegate {
    if (authInfo?.authStrategy != AuthStrategy.jwt.name) {
      return super.authKeyProviderDelegate;
    }
    // Reload once under the shared refresh lock. The SDK's ordinary delegate
    // reloads during refresh, which can attach an old request to a new login.
    return _jwtProvider ??= JwtAuthKeyProvider(
      getAuthInfo: () async =>
          _isStale ? null : (_operation?.expected ?? authInfo),
      onRefreshAuthInfo: updateSignedInUser,
      refreshEndpoint: caller.client
          .getEndpointOfType<EndpointRefreshJwtTokens>(),
    );
  }

  @override
  Future<void> restore() => _guard.storage.run(() async {
    await super.restore();
    // SharedPreferencesAuthStorage reloads the shared snapshot on every read.
    await localOwner?.migrate(authInfo);
    final saved = authInfo;
    if (saved != null && localOwner?.accepts(saved) == false) {
      throw const AuthSessionRejected();
    }
  });

  Future<void> saveLogin(AuthSuccess session, String email) =>
      _guard.storage.run(() async {
        await updateSignedInUser(session);
        await localOwner?.grant(session, email);
      });

  Future<T> _withCurrentSession<T>(Future<T> Function() action) {
    final revision = _sessionRevision;
    return _guard.refresh.run(() async {
      if (revision != _sessionRevision) {
        throw const AuthSessionTemporarilyUnavailable();
      }
      await restore();
      if (revision != _sessionRevision) {
        throw const AuthSessionTemporarilyUnavailable();
      }
      final operation = _SessionOperation(revision, authInfo);
      return runZoned(action, zoneValues: {_operationKey: operation});
    });
  }

  @override
  Future<String?> get authHeaderValue async {
    final logoutAuth = Zone.current[_logoutHeaderKey];
    if (logoutAuth is AuthSuccess) {
      return wrapAsBearerAuthHeaderValue(logoutAuth.token);
    }
    final request = _request;
    if (request != null && request.revision != _sessionRevision) {
      throw const AuthSessionTemporarilyUnavailable();
    }
    final skipRefresh = Zone.current[_skipRefreshKey] == true;
    if (!skipRefresh && request != null && request.recovered) {
      final sent = request.sent;
      return sent == null ? null : wrapAsBearerAuthHeaderValue(sent.token);
    }
    if (!skipRefresh) {
      await _withCurrentSession(() async {
        await _refreshForUse();
        request?.sent = _operation?.expected ?? authInfo;
      });
    }
    if (_isStale || (request != null && request.revision != _sessionRevision)) {
      throw const AuthSessionTemporarilyUnavailable();
    }
    final session = skipRefresh || request == null ? authInfo : request.sent;
    return session == null ? null : wrapAsBearerAuthHeaderValue(session.token);
  }

  @override
  Future<RefreshAuthKeyResult> refreshAuthKey({bool force = false}) async {
    // The unary SDK calls this after an HTTP 401. Retry with one fresh token
    // only if it still belongs to the exact session that sent the request.
    final request = _request;
    if (Zone.current[_skipRefreshKey] == true) {
      return RefreshAuthKeyResult.skipped;
    }
    if (request == null) {
      Future<RefreshAuthKeyResult> action() => _refreshForUse(force: force);
      return _operation == null ? _withCurrentSession(action) : action();
    }
    final sent = request.sent;
    if (request.recovered || sent == null) {
      return RefreshAuthKeyResult.skipped;
    }
    return _withCurrentSession(() async {
      if (request.revision != _sessionRevision ||
          !_sameSession(sent, _operation?.expected)) {
        throw const AuthSessionTemporarilyUnavailable();
      }
      request.recovered = true;
      if (sent.authStrategy == AuthStrategy.session.name) {
        await _confirmServerSession();
        throw const AuthSessionTemporarilyUnavailable();
      }
      final result = await _refreshForUse(force: true);
      if (result == RefreshAuthKeyResult.success) {
        request.sent = _operation?.expected;
      }
      return result;
    });
  }

  Future<RefreshAuthKeyResult> _refreshForUse({bool force = false}) async {
    if (_isStale || !await _guard.refresh.isOwner()) {
      throw const AuthSessionTemporarilyUnavailable();
    }
    final result = await runZoned(
      () => super.refreshAuthKey(force: force),
      zoneValues: {_skipRefreshKey: true},
    );
    if (_isStale || result == RefreshAuthKeyResult.failedOther) {
      throw const AuthSessionTemporarilyUnavailable();
    }
    if (result == RefreshAuthKeyResult.failedUnauthorized) {
      // updateSignedInUser checks the stored session again under its lock.
      await updateSignedInUser(null);
      if (_isStale) throw const AuthSessionTemporarilyUnavailable();
      AppLogger.auth.warning(
        'Sync refresh credential rejected; local owner access unchanged.',
      );
      throw const AuthSessionRejected();
    }
    return result;
  }

  // A protected endpoint's 401 alone does not prove the device was revoked.
  // Only a negative response from the session status endpoint can clear it.
  Future<void> _confirmServerSession() async {
    final active = await runZoned(
      () => caller.status.isSignedIn(),
      zoneValues: {_skipRefreshKey: true},
    );
    if (active) return;
    await updateSignedInUser(null);
    if (_isStale) throw const AuthSessionTemporarilyUnavailable();
    AppLogger.auth.info('Device session no longer valid on the server.');
    throw const AuthSessionRejected();
  }

  Future<bool> _checkAccessToken() async {
    try {
      return await runZoned(
        () => caller.status.isSignedIn(),
        zoneValues: {_skipRefreshKey: true},
      );
    } on ServerpodClientException catch (error) {
      if (error.statusCode != 401) rethrow;
      return false;
    }
  }

  @override
  Future<bool> validateAuthentication({Duration? timeout}) {
    final validation = _withCurrentSession(() async {
      if (!isAuthenticated) {
        return true;
      }
      try {
        if (authInfo?.authStrategy == AuthStrategy.session.name) {
          await _confirmServerSession();
          return true;
        }
        final refreshed = await _refreshForUse();
        if (await _checkAccessToken()) return true;
        if (refreshed != RefreshAuthKeyResult.success &&
            await _refreshForUse(force: true) == RefreshAuthKeyResult.success &&
            await _checkAccessToken()) {
          return true;
        }
        // Access rejection alone cannot tell us that the refresh token expired.
        throw const AuthSessionTemporarilyUnavailable();
      } on AuthSessionRejected {
        return true;
      }
    });
    // A caller's timeout must not release the lock while the RPC still runs.
    return timeout == null ? validation : validation.timeout(timeout);
  }

  @override
  Future<void> updateSignedInUser(AuthSuccess? authInfo) async {
    final operation = _operation;
    if (operation == null) {
      _sessionRevision++;
    }
    await _guard.storage.run(() async {
      if (_isStale || !await _guard.storage.isOwner()) {
        return;
      }
      if (operation != null) {
        if (!await _guard.refresh.isOwner() ||
            !_sameSession(await storage.get(), operation.expected)) {
          throw const AuthSessionTemporarilyUnavailable();
        }
      }
      await runZoned(
        () => super.updateSignedInUser(authInfo),
        zoneValues: {_skipRefreshKey: true},
      );
      if (operation != null) {
        operation.expected = authInfo;
      }
    });
  }

  Future<bool> _explicitSignOut({required bool allDevices}) async {
    final revision = ++_sessionRevision;
    AuthSuccess? toRevoke;
    // Persist logout before any network wait. In-flight refreshes must see the
    // cleared storage, even when their token rotated just before this action.
    await _guard.storage.run(() async {
      if (revision != _sessionRevision) {
        return;
      }
      await localOwner?.revoke();
      await super.restore();
      toRevoke = authInfo;
      await runZoned(
        () => super.updateSignedInUser(null),
        zoneValues: {_skipRefreshKey: true},
      );
    });
    if (toRevoke == null) {
      return true;
    }
    return runZoned(() async {
      try {
        if (allDevices) {
          await caller.status.signOutAllDevices();
        } else {
          await caller.status.signOutDevice();
        }
        return true;
      } catch (_) {
        return false;
      }
    }, zoneValues: {_logoutHeaderKey: toRevoke, _skipRefreshKey: true});
  }

  @override
  Future<bool> signOutDevice() => _explicitSignOut(allDevices: false);

  @override
  Future<bool> signOutAllDevices() => _explicitSignOut(allDevices: true);
}
