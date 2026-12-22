import 'dart:async';
import 'package:dio/dio.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import '../config/backend_config.dart';
import 'wifi_guard.dart';

class SocketRealtimeEvent {
  final String name;
  final dynamic payload;
  const SocketRealtimeEvent(this.name, this.payload);
}

class BackendClient {
  BackendClient({
    required WifiGuard wifiGuard,
    Dio? dio,
    void Function()? onUnauthorized,
  })  : _wifiGuard = wifiGuard,
        _onUnauthorized = onUnauthorized,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: BackendConfig.connectTimeout,
                receiveTimeout: BackendConfig.receiveTimeout,
                headers: {'Content-Type': 'application/json'},
              ),
            ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (!_wifiGuard.isWifiConnected) {
            final status = await _wifiGuard.checkNow();
            if (!status.isWifiAllowed) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                  error: WifiRequiredException(status.bannerText),
                ),
              );
              return;
            }
          }
          if (_sessionToken != null && _sessionToken!.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $_sessionToken';
          }
          handler.next(options);
        },
        onError: (err, handler) {
          if (err.response?.statusCode == 401) {
            _onUnauthorized?.call();
          }
          handler.next(err);
        },
      ),
    );
  }

  final WifiGuard _wifiGuard;
  void Function()? _onUnauthorized;
  final Dio _dio;
  String? _sessionToken;
  BackendFlavor _flavor = BackendFlavor.rmsNode;

  BackendFlavor get flavor => _flavor;
  void setFlavor(BackendFlavor f) => _flavor = f;

  // Socket.IO state
  io.Socket? _socket;
  final _socketEventCtrl = StreamController<SocketRealtimeEvent>.broadcast();
  final _socketConnCtrl = StreamController<bool>.broadcast();
  bool _socketConnected = false;
  bool _socketAuthed = false;
  String? _activeNamespaceUrl;
  String? _activeSocketTokenKey;

  static const List<String> _branchEvents = [
    'heartbeat',
    'auth:revoked',
    'table:status_changed',
    'order:created',
    'order:updated',
    'kot:fired',
    'kot:print_result',
    'stock:changed',
    'menu:changed',
    'layout:changed',
    'bill:generated',
    'bill:marked_paid',
    'bill:settled',
    'bill:voided',
    'bill:refunded',
    'bill:discarded',
    'settings:changed',
    'reservation:changed',
    'reservation:auto_released',
  ];

  String get baseUrl => _dio.options.baseUrl;
  String? get sessionToken => _sessionToken;
  Stream<SocketRealtimeEvent> get socketEvents => _socketEventCtrl.stream;
  Stream<bool> get socketConnectionChanges => _socketConnCtrl.stream;
  bool get isSocketConnected => _socketConnected && _socketAuthed;

  void setOnUnauthorized(void Function()? cb) => _onUnauthorized = cb;

  void setBaseUrl(String url) {
    _dio.options.baseUrl = url.replaceAll(RegExp(r'/+$'), '');
  }

  void setSessionToken(String? token) {
    _sessionToken = token;
  }

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? query,
    Duration? timeout,
  }) async {
    try {
      final res = await _dio.get<dynamic>(
        path,
        queryParameters: query,
        options: timeout != null
            ? Options(receiveTimeout: timeout, sendTimeout: timeout)
            : null,
      );
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, dynamic>? data,
  }) async {
    try {
      final res = await _dio.post<dynamic>(path, data: data ?? const {});
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> patch(
    String path, {
    Map<String, dynamic>? data,
  }) async {
    try {
      final res = await _dio.patch<dynamic>(path, data: data ?? const {});
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> delete(String path) async {
    try {
      final res = await _dio.delete<dynamic>(path);
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  void connectSocket({
    required String baseUrl,
    BackendFlavor flavor = BackendFlavor.rmsNode,
    String? deviceToken,
    String? jwtToken,
  }) {
    final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final namespaceUrl = flavor == BackendFlavor.legacyExe
        ? '$cleanBase${BackendConfig.socketNamespace}'
        : cleanBase;
    final tokenKey = '${flavor.name}|${deviceToken ?? ''}|${jwtToken ?? ''}';

    if (_socket != null &&
        _activeNamespaceUrl == namespaceUrl &&
        _activeSocketTokenKey == tokenKey) {
      if (!_socket!.connected) {
        _socket!.connect();
      }
      return;
    }

    disconnectSocket();
    _activeNamespaceUrl = namespaceUrl;
    _activeSocketTokenKey = tokenKey;

    final builder = io.OptionBuilder()
        .setTransports(['websocket'])
        .disableAutoConnect()
        .enableReconnection()
        .setReconnectionAttempts(999999)
        .setReconnectionDelay(1500)
        .setReconnectionDelayMax(6000);

    final effectiveJwt = jwtToken ?? _sessionToken ?? deviceToken ?? '';
    if (flavor == BackendFlavor.rmsNode && effectiveJwt.isNotEmpty) {
      builder.setAuth({'token': effectiveJwt});
      builder.setExtraHeaders({'Authorization': 'Bearer $effectiveJwt'});
    }

    final socket = io.io(namespaceUrl, builder.build());

    socket.onConnect((_) {
      _socketConnected = true;
      if (flavor == BackendFlavor.rmsNode) {
        _socketAuthed = true;
        _socketConnCtrl.add(true);
        return;
      }

      final useDeviceAuth = deviceToken != null && deviceToken.isNotEmpty;
      final authEvent = useDeviceAuth ? 'auth:device' : 'auth:token';
      final payload = useDeviceAuth
          ? {'device_token': deviceToken}
          : {'token': jwtToken ?? _sessionToken ?? ''};

      socket.emitWithAck(
        authEvent,
        payload,
        ack: (dynamic response) {
          if (response is Map && response['error'] != null) {
            _socketAuthed = false;
            _socketConnCtrl.add(false);
            final err = response['error'];
            if (err is Map &&
                (err['code'] == 'UNAUTHORIZED' ||
                    (err['message']?.toString().toLowerCase().contains('revoked') ??
                        false))) {
              _socketEventCtrl.add(SocketRealtimeEvent('auth:revoked', err));
            }
          } else {
            _socketAuthed = true;
            _socketConnCtrl.add(true);
          }
        },
      );
    });

    socket.onDisconnect((_) {
      _socketConnected = false;
      _socketAuthed = false;
      _socketConnCtrl.add(false);
    });

    socket.onConnectError((_) {
      _socketConnected = false;
      _socketAuthed = false;
      _socketConnCtrl.add(false);
    });

    for (final evt in _branchEvents) {
      socket.on(evt, (data) {
        _socketEventCtrl.add(SocketRealtimeEvent(evt, data));
      });
    }

    socket.connect();
    _socket = socket;
  }

  void disconnectSocket() {
    if (_socket != null) {
      _socket!.clearListeners();
      _socket!.dispose();
      _socket = null;
    }
    _activeNamespaceUrl = null;
    _activeSocketTokenKey = null;
    if (_socketConnected || _socketAuthed) {
      _socketConnected = false;
      _socketAuthed = false;
      _socketConnCtrl.add(false);
    }
  }

  void dispose() {
    disconnectSocket();
    _socketEventCtrl.close();
    _socketConnCtrl.close();
  }

  Map<String, dynamic> _normalize(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return {'data': data};
  }

  BackendException _mapError(DioException e) {
    if (e.error is BackendException) {
      return e.error as BackendException;
    }
    final data = e.response?.data;
    if (data is Map) {
      final errObj = data['error'];
      if (errObj is Map) {
        return BackendException(
          statusCode: e.response?.statusCode,
          code: (errObj['code'] as String?) ?? 'API_ERROR',
          message: (errObj['message'] as String?) ?? e.message ?? 'That did not work.',
          details: errObj['details'],
        );
      }
      if (data['message'] is String) {
        return BackendException(
          statusCode: e.response?.statusCode,
          code: (data['error'] as String?) ?? 'API_ERROR',
          message: data['message'] as String,
          details: data['details'],
        );
      }
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError) {
      return const BackendUnreachableException();
    }
    return BackendException(
      statusCode: e.response?.statusCode,
      code: 'NETWORK_ERROR',
      message: e.message ?? 'Something went wrong.',
    );
  }
}
