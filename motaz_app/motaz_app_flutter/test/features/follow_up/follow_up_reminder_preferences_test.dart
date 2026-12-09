import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_reminder_preferences.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_repository.dart';
import 'package:motaz_app_flutter/features/follow_up/application/follow_up_reminder_plan.dart';
import 'package:motaz_app_flutter/features/follow_up/application/follow_up_reminder_service.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_task.dart';
import 'package:motaz_app_flutter/features/returns/data/return_repository.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'saves hour and minute and a fresh background preferences instance reads them',
    () async {
      final prefs = FollowUpReminderPreferences();
      expect(await prefs.load(), const DailyReminderTime());
      await prefs.save(const DailyReminderTime(hour: 7, minute: 35));
      expect(
        await FollowUpReminderPreferences().load(),
        const DailyReminderTime(hour: 7, minute: 35),
      );
      await (await SharedPreferences.getInstance()).setInt(
        FollowUpReminderPreferences.storageKey,
        9999,
      );
      expect(await prefs.load(), const DailyReminderTime());
    },
  );
  test(
    'selected time changes all upcoming plans while respecting snooze and day boundaries',
    () {
      const task = FollowUpTask(
        type: FollowUpTaskType.creditLimit,
        clientId: 'a',
        clientName: 'عميل',
        title: '',
        message: '',
        priority: 3,
        notificationId: 6001,
      );
      final now = DateTime(2026, 12, 9, 7);
      final before = planFollowUpReminders([task], now);
      final after = planFollowUpReminders(
        [task],
        now,
        time: const DailyReminderTime(hour: 7, minute: 35),
      );
      expect(after.first.at, DateTime(2026, 12, 9, 7, 35));
      expect(after.every((r) => r.at.hour == 7 && r.at.minute == 35), isTrue);
      expect(after.first.id, before.first.id);
      expect(after.first.payload, isNot(before.first.payload));
      expect(
        nextDailyReminder(
          DateTime(2026, 12, 9, 7, 36),
          time: const DailyReminderTime(hour: 7, minute: 35),
        ),
        DateTime(2026, 12, 10, 7, 35),
      );
      expect(
        nextDailyReminder(
          now,
          notBefore: DateTime(2026, 12, 10, 10),
          time: const DailyReminderTime(hour: 7, minute: 35),
        ),
        DateTime(2026, 12, 11, 7, 35),
      );
    },
  );
  test(
    'a running old schedule finishes before a new time is saved and background uses the new time',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = FollowUpRepository(db, ReturnRepository(db));
      final started = Completer<void>();
      final finish = Completer<void>();
      final scheduled = <DailyReminderTime>[];
      final service = FollowUpReminderService(
        db,
        repo,
        schedule: (tasks, time, isCurrent) async {
          scheduled.add(time);
          if (scheduled.length == 1) {
            started.complete();
            await finish.future;
          }
        },
      );
      try {
        final old = service.refresh();
        await started.future;
        const next = DailyReminderTime(hour: 21, minute: 15);
        final updating = service.updateTime(next);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          await FollowUpReminderPreferences().load(),
          const DailyReminderTime(),
        );
        finish.complete();
        expect(await old, isTrue);
        expect(await updating, isTrue);
        final background = FollowUpReminderService(
          db,
          repo,
          schedule: (tasks, time, isCurrent) async => scheduled.add(time),
        );
        expect(await background.refresh(), isTrue);
        expect(scheduled, [const DailyReminderTime(), next, next]);
      } finally {
        await db.close();
      }
    },
  );
  test(
    'a failed native refresh keeps the time saved for a later background retry',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = FollowUpRepository(db, ReturnRepository(db));
      try {
        final service = FollowUpReminderService(
          db,
          repo,
          schedule: (_, _, _) async => throw StateError('native unavailable'),
        );
        expect(
          await service.updateTime(
            const DailyReminderTime(hour: 20, minute: 5),
          ),
          isFalse,
        );
        expect(
          await FollowUpReminderPreferences().load(),
          const DailyReminderTime(hour: 20, minute: 5),
        );
      } finally {
        await db.close();
      }
    },
  );
}
