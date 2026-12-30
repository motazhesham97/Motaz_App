import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/enums/expense_category.dart';
import 'package:motaz_app_flutter/core/database/enums/party_account.dart';
import 'package:motaz_app_flutter/core/utils/date_range.dart';
import 'package:motaz_app_flutter/features/party_balances/data/party_balance_transaction.dart';
import 'package:motaz_app_flutter/features/party_balances/data/party_transaction_filter.dart';
import 'package:motaz_app_flutter/features/reports/data/expense_report_categories.dart';
import 'package:motaz_app_flutter/features/reports/data/party_balance_report.dart';
import 'package:motaz_app_flutter/features/reports/data/report_models.dart';
import 'package:motaz_app_flutter/features/reports/pdf/report_pdf_renderer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final period = DateRange.custom(DateTime(2026, 12), DateTime(2027));

  test(
    'party PDF uses the visible rows in order and only their signed net',
    () async {
      PartyBalanceTransaction row(
        String id,
        DateTime date,
        String note,
        int amount,
      ) => PartyBalanceTransaction(
        id: id,
        party: PartyAccount.PARTNER,
        type: amount < 0
            ? PartyBalanceTransactionType.withdrawal
            : PartyBalanceTransactionType.manualAddition,
        title: amount < 0 ? 'سحب' : 'إضافة مبلغ',
        amount: amount,
        date: date,
        note: note,
      );
      final data = PartyBalanceReportData(
        party: PartyAccount.PARTNER,
        filter: PartyTransactionFilter(range: period, query: 'توريد'),
        transactions: [
          row('outside', DateTime(2027), 'توريد شهر يناير', 300000),
          row('last', DateTime(2026, 12, 31, 23, 59), 'توريد بضاعة', -450000),
          row('unmatched', DateTime(2026, 12, 20), 'تصفية', 700000),
          row('first', DateTime(2026, 12), 'توريد بضاعة', 950000),
        ],
      );
      expect(data.rows.map((row) => row.id), ['last', 'first']);
      expect(data.net, 500000);
      final bytes = await ReportPdfRenderer.render(
        PdfReportRequest(PdfReportKind.partyBalance, data),
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    },
  );

  final costs = ExpenseReportCategories([
    ExpenseCategory.OPERATIONAL,
    ExpenseCategory.PRODUCTION,
  ]);
  final oneDraw = ExpenseReportCategories([ExpenseCategory.PARTNER_DRAW]);
  test(
    'selection controls columns and draw summaries even for empty categories',
    () {
      expect(costs.label, 'التشغيلية، الإنتاجية');
      expect(costs.hasDraws, isFalse);
      expect(oneDraw.selectedDraws, [ExpenseCategory.PARTNER_DRAW]);
      expect(oneDraw.operational || oneDraw.production, isFalse);
      expect(ExpenseReportCategories.all.selectedDraws, hasLength(3));
      expect(() => ExpenseReportCategories([]), throwsArgumentError);
    },
  );

  for (final (name, categories) in [
    ('costs', costs),
    ('draw', oneDraw),
    ('all', ExpenseReportCategories.all),
  ]) {
    test('renders expense columns for $name', () async {
      final rows = [
        for (final category in categories.selected)
          ExpenseReportRow(
            id: category.name,
            category: category,
            categoryLabel: category.name,
            expenseDate: DateTime(2026, 12, 14),
            amount: (category.index + 1) * 100000,
            note: 'شراء مواد خام',
          ),
      ];
      final data = ExpenseReportData(
        rows: rows,
        totalAmount: rows.fold(0, (sum, r) => sum + r.amount),
        categories: categories,
        filterLabel: '${categories.label} - ${period.periodLabel}',
      );
      final bytes = await ReportPdfRenderer.render(
        PdfReportRequest(PdfReportKind.expenses, data),
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });
  }
}
