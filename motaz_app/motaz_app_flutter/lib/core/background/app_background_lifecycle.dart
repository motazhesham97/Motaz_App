import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_provider.dart';
import '../auth/auth_state.dart';
import '../database/database_provider.dart';
import '../logging/app_logger.dart';
import '../router/app_router.dart';
import '../server/server_client_provider.dart';
import '../connectivity/connectivity_provider.dart';
import '../../features/follow_up/application/follow_up_notification_service.dart';
import '../../features/follow_up/application/follow_up_providers.dart';
import '../../features/follow_up/application/follow_up_reminder_service.dart';
import '../../features/sync/application/sync_providers.dart';
import 'background_tasks.dart';

class AppBackgroundLifecycle extends ConsumerStatefulWidget {
  const AppBackgroundLifecycle({required this.child, super.key});
  final Widget child;
  @override
  ConsumerState<AppBackgroundLifecycle> createState() =>
      _AppBackgroundLifecycleState();
}

class _AppBackgroundLifecycleState extends ConsumerState<AppBackgroundLifecycle>
    with WidgetsBindingObserver {
  bool _refreshing = false;
  bool _refreshAgain = false;
  Map<String, int>? _tableVersions;
  bool _resuming = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_resume());
    });
  }

  void _openFollowUp() {
    if (mounted) ref.read(appRouterProvider).go('/follow-up');
  }

  Future<void> _resume() async {
    if (!mounted || _resuming) return;
    _resuming = true;
    try {
      await ref.read(sessionManagerProvider).restore();
    } catch (error, stackTrace) {
      AppLogger.auth.info(
        'Could not reload background credentials',
        error,
        stackTrace,
      );
    } finally {
      _resuming = false;
    }
    if (!mounted) return;
    // A separate background engine cannot publish into this Drift connection.
    unawaited(_refreshChangedTables());
    ref.invalidate(connectivityProvider);
    if (ref.read(authControllerProvider).state is AuthAuthenticated) {
      final coordinator = ref.read(syncCoordinatorProvider);
      await coordinator.refreshPersistedState();
      if (!mounted) return;
      coordinator.requestSync();
      unawaited(_refreshReminders());
    }
  }

  Future<void> _refreshChangedTables() async {
    final db = ref.read(appDatabaseProvider);
    try {
      final versions = await db.tableRevisions();
      if (!mounted) return;
      final previous = _tableVersions;
      _tableVersions = versions;
      if (previous != null) {
        final changed = {
          for (final entry in versions.entries)
            if (previous[entry.key] != entry.value) TableUpdate(entry.key),
        };
        if (changed.isNotEmpty) db.notifyUpdates(changed);
      }
    } catch (error, stackTrace) {
      AppLogger.database.warning(
        'Could not refresh background changes',
        error,
        stackTrace,
      );
    }
  }

  Future<void> _refreshReminders() async {
    if (!Platform.isAndroid) return;
    if (_refreshing) {
      _refreshAgain = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshAgain = false;
        if (!mounted ||
            ref.read(authControllerProvider).state is! AuthAuthenticated) {
          await FollowUpNotificationService.cancelAll();
          return;
        }
        await BackgroundTasks.initialize();
        final repository = ref.read(followUpRepositoryProvider);
        if (!mounted) return;
        if (ref.read(authControllerProvider).state is! AuthAuthenticated) {
          await FollowUpNotificationService.cancelAll();
          return;
        }
        final refreshed = await FollowUpReminderService(
          ref.read(appDatabaseProvider),
          repository,
        ).refresh();
        if (!refreshed) await BackgroundTasks.requestReminders();
      } while (_refreshAgain && mounted);
    } catch (error, stackTrace) {
      AppLogger.sync.warning(
        'Could not refresh local reminder schedule',
        error,
        stackTrace,
      );
    } finally {
      _refreshing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_resume());
    } else if (state == AppLifecycleState.paused) {
      unawaited(
        BackgroundTasks.requestSync().catchError((Object error) {
          AppLogger.sync.warning('Could not hand off background sync: $error');
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authControllerProvider, (_, next) {
      if (next.state is AuthAuthenticated) {
        unawaited(_resume());
      } else {
        unawaited(_refreshReminders());
      }
    });
    ref.listen(followUpTasksProvider, (_, next) {
      if (next.hasValue) unawaited(_refreshReminders());
    });
    FollowUpNotificationService.onTaskOpened = _openFollowUp;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FollowUpNotificationService.consumePendingOpen();
    });
    return widget.child;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FollowUpNotificationService.onTaskOpened = null;
    super.dispose();
  }
}
