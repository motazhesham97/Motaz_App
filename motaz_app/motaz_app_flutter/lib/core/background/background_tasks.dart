import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart'
    as auth;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../auth/app_auth_session_manager.dart';
import '../auth/auth_session_guard.dart';
import '../auth/local_owner_access.dart';
import '../auth/shared_preferences_auth_storage.dart';
import '../database/app_database.dart';
import '../database/device_service.dart';
import '../logging/app_logger.dart';
import '../server/app_config.dart';
import '../server/app_server_client.dart';
import '../server/local_server_launcher.dart';
import '../connectivity/connectivity_provider.dart';
import '../../features/follow_up/application/follow_up_notification_service.dart';
import '../../features/follow_up/application/follow_up_reminder_service.dart';
import '../../features/follow_up/data/follow_up_repository.dart';
import '../../features/profit_distribution/data/distribution_repository.dart';
import '../../features/profit_distribution/data/profit_engine.dart';
import '../../features/returns/data/return_repository.dart';
import '../../features/sync/application/sync_coordinator.dart';
import '../../features/sync/domain/sync_failure.dart';
import '../../features/sync/domain/sync_state.dart';

@pragma('vm:entry-point')
void backgroundTaskDispatcher() {
  Workmanager().executeTask((task, inputData) => runBackgroundTask(task));
}

class BackgroundTasks {
  static const syncTask = 'fastika.sync';
  static const reminderTask = 'fastika.reminders';
  static bool _initialized = false;
  static Future<void>? _initializing;
  static bool? _supportsExpedited;

  static Future<void> initialize() {
    if (!Platform.isAndroid || _initialized) {
      return Future<void>.value();
    }
    return _initializing ??= _initialize();
  }

  static Future<void> _initialize() async {
    try {
      await Workmanager().initialize(backgroundTaskDispatcher);
      await registerPeriodicWork(Workmanager());
      _initialized = true;
    } finally {
      _initializing = null;
    }
  }

  static Future<void> registerPeriodicWork(Workmanager scheduler) async {
    await scheduler.registerPeriodicTask(
      'fastika.sync.periodic',
      syncTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(seconds: 30),
    );
    // This worker deliberately has NO network constraint: reminders are local.
    await scheduler.registerPeriodicTask(
      'fastika.reminders.periodic',
      reminderTask,
      frequency: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  static Future<void> requestSync() async {
    if (!Platform.isAndroid) {
      return;
    }
    await initialize();
    _supportsExpedited ??=
        (await DeviceInfoPlugin().androidInfo).version.sdkInt >= 31;
    await enqueueSync(Workmanager(), expedited: _supportsExpedited!);
  }

  static Future<void> enqueueSync(
    Workmanager scheduler, {
    bool expedited = true,
  }) async {
    await scheduler.registerOneOffTask(
      'fastika.sync.pending',
      syncTask,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.keep,
      outOfQuotaPolicy: expedited
          ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest
          : null,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(seconds: 30),
    );
  }

  static Future<void> requestReminders() async {
    if (!Platform.isAndroid) {
      return;
    }
    await initialize();
    await Workmanager().registerOneOffTask(
      'fastika.reminders.refresh',
      reminderTask,
      existingWorkPolicy: ExistingWorkPolicy.keep,
    );
  }
}

Future<bool> runBackgroundTask(String task) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (task != BackgroundTasks.syncTask &&
      task != BackgroundTasks.reminderTask) {
    return true;
  }
  await AppLogger.initialize();
  final db = AppDatabase.connect();
  AppServerClient? client;
  SyncCoordinator? coordinator;
  try {
    final config = await AppConfig.load();
    client = AppServerClient(
      config.effectiveApiUrl,
      connectionTimeout: const Duration(seconds: 30),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final localOwner = LocalOwnerAccess(prefs);
    final session = AppAuthSessionManager(
      localOwner: localOwner,
      guard: AuthSessionGuard(database: db),
      caller: auth.Caller(client),
      storage: auth.KeyValueClientAuthSuccessStorage(
        keyValueStorage: SharedPreferencesAuthStorage(prefs),
      ),
    );
    client.authKeyProvider = session;
    try {
      await session.restore();
    } on AuthSessionRejected {
      // Never send this device's transactions under another owner's session.
    }
    if (!localOwner.active) {
      await FollowUpNotificationService.cancelAll();
      return true;
    }
    if (task == BackgroundTasks.syncTask &&
        session.authInfo != null &&
        localOwner.accepts(session.authInfo!)) {
      coordinator = SyncCoordinator(
        db: db,
        serverClient: client,
        deviceService: DeviceService(db),
        distributionRepository: DistributionRepository(db, ProfitEngine(db)),
        connectivityStream: const Stream<ConnectivityStatus>.empty(),
        localServerLauncher: LocalServerLauncher(config),
        sessionManager: session,
      );
      await coordinator.runSyncCycle();
    }
    final repository = FollowUpRepository(db, ReturnRepository(db));
    final refreshed = await FollowUpReminderService(db, repository).refresh();
    // Waiting for user action is not a WorkManager retry condition.
    return refreshed &&
        (coordinator == null ||
            coordinator.currentState.status == SyncPhase.idle ||
            coordinator.currentState.failure == SyncFailureKind.signInRequired);
  } catch (error, stackTrace) {
    AppLogger.sync.warning(
      'Background task deferred: $task',
      error,
      stackTrace,
    );
    return false;
  } finally {
    coordinator?.dispose();
    client?.close();
    await db.close();
  }
}
