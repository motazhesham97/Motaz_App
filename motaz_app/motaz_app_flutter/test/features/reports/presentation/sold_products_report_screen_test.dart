import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/connectivity/connectivity_provider.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/database_provider.dart';
import 'package:motaz_app_flutter/core/utils/date_range.dart';
import 'package:motaz_app_flutter/features/reports/application/report_providers.dart';
import 'package:motaz_app_flutter/features/reports/data/sold_products_report.dart';
import 'package:motaz_app_flutter/features/reports/presentation/sold_products_report_screen.dart';
import 'package:motaz_app_flutter/features/sync/application/sync_providers.dart';
import 'package:motaz_app_flutter/features/sync/domain/sync_state.dart';

void main() {
  for (final size in [const Size(390, 844), const Size(1200, 900)]) {
    testWidgets(
      'shows client quantities and per-product totals and changes dates at $size',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final font = FontLoader('Cairo')
          ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'));
        await font.load();
        final icons = FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        DateRange? requested;
        final capture = GlobalKey();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              connectivityProvider.overrideWith(
                (ref) => Stream.value(ConnectivityStatus.offline),
              ),
              syncStateProvider.overrideWith(
                (ref) => Stream.value(const SyncState()),
              ),
              pendingCountProvider.overrideWith((ref) => Stream.value(0)),
              failedOutboxCountProvider.overrideWith((ref) => Stream.value(0)),
              unresolvedConflictCountProvider.overrideWith(
                (ref) => Stream.value(0),
              ),
              soldProductsReportProvider.overrideWith((ref, range) async {
                requested = range;
                return SoldProductsReportData(
                  range: range,
                  rows: const [
                    SoldProductRow(
                      clientId: 'a',
                      clientName: 'بقالة طيبة',
                      productId: 'p',
                      productName: 'شوكولاتة دبي كلاسيك كبير',
                      quantity: 5,
                    ),
                    SoldProductRow(
                      clientId: 'b',
                      clientName: 'سوبرماركت الملكة أروى',
                      productId: 'p',
                      productName: 'شوكولاتة دبي كلاسيك كبير',
                      quantity: 7,
                    ),
                  ],
                );
              }),
            ],
            child: RepaintBoundary(
              key: capture,
              child: MaterialApp(
                theme: ThemeData.dark().copyWith(
                  textTheme: ThemeData.dark().textTheme.apply(
                    fontFamily: 'Cairo',
                  ),
                ),
                home: const Directionality(
                  textDirection: TextDirection.rtl,
                  child: SoldProductsReportScreen(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('بقالة طيبة'), findsOneWidget);
        expect(find.text('إجمالي كل منتج'), findsOneWidget);
        expect(find.text('12'), findsOneWidget);
        expect(find.text('تصدير PDF'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'build/test_artifacts/sold-products-${size.width.toInt()}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        await tester.tap(find.widgetWithText(ChoiceChip, 'اليوم'));
        await tester.pumpAndSettle();
        expect(requested!.type, DateRangeType.today);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1));
      },
    );
  }
}
