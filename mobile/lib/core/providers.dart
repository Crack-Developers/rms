import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'network/backend_client.dart';
import 'network/wifi_guard.dart';
import 'storage/secure_store.dart';
import '../features/auth/data/auth_repository.dart';
import '../features/service/data/service_repository.dart';

final wifiGuardProvider = Provider<WifiGuard>((ref) {
  final guard = WifiGuard()..start();
  ref.onDispose(guard.dispose);
  return guard;
});

final pairingStoreProvider = Provider<SecurePairingStore>((ref) {
  return SecurePairingStore();
});

final localCacheStoreProvider = Provider<LocalCacheStore>((ref) {
  return LocalCacheStore();
});

final lanDiscoveryProvider = Provider<LanDiscoveryService>((ref) {
  return LanDiscoveryService(wifiGuard: ref.watch(wifiGuardProvider));
});

final backendClientProvider = Provider<BackendClient>((ref) {
  final client = BackendClient(wifiGuard: ref.watch(wifiGuardProvider));
  ref.onDispose(client.dispose);
  return client;
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(ref.watch(backendClientProvider));
});

final serviceRepositoryProvider = Provider<ServiceRepository>((ref) {
  return ServiceRepository(ref.watch(backendClientProvider));
});
