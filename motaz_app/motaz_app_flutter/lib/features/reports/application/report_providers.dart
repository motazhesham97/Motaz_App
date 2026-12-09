import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/database_provider.dart';
import '../../../core/utils/date_range.dart';
import '../data/client_reports_queries.dart';
import '../data/client_statement_queries.dart';
import '../data/report_models.dart';
import '../data/report_queries.dart';
import '../data/sold_products_report.dart';
import '../../profit_distribution/application/profit_providers.dart';

final reportQueriesProvider = Provider<ReportQueries>((ref) {
  ref.watch(financialChangesProvider);
  return ReportQueries(ref.watch(appDatabaseProvider));
});

final salesReportProvider =
    FutureProvider.family<SalesReportSummary, DateRange>((ref, range) {
      return ref.watch(reportQueriesProvider).getSalesReport(range);
    });

final soldProductsChangesProvider = StreamProvider<int>((ref) {
  final db = ref.watch(appDatabaseProvider);
  var revision = 0;
  return db
      .customSelect(
        'SELECT 1',
        readsFrom: {
          db.salesInvoices,
          db.salesInvoiceLines,
          db.clients,
          db.products,
        },
      )
      .watch()
      .map((_) => revision++);
});

final soldProductsReportProvider =
    FutureProvider.family<SoldProductsReportData, DateRange>((ref, range) {
      ref.watch(soldProductsChangesProvider);
      return ReportQueries(
        ref.watch(appDatabaseProvider),
      ).getSoldProductsReport(range);
    });

final profitReportProvider = FutureProvider.family<ProfitReportData, DateRange>(
  (ref, range) {
    return ref.watch(reportQueriesProvider).getProfitReport(range);
  },
);

final finalMonthlyReportProvider =
    FutureProvider.family<FinalMonthlyReportData, ({int year, int month})>(
      (ref, arg) {
        return ref
            .watch(reportQueriesProvider)
            .getFinalMonthlyReport(year: arg.year, month: arg.month);
      },
    );

final clientStatementQueriesProvider = Provider<ClientStatementQueries>((ref) {
  return ClientStatementQueries(ref.watch(appDatabaseProvider));
});

final clientReportsQueriesProvider = Provider<ClientReportsQueries>((ref) {
  return ClientReportsQueries(ref.watch(appDatabaseProvider));
});

final clientStatementProvider =
    FutureProvider.family<
      ClientStatementData,
      ({String clientId, DateRange range})
    >((ref, arg) {
      return ref
          .watch(clientStatementQueriesProvider)
          .getClientStatement(arg.clientId, arg.range);
    });

final clientReceivablesReportProvider =
    FutureProvider.family<
      ClientReceivablesReportData,
      ({DateRange range, String? clientId, String? clientName})
    >((ref, arg) {
      return ref
          .watch(clientReportsQueriesProvider)
          .getReceivablesReport(
            range: arg.range,
            clientId: arg.clientId,
            clientName: arg.clientName,
          );
    });

final clientProductSalesReportProvider =
    FutureProvider.family<
      ClientProductSalesReportData,
      ({
        String clientId,
        String clientName,
        DateRange range,
        String productQuery,
      })
    >((ref, arg) {
      return ref
          .watch(clientReportsQueriesProvider)
          .getClientProductSalesReport(
            clientId: arg.clientId,
            clientName: arg.clientName,
            range: arg.range,
            productQuery: arg.productQuery,
          );
    });
