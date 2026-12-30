import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/enums/expense_category.dart';
import 'package:motaz_app_flutter/features/reports/data/expense_report_categories.dart';
import 'package:motaz_app_flutter/features/reports/presentation/widgets/expense_category_picker.dart';

void main() {
  testWidgets(
    'can exclude all draws in one tap, cancel changes and select a single party',
    (tester) async {
      var selected = ExpenseReportCategories.all;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, refresh) => ExpenseCategoryPicker(
                value: selected,
                onChanged: (value) => refresh(() => selected = value),
              ),
            ),
          ),
        ),
      );

      Future<void> tap(String text) async {
        final finder = find.text(text).last;
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap('كل التصنيفات');
      await tap('السلف والسحبيات');
      await tap('تطبيق');
      expect(selected.selected, {
        ExpenseCategory.OPERATIONAL,
        ExpenseCategory.PRODUCTION,
      });
      await tap('التشغيلية، الإنتاجية');
      await tap('معتز');
      await tap('إلغاء');
      expect(selected.hasDraws, isFalse);
      await tap('التشغيلية، الإنتاجية');
      await tap('التشغيلية');
      await tap('الإنتاجية');
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'تطبيق'))
            .onPressed,
        isNull,
      );
      await tap('معتز');
      await tap('تطبيق');
      expect(selected.selected, {ExpenseCategory.PARTNER_DRAW});
      expect(tester.takeException(), isNull);
    },
  );
}
