import 'dart:async';
import 'dart:io';
import 'package:motaz_app_client/motaz_app_client.dart' as server;
import '../../../core/auth/app_auth_session_manager.dart';

bool isTransientSyncFailure(Object error) => switch (error) {
  SocketException() ||
  HttpException() ||
  TimeoutException() ||
  AuthSessionTemporarilyUnavailable() => true,
  server.ServerpodClientException(
    statusCode: 408 || 429 || (>= 500 && < 600),
  ) =>
    true,
  _ => false,
};

Duration syncRetryDelay(int attempt) =>
    Duration(seconds: 10 * (1 << attempt.clamp(0, 5)));
