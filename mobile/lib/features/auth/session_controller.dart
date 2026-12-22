import 'dart:async';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/config/backend_config.dart';
import '../../core/network/backend_client.dart';
import '../../core/network/wifi_guard.dart';
import '../../core/providers.dart';
import '../../core/storage/secure_store.dart';
import 'data/auth_models.dart';
import 'data/auth_repository.dart';

enum SessionStatus {
  loading,
  waitingWifi,
  unpaired,
  connecting,
  discovering,
  offline,
  pairedSignedOut,
  authenticated,
}

class PrintBannerAlert {
  final String message;
  final bool isError;
  final DateTime at;

  const PrintBannerAlert({
    required this.message,
    required this.isError,
    required this.at,
  });
}

class SessionState {
  final SessionStatus status;
  final WifiStatus wifiStatus;
  final StoredPairing? pairing;
  final WaiterUser? user;
  final BranchInfo? branch;
  final bool socketConnected;
  final bool isReconnecting;
  final String statusMessage;
  final String? errorMessage;
  final int discoveryProbed;
  final int discoveryTotal;
  final PrintBannerAlert? printAlert;

  const SessionState({
    this.status = SessionStatus.loading,
    this.wifiStatus = const WifiStatus(transport: WifiTransportState.unknown),
    this.pairing,
    this.user,
    this.branch,
    this.socketConnected = false,
    this.isReconnecting = false,
    this.statusMessage = 'Connecting...',
    this.errorMessage,
    this.discoveryProbed = 0,
    this.discoveryTotal = 0,
    this.printAlert,
  });

  String get connectionLabel {
    if (!wifiStatus.isWifiAllowed) return 'Waiting for WiFi';
    if (status == SessionStatus.authenticated && socketConnected) return 'Connected';
    if (status == SessionStatus.authenticated && !socketConnected) {
      return isReconnecting ? 'Reconnecting' : 'Syncing';
    }
    if (status == SessionStatus.connecting || status == SessionStatus.discovering) {
      return 'Connecting';
    }
    return 'Offline';
  }

  SessionState copyWith({
    SessionStatus? status,
    WifiStatus? wifiStatus,
    StoredPairing? pairing,
    bool clearPairing = false,
    WaiterUser? user,
    bool clearUser = false,
    BranchInfo? branch,
    bool clearBranch = false,
    bool? socketConnected,
    bool? isReconnecting,
    String? statusMessage,
    String? errorMessage,
    bool clearError = false,
    int? discoveryProbed,
    int? discoveryTotal,
    PrintBannerAlert? printAlert,
    bool clearPrintAlert = false,
  }) {
    return SessionState(
      status: status ?? this.status,
      wifiStatus: wifiStatus ?? this.wifiStatus,
      pairing: clearPairing ? null : (pairing ?? this.pairing),
      user: clearUser ? null : (user ?? this.user),
      branch: clearBranch ? null : (branch ?? this.branch),
      socketConnected: socketConnected ?? this.socketConnected,
      isReconnecting: isReconnecting ?? this.isReconnecting,
      statusMessage: statusMessage ?? this.statusMessage,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      discoveryProbed: discoveryProbed ?? this.discoveryProbed,
      discoveryTotal: discoveryTotal ?? this.discoveryTotal,
      printAlert: clearPrintAlert ? null : (printAlert ?? this.printAlert),
    );
  }
}

class SessionController extends StateNotifier<SessionState> {
  SessionController({
    required this.ref,
    required WifiGuard wifiGuard,
    required SecurePairingStore store,
    required AuthRepository authRepo,
    required LanDiscoveryService discovery,
    required BackendClient client,
  })  : _wifiGuard = wifiGuard,
        _store = store,
        _authRepo = authRepo,
        _discovery = discovery,
        _client = client,
        super(const SessionState()) {
    _wifiSub = _wifiGuard.stream.listen(_onWifiChanged);
    _socketConnSub = _client.socketConnectionChanges.listen((connected) {
      state = state.copyWith(
        socketConnected: connected,
        isReconnecting: !connected && state.status == SessionStatus.authenticated,
      );
    });
    _socketEvtSub = _client.socketEvents.listen(_onSocketEvent);
    _client.setOnUnauthorized(() {
      if (state.status == SessionStatus.authenticated) {
        unawaited(maybeReconnectOnOpen());
      }
    });
  }

  final Ref ref;
  final WifiGuard _wifiGuard;
  final SecurePairingStore _store;
  final AuthRepository _authRepo;
  final LanDiscoveryService _discovery;
  final BackendClient _client;

  StreamSubscription<WifiStatus>? _wifiSub;
  StreamSubscription<bool>? _socketConnSub;
  StreamSubscription<SocketRealtimeEvent>? _socketEvtSub;
  bool _signedOutForPin = false;
  bool _busyConnecting = false;

  Future<void> bootstrap() async {
    state = state.copyWith(
      status: SessionStatus.loading,
      statusMessage: 'Checking restaurant WiFi & pairing...',
      clearError: true,
    );

    final wifi = await _wifiGuard.checkNow();
    final pairing = await _store.read();
    state = state.copyWith(wifiStatus: wifi, pairing: pairing);

    if (!wifi.isWifiAllowed) {
      state = state.copyWith(
        status: SessionStatus.waitingWifi,
        statusMessage: wifi.bannerText,
      );
      return;
    }

    if (pairing == null) {
      state = state.copyWith(
        status: SessionStatus.unpaired,
        statusMessage: 'Scan pairing code',
      );
      return;
    }

    await _connectUsingPairing(pairing);
  }

  Future<void> _onWifiChanged(WifiStatus wifi) async {
    final prevAllowed = state.wifiStatus.isWifiAllowed;
    state = state.copyWith(wifiStatus: wifi);

    if (!wifi.isWifiAllowed) {
      _client.disconnectSocket();
      if (state.status != SessionStatus.unpaired &&
          state.status != SessionStatus.loading) {
        state = state.copyWith(
          status: SessionStatus.waitingWifi,
          socketConnected: false,
          statusMessage: wifi.bannerText,
        );
      }
      return;
    }

    if (!prevAllowed && wifi.isWifiAllowed) {
      await bootstrap();
    }
  }

  Future<void> _onSocketEvent(SocketRealtimeEvent evt) async {
    if (evt.name == 'auth:revoked') {
      await handleDeviceRevoked(
        'This phone was removed from the branch. Ask a receptionist to pair it again.',
      );
      return;
    }
    if (evt.name == 'kot:print_result' && evt.payload is Map) {
      final map = Map<String, dynamic>.from(evt.payload as Map);
      final ps = (map['print_status'] ?? map['status'] ?? '').toString().toUpperCase();
      final kotNum = (map['kot_number'] ?? '').toString();
      if (ps == 'FAILED' || ps == 'REPRINT_NEEDED') {
        state = state.copyWith(
          printAlert: PrintBannerAlert(
            message:
                '${kotNum.isNotEmpty ? kotNum : 'KOT'} recorded, but it did not print. Tell the kitchen directly and ask the desk to reprint.',
            isError: true,
            at: DateTime.now(),
          ),
        );
      }
    }
  }

  Future<void> _connectUsingPairing(StoredPairing pairing) async {
    if (_busyConnecting) return;
    _busyConnecting = true;
    try {
      final wifi = await _wifiGuard.checkNow();
      state = state.copyWith(wifiStatus: wifi);
      if (!wifi.isWifiAllowed) {
        state = state.copyWith(
          status: SessionStatus.waitingWifi,
          statusMessage: wifi.bannerText,
        );
        return;
      }

      var active = pairing;
      state = state.copyWith(
        status: SessionStatus.connecting,
        statusMessage: 'Connecting to ${active.host}:${active.port}...',
        clearError: true,
      );

      final direct = await _discovery.probeHostForBranch(
        active.host,
        active.port,
        expectedBranchId: active.branchId,
      );

      if (direct == null) {
        state = state.copyWith(
          status: SessionStatus.discovering,
          statusMessage: 'Searching restaurant WiFi for ${active.branchName}...',
          discoveryProbed: 0,
          discoveryTotal: 254,
        );

        final found = await _discovery.discoverBranchOnSubnet(
          expectedBranchId: active.branchId,
          port: active.port,
          lastKnownHost: active.host,
          onProgress: (probed, total) {
            if (!mounted) return;
            state = state.copyWith(
              discoveryProbed: probed,
              discoveryTotal: total,
              statusMessage: 'Scanning restaurant WiFi ($probed/$total)...',
            );
          },
        );

        if (found == null) {
          state = state.copyWith(
            status: SessionStatus.offline,
            errorMessage:
                'Cannot reach the branch backend. Check you are on the restaurant WiFi.',
          );
          return;
        }

        final reProbe = await _discovery.probeHost(
          found.host,
          found.port,
          timeout: BackendConfig.healthTimeout,
        );
        active = active.copyWith(
          host: found.host,
          port: found.port,
          branchId: found.branchId,
          branchName: found.branchName,
          flavor: reProbe.flavor,
        );
        await _store.save(active);
      } else {
        active = active.copyWith(
          port: direct.port,
          flavor: direct.probe.flavor,
        );
      }

      _client.setBaseUrl(active.baseUrl);
      _client.setFlavor(active.flavor);
      state = state.copyWith(pairing: active);

      if (!_signedOutForPin && active.hasDevicePairing) {
        final res = await _authRepo.loginWithDevice(
          active.deviceToken!,
          flavor: active.flavor,
          deviceId: active.deviceId,
        );
        final branch = res.branch ??
            BranchInfo(id: active.branchId, code: '', name: active.branchName);
        final updated = active.copyWith(
          branchId: branch.id.isNotEmpty ? branch.id : active.branchId,
          branchName: branch.name,
          sessionToken: res.token,
          userId: res.user.id,
          username: res.user.username,
          waiterName: res.user.fullName,
        );
        await _store.save(updated);
        _client.connectSocket(
          baseUrl: updated.baseUrl,
          flavor: updated.flavor,
          deviceToken: updated.deviceToken,
          jwtToken: res.token,
        );
        state = state.copyWith(
          status: SessionStatus.authenticated,
          pairing: updated,
          user: res.user,
          branch: branch,
          clearError: true,
        );
        return;
      }

      // If signed out for PIN or connected via address without QR pairing, try stored JWT else go to PIN LoginScreen
      if (!_signedOutForPin && (active.sessionToken?.isNotEmpty ?? false)) {
        try {
          _client.setSessionToken(active.sessionToken);
          final me = await _authRepo.fetchMe();
          _client.connectSocket(
            baseUrl: active.baseUrl,
            flavor: active.flavor,
            jwtToken: active.sessionToken,
          );
          state = state.copyWith(
            status: SessionStatus.authenticated,
            pairing: active,
            user: me.user,
            branch: me.branch ??
                BranchInfo(id: active.branchId, code: '', name: active.branchName),
            clearError: true,
          );
          return;
        } catch (_) {
          _client.setSessionToken(null);
        }
      }

      state = state.copyWith(
        status: SessionStatus.pairedSignedOut,
        pairing: active,
        branch: BranchInfo(
          id: active.branchId,
          code: '',
          name: active.branchName,
        ),
        clearError: true,
      );
    } on BackendException catch (e) {
      if (e.isDeviceRevoked) {
        await handleDeviceRevoked(
          'This phone was removed from the branch. Ask a receptionist to pair it again.',
        );
      } else {
        state = state.copyWith(
          status: SessionStatus.offline,
          errorMessage: e.message,
        );
      }
    } catch (e) {
      state = state.copyWith(
        status: SessionStatus.offline,
        errorMessage: 'Connection failed: $e',
      );
    } finally {
      _busyConnecting = false;
    }
  }

  Future<void> completeQrPairing(PairingPayload payload) async {
    final wifi = await _wifiGuard.checkNow();
    state = state.copyWith(wifiStatus: wifi);
    if (!wifi.isWifiAllowed) {
      throw WifiRequiredException(wifi.bannerText);
    }

    _signedOutForPin = false;
    var activePayload = payload;

    state = state.copyWith(
      status: SessionStatus.connecting,
      statusMessage: activePayload.host.isNotEmpty
          ? 'Connecting to ${activePayload.branchName} (${activePayload.host}:${activePayload.port})...'
          : 'Finding ${activePayload.branchName} POS on restaurant WiFi...',
      clearError: true,
    );

    try {
      var hostReachable = false;
      var detectedFlavor = activePayload.flavor;
      if (activePayload.host.isNotEmpty) {
        final direct = await _discovery.probeHostForBranch(
          activePayload.host,
          activePayload.port,
          expectedBranchId: activePayload.branchId,
          timeout: BackendConfig.healthTimeout,
        );
        if (direct != null) {
          hostReachable = true;
          detectedFlavor = direct.probe.flavor;
          activePayload = activePayload.copyWith(
            port: direct.port,
            flavor: detectedFlavor,
          );
        }
      }

      if (!hostReachable) {
        state = state.copyWith(
          status: SessionStatus.discovering,
          statusMessage:
              'Finding ${activePayload.branchName} POS on restaurant WiFi...',
          discoveryProbed: 0,
          discoveryTotal: 253,
        );

        final discovered = await _discovery.discoverBranchOnSubnet(
          expectedBranchId: activePayload.branchId,
          port: activePayload.port,
          lastKnownHost: activePayload.host.isNotEmpty ? activePayload.host : null,
          onProgress: (probed, total) {
            if (!mounted) return;
            state = state.copyWith(
              discoveryProbed: probed,
              discoveryTotal: total,
              statusMessage:
                  'Finding ${activePayload.branchName} POS on WiFi ($probed/$total)...',
            );
          },
        );

        if (discovered == null) {
          throw const BackendUnreachableException(
            'Could not find the desktop POS on this WiFi network. Make sure your phone and the POS computer are on the same restaurant WiFi.',
          );
        }

        final reProbe = await _discovery.probeHost(
          discovered.host,
          discovered.port,
          timeout: BackendConfig.healthTimeout,
        );
        detectedFlavor = reProbe.flavor;
        activePayload = activePayload.copyWith(
          host: discovered.host,
          port: discovered.port,
          branchId: discovered.branchId,
          flavor: detectedFlavor,
        );
      } else {
        activePayload = activePayload.copyWith(flavor: detectedFlavor);
      }

      state = state.copyWith(
        status: SessionStatus.connecting,
        statusMessage: 'Pairing device with ${activePayload.branchName}...',
      );

      final identity = await _resolveDeviceIdentity();
      final session = await _authRepo.pairAndAuthenticate(
        payload: activePayload,
        deviceName: identity.name,
        fingerprint: identity.fingerprint,
      );

      final branch = session.branch ??
          BranchInfo(
            id: activePayload.branchId,
            code: '',
            name: activePayload.branchName,
          );
      final stored = StoredPairing(
        host: activePayload.host,
        port: activePayload.port,
        branchId: branch.id.isNotEmpty ? branch.id : activePayload.branchId,
        branchName:
            branch.name.isNotEmpty ? branch.name : activePayload.branchName,
        flavor: activePayload.flavor,
        deviceId: session.deviceId,
        deviceToken: session.deviceToken,
        sessionToken: session.token,
        userId: session.user.id,
        username: session.user.username,
        waiterName: session.user.fullName,
      );
      await _store.save(stored);

      _client.connectSocket(
        baseUrl: stored.baseUrl,
        flavor: stored.flavor,
        deviceToken: stored.deviceToken,
        jwtToken: session.token,
      );

      state = state.copyWith(
        status: SessionStatus.authenticated,
        pairing: stored,
        user: session.user,
        branch: branch,
        socketConnected: _client.isSocketConnected,
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(
        status: SessionStatus.unpaired,
        errorMessage: e.toString(),
      );
      rethrow;
    }
  }

  Future<List<BranchInfo>> testAddressConnection(String rawAddress) async {
    final wifi = await _wifiGuard.checkNow();
    state = state.copyWith(wifiStatus: wifi);
    if (!wifi.isWifiAllowed) {
      throw WifiRequiredException(wifi.bannerText);
    }

    final parsed = BackendConfig.parseHostPort(rawAddress);
    final probe = await _discovery.probeHost(
      parsed.host,
      parsed.port,
      timeout: const Duration(seconds: 3),
    );
    if (!probe.reachable) {
      throw BackendUnreachableException(
        'No Campee backend answered at ${parsed.host}:${parsed.port}. Check the address, and that you are on the restaurant WiFi.',
      );
    }
    if (!probe.isCampeeBackend) {
      throw const BackendException(
        code: 'NOT_CAMPEE',
        message: 'Something answered, but it is not a Campee backend.',
      );
    }
    if (probe.branches.isEmpty) {
      throw const BackendException(
        code: 'NO_BRANCHES',
        message:
            'That backend is running but has no branches yet. Finish setting it up on the POS computer first.',
      );
    }
    return probe.branches.map(BranchInfo.fromJson).toList();
  }

  Future<void> useAddressWithoutPairing({
    required String rawAddress,
    required BranchInfo branch,
  }) async {
    final parsed = BackendConfig.parseHostPort(rawAddress);
    final stored = StoredPairing(
      host: parsed.host,
      port: parsed.port,
      branchId: branch.id,
      branchName: branch.name,
    );
    _signedOutForPin = true;
    await _store.save(stored);
    _client.setBaseUrl(stored.baseUrl);
    _client.setSessionToken(null);

    state = state.copyWith(
      status: SessionStatus.pairedSignedOut,
      pairing: stored,
      branch: branch,
      clearUser: true,
      clearError: true,
    );
  }

  Future<void> loginWithPin({
    required String username,
    required String pin,
  }) async {
    final pairing = state.pairing;
    if (pairing == null) {
      state = state.copyWith(status: SessionStatus.unpaired);
      return;
    }

    final res = await _authRepo.loginWithPin(
      branchId: pairing.branchId,
      username: username,
      pin: pin,
      flavor: pairing.flavor,
    );
    _signedOutForPin = false;

    final branch = res.branch ??
        BranchInfo(id: pairing.branchId, code: '', name: pairing.branchName);
    final updated = pairing.copyWith(
      branchName: branch.name,
      sessionToken: res.token,
      userId: res.user.id,
      username: res.user.username,
      waiterName: res.user.fullName,
    );
    await _store.save(updated);

    _client.connectSocket(
      baseUrl: updated.baseUrl,
      flavor: updated.flavor,
      deviceToken: updated.hasDevicePairing ? updated.deviceToken : null,
      jwtToken: res.token,
    );

    state = state.copyWith(
      status: SessionStatus.authenticated,
      pairing: updated,
      user: res.user,
      branch: branch,
      clearError: true,
    );
  }

  Future<void> signOut() async {
    _signedOutForPin = true;
    _client.disconnectSocket();
    await _authRepo.logout();

    final cur = state.pairing;
    if (cur == null) {
      state = state.copyWith(status: SessionStatus.unpaired, clearUser: true);
      return;
    }
    final kept = cur.copyWith(clearSession: true);
    await _store.save(kept);
    state = state.copyWith(
      status: SessionStatus.pairedSignedOut,
      pairing: kept,
      clearUser: true,
      socketConnected: false,
    );
  }

  Future<void> unpair() async {
    await handleDeviceRevoked(null);
  }

  Future<void> handleDeviceRevoked(String? reason) async {
    _signedOutForPin = false;
    _client.disconnectSocket();
    _client.setSessionToken(null);
    await _store.clearAll();
    await ref.read(localCacheStoreProvider).clear();

    state = SessionState(
      status: SessionStatus.unpaired,
      wifiStatus: state.wifiStatus,
      statusMessage: 'Scan pairing code',
      errorMessage: reason,
    );
  }

  Future<void> maybeReconnectOnOpen() async {
    final wifi = await _wifiGuard.checkNow();
    state = state.copyWith(wifiStatus: wifi);
    if (!wifi.isWifiAllowed) {
      _client.disconnectSocket();
      if (state.status != SessionStatus.unpaired) {
        state = state.copyWith(status: SessionStatus.waitingWifi);
      }
      return;
    }
    final cur = state.pairing ?? await _store.read();
    if (cur != null && state.status == SessionStatus.authenticated && !_client.isSocketConnected) {
      _client.setFlavor(cur.flavor);
      _client.connectSocket(
        baseUrl: cur.baseUrl,
        flavor: cur.flavor,
        deviceToken: cur.hasDevicePairing ? cur.deviceToken : null,
        jwtToken: cur.sessionToken,
      );
    } else if (cur != null &&
        (state.status == SessionStatus.offline || state.status == SessionStatus.waitingWifi)) {
      await _connectUsingPairing(cur);
    }
  }

  Future<void> updateBackendAddress(String rawAddress) async {
    final cur = state.pairing;
    if (cur == null) return;
    final parsed = BackendConfig.parseHostPort(rawAddress);
    final updated = cur.copyWith(host: parsed.host, port: parsed.port);
    await _store.save(updated);
    await _connectUsingPairing(updated);
  }

  void clearPrintAlert() {
    state = state.copyWith(clearPrintAlert: true);
  }

  Future<({String name, String fingerprint})> _resolveDeviceIdentity() async {
    final plugin = DeviceInfoPlugin();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final info = await plugin.androidInfo;
        final label = '${info.manufacturer} ${info.model}'.trim();
        final fp = '${info.id}-${info.hardware}-${info.model}';
        return (
          name: label.isEmpty ? 'Android Waiter' : label,
          fingerprint: fp,
        );
      } catch (_) {}
    }
    return (name: 'Campee Waiter', fingerprint: 'campee-waiter-android');
  }

  @override
  void dispose() {
    _wifiSub?.cancel();
    _socketConnSub?.cancel();
    _socketEvtSub?.cancel();
    super.dispose();
  }
}

final sessionControllerProvider =
    StateNotifierProvider<SessionController, SessionState>((ref) {
  return SessionController(
    ref: ref,
    wifiGuard: ref.watch(wifiGuardProvider),
    store: ref.watch(pairingStoreProvider),
    authRepo: ref.watch(authRepositoryProvider),
    discovery: ref.watch(lanDiscoveryProvider),
    client: ref.watch(backendClientProvider),
  );
});
