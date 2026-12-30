import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/utils/date_range.dart';
import 'package:motaz_app_flutter/features/reports/pdf/pdf_file_names.dart';

void main() {
  group('PdfReportFileNames', () {
    test(
      'long Arabic names leave room for the complete period and file extension',
      () {
        final result = PdfReportFileNames.forRange(
          'كشف حساب',
          subject: 'متجر ' * 50,
          range: DateRange.custom(DateTime(2026, 12), DateTime(2027)),
        );
        expect(utf8.encode(result).length, lessThanOrEqualTo(240));
        expect(result, endsWith('من 01-12-2026 إلى 31-12-2026.pdf'));
      },
    );
    test('uses the inclusive filter dates and the customer name', () {
      final fileName = PdfReportFileNames.forRange(
        'كشف حساب',
        subject: 'ظمران سنتر',
        range: DateRange.custom(DateTime(2026, 12, 15), DateTime(2027)),
      );

      expect(
        fileName,
        'كشف حساب (ظمران سنتر) من 15-12-2026 إلى 31-12-2026.pdf',
      );
    });

    test('builds monthly report file name', () {
      final fileName = PdfReportFileNames.monthly(
        'التقرير الشهري النهائي',
        year: 2028,
        month: 2,
      );

      expect(
        fileName,
        'التقرير الشهري النهائي من 01-02-2028 إلى 29-02-2028.pdf',
      );
    });

    test('uses the same day at both ends for a one-day report', () {
      final range = DateRange.custom(
        DateTime(2026, 6, 20),
        DateTime(2026, 6, 21),
      );
      expect(
        PdfReportFileNames.forRange('المبيعات', range: range),
        'المبيعات من 20-06-2026 إلى 20-06-2026.pdf',
      );
      expect(range.periodLabel, 'من 2026-06-20 إلى 2026-06-20');
    });

    test('all time does not leak artificial date bounds or a timestamp', () {
      expect(
        PdfReportFileNames.forRange(
          'كشف رصيد الطرف',
          subject: ' معتز ',
          range: DateRange.allTime(),
        ),
        'كشف رصيد الطرف (معتز) كل الفترات.pdf',
      );
    });
  });
}
