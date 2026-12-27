import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../network/api_client.dart';
import '../network/socket_service.dart';

class SessionState {
  final bool loading;
  final String? bootstrapError;
  final String serverUrl;
  final bool setupRequired;
  final String lanHost;
  final int lanPort;
  final String appVersion;
  final bool socketConnected;
  final int pendingSyncCount;
  final String? token;
  final Map<String, dynamic>? user;
  final Map<String, dynamic>? branch;

  const SessionState({
    this.loading = true,
    this.bootstrapError,
    this.serverUrl = 'http://127.0.0.1:3001',
    this.setupRequired = false,
    this.lanHost = '127.0.0.1',
    this.lanPort = 3001,
    this.appVersion = '1.0.0',
    this.socketConnected = false,
    this.pendingSyncCount = 0,
    this.token,
    this.user,
    this.branch,
  });

  bool get isAuthenticated => token != null && user != null;
  String get role => (user?['role'] as String?) ?? '';
  String get fullName => (user?['full_name'] as String?) ?? (user?['fullName'] as String?) ?? 'Front desk';
  String get branchName => (branch?['name'] as String?) ?? 'CampBee RMS';
  String get branchCode => (branch?['code'] as String?) ?? '';
  String get branchSubtitle =>
      (branch?['header_line'] as String?)?.trim().isNotEmpty == true
          ? (branch!['header_line'] as String)
          : (branch?['restaurant_name'] as String?) ?? 'RESTAURANT POS';
  bool get isDeskOrAdmin => role == 'ADMIN' || role == 'RECEPTIONIST';

  SessionState copyWith({
    bool? loading,
    String? bootstrapError,
    bool clearError = false,
    String? serverUrl,
    bool? setupRequired,
    String? lanHost,
    int? lanPort,
    String? appVersion,
    bool? socketConnected,
    int? pendingSyncCount,
    String? token,
    bool clearAuth = false,
    Map<String, dynamic>? user,
    Map<String, dynamic>? branch,
  }) {
    return SessionState(
      loading: loading ?? this.loading,
      bootstrapError: clearError ? null : (bootstrapError ?? this.bootstrapError),
      serverUrl: serverUrl ?? this.serverUrl,
      setupRequired: setupRequired ?? this.setupRequired,
      lanHost: lanHost ?? this.lanHost,
      lanPort: lanPort ?? this.lanPort,
      appVersion: appVersion ?? this.appVersion,
      socketConnected: socketConnected ?? this.socketConnected,
      pendingSyncCount: pendingSyncCount ?? this.pendingSyncCount,
      token: clearAuth ? null : (token ?? this.token),
      user: clearAuth ? null : (user ?? this.user),
      branch: clearAuth ? null : (branch ?? this.branch),
    );
  }
}

final cliServerUrlProvider = Provider<String?>((ref) => null);
final apiClientProvider = Provider<ApiClient>((ref) => ApiClient());
final socketServiceProvider = Provider<SocketService>((ref) {
  final svc = SocketService();
  ref.onDispose(svc.dispose);
  return svc;
});

final sessionProvider = StateNotifierProvider<SessionController, SessionState>((ref) {
  return SessionController(
    ref.read(apiClientProvider),
    ref.read(socketServiceProvider),
    cliServerUrl: ref.read(cliServerUrlProvider),
  );
});

class SessionController extends StateNotifier<SessionState> {
  SessionController(this._api, this._socket, {this.cliServerUrl}) : super(const SessionState()) {
    _socket.connectionChanges.listen((connected) {
      state = state.copyWith(socketConnected: connected);
      if (connected) {
        refreshLanInfo();
      }
    });
    _socket.events.listen((evt) {
      if (evt.name == 'settings:changed') {
        refreshMe();
      }
    });
    _lanRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      refreshLanInfo();
    });
  }

  final ApiClient _api;
  final SocketService _socket;
  final String? cliServerUrl;
  Timer? _lanRefreshTimer;

  @override
  void dispose() {
    _lanRefreshTimer?.cancel();
    super.dispose();
  }

  static const _kServerUrlKey = 'campbee_server_url';
  static const _kTokenKey = 'campbee_auth_token';

  Future<void> bootstrap() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUrl = (cliServerUrl != null && cliServerUrl!.isNotEmpty)
          ? cliServerUrl!
          : (prefs.getString(_kServerUrlKey) ?? 'http://127.0.0.1:3001');
      final savedToken = prefs.getString(_kTokenKey);
      _api.setBaseUrl(savedUrl);

      final health = await _api.get('/health');
      if (!health.containsKey('setupRequired') || !health.containsKey('dbIntegrity')) {
        state = state.copyWith(
          loading: false,
          serverUrl: savedUrl,
          bootstrapError:
              'Another app or older backend is running at $savedUrl. Stop any old campee-backend / campee-service process and relaunch CampBee RMS.',
        );
        return;
      }
      final setupRequired = health['setupRequired'] == true;
      final lanHost = (health['lanHost'] as String?) ?? '127.0.0.1';
      final lanPort = (health['lanPort'] as int?) ?? 3001;
      final version = (health['version'] as String?) ?? '1.0.0';

      if (setupRequired) {
        _api.setToken(null);
        await prefs.remove(_kTokenKey);
        state = state.copyWith(
          loading: false,
          serverUrl: savedUrl,
          setupRequired: true,
          lanHost: lanHost,
          lanPort: lanPort,
          appVersion: version,
          clearAuth: true,
        );
        return;
      }

      if (savedToken != null && savedToken.isNotEmpty) {
        _api.setToken(savedToken);
        try {
          final me = await _api.get('/auth/me');
          final sync = await _api.get('/sync/status');
          _socket.connect(savedUrl, token: savedToken);
          state = state.copyWith(
            loading: false,
            serverUrl: savedUrl,
            setupRequired: false,
            lanHost: lanHost,
            lanPort: lanPort,
            appVersion: version,
            pendingSyncCount: (sync['pendingCount'] as int?) ?? 0,
            token: savedToken,
            user: me['user'] as Map<String, dynamic>?,
            branch: me['branch'] as Map<String, dynamic>?,
          );
          return;
        } catch (_) {
          _api.setToken(null);
          await prefs.remove(_kTokenKey);
        }
      }

      // Automatically unlock the local desk session without a login screen.
      final desk = await _api.post('/auth/desk', data: {});
      final deskToken = desk['token'];
      final deskUser = desk['user'];
      if (deskToken is! String || deskToken.isEmpty || deskUser is! Map) {
        throw Exception('Unexpected response while starting local desk session.');
      }
      await prefs.setString(_kTokenKey, deskToken);
      _api.setToken(deskToken);
      final me = await _api.get('/auth/me');
      final sync = await _api.get('/sync/status');
      _socket.connect(savedUrl, token: deskToken);
      state = state.copyWith(
        loading: false,
        serverUrl: savedUrl,
        setupRequired: false,
        lanHost: lanHost,
        lanPort: lanPort,
        appVersion: version,
        pendingSyncCount: (sync['pendingCount'] as int?) ?? 0,
        token: deskToken,
        user: Map<String, dynamic>.from(deskUser),
        branch: me['branch'] as Map<String, dynamic>?,
      );
    } catch (e) {
      state = state.copyWith(
        loading: false,
        bootstrapError: e.toString(),
      );
    }
  }

  Future<void> updateServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServerUrlKey, url.trim());
    await bootstrap();
  }

  Future<void> setAuthenticatedSession({
    required String token,
    required Map<String, dynamic> user,
    Map<String, dynamic>? branch,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTokenKey, token);
    _api.setToken(token);
    _socket.connect(state.serverUrl, token: token);

    Map<String, dynamic>? resolvedBranch = branch;
    if (resolvedBranch == null) {
      try {
        final me = await _api.get('/auth/me');
        resolvedBranch = me['branch'] as Map<String, dynamic>?;
      } catch (_) {}
    }

    state = state.copyWith(
      setupRequired: false,
      token: token,
      user: user,
      branch: resolvedBranch,
      clearError: true,
    );
  }

  Future<void> refreshLanInfo() async {
    if (state.loading || state.bootstrapError != null) return;
    try {
      final health = await _api.get('/health');
      final lanHost = (health['lanHost'] as String?) ?? state.lanHost;
      final lanPort = (health['lanPort'] as int?) ?? state.lanPort;
      if (lanHost != state.lanHost || lanPort != state.lanPort) {
        state = state.copyWith(lanHost: lanHost, lanPort: lanPort);
      }
    } catch (_) {}
  }

  Future<void> refreshMe() async {
    if (!state.isAuthenticated) return;
    try {
      final me = await _api.get('/auth/me');
      final sync = await _api.get('/sync/status');
      state = state.copyWith(
        user: me['user'] as Map<String, dynamic>?,
        branch: me['branch'] as Map<String, dynamic>?,
        pendingSyncCount: (sync['pendingCount'] as int?) ?? 0,
      );
    } catch (_) {}
  }
}
