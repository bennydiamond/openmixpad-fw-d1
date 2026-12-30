import 'package:flutter/material.dart';

/// Displays the Home Assistant-supplied 24x24 SVG path [iconSvgPath] scaled to [size]
/// in [color], falling back to [fallbackIcon] when empty or invalid.
class LightIcon extends StatelessWidget {
  final String? iconSvgPath;
  final Color color;
  final double size;
  final IconData fallbackIcon;

  const LightIcon({
    super.key,
    required this.iconSvgPath,
    required this.color,
    required this.size,
    this.fallbackIcon = Icons.power_settings_new,
  });

  @override
  Widget build(BuildContext context) {
    final path = iconSvgPath != null && iconSvgPath!.trim().isNotEmpty
        ? parseSvgPath(iconSvgPath!)
        : null;
    if (path == null) {
      return Icon(
        fallbackIcon,
        color: color,
        size: size,
      );
    }
    // As `Icon` does.
    final double opacity = IconTheme.of(context).opacity ?? 1;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SvgPathPainter(path: path, color: opacity == 1 ? color : color.withValues(alpha: color.a * opacity)),
      ),
    );
  }
}

class _SvgPathPainter extends CustomPainter {
  final Path path;
  final Color color;

  const _SvgPathPainter({required this.path, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24.0, size.height / 24.0);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawPath(path, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SvgPathPainter oldDelegate) {
    return oldDelegate.path != path || oldDelegate.color != color;
  }
}

/// Parses an SVG `d` path string (assumed 24x24 viewBox) into a Flutter [Path].
/// Returns `null` if [d] is empty or malformed.
Path? parseSvgPath(String d) {
  final s = d.trim();
  if (s.isEmpty) return null;

  final path = Path();
  int i = 0;
  final int n = s.length;

  void skipSep() {
    while (i < n) {
      final int c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x2C) {
        i++;
      } else {
        break;
      }
    }
  }

  bool isCommand(int c) {
    return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  }

  bool hasMoreNumbers() {
    skipSep();
    if (i >= n) return false;
    final int c = s.codeUnitAt(i);
    // e/E are only part of exponents inside a number, never start a new number.
    return (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2B || c == 0x2E;
  }

  double? readNumber() {
    skipSep();
    if (i >= n) return null;
    final int start = i;
    if (s[i] == '+' || s[i] == '-') i++;
    bool hasDigits = false;
    while (i < n && s.codeUnitAt(i) >= 0x30 && s.codeUnitAt(i) <= 0x39) {
      hasDigits = true;
      i++;
    }
    if (i < n && s[i] == '.') {
      i++;
      while (i < n && s.codeUnitAt(i) >= 0x30 && s.codeUnitAt(i) <= 0x39) {
        hasDigits = true;
        i++;
      }
    }
    if (!hasDigits) return null;
    if (i < n && (s[i] == 'e' || s[i] == 'E')) {
      final int expPos = i;
      i++;
      if (i < n && (s[i] == '+' || s[i] == '-')) i++;
      bool expDigits = false;
      while (i < n && s.codeUnitAt(i) >= 0x30 && s.codeUnitAt(i) <= 0x39) {
        expDigits = true;
        i++;
      }
      if (!expDigits) {
        i = expPos;
      }
    }
    return double.tryParse(s.substring(start, i));
  }

  bool? readFlag() {
    skipSep();
    if (i >= n) return null;
    final String ch = s[i];
    if (ch == '0') {
      i++;
      return false;
    }
    if (ch == '1') {
      i++;
      return true;
    }
    return null;
  }

  double cx = 0, cy = 0;
  double sx = 0, sy = 0; // subpath start
  double lastCtrlX = 0, lastCtrlY = 0;
  String prevCmd = '';
  bool anyDraw = false;

  while (true) {
    skipSep();
    if (i >= n) break;
    if (!isCommand(s.codeUnitAt(i))) {
      return null;
    }
    String cmd = s[i++];
    if (cmd == 'Z' || cmd == 'z') {
      path.close();
      cx = sx;
      cy = sy;
      prevCmd = cmd;
      continue;
    }

    // Consume one or more parameter tuples for this command.
    bool firstTuple = true;
    while (hasMoreNumbers()) {
      String active = cmd;
      if (!firstTuple) {
        if (cmd == 'M') active = 'L';
        if (cmd == 'm') active = 'l';
      }
      firstTuple = false;

      switch (active) {
        case 'M':
        case 'm':
          final x = readNumber();
          final y = readNumber();
          if (x == null || y == null) return null;
          if (active == 'm') {
            cx += x;
            cy += y;
          } else {
            cx = x;
            cy = y;
          }
          sx = cx;
          sy = cy;
          path.moveTo(cx, cy);
          anyDraw = true;
          break;

        case 'L':
        case 'l':
          final x = readNumber();
          final y = readNumber();
          if (x == null || y == null) return null;
          if (active == 'l') {
            cx += x;
            cy += y;
          } else {
            cx = x;
            cy = y;
          }
          path.lineTo(cx, cy);
          anyDraw = true;
          break;

        case 'H':
        case 'h':
          final x = readNumber();
          if (x == null) return null;
          cx = active == 'h' ? cx + x : x;
          path.lineTo(cx, cy);
          anyDraw = true;
          break;

        case 'V':
        case 'v':
          final y = readNumber();
          if (y == null) return null;
          cy = active == 'v' ? cy + y : y;
          path.lineTo(cx, cy);
          anyDraw = true;
          break;

        case 'C':
        case 'c':
          final x1 = readNumber();
          final y1 = readNumber();
          final x2 = readNumber();
          final y2 = readNumber();
          final x = readNumber();
          final y = readNumber();
          if (x1 == null || y1 == null || x2 == null || y2 == null || x == null || y == null) {
            return null;
          }
          final ax1 = active == 'c' ? cx + x1 : x1;
          final ay1 = active == 'c' ? cy + y1 : y1;
          final ax2 = active == 'c' ? cx + x2 : x2;
          final ay2 = active == 'c' ? cy + y2 : y2;
          final ax = active == 'c' ? cx + x : x;
          final ay = active == 'c' ? cy + y : y;
          path.cubicTo(ax1, ay1, ax2, ay2, ax, ay);
          lastCtrlX = ax2;
          lastCtrlY = ay2;
          cx = ax;
          cy = ay;
          anyDraw = true;
          break;

        case 'S':
        case 's':
          final x2 = readNumber();
          final y2 = readNumber();
          final x = readNumber();
          final y = readNumber();
          if (x2 == null || y2 == null || x == null || y == null) return null;
          final bool reflect = prevCmd == 'C' || prevCmd == 'c' || prevCmd == 'S' || prevCmd == 's';
          final ax1 = reflect ? 2 * cx - lastCtrlX : cx;
          final ay1 = reflect ? 2 * cy - lastCtrlY : cy;
          final ax2 = active == 's' ? cx + x2 : x2;
          final ay2 = active == 's' ? cy + y2 : y2;
          final ax = active == 's' ? cx + x : x;
          final ay = active == 's' ? cy + y : y;
          path.cubicTo(ax1, ay1, ax2, ay2, ax, ay);
          lastCtrlX = ax2;
          lastCtrlY = ay2;
          cx = ax;
          cy = ay;
          anyDraw = true;
          break;

        case 'Q':
        case 'q':
          final x1 = readNumber();
          final y1 = readNumber();
          final x = readNumber();
          final y = readNumber();
          if (x1 == null || y1 == null || x == null || y == null) return null;
          final ax1 = active == 'q' ? cx + x1 : x1;
          final ay1 = active == 'q' ? cy + y1 : y1;
          final ax = active == 'q' ? cx + x : x;
          final ay = active == 'q' ? cy + y : y;
          path.quadraticBezierTo(ax1, ay1, ax, ay);
          lastCtrlX = ax1;
          lastCtrlY = ay1;
          cx = ax;
          cy = ay;
          anyDraw = true;
          break;

        case 'T':
        case 't':
          final x = readNumber();
          final y = readNumber();
          if (x == null || y == null) return null;
          final bool reflect = prevCmd == 'Q' || prevCmd == 'q' || prevCmd == 'T' || prevCmd == 't';
          final ax1 = reflect ? 2 * cx - lastCtrlX : cx;
          final ay1 = reflect ? 2 * cy - lastCtrlY : cy;
          final ax = active == 't' ? cx + x : x;
          final ay = active == 't' ? cy + y : y;
          path.quadraticBezierTo(ax1, ay1, ax, ay);
          lastCtrlX = ax1;
          lastCtrlY = ay1;
          cx = ax;
          cy = ay;
          anyDraw = true;
          break;

        case 'A':
        case 'a':
          final rx = readNumber();
          final ry = readNumber();
          final rot = readNumber();
          final largeArc = readFlag();
          final sweep = readFlag();
          final x = readNumber();
          final y = readNumber();
          if (rx == null || ry == null || rot == null || largeArc == null || sweep == null || x == null || y == null) {
            return null;
          }
          final ax = active == 'a' ? cx + x : x;
          final ay = active == 'a' ? cy + y : y;
          if (rx == 0 || ry == 0) {
            path.lineTo(ax, ay);
          } else {
            path.arcToPoint(
              Offset(ax, ay),
              radius: Radius.elliptical(rx.abs(), ry.abs()),
              rotation: rot,
              largeArc: largeArc,
              clockwise: sweep,
            );
          }
          cx = ax;
          cy = ay;
          anyDraw = true;
          break;

        default:
          return null;
      }
      prevCmd = active;
    }
  }

  return anyDraw ? path : null;
}

