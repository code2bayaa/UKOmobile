import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:uko_mobile/core/env.dart';
import 'package:uko_mobile/core/theme.dart';
import 'package:uko_mobile/screens/video/collection.dart';
import 'package:uko_mobile/screens/video/player_shared.dart';

void main() {
  testWidgets('PlayerSeekBar matches speed.dart dark bar and formatting', (tester) async {
    double? endedValue;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerSeekBar(
            width: 800,
            currentTimeMs: 65500,
            durationMs: 3723500,
            onChangeStart: (_) {},
            onChanged: (_) {},
            onChangeEnd: (v) => endedValue = v,
          ),
        ),
      ),
    );

    expect(find.text('00:01:05'), findsOneWidget);
    expect(find.text('1:02:03'), findsOneWidget);

    final container = tester.widget<Container>(find.byType(Container).first);
    final decoration = container.decoration as BoxDecoration;
    expect(decoration.color, Colors.black.withValues(alpha: 0.7));
    expect(decoration.borderRadius, BorderRadius.circular(6));

    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.activeColor, const Color(0xFFE50914));
    expect(slider.inactiveColor, const Color(0xFF555555));
    expect(slider.thumbColor, const Color(0xFFE50914));
    expect(endedValue, isNull);
  });

  testWidgets('PlayerHidePill and PlayerRoundButton invoke callbacks', (tester) async {
    var hiddenTapped = false;
    var roundTapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              PlayerHidePill(onTap: () => hiddenTapped = true),
              PlayerRoundButton(
                width: 800,
                onTap: () => roundTapped = true,
                child: const Icon(Icons.play_circle_outline),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Hide'), findsOneWidget);
    final hideContainer = tester.widget<Container>(
      find.descendant(of: find.byType(PlayerHidePill), matching: find.byType(Container)),
    );
    final hideDeco = hideContainer.decoration as BoxDecoration;
    expect((hideDeco.border as Border).top.color, UkoColors.yellow);

    await tester.tap(find.byType(PlayerHidePill));
    await tester.tap(find.byType(PlayerRoundButton));
    expect(hiddenTapped, isTrue);
    expect(roundTapped, isTrue);
  });

  group('ActivePlayerRegistry', () {
    tearDown(() async {
      await ActivePlayerRegistry.instance.closeActive();
    });

    test('register, stale unregister, and closeActive stop and clear handle', () async {
      var closedCount = 0;
      final token1 = ActivePlayerRegistry.instance.register(
        ActivePlayerHandle(stopAndClose: () => closedCount += 1),
      );
      expect(ActivePlayerRegistry.instance.hasActive, isTrue);

      final token2 = ActivePlayerRegistry.instance.register(
        ActivePlayerHandle(stopAndClose: () => closedCount += 10),
      );

      // Stale token unregister should not affect newer active handle.
      ActivePlayerRegistry.instance.unregister(token1);
      expect(ActivePlayerRegistry.instance.hasActive, isTrue);

      await ActivePlayerRegistry.instance.closeActive();
      expect(closedCount, 10);
      expect(ActivePlayerRegistry.instance.hasActive, isFalse);

      // Subsequent closeActive and unregister are safe no-ops.
      await ActivePlayerRegistry.instance.closeActive();
      ActivePlayerRegistry.instance.unregister(token2);
      expect(closedCount, 10);
      expect(ActivePlayerRegistry.instance.hasActive, isFalse);
    });

    test('closeActive catches errors thrown by stopAndClose and still clears state', () async {
      ActivePlayerRegistry.instance.register(
        ActivePlayerHandle(stopAndClose: () => throw StateError('boom')),
      );
      expect(ActivePlayerRegistry.instance.hasActive, isTrue);

      await ActivePlayerRegistry.instance.closeActive();
      expect(ActivePlayerRegistry.instance.hasActive, isFalse);
    });
    test('destroyOnDispose clears matching token and ignores stale token', () {
      final token1 = ActivePlayerRegistry.instance.register(
        ActivePlayerHandle(stopAndClose: () {}),
      );
      final token2 = ActivePlayerRegistry.instance.register(
        ActivePlayerHandle(stopAndClose: () {}),
      );
      ActivePlayerRegistry.instance.destroyOnDispose(token1);
      expect(ActivePlayerRegistry.instance.hasActive, isTrue);

      ActivePlayerRegistry.instance.destroyOnDispose(token2);
      expect(ActivePlayerRegistry.instance.hasActive, isFalse);
    });
  });

  test('encodeCollectionIndex encodes first occurrence of digits 0-9', () {
    expect(encodeCollectionIndex(0), 'a');
    expect(encodeCollectionIndex(11), 'b1');
    expect(encodeCollectionIndex(100), 'ba0');
  });

  test('Api.destroyToken and Api.resetClientLive return strings cleanly', () {
    expect(Api.destroyToken, isA<String>());
    expect(Api.resetClientLive, isA<String>());
  });

  group('Audio track helpers & PlayerAudioTrackButton', () {
    final auto = AudioTrack.auto();
    final none = AudioTrack.no();
    const eng = AudioTrack('1', 'English', 'eng', channels: '5.1', isDefault: true);
    const jpn = AudioTrack('2', 'Japanese', 'jpn', channels: '2.0');
    const spa = AudioTrack('3', null, null);

    test('selectableAudioTracks filters out auto and no sentinels', () {
      final result = selectableAudioTracks([auto, none, eng, jpn]);
      expect(result.map((t) => t.id).toList(), ['1', '2']);
    });

    test('nextAudioTrack returns null for <2 tracks and cycles through multiple tracks', () {
      expect(nextAudioTrack([eng], eng), isNull);
      // When mpv reports auto, starts from default track (eng -> jpn)
      expect(nextAudioTrack([eng, jpn, spa], auto)?.id, '2');
      expect(nextAudioTrack([eng, jpn, spa], jpn)?.id, '3');
      expect(nextAudioTrack([eng, jpn, spa], spa)?.id, '1');
    });

    test('formatAudioTrackLabel formats metadata with sensible fallbacks', () {
      expect(formatAudioTrackLabel(eng, 0), 'ENG - English (5.1)');
      expect(formatAudioTrackLabel(jpn, 1), 'JPN - Japanese (2.0)');
      expect(formatAudioTrackLabel(spa, 2), 'Audio 3');
      const dupLang = AudioTrack('4', 'eng', 'eng');
      expect(formatAudioTrackLabel(dupLang, 3), 'ENG');
    });

    testWidgets('PlayerAudioTrackButton hides for single track and toggles/picks for multiple', (tester) async {
      var toggled = 0;
      var picked = 0;

      // Single audio track -> button is hidden
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerAudioTrackButton(
              width: 800,
              tracks: const [eng],
              currentTrack: eng,
              onToggle: () => toggled++,
              onPick: () => picked++,
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.audiotrack), findsNothing);

      // Multiple audio tracks -> button renders badge and responds to tap & long-press
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerAudioTrackButton(
              width: 800,
              tracks: const [eng, jpn],
              currentTrack: jpn,
              onToggle: () => toggled++,
              onPick: () => picked++,
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.audiotrack), findsOneWidget);
      expect(find.text('2/2'), findsOneWidget);

      await tester.tap(find.byType(PlayerAudioTrackButton));
      await tester.longPress(find.byType(PlayerAudioTrackButton));
      expect(toggled, 1);
      expect(picked, 1);
    });
  });
}
