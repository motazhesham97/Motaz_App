import 'package:pdf/widgets.dart' as pw;

import '../../data/sold_products_report.dart';
import '../pdf_styles.dart';

class SoldProductsReportPdf {
  static pw.Document generate(PdfStyles styles, SoldProductsReportData data) {
    final document = styles.createDocument();
    document.addPage(
      styles.multiPage(
        build: (_) => [
          pw.Text('المنتجات المباعة', style: styles.titleStyle),
          pw.SizedBox(height: 8),
          pw.Text(data.periodLabel, style: styles.bodyStyle),
          pw.SizedBox(height: 16),
          if (data.rows.isEmpty)
            pw.Text('لا توجد منتجات مباعة', style: styles.bodyStyle)
          else ...[
            pw.TableHelper.fromTextArray(
              headers: ['الكمية المباعة', 'المنتج', 'العميل'],
              data: data.rows
                  .map(
                    (row) => [
                      '${row.quantity}',
                      row.productName,
                      row.clientName,
                    ],
                  )
                  .toList(),
              headerStyle: styles.tableHeaderStyle,
              cellStyle: styles.tableCellStyle,
              cellAlignment: pw.Alignment.centerRight,
              cellAlignments: {0: pw.Alignment.center},
              headerDecoration: const pw.BoxDecoration(
                color: PdfStyles.primaryColor,
              ),
              columnWidths: {
                0: const pw.FlexColumnWidth(1),
                1: const pw.FlexColumnWidth(3),
                2: const pw.FlexColumnWidth(3),
              },
            ),
            pw.SizedBox(height: 20),
            pw.Text('إجمالي كل منتج', style: styles.headerStyle),
            pw.SizedBox(height: 8),
            pw.TableHelper.fromTextArray(
              headers: ['إجمالي الكمية', 'المنتج'],
              data: data.productTotals
                  .map((row) => ['${row.quantity}', row.productName])
                  .toList(),
              headerStyle: styles.tableHeaderStyle,
              cellStyle: styles.tableCellStyle,
              cellAlignment: pw.Alignment.centerRight,
              cellAlignments: {0: pw.Alignment.center},
              headerDecoration: const pw.BoxDecoration(
                color: PdfStyles.primaryColor,
              ),
              columnWidths: {
                0: const pw.FlexColumnWidth(1),
                1: const pw.FlexColumnWidth(5),
              },
            ),
          ],
        ],
      ),
    );
    return document;
  }
}
