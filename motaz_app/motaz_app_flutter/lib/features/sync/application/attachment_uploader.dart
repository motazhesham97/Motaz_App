import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:motaz_app_client/motaz_app_client.dart' as server;

import '../../../core/database/app_database.dart' hide Client;
import '../../../core/database/device_service.dart';
import '../../../core/database/enums/sync_status.dart';
import '../../../core/logging/app_logger.dart';
import '../domain/sync_failure.dart';

typedef AttachmentApprovalRequester =
    Future<server.AttachmentUploadApproval> Function(
      server.AttachmentUploadRequest request,
    );
typedef AttachmentUploadSender =
    Future<({String publicId, String secureUrl})> Function(
      File file,
      String uploadUrl,
      String uploadPreset,
      String fileType,
    );
typedef AttachmentUploadConfirmer =
    Future<server.AttachmentConfirmResponse> Function(
      server.AttachmentConfirmRequest request,
    );
typedef CurrentDeviceResolver = Future<Device> Function();

class AttachmentUploader {
  AttachmentUploader({
    required AppDatabase db,
    required server.Client serverClient,
    required DeviceService deviceService,
    AttachmentApprovalRequester? requestUploadApproval,
    AttachmentUploadSender? upload,
    AttachmentUploadConfirmer? confirmUpload,
    CurrentDeviceResolver? ensureCurrentDevice,
  }) : _db = db,
       _serverClient = serverClient,
       _deviceService = deviceService,
       _requestUploadApproval = requestUploadApproval,
       _upload = upload,
       _confirmUpload = confirmUpload,
       _ensureCurrentDevice = ensureCurrentDevice;

  final AppDatabase _db;
  final server.Client _serverClient;
  final DeviceService _deviceService;
  final AttachmentApprovalRequester? _requestUploadApproval;
  final AttachmentUploadSender? _upload;
  final AttachmentUploadConfirmer? _confirmUpload;
  final CurrentDeviceResolver? _ensureCurrentDevice;
  final Map<String, int> _retryCounts = {};
  static const int maxRetryCount = 5;

  Future<Object?> processPending() async {
    final pending =
        await (_db.select(_db.localAttachmentStaging)
              ..where((t) => t.uploadStatus.equals('PENDING'))
              ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
            .get();
    for (final entry in pending) {
      final interruption = await _processEntry(entry);
      if (interruption != null) return interruption;
    }
    return null;
  }

  Future<Object?> _processEntry(LocalAttachmentStagingData entry) async {
    final now = DateTime.now();
    final retryCount = _retryCounts[entry.id] ?? 0;
    if (retryCount > 0) {
      final nextRetryAt = entry.createdAt.add(
        _computeCumulativeDelay(retryCount),
      );
      if (now.isBefore(nextRetryAt)) return null;
    }

    await (_db.update(
      _db.localAttachmentStaging,
    )..where((t) => t.id.equals(entry.id))).write(
      LocalAttachmentStagingCompanion(
        uploadStatus: Value('IN_PROGRESS'),
      ),
    );

    try {
      final approvalRequest = server.AttachmentUploadRequest(
        parentEntityType: entry.parentEntityType.name,
        parentEntityId: entry.parentEntityId,
        fileType: entry.fileType,
        fileSize: entry.fileSize ?? 0,
      );
      final approval =
          await (_requestUploadApproval ??
                  _serverClient.attachment.requestUploadApproval)
              .call(approvalRequest);

      if (!approval.approved) {
        if (approval.rejectionReason == 'Authentication required') {
          throw server.ServerpodClientUnauthorized();
        }
        AppLogger.database.warning('Attachment upload approval rejected');
        await _markFailed(entry.id);
        return null;
      }

      final uploadUrl = approval.uploadUrl;
      final uploadPreset = approval.uploadPreset;
      if (uploadUrl == null || uploadUrl.isEmpty) {
        throw StateError('Attachment upload URL is missing');
      }
      if (uploadPreset == null || uploadPreset.isEmpty) {
        throw StateError('Attachment upload preset is missing');
      }

      final file = File(entry.localFilePath);
      if (!await file.exists()) {
        AppLogger.database.warning('Local attachment file not found');
        await _markFailed(entry.id);
        return null;
      }

      final uploaded = await (_upload ?? _uploadToCloudinary).call(
        file,
        uploadUrl,
        uploadPreset,
        entry.fileType,
      );

      final device =
          await (_ensureCurrentDevice ?? _deviceService.ensureCurrentDevice)
              .call();
      final deviceId = device.id;
      final confirmRequest = server.AttachmentConfirmRequest(
        parentEntityType: entry.parentEntityType.name,
        parentEntityId: entry.parentEntityId,
        publicId: uploaded.publicId,
        secureUrl: uploaded.secureUrl,
        fileType: entry.fileType,
        fileSize: entry.fileSize ?? 0,
        deviceId: deviceId,
      );
      final confirmResponse =
          await (_confirmUpload ?? _serverClient.attachment.confirmUpload).call(
            confirmRequest,
          );

      if (confirmResponse.success) {
        final metadataId = confirmResponse.attachmentMetadataId;
        if (metadataId != null && metadataId.isNotEmpty) {
          await _db
              .into(_db.attachmentMetadata)
              .insertOnConflictUpdate(
                AttachmentMetadataCompanion(
                  id: Value(metadataId),
                  parentEntityType: Value(entry.parentEntityType),
                  parentEntityId: Value(entry.parentEntityId),
                  storageReference: Value(uploaded.publicId),
                  secureUrl: Value(uploaded.secureUrl),
                  fileType: Value(entry.fileType),
                  fileSize: Value(entry.fileSize),
                  createdAt: Value(now),
                  updatedAt: Value(now),
                  deviceId: Value(deviceId),
                  rowVersion: const Value(1),
                  syncStatus: Value(SyncStatus.SYNCED),
                ),
              );
        }

        await (_db.update(
          _db.localAttachmentStaging,
        )..where((t) => t.id.equals(entry.id))).write(
          LocalAttachmentStagingCompanion(
            uploadStatus: Value('UPLOADED'),
            updatedAt: Value(now),
          ),
        );
        _retryCounts.remove(entry.id);
        AppLogger.database.info('Attachment uploaded');
      } else {
        if (confirmResponse.errorMessage == 'Authentication required') {
          throw server.ServerpodClientUnauthorized();
        }
        AppLogger.database.warning('Attachment confirmation rejected');
        await _markFailed(entry.id);
      }
    } catch (e) {
      final kind = syncFailureKind(e);
      AppLogger.database.warning(
        'Attachment upload interrupted (${kind.name})',
      );
      if (interruptsSyncBatch(e)) {
        await (_db.update(
          _db.localAttachmentStaging,
        )..where((t) => t.id.equals(entry.id))).write(
          const LocalAttachmentStagingCompanion(uploadStatus: Value('PENDING')),
        );
        return e;
      }
      _retryCounts[entry.id] = retryCount + 1;
      await _markFailedWithRetry(entry.id);
    }
    return null;
  }

  Future<({String publicId, String secureUrl})> _uploadToCloudinary(
    File file,
    String uploadUrl,
    String uploadPreset,
    String fileType,
  ) async {
    final client = HttpClient();
    try {
      final uri = Uri.parse(uploadUrl);
      final request = await client.postUrl(uri);
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=FlutterBoundary',
      );

      final bytes = await file.readAsBytes();
      final fileName = file.uri.pathSegments.last;
      final body = <int>[];
      body.addAll(utf8.encode('--FlutterBoundary\r\n'));
      body.addAll(
        utf8.encode(
          'Content-Disposition: form-data; name="file"; filename="$fileName"\r\n',
        ),
      );
      body.addAll(utf8.encode('Content-Type: $fileType\r\n\r\n'));
      body.addAll(bytes);
      body.addAll(utf8.encode('\r\n--FlutterBoundary\r\n'));
      body.addAll(
        utf8.encode(
          'Content-Disposition: form-data; name="upload_preset"\r\n\r\n',
        ),
      );
      body.addAll(utf8.encode(uploadPreset));
      body.addAll(utf8.encode('\r\n--FlutterBoundary--\r\n'));

      request.contentLength = body.length;
      request.add(body);

      final response = await request.close();
      final responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw server.ServerpodClientException(
          'Attachment upload failed',
          response.statusCode,
        );
      }

      final decoded = jsonDecode(responseBody) as Map<String, dynamic>;
      final publicId = decoded['public_id'] as String?;
      final secureUrl = decoded['secure_url'] as String?;
      if (publicId == null || publicId.isEmpty) {
        throw StateError('Attachment upload response missing public_id');
      }
      if (secureUrl == null || secureUrl.isEmpty) {
        throw StateError('Attachment upload response missing secure_url');
      }
      return (publicId: publicId, secureUrl: secureUrl);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _markFailed(String id) async {
    await (_db.update(
      _db.localAttachmentStaging,
    )..where((t) => t.id.equals(id))).write(
      LocalAttachmentStagingCompanion(
        uploadStatus: Value('FAILED'),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> _markFailedWithRetry(String id) async {
    final retryCount = _retryCounts[id] ?? 0;
    final status = retryCount >= maxRetryCount ? 'FAILED' : 'PENDING';
    await (_db.update(
      _db.localAttachmentStaging,
    )..where((t) => t.id.equals(id))).write(
      LocalAttachmentStagingCompanion(
        uploadStatus: Value(status),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Duration _computeCumulativeDelay(int retryCount) {
    var totalSeconds = 0;
    for (var i = 1; i <= retryCount; i++) {
      totalSeconds += pow(2, i).toInt();
    }
    final jitterFactor = 0.8 + Random().nextDouble() * 0.4;
    final seconds = (totalSeconds * jitterFactor).round();
    return Duration(seconds: seconds.clamp(1, 32));
  }
}
