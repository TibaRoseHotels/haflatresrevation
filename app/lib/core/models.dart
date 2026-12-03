double _d(dynamic v) => (v is num) ? v.toDouble() : double.tryParse('$v') ?? 0;
int _i(dynamic v) => (v is num) ? v.toInt() : int.tryParse('$v') ?? 0;
String _s(dynamic v) => v == null ? '' : '$v';

class UserInfo {
  final String username, fullName, role;
  UserInfo(this.username, this.fullName, this.role);
  factory UserInfo.fromJson(Map j) => UserInfo(_s(j['username']), _s(j['fullName']), _s(j['role']));
  bool get isAdmin => role == 'admin';
  bool get canBook => role == 'admin' || role == 'reservations';
  bool get canScan => role == 'admin' || role == 'gate';
  String roleLabel(bool isAr) => switch (role) {
        'admin' => isAr ? 'مدير' : 'Admin',
        'reservations' => isAr ? 'حجوزات' : 'Reservations',
        'gate' => isAr ? 'بوابة' : 'Gate',
        _ => role,
      };
}

class TicketPrice {
  final String code, label;
  final double price;
  TicketPrice(this.code, this.label, this.price);
  factory TicketPrice.fromJson(Map j) => TicketPrice(_s(j['code']), _s(j['label']), _d(j['price']));
}

class PaymentItem {
  final String paymentId, receiptNo, paidAt, recordedBy, type, notes;
  final double amount;
  PaymentItem.fromJson(Map j)
      : paymentId = _s(j['paymentId']),
        amount = _d(j['amount']),
        receiptNo = _s(j['receiptNo']),
        paidAt = _s(j['paidAt']),
        recordedBy = _s(j['recordedBy']),
        type = _s(j['type']).isEmpty ? 'payment' : _s(j['type']),
        notes = _s(j['notes']);

  bool get isRefund => type == 'refund';
}

class Booking {
  final String bookingId, createdAt, bookingDate, name, phone, ticketType, ticketTypeLabel;
  final String receiptNo, tableNo, notes, status, cancelReason, createdBy, scannedAt, scannedBy;
  final String updatedAt, updatedBy, cancelledAt, cancelledBy;
  final String? qrToken;
  final int qty, ticketFrom, ticketTo;
  final double unitPrice, total, paid, remaining, refunded;
  final List<PaymentItem> payments;

  Booking.fromJson(Map j)
      : bookingId = _s(j['bookingId']),
        createdAt = _s(j['createdAt']),
        bookingDate = _s(j['bookingDate']),
        name = _s(j['name']),
        phone = _s(j['phone']),
        ticketType = _s(j['ticketType']),
        ticketTypeLabel = _s(j['ticketTypeLabel']),
        receiptNo = _s(j['receiptNo']),
        tableNo = _s(j['tableNo']),
        notes = _s(j['notes']),
        status = _s(j['status']),
        cancelReason = _s(j['cancelReason']),
        createdBy = _s(j['createdBy']),
        scannedAt = _s(j['scannedAt']),
        scannedBy = _s(j['scannedBy']),
        updatedAt = _s(j['updatedAt']),
        updatedBy = _s(j['updatedBy']),
        cancelledAt = _s(j['cancelledAt']),
        cancelledBy = _s(j['cancelledBy']),
        qrToken = j['qrToken'] as String?,
        qty = _i(j['qty']),
        ticketFrom = _i(j['ticketFrom']),
        ticketTo = _i(j['ticketTo']),
        unitPrice = _d(j['unitPrice']),
        total = _d(j['total']),
        paid = _d(j['paid']),
        remaining = _d(j['remaining']),
        refunded = _d(j['refunded']),
        payments = ((j['payments'] as List?) ?? const []).map((e) => PaymentItem.fromJson(e as Map)).toList();

  bool get isCancelled => status != 'active';
  bool get isEntered => scannedAt.isNotEmpty;
}

class CapacityTypeCount {
  final String code, label;
  final int booked, bookings;
  CapacityTypeCount.fromJson(Map j)
      : code = _s(j['code']),
        label = _s(j['label']),
        booked = _i(j['booked']),
        bookings = _i(j['bookings']);
}

class CapacitySummary {
  final int maxCapacity, totalBooked, remainingCapacity;
  final double occupancyPercent;
  final List<CapacityTypeCount> byType;

  CapacitySummary.fromJson(Map j)
      : maxCapacity = _i(j['maxCapacity']),
        totalBooked = _i(j['totalBooked']),
        remainingCapacity = _i(j['remainingCapacity']),
        occupancyPercent = _d(j['occupancyPercent']),
        byType = ((j['byType'] as List?) ?? const []).map((e) => CapacityTypeCount.fromJson(e as Map)).toList();
}
