import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/enums/enums.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_repository.dart';
import 'package:motaz_app_flutter/features/follow_up/data/follow_up_task.dart';
import 'package:motaz_app_flutter/features/returns/data/return_repository.dart';

const deviceId = '11111111-1111-4111-8111-111111111111';
const clientId = '22222222-2222-4222-8222-222222222222';
const invoiceId = '33333333-3333-4333-8333-333333333333';

Future<void> seedFollowUp(AppDatabase db) async {
  final date = DateTime(2026, 12, 1);
  await db
      .into(db.devices)
      .insert(
        DevicesCompanion(
          id: const Value(deviceId),
          deviceName: const Value('Test'),
          platform: const Value(DevicePlatform.ANDROID),
          deviceCode: const Value('TEST'),
          createdAt: Value(date),
          lastActiveAt: Value(date),
        ),
      );
  await db
      .into(db.clients)
      .insert(
        ClientsCompanion(
          id: const Value(clientId),
          displayName: const Value('بقالة طيبة'),
          phone: const Value('777123456'),
          creditLimit: const Value(500000),
          invoiceCheckIntervalDays: const Value(2),
          createdAt: Value(date),
          updatedAt: Value(date),
          deviceId: const Value(deviceId),
        ),
      );
  await db
      .into(db.salesInvoices)
      .insert(
        SalesInvoicesCompanion(
          id: const Value(invoiceId),
          localRef: const Value('INV-TEST-1'),
          clientId: const Value(clientId),
          invoiceDate: Value(date),
          total: const Value(1000000),
          createdAt: Value(date),
          updatedAt: Value(date),
          deviceId: const Value(deviceId),
        ),
      );
}

void main() {
  test(
    'only the latest active delivery per customer and product can expire',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedFollowUp(db);
      final oldDate = DateTime(2026, 12, 2);
      final newDate = DateTime(2026, 12, 26);
      var now = DateTime(2026, 12, 30);
      final repo = FollowUpRepository(db, ReturnRepository(db), now: () => now);
      const product = '44444444-4444-4444-8444-444444444444';
      const other = '44444444-4444-4444-8444-444444444445';
      const latest = '33333333-3333-4333-8333-333333333334';
      for (final id in [product, other]) {
        await db
            .into(db.products)
            .insert(
              ProductsCompanion(
                id: Value(id),
                name: Value(
                  id == product ? 'شوكولاتة دبي صغير' : 'شوكولاتة دبي كبير',
                ),
                defaultSalePrice: const Value(30000),
                shelfLifeDays: const Value(30),
                createdAt: Value(oldDate),
                updatedAt: Value(oldDate),
                deviceId: const Value(deviceId),
              ),
            );
      }
      await db
          .update(db.salesInvoices)
          .write(
            SalesInvoicesCompanion(
              invoiceDate: Value(oldDate),
            ),
          );
      Future<void> line(
        int index,
        String sale,
        String productId,
        int quantity,
        DateTime produced,
      ) async {
        await db
            .into(db.salesInvoiceLines)
            .insert(
              SalesInvoiceLinesCompanion.insert(
                id: '55555555-5555-4555-8555-55555555555$index',
                invoiceId: sale,
                productId: productId,
                quantity: quantity,
                unitPrice: 30000,
                lineTotal: quantity * 30000,
                productionDate: Value(produced),
                createdAt: sale == latest ? newDate : oldDate,
                updatedAt: now,
              ),
            );
      }

      Future<List<FollowUpTask>> expiry({bool upcoming = false}) async =>
          (await repo.loadTasks(
            includeUpcoming: upcoming,
          )).where((t) => t.type == FollowUpTaskType.expiredProduct).toList();
      await line(1, invoiceId, product, 10, DateTime(2026, 11, 30));
      await line(2, invoiceId, other, 5, DateTime(2026, 11, 30));
      expect(await expiry(), hasLength(2));
      await db
          .into(db.salesInvoices)
          .insert(
            SalesInvoicesCompanion(
              id: const Value(latest),
              localRef: const Value('INV-TEST-2'),
              clientId: const Value(clientId),
              invoiceDate: Value(newDate),
              total: const Value(450000),
              createdAt: Value(newDate),
              updatedAt: Value(newDate),
              deviceId: const Value(deviceId),
            ),
          );
      await line(3, latest, product, 15, DateTime(2026, 12, 24));
      expect((await expiry()).single.productId, other);
      final next = (await expiry(
        upcoming: true,
      )).singleWhere((t) => t.productId == product);
      expect(next.invoiceId, latest);
      expect(next.dueAt, DateTime(2027, 1, 23));
      now = DateTime(2027, 1, 23);
      expect(
        (await expiry()).singleWhere((t) => t.productId == product).quantity,
        15,
      );
      await (db.update(
        db.salesInvoices,
      )..where((t) => t.id.equals(latest))).write(
        const SalesInvoicesCompanion(status: Value(RecordStatus.VOIDED)),
      );
      expect(
        (await expiry()).singleWhere((t) => t.productId == product).quantity,
        10,
      );
    },
  );

  test(
    'a receipt resolves a credit alert and a later threshold crossing creates a fresh chronological episode',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      var now = DateTime(2026, 12, 2, 12);
      try {
        await seedFollowUp(db);
        final repo = FollowUpRepository(
          db,
          ReturnRepository(db),
          now: () => now,
        );
        final original = (await repo.loadTasks()).single;
        await repo.snooze(original, DateTime(2026, 12, 10));
        await db
            .into(db.receipts)
            .insert(
              ReceiptsCompanion.insert(
                id: '88888888-8888-4888-8888-888888888888',
                localRef: const Value('REC-test'),
                receiptType: ReceiptType.GENERAL,
                clientId: clientId,
                amount: 600000,
                receiptDate: now,
                createdAt: now,
                updatedAt: now,
                deviceId: deviceId,
              ),
            );
        expect(
          (await repo.loadTasks(
            includeUpcoming: true,
          )).where((t) => t.type == FollowUpTaskType.creditLimit),
          isEmpty,
        );
        now = DateTime(2026, 12, 2, 13);
        await db
            .into(db.salesInvoices)
            .insert(
              SalesInvoicesCompanion(
                id: const Value('99999999-9999-4999-8999-999999999999'),
                localRef: const Value('INV-again'),
                clientId: const Value(clientId),
                invoiceDate: Value(now),
                total: const Value(200000),
                createdAt: Value(now),
                updatedAt: Value(now),
                deviceId: const Value(deviceId),
              ),
            );
        final returned = (await repo.loadTasks()).single;
        expect(returned.type, FollowUpTaskType.creditLimit);
        expect(returned.amount, 600000);
        expect(returned.firstSeenAt, now);
        expect(returned.episodeKey, isNot(original.episodeKey));
        expect(returned.snoozedUntil, isNull);
      } finally {
        await db.close();
      }
    },
  );
  test(
    'new invoice-gap and expiry tasks move above credit alerts by the hour, not type',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      var now = DateTime(2026, 12, 3, 14, 30);
      try {
        await seedFollowUp(db);
        await db
            .update(db.salesInvoices)
            .write(
              SalesInvoicesCompanion(
                invoiceDate: Value(DateTime(2026, 12, 1, 15)),
                createdAt: Value(DateTime(2026, 12, 1, 15)),
              ),
            );
        const otherClient = '66666666-6666-4666-8666-666666666666';
        await db
            .into(db.clients)
            .insert(
              ClientsCompanion(
                id: const Value(otherClient),
                displayName: const Value('الملكة أروى'),
                creditLimit: const Value(500000),
                createdAt: Value(now),
                updatedAt: Value(now),
                deviceId: const Value(deviceId),
              ),
            );
        await db
            .into(db.salesInvoices)
            .insert(
              SalesInvoicesCompanion(
                id: const Value('77777777-7777-4777-8777-777777777777'),
                localRef: const Value('INV-SECOND'),
                clientId: const Value(otherClient),
                total: const Value(600000),
                invoiceDate: Value(DateTime(2026, 12, 3, 14)),
                createdAt: Value(DateTime(2026, 12, 3, 14)),
                updatedAt: Value(now),
                deviceId: const Value(deviceId),
              ),
            );
        const product = '44444444-4444-4444-8444-444444444444';
        await db
            .into(db.products)
            .insert(
              ProductsCompanion(
                id: const Value(product),
                name: const Value('شوكولاتة دبي'),
                defaultSalePrice: const Value(100000),
                shelfLifeDays: const Value(1),
                createdAt: Value(now),
                updatedAt: Value(now),
                deviceId: const Value(deviceId),
              ),
            );
        await db
            .into(db.salesInvoiceLines)
            .insert(
              SalesInvoiceLinesCompanion.insert(
                id: '55555555-5555-4555-8555-555555555555',
                invoiceId: invoiceId,
                productId: product,
                quantity: 10,
                unitPrice: 100000,
                lineTotal: 1000000,
                productionDate: Value(DateTime(2026, 12, 2, 16)),
                createdAt: DateTime(2026, 12, 2, 16),
                updatedAt: now,
              ),
            );
        final repo = FollowUpRepository(
          db,
          ReturnRepository(db),
          now: () => now,
        );
        var tasks = await repo.loadTasks();
        expect(tasks.map((t) => t.type), [
          FollowUpTaskType.creditLimit,
          FollowUpTaskType.creditLimit,
        ]);
        expect(tasks.first.clientId, otherClient);
        now = DateTime(2026, 12, 3, 15, 1);
        tasks = await repo.loadTasks();
        expect(tasks.first.type, FollowUpTaskType.invoiceGap);
        expect(tasks.first.firstSeenAt, DateTime(2026, 12, 3, 15));
        now = DateTime(2026, 12, 3, 16, 1);
        tasks = await repo.loadTasks();
        expect(tasks.map((t) => t.type), [
          FollowUpTaskType.expiredProduct,
          FollowUpTaskType.invoiceGap,
          FollowUpTaskType.creditLimit,
          FollowUpTaskType.creditLimit,
        ]);
        final order = tasks.map((t) => t.key).toList();
        expect((await repo.loadTasks()).map((t) => t.key), order);
      } finally {
        await db.close();
      }
    },
  );
  test(
    'repairs old credit discovery timestamps without removing existing snoozes',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final now = DateTime(2026, 12, 8);
      try {
        await seedFollowUp(db);
        final repo = FollowUpRepository(
          db,
          ReturnRepository(db),
          now: () => now,
        );
        await repo.loadTasks();
        final until = now.add(const Duration(days: 2));
        await (db.update(
          db.followUpTaskStates,
        )..where((t) => t.taskKey.like('creditLimit|%'))).write(
          FollowUpTaskStatesCompanion(
            firstSeenAt: Value(now),
            episodeKey: const Value(''),
            snoozedUntil: Value(until),
          ),
        );
        final tasks = await repo.loadTasks(includeUpcoming: true);
        final credit = tasks.singleWhere(
          (t) => t.type == FollowUpTaskType.creditLimit,
        );
        expect(credit.firstSeenAt, DateTime(2026, 12, 1));
        expect(credit.snoozedUntil, until);
        expect(tasks.first.type, FollowUpTaskType.invoiceGap);
        expect((await repo.loadTasks()).map((t) => t.type), [
          FollowUpTaskType.invoiceGap,
        ]);
      } finally {
        await db.close();
      }
    },
  );
  test(
    'expiry uses product shelf life and removes reminders when the invoice is voided',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      var now = DateTime(2026, 12, 8);
      const productId = '44444444-4444-4444-8444-444444444444';
      try {
        await seedFollowUp(db);
        await db
            .into(db.products)
            .insert(
              ProductsCompanion(
                id: const Value(productId),
                name: const Value('شوكولاتة دبي'),
                defaultSalePrice: const Value(100000),
                shelfLifeDays: const Value(10),
                createdAt: Value(now),
                updatedAt: Value(now),
                deviceId: const Value(deviceId),
              ),
            );
        await db
            .into(db.salesInvoiceLines)
            .insert(
              SalesInvoiceLinesCompanion.insert(
                id: '55555555-5555-4555-8555-555555555555',
                invoiceId: invoiceId,
                productId: productId,
                quantity: 10,
                unitPrice: 100000,
                lineTotal: 1000000,
                productionDate: Value(DateTime(2026, 12, 1)),
                createdAt: now,
                updatedAt: now,
              ),
            );
        final repo = FollowUpRepository(
          db,
          ReturnRepository(db),
          now: () => now,
        );
        expect(
          (await repo.loadTasks()).where(
            (t) => t.type == FollowUpTaskType.expiredProduct,
          ),
          isEmpty,
        );
        final upcoming = (await repo.loadTasks(
          includeUpcoming: true,
        )).singleWhere((t) => t.type == FollowUpTaskType.expiredProduct);
        expect(upcoming.dueAt, DateTime(2026, 12, 11));
        now = DateTime(2026, 12, 11);
        expect(
          (await repo.loadTasks()).where(
            (t) => t.type == FollowUpTaskType.expiredProduct,
          ),
          hasLength(1),
        );
        await (db.update(
          db.salesInvoices,
        )..where((t) => t.id.equals(invoiceId))).write(
          const SalesInvoicesCompanion(status: Value(RecordStatus.VOIDED)),
        );
        expect(
          (await repo.loadTasks(
            includeUpcoming: true,
          )).where((t) => t.type == FollowUpTaskType.expiredProduct),
          isEmpty,
        );
        expect(
          (await db.select(db.followUpTaskStates).get()).where(
            (s) => s.taskKey == upcoming.key,
          ),
          isEmpty,
        );
      } finally {
        await db.close();
      }
    },
  );
  test(
    'snooze survives reopening the database and reappears only when due',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fastika-follow-up-',
      );
      final file = File('${directory.path}/test.sqlite');
      var db = AppDatabase(NativeDatabase(file));
      var now = DateTime(2026, 12, 8, 17);
      try {
        await seedFollowUp(db);
        var repo = FollowUpRepository(db, ReturnRepository(db), now: () => now);
        final task = (await repo.loadTasks()).firstWhere(
          (t) => t.type == FollowUpTaskType.invoiceGap,
        );
        final until = DateTime(2026, 12, 10, 18);
        await repo.snooze(task, until);
        await db.close();
        db = AppDatabase(NativeDatabase(file));
        repo = FollowUpRepository(db, ReturnRepository(db), now: () => now);
        expect(
          (await repo.loadTasks()).where(
            (t) => t.type == FollowUpTaskType.invoiceGap,
          ),
          isEmpty,
        );
        expect(
          (await repo.loadTasks(
            includeUpcoming: true,
          )).singleWhere((t) => t.key == task.key).snoozedUntil,
          until,
        );
        now = until;
        expect(
          (await repo.loadTasks()).where(
            (t) => t.type == FollowUpTaskType.invoiceGap,
          ),
          hasLength(1),
        );
      } finally {
        await db.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'orders task types by persisted occurrence time instead of priority',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await seedFollowUp(db);
        final repo = FollowUpRepository(
          db,
          ReturnRepository(db),
          now: () => DateTime(2026, 12, 8),
        );
        await repo.loadTasks();
        await (db.update(
          db.followUpTaskStates,
        )..where((t) => t.taskKey.like('creditLimit|%'))).write(
          FollowUpTaskStatesCompanion(
            firstSeenAt: Value(DateTime(2026, 12, 2)),
          ),
        );
        final tasks = await repo.loadTasks();
        expect(tasks.map((t) => t.type), [
          FollowUpTaskType.invoiceGap,
          FollowUpTaskType.creditLimit,
        ]);
        expect(tasks.first.phone, '777123456');
        expect(tasks.last.message, contains('10000.00'));
      } finally {
        await db.close();
      }
    },
  );
}
