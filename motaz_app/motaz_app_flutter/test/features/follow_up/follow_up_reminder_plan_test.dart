import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/features/follow_up/application/follow_up_reminder_plan.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_task.dart';

void main() {
  test(
    'snoozed tasks have no reminder before their date and month ends are clamped',
    () {
      final now = DateTime(2026, 12, 8, 17);
      final until = DateTime(2026, 12, 10, 19);
      final task = FollowUpTask(
        type: FollowUpTaskType.invoiceGap,
        clientId: 'client',
        clientName: 'بقالة طيبة',
        title: 'متابعة',
        message: '',
        priority: 2,
        notificationId: 6001,
        snoozedUntil: until,
      );
      final plan = planFollowUpReminders([task], now);
      expect(plan.first.at, DateTime(2026, 12, 11, 18));
      expect(plan.every((p) => p.at.isAfter(until)), isTrue);
      expect(plan.map((p) => p.at.day).toSet(), hasLength(7));
      expect(
        nextDailyReminder(DateTime(2026, 12, 8, 18, 1)),
        DateTime(2026, 12, 9, 18),
      );
      expect(
        snoozeForMonth(DateTime(2027, 1, 31, 17)),
        DateTime(2027, 2, 28, 17),
      );
    },
  );
  test(
    'plans separate daily notifications at 18:00 without financial amounts',
    () {
      final now = DateTime(2026, 12, 8, 17, 50);
      final tasks = [
        const FollowUpTask(
          type: FollowUpTaskType.creditLimit,
          clientId: 'client',
          clientName: 'بقالة طيبة',
          title: 'تنبيه رصيد عميل',
          message: 'الرصيد 10000 والحد 5000',
          priority: 3,
          amount: 1000000,
          limit: 500000,
          notificationId: 6001,
        ),
        FollowUpTask(
          type: FollowUpTaskType.invoiceGap,
          clientId: 'client',
          clientName: 'بقالة طيبة',
          title: 'متابعة عميل',
          message: '',
          priority: 2,
          notificationId: 6002,
          lastInvoiceDate: DateTime(2026, 12, 1),
        ),
      ];
      final plan = planFollowUpReminders(tasks, now);
      expect(plan, hasLength(14));
      expect(plan.map((p) => p.id).toSet(), hasLength(14));
      expect(plan.every((p) => p.at.hour == 18 && p.at.minute == 0), isTrue);
      expect(plan.first.at, DateTime(2026, 12, 8, 18));
      expect(plan.first.body, contains('بقالة طيبة'));
      expect(plan.first.body, isNot(contains(RegExp(r'\d'))));
      expect(plan[7].body, contains('7 يوم'));
      expect(plan[8].body, contains('8 يوم'));
      final refreshed = planFollowUpReminders(
        tasks,
        now.add(const Duration(minutes: 2)),
      );
      expect(refreshed.map((p) => p.payload), plan.map((p) => p.payload));
      expect(refreshed.map((p) => p.id), plan.map((p) => p.id));
    },
  );
}
