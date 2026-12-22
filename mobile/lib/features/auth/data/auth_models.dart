import 'dart:convert';
import '../../../core/config/backend_config.dart';

class PairingPayload {
  final int version;
  final BackendFlavor flavor;
  final String host;
  final int port;
  final String branchId;
  final String branchName;
  final String pairToken;
  final String userId;
  final String? waiterUsername;
  final String? waiterName;

  const PairingPayload({
    required this.version,
    this.flavor = BackendFlavor.rmsNode,
    required this.host,
    required this.port,
    required this.branchId,
    required this.branchName,
    required this.pairToken,
    required this.userId,
    this.waiterUsername,
    this.waiterName,
  });

  PairingPayload copyWith({
    String? host,
    int? port,
    String? branchId,
    String? branchName,
    BackendFlavor? flavor,
  }) {
    return PairingPayload(
      version: version,
      flavor: flavor ?? this.flavor,
      host: host ?? this.host,
      port: port ?? this.port,
      branchId: branchId ?? this.branchId,
      branchName: branchName ?? this.branchName,
      pairToken: pairToken,
      userId: userId,
      waiterUsername: waiterUsername,
      waiterName: waiterName,
    );
  }

  String get baseUrl => 'http://$host:$port';

  static PairingPayload parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const PairingFormatException(
        "That is not a Campee pairing code. Scan the QR on the desktop's Waiters & QR panel.",
      );
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      throw const PairingFormatException(
        "That is not a Campee pairing code. Scan the QR on the desktop's Waiters & QR panel.",
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw const PairingFormatException(
        "That is not a Campee pairing code. Scan the QR on the desktop's Waiters & QR panel.",
      );
    }

    // Format B: campbee-rms desktop POS QR payload
    // { type: "campbee-pair", serverUrl: "http://...:3001", token, branchCode, branchName, waiterName, waiterUsername, expiresAt }
    if (decoded['type'] == 'campbee-pair') {
      final serverUrl = (decoded['serverUrl'] as String?)?.trim() ?? '';
      final uri = serverUrl.isNotEmpty ? Uri.tryParse(serverUrl) : null;
      final host = (uri?.host ?? '').trim();
      final port = (uri != null && uri.hasPort) ? uri.port : BackendConfig.defaultPort;
      final pairToken = (decoded['token'] as String?)?.trim() ?? '';
      final branchCode = (decoded['branchCode'] as String?)?.trim() ?? '';
      final branchId = (decoded['branchId'] as String?)?.trim() ??
          (decoded['branch_id'] as String?)?.trim() ??
          branchCode;
      final branchName = (decoded['branchName'] as String?)?.trim() ?? 'Unnamed branch';
      final waiterUsername = (decoded['waiterUsername'] as String?)?.trim();
      final waiterName = (decoded['waiterName'] as String?)?.trim();

      if (port <= 0 || port > 65535) {
        throw const PairingFormatException('That code carries no backend address.');
      }
      if (pairToken.isEmpty) {
        throw const PairingFormatException(
          'This code carries no pairing token. Ask the receptionist for a fresh QR from the desktop.',
        );
      }
      if (branchId.isEmpty) {
        throw const PairingFormatException(
          'This phone is not associated with a branch. Pair it again from the desktop.',
        );
      }

      return PairingPayload(
        version: 1,
        flavor: BackendFlavor.rmsNode,
        host: host,
        port: port,
        branchId: branchId,
        branchName: branchName.isEmpty ? 'Unnamed branch' : branchName,
        pairToken: pairToken,
        userId: waiterUsername ?? '',
        waiterUsername: waiterUsername,
        waiterName: waiterName,
      );
    }

    // Format A: campee-backend.exe v1 QR payload
    final vRaw = decoded['v'];
    final v = vRaw is num ? vRaw.toInt() : int.tryParse(vRaw?.toString() ?? '');
    if (v == null) {
      throw const PairingFormatException(
        "That is not a Campee pairing code. Scan the QR on the desktop's Waiters & QR panel.",
      );
    }
    if (v != 1) {
      throw PairingFormatException('This pairing code is version $v');
    }

    final host = (decoded['host'] as String?)?.trim() ?? '';
    final pRaw = decoded['port'];
    final port = (pRaw is num ? pRaw.toInt() : int.tryParse(pRaw?.toString() ?? '')) ??
        BackendConfig.defaultPort;
    final branchId = (decoded['branch_id'] as String?)?.trim() ?? '';
    final branchName = (decoded['branch_name'] as String?)?.trim() ?? 'Unnamed branch';
    final pairToken = (decoded['pair_token'] as String?)?.trim() ?? '';
    final userId = (decoded['user_id'] as String?)?.trim() ?? '';

    if (port <= 0 || port > 65535) {
      throw const PairingFormatException('That code carries no backend address.');
    }
    if (pairToken.isEmpty) {
      throw const PairingFormatException(
        'This code carries no pairing token. Ask the receptionist for a fresh QR from the desktop.',
      );
    }
    if (userId.isEmpty) {
      throw const PairingFormatException(
        'This pairing code does not say which waiter it is for. Ask the receptionist to generate it from your name on the Waiters & QR panel.',
      );
    }
    if (branchId.isEmpty) {
      throw const PairingFormatException(
        'This phone is not associated with a branch. Pair it again from the desktop.',
      );
    }

    return PairingPayload(
      version: v,
      flavor: BackendFlavor.legacyExe,
      host: host,
      port: port,
      branchId: branchId,
      branchName: branchName.isEmpty ? 'Unnamed branch' : branchName,
      pairToken: pairToken,
      userId: userId,
    );
  }
}

class WaiterUser {
  final String id;
  final String? branchId;
  final String username;
  final String fullName;
  final String role;
  final String? employeeCode;

  const WaiterUser({
    required this.id,
    this.branchId,
    required this.username,
    required this.fullName,
    required this.role,
    this.employeeCode,
  });

  factory WaiterUser.fromJson(Map<String, dynamic> json) {
    return WaiterUser(
      id: (json['id'] as String?) ?? (json['userId'] as String?) ?? '',
      branchId: (json['branch_id'] as String?) ?? (json['branchId'] as String?),
      username: (json['username'] as String?) ?? '',
      fullName: (json['full_name'] as String?) ??
          (json['fullName'] as String?) ??
          'Waiter',
      role: (json['role'] as String?) ?? 'WAITER',
      employeeCode:
          (json['employee_code'] as String?) ?? (json['employeeCode'] as String?),
    );
  }
}

class BranchInfo {
  final String id;
  final String code;
  final String name;
  final String? address;
  final String? phone;
  final String? gstin;

  const BranchInfo({
    required this.id,
    required this.code,
    required this.name,
    this.address,
    this.phone,
    this.gstin,
  });

  factory BranchInfo.fromJson(Map<String, dynamic> json) {
    return BranchInfo(
      id: (json['id'] as String?) ?? '',
      code: (json['code'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Unnamed branch',
      address: json['address'] as String?,
      phone: json['phone'] as String?,
      gstin: json['gstin'] as String?,
    );
  }
}

class AuthSessionResult {
  final String token;
  final String deviceToken;
  final String? deviceId;
  final String expiresAt;
  final WaiterUser user;
  final BranchInfo? branch;

  const AuthSessionResult({
    required this.token,
    required this.deviceToken,
    this.deviceId,
    required this.expiresAt,
    required this.user,
    this.branch,
  });
}
