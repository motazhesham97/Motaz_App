import 'dart:async';

import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart';

import 'auth_session_guard.dart';
export 'auth_session_guard.dart' show AuthSessionTemporarilyUnavailable;

class _SessionOperation {
  _SessionOperation(this.revision, this.expected);
  final int revision;
  AuthSuccess? expected;
}

class AppAuthSessionManager extends ClientAuthSessionManager {
  AppAuthSessionManager({
    required super.caller,
    required super.storage,
    AuthSessionGuard? guard,
  }) : _guard = guard ?? AuthSessionGuard();

  final AuthSessionGuard _guard;
  final Object _operationKey = Object();
  final Object _skipRefreshKey = Object();
  final Object _logoutHeaderKey = Object();
  int _sessionRevision = 0;
  JwtAuthKeyProvider? _jwtProvider;

  _SessionOperation? get _operation =>
      Zone.current[_operationKey] as _SessionOperation?;
  bool get _isStale =>
      _operation != null && _operation!.revision != _sessionRevision;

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
  Future<void> restore() => _guard.storage.run(() => super.restore());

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
    if (logoutAuth is AuthSuccess &&
        logoutAuth.authStrategy == AuthStrategy.jwt.name) {
      return wrapAsBearerAuthHeaderValue(logoutAuth.token);
    }
    if (Zone.current[_skipRefreshKey] != true) {
      final result = await refreshAuthKey();
      if (result == RefreshAuthKeyResult.failedOther) {
        throw const AuthSessionTemporarilyUnavailable();
      }
      if (result == RefreshAuthKeyResult.failedUnauthorized) {
        throw const ServerpodClientException('Authentication required', 401);
      }
    }
    if (authInfo?.authStrategy == AuthStrategy.jwt.name) {
      return authInfo == null
          ? null
          : wrapAsBearerAuthHeaderValue(authInfo!.token);
    }
    return super.authHeaderValue;
  }

  @override
  Future<RefreshAuthKeyResult> refreshAuthKey({bool force = false}) {
    Future<RefreshAuthKeyResult> refresh() async {
      if (_isStale || !await _guard.refresh.isOwner()) {
        throw const AuthSessionTemporarilyUnavailable();
      }
      final result = await super.refreshAuthKey(force: force);
      if (_isStale) {
        return RefreshAuthKeyResult.skipped;
      }
      if (result == RefreshAuthKeyResult.failedUnauthorized) {
        final latest = await storage.get();
        if (!_sameSession(latest, _operation?.expected)) {
          await restore();
          throw const AuthSessionTemporarilyUnavailable();
        }
      }
      return result;
    }

    return _operation == null ? _withCurrentSession(refresh) : refresh();
  }

  @override
  Future<bool> validateAuthentication({Duration? timeout}) {
    final validation = _withCurrentSession(() async {
      if (!isAuthenticated) {
        return true;
      }
      final result = await refreshAuthKey();
      if (_isStale) {
        return true;
      }
      if (result == RefreshAuthKeyResult.failedOther) {
        throw const AuthSessionTemporarilyUnavailable();
      }
      if (result == RefreshAuthKeyResult.failedUnauthorized ||
          !await caller.status.isSignedIn()) {
        // Rejection is not a user-initiated logout request. Clear only the exact
        // session checked, without a second request that could revoke a new one.
        await updateSignedInUser(null);
      }
      return true;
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
