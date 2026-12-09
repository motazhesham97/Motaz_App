import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/database_provider.dart';
import 'package:motaz_app_flutter/core/connectivity/connectivity_provider.dart';
import 'package:motaz_app_flutter/features/follow_up/application/follow_up_providers.dart';
import 'package:motaz_app_flutter/features/follow_up/application/follow_up_reminder_service.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_reminder_preferences.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_repository.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_task.dart';
import 'package:motaz_app_flutter/features/follow_up/presentation/follow_up_reminder_time_tile.dart';
import 'package:motaz_app_flutter/features/follow_up/presentation/follow_up_tasks_screen.dart';
import 'package:motaz_app_flutter/features/sync/application/sync_providers.dart';
import 'package:motaz_app_flutter/features/sync/domain/sync_state.dart';
import 'package:motaz_app_flutter/features/returns/data/return_repository.dart';

void main() {
  testWidgets(
    'task screen keeps mixed chronological order and the time control visible',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(390, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tasks = [
        const FollowUpTask(
          type: FollowUpTaskType.expiredProduct,
          clientId: 'a',
          clientName: 'عميل أ',
          title: 'صلاحية',
          message: 'منتج منتهي',
          priority: 4,
        ).withState(
          firstSeenAt: DateTime(2026, 12, 9, 9),
          notificationId: 6001,
        ),
        const FollowUpTask(
          type: FollowUpTaskType.invoiceGap,
          clientId: 'b',
          clientName: 'عميل ب',
          title: 'متابعة',
          message: 'فاتورة قديمة',
          priority: 2,
        ).withState(
          firstSeenAt: DateTime(2026, 12, 9, 8),
          notificationId: 6002,
        ),
        const FollowUpTask(
          type: FollowUpTaskType.creditLimit,
          clientId: 'c',
          clientName: 'عميل ج',
          title: 'سقف الرصيد',
          message: 'رصيد العميل',
          priority: 3,
        ).withState(
          firstSeenAt: DateTime(2026, 12, 9, 7),
          notificationId: 6003,
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            followUpTasksProvider.overrideWith((ref) => Stream.value(tasks)),
            syncStateProvider.overrideWith(
              (ref) => Stream.value(const SyncState()),
            ),
            pendingCountProvider.overrideWith((ref) => Stream.value(0)),
            failedOutboxCountProvider.overrideWith((ref) => Stream.value(0)),
            unresolvedConflictCountProvider.overrideWith(
              (ref) => Stream.value(0),
            ),
            connectivityProvider.overrideWith(
              (ref) => Stream.value(ConnectivityStatus.offline),
            ),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: FollowUpTasksScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<FollowUpTaskCard>(find.byType(FollowUpTaskCard))
            .map((card) => card.task.type),
        [
          FollowUpTaskType.expiredProduct,
          FollowUpTaskType.invoiceGap,
          FollowUpTaskType.creditLimit,
        ],
      );
      expect(find.textContaining('ظهرت:'), findsNWidgets(3));
      expect(
        find.byKey(const ValueKey('follow-up-reminder-time')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
    },
  );
  testWidgets(
    'changes daily time from the picker, persists it and reschedules immediately',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final scheduled = <DailyReminderTime>[];
      final service = FollowUpReminderService(
        db,
        FollowUpRepository(db, ReturnRepository(db)),
        schedule: (tasks, time, isCurrent) async => scheduled.add(time),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            followUpReminderServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(alwaysUse24HourFormat: true),
              child: child!,
            ),
            home: const Scaffold(body: FollowUpReminderTimeTile()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('18:00'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('follow-up-reminder-time')));
      await tester.pumpAndSettle();
      expect(find.byType(TimePickerDialog), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '21');
      await tester.enterText(find.byType(TextFormField).last, '15');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(scheduled, [const DailyReminderTime(hour: 21, minute: 15)]);
      expect(
        await FollowUpReminderPreferences().load(),
        const DailyReminderTime(hour: 21, minute: 15),
      );
      expect(find.text('21:15'), findsOneWidget);
      expect(
        find.text('تم تغيير وقت التنبيه وإعادة جدولة الإشعارات'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
