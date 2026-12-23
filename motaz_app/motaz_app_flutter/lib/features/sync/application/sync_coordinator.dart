import 'dart:async';

import 'package:motaz_app_client/motaz_app_client.dart' as server;
import 'package:drift/drift.dart' show TableUpdate, Value;

import '../../../core/auth/app_auth_session_manager.dart';
import '../../../core/connectivity/connectivity_provider.dart';
import '../../../core/database/app_database.dart' hide Client;
import '../../../core/database/device_service.dart';
import '../../../core/logging/app_logger.dart';
import '../../../core/server/local_server_launcher.dart';
import '../../profit_distribution/data/distribution_repository.dart';
import '../domain/sync_state.dart';
import '../domain/sync_failure.dart';
import '../../../core/database/enums/enums.dart';
import 'attachment_uploader.dart';
import 'outbox_processor.dart';
import 'pull_processor.dart';
import 'server_database_binding_service.dart';
import 'sync_execution_lease.dart';

class SyncCoordinator {
  SyncCoordinator({
    required AppDatabase db,
    required server.Client serverClient,
    required DeviceService deviceService,
    required DistributionRepository distributionRepository,
    required Stream<ConnectivityStatus> connectivityStream,
    required LocalServerLauncher localServerLauncher,
    required dynamic sessionManager,
    Future<void> Function()? requestBackgroundSync,
  }) : _db = db,
       _lease = SyncExecutionLease(db),
       _requestBackgroundSync = requestBackgroundSync,
       _serverClient = serverClient,
       _deviceService = deviceService,
       _distributionRepository = distributionRepository,
       _connectivityStream = connectivityStream,
       _localServerLauncher = localServerLauncher,
       _sessionManager = sessionManager,
       _serverDatabaseBinding = ServerDatabaseBindingService(
         db: db,
         serverClient: serverClient,
       ),
       _attachmentUploader = AttachmentUploader(
         db: db,
         serverClient: serverClient,
         deviceService: deviceService,
       ) {
    _outboxProcessor = OutboxProcessor(
      db: db,
      serverClient: serverClient,
      canProcess: _lease.isOwner,
    );
    _pullProcessor = PullProcessor(
      db: db,
      serverClient: serverClient,
      canApply: _lease.isOwner,
    );
    _connectivitySubscription = _connectivityStream.listen(
      _onConnectivityChanged,
    );
    _outboxSubscription =
        (db.select(db.syncOutbox)
              ..where((t) => t.status.equals(SyncOutboxStatus.PENDING.index)))
            .watch()
            .listen((rows) {
              if (rows.isEmpty || _isRunning || _disposed) return;
              unawaited(_scheduleBackground());
              if (isOnline) requestSync();
            });
  }

  final server.Client _serverClient;
  final DeviceService _deviceService;
  final DistributionRepository _distributionRepository;
  final Stream<ConnectivityStatus> _connectivityStream;
  final LocalServerLauncher _localServerLauncher;
  final dynamic _sessionManager;
  final ServerDatabaseBindingService _serverDatabaseBinding;
  final AppDatabase _db;
  final SyncExecutionLease _lease;
  final Future<void> Function()? _requestBackgroundSync;
  late final OutboxProcessor _outboxProcessor;
  late final PullProcessor _pullProcessor;
  final AttachmentUploader _attachmentUploader;
  StreamSubscription<ConnectivityStatus>? _connectivitySubscription;
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  Timer? _retryTimer;
  StreamSubscription<List<SyncOutboxData>>? _outboxSubscription;
  bool _disposed = false;
  int _retryAttempt = 0;
  DateTime? _retryNotBefore;

  final _stateController = StreamController<SyncState>.broadcast();
  SyncState _state = const SyncState();
  bool _isRunning = false;
  bool _deviceRegistered = false;
  int _stateRevision = 0;
  ConnectivityStatus _lastConnectivity = ConnectivityStatus.offline;
  DateTime? _lastSyncAttempt;
  DateTime? _lastFullReconcile;

  Stream<SyncState> get stateStream => _stateController.stream;
  SyncState get currentState => _state;
  bool get isOnline => _lastConnectivity == ConnectivityStatus.online;

  Future<void> refreshPersistedState() => _readPersistedState();

  Future<void> _readPersistedState({bool leaseBusy = false}) async {
    final revision = _stateRevision;
    final runtime = await _lease.readRuntimeValues();
    if (_disposed || revision != _stateRevision) return;
    final lastSync = DateTime.tryParse(runtime['success'] ?? '');
    final lastUpload = DateTime.tryParse(runtime['upload'] ?? '');
    var state = _state.copyWith(
      lastSyncedAt: lastSync,
      lastUploadedAt: lastUpload,
    );
    if (!_isRunning || leaseBusy) {
      if (lastSync != _state.lastSyncedAt ||
          lastUpload != _state.lastUploadedAt) {
        _db.notifyUpdates({
          TableUpdate.onTable(_db.syncOutbox),
          TableUpdate.onTable(_db.localAttachmentStaging),
          TableUpdate.onTable(_db.conflictLogs),
        });
      }
      final outcome = runtime['cycle_outcome'];
      if (outcome == 'complete' || (outcome == null && lastSync != null)) {
        if (lastSync != _state.lastSyncedAt) {
          _retryAttempt = 0;
          _retryNotBefore = null;
        }
        state = state.copyWith(status: SyncPhase.idle, clearError: true);
      } else if (outcome == 'pending') {
        state = state.copyWith(status: SyncPhase.waiting, clearError: true);
      } else if (ServerDatabaseBindingService.isServerFingerprintChangedMessage(
        outcome,
      )) {
        state = state.copyWith(status: SyncPhase.error, errorMessage: outcome);
      } else {
        for (final kind in SyncFailureKind.values) {
          if (kind.name == outcome) {
            state = _failureState(state, kind);
            break;
          }
        }
      }
    }
    final manager = _sessionManager;
    if (!_isRunning &&
        manager is AppAuthSessionManager &&
        manager.localOwner?.active == true) {
      final session = manager.authInfo;
      if (session == null || !manager.localOwner!.accepts(session)) {
        state = _failureState(state, SyncFailureKind.signInRequired);
      } else if (state.failure == SyncFailureKind.signInRequired) {
        _retryNotBefore = null;
        _lastSyncAttempt = null;
        state = state.copyWith(status: SyncPhase.waiting, clearError: true);
      }
    }
    _emitState(state);
  }

  void _emitState(SyncState newState) {
    _stateRevision++;
    _state = newState;
    if (!_disposed) _stateController.add(newState);
  }

  Future<bool> ensureDeviceRegistered() async {
    if (_deviceRegistered) {
      // Older sync endpoints can return an empty result for an invalid session.
      await _serverClient.health.authenticatedPing();
      return true;
    }
    final device = await _deviceService.ensureCurrentDevice();
    final request = server.DeviceRegistrationRequest(
      deviceId: device.id,
      deviceCode: device.deviceCode,
      platform: device.platform.name,
      deviceName: device.deviceName,
    );
    final response = await _serverClient.device.registerDevice(request);
    if (response.success) {
      _deviceRegistered = true;
      AppLogger.sync.info('Device registered');
      return true;
    }
    if (response.errorMessage == 'Authentication required') {
      throw const server.ServerpodClientException(
        'Authentication required',
        401,
      );
    }
    return false;
  }

  Future<void> _ensureStoredSession() async {
    final manager = _sessionManager;
    if (manager is AppAuthSessionManager) {
      await manager.restore();
      if (!manager.isAuthenticated) {
        AppLogger.sync.info(
          'No stored sync credential; skipping server calls.',
        );
        throw const AuthSessionRejected();
      }
    }
  }

  Future<void> runSyncCycle() async {
    if (_isRunning || _disposed) return;
    if (_retryNotBefore case final retryAt?
        when DateTime.now().isBefore(retryAt)) {
      _scheduleRetry(retryAt.difference(DateTime.now()));
      return;
    }
    if (_lastSyncAttempt != null &&
        DateTime.now().difference(_lastSyncAttempt!) <
            const Duration(seconds: 10)) {
      _debounceTimer?.cancel();
      _debounceTimer = Timer(
        const Duration(seconds: 10) -
            DateTime.now().difference(_lastSyncAttempt!),
        () => unawaited(_startServerAndSync()),
      );
      return;
    }
    _isRunning = true;
    var acquired = false;
    try {
      await refreshPersistedState();
      acquired = await _lease.acquire();
      if (!acquired) {
        await _readPersistedState(leaseBusy: true);
        _watchWorkerCompletion();
        return;
      }
      _lastSyncAttempt = DateTime.now();
      await _ensureStoredSession();
      _emitState(_state.copyWith(status: SyncPhase.pulling, clearError: true));
      await _outboxProcessor.recoverInterrupted();
      await (_db.update(
        _db.localAttachmentStaging,
      )..where((t) => t.uploadStatus.equals('IN_PROGRESS'))).write(
        const LocalAttachmentStagingCompanion(uploadStatus: Value('PENDING')),
      );
      _lastFullReconcile ??= await _lease.readCheckpoint('full_pull');
      final bindingResult = await _serverDatabaseBinding.validate();
      if (!await _lease.isOwner()) return;
      if (!bindingResult.allowed) {
        if (bindingResult.message case final message?) {
          await _saveCycleOutcome(message);
        }
        _emitState(
          _state.copyWith(
            status: SyncPhase.error,
            errorMessage: bindingResult.message,
          ),
        );
        return;
      }

      final isDeviceRegistered = await ensureDeviceRegistered();
      if (!isDeviceRegistered) {
        throw StateError('Device registration rejected');
      }
      final device = await _deviceService.ensureCurrentDevice();
      await _pullProcessor.pullPendingConflicts();
      _emitState(_state.copyWith(status: SyncPhase.pushing, clearError: true));
      await _pushPending();
      if (!await _lease.isOwner()) return;
      await refreshPersistedState();
      _emitState(_state.copyWith(status: SyncPhase.pulling, clearError: true));
      final fullReconcileDue = _isFullReconcileDue();
      await _pullProcessor.pullAllEntityTypes(forceFull: fullReconcileDue);
      if (!await _lease.isOwner()) return;
      if (fullReconcileDue) {
        _lastFullReconcile = DateTime.now();
        await _lease.saveCheckpoint('full_pull', _lastFullReconcile!);
      }
      await _pullProcessor.pullPendingConflicts();
      await _distributionRepository.ensurePreviousMonthDistributed(
        deviceId: device.id,
      );
      if (!await _lease.isOwner()) return;
      _emitState(_state.copyWith(status: SyncPhase.pushing));
      await _pushPending();
      final attachmentInterruption = await _attachmentUploader.processPending();
      if (attachmentInterruption != null) throw attachmentInterruption;
      if (!await _lease.isOwner()) return;
      await refreshPersistedState();
      await _pullProcessor.pullPendingConflicts();
      final retryDelay = await _outboxProcessor.nextRetryDelay();
      if (retryDelay != null) {
        await _saveCycleOutcome('pending');
        _waitAndRetry(delay: retryDelay);
        return;
      }
      _retryAttempt = 0;
      _retryNotBefore = null;
      _retryTimer?.cancel();
      final completedAt = DateTime.now();
      final recorded = await _db.transaction(() async {
        if (!await _lease.isOwner()) return false;
        await _lease.saveCheckpoint('success', completedAt);
        await _lease.saveRuntimeValue('cycle_outcome', 'complete');
        return true;
      });
      if (!recorded) return;
      _emitState(
        _state.copyWith(
          status: SyncPhase.idle,
          lastSyncedAt: completedAt,
          clearError: true,
        ),
      );
    } catch (e) {
      final kind = syncFailureKind(e);
      AppLogger.sync.warning('Sync cycle incomplete (${kind.name})');
      try {
        if (acquired) {
          await _readPersistedState();
          await _saveCycleOutcome(kind.name);
        }
      } catch (error) {
        AppLogger.sync.warning('Could not record cycle (${error.runtimeType})');
      }
      if (kind.retryable) {
        _waitAndRetry(failure: kind);
      } else {
        _emitState(_failureState(_state, kind));
      }
    } finally {
      try {
        if (acquired) await _lease.release();
      } finally {
        _isRunning = false;
      }
    }
  }

  Future<void> _pushPending() async {
    final interruption = await _outboxProcessor.processPending();
    if (interruption != null) throw interruption;
  }

  Future<void> _saveCycleOutcome(String outcome) => _db.transaction(() async {
    if (await _lease.isOwner()) {
      await _lease.saveRuntimeValue('cycle_outcome', outcome);
    }
  });

  SyncState _failureState(SyncState state, SyncFailureKind kind) =>
      state.copyWith(
        status: kind.retryable ? SyncPhase.waiting : SyncPhase.error,
        errorMessage: kind.message,
        failure: kind,
      );

  Future<void> syncNow() async {
    if (!isOnline) {
      if (!_isRunning && _state.status == SyncPhase.idle) {
        _emitState(
          _state.copyWith(status: SyncPhase.waiting, clearError: true),
        );
      }
      return;
    }
    final serverReady =
        !_localServerLauncher.shouldAutoStart ||
        await _localServerLauncher.ensureReady();
    if (!serverReady) {
      AppLogger.sync.info('Sync delayed: local Serverpod is not ready yet.');
      _emitState(
        _state.copyWith(
          status: SyncPhase.error,
          errorMessage: 'Local Serverpod is not ready yet',
        ),
      );
      return;
    }
    await runSyncCycle();
  }

  Future<void> retryAndSync() async {
    // A different engine may still own an upload; never reset its running row.
    await (_db.update(_db.syncOutbox)..where(
          (row) => row.status.isIn([
            SyncOutboxStatus.FAILED.index,
            SyncOutboxStatus.PENDING.index,
          ]),
        ))
        .write(
          const SyncOutboxCompanion(
            status: Value(SyncOutboxStatus.PENDING),
            retryCount: Value(0),
            nextAttemptAt: Value(null),
          ),
        );
    _lastSyncAttempt = null;
    _retryNotBefore = null;
    await syncNow();
  }

  Future<void> resetLocalDataForCurrentServerAndSync() async {
    if (_isRunning) return;

    _isRunning = true;
    var acquired = false;
    try {
      acquired = await _lease.acquire();
      if (!acquired) return;
      _emitState(
        _state.copyWith(
          status: SyncPhase.pulling,
          clearError: true,
          pendingCount: 0,
          failedCount: 0,
          unresolvedConflictCount: 0,
        ),
      );
      await _serverDatabaseBinding.resetLocalDataAndBindToCurrentServer();
      await _lease.clearCheckpoints();
      _deviceRegistered = false;
      _lastSyncAttempt = null;
      _lastFullReconcile = null;
      _retryNotBefore = null;
      _emitState(const SyncState());
    } catch (e) {
      final kind = syncFailureKind(e);
      AppLogger.sync.warning('Local reset failed (${kind.name})');
      _emitState(_failureState(_state, kind));
      return;
    } finally {
      if (acquired) await _lease.release();
      _isRunning = false;
    }

    await syncNow();
  }

  bool _isFullReconcileDue() {
    final now = DateTime.now();
    return _lastFullReconcile == null ||
        now.difference(_lastFullReconcile!) > const Duration(hours: 24);
  }

  void _onConnectivityChanged(ConnectivityStatus status) {
    final wasOnline = isOnline;
    _lastConnectivity = status;
    if (status == ConnectivityStatus.online) {
      if (wasOnline) return;
      _debounceTimer?.cancel();
      _debounceTimer = Timer(const Duration(seconds: 5), () {
        unawaited(_startServerAndSync());
      });
      _periodicTimer?.cancel();
      _periodicTimer = Timer.periodic(const Duration(minutes: 10), (_) {
        unawaited(_startServerAndSync());
      });
    } else {
      _debounceTimer?.cancel();
      _periodicTimer?.cancel();
      _retryTimer?.cancel();
      if (!_isRunning &&
          _state.status == SyncPhase.idle &&
          _state.lastSyncedAt == null) {
        _emitState(
          _state.copyWith(status: SyncPhase.waiting, clearError: true),
        );
      }
    }
  }

  Future<void> _startServerAndSync() async {
    if (!isOnline || _disposed) return;
    final serverReady =
        !_localServerLauncher.shouldAutoStart ||
        await _localServerLauncher.ensureReady();
    if (!serverReady) {
      AppLogger.sync.info('Sync delayed: local Serverpod is not ready yet.');
      _emitState(
        _state.copyWith(
          status: SyncPhase.error,
          errorMessage: 'Local Serverpod is not ready yet',
        ),
      );
      return;
    }
    await runSyncCycle();
  }

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _outboxSubscription?.cancel();
    _connectivitySubscription?.cancel();
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _stateController.close();
  }

  void requestSync() {
    if (_disposed || _isRunning) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(seconds: 2), () {
      unawaited(_startServerAndSync());
    });
  }

  Future<void> _scheduleBackground() async {
    try {
      await _requestBackgroundSync?.call();
    } catch (error) {
      AppLogger.sync.warning(
        'Could not schedule background sync (${error.runtimeType})',
      );
    }
  }

  void _waitAndRetry({Duration? delay, SyncFailureKind? failure}) {
    _emitState(
      failure == null
          ? _state.copyWith(status: SyncPhase.waiting, clearError: true)
          : _failureState(_state, failure),
    );
    unawaited(_scheduleBackground());
    final retryDelay = delay ?? syncRetryDelay(_retryAttempt++);
    _retryNotBefore = DateTime.now().add(retryDelay);
    _scheduleRetry(retryDelay);
  }

  void _scheduleRetry(Duration delay) {
    _retryTimer?.cancel();
    if (_disposed || !isOnline) return;
    _retryTimer = Timer(delay, () {
      unawaited(
        _retryAfterReadingWorker().catchError((Object error) {
          AppLogger.sync.warning(
            'Could not resume sync (${error.runtimeType})',
          );
          _scheduleRetry(syncRetryDelay(_retryAttempt++));
        }),
      );
    });
  }

  void _watchWorkerCompletion() => _scheduleRetry(const Duration(seconds: 5));

  Future<void> _retryAfterReadingWorker() async {
    if (_disposed || _isRunning || !isOnline) return;
    final previous = _state.lastSyncedAt;
    await refreshPersistedState();
    if (_disposed || _isRunning || !isOnline) return;
    if (_state.status == SyncPhase.idle &&
        previous != _state.lastSyncedAt &&
        await _outboxProcessor.nextRetryDelay() == null) {
      return;
    }
    await _startServerAndSync();
  }
}
