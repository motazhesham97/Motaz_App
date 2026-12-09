import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/features/follow_up/application/client_dialer.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_task.dart';
import 'package:motaz_app_flutter/features/follow_up/presentation/follow_up_tasks_screen.dart';
import 'package:motaz_app_flutter/features/follow_up/presentation/follow_up_snooze_dialog.dart';

class _Dialer extends ClientDialer {
  String? phone;
  @override
  Future<bool> open(String value) async {
    phone = value;
    return true;
  }
}

void main() {
  testWidgets('call action uses the saved phone and leaves the task visible', (
    tester,
  ) async {
    final dialer = _Dialer();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [clientDialerProvider.overrideWithValue(dialer)],
        child: const MaterialApp(
          home: Scaffold(
            body: FollowUpTaskCard(
              task: FollowUpTask(
                type: FollowUpTaskType.creditLimit,
                clientId: 'client',
                clientName: 'بقالة طيبة',
                title: 'تنبيه رصيد عميل',
                message: 'تفاصيل الرصيد داخل التطبيق',
                priority: 3,
                phone: '+967777123456',
                amount: 1000000,
                limit: 500000,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('اتصال'));
    await tester.pump();
    expect(dialer.phone, '+967777123456');
    expect(find.text('تنبيه رصيد عميل'), findsOneWidget);
    expect(find.textContaining('10000'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'snooze dialog has six options and confirms the selected duration',
    (tester) async {
      DateTime? result;
      final now = DateTime(2026, 12, 8, 17);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showFollowUpSnoozeDialog(context, now: now);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNWidgets(6));
      await tester.tap(find.text('يومين'));
      await tester.pump();
      await tester.tap(find.text('موافق'));
      await tester.pumpAndSettle();
      expect(result, DateTime(2026, 12, 10, 17));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'missing customer phone shows a message without opening the dialer',
    (tester) async {
      final dialer = _Dialer();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [clientDialerProvider.overrideWithValue(dialer)],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: FollowUpTaskCard(
                  task: FollowUpTask(
                    type: FollowUpTaskType.invoiceGap,
                    clientId: 'client',
                    clientName: 'بقالة طيبة',
                    title: 'متابعة عميل',
                    message: 'مر على آخر فاتورة سبعة أيام',
                    priority: 2,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('اتصال'));
      await tester.pump();
      expect(find.textContaining('لا يوجد رقم هاتف'), findsOneWidget);
      expect(dialer.phone, isNull);
      expect(find.text('ذكرني بعد'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
