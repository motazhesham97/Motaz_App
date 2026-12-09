import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/enums/party_account.dart';
import 'package:motaz_app_flutter/core/utils/date_range.dart';
import 'package:motaz_app_flutter/features/party_balances/data/party_balance_transaction.dart';
import 'package:motaz_app_flutter/features/party_balances/data/party_transaction_filter.dart';

PartyBalanceTransaction _row(String id, DateTime date, String? note) =>
    PartyBalanceTransaction(
      id: id,
      party: PartyAccount.OWNER,
      type: PartyBalanceTransactionType.manualAddition,
      title: 'إضافة مبلغ',
      amount: 100,
      date: date,
      note: note,
    );

void main() {
  test(
    'combines word-prefix search with inclusive start and exclusive end dates',
    () {
      final rows = [
        _row('start', DateTime(2026, 1), 'تمويل بقالة طيبة'),
        _row('end-day', DateTime(2026, 1, 31, 23, 59), 'تمويل بقالة طيبة'),
        _row('outside', DateTime(2026, 2), 'تمويل بقالة طيبة'),
        _row('different-name', DateTime(2026, 1, 15), 'تمويل الملكة أروى'),
      ];
      final filter = PartyTransactionFilter(
        range: DateRange.custom(DateTime(2026, 1), DateTime(2026, 2)),
        query: ' بقالة   ط ',
      );
      expect(filter.apply(rows).map((row) => row.id), ['start', 'end-day']);
      expect(
        PartyTransactionFilter(
          range: DateRange.allTime(),
          query: '',
        ).apply(rows).length,
        4,
      );
    },
  );
  test(
    'starts suggestions at two characters and does not truncate matching names',
    () {
      final rows = List.generate(
        10,
        (i) => _row('$i', DateTime(2026, 1), 'بقالة عميل $i'),
      );
      final filter = PartyTransactionFilter(range: DateRange.allTime());
      expect(filter.suggestions(rows, 'ب'), isEmpty);
      expect(filter.suggestions(rows, 'بق').length, 10);
      expect(filter.suggestions(rows, 'بقالة عميل 9'), ['بقالة عميل 9']);
    },
  );
}
