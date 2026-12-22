import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../service/data/service_models.dart';

/// Result returned when choosing how to open a table:
/// either an existing [orderId] OR [newPartyLabel] (empty string = default party).
class PartySelectionResult {
  final String? existingOrderId;
  final bool startNewParty;
  final String? partyLabel;
  final int guestCount;

  const PartySelectionResult.existing(this.existingOrderId)
      : startNewParty = false,
        partyLabel = null,
        guestCount = 2;

  const PartySelectionResult.newParty({
    this.partyLabel,
    this.guestCount = 2,
  })  : existingOrderId = null,
        startNewParty = true;
}

Future<PartySelectionResult?> showPartyPicker(
  BuildContext context,
  FloorTable table,
) {
  return showModalBottomSheet<PartySelectionResult>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'WHICH PARTY • Table ${table.tableNumber}',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
                color: CampeePalette.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'PARTIES SITTING DOWN',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                color: CampeePalette.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Two strangers at one table order and pay separately, so each gets its own bill (FR-TBL-7).',
              style: TextStyle(fontSize: 15, color: CampeePalette.textSecondary),
            ),
            const SizedBox(height: 12),
            ...table.liveParties.map(
              (party) => _PartyRow(
                party: party,
                onTap: () => Navigator.pop(
                  ctx,
                  PartySelectionResult.existing(party.orderId),
                ),
              ),
            ),
            const Divider(height: 18),
            ElevatedButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                // Caller triggers showOpenOrderSheet separately if needed, or return sentinel:
              },
              icon: const Icon(Icons.group_add_rounded),
              label: const Text('NEW PARTY'),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<PartySelectionResult?> showPartyPickerWithNewFlow(
  BuildContext context,
  FloorTable table,
) async {
  bool? wantNew;
  final chosen = await showModalBottomSheet<PartySelectionResult>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'WHICH PARTY • Table ${table.tableNumber}',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
                color: CampeePalette.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'PARTIES SITTING DOWN',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                color: CampeePalette.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'This table has ${table.liveParties.length} open orders. Each party bills separately.',
              style: const TextStyle(fontSize: 15, color: CampeePalette.textSecondary),
            ),
            const SizedBox(height: 12),
            ...table.liveParties.map(
              (party) => _PartyRow(
                party: party,
                onTap: () => Navigator.pop(
                  ctx,
                  PartySelectionResult.existing(party.orderId),
                ),
              ),
            ),
            const Divider(height: 18),
            ElevatedButton.icon(
              onPressed: () {
                wantNew = true;
                Navigator.pop(ctx);
              },
              icon: const Icon(Icons.group_add_rounded),
              label: const Text('NEW PARTY'),
            ),
          ],
        ),
      ),
    ),
  );

  if (chosen != null) return chosen;
  if (wantNew == true && context.mounted) {
    return showOpenOrderSheet(context, table, forceNewParty: true);
  }
  return null;
}

class _PartyRow extends StatelessWidget {
  const _PartyRow({required this.party, required this.onTap});

  final TableParty party;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = (party.partyLabel != null && party.partyLabel!.isNotEmpty)
        ? party.partyLabel!
        : party.orderNumber;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: CampeePalette.navy,
          foregroundColor: CampeePalette.gold,
          child: const Icon(Icons.receipt_long, size: 18),
        ),
        title: Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text('${party.orderNumber} • ${party.status}'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              formatPaise(party.total),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16.5),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
        onTap: onTap,
      ),
    );
  }
}

Future<PartySelectionResult?> showOpenOrderSheet(
  BuildContext context,
  FloorTable table, {
  bool forceNewParty = false,
}) {
  return showModalBottomSheet<PartySelectionResult>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _OpenOrderSheet(
      table: table,
      forceNewParty: forceNewParty,
    ),
  );
}

class _OpenOrderSheet extends StatefulWidget {
  const _OpenOrderSheet({
    required this.table,
    required this.forceNewParty,
  });

  final FloorTable table;
  final bool forceNewParty;

  @override
  State<_OpenOrderSheet> createState() => _OpenOrderSheetState();
}

class _OpenOrderSheetState extends State<_OpenOrderSheet> {
  final _partyCtrl = TextEditingController();
  late int _guests;

  @override
  void initState() {
    super.initState();
    _guests = widget.table.capacity >= 2 ? 2 : 1;
    if (widget.forceNewParty) {
      _partyCtrl.text = 'Party ${widget.table.liveParties.length + 1}';
    }
  }

  @override
  void dispose() {
    _partyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        18,
        18,
        18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.forceNewParty
                ? 'NEW PARTY • Table ${widget.table.tableNumber}'
                : 'Open order • Table ${widget.table.tableNumber}',
            style: const TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w800,
              color: CampeePalette.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            widget.forceNewParty
                ? 'Two strangers at one table order and pay separately, so each gets its own bill (FR-TBL-7).'
                : 'One bill for this table.',
            style: const TextStyle(fontSize: 15, color: CampeePalette.textSecondary),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _partyCtrl,
            decoration: const InputDecoration(
              labelText: 'Party name (optional)',
              hintText: 'Party 2, or a guest name',
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Text(
                'Guests',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
              ),
              const Spacer(),
              IconButton.outlined(
                onPressed: _guests > 1 ? () => setState(() => _guests--) : null,
                icon: const Icon(Icons.remove),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  '$_guests',
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
              ),
              IconButton.outlined(
                onPressed: () => setState(() => _guests++),
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: () {
              final label = _partyCtrl.text.trim();
              Navigator.pop(
                context,
                PartySelectionResult.newParty(
                  partyLabel: label.isEmpty ? null : label,
                  guestCount: _guests,
                ),
              );
            },
            child: const Text('OPEN TABLE'),
          ),
        ],
      ),
    );
  }
}
