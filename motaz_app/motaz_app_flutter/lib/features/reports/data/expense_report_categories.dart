import '../../../core/database/enums/expense_category.dart';
import '../../expenses/data/expense_category_labels.dart';

class ExpenseReportCategories {
  ExpenseReportCategories(Iterable<ExpenseCategory> categories)
    : selected = Set.unmodifiable(categories) {
    if (selected.isEmpty) {
      throw ArgumentError('Select at least one expense category');
    }
  }

  static final all = ExpenseReportCategories(ExpenseCategory.values);
  static const draws = [
    ExpenseCategory.PARTNER_DRAW,
    ExpenseCategory.OWNER_DRAW,
    ExpenseCategory.MARGIN_DRAW,
  ];
  static const drawsLabel = 'السلف والسحبيات';
  final Set<ExpenseCategory> selected;

  bool get operational => selected.contains(ExpenseCategory.OPERATIONAL);
  bool get production => selected.contains(ExpenseCategory.PRODUCTION);
  List<ExpenseCategory> get selectedDraws =>
      draws.where(selected.contains).toList();
  bool get hasDraws => draws.any(selected.contains);
  bool get isAll => selected.length == ExpenseCategory.values.length;

  String get label => isAll
      ? 'كل التصنيفات'
      : [
          if (operational) 'التشغيلية',
          if (production) 'الإنتاجية',
          if (selected.containsAll(draws))
            drawsLabel
          else
            ...selectedDraws.map(expenseCategoryLabel),
        ].join('، ');
}
