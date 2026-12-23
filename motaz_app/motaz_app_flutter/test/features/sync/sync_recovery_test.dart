import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/features/sync/application/sync_execution_lease.dart';
import 'package:motaz_app_flutter/features/sync/application/outbox_processor.dart';
import 'package:motaz_app_flutter/core/database/enums/enums.dart';
import 'package:motaz_app_client/motaz_app_client.dart' as api;
import 'package:motaz_app_flutter/features/sync/domain/sync_failure.dart';

const _dnsFailure = api.ServerpodClientException(
  "SocketException: Failed host lookup: 'example.test'",
  -1,
);

void main() {
  test(
    'retries aborted connections and temporary gateway errors without hiding auth or validation failures',
    () {
      expect(
        isTransientSyncFailure(_dnsFailure),
        isTrue,
      );
      expect(
        isTransientSyncFailure(
          const HandshakeException('Connection terminated during handshake'),
        ),
        isTrue,
      );
      expect(
        isTransientSyncFailure(
          const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
        ),
        isFalse,
      );
      expect(
        isTransientSyncFailure(
          const HttpException('Software caused connection abort'),
        ),
        isTrue,
      );
      expect(
        isTransientSyncFailure(
          const api.ServerpodClientException('gateway unavailable', 503),
        ),
        isTrue,
      );
      expect(
        isTransientSyncFailure(
          const api.ServerpodClientException('rate limit', 429),
        ),
        isTrue,
      );
      expect(
        isTransientSyncFailure(
          const api.ServerpodClientException('expired session', 401),
        ),
        isFalse,
      );
      expect(
        isTransientSyncFailure(
          const api.ServerpodClientException('invalid data', 400),
        ),
        isFalse,
      );
    },
  );
  test(
    'expired ownership recovers across database connections without false UI revisions',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fastika-sync-lease-',
      );
      final file = File('${directory.path}/test.sqlite');
      final first = AppDatabase(NativeDatabase(file));
      final second = AppDatabase(NativeDatabase(file));
      var now = DateTime(2026, 12, 8, 17);
      final oldOwner = SyncExecutionLease(first, now: () => now);
      final newOwner = SyncExecutionLease(second, now: () => now);
      try {
        expect(await oldOwner.acquire(), isTrue);
        final revisions = await first.tableRevisions();
        expect(await newOwner.acquire(), isFalse);
        now = now.add(const Duration(minutes: 4));
        expect(await newOwner.acquire(), isTrue);
        expect(await oldOwner.isOwner(), isFalse);
        await oldOwner.release();
        expect(await newOwner.isOwner(), isTrue);
        expect(await first.tableRevisions(), revisions);
        await second
            .into(second.devices)
            .insert(
              DevicesCompanion(
                id: const Value('11111111-1111-4111-8111-111111111111'),
                deviceName: const Value('Background device'),
                platform: const Value(DevicePlatform.ANDROID),
                deviceCode: const Value('TEST'),
                createdAt: Value(now),
                lastActiveAt: Value(now),
              ),
            );
        expect((await first.tableRevisions())['devices'], 1);
      } finally {
        await oldOwner.release();
        await newOwner.release();
        await first.close();
        await second.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test('only one sync owner can claim the shared database', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final foreground = SyncExecutionLease(db);
    final background = SyncExecutionLease(db);
    try {
      expect(await foreground.acquire(), isTrue);
      expect(await background.acquire(), isFalse);
      await foreground.release();
      expect(await background.acquire(), isTrue);
    } finally {
      await foreground.release();
      await background.release();
      await db.close();
    }
  });
  test(
    'a wrapped DNS failure stops the batch and preserves earlier acknowledgements',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      const deviceId = '11111111-1111-4111-8111-111111111111';
      const productId = '22222222-2222-4222-8222-222222222222';
      const outboxId = '33333333-3333-4333-8333-333333333333';
      const laterId = '44444444-4444-4444-8444-444444444444';
      const lastId = '55555555-5555-4555-8555-555555555555';
      var now = DateTime(2026, 12, 8, 17);
      final calls = <String>[];
      try {
        await db
            .into(db.devices)
            .insert(
              DevicesCompanion(
                id: const Value(deviceId),
                deviceName: const Value('Test'),
                platform: const Value(DevicePlatform.ANDROID),
                deviceCode: const Value('TEST'),
                createdAt: Value(now),
                lastActiveAt: Value(now),
              ),
            );
        await db
            .into(db.products)
            .insert(
              ProductsCompanion(
                id: const Value(productId),
                name: const Value('Dubai chocolate'),
                defaultSalePrice: const Value(10000),
                createdAt: Value(now),
                updatedAt: Value(now),
                deviceId: const Value(deviceId),
              ),
            );
        await db
            .into(db.syncOutbox)
            .insert(
              SyncOutboxCompanion.insert(
                id: outboxId,
                entityType: ParentEntityType.PRODUCT,
                entityId: productId,
                operation: AuditOperation.CREATE,
                payload: '{}',
                rowVersion: 1,
                deviceId: deviceId,
                createdAt: now,
                status: const Value(SyncOutboxStatus.IN_PROGRESS),
              ),
            );
        for (final (offset, id) in [laterId, lastId].indexed) {
          await db
              .into(db.syncOutbox)
              .insert(
                SyncOutboxCompanion.insert(
                  id: id,
                  entityType: ParentEntityType.PRODUCT,
                  entityId: id,
                  operation: AuditOperation.CREATE,
                  payload: '{}',
                  rowVersion: 1,
                  deviceId: deviceId,
                  createdAt: now.add(Duration(seconds: offset + 1)),
                ),
              );
        }
        final client = api.Client('http://127.0.0.1:1/');
        addTearDown(client.close);
        final processor = OutboxProcessor(
          db: db,
          serverClient: client,
          now: () => now,
          pushOverride: (request) async {
            calls.add(request.outboxId);
            if (calls.length == 2) {
              throw _dnsFailure;
            }
            return api.PushResponse(success: true, newRowVersion: 2);
          },
        );
        await processor.recoverInterrupted();
        expect(await processor.processPending(), same(_dnsFailure));
        expect(calls, [outboxId, laterId]);
        final rows = {
          for (final row in await db.select(db.syncOutbox).get()) row.id: row,
        };
        final pending = rows[laterId]!;
        expect(rows[outboxId]!.status, SyncOutboxStatus.COMPLETED);
        expect(rows[lastId]!.retryCount, 0);
        expect(rows[lastId]!.nextAttemptAt, isNull);
        expect(await SyncExecutionLease(db).readCheckpoint('upload'), now);
        expect(pending.status, SyncOutboxStatus.PENDING);
        expect(pending.nextAttemptAt, now.add(const Duration(seconds: 10)));
        expect(
          (await db.select(db.products).getSingle()).name,
          'Dubai chocolate',
        );
        now = now.add(const Duration(seconds: 10));
        expect(await processor.processPending(), isNull);
        expect(calls, [outboxId, laterId, laterId, lastId]);
        expect(
          (await db.select(db.syncOutbox).get()).map((row) => row.status),
          everyElement(SyncOutboxStatus.COMPLETED),
        );
        expect(
          (await db.select(db.products).getSingle()).syncStatus,
          SyncStatus.SYNCED,
        );
      } finally {
        await db.close();
      }
    },
  );
}
