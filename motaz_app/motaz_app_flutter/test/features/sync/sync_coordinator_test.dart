import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_client/motaz_app_client.dart' as server;
import 'package:motaz_app_flutter/core/auth/app_auth_session_manager.dart';
import 'package:motaz_app_flutter/core/auth/local_owner_access.dart';
import 'package:motaz_app_flutter/core/auth/shared_preferences_auth_storage.dart';
import 'package:motaz_app_flutter/core/connectivity/connectivity_provider.dart';
import 'package:motaz_app_flutter/core/database/app_database.dart';
import 'package:motaz_app_flutter/core/database/device_service.dart';
import 'package:motaz_app_flutter/core/database/enums/enums.dart';
import 'package:motaz_app_flutter/core/server/app_config.dart';
import 'package:motaz_app_flutter/core/server/local_server_launcher.dart';
import 'package:motaz_app_flutter/features/profit_distribution/data/distribution_repository.dart';
import 'package:motaz_app_flutter/features/profit_distribution/data/profit_engine.dart';
import 'package:motaz_app_flutter/features/sync/application/sync_coordinator.dart';
import 'package:motaz_app_flutter/features/sync/domain/sync_state.dart';
import 'package:motaz_app_flutter/features/sync/application/sync_execution_lease.dart';
import 'package:motaz_app_flutter/features/sync/domain/sync_failure.dart';
import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart'
    as auth;
import 'package:shared_preferences/shared_preferences.dart';

AppDatabase _createInMemoryDatabase() {
  return AppDatabase(
    NativeDatabase.memory(
      setup: (rawDb) {
        rawDb.execute('PRAGMA foreign_keys = ON');
      },
    ),
  );
}

const _deviceId = 'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11';
const _productId = 'b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a12';
const _outboxId = 'c0eebc99-9c0b-4ef8-bb6d-6bb9bd380a13';
final _now = DateTime(2026, 1, 1, 10);

Future<void> _seedPendingProduct(AppDatabase db) async {
  await db
      .into(db.devices)
      .insert(
        DevicesCompanion(
          id: const Value(_deviceId),
          deviceName: const Value('Test Device'),
          platform: const Value(DevicePlatform.ANDROID),
          deviceCode: const Value('t001'),
          createdAt: Value(_now),
          lastActiveAt: Value(_now),
        ),
      );
  await db
      .into(db.products)
      .insert(
        ProductsCompanion(
          id: const Value(_productId),
          name: const Value('Offline Product'),
          defaultSalePrice: const Value(25000),
          createdAt: Value(_now),
          updatedAt: Value(_now),
          deviceId: const Value(_deviceId),
          syncStatus: const Value(SyncStatus.PENDING),
        ),
      );
  await db
      .into(db.syncOutbox)
      .insert(
        SyncOutboxCompanion.insert(
          id: _outboxId,
          entityType: ParentEntityType.PRODUCT,
          entityId: _productId,
          operation: AuditOperation.CREATE,
          payload: jsonEncode({
            'id': _productId,
            'name': 'Offline Product',
            'syncStatus': SyncStatus.PENDING.index,
          }),
          rowVersion: 1,
          deviceId: _deviceId,
          createdAt: _now,
          status: const Value(SyncOutboxStatus.PENDING),
        ),
      );
}

class _SessionManager {
  bool get isAuthenticated => false;
}

void main() {
  late AppDatabase db;
  late SyncCoordinator coordinator;

  SyncCoordinator createCoordinator(server.Client client, Object manager) {
    return SyncCoordinator(
      db: db,
      serverClient: client,
      deviceService: DeviceService(db),
      distributionRepository: DistributionRepository(db, ProfitEngine(db)),
      connectivityStream: const Stream<ConnectivityStatus>.empty(),
      localServerLauncher: LocalServerLauncher(
        const AppConfig(
          apiUrl: 'http://127.0.0.1:1',
          apiUrlAndroid: 'http://127.0.0.1:1',
          runMode: 'test',
        ),
      ),
      sessionManager: manager,
    );
  }

  setUp(() async {
    db = _createInMemoryDatabase();
    await _seedPendingProduct(db);
    coordinator = createCoordinator(
      server.Client('http://127.0.0.1:1/'),
      _SessionManager(),
    );
  });

  tearDown(() async {
    coordinator.dispose();
    await db.close();
  });

  group('SyncCoordinator offline-first behavior', () {
    test(
      'missing cloud login preserves queued changes until reconnection',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final local = LocalOwnerAccess(prefs);
        final session = auth.AuthSuccess(
          authStrategy: 'jwt',
          token: 'test-token',
          authUserId: auth.UuidValue.fromString(_deviceId),
          scopeNames: {},
        );
        await local.grant(session, 'owner@example.test');
        final client = server.Client('http://127.0.0.1:1/');
        addTearDown(client.close);
        final manager = AppAuthSessionManager(
          caller: auth.Caller(client),
          localOwner: local,
          storage: auth.KeyValueClientAuthSuccessStorage(
            keyValueStorage: SharedPreferencesAuthStorage(prefs),
          ),
        );
        client.authKeyProvider = manager;
        coordinator.dispose();
        coordinator = createCoordinator(client, manager);
        await coordinator.refreshPersistedState();
        expect(
          coordinator.currentState.failure,
          SyncFailureKind.signInRequired,
        );
        await coordinator.runSyncCycle();
        expect(
          coordinator.currentState.failure,
          SyncFailureKind.signInRequired,
        );
        final queued = await db.select(db.syncOutbox).getSingle();
        expect(queued.status, SyncOutboxStatus.PENDING);
        expect(queued.retryCount, 0);
        expect(local.active, isTrue);
        await manager.saveLogin(session, 'owner@example.test');
        await coordinator.refreshPersistedState();
        expect(coordinator.currentState.failure, isNull);
        expect(coordinator.currentState.status, SyncPhase.waiting);
        expect(coordinator.currentState.lastSyncedAt, isNull);
      },
    );
    test(
      'loads persisted background success without acquiring its still-held sync lease',
      () async {
        final background = SyncExecutionLease(db);
        expect(await background.acquire(), isTrue);
        try {
          final at = DateTime(2026, 12, 9, 18);
          await background.saveCheckpoint('success', at);
          await background.saveCheckpoint(
            'upload',
            at.subtract(const Duration(seconds: 2)),
          );
          await coordinator.refreshPersistedState();
          expect(coordinator.currentState.lastSyncedAt, at);
          expect(
            coordinator.currentState.lastUploadedAt,
            at.subtract(const Duration(seconds: 2)),
          );
          expect(await background.isOwner(), isTrue);
        } finally {
          await background.release();
        }
      },
    );
    test(
      'distinguishes background upload from a completed sync and clears stale warnings',
      () async {
        final worker = SyncExecutionLease(db);
        expect(await worker.acquire(), isTrue);
        try {
          await worker.saveCheckpoint('upload', _now);
          await worker.saveRuntimeValue('cycle_outcome', 'network');
          await coordinator.refreshPersistedState();
          expect(coordinator.currentState.lastUploadedAt, _now);
          expect(coordinator.currentState.lastSyncedAt, isNull);
          expect(coordinator.currentState.status, SyncPhase.waiting);
          expect(coordinator.currentState.errorMessage, isNotEmpty);

          final completed = _now.add(const Duration(seconds: 10));
          await worker.saveCheckpoint('success', completed);
          await worker.saveRuntimeValue('cycle_outcome', 'complete');
          await coordinator.refreshPersistedState();
          expect(coordinator.currentState.status, SyncPhase.idle);
          expect(coordinator.currentState.lastSyncedAt, completed);
          expect(coordinator.currentState.lastUploadedAt, _now);
          expect(coordinator.currentState.errorMessage, isNull);
        } finally {
          await worker.release();
        }
      },
    );
    test(
      'keeps pending local data unchanged when sync is requested offline',
      () async {
        await coordinator.syncNow();

        final product = await (db.select(
          db.products,
        )..where((t) => t.id.equals(_productId))).getSingle();
        final outbox = await (db.select(
          db.syncOutbox,
        )..where((t) => t.id.equals(_outboxId))).getSingle();

        expect(coordinator.currentState.status, SyncPhase.waiting);
        expect(coordinator.currentState.errorMessage, isNull);
        expect(product.name, 'Offline Product');
        expect(product.syncStatus, SyncStatus.PENDING);
        expect(outbox.entityType, ParentEntityType.PRODUCT);
        expect(outbox.entityId, _productId);
        expect(outbox.status, SyncOutboxStatus.PENDING);
        expect(outbox.retryCount, 0);
      },
    );
  });
}
