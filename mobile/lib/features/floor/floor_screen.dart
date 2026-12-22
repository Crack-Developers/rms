import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../order/order_screen.dart';
import '../order/party_dialogs.dart';
import '../service/data/service_models.dart';
import '../service/floor_controller.dart';
import '../service/order_controller.dart';

class FloorScreen extends ConsumerStatefulWidget {
  const FloorScreen({super.key});

  @override
  ConsumerState<FloorScreen> createState() => _FloorScreenState();
}

class _FloorScreenState extends ConsumerState<FloorScreen> {
  final _searchCtrl = TextEditingController();
  bool _opening = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openTable(FloorTable table) async {
    if (_opening) return;

    if (table.liveParties.length > 1) {
      final pick = await showPartyPickerWithNewFlow(context, table);
      if (pick == null || !mounted) return;
      if (pick.existingOrderId != null) {
        await _openExistingOrder(pick.existingOrderId!);
      } else {
        await _openOrStart(
          table,
          partyLabel: pick.partyLabel,
          guestCount: pick.guestCount,
          forceNewParty: pick.startNewParty,
        );
      }
      return;
    }

    await _openOrStart(table);
  }

  Future<void> _openExistingOrder(String orderId) async {
    setState(() => _opening = true);
    try {
      await ref.read(orderControllerProvider.notifier).openExistingOrder(orderId);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const OrderScreen()),
      );
      await ref.read(floorControllerProvider.notifier).load(silent: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _openOrStart(
    FloorTable table, {
    String? partyLabel,
    int? guestCount,
    bool forceNewParty = false,
  }) async {
    setState(() => _opening = true);
    try {
      await ref.read(orderControllerProvider.notifier).openForTable(
            table: table,
            guestCount: guestCount ?? (table.capacity >= 2 ? 2 : 1),
            partyLabel: partyLabel,
            forceNewParty: forceNewParty,
          );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const OrderScreen()),
      );
      await ref.read(floorControllerProvider.notifier).load(silent: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: CampeePalette.danger),
      );
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(floorControllerProvider);
    final ctrl = ref.read(floorControllerProvider.notifier);
    final grouped = state.groupedTables;

    return Stack(
      children: [
        Column(
          children: [
            Container(
              color: CampeePalette.surface,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: ctrl.setSearchQuery,
                          style: const TextStyle(fontSize: 16.5),
                          decoration: InputDecoration(
                            hintText: 'Search tables...',
                            prefixIcon: const Icon(Icons.search, size: 24),
                            suffixIcon: state.searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 22),
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      ctrl.setSearchQuery('');
                                    },
                                  )
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      IconButton.outlined(
                        tooltip: 'Refresh',
                        iconSize: 26,
                        constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
                        onPressed: () => ctrl.load(),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
                  if (state.groups.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 48,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: const Text('SHOW ALL SECTIONS'),
                              selected: state.selectedSectionId == null,
                              onSelected: (_) => ctrl.selectSection(null),
                            ),
                          ),
                          ...state.groups.map(
                            (g) => Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(g.name),
                                selected: state.selectedSectionId == g.id,
                                onSelected: (_) => ctrl.selectSection(g.id),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            if (state.fromCache)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                color: CampeePalette.occupiedBg,
                child: const Text(
                  'Showing cached floor layout — syncing live tables...',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: CampeePalette.occupiedFg,
                  ),
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => ctrl.load(),
                child: _buildBody(context, state, grouped, ctrl),
              ),
            ),
          ],
        ),
        if (_opening)
          Container(
            color: Colors.black26,
            child: const Center(
              child: Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: CampeePalette.gold),
                      SizedBox(height: 12),
                      Text(
                        'Opening table...',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    FloorState state,
    Map<FloorGroup, List<FloorTable>> grouped,
    FloorController ctrl,
  ) {
    if (state.isLoading && state.tables.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (state.errorMessage != null && state.tables.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: CampeePalette.danger),
              const SizedBox(height: 10),
              const Text(
                'Cannot load the floor',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(state.errorMessage!, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              ElevatedButton(onPressed: () => ctrl.load(), child: const Text('TRY AGAIN')),
            ],
          ),
        ),
      );
    }

    if (state.tables.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 70),
          Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(Icons.table_restaurant_outlined, size: 52, color: CampeePalette.textSecondary),
                  SizedBox(height: 10),
                  Text('No tables yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  SizedBox(height: 6),
                  Text(
                    'The floor plan is set up on the desktop. Ask a receptionist to add sections and tables.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: CampeePalette.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    if (grouped.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 70),
          Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(Icons.filter_list_off, size: 48, color: CampeePalette.textSecondary),
                  SizedBox(height: 10),
                  Text('No tables in this section', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                  SizedBox(height: 6),
                  Text(
                    'Nothing is set up here yet. Pick another section, or All.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: CampeePalette.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final width = MediaQuery.of(context).size.width;
    final cols = width >= 1040
        ? 5
        : width >= 760
            ? 4
            : width >= 520
                ? 3
                : 2;

    final entries = grouped.entries.toList();
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: entries.length,
      itemBuilder: (ctx, idx) {
        final sec = entries[idx].key;
        final tables = entries[idx].value;
        return Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    sec.name.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      color: CampeePalette.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: CampeePalette.border,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${tables.length}',
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (tables.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    'Nothing is set up here yet. Pick another section, or All.',
                    style: TextStyle(fontSize: 15, color: CampeePalette.textSecondary),
                  ),
                )
              else
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: tables.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 0.96,
                  ),
                  itemBuilder: (_, i) => _TableTile(
                    table: tables[i],
                    onTap: () => _openTable(tables[i]),
                    onLongPress: () => showOpenOrderSheet(
                      context,
                      tables[i],
                      forceNewParty: tables[i].liveParties.isNotEmpty,
                    ).then((pick) {
                      if (pick != null) {
                        _openOrStart(
                          tables[i],
                          partyLabel: pick.partyLabel,
                          guestCount: pick.guestCount,
                          forceNewParty: pick.startNewParty,
                        );
                      }
                    }),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TableTile extends StatelessWidget {
  const _TableTile({
    required this.table,
    required this.onTap,
    required this.onLongPress,
  });

  final FloorTable table;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final style = CampeePalette.statusStyle(table.status.wire);
    return Card(
      color: table.status == TableStatus.available ? CampeePalette.surface : style.bg.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: style.border, width: table.status == TableStatus.available ? 1 : 1.5),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      table.tableNumber,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: CampeePalette.textPrimary,
                      ),
                    ),
                  ),
                  if (table.liveOrderCount > 1)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: CampeePalette.navy,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${table.liveOrderCount}',
                        style: const TextStyle(
                          color: CampeePalette.gold,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: style.bg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: style.border),
                ),
                child: Text(
                  style.label,
                  style: TextStyle(
                    color: style.fg,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const Spacer(),
              if (table.liveTotal > 0)
                Text(
                  formatPaise(table.liveTotal),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: CampeePalette.textPrimary,
                  ),
                ),
              if (table.onHold && table.heldUntil != null)
                Text(
                  'On hold until ${formatTimeIst(table.heldUntil)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: CampeePalette.onHoldFg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Icon(
                    Icons.chair_alt_rounded,
                    size: 17,
                    color: CampeePalette.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    table.activeGuestCount != null
                        ? '${table.activeGuestCount}/${table.capacity}'
                        : '${table.capacity} seats',
                    style: const TextStyle(
                      fontSize: 14.5,
                      color: CampeePalette.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
