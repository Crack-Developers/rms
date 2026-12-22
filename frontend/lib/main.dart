import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/router/app_router.dart';
import 'core/state/app_state.dart';
import 'core/theme/app_theme.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  String? overrideUrl;
  for (final arg in args) {
    if (arg.startsWith('--server-url=')) {
      final val = arg.substring('--server-url='.length).trim();
      if (val.isNotEmpty) overrideUrl = val;
    }
  }
  runApp(
    ProviderScope(
      overrides: [
        if (overrideUrl != null) cliServerUrlProvider.overrideWithValue(overrideUrl),
      ],
      child: const CampbeeRmsApp(),
    ),
  );
}

class CampbeeRmsApp extends ConsumerStatefulWidget {
  const CampbeeRmsApp({super.key});

  @override
  ConsumerState<CampbeeRmsApp> createState() => _CampbeeRmsAppState();
}

class _CampbeeRmsAppState extends ConsumerState<CampbeeRmsApp> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(sessionProvider.notifier).bootstrap());
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'CampBee RMS',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: const TextScaler.linear(1.22)),
          child: child ?? const SizedBox.shrink(),
        );
      },
      routerConfig: router,
    );
  }
}
