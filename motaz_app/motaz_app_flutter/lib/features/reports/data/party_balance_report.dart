import '../../../core/database/enums/party_account.dart';
import '../../party_balances/data/party_balance_transaction.dart';
import '../../party_balances/data/party_transaction_filter.dart';

class PartyBalanceReportData {
  PartyBalanceReportData({
    required this.party,
    required this.filter,
    required List<PartyBalanceTransaction> transactions,
  }) : rows = List.unmodifiable(filter.apply(transactions));

  final PartyAccount party;
  final PartyTransactionFilter filter;
  final List<PartyBalanceTransaction> rows;
  int get net => rows.fold(0, (sum, row) => sum + row.amount);
}
