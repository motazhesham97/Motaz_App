import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/enums/audit_operation.dart';
import '../../../core/database/enums/parent_entity_type.dart';
import '../../../core/database/enums/record_status.dart';
import '../../../core/database/enums/sync_outbox_status.dart';
import '../../../features/returns/data/return_repository.dart';
import 'follow_up_task.dart';

class FollowUpRepository {
  FollowUpRepository(
    this._db,
    this._returnRepository, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  final AppDatabase _db;
  final ReturnRepository _returnRepository;
  final _uuid = const Uuid();

  Stream<List<FollowUpTask>> watchTasks() {
    return Stream<void>.multi((controller) {
      final changes = _db
          .customSelect(
            'SELECT 1 AS marker',
            readsFrom: {
              _db.clients,
              _db.products,
              _db.salesInvoices,
              _db.salesInvoiceLines,
              _db.receipts,
              _db.receiptAllocations,
              _db.salesReturns,
              _db.salesReturnLines,
              _db.followUpTaskStates,
            },
          )
          .watch()
          .listen((_) => controller.add(null), onError: controller.addError);
      final timer = Timer.periodic(
        const Duration(minutes: 1),
        (_) => controller.add(null),
      );
      controller.onCancel = () {
        timer.cancel();
        unawaited(changes.cancel());
      };
    }).asyncMap((_) => loadTasks());
  }

  Future<List<FollowUpTask>> loadTasks({bool includeUpcoming = false}) async {
    final tasks = <FollowUpTask>[];
    tasks.addAll(await _loadCreditLimitTasks());
    tasks.addAll(await _loadInvoiceGapTasks());
    tasks.addAll(await _loadExpiredProductTasks());
    final now = _now();
    final scheduled = await _db.transaction(() async {
      final states = {
        for (final row in await _db.select(_db.followUpTaskStates).get())
          row.taskKey: row,
      };
      final result = <FollowUpTask>[];
      for (final task in tasks) {
        var state = states.remove(task.key);
        final occurredAt = task.dueAt ?? state?.firstSeenAt ?? now;
        if (state == null) {
          state = await _db
              .into(_db.followUpTaskStates)
              .insertReturning(
                FollowUpTaskStatesCompanion.insert(
                  taskKey: task.key,
                  episodeKey: task.episodeKey,
                  firstSeenAt: occurredAt,
                ),
              );
        } else if (state.episodeKey != task.episodeKey) {
          final legacyCredit =
              task.type == FollowUpTaskType.creditLimit &&
              state.episodeKey.isEmpty;
          await (_db.update(
            _db.followUpTaskStates,
          )..where((t) => t.id.equals(state!.id))).write(
            FollowUpTaskStatesCompanion(
              episodeKey: Value(task.episodeKey),
              firstSeenAt: Value(occurredAt),
              snoozedUntil: legacyCredit
                  ? const Value.absent()
                  : const Value(null),
              lastNotifiedDay: legacyCredit
                  ? const Value.absent()
                  : const Value(null),
            ),
          );
          state = state.copyWith(
            episodeKey: task.episodeKey,
            firstSeenAt: occurredAt,
            snoozedUntil: legacyCredit
                ? Value(state.snoozedUntil)
                : const Value(null),
            lastNotifiedDay: legacyCredit
                ? Value(state.lastNotifiedDay)
                : const Value(null),
          );
        } else if (state.firstSeenAt != occurredAt) {
          await (_db.update(
            _db.followUpTaskStates,
          )..where((t) => t.id.equals(state!.id))).write(
            FollowUpTaskStatesCompanion(firstSeenAt: Value(occurredAt)),
          );
          state = state.copyWith(firstSeenAt: occurredAt);
        }
        result.add(
          task.withState(
            firstSeenAt: state.firstSeenAt,
            notificationId: 6000 + state.id,
            snoozedUntil: state.snoozedUntil,
            lastNotifiedDay: state.lastNotifiedDay,
          ),
        );
      }
      for (final state in states.values) {
        await (_db.delete(
          _db.followUpTaskStates,
        )..where((t) => t.id.equals(state.id))).go();
      }
      return result;
    });
    final visible = scheduled
        .where(
          (task) =>
              includeUpcoming ||
              (!(task.dueAt?.isAfter(now) ?? false) &&
                  !(task.snoozedUntil?.isAfter(now) ?? false)),
        )
        .toList();
    visible.sort((a, b) {
      final time = b.firstSeenAt!.compareTo(a.firstSeenAt!);
      if (time != 0) {
        return time;
      }
      final name = a.clientName.compareTo(b.clientName);
      return name != 0 ? name : a.notificationId!.compareTo(b.notificationId!);
    });
    return visible;
  }

  Future<void> snooze(FollowUpTask task, DateTime until) async {
    if (!until.isAfter(_now())) throw ArgumentError('اختر موعدًا في المستقبل');
    final count =
        await (_db.update(_db.followUpTaskStates)..where(
              (t) =>
                  t.taskKey.equals(task.key) &
                  t.episodeKey.equals(task.episodeKey),
            ))
            .write(FollowUpTaskStatesCompanion(snoozedUntil: Value(until)));
    if (count == 0) throw StateError('تغيرت المهمة، أعد تحميل القائمة');
  }

  Future<void> recordNotification(FollowUpTask task, String day) async {
    await (_db.update(_db.followUpTaskStates)..where(
          (t) =>
              t.taskKey.equals(task.key) & t.episodeKey.equals(task.episodeKey),
        ))
        .write(FollowUpTaskStatesCompanion(lastNotifiedDay: Value(day)));
  }

  Future<bool> isCurrentSchedule(FollowUpTask task) async {
    final state = await (_db.select(
      _db.followUpTaskStates,
    )..where((t) => t.taskKey.equals(task.key))).getSingleOrNull();
    return state != null &&
        state.episodeKey == task.episodeKey &&
        state.snoozedUntil?.millisecondsSinceEpoch ==
            task.snoozedUntil?.millisecondsSinceEpoch;
  }

  Future<void> renewProductionDate({
    required String invoiceLineId,
    required DateTime productionDate,
    required String deviceId,
  }) async {
    final row = await _db
        .customSelect(
          'SELECT * FROM sales_invoice_lines WHERE id = ? LIMIT 1',
          variables: [Variable(invoiceLineId)],
        )
        .getSingleOrNull();
    if (row == null) {
      throw StateError('Invoice line not found');
    }

    final now = DateTime.now();
    final createdAt = _readDate(row, 'created_at') ?? now;

    await _db.transaction(() async {
      await _db.customStatement(
        'UPDATE sales_invoice_lines '
        'SET production_date = ?, updated_at = ? '
        'WHERE id = ?',
        [
          productionDate.millisecondsSinceEpoch ~/ 1000,
          now.millisecondsSinceEpoch ~/ 1000,
          invoiceLineId,
        ],
      );

      final payload = jsonEncode({
        'id': invoiceLineId,
        'invoiceId': row.data['invoice_id'],
        'productId': row.data['product_id'],
        'quantity': row.data['quantity'],
        'unitPrice': row.data['unit_price'],
        'lineTotal': row.data['line_total'],
        'productionDate': productionDate.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': now.toIso8601String(),
      });

      await _db
          .into(_db.syncOutbox)
          .insert(
            SyncOutboxCompanion.insert(
              id: _uuid.v4(),
              entityType: ParentEntityType.SALES_INVOICE_LINE,
              entityId: invoiceLineId,
              operation: AuditOperation.UPDATE,
              payload: payload,
              rowVersion: 1,
              deviceId: deviceId,
              createdAt: now,
              status: Value(SyncOutboxStatus.PENDING),
            ),
          );
    });
  }

  Future<SalesReturn> createExpiredProductReturn({
    required String invoiceLineId,
    required String deviceId,
  }) async {
    final line = await (_db.select(
      _db.salesInvoiceLines,
    )..where((t) => t.id.equals(invoiceLineId))).getSingleOrNull();
    if (line == null) {
      throw StateError('Invoice line not found');
    }

    final returnedQuantity = await _returnRepository
        .getReturnedQuantityForInvoiceLine(invoiceLineId);
    final availableQuantity = line.quantity - returnedQuantity;
    if (availableQuantity <= 0) {
      throw StateError('No remaining quantity available for return');
    }

    final product = await (_db.select(
      _db.products,
    )..where((t) => t.id.equals(line.productId))).getSingleOrNull();
    final note = product == null
        ? 'مرتجع تلقائي من مهمة متابعة منتج منتهي الصلاحية'
        : 'مرتجع تلقائي من مهمة متابعة صلاحية المنتج: ${product.name}';

    return _returnRepository.create(
      invoiceId: line.invoiceId,
      returnDate: DateTime.now(),
      note: note,
      lines: [
        (
          invoiceLineId: invoiceLineId,
          returnedQuantity: availableQuantity,
          returnedAmount: availableQuantity * line.unitPrice,
        ),
      ],
      deviceId: deviceId,
    );
  }

  Future<List<FollowUpTask>> _loadCreditLimitTasks() async {
    final rows = await _db
        .customSelect(
          '''
WITH ledger AS (
  SELECT client_id, total AS delta, MAX(invoice_date, created_at) AS event_at,
         0 AS event_order, id AS event_id
  FROM sales_invoices WHERE status = ?
  UNION ALL
  SELECT client_id, -amount, MAX(receipt_date, created_at), 1, id
  FROM receipts WHERE status = ?
  UNION ALL
  SELECT si.client_id, -sr.total_returned_amount,
         MAX(sr.return_date, sr.created_at), 2, sr.id
  FROM sales_returns sr JOIN sales_invoices si ON si.id = sr.invoice_id
  WHERE sr.status = ?
), running AS (
  SELECT l.*, c.credit_limit,
    SUM(l.delta) OVER (
      PARTITION BY l.client_id ORDER BY l.event_at, l.event_order, l.event_id
      ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS balance
  FROM ledger l JOIN clients c ON c.id = l.client_id
  WHERE c.is_active = 1 AND c.credit_limit > 0
), totals AS (
  SELECT client_id, SUM(delta) AS balance,
    MAX(CASE WHEN balance >= credit_limit AND balance - delta < credit_limit
      THEN event_at END) AS crossed_at
  FROM running GROUP BY client_id
)
SELECT c.id AS client_id, c.display_name AS client_name, c.phone AS client_phone,
       c.credit_limit, t.balance, t.crossed_at
FROM totals t JOIN clients c ON c.id = t.client_id
WHERE t.balance >= c.credit_limit
''',
          variables: [
            Variable(RecordStatus.ACTIVE.index),
            Variable(RecordStatus.ACTIVE.index),
            Variable(RecordStatus.ACTIVE.index),
          ],
        )
        .get();

    return rows.map((row) {
      final clientName = row.read<String>('client_name');
      final balance = row.read<int>('balance');
      final limit = row.read<int>('credit_limit');
      final crossedAt = _readDate(row, 'crossed_at') ?? _now();
      return FollowUpTask(
        type: FollowUpTaskType.creditLimit,
        clientId: row.read<String>('client_id'),
        clientName: clientName,
        title: 'تنبيه رصيد عميل',
        message:
            '$clientName وصل إلى حد الرصيد المتبقي. الرصيد الحالي ${_money(balance)} والحد ${_money(limit)}.',
        priority: 3,
        phone: row.readNullable<String>('client_phone'),
        amount: balance,
        limit: limit,
        dueAt: crossedAt,
        episodeKey: 'credit:${crossedAt.millisecondsSinceEpoch}',
      );
    }).toList();
  }

  Future<List<FollowUpTask>> _loadInvoiceGapTasks() async {
    final rows = await _db
        .customSelect(
          '''
SELECT
  c.id AS client_id,
  c.display_name AS client_name,
  c.phone AS client_phone,
  c.created_at AS client_created_at,
  c.invoice_check_interval_days AS interval_days,
  MAX(si.invoice_date) AS last_invoice_date,
  (SELECT created_at FROM sales_invoices latest
   WHERE latest.client_id = c.id AND latest.status = si.status
   ORDER BY latest.invoice_date DESC, latest.created_at DESC, latest.id DESC LIMIT 1) AS last_invoice_created_at
FROM clients c
LEFT JOIN sales_invoices si
  ON si.client_id = c.id AND si.status = ?
WHERE c.is_active = 1
  AND c.invoice_check_interval_days IS NOT NULL
  AND c.invoice_check_interval_days > 0
GROUP BY c.id, c.display_name, c.invoice_check_interval_days
''',
          variables: [Variable(RecordStatus.ACTIVE.index)],
        )
        .get();

    final now = _now();
    final tasks = <FollowUpTask>[];
    for (final row in rows) {
      final lastInvoiceDate = _readDate(row, 'last_invoice_date');
      final intervalDays = row.read<int>('interval_days');
      final createdAt =
          _readDate(row, 'last_invoice_created_at') ??
          _readDate(row, 'client_created_at') ??
          now;
      final dueAt =
          (lastInvoiceDate ?? _readDate(row, 'client_created_at') ?? now).add(
            Duration(days: intervalDays),
          );
      final days = lastInvoiceDate == null
          ? intervalDays
          : now.difference(lastInvoiceDate).inDays;

      final clientName = row.read<String>('client_name');
      final message = lastInvoiceDate == null
          ? '$clientName لا توجد له فاتورة، ومدة المتابعة المحددة $intervalDays يوم.'
          : '$clientName مر على آخر فاتورة له $days يوم. راجع البضاعة معه أو تواصل معه.';
      tasks.add(
        FollowUpTask(
          type: FollowUpTaskType.invoiceGap,
          clientId: row.read<String>('client_id'),
          clientName: clientName,
          title: 'متابعة عميل بدون فاتورة جديدة',
          message: message,
          priority: 2,
          phone: row.readNullable<String>('client_phone'),
          dueAt: dueAt.isAfter(createdAt) ? dueAt : createdAt,
          episodeKey: lastInvoiceDate?.toIso8601String() ?? 'no-invoice',
          lastInvoiceDate: lastInvoiceDate,
          daysCount: days,
        ),
      );
    }
    return tasks;
  }

  Future<List<FollowUpTask>> _loadExpiredProductTasks() async {
    final rows = await _db
        .customSelect(
          '''
-- Rank before checking dates, payments or returns: a new delivery
-- supersedes the previous one even if it needs no reminder itself.
WITH deliveries AS (
  SELECT line.id, DENSE_RANK() OVER (
    PARTITION BY invoice.client_id, line.product_id
    ORDER BY invoice.invoice_date DESC, invoice.created_at DESC, invoice.id DESC
  ) AS delivery_rank
  FROM sales_invoices invoice
  INNER JOIN sales_invoice_lines line ON line.invoice_id = invoice.id
  WHERE invoice.status = ?
)
SELECT *
FROM (
  SELECT
    sil.id AS line_id,
    sil.invoice_id AS invoice_id,
    sil.product_id AS product_id,
    sil.quantity AS quantity,
    sil.unit_price AS unit_price,
    sil.quantity - COALESCE((
      SELECT SUM(srl.returned_quantity)
      FROM sales_return_lines srl
      INNER JOIN sales_returns line_sr ON line_sr.id = srl.return_id
      WHERE srl.invoice_line_id = sil.id AND line_sr.status = ?
    ), 0) AS remaining_quantity,
    sil.production_date AS production_date,
    sil.created_at AS line_created_at,
    si.local_ref AS invoice_ref,
    si.total
      - COALESCE((
        SELECT SUM(ra.allocated_amount)
        FROM receipt_allocations ra
        INNER JOIN receipts r ON r.id = ra.receipt_id
        WHERE ra.invoice_id = si.id AND r.status = ?
      ), 0)
      - COALESCE((
        SELECT SUM(total_returned_amount)
        FROM sales_returns
        WHERE invoice_id = si.id AND status = ?
      ), 0) AS remaining_balance,
    c.id AS client_id,
    c.display_name AS client_name,
    c.phone AS client_phone,
    p.name AS product_name,
    p.shelf_life_days AS shelf_life_days
  FROM deliveries
  INNER JOIN sales_invoice_lines sil ON sil.id = deliveries.id
  INNER JOIN sales_invoices si ON si.id = sil.invoice_id
  INNER JOIN clients c ON c.id = si.client_id
  INNER JOIN products p ON p.id = sil.product_id
  WHERE deliveries.delivery_rank = 1
    AND p.shelf_life_days IS NOT NULL
    AND p.shelf_life_days > 0
    AND sil.production_date IS NOT NULL
) line_status
WHERE remaining_balance > 0
  AND remaining_quantity > 0
''',
          variables: [
            Variable(RecordStatus.ACTIVE.index),
            Variable(RecordStatus.ACTIVE.index),
            Variable(RecordStatus.ACTIVE.index),
            Variable(RecordStatus.ACTIVE.index),
          ],
        )
        .get();

    final now = _now();
    final tasks = <FollowUpTask>[];
    for (final row in rows) {
      final productionDate = _readDate(row, 'production_date');
      if (productionDate == null) continue;
      final shelfLifeDays = row.read<int>('shelf_life_days');
      final expiryDate = productionDate.add(Duration(days: shelfLifeDays));
      final createdAt = _readDate(row, 'line_created_at') ?? expiryDate;
      final expiredDays = now.difference(expiryDate).inDays;

      final clientName = row.read<String>('client_name');
      final productName = row.read<String>('product_name');
      final invoiceRef = row.read<String>('invoice_ref');
      tasks.add(
        FollowUpTask(
          type: FollowUpTaskType.expiredProduct,
          clientId: row.read<String>('client_id'),
          clientName: clientName,
          title: 'منتج منتهي الصلاحية عند عميل',
          message:
              '$productName في فاتورة $invoiceRef للعميل $clientName انتهت صلاحيته منذ ${expiredDays + 1} يوم.',
          priority: 4,
          phone: row.readNullable<String>('client_phone'),
          dueAt: expiryDate.isAfter(createdAt) ? expiryDate : createdAt,
          episodeKey: productionDate.toIso8601String(),
          daysCount: expiredDays + 1,
          invoiceId: row.read<String>('invoice_id'),
          invoiceRef: invoiceRef,
          invoiceLineId: row.read<String>('line_id'),
          productId: row.read<String>('product_id'),
          productName: productName,
          quantity: row.read<int>('remaining_quantity'),
          unitPrice: row.read<int>('unit_price'),
          amount:
              row.read<int>('remaining_quantity') * row.read<int>('unit_price'),
          productionDate: productionDate,
          expiryDate: expiryDate,
        ),
      );
    }
    return tasks;
  }

  DateTime? _readDate(QueryRow row, String column) {
    final value = row.data[column];
    if (value == null) return null;
    if (value is DateTime) return value;
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value * 1000);
    }
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  String _money(int minorUnits) {
    return (minorUnits / 100).toStringAsFixed(2);
  }
}
