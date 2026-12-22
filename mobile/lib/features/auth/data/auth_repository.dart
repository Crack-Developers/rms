import '../../../core/config/backend_config.dart';
import '../../../core/network/backend_client.dart';
import 'auth_models.dart';

class AuthRepository {
  AuthRepository(this._client);

  final BackendClient _client;

  Future<Map<String, dynamic>> health() => _client.get('/health');

  Future<List<BranchInfo>> fetchBranches() async {
    final res = await _client.get('/branches');
    final list = res['branches'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => BranchInfo.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AuthSessionResult> pairAndAuthenticate({
    required PairingPayload payload,
    required String deviceName,
    required String fingerprint,
  }) async {
    _client.setBaseUrl(payload.baseUrl);
    if (payload.flavor == BackendFlavor.rmsNode) {
      final res = await _client.post('/auth/pair', data: {
        'token': payload.pairToken,
        'deviceName': deviceName,
        'deviceFingerprint': fingerprint,
      });
      final token = res['token'] as String;
      _client.setSessionToken(token);
      final dev = res['device'] is Map
          ? Map<String, dynamic>.from(res['device'] as Map)
          : const <String, dynamic>{};
      final user = WaiterUser.fromJson(Map<String, dynamic>.from(res['user'] as Map));
      final branch = res['branch'] is Map
          ? BranchInfo.fromJson(Map<String, dynamic>.from(res['branch'] as Map))
          : null;
      return AuthSessionResult(
        token: token,
        deviceToken: token,
        deviceId: dev['id'] as String?,
        expiresAt: '',
        user: user,
        branch: branch,
      );
    }

    // Legacy EXE format: /auth/pair returns device_token + device_id -> /auth/device exchanges for JWT
    final pairRes = await _client.post('/auth/pair', data: {
      'pair_token': payload.pairToken,
      'user_id': payload.userId,
      'device_name': deviceName,
      'device_fingerprint': fingerprint,
    });
    final deviceToken = pairRes['device_token'] as String;
    final deviceId = pairRes['device_id'] as String;
    final session = await loginWithDevice(
      deviceToken,
      flavor: BackendFlavor.legacyExe,
      deviceId: deviceId,
    );
    return session;
  }

  Future<AuthSessionResult> loginWithDevice(
    String deviceToken, {
    BackendFlavor flavor = BackendFlavor.rmsNode,
    String? deviceId,
  }) async {
    if (flavor == BackendFlavor.rmsNode) {
      _client.setSessionToken(deviceToken);
      final me = await fetchMe();
      return AuthSessionResult(
        token: deviceToken,
        deviceToken: deviceToken,
        deviceId: deviceId,
        expiresAt: '',
        user: me.user,
        branch: me.branch,
      );
    }

    final res = await _client.post('/auth/device', data: {
      'device_token': deviceToken,
    });
    final token = res['token'] as String;
    _client.setSessionToken(token);
    return AuthSessionResult(
      token: token,
      deviceToken: deviceToken,
      deviceId: deviceId,
      expiresAt: (res['expires_at'] as String?) ?? '',
      user: WaiterUser.fromJson(Map<String, dynamic>.from(res['user'] as Map)),
      branch: res['branch'] is Map
          ? BranchInfo.fromJson(Map<String, dynamic>.from(res['branch'] as Map))
          : null,
    );
  }

  Future<AuthSessionResult> loginWithPin({
    required String branchId,
    required String username,
    required String pin,
    BackendFlavor flavor = BackendFlavor.rmsNode,
  }) async {
    final res = await _client.post(
      '/auth/login/pin',
      data: flavor == BackendFlavor.rmsNode
          ? {
              'identifier': username.trim(),
              'pin': pin.trim(),
              'branchId': branchId,
            }
          : {
              'branch_id': branchId,
              'username': username.trim(),
              'pin': pin.trim(),
            },
    );
    final token = res['token'] as String;
    _client.setSessionToken(token);
    final user = WaiterUser.fromJson(Map<String, dynamic>.from(res['user'] as Map));
    BranchInfo? branch = res['branch'] is Map
        ? BranchInfo.fromJson(Map<String, dynamic>.from(res['branch'] as Map))
        : null;
    if (branch == null) {
      try {
        final me = await fetchMe();
        branch = me.branch;
      } catch (_) {}
    }
    return AuthSessionResult(
      token: token,
      deviceToken: '',
      expiresAt: (res['expires_at'] as String?) ?? '',
      user: user,
      branch: branch,
    );
  }

  Future<({WaiterUser user, BranchInfo? branch})> fetchMe() async {
    final res = await _client.get('/auth/me');
    return (
      user: WaiterUser.fromJson(Map<String, dynamic>.from(res['user'] as Map)),
      branch: res['branch'] is Map
          ? BranchInfo.fromJson(Map<String, dynamic>.from(res['branch'] as Map))
          : null,
    );
  }

  Future<void> logout() async {
    try {
      await _client.post('/auth/logout');
    } catch (_) {}
    _client.setSessionToken(null);
  }
}
