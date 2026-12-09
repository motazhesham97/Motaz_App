import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/utils/date_range.dart';
import 'package:motaz_app_flutter/features/reports/data/sold_products_report.dart';
import 'package:motaz_app_flutter/features/reports/pdf/pdf_generator.dart';
import 'package:motaz_app_flutter/features/reports/pdf/pdf_styles.dart';
import 'package:motaz_app_flutter/features/reports/pdf/pdf_templates/sold_products_report_pdf.dart';

SoldProductsReportData _data(int count) => SoldProductsReportData(
  range: DateRange.custom(DateTime(2026, 8), DateTime(2026, 9)),
  rows: List.generate(
    count,
    (i) => SoldProductRow(
      clientId: 'client-$i',
      clientName: i.isEven ? 'بقالة طيبة' : 'سوبرماركت الملكة أروى',
      productId: 'product-${i % 2}',
      productName: i.isEven
          ? 'شوكولاتة دبي كلاسيك كبير'
          : 'شوكولاتة دبي فستق صغير',
      quantity: i + 1,
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'exports Arabic client/product quantities through the report worker',
    () async {
      final data = _data(4);
      final bytes = await PdfGenerator.renderBytes(
        PdfReportRequest(PdfReportKind.soldProducts, data),
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(data.productTotals.map((row) => row.quantity).toSet(), {4, 6});
      final artifact = File('build/test_artifacts/sold-products.pdf');
      await artifact.parent.create(recursive: true);
      await artifact.writeAsBytes(bytes);
    },
  );
  test('long product reports paginate and keep every product total', () async {
    final data = _data(180);
    final document = SoldProductsReportPdf.generate(
      await PdfStyles.load(),
      data,
    );
    final bytes = await document.save();
    expect(bytes.length, greaterThan(1000));
    expect(document.document.pdfPageList.pages.length, greaterThan(1));
    expect(data.totalQuantity, 16290);
    final artifact = File('build/test_artifacts/sold-products-long.pdf');
    await artifact.parent.create(recursive: true);
    await artifact.writeAsBytes(bytes);
  });
}
