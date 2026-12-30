import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import 'tall_card.dart';
import 'small_card.dart';

/// The padding of a card of [size].
EdgeInsets cardPadding(WidgetSize size) => size == WidgetSize.small ? kSmallCardPadding : kTallCardPadding;

/// What a card shows while it has no entity to show: not in the allowlist, or Home Assistant not connected yet.
class CardNotice extends StatelessWidget {
  final WidgetSize size;
  final IconData icon;
  final Color color;
  final String title;
  final bool isUnlisted;

  const CardNotice({
    super.key,
    required this.size,
    required this.icon,
    required this.color,
    required this.title,
    required this.isUnlisted,
  });

  @override
  Widget build(BuildContext context) {
    final message = isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha');
    Widget draw(double size) => Icon(icon, color: color, size: size);
    if (size == WidgetSize.small) {
      return SmallCardBody(
        icon: draw,
        hasBadge: false,
        title: title,
        value: SmallCardValue(message, color: color, underFigure: true),
      );
    }
    return TallCardBody(
      size: size,
      icon: draw,
      hasBadge: false,
      title: title,
      value: TallCardValue(message, color: color, underFigure: true),
    );
  }
}
