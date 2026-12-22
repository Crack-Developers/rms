enum BackendFlavor {
  rmsNode,
  legacyExe;

  static BackendFlavor fromWire(String? v) =>
      v == 'legacyExe' ? BackendFlavor.legacyExe : BackendFlavor.rmsNode;
}

class BackendConfig {
  BackendConfig._();

  static const String appName = 'Campee Waiter';
  static const String appVersion = '1.0.0';
  static const int defaultPort = 3001;
  static const String socketNamespace = '/branch';

  static const Duration healthTimeout = Duration(milliseconds: 1500);
  static const Duration discoveryProbeTimeout = Duration(milliseconds: 400);
  static const int discoveryConcurrency = 32;
  static const Duration connectTimeout = Duration(seconds: 5);
  static const Duration receiveTimeout = Duration(seconds: 12);

  static ({String host, int port}) parseHostPort(String raw) {
    final trimmed = raw.trim().replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) {
      throw const PairingFormatException('Enter the backend address.');
    }
    final parts = trimmed.split(':');
    if (parts.length > 2) {
      throw const PairingFormatException(
        'That does not look like an address. Use 10.0.1.7:3001.',
      );
    }
    final host = parts[0].trim();
    final port = parts.length == 2 ? int.tryParse(parts[1].trim()) : defaultPort;
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      throw const PairingFormatException(
        'That does not look like an address. Use 10.0.1.7:3001.',
      );
    }
    return (host: host, port: port);
  }
}

class BackendException implements Exception {
  final String code;
  final String message;
  final int? statusCode;
  final dynamic details;

  const BackendException({
    required this.code,
    required this.message,
    this.statusCode,
    this.details,
  });

  int? get retryAfterSeconds {
    if (details is Map && details['retry_after_seconds'] is num) {
      return (details['retry_after_seconds'] as num).toInt();
    }
    return null;
  }

  String? get reason {
    if (details is Map && details['reason'] is String) {
      return details['reason'] as String;
    }
    return null;
  }

  bool get isDeviceRevoked =>
      code == 'DEVICE_REVOKED' ||
      reason == 'DEVICE_REVOKED' ||
      message.toLowerCase().contains('revoked') ||
      (statusCode == 401 && message.toLowerCase().contains('unknown device'));

  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}

class WifiRequiredException extends BackendException {
  const WifiRequiredException([
    String message = 'Waiting for restaurant WiFi',
  ]) : super(code: 'WIFI_REQUIRED', message: message);
}

class BackendUnreachableException extends BackendException {
  const BackendUnreachableException([
    String message = 'Cannot reach the branch backend. Check you are on the restaurant WiFi.',
  ]) : super(code: 'BACKEND_UNREACHABLE', message: message);
}

class PairingFormatException extends BackendException {
  const PairingFormatException(String message)
      : super(code: 'INVALID_PAIRING', message: message);
}
