import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import 'medium_card.dart';
import 'small_card.dart';

/// The padding of a card of [size]: 1u and 2u cards share one each, a 3u card has its own ([large]).
EdgeInsets cardPadding(WidgetSize size, EdgeInsets large) => switch (size) {
      WidgetSize.small => kSmallCardPadding,
      WidgetSize.medium => kMediumCardPadding,
      WidgetSize.large => large,
    };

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
    switch (size) {
      case WidgetSize.small:
        return SmallCardBody(
          icon: (size) => Icon(icon, color: color, size: size),
          hasBadge: false,
          title: title,
          value: SmallCardValue(message, color: color, underFigure: true),
        );
      case WidgetSize.medium:
        return MediumCardBody(
          icon: (size) => Icon(icon, color: color, size: size),
          hasBadge: false,
          title: title,
          value: MediumCardValue(message, color: color, underFigure: true),
        );
      case WidgetSize.large:
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(message, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600)),
          ],
        );
    }
  }
}
