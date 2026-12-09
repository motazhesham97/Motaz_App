enum FollowUpTaskType {
  creditLimit,
  invoiceGap,
  expiredProduct,
}

class FollowUpTask {
  const FollowUpTask({
    required this.type,
    required this.clientId,
    required this.clientName,
    required this.title,
    required this.message,
    required this.priority,
    this.amount,
    this.limit,
    this.daysCount,
    this.invoiceId,
    this.invoiceRef,
    this.invoiceLineId,
    this.productId,
    this.productName,
    this.quantity,
    this.unitPrice,
    this.productionDate,
    this.expiryDate,
    this.phone,
    this.episodeKey = '',
    this.dueAt,
    this.firstSeenAt,
    this.snoozedUntil,
    this.notificationId,
    this.lastNotifiedDay,
    this.lastInvoiceDate,
  });

  final FollowUpTaskType type;
  final String clientId;
  final String clientName;
  final String title;
  final String message;
  final int priority;
  final int? amount;
  final int? limit;
  final int? daysCount;
  final String? invoiceId;
  final String? invoiceRef;
  final String? invoiceLineId;
  final String? productId;
  final String? productName;
  final int? quantity;
  final int? unitPrice;
  final DateTime? productionDate;
  final DateTime? expiryDate;
  final String? phone;
  final String episodeKey;
  final DateTime? dueAt;
  final DateTime? firstSeenAt;
  final DateTime? snoozedUntil;
  final int? notificationId;
  final String? lastNotifiedDay;
  final DateTime? lastInvoiceDate;

  String get key => '${type.name}|$clientId|${invoiceLineId ?? ''}';

  FollowUpTask withState({
    required DateTime firstSeenAt,
    required int notificationId,
    DateTime? snoozedUntil,
    String? lastNotifiedDay,
  }) => FollowUpTask(
    type: type,
    clientId: clientId,
    clientName: clientName,
    title: title,
    message: message,
    priority: priority,
    amount: amount,
    limit: limit,
    daysCount: daysCount,
    invoiceId: invoiceId,
    invoiceRef: invoiceRef,
    invoiceLineId: invoiceLineId,
    productId: productId,
    productName: productName,
    quantity: quantity,
    unitPrice: unitPrice,
    productionDate: productionDate,
    expiryDate: expiryDate,
    phone: phone,
    episodeKey: episodeKey,
    dueAt: dueAt,
    firstSeenAt: firstSeenAt,
    snoozedUntil: snoozedUntil,
    notificationId: notificationId,
    lastNotifiedDay: lastNotifiedDay,
    lastInvoiceDate: lastInvoiceDate,
  );
}
