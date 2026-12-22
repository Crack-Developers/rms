import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import 'common_widgets.dart';

class _NavItem {
  final String route;
  final String label;
  final IconData icon;
  final bool deskOnly;

  const _NavItem({
    required this.route,
    required this.label,
    required this.icon,
    this.deskOnly = false,
  });
}

const List<_NavItem> _navItems = [
  _NavItem(route: '/pos', label: 'POS', icon: Icons.grid_view_rounded),
  _NavItem(route: '/menu', label: 'Menu', icon: Icons.restaurant_menu_rounded, deskOnly: true),
  _NavItem(route: '/waiters', label: 'Waiters & QR', icon: Icons.people_outline_rounded, deskOnly: true),
  _NavItem(route: '/printers', label: 'Printers', icon: Icons.print_outlined, deskOnly: true),
  _NavItem(route: '/settings', label: 'Settings & Billing', icon: Icons.tune_rounded, deskOnly: true),
  _NavItem(route: '/reports', label: 'Sales Summary', icon: Icons.pie_chart_outline_rounded, deskOnly: true),
  _NavItem(route: '/kds', label: 'Kitchen', icon: Icons.soup_kitchen_rounded),
];

class AppShell extends ConsumerWidget {
  const AppShell({
    super.key,
    required this.currentRoute,
    required this.child,
  });

  final String currentRoute;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final visibleItems = _navItems
        .where((item) => !item.deskOnly || session.isDeskOrAdmin)
        .toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          // Top Deep Navy Application Bar
          Container(
            height: 74,
            color: AppColors.navyDark,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: Row(
              children: [
                // Brand & Branch identity
                Row(
                  children: [
                    const CampbeeLogoMark(size: 42),
                    const SizedBox(width: 12),
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          session.branchName.toUpperCase(),
                          style: const TextStyle(
                            color: AppColors.gold,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                          ),
                        ),
                        Text(
                          '${session.branchSubtitle.toUpperCase()} · v${session.appVersion}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.65),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(width: 28),
                // Main Navigation
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: visibleItems.map((item) {
                        final active = currentRoute == item.route ||
                            (item.route == '/pos' && currentRoute.startsWith('/pos'));
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              if (!active) context.go(item.route);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
                              decoration: BoxDecoration(
                                color: active
                                    ? AppColors.gold.withValues(alpha: 0.16)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(10),
                                border: active
                                    ? Border.all(color: AppColors.gold.withValues(alpha: 0.45))
                                    : null,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    item.icon,
                                    size: 20,
                                    color: active ? AppColors.gold : Colors.white.withValues(alpha: 0.78),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    item.label,
                                    style: TextStyle(
                                      color: active ? AppColors.gold : Colors.white.withValues(alpha: 0.88),
                                      fontSize: 14,
                                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                // LAN & Connection Pill
                Tooltip(
                  message: session.socketConnected
                      ? 'Real-time LAN connected (${session.lanHost}:${session.lanPort}) · Local DB active'
                      : 'Local HTTP active · Reconnecting real-time channel',
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.navySecondary,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: session.socketConnected ? const Color(0xFF22C55E) : AppColors.gold,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${session.lanHost}:${session.lanPort}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // User & Role Menu
                PopupMenuButton<String>(
                  tooltip: 'Account & Session',
                  offset: const Offset(0, 44),
                  onSelected: (val) async {
                    if (val == 'logout') {
                      await ref.read(sessionProvider.notifier).logout();
                    } else if (val == 'refresh') {
                      await ref.read(sessionProvider.notifier).refreshMe();
                    }
                  },
                  itemBuilder: (ctx) => [
                    PopupMenuItem(
                      enabled: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.fullName,
                            style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.textPrimary),
                          ),
                          Text(
                            'Role: ${session.role} · Sync queue: ${session.pendingSyncCount}',
                            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    const PopupMenuDivider(),
                    const PopupMenuItem(value: 'refresh', child: Text('Refresh session')),
                    const PopupMenuItem(
                      value: 'logout',
                      child: Text('Sign out / Switch user', style: TextStyle(color: AppColors.danger)),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.navySecondary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.person_outline, size: 19, color: AppColors.gold),
                        const SizedBox(width: 7),
                        Text(
                          session.fullName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Icon(Icons.keyboard_arrow_down, size: 18, color: Colors.white.withValues(alpha: 0.7)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}
