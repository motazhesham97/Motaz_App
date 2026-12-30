import 'dart:convert';

import '../../../core/utils/date_range.dart';

class PdfReportFileNames {
  const PdfReportFileNames._();

  static String forRange(
    String section, {
    required DateRange range,
    String? subject,
  }) {
    final period = range.type == DateRangeType.allTime
        ? range.periodLabel
        : 'من ${_dateStamp(range.start)} إلى ${_dateStamp(range.lastDay)}';
    final name = subject?.trim() ?? '';
    if (name.isEmpty) return '$section $period.pdf';

    // Leave room for a duplicate suffix without truncating the dates or extension.
    final budget = 240 - utf8.encode('$section () $period.pdf').length;
    final bytes = utf8.encode(name);
    if (bytes.length <= budget) return '$section ($name) $period.pdf';
    final shortName = StringBuffer();
    var remaining = budget - 3;
    for (final codePoint in name.runes) {
      remaining -= utf8.encode(String.fromCharCode(codePoint)).length;
      if (remaining < 0) break;
      shortName.writeCharCode(codePoint);
    }
    return '$section (${shortName.toString().trimRight()}...) $period.pdf';
  }

  static String monthly(
    String section, {
    required int year,
    required int month,
  }) {
    return forRange(
      section,
      range: DateRange.custom(DateTime(year, month), DateTime(year, month + 1)),
    );
  }

  static String _dateStamp(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.year}';
  }
}
