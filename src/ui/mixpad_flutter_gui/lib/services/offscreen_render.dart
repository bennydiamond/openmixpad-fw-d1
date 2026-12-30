import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Draws [widget] in a render tree of its own, which is never attached to the screen, and returns it as a PNG.
///
/// [widget] gets tight constraints of exactly [size] (logical pixels) and must bring its own Directionality, MediaQuery
/// and Theme, because nothing above it is inherited. The picture is [size] times [pixelRatio] pixels. Returns null when
/// the picture could not be made. Everything it creates is released before it returns.
Future<Uint8List?> renderWidgetToPng(Widget widget, {required Size size, double pixelRatio = 2.0}) async {
  final constraints = BoxConstraints.tight(size);
  final boundary = RenderRepaintBoundary();
  final renderView = RenderView(
    view: WidgetsBinding.instance.platformDispatcher.views.first,
    configuration: ViewConfiguration(
      physicalConstraints: constraints,
      logicalConstraints: constraints,
      devicePixelRatio: 1.0,
    ),
    child: boundary,
  );
  final pipelineOwner = PipelineOwner();
  final buildOwner = BuildOwner(focusManager: FocusManager());
  RenderObjectToWidgetElement<RenderBox>? root;
  try {
    pipelineOwner.rootNode = renderView;
    renderView.prepareInitialFrame();
    root = RenderObjectToWidgetAdapter<RenderBox>(container: boundary, child: widget).attachToRenderTree(buildOwner);
    // Two rounds: builders that run during layout (LayoutBuilder and the like) can ask for another build.
    for (var i = 0; i < 2; i++) {
      buildOwner.buildScope(root);
      pipelineOwner.flushLayout();
      pipelineOwner.flushCompositingBits();
      pipelineOwner.flushPaint();
      buildOwner.finalizeTree();
    }
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } catch (_) {
    return null;
  } finally {
    if (root != null) {
      RenderObjectToWidgetAdapter<RenderBox>(container: boundary).attachToRenderTree(buildOwner, root);
      // The line above only marks the root: without this build the old widgets stay mounted, and their animations run on.
      buildOwner.buildScope(root);
      buildOwner.finalizeTree();
    }
    pipelineOwner.rootNode = null;
    renderView.dispose();
    buildOwner.focusManager.dispose();
  }
}
