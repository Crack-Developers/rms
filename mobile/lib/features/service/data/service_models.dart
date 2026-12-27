enum TableStatus {
  available,
  occupied,
  billing,
  reserved,
  onHold;

  static TableStatus fromString(String? value) {
    switch ((value ?? '').toUpperCase()) {
      case 'OCCUPIED':
        return TableStatus.occupied;
      case 'BILLING':
      case 'BILLED':
        return TableStatus.billing;
      case 'RESERVED':
        return TableStatus.reserved;
      case 'ON_HOLD':
        return TableStatus.onHold;
      case 'AVAILABLE':
      case 'VACANT':
      default:
        return TableStatus.available;
    }
  }

  String get wire {
    switch (this) {
      case TableStatus.available:
        return 'AVAILABLE';
      case TableStatus.occupied:
        return 'OCCUPIED';
      case TableStatus.billing:
        return 'BILLING';
      case TableStatus.reserved:
        return 'RESERVED';
      case TableStatus.onHold:
        return 'ON_HOLD';
    }
  }
}

class FloorGroup {
  final String id;
  final String branchId;
  final String name;
  final int displayOrder;
  final bool isActive;

  const FloorGroup({
    required this.id,
    required this.branchId,
    required this.name,
    required this.displayOrder,
    required this.isActive,
  });

  factory FloorGroup.fromJson(Map<String, dynamic> json) {
    return FloorGroup(
      id: json['id'] as String,
      branchId: (json['branch_id'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Section',
      displayOrder: (json['display_order'] as num?)?.toInt() ?? 0,
      isActive: (json['is_active'] as num?)?.toInt() != 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'branch_id': branchId,
        'name': name,
        'display_order': displayOrder,
        'is_active': isActive ? 1 : 0,
      };
}

class TableParty {
  final String orderId;
  final String orderNumber;
  final String? partyLabel;
  final String status;
  final int total;
  final int? guestCount;

  const TableParty({
    required this.orderId,
    required this.orderNumber,
    this.partyLabel,
    required this.status,
    required this.total,
    this.guestCount,
  });

  factory TableParty.fromJson(Map<String, dynamic> json) {
    return TableParty(
      orderId: (json['order_id'] ?? json['id'] ?? '') as String,
      orderNumber: (json['order_number'] as String?) ?? '',
      partyLabel: json['party_label'] as String?,
      status: (json['status'] as String?) ?? 'OPEN',
      total: (json['total'] as num?)?.toInt() ??
          (json['grand_total'] as num?)?.toInt() ??
          0,
      guestCount: (json['guest_count'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'order_id': orderId,
        'order_number': orderNumber,
        'party_label': partyLabel,
        'status': status,
        'total': total,
        'guest_count': guestCount,
      };
}

class FloorTable {
  final String id;
  final String branchId;
  final String sectionId;
  final String sectionName;
  final String tableNumber;
  final int capacity;
  final TableStatus status;
  final int liveOrderCount;
  final int liveTotal;
  final List<TableParty> liveParties;
  final String? heldUntil;
  final String? mergedIntoTableId;
  final List<String> linkedTableNumbers;
  final int displayOrder;

  const FloorTable({
    required this.id,
    required this.branchId,
    required this.sectionId,
    required this.sectionName,
    required this.tableNumber,
    required this.capacity,
    required this.status,
    required this.liveOrderCount,
    required this.liveTotal,
    required this.liveParties,
    this.heldUntil,
    this.mergedIntoTableId,
    this.linkedTableNumbers = const [],
    this.displayOrder = 0,
  });

  bool get onHold => status == TableStatus.onHold;

  int? get activeGuestCount =>
      liveParties.isNotEmpty ? liveParties.first.guestCount : null;

  factory FloorTable.fromJson(Map<String, dynamic> json) {
    final pRaw = json['live_parties'];
    var parties = pRaw is List
        ? pRaw
            .whereType<Map>()
            .map((e) => TableParty.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <TableParty>[];

    if (parties.isEmpty && json['active_order_id'] is String && (json['active_order_id'] as String).isNotEmpty) {
      parties = [
        TableParty(
          orderId: json['active_order_id'] as String,
          orderNumber: (json['active_order_number'] as String?) ?? '',
          status: (json['active_order_status'] as String?) ?? 'OPEN',
          total: (json['current_amount'] as num?)?.toInt() ?? 0,
          guestCount: (json['active_guest_count'] as num?)?.toInt(),
        ),
      ];
    }

    final lRaw = json['linked_table_numbers'];
    final linked =
        lRaw is List ? lRaw.map((e) => e.toString()).toList() : <String>[];

    return FloorTable(
      id: json['id'] as String,
      branchId: (json['branch_id'] as String?) ?? '',
      sectionId: (json['section_id'] as String?) ?? '',
      sectionName: (json['section_name'] as String?) ?? '',
      tableNumber: (json['table_number'] as String?) ?? '',
      capacity: (json['capacity'] as num?)?.toInt() ?? 4,
      status: TableStatus.fromString(json['status'] as String?),
      liveOrderCount:
          (json['live_order_count'] as num?)?.toInt() ?? parties.length,
      liveTotal: (json['live_total'] as num?)?.toInt() ??
          (json['current_amount'] as num?)?.toInt() ??
          0,
      liveParties: parties,
      heldUntil: json['held_until'] as String?,
      mergedIntoTableId: json['merged_into_table_id'] as String?,
      linkedTableNumbers: linked,
      displayOrder: (json['display_order'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'branch_id': branchId,
        'section_id': sectionId,
        'section_name': sectionName,
        'table_number': tableNumber,
        'capacity': capacity,
        'status': status.wire,
        'live_order_count': liveOrderCount,
        'live_total': liveTotal,
        'live_parties': liveParties.map((p) => p.toJson()).toList(),
        'held_until': heldUntil,
        'merged_into_table_id': mergedIntoTableId,
        'linked_table_numbers': linkedTableNumbers,
        'display_order': displayOrder,
      };
}

class MenuCategory {
  final String id;
  final String name;
  final String itemType; // FOOD | BOTTLE
  final int displayOrder;
  final bool isActive;

  const MenuCategory({
    required this.id,
    required this.name,
    this.itemType = 'FOOD',
    required this.displayOrder,
    required this.isActive,
  });

  factory MenuCategory.fromJson(Map<String, dynamic> json) {
    final rawType = (json['item_type'] as String?)?.toUpperCase();
    return MenuCategory(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? 'Category',
      itemType: rawType == 'BOTTLE' ? 'BOTTLE' : 'FOOD',
      displayOrder: (json['display_order'] as num?)?.toInt() ?? 0,
      isActive: (json['is_active'] as num?)?.toInt() != 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'item_type': itemType,
        'display_order': displayOrder,
        'is_active': isActive ? 1 : 0,
      };
}

class DishPortion {
  final String id;
  final String dishId;
  final String name;
  final int price;
  final bool isDefault;
  final bool isAvailable;
  final int displayOrder;

  const DishPortion({
    required this.id,
    required this.dishId,
    required this.name,
    required this.price,
    required this.isDefault,
    required this.isAvailable,
    required this.displayOrder,
  });

  factory DishPortion.fromJson(Map<String, dynamic> json) {
    return DishPortion(
      id: json['id'] as String,
      dishId: (json['dish_id'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Regular',
      price: (json['price'] as num?)?.toInt() ?? 0,
      isDefault: (json['is_default'] as num?)?.toInt() == 1 ||
          json['is_default'] == true,
      isAvailable: (json['is_available'] as num?)?.toInt() != 0 &&
          json['is_available'] != false,
      displayOrder: (json['display_order'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'dish_id': dishId,
        'name': name,
        'price': price,
        'is_default': isDefault ? 1 : 0,
        'is_available': isAvailable ? 1 : 0,
        'display_order': displayOrder,
      };
}

class MenuDish {
  final String id;
  final String categoryId;
  final String categoryName;
  final String name;
  final String? description;
  final String itemType; // FOOD | BOTTLE
  final int? bottleSizeMl;
  final double taxRate;
  final bool isAvailable;
  final int displayOrder;
  final List<DishPortion> portions;

  const MenuDish({
    required this.id,
    required this.categoryId,
    required this.categoryName,
    required this.name,
    this.description,
    this.itemType = 'FOOD',
    this.bottleSizeMl,
    required this.taxRate,
    required this.isAvailable,
    required this.displayOrder,
    required this.portions,
  });

  DishPortion? get defaultPortion {
    if (portions.isEmpty) return null;
    for (final p in portions) {
      if (p.isDefault && p.isAvailable) return p;
    }
    return portions.firstWhere((p) => p.isAvailable, orElse: () => portions.first);
  }

  factory MenuDish.fromJson(Map<String, dynamic> json) {
    final pRaw = json['portions'];
    final portions = pRaw is List
        ? pRaw
            .whereType<Map>()
            .map((e) => DishPortion.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <DishPortion>[];
    final rawType = (json['item_type'] as String?)?.toUpperCase();
    return MenuDish(
      id: json['id'] as String,
      categoryId: (json['category_id'] as String?) ?? '',
      categoryName: (json['category_name'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      description: json['description'] as String?,
      itemType: rawType == 'BOTTLE' ? 'BOTTLE' : 'FOOD',
      bottleSizeMl: (json['bottle_size_ml'] as num?)?.toInt(),
      taxRate: (json['tax_rate'] as num?)?.toDouble() ?? 5.0,
      isAvailable: (json['is_available'] as num?)?.toInt() != 0 &&
          json['is_available'] != false,
      displayOrder: (json['display_order'] as num?)?.toInt() ?? 0,
      portions: portions,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'category_id': categoryId,
        'category_name': categoryName,
        'name': name,
        'description': description,
        'item_type': itemType,
        'bottle_size_ml': bottleSizeMl,
        'tax_rate': taxRate,
        'is_available': isAvailable ? 1 : 0,
        'display_order': displayOrder,
        'portions': portions.map((p) => p.toJson()).toList(),
      };
}

class OrderLine {
  final String id;
  final String orderId;
  final String dishId;
  final String dishPortionId;
  final String dishName;
  final String portionName;
  final int unitPrice;
  final int quantity;
  final int lineTotal;
  final int billableQuantity;
  final int billableTotal;
  final String? note;
  final String status; // PENDING | FIRED | CANCELLED
  final String? kotId;
  final int roundNumber;
  final int cancelledQuantity;
  final String? cancelReason;

  const OrderLine({
    required this.id,
    required this.orderId,
    required this.dishId,
    required this.dishPortionId,
    required this.dishName,
    required this.portionName,
    required this.unitPrice,
    required this.quantity,
    required this.lineTotal,
    required this.billableQuantity,
    required this.billableTotal,
    this.note,
    required this.status,
    this.kotId,
    required this.roundNumber,
    required this.cancelledQuantity,
    this.cancelReason,
  });

  bool get isPending => status == 'PENDING' && kotId == null;
  bool get isFired => status == 'FIRED' || kotId != null;
  bool get isCancelled => status == 'CANCELLED' || billableQuantity <= 0;
  bool get isPartlyCancelled => cancelledQuantity > 0 && billableQuantity > 0;
  bool get isFullyCancelled => billableQuantity <= 0 || status == 'CANCELLED';

  factory OrderLine.fromJson(Map<String, dynamic> json) {
    return OrderLine(
      id: json['id'] as String,
      orderId: (json['order_id'] as String?) ?? '',
      dishId: (json['dish_id'] as String?) ?? '',
      dishPortionId: (json['dish_portion_id'] as String?) ?? '',
      dishName: (json['dish_name'] as String?) ?? '',
      portionName: (json['portion_name'] as String?) ?? '',
      unitPrice: (json['unit_price'] as num?)?.toInt() ?? 0,
      quantity: (json['quantity'] as num?)?.toInt() ?? 1,
      lineTotal: (json['line_total'] as num?)?.toInt() ?? 0,
      billableQuantity: (json['billable_quantity'] as num?)?.toInt() ?? 0,
      billableTotal: (json['billable_total'] as num?)?.toInt() ?? 0,
      note: json['note'] as String?,
      status: (json['status'] as String?) ?? 'PENDING',
      kotId: json['kot_id'] as String?,
      roundNumber: (json['round_number'] as num?)?.toInt() ?? 1,
      cancelledQuantity: (json['cancelled_quantity'] as num?)?.toInt() ?? 0,
      cancelReason: json['cancel_reason'] as String?,
    );
  }
}

class OrderRecord {
  final String id;
  final String branchId;
  final String orderNumber;
  final String? tableId;
  final String? tableNumber;
  final String? partyLabel;
  final String serviceType;
  final String status; // OPEN | FIRED | BILLED | SETTLED | CANCELLED
  final String? waiterId;
  final String? waiterName;
  final int? guestCount;
  final int subtotal;
  final int taxAmount;
  final int cgstAmount;
  final int sgstAmount;
  final int grandTotal;
  final String? notes;
  final String? openedAt;
  final List<OrderLine> lines;

  const OrderRecord({
    required this.id,
    required this.branchId,
    required this.orderNumber,
    this.tableId,
    this.tableNumber,
    this.partyLabel,
    required this.serviceType,
    required this.status,
    this.waiterId,
    this.waiterName,
    this.guestCount,
    required this.subtotal,
    required this.taxAmount,
    required this.cgstAmount,
    required this.sgstAmount,
    required this.grandTotal,
    this.notes,
    this.openedAt,
    required this.lines,
  });

  List<OrderLine> get pendingLines =>
      lines.where((l) => l.isPending && !l.isFullyCancelled).toList();

  List<OrderLine> get firedLines =>
      lines.where((l) => l.isFired && !l.isFullyCancelled).toList();

  bool get canCancel => status == 'OPEN' || status == 'FIRED';
  bool get isBilled => status == 'BILLED';
  bool get isCancelled => status == 'CANCELLED';
  bool get cancelNeedsReason => firedLines.isNotEmpty;
  String? get cancelBlockedReason =>
      isBilled ? 'A billed order is voided or refunded at the desk, not cancelled.' : null;
  bool get canBill => status != 'CANCELLED' && status != 'SETTLED' && (firedLines.isNotEmpty || pendingLines.isNotEmpty);

  factory OrderRecord.fromResponse(Map<String, dynamic> res) {
    final orderMap = res['order'] is Map
        ? Map<String, dynamic>.from(res['order'] as Map)
        : Map<String, dynamic>.from(res);
    if (orderMap['lines'] is! List && res['lines'] is List) {
      orderMap['lines'] = res['lines'];
    }
    return OrderRecord.fromJson(orderMap);
  }

  factory OrderRecord.fromJson(Map<String, dynamic> json) {
    final lRaw = json['lines'];
    final lines = lRaw is List
        ? lRaw
            .whereType<Map>()
            .map((e) => OrderLine.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <OrderLine>[];

    return OrderRecord(
      id: json['id'] as String,
      branchId: (json['branch_id'] as String?) ?? '',
      orderNumber: (json['order_number'] as String?) ?? '',
      tableId: json['table_id'] as String?,
      tableNumber: json['table_number'] as String?,
      partyLabel: json['party_label'] as String?,
      serviceType: (json['service_type'] as String?) ?? 'DINE_IN',
      status: (json['status'] as String?) ?? 'OPEN',
      waiterId: json['waiter_id'] as String?,
      waiterName: json['waiter_name'] as String?,
      guestCount: (json['guest_count'] as num?)?.toInt(),
      subtotal: (json['subtotal'] as num?)?.toInt() ?? 0,
      taxAmount: (json['tax_amount'] as num?)?.toInt() ?? 0,
      cgstAmount: (json['cgst_amount'] as num?)?.toInt() ?? 0,
      sgstAmount: (json['sgst_amount'] as num?)?.toInt() ?? 0,
      grandTotal: (json['grand_total'] as num?)?.toInt() ?? 0,
      notes: json['notes'] as String?,
      openedAt: json['opened_at'] as String?,
      lines: lines,
    );
  }
}

class KotTicket {
  final String id;
  final String orderId;
  final String? orderNumber;
  final String kotNumber;
  final int roundNumber;
  final String? tableId;
  final String? tableNumber;
  final String? partyLabel;
  final String? printerLabel;
  final String printStatus;
  final String? printError;
  final String firedAt;
  final List<Map<String, dynamic>> lines;

  const KotTicket({
    required this.id,
    required this.orderId,
    this.orderNumber,
    required this.kotNumber,
    required this.roundNumber,
    this.tableId,
    this.tableNumber,
    this.partyLabel,
    this.printerLabel,
    required this.printStatus,
    this.printError,
    required this.firedAt,
    this.lines = const [],
  });

  factory KotTicket.fromJson(Map<String, dynamic> json) {
    final lRaw = json['lines'] ?? json['items'];
    final lines = lRaw is List
        ? lRaw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : <Map<String, dynamic>>[];

    return KotTicket(
      id: (json['id'] as String?) ?? (json['kot_id'] as String?) ?? '',
      orderId: (json['order_id'] as String?) ?? '',
      orderNumber: json['order_number'] as String?,
      kotNumber: (json['kot_number'] as String?) ?? '',
      roundNumber: (json['round_number'] as num?)?.toInt() ?? 1,
      tableId: json['table_id'] as String?,
      tableNumber: json['table_number'] as String?,
      partyLabel: json['party_label'] as String?,
      printerLabel: json['printer_label'] as String?,
      printStatus: (json['print_status'] as String?) ?? 'PENDING',
      printError: json['print_error'] as String?,
      firedAt: (json['fired_at'] as String?) ?? '',
      lines: lines,
    );
  }
}

class BillPayment {
  final String id;
  final String method; // CASH | CARD | UPI
  final int amount;
  final int refundedAmount;
  final String? reference;
  final String? paidAt;
  final String? recordedByName;

  const BillPayment({
    required this.id,
    required this.method,
    required this.amount,
    this.refundedAmount = 0,
    this.reference,
    this.paidAt,
    this.recordedByName,
  });

  int get remainingRefundable => (amount - refundedAmount).clamp(0, amount);

  factory BillPayment.fromJson(Map<String, dynamic> json) {
    return BillPayment(
      id: (json['id'] as String?) ?? '',
      method: (json['method'] as String?) ?? 'CASH',
      amount: (json['amount'] as num?)?.toInt() ?? 0,
      refundedAmount: (json['refunded_amount'] as num?)?.toInt() ?? 0,
      reference: json['reference'] as String?,
      paidAt: json['paid_at'] as String?,
      recordedByName: json['recorded_by_name'] as String?,
    );
  }
}

class BillRecord {
  final String id;
  final String orderId;
  final String? billNumber;
  final String? tableNumber;
  final int subtotal;
  final int discountAmount;
  final int cgstAmount;
  final int sgstAmount;
  final int roundingAdjustment;
  final int grandTotal;
  final int netCollected;
  final bool isSaved;
  final String status; // UNPAID | PAID | VOIDED | PARTIALLY_REFUNDED | REFUNDED
  final bool waiterMarkedPaid;
  final String? printStatus;
  final List<BillPayment> payments;

  const BillRecord({
    required this.id,
    required this.orderId,
    this.billNumber,
    this.tableNumber,
    required this.subtotal,
    required this.discountAmount,
    required this.cgstAmount,
    required this.sgstAmount,
    required this.roundingAdjustment,
    required this.grandTotal,
    this.netCollected = 0,
    required this.isSaved,
    required this.status,
    required this.waiterMarkedPaid,
    this.printStatus,
    this.payments = const [],
  });

  bool get isVoided => status == 'VOIDED';
  bool get isPaid => status == 'PAID' || status == 'PARTIALLY_REFUNDED';
  bool get isRefunded => status == 'REFUNDED';

  factory BillRecord.fromJson(Map<String, dynamic> json) {
    final pRaw = json['payments'];
    final payments = pRaw is List
        ? pRaw
            .whereType<Map>()
            .map((e) => BillPayment.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <BillPayment>[];

    return BillRecord(
      id: json['id'] as String,
      orderId: (json['order_id'] as String?) ?? '',
      billNumber: json['bill_number'] as String?,
      tableNumber: json['table_number'] as String?,
      subtotal: (json['subtotal'] as num?)?.toInt() ?? 0,
      discountAmount: (json['discount_amount'] as num?)?.toInt() ?? 0,
      cgstAmount: (json['cgst_amount'] as num?)?.toInt() ?? 0,
      sgstAmount: (json['sgst_amount'] as num?)?.toInt() ?? 0,
      roundingAdjustment: (json['rounding_adjustment'] as num?)?.toInt() ?? 0,
      grandTotal: (json['grand_total'] as num?)?.toInt() ?? 0,
      netCollected: (json['net_collected'] as num?)?.toInt() ?? 0,
      isSaved: (json['is_saved'] as num?)?.toInt() == 1 || json['is_saved'] == true,
      status: (json['status'] as String?) ?? 'UNPAID',
      waiterMarkedPaid: (json['waiter_marked_paid'] as num?)?.toInt() == 1 ||
          json['waiter_marked_paid'] == true,
      printStatus: json['print_status'] as String?,
      payments: payments,
    );
  }
}
