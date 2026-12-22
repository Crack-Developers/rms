import 'dart:async';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:network_info_plus/network_info_plus.dart';
import '../config/backend_config.dart';

enum WifiTransportState {
  unknown,
  wifiConnected,
  mobileBlocked,
  disconnected,
}

class WifiStatus {
  final WifiTransportState transport;
  final String? wifiIp;
  final String? wifiName;

  const WifiStatus({
    required this.transport,
    this.wifiIp,
    this.wifiName,
  });

  bool get isWifiAllowed => transport == WifiTransportState.wifiConnected;
  bool get isBlocked => !isWifiAllowed;

  String get bannerText {
    switch (transport) {
      case WifiTransportState.wifiConnected:
        return wifiName != null && wifiName!.isNotEmpty
            ? 'Restaurant WiFi ($wifiName)'
            : 'Restaurant WiFi connected';
      case WifiTransportState.mobileBlocked:
        return 'Mobile data active — Waiting for restaurant WiFi';
      case WifiTransportState.disconnected:
      case WifiTransportState.unknown:
        return 'Waiting for restaurant WiFi';
    }
  }
}

class WifiGuard {
  WifiGuard({
    Connectivity? connectivity,
    NetworkInfo? networkInfo,
    bool bypassForTest = false,
  })  : _connectivity = connectivity ?? Connectivity(),
        _networkInfo = networkInfo ?? NetworkInfo(),
        _bypassForTest = bypassForTest;

  final Connectivity _connectivity;
  final NetworkInfo _networkInfo;
  final bool _bypassForTest;

  final _ctrl = StreamController<WifiStatus>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  WifiStatus _current = const WifiStatus(transport: WifiTransportState.unknown);

  Stream<WifiStatus> get stream => _ctrl.stream;
  WifiStatus get current => _current;
  bool get isWifiConnected => _bypassForTest || _current.isWifiAllowed;

  Future<WifiStatus> checkNow() async {
    if (_bypassForTest) {
      _current = const WifiStatus(
        transport: WifiTransportState.wifiConnected,
        wifiIp: '127.0.0.1',
        wifiName: 'Test-WiFi',
      );
      return _current;
    }

    try {
      final results = await _connectivity.checkConnectivity();
      return await _evaluate(results);
    } catch (_) {
      _current = const WifiStatus(transport: WifiTransportState.disconnected);
      return _current;
    }
  }

  void start() {
    if (_bypassForTest) return;
    _sub?.cancel();
    _sub = _connectivity.onConnectivityChanged.listen((results) async {
      final s = await _evaluate(results);
      _ctrl.add(s);
    });
    unawaited(checkNow().then((s) => _ctrl.add(s)));
  }

  Future<WifiStatus> _evaluate(List<ConnectivityResult> results) async {
    final hasWifi = results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet);
    final hasMobileOnly = results.contains(ConnectivityResult.mobile) && !hasWifi;

    if (hasWifi) {
      String? ip;
      String? ssid;
      try {
        ip = await _networkInfo.getWifiIP();
      } catch (_) {}
      try {
        ssid = await _networkInfo.getWifiName();
        if (ssid != null) ssid = ssid.replaceAll('"', '');
      } catch (_) {}

      _current = WifiStatus(
        transport: WifiTransportState.wifiConnected,
        wifiIp: ip,
        wifiName: ssid,
      );
      return _current;
    }

    if (hasMobileOnly) {
      _current = const WifiStatus(transport: WifiTransportState.mobileBlocked);
      return _current;
    }

    // Fallback during Android transition before ConnectivityResult.wifi fires: check wlan* only
    final wlanIp = await _findWlanLanIpv4();
    if (wlanIp != null) {
      _current = WifiStatus(
        transport: WifiTransportState.wifiConnected,
        wifiIp: wlanIp,
      );
      return _current;
    }

    _current = const WifiStatus(transport: WifiTransportState.disconnected);
    return _current;
  }

  Future<String?> _findWlanLanIpv4() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        final name = iface.name.toLowerCase();
        if (name.startsWith('wlan') || name.startsWith('wifi')) {
          for (final addr in iface.addresses) {
            if (_isPrivateLanIpv4(addr.address)) return addr.address;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  bool _isPrivateLanIpv4(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == null || b == null) return false;
    if (a == 10) return true;
    if (a == 192 && b == 168) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }

  void dispose() {
    _sub?.cancel();
    _ctrl.close();
  }
}

class DiscoveredBranchHost {
  final String host;
  final int port;
  final String branchId;
  final String branchName;

  const DiscoveredBranchHost({
    required this.host,
    required this.port,
    required this.branchId,
    required this.branchName,
  });
}

class ProbeResponse {
  final bool reachable;
  final bool isCampeeBackend;
  final BackendFlavor flavor;
  final List<Map<String, dynamic>> branches;

  const ProbeResponse({
    required this.reachable,
    required this.isCampeeBackend,
    this.flavor = BackendFlavor.rmsNode,
    this.branches = const [],
  });

  bool matchesBranch(String expectedBranchId) =>
      isCampeeBackend &&
      branches.any(
        (b) => b['id'] == expectedBranchId || b['code'] == expectedBranchId,
      );
}

class LanDiscoveryService {
  LanDiscoveryService({
    required WifiGuard wifiGuard,
    Dio? probeDio,
  })  : _wifiGuard = wifiGuard,
        _dio = probeDio ??
            Dio(
              BaseOptions(
                connectTimeout: BackendConfig.discoveryProbeTimeout,
                receiveTimeout: BackendConfig.discoveryProbeTimeout,
                sendTimeout: BackendConfig.discoveryProbeTimeout,
              ),
            );

  final WifiGuard _wifiGuard;
  final Dio _dio;

  Future<String?> detectLocalIpv4() async {
    final s = await _wifiGuard.checkNow();
    if (!s.isWifiAllowed) return null;
    if (s.wifiIp != null && _validLanIp(s.wifiIp!)) return s.wifiIp;

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      // Prefer Wi-Fi / LAN adapters over cellular or VPN tunnels
      final sorted = [...interfaces]..sort((a, b) {
          int score(String n) {
            final l = n.toLowerCase();
            if (l.startsWith('wlan') || l.startsWith('wifi')) return 0;
            if (l.startsWith('eth') || l.startsWith('en')) return 1;
            if (l.startsWith('rmnet') || l.startsWith('ccmni') || l.startsWith('tun') || l.startsWith('ppp')) return 9;
            return 5;
          }
          return score(a.name).compareTo(score(b.name));
        });

      for (final iface in sorted) {
        final lname = iface.name.toLowerCase();
        if (lname.startsWith('rmnet') || lname.startsWith('ccmni') || lname.startsWith('pdp')) {
          continue;
        }
        for (final addr in iface.addresses) {
          if (_validLanIp(addr.address)) return addr.address;
        }
      }
    } catch (_) {}
    return null;
  }

  bool _validLanIp(String ip) {
    final p = ip.split('.');
    return p.length == 4 && !ip.startsWith('127.') && !ip.startsWith('169.254.');
  }

  Future<ProbeResponse> probeHost(
    String host,
    int port, {
    Duration timeout = BackendConfig.healthTimeout,
  }) async {
    if (!_wifiGuard.isWifiConnected) {
      throw const WifiRequiredException();
    }
    try {
      final healthRes = await _dio.get<dynamic>(
        'http://$host:$port/health',
        options: Options(
          connectTimeout: timeout,
          receiveTimeout: timeout,
          sendTimeout: timeout,
        ),
      );
      final health = healthRes.data;
      if (health is! Map || (health['status'] != 'ok' && health['ok'] != true)) {
        return const ProbeResponse(reachable: true, isCampeeBackend: false);
      }

      final branchesRes = await _dio.get<dynamic>(
        'http://$host:$port/branches',
        options: Options(
          connectTimeout: timeout,
          receiveTimeout: timeout,
          sendTimeout: timeout,
        ),
      );
      final bData = branchesRes.data;
      if (bData is! Map || bData['branches'] is! List) {
        return const ProbeResponse(reachable: true, isCampeeBackend: false);
      }
      final list = (bData['branches'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final isRmsNode = health.containsKey('lanHost') ||
          health.containsKey('setupRequired') ||
          health['status'] == 'healthy';
      return ProbeResponse(
        reachable: true,
        isCampeeBackend: true,
        flavor: isRmsNode ? BackendFlavor.rmsNode : BackendFlavor.legacyExe,
        branches: list,
      );
    } catch (_) {
      return const ProbeResponse(reachable: false, isCampeeBackend: false);
    }
  }

  /// Probes [preferredPort] and, when different, [BackendConfig.defaultPort]
  /// concurrently so a LAN bridge on 3001 succeeds immediately without waiting
  /// for a blocked non-default port to time out.
  Future<({ProbeResponse probe, int port})?> probeHostForBranch(
    String host,
    int preferredPort, {
    required String expectedBranchId,
    Duration timeout = BackendConfig.healthTimeout,
  }) async {
    final ports = <int>[
      preferredPort,
      if (preferredPort != BackendConfig.defaultPort) BackendConfig.defaultPort,
    ];
    if (ports.length == 1) {
      final res = await probeHost(host, ports.first, timeout: timeout);
      return res.matchesBranch(expectedBranchId)
          ? (probe: res, port: ports.first)
          : null;
    }

    final completer = Completer<({ProbeResponse probe, int port})?>();
    var remaining = ports.length;
    for (final p in ports) {
      probeHost(host, p, timeout: timeout).then((res) {
        if (!completer.isCompleted && res.matchesBranch(expectedBranchId)) {
          completer.complete((probe: res, port: p));
        }
      }).catchError((_) {}).whenComplete(() {
        remaining--;
        if (remaining == 0 && !completer.isCompleted) {
          completer.complete(null);
        }
      });
    }
    return completer.future;
  }

  /// Builds deduplicated discovery candidate IPs across the phone's `/24` and,
  /// on `/12`/`/16` private LANs (`10.*` / `172.16-31.*`), across `lastKnownHost`'s
  /// `/24` and nearby third octets (`0..5`).
  static List<String> buildDiscoveryCandidates(
    String localIp, {
    String? lastKnownHost,
  }) {
    List<int>? parseOctets(String? ip) {
      if (ip == null) return null;
      final parts = ip.trim().split('.');
      if (parts.length != 4) return null;
      final nums = <int>[];
      for (final part in parts) {
        final n = int.tryParse(part);
        if (n == null || n < 0 || n > 255) return null;
        nums.add(n);
      }
      return nums;
    }

    final local = parseOctets(localIp);
    final last = parseOctets(lastKnownHost);
    final candidates = <String>{};

    void addHost(String ip) {
      if (ip != localIp) candidates.add(ip);
    }

    void addSlash24(int a, int b, int c) {
      if (c < 0 || c > 255) return;
      final p = '$a.$b.$c';
      for (var i = 1; i <= 254; i++) {
        addHost('$p.$i');
      }
    }

    if (last != null) {
      addHost('${last[0]}.${last[1]}.${last[2]}.${last[3]}');
    }
    if (local == null) return candidates.toList(growable: false);

    final a = local[0];
    final b = local[1];
    final c = local[2];
    addSlash24(a, b, c);

    if (last != null) {
      final sameSlash16 = last[0] == a && last[1] == b;
      final bothClass10 = a == 10 && last[0] == 10;
      final both172 = a == 172 &&
          b >= 16 &&
          b <= 31 &&
          last[0] == 172 &&
          last[1] >= 16 &&
          last[1] <= 31;
      if (sameSlash16 || bothClass10 || both172) {
        addSlash24(last[0], last[1], last[2]);
      }
    }

    final isWidePrivateLan = a == 10 || (a == 172 && b >= 16 && b <= 31);
    if (isWidePrivateLan) {
      for (final adj in [c - 1, c + 1, 0, 1, 2, 3, 4, 5]) {
        addSlash24(a, b, adj);
      }
    }

    return candidates.toList(growable: false);
  }

  Future<DiscoveredBranchHost?> verifyBranchOnHost(
    String host,
    int port,
    String expectedBranchId,
  ) async {
    final res = await probeHost(
      host,
      port,
      timeout: BackendConfig.discoveryProbeTimeout,
    );
    if (!res.matchesBranch(expectedBranchId)) return null;
    for (final b in res.branches) {
      if (b['id'] == expectedBranchId || b['code'] == expectedBranchId) {
        return DiscoveredBranchHost(
          host: host,
          port: port,
          branchId: (b['id'] as String?) ?? expectedBranchId,
          branchName: (b['name'] as String?) ?? 'Unnamed branch',
        );
      }
    }
    return null;
  }

  Future<DiscoveredBranchHost?> discoverBranchOnSubnet({
    required String expectedBranchId,
    required int port,
    String? lastKnownHost,
    void Function(int probed, int total)? onProgress,
  }) async {
    final localIp = await detectLocalIpv4();
    if (localIp == null) return null;

    final candidates = buildDiscoveryCandidates(
      localIp,
      lastKnownHost: lastKnownHost,
    );
    if (candidates.isEmpty) return null;

    final ports = <int>[
      BackendConfig.defaultPort,
      if (port != BackendConfig.defaultPort) port,
    ];
    final total = candidates.length * ports.length;
    var completed = 0;

    for (final targetPort in ports) {
      DiscoveredBranchHost? match;
      var index = 0;

      Future<void> worker() async {
        while (match == null) {
          if (!_wifiGuard.isWifiConnected) return;
          final cur = index++;
          if (cur >= candidates.length) return;
          final ip = candidates[cur];
          final found = await verifyBranchOnHost(ip, targetPort, expectedBranchId);
          completed++;
          onProgress?.call(completed, total);
          if (found != null) {
            match = found;
            return;
          }
        }
      }

      await Future.wait(
        List.generate(BackendConfig.discoveryConcurrency, (_) => worker()),
      );
      if (match != null) return match;
    }
    return null;
  }
}
