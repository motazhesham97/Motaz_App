import 'package:pdf/widgets.dart' as pw;

import '../../../../core/database/enums/party_account.dart';
import '../../../../core/utils/money_formatter.dart';
import '../../data/party_balance_report.dart';
import '../pdf_styles.dart';

class PartyBalanceReportPdf {
  static pw.Document generate(PdfStyles styles, PartyBalanceReportData data) {
    final document = styles.createDocument();
    final query = data.filter.query.trim();
    document.addPage(
      styles.multiPage(
        build: (_) => [
          pw.Text(
            'كشف رصيد الطرف: ${data.party.displayName}',
            style: styles.titleStyle,
          ),
          pw.SizedBox(height: 8),
          pw.Text(data.filter.range.periodLabel, style: styles.bodyStyle),
          if (query.length >= 2)
            pw.Text('البحث: $query', style: styles.bodyStyle),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: ['المبلغ بالريال', 'الملاحظة', 'المعاملة', 'التاريخ'],
            data: [
              for (final row in data.rows)
                [
                  formatMoneyPlain(row.amount),
                  row.note?.trim() ?? '',
                  row.title,
                  row.date.toIso8601String().split('T').first,
                ],
            ],
            headerStyle: styles.tableHeaderStyle,
            cellStyle: styles.tableCellStyle,
            cellAlignment: pw.Alignment.centerRight,
            cellAlignments: {0: pw.Alignment.center, 3: pw.Alignment.center},
            headerDecoration: const pw.BoxDecoration(
              color: PdfStyles.primaryColor,
            ),
            columnWidths: const {
              0: pw.FlexColumnWidth(1.5),
              1: pw.FlexColumnWidth(2.5),
              2: pw.FlexColumnWidth(2),
              3: pw.FlexColumnWidth(1.3),
            },
          ),
          pw.SizedBox(height: 12),
          pw.Row(
            children: [
              pw.Text('صافي النتائج بالريال:', style: styles.headerStyle),
              pw.SizedBox(width: 6),
              pw.Text(
                formatMoneyPlain(data.net),
                textDirection: pw.TextDirection.ltr,
                style: styles.headerStyle,
              ),
            ],
          ),
        ],
      ),
    );
    return document;
  }
}
