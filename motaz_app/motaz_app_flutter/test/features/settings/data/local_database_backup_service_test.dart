import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/enums/enums.dart';
import 'package:motaz_app_flutter/features/settings/data/local_database_backup_service.dart';

void main() {
  group('LocalDatabaseBackupService', () {
    test(
      'exports committed WAL data and pending work as a valid standalone snapshot',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'fastika-backup-test-',
        );
        final source = AppDatabase(
          NativeDatabase(File('${directory.path}/source.db')),
        );
        final writer = AppDatabase(
          NativeDatabase(File('${directory.path}/source.db')),
        );
        AppDatabase? restored;
        const deviceId = '11111111-1111-4111-8111-111111111111';
        const productId = '22222222-2222-4222-8222-222222222222';
        final now = DateTime(2026, 12, 8, 18);
        try {
          await source
              .into(source.devices)
              .insert(
                DevicesCompanion(
                  id: const Value(deviceId),
                  deviceName: const Value('Backup test'),
                  platform: const Value(DevicePlatform.ANDROID),
                  deviceCode: const Value('TEST'),
                  createdAt: Value(now),
                  lastActiveAt: Value(now),
                ),
              );
          await source.customStatement('PRAGMA journal_mode = WAL');
          await source.customStatement('PRAGMA wal_autocheckpoint = 0');
          await writer.customStatement('PRAGMA wal_autocheckpoint = 0');
          await writer.transaction(() async {
            await writer
                .into(writer.products)
                .insert(
                  ProductsCompanion(
                    id: const Value(productId),
                    name: const Value('Dubai chocolate'),
                    defaultSalePrice: const Value(13500),
                    deviceId: const Value(deviceId),
                    createdAt: Value(now),
                    updatedAt: Value(now),
                  ),
                );
            await writer
                .into(writer.syncOutbox)
                .insert(
                  SyncOutboxCompanion.insert(
                    id: '33333333-3333-4333-8333-333333333333',
                    entityType: ParentEntityType.PRODUCT,
                    entityId: productId,
                    operation: AuditOperation.CREATE,
                    payload: '{}',
                    rowVersion: 1,
                    deviceId: deviceId,
                    createdAt: now,
                  ),
                );
          });
          expect(
            await File('${directory.path}/source.db-wal').length(),
            greaterThan(0),
          );

          final bytes = await LocalDatabaseBackupService(
            source,
          ).createSnapshotBytes();
          final snapshot = File('${directory.path}/snapshot.db');
          await snapshot.writeAsBytes(bytes, flush: true);
          restored = AppDatabase(NativeDatabase(snapshot));

          final integrity = await restored
              .customSelect('PRAGMA integrity_check')
              .getSingle();
          expect(integrity.data.values.single, 'ok');
          expect(
            (await restored.select(restored.products).getSingle())
                .defaultSalePrice,
            13500,
          );
          expect(
            (await restored.select(restored.syncOutbox).getSingle()).status,
            SyncOutboxStatus.PENDING,
          );
          expect(
            (await source.select(source.products).getSingle()).name,
            'Dubai chocolate',
          );
        } finally {
          await restored?.close();
          await writer.close();
          await source.close();
          await directory.delete(recursive: true);
        }
      },
    );

    test('uses unrestricted picker on Android import', () {
      final options = LocalDatabaseBackupService.databaseImportPickerOptions(
        operatingSystem: 'android',
      );

      expect(options.type, FileType.any);
      expect(options.allowedExtensions, isNull);
    });

    test('keeps database extension filter on desktop import', () {
      final options = LocalDatabaseBackupService.databaseImportPickerOptions(
        operatingSystem: 'windows',
      );

      expect(options.type, FileType.custom);
      expect(options.allowedExtensions, const ['db', 'sqlite', 'backup']);
    });
  });
}
