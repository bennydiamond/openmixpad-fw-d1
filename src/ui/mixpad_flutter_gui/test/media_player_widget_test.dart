import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/media_player_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  HaEntityState makePlayer({
    String state = 'playing',
    String? picturePath,
    Map<String, dynamic> extra = const {},
  }) {
    return HaEntityState(
      entityId: 'media_player.kitchen',
      name: 'Kitchen',
      state: state,
      attributes: {
        'media_title': 'Blue in Green',
        'media_artist': 'Miles Davis',
        'media_album_name': 'Kind of Blue',
        'volume_level': 0.4,
        'source': 'Radio',
        'app_name': 'Spotify',
        ...extra,
      },
      picturePath: picturePath,
    );
  }

  Widget host(WidgetSize size, HaEntityState ent) {
    final page = PageConfig(
      id: 'p_media',
      title: size == WidgetSize.large ? '' : 'Music',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'media_player', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haEntities: {ent.entityId: ent}, haConnected: true),
          ),
        ),
      ),
    );
  }

  testWidgets('MediaPlayerCard renders 1u, 2u and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(host(size, makePlayer()));
      await tester.pump();
      expect(find.byKey(const Key('media_player_card')), findsOneWidget);
      expect(find.text('Kitchen'), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(find.text('Blue in Green'), findsOneWidget); // the track replaces the state while it plays
        expect(find.text(haWord('media_player', 'playing')), findsNothing);
      } else {
        expect(find.text(haWord('media_player', 'playing')), findsOneWidget);
        expect(find.text('Blue in Green'), findsOneWidget);
        expect(find.text('Miles Davis'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('the state is shown, never the stale track, when paused or off', (tester) async {
    await tester.pumpWidget(host(WidgetSize.small, makePlayer(state: 'paused')));
    await tester.pump();
    expect(find.text(haWord('media_player', 'paused')), findsOneWidget);
    expect(find.text('Blue in Green'), findsNothing);

    await tester.pumpWidget(host(WidgetSize.medium, makePlayer(state: 'off')));
    await tester.pump();
    expect(find.text('Off'), findsOneWidget);
    expect(find.byKey(const Key('media_card_title')), findsNothing);
    expect(find.byKey(const Key('media_card_artist')), findsNothing);
  });

  testWidgets('album art fills the 2u and 3u cards and stays small at 1u', (tester) async {
    final dir = Directory.systemTemp.createTempSync('media_art_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/art.png')
      ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ));
    final sizes = <WidgetSize, double>{};
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(host(size, makePlayer(picturePath: file.path)));
      await tester.pump();
      expect(find.byKey(const Key('media_art')), findsOneWidget);
      expect(tester.takeException(), isNull);
      sizes[size] = tester.getSize(find.byKey(const Key('media_art'))).width;
    }
    expect(sizes[WidgetSize.small]!, inInclusiveRange(28, 46));
    expect(sizes[WidgetSize.medium]!, greaterThan(46));
    expect(sizes[WidgetSize.large]!, greaterThan(sizes[WidgetSize.medium]!));
  });

  testWidgets('tapping opens a popup with album, volume, source and app', (tester) async {
    await tester.pumpWidget(host(WidgetSize.medium, makePlayer()));
    await tester.pump();
    await tester.tap(find.byKey(const Key('media_player_card')));
    // pumpAndSettle would never return: in tests every glyph is a full em wide, so the titles overflow and their
    // marquees animate for ever.
    await tester.pump(); // the route is pushed
    await tester.pump(const Duration(milliseconds: 400)); // and its transition runs

    expect(find.byKey(const Key('media_player_details_popup')), findsOneWidget);
    expect(find.text('Kind of Blue'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.text('Radio'), findsOneWidget);
    expect(find.text('Spotify'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing); // no progress bar

    await tester.tap(find.byKey(const Key('media_player_popup_close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('media_player_details_popup')), findsNothing);
  });

  testWidgets('the popup shows shuffle and repeat only when they are on', (tester) async {
    Future<void> openPopup(HaEntityState ent) async {
      await tester.pumpWidget(host(WidgetSize.medium, ent));
      await tester.pump();
      await tester.tap(find.byKey(const Key('media_player_card')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('media_player_details_popup')), findsOneWidget);
    }

    await openPopup(makePlayer(extra: {'shuffle': true, 'repeat': 'all'}));
    expect(find.byKey(const Key('media_popup_modes')), findsOneWidget);
    expect(find.text(t('media.shuffle')), findsOneWidget);
    expect(find.text('All'), findsOneWidget); // "Repeat all" shortens when shuffle is on too
    await tester.pump(const Duration(seconds: 13)); // let the inactivity timer close it

    await openPopup(makePlayer(extra: {'shuffle': false, 'repeat': 'off'}));
    expect(find.byKey(const Key('media_popup_modes')), findsNothing);
    await tester.pump(const Duration(seconds: 13));

    await openPopup(makePlayer()); // a player that reports neither
    expect(find.byKey(const Key('media_popup_modes')), findsNothing);
    await tester.pump(const Duration(seconds: 13));
  });

  test('mediaPlayerModes lists what is switched on', () {
    List<String> labels(Map<String, dynamic> a) => mediaPlayerModes(a).map((m) => m.label).toList();
    expect(labels({'shuffle': true, 'repeat': 'one'}), [t('media.shuffle'), t('media.repeat_one')]);
    expect(labels({'shuffle': false, 'repeat': 'all'}), [t('media.repeat_all')]);
    expect(labels({'shuffle': true, 'repeat': 'off'}), [t('media.shuffle')]);
    expect(labels({'repeat': 'on'}), [t('media.repeat')]);
    expect(labels({}), isEmpty);
  });

  testWidgets('a long player name scrolls in the popup header', (tester) async {
    const longName = 'Living room Sonos Arc soundbar with a very long friendly name';
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 170,
          height: 320,
          child: MediaPlayerDetailsPopup(
            title: longName,
            entity: makePlayer(),
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
        ),
      ),
    );
    await tester.pump();
    final first = tester.getTopLeft(find.text(longName)).dx;
    await tester.pump(const Duration(seconds: 2));
    expect(tester.getTopLeft(find.text(longName)).dx, lessThan(first));
    await tester.pump(const Duration(seconds: 13)); // let the inactivity timer close it
  });

  testWidgets('a TV show shows the series, then season, episode and title', (tester) async {
    final show = makePlayer(extra: {
      'media_series_title': 'House of Cards',
      'media_season': 1,
      'media_episode': 2,
      'media_title': 'Chapter 2',
      'media_artist': null,
    });
    await tester.pumpWidget(host(WidgetSize.medium, show));
    await tester.pump();
    expect(find.byKey(const Key('media_card_title')), findsOneWidget);
    expect(find.text('House of Cards'), findsOneWidget);
    expect(find.text('S1 · E2 · Chapter 2'), findsOneWidget);

    await tester.tap(find.byKey(const Key('media_player_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Sound mode'), findsNothing); // sound mode is not shown in the popup
    await tester.pump(const Duration(seconds: 13));
  });

  test('planMediaPopup keeps what is playing, then adds the rest in priority order while it fits', () {
    MediaPopupPlan plan(
      double h, {
      bool title = true,
      bool secondary = true,
      bool volume = true,
      int modes = 2,
      bool album = true,
      bool source = true,
      bool app = true,
    }) =>
        planMediaPopup(h,
            hasTitle: title,
            hasSecondary: secondary,
            hasVolume: volume,
            modeCount: modes,
            hasAlbum: album,
            hasSource: source,
            hasApp: app);

    // About what the 170x320 screen leaves: volume and shuffle/repeat (one line) come first, then as much as fits.
    var p = plan(246);
    expect([p.volume, p.modes, p.album, p.source, p.app], [true, true, true, false, false]);
    expect(p.art, greaterThanOrEqualTo(kPopupMinArt));

    // With more room everything fits and the art stops at its maximum.
    p = plan(400);
    expect([p.volume, p.modes, p.album, p.source, p.app], everyElement(isTrue));
    expect(p.art, kPopupMaxArt);

    // A player with fewer things shows all of them (YouTube: volume and app, no artist or modes).
    p = plan(246, secondary: false, modes: 0, album: false, source: false);
    expect([p.volume, p.app], everyElement(isTrue));

    // Strict priority: when one does not fit, nothing of lower priority appears above the gap.
    p = plan(180, modes: 1); // volume fits (needs 175), the pills (217) do not
    expect(p.volume, isTrue);
    expect(p.modes, isFalse);
    expect([p.album, p.source, p.app], everyElement(isFalse));

    // Volume is first: with very little room it is the only optional thing left, or none at all.
    p = plan(120);
    expect(p.volume, isFalse);
    expect(p.art, greaterThan(0));
  });

  testWidgets('shuffle and repeat share one line and never clip, even on a narrow popup', (tester) async {
    for (final width in [170.0, 120.0]) {
      await tester.pumpWidget(
        MaterialApp(
          // Center: MaterialApp forces its home to fill the window, so the SizedBox needs a Center to be obeyed.
          home: Center(
            child: SizedBox(
              width: width,
              height: 320,
              child: MediaPlayerDetailsPopup(
                title: 'Kitchen',
                entity: makePlayer(extra: {'shuffle': true, 'repeat': 'one'}),
                accentColor: Colors.white,
                hasCustomAccent: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(t('media.shuffle')), findsOneWidget);
      expect(find.text('One'), findsOneWidget); // "Repeat one" shortens when both are on
      final shuffleY = tester.getCenter(find.text(t('media.shuffle'))).dy;
      expect(tester.getCenter(find.text('One')).dy, closeTo(shuffleY, 1), reason: 'same line at $width px');
      expect(tester.getSize(find.byKey(const Key('media_popup_modes'))).width, lessThanOrEqualTo(width));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 13));
    }

    // Alone, the repeat pill keeps its full name.
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: MediaPlayerDetailsPopup(
              title: 'Kitchen',
              entity: makePlayer(extra: {'shuffle': false, 'repeat': 'all'}),
              accentColor: Colors.white,
              hasCustomAccent: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(t('media.repeat_all')), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('the popup is one page: nothing scrolls, nothing overflows, volume is there', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: MediaPlayerDetailsPopup(
              title: 'Bedroom',
              entity: makePlayer(extra: {
                'shuffle': true,
                'repeat': 'all',
              }),
              accentColor: Colors.white,
              hasCustomAccent: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.byKey(const Key('media_popup_volume')), findsOneWidget);
    expect(find.byKey(const Key('media_popup_modes')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('a row label is never cut when the line has room for it', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 340, // generous: the test font is wide, this stands in for the real 170 px screen
            height: 600,
            child: MediaPlayerDetailsPopup(
              title: 'Kitchen',
              entity: makePlayer(),
              accentColor: Colors.white,
              hasCustomAccent: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final label = tester.widget<Text>(find.text(t('media.source')));
    final painter = TextPainter(
      text: TextSpan(text: t('media.source'), style: label.style),
      textDirection: TextDirection.ltr,
    )..layout();
    // The theme adds a little letter spacing, so the Text is a touch wider than the bare painter, never narrower.
    expect(tester.getSize(find.text(t('media.source'))).width, greaterThanOrEqualTo(painter.width - 0.5),
        reason: 'label not truncated');
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  test('mediaPlayerHeadline and icons', () {
    var h = mediaPlayerHeadline({'media_title': 'Song', 'media_artist': 'Band'});
    expect((h.primary, h.secondary), ('Song', 'Band'));
    h = mediaPlayerHeadline({
      'media_series_title': 'Show',
      'media_season': 3,
      'media_episode': 7.0,
      'media_title': 'Pilot',
    });
    expect((h.primary, h.secondary), ('Show', 'S3 · E7 · Pilot'));
    h = mediaPlayerHeadline({'media_series_title': 'Show', 'media_title': 'Pilot'});
    expect(h.secondary, 'Pilot');
    h = mediaPlayerHeadline({'media_series_title': 'Show'});
    expect((h.primary, h.secondary), ('Show', ''));
    expect(mediaPlayerHeadline({}).primary, '');
    expect(mediaPlayerHeadline({'media_content_id': 'http://192.168.1.10:8123/local/test_chime.mp3?token=abc'}).primary,
        'test_chime.mp3');

    expect(mediaPlayerStatusIcon('playing'), Icons.music_note);
    expect(mediaPlayerStatusIcon('playing', contentType: 'movie'), Icons.movie_outlined);
    expect(mediaPlayerStatusIcon('playing', contentType: 'music'), Icons.music_note);
    expect(mediaPlayerStatusIcon('playing', deviceClass: 'tv', contentType: 'music'), Icons.tv);
    expect(mediaPlayerStatusIcon('idle', deviceClass: 'tv'), Icons.tv);
    expect(mediaPlayerStatusIcon('idle'), Icons.speaker_outlined);
    expect(mediaPlayerStatusIcon('off', deviceClass: 'tv'), Icons.power_settings_new);
    expect(mediaPlayerStatusIcon('paused', deviceClass: 'tv'), Icons.pause_circle_outline);
  });

  test('media player helpers', () {
    expect(mediaPlayerStatusLabel('playing'), haWord('media_player', 'playing'));
    expect(mediaPlayerStatusLabel('unavailable'), t('state.unavailable'));
    expect(mediaPlayerStatusColor('playing'), const Color(0xFF34D399));
    expect(mediaPlayerStatusColor('paused'), const Color(0xFFFF9500));
    expect(mediaPlayerStatusColor('buffering'), const Color(0xFF38BDF8));
    expect(mediaPlayerStatusColor('idle'), const Color(0xFF94A3B8));
    expect(mediaPlayerStatusColor('off'), const Color(0xFF64748B));
    expect(mediaPlayerIsActive('playing'), isTrue);
    expect(mediaPlayerIsActive('idle'), isFalse);
    expect(mediaPlayerVolumeText({'volume_level': 0.456}), '46%');
    expect(mediaPlayerVolumeText({'volume_level': 0.5, 'is_volume_muted': true}), t('media.muted'));
    expect(mediaPlayerVolumeText({}), '');
  });

  testWidgets('Controllable MediaPlayerCard tap opens popup and long press toggles play/pause', (tester) async {
    int playPauseCalls = 0;
    final controls = MediaPlayerControls(
      onPlayPause: () => playPauseCalls++,
      onStop: () {},
      onVolumeSet: (_) {},
      onMuteToggle: (_) {},
    );
    final ent = HaEntityState(
      entityId: 'local.media_player',
      state: 'playing',
      name: 'Speaker',
      deviceClass: 'speaker',
      attributes: const {
        'media_title': 'Morning Jazz',
        'media_artist': 'Miles',
        'volume_level': 0.65,
        'is_volume_muted': false,
      },
    );

    // 1u, 2u, and 3u: no inline play/pause button, tap opens popup, long press toggles play/pause.
    for (final entry in [(WidgetSize.small, 100.0), (WidgetSize.medium, 204.0), (WidgetSize.large, 308.0)]) {
      final before = playPauseCalls;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 154,
              height: entry.$2,
              child: MediaPlayerCard(
                slot: SlotConfig(entityId: 'openmixpad.media_player', widgetType: 'local_control', size: entry.$1),
                entity: ent,
                accentColor: const Color(0xFF34D399),
                hasCustomAccent: false,
                isUnlisted: false,
                controls: controls,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const Key('media_card_play_pause')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.longPress(find.byKey(const Key('media_player_card')));
      await tester.pump();
      expect(playPauseCalls, before + 1);
      expect(find.byKey(const Key('media_player_details_popup')), findsNothing);

      await tester.tap(find.byKey(const Key('media_player_card')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const Key('media_player_details_popup')), findsOneWidget);
      await tester.tap(find.byKey(const Key('media_player_popup_close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }
  });

  testWidgets('Controllable MediaPlayerDetailsPopup opens on playback, swipes left to volume and right to other',
      (tester) async {
    int playPauseCount = 0;
    int stopCount = 0;
    int nextCount = 0;
    int prevCount = 0;
    int repeatCount = 0;
    bool? lastShuffle;
    bool? lastMuted;
    double? lastVolume;

    final controls = MediaPlayerControls(
      onPlayPause: () => playPauseCount++,
      onStop: () => stopCount++,
      onVolumeSet: (v) => lastVolume = v,
      onMuteToggle: (m) => lastMuted = m,
      onNext: () => nextCount++,
      onPrevious: () => prevCount++,
      onShuffleToggle: (s) => lastShuffle = s,
      onRepeatCycle: () => repeatCount++,
      canNext: true,
      canPrevious: true,
      canShuffle: true,
      canRepeat: true,
    );
    final ent = HaEntityState(
      entityId: 'local.media_player',
      state: 'playing',
      name: 'Speaker',
      deviceClass: 'speaker',
      attributes: const {
        'media_title': 'Track One',
        'volume_level': 0.5,
        'is_volume_muted': false,
        'shuffle': false,
        'repeat': 'off',
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 170,
          height: 320,
          child: MediaPlayerDetailsPopup(
            title: 'Speaker',
            entity: ent,
            accentColor: const Color(0xFF34D399),
            hasCustomAccent: false,
            controls: controls,
          ),
        ),
      ),
    ));
    await tester.pump();

    // Opens on center playback page: Play/Pause (bigger) above Prev/Next (smaller).
    expect(find.byKey(const Key('media_popup_playback_page')), findsOneWidget);
    final playSize = tester.getSize(find.byKey(const Key('media_popup_play_pause')));
    final prevSize = tester.getSize(find.byKey(const Key('media_popup_prev')));
    final playCenter = tester.getCenter(find.byKey(const Key('media_popup_play_pause')));
    final prevCenter = tester.getCenter(find.byKey(const Key('media_popup_prev')));
    expect(playSize.width, greaterThan(prevSize.width));
    expect(playCenter.dy, lessThan(prevCenter.dy));

    await tester.tap(find.byKey(const Key('media_popup_play_pause')));
    await tester.tap(find.byKey(const Key('media_popup_prev')));
    await tester.tap(find.byKey(const Key('media_popup_next')));
    expect(playPauseCount, 1);
    expect(prevCount, 1);
    expect(nextCount, 1);

    // Swiping right reveals left page (volume + mute) and does NOT exit popup.
    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(120, 0), 800);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const Key('media_player_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('media_popup_volume_page')), findsOneWidget);
    await tester.tap(find.byKey(const Key('media_popup_mute')));
    await tester.pump();
    expect(lastMuted, isTrue);
    await tester.tap(find.byKey(const Key('media_popup_vol_up')));
    await tester.pump();
    expect(lastVolume, closeTo(0.55, 0.001));
    await tester.tap(find.byKey(const Key('media_popup_vol_down')));
    await tester.pump();
    expect(lastVolume, closeTo(0.50, 0.001));

    // Verify 5% snap helpers from non-divisible values (62 -> 65 / 60).
    expect(stepVolumeUpPct(62), 65);
    expect(stepVolumeDownPct(62), 60);
    expect(stepVolumeUpPct(65), 70);
    expect(stepVolumeDownPct(65), 60);
    expect(stepVolumeUpPct(100), 100);
    expect(stepVolumeDownPct(0), 0);

    // Holding volume up continuously increases volume until released.
    final g = await tester.startGesture(tester.getCenter(find.byKey(const Key('media_popup_vol_up'))));
    await tester.pump(const Duration(milliseconds: 700));
    await g.up();
    await tester.pump();
    expect(lastVolume!, greaterThanOrEqualTo(0.60));

    // Swipe left twice to reach right page (shuffle, repeat, stop) without exiting popup.
    await tester.fling(find.byKey(const Key('media_popup_ctrl_vol_text')), const Offset(-120, 0), 800);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(-120, 0), 800);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const Key('media_player_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('media_popup_other_page')), findsOneWidget);

    await tester.tap(find.byKey(const Key('media_popup_shuffle')));
    await tester.tap(find.byKey(const Key('media_popup_repeat')));
    await tester.tap(find.byKey(const Key('media_popup_stop')));
    expect(lastShuffle, isTrue);
    expect(repeatCount, 1);
    expect(stopCount, 1);

    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('read-only progress renders on 1u, 2u, 3u cards and playback popup', (tester) async {
    final ent = HaEntityState(
      entityId: 'local.media_player',
      state: 'playing',
      name: 'Speaker',
      deviceClass: 'speaker',
      attributes: const {
        'media_title': 'Time Track',
        'media_artist': 'Artist',
        'media_duration': 200.0,
        'media_position': 50.0,
      },
    );

    Widget wrapCard(WidgetSize size, {MediaPlayerControls? controls}) {
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: size == WidgetSize.medium ? 118 : 240,
              height: size == WidgetSize.small ? 78 : (size == WidgetSize.medium ? 150 : 260),
              child: MediaPlayerCard(
                slot: SlotConfig(widgetType: 'local_media', entityId: 'local.media_player', size: size),
                entity: ent,
                accentColor: const Color(0xFF34D399),
                hasCustomAccent: false,
                isUnlisted: false,
                controls: controls,
              ),
            ),
          ),
        ),
      );
    }

    // 1u: left-to-right colored backdrop fill.
    await tester.pumpWidget(wrapCard(WidgetSize.small));
    expect(find.byKey(const Key('media_card_progress_fill')), findsOneWidget);
    expect(find.byKey(const Key('media_card_progress')), findsNothing);

    // 2u: thin progress bar without time labels.
    await tester.pumpWidget(wrapCard(WidgetSize.medium));
    expect(find.byKey(const Key('media_card_progress')), findsOneWidget);
    expect(find.text('0:50'), findsNothing);

    // 3u: progress bar with elapsed and duration labels.
    await tester.pumpWidget(wrapCard(WidgetSize.large));
    expect(find.byKey(const Key('media_card_progress')), findsOneWidget);
    expect(find.text('0:50'), findsOneWidget);
    expect(find.text('3:20'), findsOneWidget);

    // Popup: progress bar under prev and next buttons.
    await tester.pumpWidget(wrapCard(
      WidgetSize.medium,
      controls: MediaPlayerControls(
        canPlayPause: true,
        canPrevious: true,
        canNext: true,
        onPlayPause: () {},
        onPrevious: () {},
        onNext: () {},
      ),
    ));
    await tester.tap(find.byKey(const Key('media_player_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const Key('media_popup_progress')), findsOneWidget);
    expect(find.text('0:50'), findsOneWidget);
    expect(find.text('3:20'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('media_popup_progress'))).dy,
      greaterThan(tester.getBottomLeft(find.byKey(const Key('media_popup_prev'))).dy),
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('remote capability matrices: single-track, volume_step-only, AVR sources, and ha_sensor vs ha_control',
      (tester) async {
    // 1. Single-track player: playback page only, no prev/next/volume.
    final singleTrack = HaEntityState(
      entityId: 'media_player.single',
      name: 'Single',
      state: 'playing',
      controllable: true,
      capabilities: {'play', 'pause'},
    );
    final dispatched = <(String, Map<String, dynamic>)>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 200,
          child: MediaPlayerCard(
            slot: SlotConfig(entityId: 'media_player.single', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: singleTrack,
            accentColor: const Color(0xFF34D399),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: MediaPlayerControls.forHaEntity(singleTrack, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('media_player_card')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('media_popup_playback_page')), findsOneWidget);
    expect(find.byKey(const Key('media_popup_play_pause')), findsOneWidget);
    expect(find.byKey(const Key('media_popup_prev')), findsNothing);
    expect(find.byKey(const Key('media_popup_next')), findsNothing);
    expect(find.byKey(const Key('media_popup_volume_page')), findsNothing);
    await tester.tap(find.byKey(const Key('media_popup_play_pause')));
    expect(dispatched.last.$1, 'media_pause');
    await tester.pump(const Duration(seconds: 13));

    // 2. volume_step-only device with dB level and missing volume_level.
    expect(formatRemoteVolumeText({'volume_db': -18}), '-18 dB');
    expect(formatRemoteVolumeText({'sound_level': 14, 'volume_unit': 'steps'}), '14 steps');
    expect(formatRemoteVolumeText({}), '--');

    final stepEnt = HaEntityState(
      entityId: 'media_player.avr',
      name: 'AVR',
      state: 'playing',
      controllable: true,
      capabilities: {'play', 'pause', 'volume_step', 'volume_mute', 'select_source', 'select_sound_mode'},
      attributes: {
        'volume_db': -18,
        'source': 'HDMI 1',
        'source_list': ['HDMI 1', 'Spotify'],
        'sound_mode': 'Movie',
        'sound_mode_list': ['Movie', 'Music'],
      },
    );
    dispatched.clear();
    final notifier = ValueNotifier<Map<String, HaEntityState>>({'media_player.avr': stepEnt});
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 200,
          child: MediaPlayerCard(
            slot: SlotConfig(entityId: 'media_player.avr', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: stepEnt,
            accentColor: const Color(0xFF34D399),
            hasCustomAccent: false,
            isUnlisted: false,
            entityListenable: notifier,
            controls: MediaPlayerControls.forHaEntity(stepEnt, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('media_player_card')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Swipe left to Volume page (index 0).
    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(120, 0), 800);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('-18 dB'), findsOneWidget);
    await tester.tap(find.byKey(const Key('media_popup_vol_up')));
    expect(dispatched.last.$1, 'volume_up');

    // Capability snapshot stability: changing entity capabilities while open keeps PageView stable.
    notifier.value = {
      'media_player.avr': HaEntityState(
        entityId: 'media_player.avr',
        name: 'AVR',
        state: 'playing',
        controllable: true,
        capabilities: {'play'},
        attributes: stepEnt.attributes,
      ),
    };
    await tester.pump();
    expect(find.byKey(const Key('media_popup_volume_page')), findsOneWidget);

    // Swipe to Source and Sound Mode pages.
    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(-120, 0), 800);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(-120, 0), 800);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(-120, 0), 800);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('media_popup_source_page')), findsOneWidget);
    await tester.tap(find.text('Spotify'));
    expect(dispatched.last.$1, 'select_source');
    expect(dispatched.last.$2, {'source': 'Spotify'});

    await tester.fling(find.byKey(const Key('media_popup_pageview')), const Offset(-120, 0), 800);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('media_popup_sound_mode_page')), findsOneWidget);
    await tester.tap(find.text('Music'));
    expect(dispatched.last.$1, 'select_sound_mode');
    expect(dispatched.last.$2, {'sound_mode': 'Music'});
    await tester.pump(const Duration(seconds: 13));

    // 3. ha_sensor slot stays read-only even when entity.controllable == true.
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 480,
          height: 480,
          child: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p1',
              title: 'P1',
              layout: SlotLayout.widgets,
              slots: [SlotConfig(entityId: 'media_player.avr', widgetType: 'ha_sensor', size: WidgetSize.medium)],
            ),
            haEntities: {'media_player.avr': stepEnt},
            haConnected: true,
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('media_player_card')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('media_popup_pageview')), findsNothing);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('remote popup refreshes play/pause action when entity state changes while open', (tester) async {
    final dispatched = <String>[];
    final playing = HaEntityState(
      entityId: 'media_player.living_room',
      state: 'playing',
      name: 'Living Room',
      controllable: true,
      capabilities: const {'play', 'pause'},
      attributes: const {'media_title': 'Song'},
    );
    final paused = HaEntityState(
      entityId: 'media_player.living_room',
      state: 'paused',
      name: 'Living Room',
      controllable: true,
      capabilities: const {'play', 'pause'},
      attributes: const {'media_title': 'Song'},
    );
    final notifier = ValueNotifier<Map<String, HaEntityState>>({'media_player.living_room': playing});

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaPlayerDetailsPopup(
          title: 'Living Room',
          entity: playing,
          accentColor: Colors.blue,
          hasCustomAccent: false,
          entityListenable: notifier,
          controls: MediaPlayerControls.forHaEntity(playing, dispatch: (svc, _) => dispatched.add(svc)),
        ),
      ),
    ));

    await tester.tap(find.byKey(const Key('media_popup_play_pause')));
    expect(dispatched, ['media_pause']);

    notifier.value = {'media_player.living_room': paused};
    await tester.pump();
    await tester.tap(find.byKey(const Key('media_popup_play_pause')));
    expect(dispatched, ['media_pause', 'media_play']);

    // Losing remote controllability drops controls and closes the pushed popup route.
    notifier.value = {
      'media_player.living_room': HaEntityState(
        entityId: 'media_player.living_room',
        state: 'paused',
        name: 'Living Room',
        controllable: false,
        capabilities: const {'play', 'pause'},
        attributes: const {'media_title': 'Song'},
      ),
    };
    await tester.pump();
    expect(find.byKey(const Key('media_popup_play_pause')), findsNothing);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('1u controllable media player shows top-right popup indicator and ha_sensor hides it', (tester) async {
    final ent = HaEntityState(
      entityId: 'media_player.living_room',
      state: 'playing',
      name: 'Living Room',
      controllable: true,
      capabilities: const {'play', 'pause'},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 152,
          height: 100,
          child: MediaPlayerCard(
            slot: SlotConfig(entityId: 'media_player.living_room', widgetType: 'ha_control', size: WidgetSize.small),
            entity: ent,
            accentColor: const Color(0xFF34D399),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: MediaPlayerControls.forHaEntity(ent, dispatch: (_, __) {}),
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('media_card_more_icon')), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 152,
          height: 100,
          child: MediaPlayerCard(
            slot: SlotConfig(entityId: 'media_player.living_room', widgetType: 'ha_sensor', size: WidgetSize.small),
            entity: ent,
            accentColor: const Color(0xFF34D399),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: null,
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('media_card_more_icon')), findsNothing);
    expect(find.byKey(const Key('media_card_info_icon')), findsOneWidget);
  });
}
