import '../../../core/database/app_database.dart';
import '../../../core/logging/app_logger.dart';
import '../../sync/application/sync_execution_lease.dart';
import '../data/follow_up_repository.dart';
import '../data/follow_up_reminder_preferences.dart';
import '../data/follow_up_task.dart';
import 'follow_up_notification_service.dart';

class FollowUpReminderService {
  FollowUpReminderService(
    this.db,
    this.repository, {
    FollowUpReminderPreferences? preferences,
    Future<void> Function(
      List<FollowUpTask>,
      DailyReminderTime,
      Future<bool> Function(FollowUpTask),
    )?
    schedule,
  }) : preferences = preferences ?? FollowUpReminderPreferences(),
       _schedule = schedule;
  final AppDatabase db;
  final FollowUpRepository repository;
  final FollowUpReminderPreferences preferences;
  final Future<void> Function(
    List<FollowUpTask>,
    DailyReminderTime,
    Future<bool> Function(FollowUpTask),
  )?
  _schedule;

  Future<void> _refreshSchedule() async {
    final tasks = await repository.loadTasks(includeUpcoming: true);
    final time = await preferences.load();
    if (_schedule case final schedule?) {
      await schedule(tasks, time, repository.isCurrentSchedule);
    } else {
      await FollowUpNotificationService.notifyForTasks(
        tasks,
        time: time,
        isCurrentSchedule: repository.isCurrentSchedule,
      );
    }
  }

  Future<bool> updateTime(DailyReminderTime time) async {
    final lease = SyncExecutionLease(db, name: 'reminders');
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!await lease.acquire()) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('تجري جدولة التنبيهات الآن. أعد المحاولة بعد قليل.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    try {
      await preferences.save(time);
      try {
        await _refreshSchedule();
        return true;
      } catch (error, stackTrace) {
        AppLogger.sync.warning(
          'Reminder time saved; schedule refresh deferred',
          error,
          stackTrace,
        );
        return false;
      }
    } finally {
      await lease.release();
    }
  }

  Future<bool> refresh() async {
    final lease = SyncExecutionLease(db, name: 'reminders');
    if (!await lease.acquire()) {
      return false;
    }
    try {
      await _refreshSchedule();
      return true;
    } finally {
      await lease.release();
    }
  }
}
