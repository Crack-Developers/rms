import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/backend_config.dart';

class StoredPairing {
  final String host;
  final int port;
  final String branchId;
  final String branchName;
  final BackendFlavor flavor;
  final String? deviceId;
  final String? deviceToken;
  final String? sessionToken;
  final String? userId;
  final String? username;
  final String? waiterName;

  const StoredPairing({
    required this.host,
    required this.port,
    required this.branchId,
    required this.branchName,
    this.flavor = BackendFlavor.rmsNode,
    this.deviceId,
    this.deviceToken,
    this.sessionToken,
    this.userId,
    this.username,
    this.waiterName,
  });

  String get baseUrl => 'http://$host:$port';
  bool get hasDevicePairing => (deviceToken?.isNotEmpty ?? false) && (deviceId?.isNotEmpty ?? false);

  StoredPairing copyWith({
    String? host,
    int? port,
    String? branchId,
    String? branchName,
    BackendFlavor? flavor,
    String? deviceId,
    bool clearDevice = false,
    String? deviceToken,
    String? sessionToken,
    bool clearSession = false,
    String? userId,
    String? username,
    String? waiterName,
  }) {
    return StoredPairing(
      host: host ?? this.host,
      port: port ?? this.port,
      branchId: branchId ?? this.branchId,
      branchName: branchName ?? this.branchName,
      flavor: flavor ?? this.flavor,
      deviceId: clearDevice ? null : (deviceId ?? this.deviceId),
      deviceToken: clearDevice ? null : (deviceToken ?? this.deviceToken),
      sessionToken: clearSession ? null : (sessionToken ?? this.sessionToken),
      userId: clearSession ? null : (userId ?? this.userId),
      username: username ?? this.username,
      waiterName: clearSession ? null : (waiterName ?? this.waiterName),
    );
  }

  Map<String, dynamic> toJson() => {
        'host': host,
        'port': port,
        'branchId': branchId,
        'branchName': branchName,
        'flavor': flavor.name,
        'deviceId': deviceId,
        'deviceToken': deviceToken,
        'sessionToken': sessionToken,
        'userId': userId,
        'username': username,
        'waiterName': waiterName,
      };

  factory StoredPairing.fromJson(Map<String, dynamic> json) {
    return StoredPairing(
      host: (json['host'] as String?) ?? '',
      port: (json['port'] as num?)?.toInt() ?? 3001,
      branchId: (json['branchId'] as String?) ?? '',
      branchName: (json['branchName'] as String?) ?? 'Unnamed branch',
      flavor: BackendFlavor.fromWire(json['flavor'] as String?),
      deviceId: json['deviceId'] as String?,
      deviceToken: json['deviceToken'] as String?,
      sessionToken: json['sessionToken'] as String?,
      userId: json['userId'] as String?,
      username: json['username'] as String?,
      waiterName: json['waiterName'] as String?,
    );
  }
}

class SecurePairingStore {
  SecurePairingStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final FlutterSecureStorage _storage;
  static const String _kPairingKey = 'campee_waiter_stored_pairing_v1';

  Future<void> save(StoredPairing pairing) async {
    await _storage.write(
      key: _kPairingKey,
      value: jsonEncode(pairing.toJson()),
    );
  }

  Future<StoredPairing?> read() async {
    final raw = await _storage.read(key: _kPairingKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = StoredPairing.fromJson(map);
      if (parsed.host.isEmpty || parsed.branchId.isEmpty) return null;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  Future<void> clearAll() async {
    await _storage.delete(key: _kPairingKey);
  }
}

class LocalCacheStore {
  static const String _kMenuKey = 'campee_waiter_menu_cache_v1';
  static const String _kFloorKey = 'campee_waiter_floor_cache_v1';

  Future<void> saveMenu({
    required List<Map<String, dynamic>> categories,
    required List<Map<String, dynamic>> dishes,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kMenuKey,
      jsonEncode({
        'categories': categories,
        'dishes': dishes,
      }),
    );
  }

  Future<Map<String, dynamic>?> readMenu() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kMenuKey);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveFloor({
    required List<Map<String, dynamic>> sections,
    required List<Map<String, dynamic>> tables,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kFloorKey,
      jsonEncode({
        'sections': sections,
        'tables': tables,
      }),
    );
  }

  Future<Map<String, dynamic>?> readFloor() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kFloorKey);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kMenuKey);
    await prefs.remove(_kFloorKey);
  }
}
