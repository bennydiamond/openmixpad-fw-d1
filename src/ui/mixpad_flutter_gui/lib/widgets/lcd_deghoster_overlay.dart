import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Full-screen random individual-pixel snow (biased toward bright/white) that
/// exercises all LCD subpixels to clear temporary IPS/TFT image retention.
/// Any touch event dismisses it.
class LcdDeghosterOverlay extends StatefulWidget {
  final VoidCallback? onDismiss;

  const LcdDeghosterOverlay({super.key, this.onDismiss});

  @override
  State<LcdDeghosterOverlay> createState() => _LcdDeghosterOverlayState();
}

class _LcdDeghosterOverlayState extends State<LcdDeghosterOverlay> {
  static const int _w = 170;
  static const int _h = 320;

  final Uint8List _pixels = Uint8List(_w * _h * 4);
  ui.Image? _frame;
  Timer? _timer;
  bool _decoding = false;
  int _seed = 0x12345678;

  @override
  void initState() {
    super.initState();
    _generateFrame();
    _timer = Timer.periodic(const Duration(milliseconds: 66), (_) {
      if (!_decoding && mounted) {
        _generateFrame();
      }
    });
  }

  void _generateFrame() {
    _decoding = true;
    final words = Uint32List.view(_pixels.buffer);
    int s = _seed;
    for (int i = 0; i < words.length; i++) {
      // Fast xorshift32 PRNG.
      s ^= (s << 13) & 0xFFFFFFFF;
      s ^= (s >> 17);
      s ^= (s << 5) & 0xFFFFFFFF;
      // Bias ~60% toward bright white/near-white, ~40% vivid random RGB.
      if ((s & 0xFF) < 153) {
        final v = 0xD0 + ((s >> 8) & 0x2F);
        words[i] = 0xFF000000 | (v << 16) | (v << 8) | v;
      } else {
        words[i] = 0xFF808080 | (s & 0x00FFFFFF);
      }
    }
    _seed = s == 0 ? 0x12345678 : s;

    ui.decodeImageFromPixels(
      _pixels,
      _w,
      _h,
      ui.PixelFormat.rgba8888,
      (ui.Image img) {
        _decoding = false;
        if (!mounted) {
          img.dispose();
          return;
        }
        final old = _frame;
        setState(() => _frame = img);
        old?.dispose();
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => widget.onDismiss?.call(),
      child: ColoredBox(
        color: Colors.white,
        child: _frame == null
            ? const SizedBox.expand()
            : RawImage(
                image: _frame,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.none,
              ),
      ),
    );
  }
}
