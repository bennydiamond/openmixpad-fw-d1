import 'package:flutter/foundation.dart';

/// Whether the video player has the screen. `main.dart` keeps it up to date from the media state `mixpad_uid` sends;
/// a camera popup watches it to know that the stream it asked for has started.
final ValueNotifier<bool> videoActiveNotifier = ValueNotifier<bool>(false);
