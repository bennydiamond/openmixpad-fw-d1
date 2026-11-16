import 'package:flutter/material.dart';
import '../models/layout_config.dart';

class TileSlotPage extends StatelessWidget {
  final PageConfig pageConfig;

  const TileSlotPage({Key? key, required this.pageConfig}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 170,
      height: 320,
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 6.0),
      child: Column(
        children: [
          // Header / Page Title
          Text(
            pageConfig.title,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 6),
          // Slots based on layout
          Expanded(child: _buildSlots()),
        ],
      ),
    );
  }

  Widget _buildSlots() {
    switch (pageConfig.layout) {
      case SlotLayout.full1:
        final slot = pageConfig.slots.isNotEmpty
            ? pageConfig.slots.first
            : SlotConfig(entityId: '', widgetType: 'empty', title: 'Empty');
        return _buildCard(slot, height: double.infinity);

      case SlotLayout.split2:
        final slot1 = pageConfig.slots.isNotEmpty
            ? pageConfig.slots[0]
            : SlotConfig(entityId: '', widgetType: 'empty', title: 'Empty');
        final slot2 = pageConfig.slots.length > 1
            ? pageConfig.slots[1]
            : SlotConfig(entityId: '', widgetType: 'empty', title: 'Empty');
        return Column(
          children: [
            Expanded(child: _buildCard(slot1)),
            const SizedBox(height: 8),
            Expanded(child: _buildCard(slot2)),
          ],
        );

      case SlotLayout.stacked3:
        return Column(
          children: List.generate(3, (index) {
            final slot = pageConfig.slots.length > index
                ? pageConfig.slots[index]
                : SlotConfig(entityId: '', widgetType: 'empty', title: 'Empty');
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: index < 2 ? 6.0 : 0.0),
                child: _buildCard(slot),
              ),
            );
          }),
        );
    }
  }

  Widget _buildCard(SlotConfig slot, {double? height}) {
    IconData icon = Icons.device_unknown;
    Color accentColor = const Color(0xFFFF9500);

    if (slot.widgetType == 'switch' || slot.widgetType == 'light') {
      icon = Icons.lightbulb_outline;
    } else if (slot.widgetType == 'climate') {
      icon = Icons.thermostat;
      accentColor = Colors.cyanAccent;
    } else if (slot.widgetType == 'sensor') {
      icon = Icons.sensors;
      accentColor = Colors.greenAccent;
    } else if (slot.widgetType == 'cover') {
      icon = Icons.garage_outlined;
      accentColor = Colors.orangeAccent;
    }

    return Container(
      width: double.infinity,
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFF161616),
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(color: const Color(0xFF262626), width: 1.0),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: accentColor, size: 24),
          const SizedBox(height: 4),
          Text(
            slot.title.isNotEmpty ? slot.title : slot.entityId,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            slot.widgetType.toUpperCase(),
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.4),
              fontSize: 9,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

