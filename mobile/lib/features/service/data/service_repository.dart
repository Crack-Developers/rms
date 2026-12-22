import '../../../core/config/backend_config.dart';
import '../../../core/network/backend_client.dart';
import 'service_models.dart';

class ServiceRepository {
  ServiceRepository(this._client);

  final BackendClient _client;

  bool get _isRmsNode => _client.flavor == BackendFlavor.rmsNode;

  Future<List<FloorGroup>> getSections() async {
    final res = await _client.get('/sections');
    final list = res['sections'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => FloorGroup.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<FloorTable>> getTables() async {
    final res = await _client.get('/tables');
    final list = res['tables'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => FloorTable.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<FloorTable> getTable(String tableId) async {
    final res = await _client.get('/tables/$tableId');
    return FloorTable.fromJson(Map<String, dynamic>.from(res['table'] as Map));
  }

  Future<FloorTable> setHold(String tableId, bool hold) async {
    final res = await _client.post(
      '/tables/$tableId/hold',
      data: _isRmsNode ? {'release': !hold} : {'hold': hold},
    );
    return FloorTable.fromJson(Map<String, dynamic>.from(res['table'] as Map));
  }

  Future<List<MenuCategory>> getCategories() async {
    final res = await _client.get('/categories');
    final list = res['categories'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => MenuCategory.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<MenuDish>> getDishes({bool availableOnly = false}) async {
    final res = await _client.get(
      '/dishes',
      query: availableOnly
          ? (_isRmsNode ? {'availableOnly': 'true'} : {'available_only': 'true'})
          : null,
    );
    final list = res['dishes'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => MenuDish.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<OrderRecord>> ordersForTable(String tableId) async {
    final res = await _client.get(
      '/orders',
      query: _isRmsNode
          ? {'tableId': tableId, 'activeOnly': 'true'}
          : {'table_id': tableId, 'include_empty': 'true'},
    );
    final list = res['orders'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => OrderRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<OrderRecord>> activeOrders() async {
    final res = await _client.get(
      '/orders',
      query: _isRmsNode ? {'activeOnly': 'true'} : {'include_empty': 'true'},
    );
    final list = res['orders'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => OrderRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<OrderRecord> getOrder(String orderId) async {
    final res = await _client.get('/orders/$orderId');
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> openOrder({
    required String tableId,
    String serviceType = 'DINE_IN',
    int guestCount = 2,
    String? partyLabel,
  }) async {
    final res = await _client.post(
      '/orders',
      data: _isRmsNode
          ? {
              'tableId': tableId,
              'serviceType': serviceType,
              'guestCount': guestCount,
              if (partyLabel != null && partyLabel.trim().isNotEmpty)
                'partyLabel': partyLabel.trim(),
            }
          : {
              'table_id': tableId,
              'service_type': serviceType,
              'guest_count': guestCount,
              if (partyLabel != null && partyLabel.trim().isNotEmpty)
                'party_label': partyLabel.trim(),
            },
    );
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> updateOrder({
    required String orderId,
    int? guestCount,
    String? partyLabel,
    String? notes,
  }) async {
    final res = await _client.patch(
      '/orders/$orderId',
      data: _isRmsNode
          ? {
              if (guestCount != null) 'guestCount': guestCount,
              if (partyLabel != null) 'partyLabel': partyLabel,
              if (notes != null) 'notes': notes,
            }
          : {
              if (guestCount != null) 'guest_count': guestCount,
              if (partyLabel != null) 'party_label': partyLabel,
              if (notes != null) 'notes': notes,
            },
    );
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> cancelOrder(String orderId, {String? reason}) async {
    final res = await _client.post('/orders/$orderId/cancel', data: {
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> addLine({
    required String orderId,
    String? dishId,
    required String dishPortionId,
    required int quantity,
    String? note,
  }) async {
    final res = await _client.post(
      '/orders/$orderId/lines',
      data: _isRmsNode
          ? {
              if (dishId != null && dishId.isNotEmpty) 'dishId': dishId,
              'dishPortionId': dishPortionId,
              'quantity': quantity,
              if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
            }
          : {
              'dish_portion_id': dishPortionId,
              'quantity': quantity,
              if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
            },
    );
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> updateLine({
    required String lineId,
    int? quantity,
    String? note,
  }) async {
    final res = await _client.patch('/order-lines/$lineId', data: {
      if (quantity != null) 'quantity': quantity,
      if (note != null) 'note': note,
    });
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> removeLine(String lineId) async {
    final res = await _client.delete('/order-lines/$lineId');
    return OrderRecord.fromResponse(res);
  }

  Future<OrderRecord> cancelLine({
    required String lineId,
    required int quantity,
    required String reason,
  }) async {
    final res = await _client.post('/order-lines/$lineId/cancel', data: {
      'quantity': quantity,
      'reason': reason.trim(),
    });
    return OrderRecord.fromResponse(res);
  }

  Future<KotTicket> fireOrder({
    required String orderId,
    String? deviceId,
  }) async {
    final res = await _client.post(
      '/orders/$orderId/fire',
      data: _isRmsNode
          ? const {}
          : {
              if (deviceId != null && deviceId.isNotEmpty) 'device_id': deviceId,
            },
    );
    if (res['kots'] is List && (res['kots'] as List).isNotEmpty) {
      final first = (res['kots'] as List).first;
      if (first is Map) {
        return KotTicket.fromJson(Map<String, dynamic>.from(first));
      }
    }
    return KotTicket.fromJson(res);
  }

  Future<List<KotTicket>> kotsForOrder(String orderId) async {
    final res = await _client.get('/orders/$orderId/kots');
    final list = res['kots'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => KotTicket.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<KotTicket>> activeKots() async {
    final res = await _client.get('/kots/active');
    final list = res['kots'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => KotTicket.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<BillRecord?> billForOrder(String orderId) async {
    if (_isRmsNode) {
      final res = await _client.get('/orders/$orderId');
      if (res['bill'] is Map) {
        final bMap = Map<String, dynamic>.from(res['bill'] as Map);
        if (bMap['payments'] == null && res['payments'] is List) {
          bMap['payments'] = res['payments'];
        }
        return BillRecord.fromJson(bMap);
      }
      return null;
    }

    final res = await _client.get('/bills', query: {'order_id': orderId});
    final list = res['bills'] as List? ?? const [];
    if (list.isEmpty) return null;
    final parsed = list
        .whereType<Map>()
        .map((e) => BillRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    for (final b in parsed) {
      if (!b.isVoided) return b;
    }
    return parsed.first;
  }

  Future<BillRecord> generateBill({
    required String orderId,
    bool? waiterMarkedPaid,
    bool? save,
  }) async {
    final res = await _client.post(
      '/bills',
      data: _isRmsNode
          ? {
              'orderId': orderId,
              if (save != null) 'saveOnly': save,
            }
          : {
              'order_id': orderId,
              if (waiterMarkedPaid != null) 'waiter_marked_paid': waiterMarkedPaid,
              if (save != null) 'save': save,
            },
    );
    return BillRecord.fromJson(Map<String, dynamic>.from(res['bill'] as Map));
  }

  Future<({bool queued, String? jobId, String? printerId})> printBill(
    String billId, {
    bool isReprint = false,
  }) async {
    final res = await _client.post('/bills/$billId/print', data: {
      if (isReprint && !_isRmsNode) 'is_reprint': true,
    });
    return (
      queued: res['queued'] == true || res['queued'] == 1 || res['ok'] == true,
      jobId: (res['job_id'] as String?) ?? (res['jobId'] as String?),
      printerId: res['printer_id'] as String?,
    );
  }

  Future<BillRecord> settleBill(
    String billId,
    List<({String method, int amount, String? reference})> tenders,
  ) async {
    final list = tenders
        .map((t) => {
              'method': t.method,
              'amount': t.amount,
              if (t.reference != null && t.reference!.isNotEmpty)
                'reference': t.reference,
            })
        .toList();

    final res = await _client.post(
      '/bills/$billId/settle',
      data: _isRmsNode ? {'payments': list} : {'tenders': list},
    );
    return BillRecord.fromJson(Map<String, dynamic>.from(res['bill'] as Map));
  }

  Future<BillRecord> voidBill(String billId, String reason) async {
    final res = await _client.post('/bills/$billId/void', data: {
      'reason': reason.trim(),
    });
    return BillRecord.fromJson(Map<String, dynamic>.from(res['bill'] as Map));
  }

  Future<BillRecord> refundBill({
    required String billId,
    required String paymentId,
    required int amount,
    required String reason,
  }) async {
    final res = await _client.post(
      '/bills/$billId/refund',
      data: _isRmsNode
          ? {
              'paymentId': paymentId,
              'amount': amount,
              'reason': reason.trim(),
            }
          : {
              'payment_id': paymentId,
              'amount': amount,
              'reason': reason.trim(),
            },
    );
    return BillRecord.fromJson(Map<String, dynamic>.from(res['bill'] as Map));
  }
}
