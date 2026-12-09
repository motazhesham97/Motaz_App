import '../../../core/utils/date_range.dart';

class SoldProductRow {
  const SoldProductRow({
    required this.clientId,
    required this.clientName,
    required this.productId,
    required this.productName,
    required this.quantity,
  });
  final String clientId;
  final String clientName;
  final String productId;
  final String productName;
  final int quantity;
}

class SoldProductTotal {
  const SoldProductTotal({
    required this.productId,
    required this.productName,
    required this.quantity,
  });
  final String productId;
  final String productName;
  final int quantity;
}

class SoldProductsReportData {
  SoldProductsReportData({
    required this.range,
    required List<SoldProductRow> rows,
  }) : rows = List.unmodifiable(rows) {
    final quantities = <String, int>{};
    final names = <String, String>{};
    for (final row in rows) {
      quantities.update(
        row.productId,
        (value) => value + row.quantity,
        ifAbsent: () => row.quantity,
      );
      names[row.productId] = row.productName;
    }
    final totals =
        [
          for (final entry in quantities.entries)
            SoldProductTotal(
              productId: entry.key,
              productName: names[entry.key]!,
              quantity: entry.value,
            ),
        ]..sort((a, b) {
          final name = a.productName.compareTo(b.productName);
          return name == 0 ? a.productId.compareTo(b.productId) : name;
        });
    productTotals = List.unmodifiable(totals);
  }
  final DateRange range;
  final List<SoldProductRow> rows;
  late final List<SoldProductTotal> productTotals;
  int get totalQuantity =>
      productTotals.fold(0, (sum, product) => sum + product.quantity);
  String get periodLabel {
    String date(DateTime value) =>
        '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    return 'من ${date(range.start)} إلى ${date(range.end.subtract(const Duration(days: 1)))}';
  }
}
