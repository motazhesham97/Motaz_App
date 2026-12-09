enum SyncPhase {
  idle,
  pushing,
  pulling,
  waiting,
  error,
}

class SyncState {
  final SyncPhase status;
  final int pendingCount;
  final DateTime? lastSyncedAt;
  final DateTime? lastUploadedAt;
  final String? errorMessage;
  final int unresolvedConflictCount;
  final int failedCount;

  const SyncState({
    this.status = SyncPhase.idle,
    this.pendingCount = 0,
    this.lastSyncedAt,
    this.lastUploadedAt,
    this.errorMessage,
    this.unresolvedConflictCount = 0,
    this.failedCount = 0,
  });

  SyncState copyWith({
    SyncPhase? status,
    int? pendingCount,
    DateTime? lastSyncedAt,
    DateTime? lastUploadedAt,
    String? errorMessage,
    bool clearError = false,
    int? unresolvedConflictCount,
    int? failedCount,
  }) {
    return SyncState(
      status: status ?? this.status,
      pendingCount: pendingCount ?? this.pendingCount,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastUploadedAt: lastUploadedAt ?? this.lastUploadedAt,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      unresolvedConflictCount:
          unresolvedConflictCount ?? this.unresolvedConflictCount,
      failedCount: failedCount ?? this.failedCount,
    );
  }
}
