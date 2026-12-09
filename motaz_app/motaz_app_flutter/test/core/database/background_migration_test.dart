import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:motaz_app_flutter/core/app_identity.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/enums/enums.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'version 13 upgrade preserves business data and adds reminder and retry storage',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fastika-migration-',
      );
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => directory.path);
      AppDatabase? db;
      try {
        expect((await getApplicationDocumentsDirectory()).path, directory.path);
        final file = File('${directory.path}/${AppIdentity.databaseFileName}');
        db = AppDatabase(NativeDatabase(file));
        final date = DateTime(2026, 12, 8);
        await db
            .into(db.devices)
            .insert(
              DevicesCompanion(
                id: const Value('11111111-1111-4111-8111-111111111111'),
                deviceName: const Value('Existing device'),
                platform: const Value(DevicePlatform.ANDROID),
                deviceCode: const Value('TEST'),
                createdAt: Value(date),
                lastActiveAt: Value(date),
              ),
            );
        await db.customStatement('DROP TABLE follow_up_task_states');
        await db.customStatement(
          'ALTER TABLE sync_outbox DROP COLUMN next_attempt_at',
        );
        await db.customStatement('PRAGMA user_version = 13');
        await db.close();
        db = AppDatabase(NativeDatabase(file));
        expect(
          (await db.select(db.devices).getSingle()).deviceName,
          'Existing device',
        );
        expect(await db.select(db.followUpTaskStates).get(), isEmpty);
        expect(
          (await db.customSelect('PRAGMA table_info(sync_outbox)').get()).any(
            (row) => row.read<String>('name') == 'next_attempt_at',
          ),
          isTrue,
        );
        expect(
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          ),
          14,
        );
      } finally {
        await db?.close();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        await directory.delete(recursive: true);
      }
    },
  );
}
