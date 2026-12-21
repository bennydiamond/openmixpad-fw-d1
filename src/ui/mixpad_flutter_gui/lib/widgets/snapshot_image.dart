import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// Decoding a picture that changes every second (a camera snapshot), without Flutter's image cache.
///
/// `mixpad_webd` writes each new snapshot to a new file (its name carries a hash of the content), so the image cache
/// would never be asked for an old one again, yet it kept every one of them as a GPU texture until it reached its
/// 100 MiB default. [SnapshotLoader] holds only the picture on show, plus the next one while it is being decoded.
///
/// It decodes each picture at its own size, or at half, a quarter or an eighth of it when that still fills the box:
/// libjpeg-turbo produces those sizes while decoding, at less cost than the full size. Any other size would add a
/// resize on the CPU after the decode, so none is asked for; the GPU scales the picture to the box when drawing it.

/// The decode size for a picture that covers a box of [boxW] x [boxH] physical pixels ([BoxFit.cover]): the smallest
/// of its own size, 1/2, 1/4 and 1/8 of it that still covers the box. The intrinsic size when the box is unknown.
ui.TargetImageSize coverDecodeSize(int width, int height, double boxW, double boxH) {
  if (width <= 0 || height <= 0 || !(boxW > 0) || !(boxH > 0) || !boxW.isFinite || !boxH.isFinite) {
    return const ui.TargetImageSize();
  }
  return _scaledSize(width, height, math.max(boxW / width, boxH / height));
}

/// The decode size for a picture that fits inside a box of [boxW] x [boxH] physical pixels ([BoxFit.contain]): as
/// [coverDecodeSize], the smallest of its own size, 1/2, 1/4 and 1/8 of it that still fills the box one way.
ui.TargetImageSize containDecodeSize(int width, int height, double boxW, double boxH) {
  if (width <= 0 || height <= 0 || !(boxW > 0) || !(boxH > 0) || !boxW.isFinite || !boxH.isFinite) {
    return const ui.TargetImageSize();
  }
  return _scaledSize(width, height, math.min(boxW / width, boxH / height));
}

ui.TargetImageSize _scaledSize(int width, int height, double scale) {
  var d = 1;
  while (d < 8 && 1 / (2 * d) >= scale) {
    d *= 2;
  }
  if (d == 1) return const ui.TargetImageSize();
  // Rounded up, as libjpeg-turbo rounds its scaled sizes: exactly the size it decodes to, so nothing is resized.
  return ui.TargetImageSize(width: (width + d - 1) ~/ d, height: (height + d - 1) ~/ d);
}

/// Picks the decode size from the picture's intrinsic size (read from the file's header, before any decoding).
typedef DecodeSizeFor = ui.TargetImageSize Function(int width, int height);

/// How many times [decodeSnapshotFile] has run, and the decode sizes it picked: lets a test check that a snapshot is
/// decoded once, at the size it is shown.
@visibleForTesting
final List<ui.TargetImageSize> debugSnapshotDecodes = [];

/// Decodes the file at [path] to the size [sizeFor] picks. Throws when the file cannot be read or decoded.
Future<ui.Image> decodeSnapshotFile(String path, DecodeSizeFor sizeFor) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  final ui.ImageDescriptor descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
  } finally {
    buffer.dispose(); // the descriptor keeps its own reference to the bytes
  }
  try {
    final size = sizeFor(descriptor.width, descriptor.height);
    if (kDebugMode) debugSnapshotDecodes.add(size);
    final codec = await descriptor.instantiateCodec(targetWidth: size.width, targetHeight: size.height);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  } finally {
    descriptor.dispose();
  }
}

/// Holds the decoded picture on show ([image]) and decodes the next one when [load] is given a new file or a new
/// decode size. At most two pictures exist at once: the one on show, and the one being decoded. When a newer file
/// arrives during a decode, the decoded picture is already out of date: it is dropped and the newer one decoded.
/// A file that cannot be decoded (webd already replaced it, say) leaves the picture on show as it is.
class SnapshotLoader {
  SnapshotLoader(this._onChange);

  /// Called when [image] or [failed] changed.
  final void Function() _onChange;

  ui.Image? _image;
  bool _failed = false;
  String? _path;
  Object? _sizeKey;
  DecodeSizeFor? _sizeFor;
  bool _busy = false;
  bool _again = false;
  bool _disposed = false;

  /// The picture on show, owned by this loader: a widget that shows it (a [RawImage]) takes its own handle.
  ui.Image? get image => _image;

  /// True when the last file could not be decoded and there is no earlier picture to keep showing.
  bool get failed => _failed && _image == null;

  /// Asks for the file at [path], decoded to the size [sizeFor] picks. [sizeKey] identifies that size (the box it is
  /// for): a call with the same path and key does nothing, so this may be called from `build`.
  void load(String path, Object sizeKey, DecodeSizeFor sizeFor) {
    if (_disposed || (path == _path && sizeKey == _sizeKey)) return;
    _path = path;
    _sizeKey = sizeKey;
    _sizeFor = sizeFor;
    if (_busy) {
      _again = true;
      return;
    }
    _run();
  }

  Future<void> _run() async {
    _busy = true;
    do {
      _again = false;
      final path = _path!;
      final sizeFor = _sizeFor!;
      ui.Image? next;
      try {
        next = await decodeSnapshotFile(path, sizeFor);
      } catch (_) {
        next = null;
      }
      if (_disposed || _again) {
        next?.dispose();
        continue;
      }
      if (next != null) {
        final old = _image;
        _image = next;
        _failed = false;
        old?.dispose();
      } else {
        _failed = true;
      }
      _onChange();
    } while (_again && !_disposed);
    _busy = false;
  }

  void dispose() {
    _disposed = true;
    _image?.dispose();
    _image = null;
  }
}
