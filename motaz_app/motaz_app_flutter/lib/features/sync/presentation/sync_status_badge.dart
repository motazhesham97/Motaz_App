import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/auth/auth_state.dart';
import '../../auth/presentation/sign_in_screen.dart';
import '../../sync/application/sync_providers.dart';
import '../../sync/domain/sync_failure.dart';
import '../../sync/domain/sync_state.dart';

class SyncStatusBadge extends ConsumerWidget {
  const SyncStatusBadge({super.key, this.retryOverride});

  final Future<void> Function(WidgetRef ref)? retryOverride;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncStateAsync = ref.watch(syncStateProvider);
    final pendingAsync = ref.watch(pendingCountProvider);
    final failedAsync = ref.watch(failedOutboxCountProvider);
    final conflictAsync = ref.watch(unresolvedConflictCountProvider);

    return syncStateAsync.when(
      data: (syncState) {
        final pendingCount = pendingAsync.value ?? 0;
        final failedCount = failedAsync.value ?? 0;
        final conflictCount = conflictAsync.value ?? 0;
        return GestureDetector(
          onTap: () => _showSyncInfoSheet(context),
          child: _buildContent(
            syncState,
            pendingCount,
            failedCount,
            conflictCount,
          ),
        );
      },
      loading: () => const Padding(
        padding: EdgeInsets.all(8),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
      error: (_, _) =>
          const Icon(Icons.sync_problem, size: 20, color: Colors.grey),
    );
  }

  Widget _buildContent(
    SyncState syncState,
    int pendingCount,
    int failedCount,
    int conflictCount,
  ) {
    switch (syncState.status) {
      case SyncPhase.idle:
        if (failedCount > 0) return _buildFailedBadge(failedCount);
        if (conflictCount > 0) return _buildConflictBadge(conflictCount);
        if (pendingCount > 0) return _buildPendingBadge(pendingCount);
        if (syncState.errorMessage != null) {
          return const Icon(Icons.error_outline, size: 20, color: Colors.red);
        }
        if (syncState.lastSyncedAt == null) {
          return const Icon(
            Icons.sync_problem,
            size: 20,
            color: Colors.orange,
          );
        }
        return const Icon(Icons.check_circle, size: 20, color: Colors.green);
      case SyncPhase.pushing:
      case SyncPhase.pulling:
        return const Padding(
          padding: EdgeInsets.all(4),
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      case SyncPhase.error:
        if (failedCount > 0) return _buildFailedBadge(failedCount);
        if (conflictCount > 0) return _buildConflictBadge(conflictCount);
        return const Icon(Icons.error_outline, size: 20, color: Colors.red);
      case SyncPhase.waiting:
        return const Icon(Icons.schedule, size: 20, color: Colors.orange);
    }
  }

  Widget _buildPendingBadge(int count) {
    return Badge(
      label: Text(count.toString()),
      child: const Icon(Icons.cloud_upload_outlined, size: 20),
    );
  }

  Widget _buildConflictBadge(int count) {
    return Badge(
      label: Text(count.toString()),
      backgroundColor: Colors.orange,
      child: const Icon(
        Icons.warning_amber_rounded,
        size: 20,
        color: Colors.orange,
      ),
    );
  }

  Widget _buildFailedBadge(int count) {
    return Badge(
      label: Text(count.toString()),
      backgroundColor: Colors.red,
      child: const Icon(Icons.error_outline, size: 20, color: Colors.red),
    );
  }

  void _showSyncInfoSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => Consumer(
        builder: (sheetContext, ref, _) {
          final syncState =
              ref.watch(syncStateProvider).value ?? const SyncState();
          final pendingCount = ref.watch(pendingCountProvider).value ?? 0;
          final failedCount = ref.watch(failedOutboxCountProvider).value ?? 0;
          final conflictCount =
              ref.watch(unresolvedConflictCountProvider).value ?? 0;
          final needsSignIn =
              syncState.failure == SyncFailureKind.signInRequired;
          final hasOutstanding = pendingCount + failedCount + conflictCount > 0;
          final statusLabel = switch (syncState.status) {
            SyncPhase.idle when hasOutstanding =>
              'توجد تغييرات تحتاج إلى مزامنة أو مراجعة',
            SyncPhase.idle =>
              syncState.lastSyncedAt != null
                  ? 'متزامن'
                  : syncState.lastUploadedAt != null
                  ? 'تم رفع معاملات؛ لم تكتمل دورة المزامنة'
                  : 'لم تتم المزامنة بعد',
            SyncPhase.pushing || SyncPhase.pulling => 'قيد المزامنة',
            SyncPhase.error when needsSignIn => 'المزامنة تحتاج تسجيل الدخول',
            SyncPhase.error => 'خطأ في المزامنة',
            SyncPhase.waiting
                when syncState.lastUploadedAt != null &&
                    (syncState.lastSyncedAt == null ||
                        syncState.lastUploadedAt!.isAfter(
                          syncState.lastSyncedAt!,
                        )) =>
              'نجح الرفع ولم تكتمل دورة المزامنة',
            SyncPhase.waiting => 'بانتظار الاتصال أو إعادة المحاولة تلقائيًا',
          };

          final hasCompletedSync =
              syncState.status == SyncPhase.idle &&
              !hasOutstanding &&
              syncState.lastSyncedAt != null &&
              syncState.errorMessage == null;
          final statusIcon = switch (syncState.status) {
            SyncPhase.error => Icons.error_outline,
            SyncPhase.waiting => Icons.schedule,
            SyncPhase.idle =>
              hasCompletedSync ? Icons.check_circle : Icons.sync_problem,
            SyncPhase.pushing || SyncPhase.pulling => Icons.sync,
          };
          final statusColor = switch (syncState.status) {
            SyncPhase.error => Colors.red,
            SyncPhase.waiting => Colors.orange,
            SyncPhase.idle => hasCompletedSync ? Colors.green : Colors.orange,
            SyncPhase.pushing || SyncPhase.pulling => Colors.blue,
          };

          final maxHeight = MediaQuery.of(sheetContext).size.height * 0.86;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: BoxDecoration(
                          color: Colors.grey[300],
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    ListTile(
                      leading: Icon(statusIcon, color: statusColor),
                      title: Text(
                        statusLabel,
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.cloud_upload_outlined),
                      title: Text(
                        'التغييرات المعلقة: $pendingCount',
                        textAlign: TextAlign.right,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.access_time),
                      title: Text(
                        syncState.lastSyncedAt != null
                            ? 'آخر مزامنة: ${syncState.lastSyncedAt!.toLocal().toString().substring(0, 16)}'
                            : 'لم تكتمل دورة مزامنة بعد',
                        textAlign: TextAlign.right,
                      ),
                    ),
                    if (syncState.lastUploadedAt != null)
                      ListTile(
                        leading: const Icon(Icons.cloud_done_outlined),
                        title: Text(
                          'آخر عملية رفع ناجحة: ${syncState.lastUploadedAt!.toLocal().toString().substring(0, 16)}',
                          textAlign: TextAlign.right,
                        ),
                      ),
                    if (conflictCount > 0)
                      ListTile(
                        leading: const Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.orange,
                        ),
                        title: Text(
                          'التعارضات: $conflictCount',
                          textAlign: TextAlign.right,
                        ),
                        subtitle: const Text(
                          'افتحها لاختيار النسخة المعتمدة',
                          textAlign: TextAlign.right,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          context.push('/sync/conflicts');
                        },
                      ),
                    if (failedCount > 0)
                      ListTile(
                        leading: const Icon(
                          Icons.error_outline,
                          color: Colors.red,
                        ),
                        title: Text(
                          'فشل المزامنة: $failedCount',
                          textAlign: TextAlign.right,
                        ),
                      ),
                    if (syncState.errorMessage != null)
                      ListTile(
                        leading: const Icon(Icons.info_outline),
                        title: Text(
                          syncState.errorMessage!,
                          textAlign: TextAlign.right,
                        ),
                      ),
                    if (needsSignIn)
                      ElevatedButton(
                        onPressed: () {
                          final owner = ref.read(authStateProvider);
                          if (owner is! AuthAuthenticated) return;
                          Navigator.pop(sheetContext);
                          Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) =>
                                  SignInScreen(syncEmail: owner.email),
                            ),
                          );
                        },
                        child: const Text('تسجيل الدخول للمزامنة'),
                      )
                    else if (syncState.status == SyncPhase.error ||
                        syncState.status == SyncPhase.waiting ||
                        failedCount > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: () {
                              final retry = retryOverride;
                              if (retry != null) {
                                retry(ref);
                              } else {
                                ref
                                    .read(syncCoordinatorProvider)
                                    .retryAndSync();
                              }
                              Navigator.pop(sheetContext);
                            },
                            child: const Text('إعادة المحاولة'),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
