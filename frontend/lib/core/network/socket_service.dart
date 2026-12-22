import 'dart:async';
import 'package:socket_io_client/socket_io_client.dart' as io;

class RealtimeEvent {
  final String name;
  final dynamic payload;
  RealtimeEvent(this.name, this.payload);
}

class SocketService {
  io.Socket? _socket;
  final _eventController = StreamController<RealtimeEvent>.broadcast();
  final _connectionController = StreamController<bool>.broadcast();
  bool _isConnected = false;

  Stream<RealtimeEvent> get events => _eventController.stream;
  Stream<bool> get connectionChanges => _connectionController.stream;
  bool get isConnected => _isConnected;

  static const List<String> _knownEvents = [
    'table:status_changed',
    'layout:changed',
    'order:created',
    'order:updated',
    'order:changed',
    'kot:fired',
    'kot:print_result',
    'printer:changed',
    'bill:generated',
    'bill:discarded',
    'bill:marked_paid',
    'bill:settled',
    'bill:voided',
    'bill:refunded',
    'menu:changed',
    'stock:changed',
    'inventory:changed',
    'reservation:changed',
    'reservation:auto_released',
    'settings:changed',
    'trading:changed',
    'staff:changed',
    'auth:revoked',
  ];

  void connect(String baseUrl, {String? token}) {
    disconnect();
    final socket = io.io(
      baseUrl,
      io.OptionBuilder()
          .setTransports(['websocket'])
          .disableAutoConnect()
          .setAuth(token != null ? {'token': token} : {})
          .build(),
    );

    socket.onConnect((_) {
      _isConnected = true;
      _connectionController.add(true);
    });
    socket.onDisconnect((_) {
      _isConnected = false;
      _connectionController.add(false);
    });
    socket.onConnectError((_) {
      _isConnected = false;
      _connectionController.add(false);
    });

    for (final evt in _knownEvents) {
      socket.on(evt, (data) {
        _eventController.add(RealtimeEvent(evt, data));
      });
    }

    socket.connect();
    _socket = socket;
  }

  void disconnect() {
    _socket?.dispose();
    _socket = null;
    if (_isConnected) {
      _isConnected = false;
      _connectionController.add(false);
    }
  }

  void dispose() {
    disconnect();
    _eventController.close();
    _connectionController.close();
  }
}
