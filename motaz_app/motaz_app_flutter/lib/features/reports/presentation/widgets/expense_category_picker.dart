import 'package:flutter/material.dart';

import '../../../../core/database/enums/expense_category.dart';
import '../../../expenses/data/expense_category_labels.dart';
import '../../data/expense_report_categories.dart';

class ExpenseCategoryPicker extends StatelessWidget {
  const ExpenseCategoryPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ExpenseReportCategories value;
  final ValueChanged<ExpenseReportCategories> onChanged;

  Future<void> _choose(BuildContext context) async {
    final draft = {...value.selected};
    final result = await showDialog<ExpenseReportCategories>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          Widget option(String label, List<ExpenseCategory> categories) {
            final checked = draft.containsAll(categories);
            final partial = !checked && categories.any(draft.contains);
            return CheckboxListTile(
              title: Text(label),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              tristate: categories.length > 1,
              value: partial ? null : checked,
              onChanged: (_) => refresh(() {
                if (checked) {
                  draft.removeAll(categories);
                } else {
                  draft.addAll(categories);
                }
              }),
            );
          }

          return AlertDialog(
            title: const Text('تصنيفات المصروفات'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  option('كل التصنيفات', ExpenseCategory.values),
                  const Divider(height: 1),
                  option('التشغيلية', [ExpenseCategory.OPERATIONAL]),
                  option('الإنتاجية', [ExpenseCategory.PRODUCTION]),
                  option(
                    ExpenseReportCategories.drawsLabel,
                    ExpenseReportCategories.draws,
                  ),
                  for (final party in ExpenseReportCategories.draws)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 24),
                      child: option(expenseCategoryLabel(party), [party]),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: draft.isEmpty
                    ? null
                    : () => Navigator.pop(
                        context,
                        ExpenseReportCategories(draft),
                      ),
                child: const Text('تطبيق'),
              ),
            ],
          );
        },
      ),
    );
    if (context.mounted && result != null) onChanged(result);
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => _choose(context),
    child: InputDecorator(
      decoration: const InputDecoration(
        labelText: 'التصنيفات',
        suffixIcon: Icon(Icons.arrow_drop_down),
      ),
      child: Text(value.label, maxLines: 2, overflow: TextOverflow.ellipsis),
    ),
  );
}
