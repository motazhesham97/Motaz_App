import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/database/app_database.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/money_formatter.dart';
import '../../../shared/widgets/app_drawer.dart';
import '../../expenses/application/expense_providers.dart';
import '../../expenses/data/expense_category_labels.dart';
import '../data/expense_report_categories.dart';
import '../data/report_models.dart';
import '../pdf/pdf_file_names.dart';
import '../pdf/pdf_generator.dart';
import 'widgets/date_range_picker.dart';
import 'widgets/expense_category_picker.dart';

class ExpenseReportScreen extends ConsumerStatefulWidget {
  const ExpenseReportScreen({super.key});

  @override
  ConsumerState<ExpenseReportScreen> createState() =>
      _ExpenseReportScreenState();
}

class _ExpenseReportScreenState extends ConsumerState<ExpenseReportScreen> {
  late DateRange _selectedRange;
  ExpenseReportCategories _categories = ExpenseReportCategories.all;
  bool _isExporting = false;

  @override
  void initState() {
    super.initState();
    _selectedRange = DateRange.thisMonth();
  }

  List<Expense> _filterExpenses(List<Expense> expenses) {
    return expenses.where((expense) {
      final inRange =
          !expense.expenseDate.isBefore(_selectedRange.start) &&
          expense.expenseDate.isBefore(_selectedRange.end);
      return inRange && _categories.selected.contains(expense.category);
    }).toList();
  }

  int _totalAmount(List<Expense> expenses) {
    return expenses.fold<int>(0, (sum, expense) => sum + expense.amount);
  }

  String _formatDate(DateTime d) {
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  ExpenseReportData _buildReportData(List<Expense> expenses) {
    return ExpenseReportData(
      rows: expenses.map(_toReportRow).toList(),
      totalAmount: _totalAmount(expenses),
      categories: _categories,
      filterLabel: '${_categories.label} - ${_selectedRange.periodLabel}',
    );
  }

  ExpenseReportRow _toReportRow(Expense expense) {
    return ExpenseReportRow(
      id: expense.id,
      category: expense.category,
      categoryLabel: expenseCategoryLabel(expense.category),
      expenseDate: expense.expenseDate,
      amount: expense.amount,
      note: expense.note,
    );
  }

  Future<void> _exportPdf(List<Expense> expenses) async {
    if (_isExporting) {
      return;
    }
    setState(() => _isExporting = true);
    try {
      final savedPath = await PdfGenerator.shareOrPrint(
        PdfReportRequest(PdfReportKind.expenses, _buildReportData(expenses)),
        PdfReportFileNames.forRange(
          'كشف المصروفات',
          range: _selectedRange,
          subject: _categories.isAll ? null : _categories.label,
        ),
      );
      if (!mounted) return;
      PdfGenerator.showSavedSnackBar(context, savedPath);
    } catch (error) {
      if (mounted) {
        PdfGenerator.showExportError(context, error);
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final expensesAsync = ref.watch(expenseListProvider);

    return AppDrawerScaffold(
      title: 'كشف المصروفات',
      currentRoute: '/reports/expenses',
      leading: IconButton(
        tooltip: 'الرجوع للتقارير',
        icon: const BackButtonIcon(),
        onPressed: () => context.go('/reports'),
      ),
      child: Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  ExpenseCategoryPicker(
                    value: _categories,
                    onChanged: (value) => setState(() => _categories = value),
                  ),
                  const SizedBox(height: 12),
                  DateRangePickerWidget(
                    onRangeChanged: (range) {
                      setState(() => _selectedRange = range);
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: expensesAsync.when(
                skipLoadingOnReload: true,
                data: (expenses) {
                  final filteredExpenses = _filterExpenses(expenses);
                  if (filteredExpenses.isEmpty) {
                    return const Center(child: Text('لا توجد مصروفات'));
                  }

                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'الإجمالي: ${formatMoney(_totalAmount(filteredExpenses))}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _isExporting
                                  ? null
                                  : () => _exportPdf(filteredExpenses),
                              icon: _isExporting
                                  ? SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.surface,
                                      ),
                                    )
                                  : const Icon(Icons.picture_as_pdf),
                              label: Text(
                                _isExporting ? 'جاري...' : 'تصدير PDF',
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          itemCount: filteredExpenses.length,
                          itemBuilder: (context, index) {
                            final expense = filteredExpenses[index];
                            final note = expense.note?.trim();
                            final title = note == null || note.isEmpty
                                ? 'مصروف بدون ملاحظة'
                                : note;
                            return Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              child: ListTile(
                                title: Text(
                                  title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                subtitle: Text(
                                  '${formatMoney(expense.amount)} - ${_formatDate(expense.expenseDate)} - ${expenseCategoryLabel(expense.category)}',
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text('خطأ: $e')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
