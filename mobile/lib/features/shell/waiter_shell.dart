import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../auth/session_controller.dart';
import '../diagnostics/connection_indicator.dart';
import '../diagnostics/settings_screen.dart';
import '../floor/floor_screen.dart';
import '../order/active_orders_screen.dart';
import '../service/active_orders_controller.dart';

class WaiterShell extends ConsumerStatefulWidget {
  const WaiterShell({super.key});

  @override
  ConsumerState<WaiterShell> createState() => _WaiterShellState();
}

class _WaiterShellState extends ConsumerState<WaiterShell> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionControllerProvider);
    final isWide = MediaQuery.of(context).size.width >= 760;

    final pages = const [
      FloorScreen(),
      ActiveOrdersScreen(),
      SettingsScreen(),
    ];

    final titles = [
      session.branch?.name ?? session.pairing?.branchName ?? 'Tables',
      'Orders & KOTs',
      'Settings',
    ];

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset(
                'assets/images/logo.png',
                width: 38,
                height: 38,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    titles[_tabIndex],
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 19.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    session.user?.fullName ?? 'Waiter',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: 14),
            child: ConnectionIndicator(),
          ),
        ],
      ),
      body: isWide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _tabIndex,
                  backgroundColor: CampeePalette.surface,
                  indicatorColor: CampeePalette.gold.withValues(alpha: 0.22),
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: _onSelectTab,
                  destinations: const [
                    NavigationRailDestination(
                      icon: Icon(Icons.table_restaurant_outlined),
                      selectedIcon: Icon(Icons.table_restaurant),
                      label: Text('Tables'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.receipt_long_outlined),
                      selectedIcon: Icon(Icons.receipt_long),
                      label: Text('Orders & KOTs'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.settings_outlined),
                      selectedIcon: Icon(Icons.settings),
                      label: Text('Settings'),
                    ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: IndexedStack(index: _tabIndex, children: pages)),
              ],
            )
          : IndexedStack(index: _tabIndex, children: pages),
      bottomNavigationBar: isWide
          ? null
          : NavigationBar(
              selectedIndex: _tabIndex,
              backgroundColor: CampeePalette.surface,
              indicatorColor: CampeePalette.gold.withValues(alpha: 0.22),
              onDestinationSelected: _onSelectTab,
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.table_restaurant_outlined),
                  selectedIcon: Icon(Icons.table_restaurant),
                  label: 'Tables',
                ),
                NavigationDestination(
                  icon: Icon(Icons.receipt_long_outlined),
                  selectedIcon: Icon(Icons.receipt_long),
                  label: 'Orders & KOTs',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: 'Settings',
                ),
              ],
            ),
    );
  }

  void _onSelectTab(int idx) {
    setState(() => _tabIndex = idx);
    if (idx == 1) {
      unawaited(ref.read(activeOrdersControllerProvider.notifier).load(silent: true));
    }
  }
}
