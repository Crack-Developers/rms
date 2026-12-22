import 'dart:convert';
import 'dart:typed_data';

import 'package:campee_waiter/core/config/backend_config.dart';
import 'package:campee_waiter/core/network/backend_client.dart';
import 'package:campee_waiter/core/network/wifi_guard.dart';
import 'package:campee_waiter/core/utils/formatters.dart';
import 'package:campee_waiter/features/auth/data/auth_models.dart';
import 'package:campee_waiter/features/auth/data/auth_repository.dart';
import 'package:campee_waiter/features/service/data/service_repository.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:network_info_plus/network_info_plus.dart';

class _Req {
  final String method;
  final String path;
  final Map<String, dynamic> query;
  final dynamic data;

  _Req(this.method, this.path, this.query, this.data);
}

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.onRequest);

  final Map<String, dynamic> Function(_Req req) onRequest;
  final List<_Req> captured = [];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final r = _Req(options.method, options.path, options.queryParameters, options.data);
    captured.add(r);
    return ResponseBody.fromString(
      jsonEncode(onRequest(r)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

class _MobileConnectivity implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      [ConnectivityResult.mobile];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => const Stream.empty();
}

class _StubNetworkInfo implements NetworkInfo {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  group('Config & QR Payload Parsing', () {
    test('PairingPayload parses valid Campee RMS QR JSON and rejects invalid payloads', () {
      const raw = '''
      {
        "v": 1,
        "host": "10.208.2.179",
        "port": 3001,
        "branch_id": "branch-1",
        "branch_name": "JAUNS",
        "pair_token": "tok-123",
        "user_id": "waiter-1"
      }
      ''';
      final parsed = PairingPayload.parse(raw);
      expect(parsed.flavor, BackendFlavor.legacyExe);
      expect(parsed.host, '10.208.2.179');
      expect(parsed.port, 3001);
      expect(parsed.branchId, 'branch-1');
      expect(parsed.userId, 'waiter-1');

      const rmsRaw = '''
      {
        "type": "campbee-pair",
        "serverUrl": "http://10.208.2.192:3001",
        "token": "hex-token-123",
        "branchCode": "BR001",
        "branchName": "JAUNS",
        "waiterName": "Ragul",
        "waiterUsername": "ragul",
        "expiresAt": "2026-12-19T14:00:00Z"
      }
      ''';
      final rmsParsed = PairingPayload.parse(rmsRaw);
      expect(rmsParsed.flavor, BackendFlavor.rmsNode);
      expect(rmsParsed.host, '10.208.2.192');
      expect(rmsParsed.port, 3001);
      expect(rmsParsed.branchId, 'BR001');
      expect(rmsParsed.pairToken, 'hex-token-123');
      expect(rmsParsed.waiterUsername, 'ragul');

      expect(() => PairingPayload.parse('not-json'), throwsA(isA<PairingFormatException>()));
      expect(
        () => PairingPayload.parse('{"v":2,"host":"10.0.0.1","branch_id":"b","pair_token":"t","user_id":"u"}'),
        throwsA(isA<PairingFormatException>()),
      );
      expect(
        () => PairingPayload.parse('{"v":1,"host":"10.0.0.1","branch_id":"b","pair_token":"","user_id":"u"}'),
        throwsA(isA<PairingFormatException>()),
      );
    });

    test('parseHostPort accepts host:port or host-only and rejects invalid text', () {
      final p1 = BackendConfig.parseHostPort('10.0.1.7:3001');
      expect(p1.host, '10.0.1.7');
      expect(p1.port, 3001);

      final p2 = BackendConfig.parseHostPort('http://192.168.1.50/');
      expect(p2.host, '192.168.1.50');
      expect(p2.port, 3001);

      expect(
        () => BackendConfig.parseHostPort('bad:addr:extra'),
        throwsA(isA<PairingFormatException>()),
      );
    });

    test('formatPaise formats INR', () {
      expect(formatPaise(45000), '₹450.00');
    });
  });

  group('Wi-Fi Enforcement & LAN Discovery', () {
    test('Blocks all API requests when only mobile data is active', () async {
      final guard = WifiGuard(
        connectivity: _MobileConnectivity(),
        networkInfo: _StubNetworkInfo(),
      );
      final dio = Dio(BaseOptions(baseUrl: 'http://10.0.0.5:3001'));
      dio.httpClientAdapter = _StubAdapter((_) => {'ok': true});
      final client = BackendClient(wifiGuard: guard, dio: dio);

      await expectLater(
        client.get('/tables'),
        throwsA(isA<WifiRequiredException>()),
      );
    });

    test('LanDiscoveryService verifies /health and /branches matching branch_id', () async {
      final guard = WifiGuard(bypassForTest: true);
      final dio = Dio();
      dio.httpClientAdapter = _StubAdapter((req) {
        if (req.path == 'http://10.0.1.7:3001/health') return {'status': 'ok'};
        if (req.path == 'http://10.0.1.7:3001/branches') {
          return {
            'branches': [
              {'id': 'b-right', 'name': 'Jauns Main'}
            ]
          };
        }
        return {};
      });

      final discovery = LanDiscoveryService(wifiGuard: guard, probeDio: dio);
      final ok = await discovery.verifyBranchOnHost('10.0.1.7', 3001, 'b-right');
      expect(ok?.branchName, 'Jauns Main');

      final wrong = await discovery.verifyBranchOnHost('10.0.1.7', 3001, 'b-other');
      expect(wrong, isNull);
    });
  });

  group('Complete Campee RMS Backend Contract Verification', () {
    test('Auth (QR pair, device, PIN), Floor/Hold, Orders, KOT, Cancel, and Billing payloads',
        () async {
      final guard = WifiGuard(bypassForTest: true);
      final dio = Dio(BaseOptions(headers: {'Content-Type': 'application/json'}));
      final adapter = _StubAdapter((req) {
        if (req.path == '/auth/pair') {
          return {'device_token': 'dev-tok', 'device_id': 'dev-1'};
        }
        if (req.path == '/auth/device' || req.path == '/auth/login/pin') {
          return {
            'token': 'jwt-123',
            'expires_at': '2026-12-20T00:00:00Z',
            'user': {
              'id': 'w1',
              'branch_id': 'b1',
              'username': 'ragul',
              'full_name': 'Ragul',
              'role': 'WAITER',
            },
            'branch': {'id': 'b1', 'code': 'JNS', 'name': 'Jauns'},
          };
        }
        if (req.path == '/tables/t1/hold') {
          return {
            'table': {
              'id': 't1',
              'branch_id': 'b1',
              'section_id': 's1',
              'section_name': 'Main Hall',
              'table_number': 'T1',
              'capacity': 4,
              'status': 'ON_HOLD',
              'held_until': '2026-12-19T12:00:00Z',
            }
          };
        }
        if (req.path == '/orders' && req.method == 'POST') {
          return {
            'order': {
              'id': 'ord-1',
              'branch_id': 'b1',
              'order_number': 'ORD-001',
              'table_id': 't1',
              'table_number': 'T1',
              'service_type': 'DINE_IN',
              'status': 'OPEN',
              'subtotal': 0,
              'tax_amount': 0,
              'cgst_amount': 0,
              'sgst_amount': 0,
              'grand_total': 0,
              'lines': [],
            }
          };
        }
        if (req.path == '/orders/ord-1/fire') {
          return {
            'id': 'kot-1',
            'order_id': 'ord-1',
            'kot_number': 'KOT-001',
            'round_number': 1,
            'print_status': 'PRINTED',
            'fired_at': '2026-12-19T10:00:00Z',
            'lines': [],
          };
        }
        if (req.path == '/orders/ord-1/cancel') {
          return {
            'order': {
              'id': 'ord-1',
              'branch_id': 'b1',
              'order_number': 'ORD-001',
              'service_type': 'DINE_IN',
              'status': 'CANCELLED',
              'subtotal': 0,
              'tax_amount': 0,
              'cgst_amount': 0,
              'sgst_amount': 0,
              'grand_total': 0,
              'lines': [],
            }
          };
        }
        if (req.path == '/bills' && req.method == 'POST') {
          return {
            'bill': {
              'id': 'bill-1',
              'order_id': 'ord-1',
              'bill_number': 'INV-1',
              'subtotal': 35000,
              'discount_amount': 0,
              'cgst_amount': 875,
              'sgst_amount': 875,
              'rounding_adjustment': 0,
              'grand_total': 36750,
              'is_saved': 0,
              'status': 'UNPAID',
              'waiter_marked_paid': 1,
              'payments': [],
            }
          };
        }
        if (req.path == '/bills/bill-1/print') {
          return {'queued': true, 'job_id': 'pj-1', 'printer_id': 'pr-1'};
        }
        if (req.path == '/bills/bill-1/settle') {
          return {
            'bill': {
              'id': 'bill-1',
              'order_id': 'ord-1',
              'bill_number': 'INV-1',
              'subtotal': 35000,
              'discount_amount': 0,
              'cgst_amount': 875,
              'sgst_amount': 875,
              'rounding_adjustment': 0,
              'grand_total': 36750,
              'is_saved': 0,
              'status': 'PAID',
              'waiter_marked_paid': 1,
              'payments': [
                {'id': 'pay-1', 'method': 'CASH', 'amount': 36750, 'refunded_amount': 0}
              ],
            }
          };
        }
        if (req.path == '/bills/bill-1/void') {
          return {
            'bill': {
              'id': 'bill-1',
              'order_id': 'ord-1',
              'subtotal': 35000,
              'discount_amount': 0,
              'cgst_amount': 875,
              'sgst_amount': 875,
              'rounding_adjustment': 0,
              'grand_total': 36750,
              'is_saved': 0,
              'status': 'VOIDED',
              'waiter_marked_paid': 0,
            }
          };
        }
        if (req.path == '/bills/bill-1/refund') {
          return {
            'bill': {
              'id': 'bill-1',
              'order_id': 'ord-1',
              'subtotal': 35000,
              'discount_amount': 0,
              'cgst_amount': 875,
              'sgst_amount': 875,
              'rounding_adjustment': 0,
              'grand_total': 36750,
              'is_saved': 0,
              'status': 'REFUNDED',
              'waiter_marked_paid': 0,
            }
          };
        }
        if (req.path == '/kots/active') return {'kots': []};
        return {};
      });

      dio.httpClientAdapter = adapter;
      final client = BackendClient(wifiGuard: guard, dio: dio);
      client.setFlavor(BackendFlavor.legacyExe);
      final authRepo = AuthRepository(client);
      final svcRepo = ServiceRepository(client);

      await authRepo.loginWithPin(
        branchId: 'b1',
        username: 'ragul',
        pin: '1234',
        flavor: BackendFlavor.legacyExe,
      );
      expect(adapter.captured.last.data, {'branch_id': 'b1', 'username': 'ragul', 'pin': '1234'});

      final held = await svcRepo.setHold('t1', true);
      expect(held.onHold, isTrue);
      expect(adapter.captured.last.data, {'hold': true});

      await svcRepo.openOrder(tableId: 't1', guestCount: 3, partyLabel: 'Window');
      expect(adapter.captured.last.data['party_label'], 'Window');

      final kot = await svcRepo.fireOrder(orderId: 'ord-1', deviceId: 'dev-1');
      expect(kot.kotNumber, 'KOT-001');

      await svcRepo.cancelOrder('ord-1', reason: 'Guest left');
      expect(adapter.captured.last.data, {'reason': 'Guest left'});

      final bill = await svcRepo.generateBill(orderId: 'ord-1', waiterMarkedPaid: true);
      expect(bill.billNumber, 'INV-1');

      final printed = await svcRepo.printBill('bill-1');
      expect(printed.queued, isTrue);

      final settled = await svcRepo.settleBill(
        'bill-1',
        [(method: 'CASH', amount: 36750, reference: null)],
      );
      expect(settled.isPaid, isTrue);

      final voided = await svcRepo.voidBill('bill-1', 'Wrong table');
      expect(voided.isVoided, isTrue);

      final refunded = await svcRepo.refundBill(
        billId: 'bill-1',
        paymentId: 'pay-1',
        amount: 36750,
        reason: 'Double charge',
      );
      expect(refunded.isRefunded, isTrue);

      final kots = await svcRepo.activeKots();
      expect(kots, isEmpty);
    });
  });

  group('Cross-/24 LAN Discovery Candidates', () {
    test('covers phone subnet, lastKnownHost subnet, and adjacent /12 third octets in priority order', () {
      final list = LanDiscoveryService.buildDiscoveryCandidates(
        '10.208.1.231',
        lastKnownHost: '10.208.2.192',
      );
      expect(list.first, '10.208.2.192');
      expect(list.contains('10.208.1.231'), isFalse);
      expect(list.contains('10.208.2.32'), isTrue);
      expect(list.contains('10.208.3.85'), isTrue);

      final idxSame24 = list.indexOf('10.208.1.1');
      final idxLast24 = list.indexOf('10.208.2.32');
      final idxOther24 = list.indexOf('10.208.3.85');
      expect(idxSame24, lessThan(idxLast24));
      expect(idxLast24, lessThan(idxOther24));

      final homeList = LanDiscoveryService.buildDiscoveryCandidates('192.168.1.50');
      expect(homeList.length, 253);
      expect(homeList.contains('192.168.1.50'), isFalse);
    });
  });
}
