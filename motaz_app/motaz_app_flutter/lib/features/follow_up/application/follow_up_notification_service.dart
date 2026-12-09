import 'dart:convert';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../data/follow_up_task.dart';
import '../data/follow_up_reminder_preferences.dart';
import 'follow_up_reminder_plan.dart';

class FollowUpNotificationService {
  FollowUpNotificationService._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static bool _pendingOpen = false;
  static void Function()? onTaskOpened;

  static Future<void> initialize({bool requestPermission = true}) async {
    if (!Platform.isAndroid) {
      return;
    }
    if (!_initialized) {
      tz_data.initializeTimeZones();
      final zone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(zone.identifier));
      await _plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_fastika'),
        ),
        onDidReceiveNotificationResponse: (_) {
          if (onTaskOpened == null) {
            _pendingOpen = true;
          } else {
            onTaskOpened!();
          }
        },
      );
      final launch = await _plugin.getNotificationAppLaunchDetails();
      _pendingOpen = launch?.didNotificationLaunchApp ?? false;
      _initialized = true;
      await _plugin.cancel(4101);
      await _plugin.cancel(4102);
    }
    if (requestPermission) {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    }
  }

  static void consumePendingOpen() {
    if (_pendingOpen && onTaskOpened != null) {
      _pendingOpen = false;
      onTaskOpened!();
    }
  }

  static Future<void> notifyForTasks(
    List<FollowUpTask> tasks, {
    DailyReminderTime time = const DailyReminderTime(),
    Future<bool> Function(FollowUpTask)? isCurrentSchedule,
  }) async {
    if (!Platform.isAndroid) {
      return;
    }
    await initialize(requestPermission: false);
    final enabled = await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.areNotificationsEnabled();
    if (enabled == false) {
      await _plugin.cancelAll();
      return;
    }
    final now = DateTime.now();
    final plan = planFollowUpReminders(tasks, now, time: time);
    final desired = {for (final reminder in plan) reminder.id: reminder};
    final existing = {
      for (final reminder in await _plugin.pendingNotificationRequests())
        reminder.id: reminder,
    };
    for (final pending in existing.values) {
      if (_taskKey(pending.payload) != null &&
          !desired.containsKey(pending.id)) {
        await _plugin.cancel(pending.id);
      }
    }
    final activeKeys = tasks
        .where((task) => !(task.snoozedUntil?.isAfter(now) ?? false))
        .map((t) => t.key)
        .toSet();
    for (final active in await _plugin.getActiveNotifications()) {
      final key = _taskKey(active.payload);
      if (key != null && !activeKeys.contains(key) && active.id != null) {
        await _plugin.cancel(active.id!);
      }
    }
    for (final reminder in plan) {
      if (isCurrentSchedule != null &&
          !await isCurrentSchedule(reminder.task)) {
        await _plugin.cancel(reminder.id);
        continue;
      }
      final pending = existing[reminder.id];
      if (pending?.payload == reminder.payload &&
          pending?.body == reminder.body &&
          pending?.title == reminder.task.title) {
        continue;
      }
      final at = reminder.at;
      await _plugin.zonedSchedule(
        reminder.id,
        reminder.task.title,
        reminder.body,
        tz.TZDateTime(tz.local, at.year, at.month, at.day, at.hour, at.minute),
        NotificationDetails(
          android: AndroidNotificationDetails(
            'fastika_follow_up_v2',
            'مهام المتابعة',
            channelDescription: 'تذكيرات العملاء والصلاحية اليومية',
            icon: 'ic_stat_fastika',
            importance: Importance.high,
            priority: Priority.high,
            visibility: NotificationVisibility.private,
            styleInformation: BigTextStyleInformation(reminder.body),
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: reminder.payload,
      );
      if (isCurrentSchedule != null &&
          !await isCurrentSchedule(reminder.task)) {
        await _plugin.cancel(reminder.id);
      }
    }
  }

  static Future<void> cancelAll() async {
    if (!Platform.isAndroid) {
      return;
    }
    await initialize(requestPermission: false);
    await _plugin.cancelAll();
  }

  static Future<void> cancelTask(String taskKey) async {
    if (!Platform.isAndroid) {
      return;
    }
    await initialize(requestPermission: false);
    for (final pending in await _plugin.pendingNotificationRequests()) {
      if (_taskKey(pending.payload) == taskKey) {
        await _plugin.cancel(pending.id);
      }
    }
    for (final active in await _plugin.getActiveNotifications()) {
      if (_taskKey(active.payload) == taskKey && active.id != null) {
        await _plugin.cancel(active.id!);
      }
    }
  }

  static String? _taskKey(String? payload) {
    if (payload == null) {
      return null;
    }
    try {
      return switch (jsonDecode(payload)) {
        {'kind': 'follow-up', 'taskKey': String key} => key,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
}
