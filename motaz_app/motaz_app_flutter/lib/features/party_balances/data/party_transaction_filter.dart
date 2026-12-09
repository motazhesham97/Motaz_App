import '../../../core/utils/date_range.dart';
import 'party_balance_transaction.dart';

class PartyTransactionFilter {
  const PartyTransactionFilter({required this.range, this.query = ''});
  final DateRange range;
  final String query;

  static String normalize(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static bool matchesName(String name, String query) {
    final terms = normalize(query).split(' ');
    final words = normalize(name).split(' ');
    return terms.every((term) => words.any((word) => word.startsWith(term)));
  }

  List<PartyBalanceTransaction> apply(
    List<PartyBalanceTransaction> transactions,
  ) => transactions
      .where(
        (row) =>
            !row.date.isBefore(range.start) &&
            row.date.isBefore(range.end) &&
            (normalize(query).length < 2 ||
                matchesName('${row.title} ${row.note ?? ''}', query)),
      )
      .toList();

  Iterable<String> suggestions(
    List<PartyBalanceTransaction> transactions,
    String input,
  ) {
    if (normalize(input).length < 2) {
      return const [];
    }
    final names = apply(transactions)
        .expand(
          (row) => [
            row.title,
            if (row.note?.trim().isNotEmpty ?? false) row.note!.trim(),
          ],
        )
        .toSet();
    return names.where((name) => matchesName(name, input)).toList()..sort();
  }
}
