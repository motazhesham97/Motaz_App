import 'dart:async';

import 'package:motaz_app_client/motaz_app_client.dart' as server;
import 'package:drift/drift.dart' show Value;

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

  final _stateController = StreamController<SyncState>.broadcast();
  SyncState _state = const SyncState();
  bool _isRunning = false;
  bool _deviceRegistered = false;
  bool _authSessionReady = false;
  ConnectivityStatus _lastConnectivity = ConnectivityStatus.offline;
  DateTime? _lastSyncAttempt;
  DateTime? _lastFullReconcile;

  Stream<SyncState> get stateStream => _stateController.stream;
  SyncState get currentState => _state;
  bool get isOnline => _lastConnectivity == ConnectivityStatus.online;

  Future<void> refreshPersistedState() async {
    final lastSync = await _lease.readCheckpoint('success');
    final lastUpload = await _lease.readCheckpoint('upload');
    if (!_disposed) {
      _emitState(
        _state.copyWith(lastSyncedAt: lastSync, lastUploadedAt: lastUpload),
      );
    }
  }

  void _emitState(SyncState newState) {
    _state = newState;
    if (!_disposed) _stateController.add(newState);
  }

  Future<bool> ensureDeviceRegistered() async {
    if (_deviceRegistered) return true;
    final authReady = await _ensureAuthSessionInitialized();
    if (!authReady) {
      AppLogger.sync.warning(
        'Device registration skipped: Authentication required',
      );
      return false;
    }

    final device = await _deviceService.ensureCurrentDevice();
    try {
      final request = server.DeviceRegistrationRequest(
        deviceId: device.id,
        deviceCode: device.deviceCode,
        platform: device.platform.name,
        deviceName: device.deviceName,
      );
      final response = await _serverClient.device.registerDevice(request);
      if (response.success) {
        _deviceRegistered = true;
        AppLogger.sync.info('Device registered: ${device.id}');
        return true;
      }
      AppLogger.sync.warning(
        'Device registration failed: ${response.errorMessage}',
      );
      final errorMessage = response.errorMessage?.toLowerCase() ?? '';
      if (errorMessage.contains('authentication')) {
        _authSessionReady = false;
      }
      return false;
    } catch (e) {
      if (isTransientSyncFailure(e)) rethrow;
      AppLogger.sync.warning('Device registration error: $e');
      return false;
    }
  }

  Future<bool> _ensureAuthSessionInitialized() async {
    if (_authSessionReady) return true;

    try {
      final result = _sessionManager.restore();
      if (result is Future) {
        await result;
      }
      _authSessionReady = _hasStoredAuthSession();
      if (_authSessionReady) {
        final serverValidated = await _validateServerAuthentication();
        if (serverValidated != null) {
          _authSessionReady = serverValidated;
        }
      }
      return _authSessionReady;
    } on NoSuchMethodError {
      _authSessionReady = true;
      return true;
    } catch (e) {
      if (isTransientSyncFailure(e)) rethrow;
      AppLogger.sync.warning(
        'Auth session initialization before sync failed: $e',
      );
      _authSessionReady = false;
      return false;
    }
  }

  Future<bool?> _validateServerAuthentication() async {
    try {
      final result = _sessionManager.validateAuthentication();
      if (result is Future) {
        await result.timeout(const Duration(seconds: 20));
        return _hasStoredAuthSession();
      }
      return _hasStoredAuthSession();
    } on NoSuchMethodError {
      return null;
    } on TimeoutException catch (e) {
      AppLogger.sync.warning(
        'Server auth validation timed out; continuing with stored session: $e',
      );
      return null;
    } catch (e) {
      if (isTransientSyncFailure(e)) rethrow;
      AppLogger.sync.warning(
        'Sync skipped: could not verify server auth session: $e',
      );
      return false;
    }
  }

  bool _hasStoredAuthSession() {
    try {
      final isAuthenticated = _sessionManager.isAuthenticated;
      if (isAuthenticated is bool) {
        return isAuthenticated;
      }
      return true;
    } on NoSuchMethodError {
      return true;
    } catch (_) {
      return true;
    }
  }

  Future<void> runSyncCycle() async {
    if (_isRunning || _disposed) return;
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
        _emitState(
          _state.copyWith(status: SyncPhase.waiting, clearError: true),
        );
        _retryTimer?.cancel();
        _retryTimer = Timer(
          const Duration(seconds: 5),
          () => unawaited(runSyncCycle()),
        );
        return;
      }
      await _outboxProcessor.recoverInterrupted();
      await (_db.update(
        _db.localAttachmentStaging,
      )..where((t) => t.uploadStatus.equals('IN_PROGRESS'))).write(
        const LocalAttachmentStagingCompanion(uploadStatus: Value('PENDING')),
      );
      _lastFullReconcile ??= await _lease.readCheckpoint('full_pull');
      _state = _state.copyWith(
        lastSyncedAt: await _lease.readCheckpoint('success'),
      );
      final bindingResult = await _serverDatabaseBinding.validate();
      if (!bindingResult.allowed) {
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
        AppLogger.sync.info(
          'Sync delayed: authentication session is not ready yet.',
        );
        _emitState(
          _state.copyWith(
            status: SyncPhase.error,
            errorMessage: 'Authentication required',
          ),
        );
        return;
      }
      _lastSyncAttempt = DateTime.now();
      final device = await _deviceService.ensureCurrentDevice();
      await _pullProcessor.pullPendingConflicts();
      _emitState(_state.copyWith(status: SyncPhase.pushing, clearError: true));
      await _outboxProcessor.processPending();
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
      await _outboxProcessor.processPending();
      await _attachmentUploader.processPending();
      await refreshPersistedState();
      await _pullProcessor.pullPendingConflicts();
      final retryDelay = await _outboxProcessor.nextRetryDelay();
      if (retryDelay != null) {
        _waitAndRetry(delay: retryDelay);
        return;
      }
      _retryAttempt = 0;
      await _lease.saveCheckpoint('success', DateTime.now());
      _emitState(
        _state.copyWith(
          status: SyncPhase.idle,
          lastSyncedAt: DateTime.now(),
          clearError: true,
        ),
      );
    } catch (e) {
      if (isTransientSyncFailure(e)) {
        AppLogger.sync.info(
          'Sync will retry after transient connection loss: $e',
        );
        _waitAndRetry();
        return;
      }
      AppLogger.sync.warning('Sync cycle error: $e');
      _emitState(
        _state.copyWith(
          status: SyncPhase.error,
          errorMessage: e.toString(),
        ),
      );
    } finally {
      if (acquired) await _lease.release();
      _isRunning = false;
    }
  }

  Future<void> syncNow() async {
    if (!isOnline) {
      _emitState(
        _state.copyWith(
          status: SyncPhase.waiting,
          clearError: true,
        ),
      );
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
    await _db.customStatement(
      'UPDATE sync_outbox SET status = ?, retry_count = 0, next_attempt_at = NULL '
      'WHERE status IN (?, ?)',
      [
        SyncOutboxStatus.PENDING.index,
        SyncOutboxStatus.FAILED.index,
        SyncOutboxStatus.PENDING.index,
      ],
    );
    _lastSyncAttempt = null;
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
      _emitState(
        _state.copyWith(
          status: SyncPhase.idle,
          clearError: true,
          pendingCount: 0,
          failedCount: 0,
          unresolvedConflictCount: 0,
        ),
      );
    } catch (e) {
      AppLogger.sync.warning('Local reset for current server failed: $e');
      _emitState(
        _state.copyWith(
          status: SyncPhase.error,
          errorMessage: e.toString(),
        ),
      );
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
      _emitState(_state.copyWith(status: SyncPhase.waiting, clearError: true));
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
      AppLogger.sync.warning('Could not schedule background sync: $error');
    }
  }

  void _waitAndRetry({Duration? delay}) {
    _emitState(_state.copyWith(status: SyncPhase.waiting, clearError: true));
    unawaited(_scheduleBackground());
    _retryTimer?.cancel();
    if (!_disposed) {
      _retryTimer = Timer(delay ?? syncRetryDelay(_retryAttempt++), () {
        unawaited(_startServerAndSync());
      });
    }
  }
}
