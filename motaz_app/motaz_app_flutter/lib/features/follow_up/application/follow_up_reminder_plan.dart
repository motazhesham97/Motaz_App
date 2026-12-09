import 'dart:convert';

import '../data/follow_up_task.dart';
import '../data/follow_up_reminder_preferences.dart';

DateTime nextDailyReminder(
  DateTime now, {
  DateTime? notBefore,
  DailyReminderTime time = const DailyReminderTime(),
}) {
  final earliest = notBefore != null && notBefore.isAfter(now)
      ? notBefore
      : now;
  var result = DateTime(
    earliest.year,
    earliest.month,
    earliest.day,
    time.hour,
    time.minute,
  );
  if (result.isBefore(earliest) || !result.isAfter(now)) {
    result = DateTime(
      earliest.year,
      earliest.month,
      earliest.day + 1,
      time.hour,
      time.minute,
    );
  }
  return result;
}

DateTime snoozeForMonth(DateTime now) {
  final lastDay = DateTime(now.year, now.month + 2, 0).day;
  return DateTime(
    now.year,
    now.month + 1,
    now.day.clamp(1, lastDay),
    now.hour,
    now.minute,
    now.second,
  );
}

class FollowUpReminder {
  const FollowUpReminder({
    required this.id,
    required this.at,
    required this.task,
    required this.body,
  });
  final int id;
  final DateTime at;
  final FollowUpTask task;
  final String body;
  String get payload => jsonEncode({
    'kind': 'follow-up',
    'taskKey': task.key,
    'episode': task.episodeKey,
    'at': at.toIso8601String(),
  });
}

List<FollowUpReminder> planFollowUpReminders(
  List<FollowUpTask> tasks,
  DateTime now, {
  DailyReminderTime time = const DailyReminderTime(),
}) {
  if (tasks.length > 450) {
    throw StateError('عدد مواعيد المتابعة تجاوز حد جدولة إشعارات الجهاز');
  }
  final days = tasks.isEmpty ? 7 : (450 ~/ tasks.length).clamp(1, 7);
  final result = <FollowUpReminder>[];
  for (final task in tasks) {
    var eligible = task.dueAt;
    if (task.snoozedUntil case final snoozed?) {
      if (eligible == null || snoozed.isAfter(eligible)) {
        eligible = snoozed;
      }
    }
    final first = nextDailyReminder(now, notBefore: eligible, time: time);
    for (var offset = 0; offset < days; offset++) {
      final at = DateTime(
        first.year,
        first.month,
        first.day + offset,
        time.hour,
        time.minute,
      );
      // Eight date slots keep IDs stable as the seven-day window advances.
      final daySlot =
          DateTime.utc(at.year, at.month, at.day).millisecondsSinceEpoch ~/
          Duration.millisecondsPerDay %
          8;
      final body = switch (task.type) {
        FollowUpTaskType.creditLimit =>
          '${task.clientName} وصل إلى سقف الرصيد المحدد. راجعه أو تواصل معه.',
        FollowUpTaskType.invoiceGap =>
          task.lastInvoiceDate == null
              ? '${task.clientName} لا توجد له فاتورة. راجعه أو تواصل معه.'
              : '${task.clientName} مر على آخر فاتورة له ${at.difference(task.lastInvoiceDate!).inDays} يوم. راجعه أو تواصل معه.',
        FollowUpTaskType.expiredProduct =>
          '${task.productName ?? 'المنتج'} لدى ${task.clientName} انتهت مدة صلاحيته المحددة. راجع البضاعة معه.',
      };
      result.add(
        FollowUpReminder(
          id: (task.notificationId ?? 6000) * 16 + daySlot,
          at: at,
          task: task,
          body: body,
        ),
      );
    }
  }
  return result;
}
