import 'package:flutter/material.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/enums/party_account.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/database_provider.dart';
import 'package:motaz_app_flutter/features/party_balances/application/party_balance_providers.dart';
import 'package:motaz_app_flutter/features/party_balances/data/party_balance_transaction.dart';
import 'package:motaz_app_flutter/features/party_balances/presentation/party_balance_detail_screen.dart';

void main() {
  testWidgets(
    'suggests from two letters, selects a name, clears, and filters by date without changing balance',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      PartyBalanceTransaction row(String id, String note, DateTime date) =>
          PartyBalanceTransaction(
            id: id,
            party: PartyAccount.OWNER,
            type: PartyBalanceTransactionType.manualAddition,
            title: 'إضافة مبلغ',
            amount: 100,
            date: date,
            note: note,
          );
      final transactions = [
        row('today', 'بقالة طيبة', DateTime.now()),
        row('old', 'بقالة الملكة', DateTime(2020)),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            partyBalanceProvider(
              PartyAccount.OWNER,
            ).overrideWith((ref) async => 999900),
            partyBalanceTransactionsProvider(
              PartyAccount.OWNER,
            ).overrideWith((ref) async => transactions),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: PartyBalanceDetailScreen(party: PartyAccount.OWNER),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('party-transaction-search'));
      expect(find.text('تصدير PDF'), findsOneWidget);
      await tester.enterText(search, 'غير موجود');
      await tester.pumpAndSettle();
      expect(find.text('تصدير PDF'), findsNothing);
      await tester.enterText(search, 'ب');
      await tester.pumpAndSettle();
      expect(find.textContaining('بقالة طيبة'), findsOneWidget);
      await tester.enterText(search, 'بق');
      await tester.pumpAndSettle();
      expect(find.textContaining('بقالة طيبة'), findsNWidgets(2));
      await tester.tap(find.text('بقالة طيبة'));
      await tester.pumpAndSettle();
      expect(find.textContaining('بقالة الملكة'), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tap(find.byTooltip('مسح البحث'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'اليوم'));
      await tester.pumpAndSettle();
      expect(find.text('تصدير PDF'), findsOneWidget);
      expect(find.textContaining('بقالة طيبة'), findsOneWidget);
      expect(find.textContaining('بقالة الملكة'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
    },
  );
}
