import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/utils/date_range.dart';
import '../../../shared/widgets/app_drawer.dart';
import '../../../shared/widgets/date_range_picker.dart';
import '../application/report_providers.dart';
import '../data/sold_products_report.dart';
import '../pdf/pdf_file_names.dart';
import '../pdf/pdf_generator.dart';

class SoldProductsReportScreen extends ConsumerStatefulWidget {
  const SoldProductsReportScreen({super.key});
  @override
  ConsumerState<SoldProductsReportScreen> createState() =>
      _SoldProductsReportScreenState();
}

class _SoldProductsReportScreenState
    extends ConsumerState<SoldProductsReportScreen> {
  DateRange _range = DateRange.thisMonth();
  bool _exporting = false;

  @override
  Widget build(BuildContext context) {
    final report = ref.watch(soldProductsReportProvider(_range));
    return AppDrawerScaffold(
      title: 'المنتجات المباعة',
      currentRoute: '/reports/sold-products',
      leading: IconButton(
        tooltip: 'الرجوع للتقارير',
        icon: const BackButtonIcon(),
        onPressed: () => context.go('/reports'),
      ),
      child: Scaffold(
        floatingActionButton: report.maybeWhen(
          skipLoadingOnReload: true,
          data: (data) => data.rows.isEmpty
              ? null
              : FloatingActionButton.extended(
                  onPressed: _exporting ? null : () => _exportPdf(data),
                  icon: _exporting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.picture_as_pdf),
                  label: Text(_exporting ? 'جاري...' : 'تصدير PDF'),
                ),
          orElse: () => null,
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: DateRangePickerWidget(
                onRangeChanged: (range) => setState(() => _range = range),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: report.when(
                skipLoadingOnReload: true,
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (error, _) => Center(child: Text('خطأ: $error')),
                data: (data) {
                  if (data.rows.isEmpty) {
                    return const Center(child: Text('لا توجد منتجات مباعة'));
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                    itemCount: data.rows.length + data.productTotals.length + 2,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return _heading(context, 'حسب العميل');
                      }
                      if (index <= data.rows.length) {
                        final row = data.rows[index - 1];
                        return ListTile(
                          key: ValueKey('${row.clientId}:${row.productId}'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(row.clientName),
                          subtitle: Text(row.productName),
                          trailing: Text(
                            '${row.quantity}',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        );
                      }
                      if (index == data.rows.length + 1) {
                        return _heading(context, 'إجمالي كل منتج');
                      }
                      final total =
                          data.productTotals[index - data.rows.length - 2];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(total.productName),
                        trailing: Text(
                          '${total.quantity}',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _heading(BuildContext context, String label) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(
      label,
      style: Theme.of(
        context,
      ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
    ),
  );

  Future<void> _exportPdf(SoldProductsReportData data) async {
    if (_exporting) {
      return;
    }
    setState(() => _exporting = true);
    try {
      final path = await PdfGenerator.shareOrPrint(
        PdfReportRequest(PdfReportKind.soldProducts, data),
        PdfReportFileNames.forRange('المنتجات المباعة', range: data.range),
      );
      if (mounted) {
        PdfGenerator.showSavedSnackBar(context, path);
      }
    } catch (error) {
      if (mounted) {
        PdfGenerator.showExportError(context, error);
      }
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }
}
