import 'dart:async';
import 'dart:io';
import 'package:motaz_app_client/motaz_app_client.dart' as server;
import '../../../core/auth/app_auth_session_manager.dart';

enum SyncFailureKind {
  network,
  serverUnavailable,
  authDeferred,
  authUnverified,
  signInRequired,
  unexpected;

  bool get retryable => switch (this) {
    network || serverUnavailable || authDeferred || authUnverified => true,
    signInRequired || unexpected => false,
  };

  String get message => switch (this) {
    network => 'تعذّر الاتصال بالخادم مؤقتًا. ستتم إعادة المحاولة تلقائيًا.',
    serverUnavailable =>
      'الخادم غير متاح مؤقتًا. ستتم إعادة المحاولة تلقائيًا.',
    authDeferred || authUnverified =>
      'تعذّر التحقق من جلسة المزامنة مؤقتًا. ستتم إعادة المحاولة تلقائيًا.',
    signInRequired => 'بياناتك المحلية متاحة. سجّل الدخول لاستئناف المزامنة.',
    unexpected => 'تعذّر إكمال المزامنة. يمكنك إعادة المحاولة.',
  };
}

SyncFailureKind syncFailureKind(Object error) => switch (error) {
  SocketException() ||
  HttpException() ||
  TimeoutException() ||
  HandshakeException(message: 'Connection terminated during handshake') ||
  server.ServerpodClientException(statusCode: 408) => SyncFailureKind.network,
  // Serverpod's IO client wraps SocketException in a status -1 exception.
  server.ServerpodClientException(statusCode: -1, message: final message)
      when message.startsWith('SocketException:') =>
    SyncFailureKind.network,
  server.ServerpodClientException(statusCode: 429 || (>= 500 && < 600)) =>
    SyncFailureKind.serverUnavailable,
  AuthSessionTemporarilyUnavailable() => SyncFailureKind.authDeferred,
  AuthSessionRejected() => SyncFailureKind.signInRequired,
  server.ServerpodClientException(statusCode: 401) =>
    SyncFailureKind.authUnverified,
  _ => SyncFailureKind.unexpected,
};

bool isTransientSyncFailure(Object error) {
  final kind = syncFailureKind(error);
  return kind.retryable && kind != SyncFailureKind.authUnverified;
}

bool interruptsSyncBatch(Object error) =>
    syncFailureKind(error) != SyncFailureKind.unexpected;

Duration syncRetryDelay(int attempt) =>
    Duration(seconds: 10 * (1 << attempt.clamp(0, 5)));
