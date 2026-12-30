import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'marquee_text.dart';
import 'card_backdrop.dart';
import 'popup_swipe.dart';
import 'small_card.dart';
import '../l10n/ha_words.dart';
import 'moment_format.dart' show dayParts;
import '../l10n/strings.dart';

/// Human-readable label for Home Assistant `weather` condition states.
/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String weatherConditionLabel(String condition, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('weather.', '', 'state', condition.trim().toLowerCase());
  if (english != null) return english;
  switch (condition.trim().toLowerCase()) {
    default:
      return condition.isEmpty ? t('name.weather') : condition;
  }
}

/// Condition-tuned accent color for weather cards.
Color weatherConditionColor(String condition) {
  switch (condition.trim().toLowerCase()) {
    case 'sunny':
      return const Color(0xFFFBBF24);
    case 'clear-night':
      return const Color(0xFF818CF8);
    case 'partlycloudy':
      return const Color(0xFFFCD34D);
    case 'cloudy':
    case 'fog':
      return const Color(0xFF94A3B8);
    case 'rainy':
    case 'pouring':
      return const Color(0xFF38BDF8);
    case 'lightning':
    case 'lightning-rainy':
      return const Color(0xFFFACC15);
    case 'snowy':
    case 'snowy-rainy':
    case 'hail':
      return const Color(0xFFBAE6FD);
    case 'windy':
    case 'windy-variant':
      return const Color(0xFF5EEAD4);
    case 'exceptional':
      return const Color(0xFFFB7185);
    default:
      return const Color(0xFF38BDF8);
  }
}

/// Animated vector weather icon using a single [CustomPainter] for low GPU cost on Mali-G31.
class WeatherAnimatedIcon extends StatefulWidget {
  final String condition;
  final double size;
  final bool animate;

  const WeatherAnimatedIcon({
    Key? key,
    required this.condition,
    required this.size,
    this.animate = true,
  }) : super(key: key);

  @override
  State<WeatherAnimatedIcon> createState() => _WeatherAnimatedIconState();
}

class _WeatherAnimatedIconState extends State<WeatherAnimatedIcon> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    );
    if (widget.animate) {
      _controller.repeat();
    } else {
      _controller.value = 0.25;
    }
  }

  @override
  void didUpdateWidget(covariant WeatherAnimatedIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate != oldWidget.animate) {
      if (widget.animate) {
        _controller.repeat();
      } else {
        _controller.stop();
        _controller.value = 0.25;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: CustomPaint(
          painter: _WeatherIconPainter(
            condition: widget.condition.trim().toLowerCase(),
            animation: _controller,
          ),
        ),
      ),
    );
  }
}

class _WeatherIconPainter extends CustomPainter {
  final String condition;
  final Animation<double> animation;

  _WeatherIconPainter({required this.condition, required this.animation}) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final t = animation.value;
    final w = size.width;
    final h = size.height;

    switch (condition) {
      case 'sunny':
        _drawSun(canvas, Offset(w * 0.5, h * 0.5), w * 0.22, t);
        break;
      case 'clear-night':
        _drawMoonAndStars(canvas, size, t);
        break;
      case 'partlycloudy':
        _drawSun(canvas, Offset(w * 0.34, h * 0.34), w * 0.16, t);
        final drift = math.sin(t * 2 * math.pi) * w * 0.03;
        _drawCloud(canvas, Offset(w * 0.54 + drift, h * 0.58), w * 0.34, const Color(0xFFE2E8F0));
        break;
      case 'cloudy':
        final d1 = math.sin(t * 2 * math.pi) * w * 0.025;
        final d2 = math.cos(t * 2 * math.pi) * w * 0.03;
        _drawCloud(canvas, Offset(w * 0.60 + d1, h * 0.40), w * 0.26, const Color(0xFF94A3B8));
        _drawCloud(canvas, Offset(w * 0.46 + d2, h * 0.58), w * 0.35, const Color(0xFFE2E8F0));
        break;
      case 'rainy':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.40), w * 0.35, const Color(0xFFCBD5E1));
        _drawRain(canvas, size, t, count: 3, heavy: false);
        break;
      case 'pouring':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.38), w * 0.36, const Color(0xFF94A3B8));
        _drawRain(canvas, size, t, count: 5, heavy: true);
        break;
      case 'lightning':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.38), w * 0.35, const Color(0xFF94A3B8));
        _drawBolt(canvas, size, t);
        break;
      case 'lightning-rainy':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.36), w * 0.35, const Color(0xFF94A3B8));
        _drawRain(canvas, size, t, count: 3, heavy: false);
        _drawBolt(canvas, size, t);
        break;
      case 'snowy':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.40), w * 0.35, const Color(0xFFE2E8F0));
        _drawSnow(canvas, size, t, count: 4);
        break;
      case 'snowy-rainy':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.38), w * 0.35, const Color(0xFFCBD5E1));
        _drawRain(canvas, size, t, count: 2, heavy: false);
        _drawSnow(canvas, size, t, count: 2);
        break;
      case 'hail':
        _drawCloud(canvas, Offset(w * 0.50, h * 0.38), w * 0.35, const Color(0xFFCBD5E1));
        _drawHail(canvas, size, t);
        break;
      case 'windy':
        _drawWind(canvas, size, t);
        break;
      case 'windy-variant':
        final d = math.sin(t * 2 * math.pi) * w * 0.03;
        _drawCloud(canvas, Offset(w * 0.54 + d, h * 0.34), w * 0.28, const Color(0xFFCBD5E1));
        _drawWind(canvas, size, t, yOffset: h * 0.14);
        break;
      case 'fog':
        _drawFog(canvas, size, t);
        break;
      default:
        _drawSun(canvas, Offset(w * 0.5, h * 0.5), w * 0.20, t);
        break;
    }
  }

  void _drawSun(Canvas canvas, Offset center, double r, double t) {
    final pulse = 1.0 + 0.06 * math.sin(t * 2 * math.pi);
    final glowPaint = Paint()
      ..color = const Color(0xFFFBBF24).withValues(alpha: 0.24)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, r * 1.45 * pulse, glowPaint);

    final sunPaint = Paint()
      ..color = const Color(0xFFFBBF24)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, r, sunPaint);

    final rayPaint = Paint()
      ..color = const Color(0xFFFDE68A)
      ..strokeWidth = math.max(1.8, r * 0.20)
      ..strokeCap = StrokeCap.round;

    final baseAngle = t * 2 * math.pi * 0.5;
    for (int i = 0; i < 8; i++) {
      final a = baseAngle + i * (math.pi / 4);
      final p1 = Offset(center.dx + math.cos(a) * r * 1.32, center.dy + math.sin(a) * r * 1.32);
      final p2 = Offset(center.dx + math.cos(a) * r * 1.72, center.dy + math.sin(a) * r * 1.72);
      canvas.drawLine(p1, p2, rayPaint);
    }
  }

  void _drawMoonAndStars(Canvas canvas, Size size, double t) {
    final w = size.width;
    final h = size.height;
    final c = Offset(w * 0.48, h * 0.52);
    final r = w * 0.24;

    canvas.saveLayer(Rect.fromLTWH(0, 0, w, h), Paint());
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFFA5B4FC));
    canvas.drawCircle(
      Offset(c.dx + r * 0.48, c.dy - r * 0.35),
      r * 0.86,
      Paint()..blendMode = BlendMode.clear,
    );
    canvas.restore();

    final starPositions = [
      Offset(w * 0.72, h * 0.28),
      Offset(w * 0.26, h * 0.30),
      Offset(w * 0.76, h * 0.62),
    ];
    for (int i = 0; i < starPositions.length; i++) {
      final alpha = 0.35 + 0.65 * (0.5 + 0.5 * math.sin((t * 2 + i * 0.33) * 2 * math.pi));
      final sr = w * (i == 0 ? 0.045 : 0.032);
      final p = starPositions[i];
      final paint = Paint()
        ..color = const Color(0xFFE0E7FF).withValues(alpha: alpha)
        ..strokeWidth = math.max(1.4, sr * 0.65)
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(p.dx - sr, p.dy), Offset(p.dx + sr, p.dy), paint);
      canvas.drawLine(Offset(p.dx, p.dy - sr), Offset(p.dx, p.dy + sr), paint);
    }
  }

  void _drawCloud(Canvas canvas, Offset center, double halfW, Color color) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final r1 = halfW * 0.44;
    final r2 = halfW * 0.56;
    final r3 = halfW * 0.38;
    final baseY = center.dy + halfW * 0.16;

    canvas.drawCircle(Offset(center.dx - halfW * 0.42, baseY - r1 * 0.25), r1, paint);
    canvas.drawCircle(Offset(center.dx - halfW * 0.02, baseY - r2 * 0.55), r2, paint);
    canvas.drawCircle(Offset(center.dx + halfW * 0.46, baseY - r3 * 0.20), r3, paint);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(center.dx - halfW * 0.85, baseY - r3 * 0.55, center.dx + halfW * 0.84, baseY + r3 * 0.65),
        Radius.circular(r3 * 0.6),
      ),
      paint,
    );
  }

  void _drawRain(Canvas canvas, Size size, double t, {required int count, required bool heavy}) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..color = const Color(0xFF38BDF8)
      ..strokeWidth = math.max(1.8, w * 0.045)
      ..strokeCap = StrokeCap.round;

    final speed = heavy ? 3.0 : 2.0;
    final len = h * (heavy ? 0.16 : 0.12);
    for (int i = 0; i < count; i++) {
      final frac = (t * speed + i / count) % 1.0;
      final startX = w * (0.30 + 0.40 * (count == 1 ? 0.5 : i / (count - 1)));
      final y = h * (0.58 + frac * 0.28);
      final alpha = frac < 0.15 ? frac / 0.15 : (frac > 0.8 ? (1.0 - frac) / 0.2 : 1.0);
      paint.color = const Color(0xFF38BDF8).withValues(alpha: alpha.clamp(0.0, 1.0));
      canvas.drawLine(Offset(startX, y), Offset(startX - w * 0.05, y + len), paint);
    }
  }

  void _drawSnow(Canvas canvas, Size size, double t, {required int count}) {
    final w = size.width;
    final h = size.height;
    final r = math.max(1.8, w * 0.036);
    for (int i = 0; i < count; i++) {
      final frac = (t * 1.5 + i / count) % 1.0;
      final baseX = w * (0.28 + 0.44 * (count == 1 ? 0.5 : i / (count - 1)));
      final x = baseX + math.sin(frac * 2 * math.pi + i) * w * 0.04;
      final y = h * (0.58 + frac * 0.28);
      final alpha = frac < 0.15 ? frac / 0.15 : (frac > 0.8 ? (1.0 - frac) / 0.2 : 1.0);
      canvas.drawCircle(
        Offset(x, y),
        r,
        Paint()..color = const Color(0xFFE0F2FE).withValues(alpha: alpha.clamp(0.0, 1.0)),
      );
    }
  }

  void _drawHail(Canvas canvas, Size size, double t) {
    final w = size.width;
    final h = size.height;
    final r = math.max(2.0, w * 0.042);
    for (int i = 0; i < 3; i++) {
      final frac = (t * 2.5 + i / 3.0) % 1.0;
      final x = w * (0.32 + i * 0.18);
      final y = h * (0.58 + frac * 0.28);
      final alpha = frac > 0.82 ? (1.0 - frac) / 0.18 : 1.0;
      canvas.drawCircle(
        Offset(x, y),
        r,
        Paint()..color = const Color(0xFFBAE6FD).withValues(alpha: alpha.clamp(0.0, 1.0)),
      );
    }
  }

  void _drawBolt(Canvas canvas, Size size, double t) {
    final w = size.width;
    final h = size.height;
    final flash = (t % 0.5) < 0.16 ? 1.0 : 0.45;
    final path = Path()
      ..moveTo(w * 0.53, h * 0.52)
      ..lineTo(w * 0.44, h * 0.68)
      ..lineTo(w * 0.53, h * 0.68)
      ..lineTo(w * 0.47, h * 0.86)
      ..lineTo(w * 0.60, h * 0.64)
      ..lineTo(w * 0.51, h * 0.64)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFFFACC15).withValues(alpha: flash));
  }

  void _drawWind(Canvas canvas, Size size, double t, {double yOffset = 0}) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..color = const Color(0xFF5EEAD4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2.0, w * 0.055)
      ..strokeCap = StrokeCap.round;

    for (int i = 0; i < 3; i++) {
      final y = h * (0.34 + i * 0.15) + yOffset;
      final shift = math.sin((t * 2 + i * 0.3) * math.pi) * w * 0.05;
      final startX = w * 0.18 + shift;
      final endX = w * (i == 1 ? 0.80 : 0.68) + shift;
      final path = Path()
        ..moveTo(startX, y)
        ..lineTo(endX, y);
      if (i != 1) {
        final dir = i == 0 ? -1.0 : 1.0;
        path.addArc(
          Rect.fromCircle(center: Offset(endX, y + dir * w * 0.07), radius: w * 0.07),
          i == 0 ? math.pi / 2 : -math.pi / 2,
          dir * math.pi * 1.25,
        );
      }
      canvas.drawPath(path, paint);
    }
  }

  void _drawFog(Canvas canvas, Size size, double t) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..strokeWidth = math.max(2.4, h * 0.065)
      ..strokeCap = StrokeCap.round;

    for (int i = 0; i < 4; i++) {
      final y = h * (0.30 + i * 0.14);
      final shift = math.sin((t + i * 0.25) * 2 * math.pi) * w * 0.05;
      paint.color = const Color(0xFFCBD5E1).withValues(alpha: 0.45 + 0.12 * (3 - i));
      canvas.drawLine(
        Offset(w * (0.18 + (i.isOdd ? 0.06 : 0.0)) + shift, y),
        Offset(w * (0.82 - (i.isEven ? 0.06 : 0.0)) + shift, y),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WeatherIconPainter oldDelegate) => oldDelegate.condition != condition;
}

class _WeatherMetric {
  final IconData icon;
  final String value;
  const _WeatherMetric(this.icon, this.value);
}

/// Eye-candy 1u/2u/3u card for Home Assistant `weather.*` entities.
class WeatherCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const WeatherCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
  }) : super(key: key);

  String _formatNum(dynamic raw, {int maxDecimals = 1}) {
    if (raw is num) {
      if (raw == raw.roundToDouble()) return raw.round().toString();
      return raw.toStringAsFixed(maxDecimals).replaceFirst(RegExp(r'\.?0+$'), '');
    }
    final parsed = double.tryParse(raw?.toString() ?? '');
    if (parsed == null) return '';
    if (parsed == parsed.roundToDouble()) return parsed.round().toString();
    return parsed.toStringAsFixed(maxDecimals).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  @override
  Widget build(BuildContext context) {
    final condition = entity?.state ?? '';
    final condColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : weatherConditionColor(condition));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.weather'));

    if (isUnlisted || entity == null) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.10) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(
            color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.72) : const Color(0xFF26262A),
          ),
        ),
        padding: slot.size == WidgetSize.small
            ? kSmallCardPadding
            : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: slot.size == WidgetSize.small
            ? SmallCardNotice(
                icon: isUnlisted ? Icons.lock_outline : Icons.cloud_off_outlined,
                color: condColor,
                title: title,
                isUnlisted: isUnlisted,
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(isUnlisted ? Icons.lock_outline : Icons.cloud_off_outlined, color: condColor, size: 24),
                  const SizedBox(height: 4),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
                    style: TextStyle(color: condColor, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
      );
    }

    final attrs = entity!.attributes;
    final tempUnit = (attrs['temperature_unit'] ?? entity!.unit).toString().trim();
    final tempStr = _formatNum(attrs['temperature']);
    final tempDisplay = tempStr.isNotEmpty ? '$tempStr${tempUnit.isNotEmpty ? tempUnit : '°'}' : '--';
    final hiStr = _formatNum(attrs['temp_high'], maxDecimals: 0);
    final loStr = _formatNum(attrs['temp_low'], maxDecimals: 0);
    final hiLoText = (hiStr.isNotEmpty && loStr.isNotEmpty)
        ? 'H:$hiStr°  L:$loStr°'
        : (hiStr.isNotEmpty ? 'H:$hiStr°' : (loStr.isNotEmpty ? 'L:$loStr°' : ''));

    final metrics = <_WeatherMetric>[];
    final hum = _formatNum(attrs['humidity'], maxDecimals: 0);
    if (hum.isNotEmpty) metrics.add(_WeatherMetric(Icons.water_drop_outlined, '$hum%'));
    final wind = _formatNum(attrs['wind_speed'], maxDecimals: 0);
    if (wind.isNotEmpty) {
      final wUnit = (attrs['wind_speed_unit'] ?? '').toString().trim();
      metrics.add(_WeatherMetric(Icons.air, wUnit.isNotEmpty ? '$wind$wUnit' : wind));
    }
    final press = _formatNum(attrs['pressure'], maxDecimals: 0);
    if (press.isNotEmpty) {
      final pUnit = (attrs['pressure_unit'] ?? '').toString().trim();
      metrics.add(_WeatherMetric(Icons.speed, pUnit.isNotEmpty ? '$press$pUnit' : press));
    }
    final feels = _formatNum(attrs['apparent_temperature'], maxDecimals: 0);
    if (feels.isNotEmpty) metrics.add(_WeatherMetric(Icons.thermostat, '$feels°'));
    final uv = _formatNum(attrs['uv_index']);
    if (uv.isNotEmpty) metrics.add(_WeatherMetric(Icons.wb_sunny_outlined, uv));

    final condLabel = weatherConditionLabel(condition, wordsOf(entity));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openForecastPopup(context),
      child: Container(
        key: const Key('weather_card'),
        width: double.infinity,
        decoration: cardBackdrop(condColor, strong: hasCustomAccent),
        padding: slot.size == WidgetSize.small ? kSmallCardPadding : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 10.0),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          child: _buildBody(
            condLabel: condLabel,
            condColor: condColor,
            condition: condition,
            tempDisplay: tempDisplay,
            hiLoText: hiLoText,
            metrics: metrics,
          ),
        ),
      ),
    );
  }

  void _openForecastPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    final rawForecast = ent.attributes['forecast'];
    final forecast = rawForecast is List
        ? rawForecast.whereType<Map<String, dynamic>>().toList()
        : const <Map<String, dynamic>>[];
    final int initialPage = (slot.size == WidgetSize.large && forecast.isNotEmpty) ? 1 : 0;

    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => WeatherForecastPopup(
          entity: ent,
          forecast: forecast,
          initialPage: initialPage,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
        ),
    );
  }

  Widget _buildBody({
    required String condLabel,
    required Color condColor,
    required String condition,
    required String tempDisplay,
    required String hiLoText,
    required List<_WeatherMetric> metrics,
  }) {
    if (slot.size == WidgetSize.small) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: kSmallCardBadgeRoom),
              child: Row(
                children: [
                  WeatherAnimatedIcon(condition: condition, size: 36, animate: true),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            tempDisplay,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              height: 1.0,
                            ),
                          ),
                        ),
                        if (hiLoText.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            hiLoText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: MarqueeText(
                  text: condLabel,
                  style: TextStyle(color: condColor, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              if (metrics.isNotEmpty) ...[
                const SizedBox(width: 6),
                Icon(metrics.first.icon, size: 12, color: Colors.white60),
                const SizedBox(width: 2),
                Text(
                  metrics.first.value,
                  style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ],
      );
    }

    if (slot.size == WidgetSize.medium) {
      final shown = metrics.take(3).toList();
      return Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    WeatherAnimatedIcon(condition: condition, size: 64, animate: true),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              tempDisplay,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 30,
                                fontWeight: FontWeight.w700,
                                height: 1.05,
                              ),
                            ),
                          ),
                          if (hiLoText.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              hiLoText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                MarqueeText(
                  text: condLabel,
                  style: TextStyle(color: condColor, fontSize: 14, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
          if (shown.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                for (int i = 0; i < shown.length; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(child: _buildMetricPill(shown[i], condColor)),
                ],
              ],
            ),
          ],
        ],
      );
    }

    // 3u (large) hero card
    final shown = metrics.take(4).toList();
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              WeatherAnimatedIcon(condition: condition, size: 84, animate: true),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  tempDisplay,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 36,
                    fontWeight: FontWeight.w700,
                    height: 1.05,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              MarqueeText(
                text: condLabel,
                textAlign: TextAlign.center,
                maxShrinkFactor: 0.8,
                style: TextStyle(color: condColor, fontSize: 15, fontWeight: FontWeight.w600),
              ),
              if (hiLoText.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  hiLoText,
                  style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                ),
              ],
            ],
          ),
        ),
        if (shown.isNotEmpty) ...[
          const SizedBox(height: 8),
          _buildLargeMetricsGrid(shown, condColor),
        ],
      ],
    );
  }

  Widget _buildLargeMetricsGrid(List<_WeatherMetric> shown, Color condColor) {
    if (shown.length <= 2) {
      return Row(
        children: [
          for (int i = 0; i < shown.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(child: _buildMetricPill(shown[i], condColor)),
          ],
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: _buildMetricPill(shown[0], condColor)),
            const SizedBox(width: 6),
            Expanded(child: _buildMetricPill(shown[1], condColor)),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: _buildMetricPill(shown[2], condColor)),
            if (shown.length > 3) ...[
              const SizedBox(width: 6),
              Expanded(child: _buildMetricPill(shown[3], condColor)),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildMetricPill(_WeatherMetric m, Color condColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(m.icon, size: 14, color: condColor),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              m.value,
              maxLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-screen swipeable forecast popup opened by tapping any weather card.
class WeatherForecastPopup extends StatefulWidget {
  final HaEntityState entity;
  final List<Map<String, dynamic>> forecast;
  final int initialPage;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const WeatherForecastPopup({
    Key? key,
    required this.entity,
    required this.forecast,
    required this.initialPage,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<WeatherForecastPopup> createState() => _WeatherForecastPopupState();
}

class _WeatherForecastPopupState extends State<WeatherForecastPopup> {
  late final PageController _pageController;
  VoidCallback? _unregisterPopupNav;
  late int _pageIndex;
  int _pageCount = 1;
  Timer? _inactivityTimer;

  int get _totalPages => 1 + widget.forecast.length;

  @override
  void initState() {
    super.initState();
    _pageCount = _totalPages;
    _pageIndex = widget.initialPage.clamp(0, _totalPages - 1);
    _pageController = LoopingPageView.newController(initialPage: _pageIndex, pageCount: _totalPages);
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _resetInactivityTimer();
    final next = PopupNavigation.stepLooping(_pageController, pageCount: _pageCount, delta: delta);
    if (next != _pageIndex) {
      setState(() => _pageIndex = next);
    }
    return true;
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), _close);
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  String _formatNum(dynamic raw, {int maxDecimals = 1}) {
    if (raw is num) {
      if (raw == raw.roundToDouble()) return raw.round().toString();
      return raw.toStringAsFixed(maxDecimals).replaceFirst(RegExp(r'\.?0+$'), '');
    }
    final parsed = double.tryParse(raw?.toString() ?? '');
    if (parsed == null) return '';
    if (parsed == parsed.roundToDouble()) return parsed.round().toString();
    return parsed.toStringAsFixed(maxDecimals).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  String _forecastDayLabel(Map<String, dynamic> item, int forecastIdx) {
    final rawDt = item['datetime']?.toString() ?? '';
    final dt = DateTime.tryParse(rawDt)?.toLocal();
    if (dt == null) return forecastIdx == 0 ? t('weather.next') : t('weather.day_n', {'n': forecastIdx + 1});
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(dt.year, dt.month, dt.day);
    // A night-only forecast of today is `Tonight`; every other day is named by the language's own words (Today, Tomorrow,
    // the weekday), which come from the date package, driven by setUiLocale.
    if (target == today && item['temperature'] == null && item['templow'] != null) return t('weather.tonight');
    return dayParts(dt, now).day;
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) {
      return _buildWithEntity(widget.entity);
    }
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (context, map, _) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }

  Widget _buildWithEntity(HaEntityState currentEntity) {
    final attrs = currentEntity.attributes;
    final tempUnit = (attrs['temperature_unit'] ?? currentEntity.unit).toString().trim();
    final unitSuffix = tempUnit.isNotEmpty ? tempUnit : '°';
    final rawForecast = attrs['forecast'];
    final forecastList = rawForecast is List
        ? rawForecast.whereType<Map<String, dynamic>>().toList()
        : widget.forecast;
    final totalPages = 1 + forecastList.length;
    _pageCount = totalPages;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('weather_forecast_popup'),
        onClose: _close,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('weather_popup_title'),
                          text: _pageIndex == 0
                              ? t('weather.now')
                              : _forecastDayLabel(widget.forecast[_pageIndex - 1], _pageIndex - 1),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (totalPages > 1) ...[
                        const SizedBox(width: 4),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.chevron_left, size: 14, color: Colors.white70),
                            Text(
                              '${_pageIndex + 1}/$totalPages',
                              style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                            ),
                            const Icon(Icons.chevron_right, size: 14, color: Colors.white70),
                          ],
                        ),
                      ],
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('weather_popup_close'),
                        onTap: _close,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.close, color: Colors.white70, size: 16),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: LoopingPageView(
                    key: const Key('weather_popup_pages'),
                    controller: _pageController,
                    onPageChanged: (idx) {
                      setState(() => _pageIndex = idx);
                      _resetInactivityTimer();
                    },
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                        child: _buildCurrentDayPage(currentEntity, attrs, unitSuffix),
                      ),
                      for (final f in forecastList)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                          child: _buildForecastDayPage(currentEntity, f, attrs, unitSuffix),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentDayPage(HaEntityState currentEntity, Map<String, dynamic> attrs, String unitSuffix) {
    final condition = currentEntity.state;
    final condColor = widget.hasCustomAccent ? widget.accentColor : weatherConditionColor(condition);
    final tempStr = _formatNum(attrs['temperature']);
    final tempDisplay = tempStr.isNotEmpty ? '$tempStr$unitSuffix' : '--';
    final hiStr = _formatNum(attrs['temp_high'], maxDecimals: 0);
    final loStr = _formatNum(attrs['temp_low'], maxDecimals: 0);
    final hiLoText = (hiStr.isNotEmpty && loStr.isNotEmpty)
        ? 'H:$hiStr°  L:$loStr°'
        : (hiStr.isNotEmpty ? 'H:$hiStr°' : (loStr.isNotEmpty ? 'L:$loStr°' : ''));

    final metrics = <_WeatherMetric>[];
    final hum = _formatNum(attrs['humidity'], maxDecimals: 0);
    if (hum.isNotEmpty) metrics.add(_WeatherMetric(Icons.water_drop_outlined, '$hum%'));
    final wind = _formatNum(attrs['wind_speed'], maxDecimals: 0);
    if (wind.isNotEmpty) {
      final wUnit = (attrs['wind_speed_unit'] ?? '').toString().trim();
      metrics.add(_WeatherMetric(Icons.air, wUnit.isNotEmpty ? '$wind$wUnit' : wind));
    }
    final press = _formatNum(attrs['pressure'], maxDecimals: 0);
    if (press.isNotEmpty) {
      final pUnit = (attrs['pressure_unit'] ?? '').toString().trim();
      metrics.add(_WeatherMetric(Icons.speed, pUnit.isNotEmpty ? '$press$pUnit' : press));
    }
    final feels = _formatNum(attrs['apparent_temperature'], maxDecimals: 0);
    if (feels.isNotEmpty) metrics.add(_WeatherMetric(Icons.thermostat, '$feels°'));

    return _buildDayCardShell(
      condColor: condColor,
      condition: condition,
      primaryText: tempDisplay,
      condLabel: weatherConditionLabel(condition, currentEntity.labels),
      subText: hiLoText,
      metrics: metrics,
    );
  }

  Widget _buildForecastDayPage(
    HaEntityState currentEntity,
    Map<String, dynamic> item,
    Map<String, dynamic> currentAttrs,
    String unitSuffix,
  ) {
    final condition = item['condition']?.toString() ?? currentEntity.state;
    final condColor = widget.hasCustomAccent ? widget.accentColor : weatherConditionColor(condition);
    final hiStr = _formatNum(item['temperature'], maxDecimals: 0);
    final loStr = _formatNum(item['templow'], maxDecimals: 0);
    final String primaryText;
    final String subText;
    if (hiStr.isNotEmpty && loStr.isNotEmpty) {
      primaryText = '$hiStr° / $loStr°';
      subText = t('weather.high_low', {'hi': '$hiStr$unitSuffix', 'lo': '$loStr$unitSuffix'});
    } else if (hiStr.isNotEmpty) {
      primaryText = '$hiStr$unitSuffix';
      subText = t('weather.high');
    } else if (loStr.isNotEmpty) {
      primaryText = '$loStr$unitSuffix';
      subText = t('weather.low');
    } else {
      primaryText = '--';
      subText = '';
    }

    final metrics = <_WeatherMetric>[];
    final pop = _formatNum(item['precipitation_probability'], maxDecimals: 0);
    if (pop.isNotEmpty) metrics.add(_WeatherMetric(Icons.umbrella_outlined, '$pop%'));
    final precip = _formatNum(item['precipitation']);
    if (precip.isNotEmpty) {
      final pUnit = (currentAttrs['precipitation_unit'] ?? 'mm').toString().trim();
      metrics.add(_WeatherMetric(Icons.water_drop_outlined, '$precip$pUnit'));
    }
    final hum = _formatNum(item['humidity'], maxDecimals: 0);
    if (hum.isNotEmpty && pop.isEmpty) metrics.add(_WeatherMetric(Icons.water_drop_outlined, '$hum%'));
    final wind = _formatNum(item['wind_speed'], maxDecimals: 0);
    if (wind.isNotEmpty) {
      final wUnit = (currentAttrs['wind_speed_unit'] ?? '').toString().trim();
      metrics.add(_WeatherMetric(Icons.air, wUnit.isNotEmpty ? '$wind$wUnit' : wind));
    }

    final rawCondLabels = currentAttrs['condition_labels'];
    final condKey = condition.trim().toLowerCase();
    String? forecastWord;
    if (rawCondLabels is Map) {
      final v = rawCondLabels[condition] ?? rawCondLabels[condKey];
      if (v != null && v.toString().trim().isNotEmpty) {
        forecastWord = v.toString().trim();
      }
    }
    final dayLabels = forecastWord != null
        ? {'state': forecastWord}
        : (condKey == currentEntity.state.trim().toLowerCase() ? currentEntity.labels : const <String, String>{});

    return _buildDayCardShell(
      condColor: condColor,
      condition: condition,
      primaryText: primaryText,
      condLabel: weatherConditionLabel(condition, dayLabels),
      subText: subText,
      metrics: metrics,
    );
  }

  Widget _buildDayCardShell({
    required Color condColor,
    required String condition,
    required String primaryText,
    required String condLabel,
    required String subText,
    required List<_WeatherMetric> metrics,
  }) {
    final shown = metrics.take(4).toList();
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            condColor.withValues(alpha: 0.18),
            const Color(0xFF141418),
          ],
        ),
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(color: condColor.withValues(alpha: 0.45)),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                WeatherAnimatedIcon(condition: condition, size: 78, animate: true),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    primaryText,
                    style: const TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.w700, height: 1.05),
                  ),
                ),
                const SizedBox(height: 2),
                MarqueeText(
                  text: condLabel,
                  textAlign: TextAlign.center,
                  maxShrinkFactor: 0.8,
                  style: TextStyle(color: condColor, fontSize: 15, fontWeight: FontWeight.w600),
                ),
                if (subText.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  MarqueeText(
                    text: subText,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ],
              ],
            ),
          ),
          if (shown.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                for (int i = 0; i < shown.length; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(shown[i].icon, size: 14, color: condColor),
                          const SizedBox(height: 2),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              shown[i].value,
                              maxLines: 1,
                              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}
