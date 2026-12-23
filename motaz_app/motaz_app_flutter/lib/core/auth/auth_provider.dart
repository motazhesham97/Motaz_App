import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:motaz_app_client/motaz_app_client.dart';

import '../logging/app_logger.dart';
import '../server/local_server_launcher.dart';
import '../server/server_client_provider.dart';
import 'app_auth_session_manager.dart';
import 'auth_state.dart';
import 'local_owner_access.dart';

const _hasAccountKey = 'motaz_has_account';

class AuthController extends ChangeNotifier {
  AuthController({
    required dynamic client,
    required dynamic sessionManager,
    LocalServerLauncher? localServerLauncher,
  }) : _client = client,
       _sessionManager = sessionManager,
       _localServerLauncher = localServerLauncher;

  final dynamic _client;
  final dynamic _sessionManager;
  final LocalServerLauncher? _localServerLauncher;

  AuthState _state = const AuthInitial();
  AuthState get state => _state;

  Future<void>? _initialization;
  bool _disposed = false;
  int _authRevision = 0;

  Future<void> initialize() => _initialization ??= _restoreLocalSession();

  Future<void> _restoreLocalSession() async {
    final revision = _authRevision;
    final prefs = await SharedPreferences.getInstance();
    final local = LocalOwnerAccess(prefs);
    var canValidate = false;
    try {
      await _sessionManager.restore();
      final session = _sessionManager.authInfo;
      if (session != null) {
        if (_sessionManager is! AppAuthSessionManager ||
            _sessionManager.localOwner == null) {
          await local.migrate(session);
        }
        canValidate = local.accepts(session);
      }
    } catch (error) {
      AppLogger.auth.warning(
        'Sync session restore failed (${error.runtimeType}).',
      );
    }
    if (!_isCurrentAuthRevision(revision)) return;

    if (local.active) {
      _state = AuthAuthenticated(local.email!);
      AppLogger.auth.info('Local owner restored; sync session: $canValidate.');
    } else {
      _state = AuthUnauthenticated(
        hasAccount:
            (prefs.getBool(_hasAccountKey) ?? false) ||
            local.email != null ||
            local.ownerId != null,
      );
    }
    notifyListeners();
    if (canValidate || !local.active) {
      unawaited(_refreshAuthStateInBackground(prefs, revision));
    }
  }

  bool _isCurrentAuthRevision(int revision) =>
      !_disposed && revision == _authRevision;

  Future<void> _refreshAuthStateInBackground(
    SharedPreferences prefs,
    int revision,
  ) async {
    try {
      await _waitForLocalServerIfNeeded();
      if (!_isCurrentAuthRevision(revision)) return;

      if (_state is AuthAuthenticated) {
        await _sessionManager.validateAuthentication(
          timeout: const Duration(seconds: 8),
        );
        return;
      }

      final bool hasAccount = await _client.auth.hasOwnerAccount().timeout(
        const Duration(seconds: 8),
      );
      if (!_isCurrentAuthRevision(revision)) return;
      await prefs.setBool(_hasAccountKey, hasAccount);
      if (!_isCurrentAuthRevision(revision)) return;
      final state = _state;
      if (state is AuthUnauthenticated && state.hasAccount != hasAccount) {
        _state = AuthUnauthenticated(hasAccount: hasAccount);
        notifyListeners();
      }
    } catch (error) {
      // Connectivity, timeouts and server failures must not revoke local access.
      AppLogger.auth.info(
        'Background auth check unavailable; retaining local state '
        '(${error.runtimeType}).',
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<bool> register(String email, String password) async {
    _authRevision++;
    final normalizedEmail = email.trim();

    try {
      await _client.auth.registerOwner(
        email: normalizedEmail,
        password: password,
      );

      final success = await signIn(normalizedEmail, password);

      if (!success) {
        _state = const AuthUnauthenticated(
          hasAccount: true,
          errorMessage: 'تم إنشاء الحساب لكن تعذر تسجيل الدخول',
        );
        notifyListeners();
      }

      return success;
    } catch (error, stackTrace) {
      AppLogger.auth.warning(
        'Registration failed: $error\n$stackTrace',
      );

      if (_isOwnerAlreadyExistsError(error)) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_hasAccountKey, true);

        _state = const AuthUnauthenticated(
          hasAccount: true,
          errorMessage: 'يوجد حساب مالك بالفعل',
        );
        notifyListeners();
        return false;
      }

      _state = AuthUnauthenticated(
        hasAccount: false,
        errorMessage: _userFacingError(error),
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> signIn(
    String email,
    String password, {
    bool syncOnly = false,
  }) async {
    final revision = ++_authRevision;
    final normalizedEmail = email.trim();
    final previous = _state;

    try {
      final prefs = await SharedPreferences.getInstance();
      final local = LocalOwnerAccess(prefs);
      if (syncOnly &&
          (previous is! AuthAuthenticated ||
              previous.email != normalizedEmail)) {
        return false;
      }
      final authSuccess = await _client.emailIdp.login(
        email: normalizedEmail,
        password: password,
      );
      if (!_isCurrentAuthRevision(revision)) return false;
      if (syncOnly && !local.accepts(authSuccess)) {
        AppLogger.auth.warning('Sync login did not match the local owner.');
        return false;
      }

      final manager = _sessionManager;
      if (manager is AppAuthSessionManager && manager.localOwner != null) {
        await manager.saveLogin(authSuccess, normalizedEmail);
      } else {
        await manager.updateSignedInUser(authSuccess);
        await local.grant(authSuccess, normalizedEmail);
      }
      await prefs.setBool(_hasAccountKey, true);
      if (!_isCurrentAuthRevision(revision)) return false;
      _state = AuthAuthenticated(normalizedEmail);
      notifyListeners();
      return true;
    } catch (error) {
      AppLogger.auth.warning('Sign-in failed (${error.runtimeType}).');
      if (syncOnly || !_isCurrentAuthRevision(revision)) return false;
      _state = AuthUnauthenticated(
        hasAccount: true,
        errorMessage: _userFacingError(
          error,
          fallback: 'فشل تسجيل الدخول',
        ),
      );
      notifyListeners();
      return false;
    }
  }

  Future<void> signOut() async {
    final revision = ++_authRevision;
    final prefs = await SharedPreferences.getInstance();
    if (!_isCurrentAuthRevision(revision)) return;
    final manager = _sessionManager;
    if (manager is! AppAuthSessionManager || manager.localOwner == null) {
      await LocalOwnerAccess(prefs).revoke();
    }
    try {
      await manager.signOutDevice();
    } catch (error) {
      AppLogger.auth.warning('Sign-out failed (${error.runtimeType}).');
      if (!_isCurrentAuthRevision(revision)) return;
      await LocalOwnerAccess(prefs).revoke();
    }
    if (!_isCurrentAuthRevision(revision)) return;
    _state = const AuthUnauthenticated(hasAccount: true);
    notifyListeners();
  }

  Future<void> _waitForLocalServerIfNeeded() async {
    final launcher = _localServerLauncher;
    if (launcher == null || !launcher.shouldAutoStart) return;

    final ready = await launcher.ensureReady(
      timeout: const Duration(seconds: 30),
      pollInterval: const Duration(milliseconds: 500),
    );
    if (!ready) {
      AppLogger.auth.info(
        'Local Serverpod was not ready before auth session initialization.',
      );
    }
  }

  bool _isOwnerAlreadyExistsError(Object error) {
    final message = error.toString().toLowerCase();

    return message.contains('owner_already_exists') ||
        message.contains('owner already exists') ||
        message.contains('يوجد حساب مالك');
  }

  String _userFacingError(
    Object error, {
    String fallback = 'فشل إنشاء الحساب',
  }) {
    if (error is ServerpodClientBadRequest) {
      return 'الطلب غير صالح: ${error.message}';
    }

    if (error is ServerpodClientUnauthorized) {
      return 'فشل التحقق من الجلسة';
    }

    if (error is ServerpodClientForbidden) {
      return 'ليس لديك صلاحية لإجراء هذه العملية';
    }

    if (error is ServerpodClientNotFound) {
      return 'تعذر العثور على مسار الخادم المطلوب';
    }

    if (error is ServerpodClientInternalServerError) {
      return 'حدث خطأ داخلي في الخادم أثناء تنفيذ الطلب';
    }

    if (error is ServerpodClientException) {
      return 'فشل الطلب من الخادم: ${error.message}';
    }

    final message = error.toString().toLowerCase();

    if (message.contains('invalidcredentials')) {
      return 'البريد الإلكتروني أو كلمة المرور غير صحيحة';
    }

    if (message.contains('timeout')) {
      final host = _clientHost();

      return host == null
          ? 'استغرق الخادم وقتا طويلا للرد. اترك Serverpod يعمل ثم أعد المحاولة.'
          : 'استغرق الخادم وقتا طويلا للرد: $host\nاترك Serverpod يعمل ثم أعد المحاولة.';
    }

    if (message.contains('socketexception') ||
        message.contains('failed host lookup') ||
        message.contains('connection refused') ||
        message.contains('connection closed') ||
        message.contains('timeout')) {
      final host = _clientHost();

      return host == null
          ? 'تعذر الوصول إلى الخادم. تحقق من تشغيل Serverpod أو من ملف config.json بجانب التطبيق.'
          : 'تعذر الوصول إلى الخادم: $host\nتحقق من تشغيل Serverpod أو من ملف config.json بجانب التطبيق.';
    }

    if (message.contains('no such method')) {
      return 'حدث خطأ في إدارة جلسة تسجيل الدخول داخل التطبيق';
    }

    return fallback;
  }

  String? _clientHost() {
    try {
      final host = (_client.host as String?)?.trim();

      if (host == null || host.isEmpty) {
        return null;
      }

      return host;
    } catch (_) {
      return null;
    }
  }
}

final authControllerProvider = ChangeNotifierProvider<AuthController>((ref) {
  final controller = AuthController(
    client: ref.watch(serverpodClientProvider),
    sessionManager: ref.watch(sessionManagerProvider),
    localServerLauncher: ref.watch(localServerLauncherProvider),
  );

  controller.initialize();

  return controller;
});

final authStateProvider = Provider<AuthState>((ref) {
  return ref.watch(authControllerProvider).state;
});
