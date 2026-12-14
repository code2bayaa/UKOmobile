import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../core/env.dart';
import '../../core/http.dart';
import '../../core/theme.dart';
import '../../core/util.dart';
import '../../services/prefs.dart';
import '../../widgets/common.dart';
import '../offline/player_time.dart';

/// Helpers shared by the video/stream, video/vlc and video/play ports
/// (collection.jsx, vlc.tsx, play.tsx all repeat the same AwesomeAlert +
/// "pay with credits" code).

/// Non-blocking toast-style alert with 3000ms (3 seconds) expiry.
Future<void> showAwesomeAlert(
    BuildContext context, String title, String message,
    {Duration duration = const Duration(milliseconds: 3000)}) {
  showUkoSnack(context, title, message, duration: duration);
  return Future.value();
}

class _AutoHideAlert extends StatefulWidget {
  const _AutoHideAlert({required this.title, required this.message});
  final String title;
  final String message;

  @override
  State<_AutoHideAlert> createState() => _AutoHideAlertState();
}

class _AutoHideAlertState extends State<_AutoHideAlert> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 3000), _close);
  }

  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    // removeRoute (not pop) so a screen pushed meanwhile is never popped.
    if (route != null && route.isActive)
      Navigator.of(context).removeRoute(route);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      title: Text(widget.title,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.black)),
      content: Text(widget.message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.black87)),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton(
          style: TextButton.styleFrom(
              backgroundColor: const Color(0xFFD0D0D0),
              foregroundColor: Colors.white),
          onPressed: _close,
          child: const Text('Cancel'),
        ),
        TextButton(
          style: TextButton.styleFrom(
              backgroundColor: const Color(0xFFDD6B55),
              foregroundColor: Colors.white),
          onPressed: _close,
          child: const Text('OK'),
        ),
      ],
    );
  }
}

enum PlayerPayment {
  /// USER_PAID said the rent is active and UPDATE_USER_CREDITS succeeded.
  paid,

  /// PAY_USER_CREDITS charged 50 credits (RN shows "success / paid with credits").
  paidWithCredits,

  /// Not paid -> RN calls `router.back()`.
  notPaid,

  /// A request failed / returned non-JSON. In RN the `await res.json()`
  /// rejection was unhandled (the try/catch wrapped only the call, not the
  /// promise), so the screen just stayed open. Kept.
  error,
}

/// `processPayment()` from app/video/vlc.tsx:749 and app/video/play.tsx:135
/// (identical code): USER_PAID -> UPDATE_USER_CREDITS, else PAY_USER_CREDITS
/// with `credit: 50.00` (JSON.stringify writes `50`). The second value is which credits paid (movies PRD #27,
/// e.g. "30 subscription + 20 free credits"), when the server says.
Future<(PlayerPayment, String?)> processPlayerPayment({
  required dynamic id,
  required dynamic type,
  dynamic serieID,
  dynamic season,
  dynamic episode,
}) async {
  final email = await Prefs.user;
  final paidRes = await Http.postJson(Api.userPaid, {'id': id, 'email': email});
  if (paidRes is! Map) return (PlayerPayment.error, null);
  if (truthy(paidRes['status'])) {
    final res = await Http.postJson(
        Api.updateUserCredits, {'type': type, 'id': id, 'email': email});
    if (res is! Map) return (PlayerPayment.error, null);
    return (
      truthy(res['success']) ? PlayerPayment.paid : PlayerPayment.notPaid,
      null
    );
  }
  final isTv = truthy(serieID) || truthy(season) || truthy(episode);
  final res = await Http.postJson(Api.payUserCredits, {
    'credit': 50,
    'data': {
      'receipt': 'player',
      'player-type': [type],
      'title': id,
      'content': isTv ? 'tv' : 'movie',
      'series': isTv ? serieID : null,
    },
    'email': email,
  });
  if (res is! Map) return (PlayerPayment.error, null);
  if (!truthy(res['status'])) return (PlayerPayment.notPaid, null);
  return (PlayerPayment.paidWithCredits, paidWithOf(res));
}

/// "Paid with 30 subscription + 20 free credits" from a debit reply's earning.paid_with (PRD #27), or null.
String? paidWithOf(dynamic reply) {
  final earning = reply is Map ? reply['earning'] : null;
  final text = earning is Map ? earning['paid_with'] : null;
  return text is String && text.isNotEmpty ? text : null;
}

/// `parseMaybeArray` from the RN video screens.
List<dynamic>? parseMaybeArray(dynamic val) {
  if (!truthy(val)) return null;
  if (val is List) return val;
  if (val is String) {
    try {
      final parsed = jsonDecode(val);
      return parsed is List ? parsed : null;
    } catch (_) {
      return [val];
    }
  }
  return null;
}

/// `(parseFloat(x)).toFixed(1)` (NaN -> "NaN").
String toFixed1(dynamic v) {
  final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.trim());
  if (d == null || d.isNaN) return 'NaN';
  return d.toStringAsFixed(1);
}

/// Params in RN are strings; `season ? parseInt(season) : -1`.
int parseIntOr(dynamic v, int fallback) {
  if (v == null) return fallback;
  if (v is int) return v;
  if (v is num) return v.toInt();
  final s = v.toString().trim();
  if (s.isEmpty || s == 'undefined' || s == 'null' || s == 'false')
    return fallback;
  final m = RegExp(r'^[+-]?\d+').firstMatch(s);
  return m == null ? fallback : int.parse(m.group(0)!);
}

/// `new Date().toISOString()` (millisecond precision, `Z`).
String jsIsoNow() {
  final d = DateTime.now().toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final ms = d.millisecond.toString().padLeft(3, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}T'
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)}.${ms}Z';
}

/// Circular translucent control button matching `SpeedPlayerScreen`.
class PlayerRoundButton extends StatelessWidget {
  const PlayerRoundButton({
    super.key,
    required this.width,
    required this.child,
    required this.onTap,
    this.marginPct = 0.01,
  });

  final double width;
  final Widget child;
  final VoidCallback? onTap;
  final double marginPct;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: EdgeInsets.all(width * marginPct),
      width: (width * 0.06).clamp(42.0, 64.0),
      height: 50,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.5),
        shape: BoxShape.circle,
      ),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Center(child: child),
      ),
    );
  }
}

/// Yellow-bordered "Hide" pill button matching `SpeedPlayerScreen`.
class PlayerHidePill extends StatelessWidget {
  const PlayerHidePill({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: UkoColors.yellow, width: 1.5),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.visibility_off_outlined, color: UkoColors.yellow, size: 16),
            SizedBox(width: 4),
            Text(
              'Hide',
              style: TextStyle(
                color: UkoColors.yellow,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dark translucent seek bar matching `SpeedPlayerScreen`'s timeline slider.
class PlayerSeekBar extends StatelessWidget {
  const PlayerSeekBar({
    super.key,
    required this.width,
    required this.currentTimeMs,
    required this.durationMs,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double width;
  final double currentTimeMs;
  final double durationMs;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final max = durationMs > 0 ? durationMs : 1.0;
    return Container(
      margin: EdgeInsets.only(top: width * 0.01),
      width: width * 0.68,
      height: 50,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 60,
            child: Text(
              formatPlayerTime(currentTimeMs),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
          Expanded(
            child: Slider(
              min: 0,
              max: max,
              value: currentTimeMs.clamp(0, max).toDouble(),
              activeColor: const Color(0xFFE50914),
              inactiveColor: const Color(0xFF555555),
              thumbColor: const Color(0xFFE50914),
              onChangeStart: onChangeStart,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
          SizedBox(
            width: 60,
            child: Text(
              formatPlayerTime(durationMs),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-screen loading/buffering overlay matching `SpeedPlayerScreen`.
class PlayerLoadingOverlay extends StatelessWidget {
  const PlayerLoadingOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        color: Colors.black.withValues(alpha: 0.5),
        alignment: Alignment.center,
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: UkoColors.yellow),
            SizedBox(height: 8),
            Text('Loading video...', style: TextStyle(color: Colors.white)),
          ],
        ),
      ),
    );
  }
}

/// Filters out `media_kit`'s synthetic `auto` / `no` sentinel audio tracks so
/// only real embedded/external audio tracks remain.
List<AudioTrack> selectableAudioTracks(List<AudioTrack> tracks) =>
    tracks.where((t) => t.id != 'auto' && t.id != 'no').toList();

/// Returns the active index inside [tracks] for [current], falling back to the
/// default track (or index 0) when mpv reports `auto`.
int currentAudioTrackIndex(List<AudioTrack> tracks, AudioTrack? current) {
  if (tracks.isEmpty) return -1;
  if (current != null && current.id != 'auto' && current.id != 'no') {
    final idx = tracks.indexWhere((t) => t.id == current.id);
    if (idx != -1) return idx;
  }
  final defaultIdx = tracks.indexWhere((t) => t.isDefault == true);
  return defaultIdx != -1 ? defaultIdx : 0;
}

/// Returns the next audio track to cycle to, or `null` when fewer than 2
/// selectable tracks exist.
AudioTrack? nextAudioTrack(List<AudioTrack> tracks, AudioTrack? current) {
  if (tracks.length < 2) return null;
  final cur = currentAudioTrackIndex(tracks, current);
  return tracks[(cur + 1) % tracks.length];
}

/// Builds a readable label for an [AudioTrack] from its language/title/channels.
String formatAudioTrackLabel(AudioTrack track, int index) {
  final title = track.title?.trim() ?? '';
  final lang = track.language?.trim() ?? '';
  final parts = <String>[];
  if (lang.isNotEmpty) {
    parts.add(lang.toUpperCase());
  }
  if (title.isNotEmpty && title.toLowerCase() != lang.toLowerCase()) {
    parts.add(title);
  }
  final base = parts.isEmpty ? 'Audio ${index + 1}' : parts.join(' - ');
  final ch = track.channels?.trim() ?? '';
  if (ch.isNotEmpty && !base.toLowerCase().contains(ch.toLowerCase())) {
    return '$base ($ch)';
  }
  return base;
}

/// Cycles to the next selectable audio track on [player] and shows a toast.
Future<AudioTrack?> togglePlayerAudioTrack({
  required BuildContext context,
  required Player player,
  required List<AudioTrack> tracks,
  AudioTrack? current,
}) async {
  final next = nextAudioTrack(tracks, current ?? player.state.track.audio);
  if (next == null) return null;
  try {
    await player.setAudioTrack(next);
    final idx = tracks.indexWhere((t) => t.id == next.id);
    final displayIdx = idx == -1 ? 0 : idx;
    if (context.mounted) {
      showUkoSnack(
        context,
        'Audio',
        '${formatAudioTrackLabel(next, displayIdx)} (${displayIdx + 1}/${tracks.length})',
      );
    }
    return next;
  } catch (e) {
    debugPrint('setAudioTrack error: $e');
    return null;
  }
}

/// Opens a picker dialog allowing direct selection among multiple audio tracks.
Future<AudioTrack?> showAudioTrackPicker({
  required BuildContext context,
  required Player player,
  required List<AudioTrack> tracks,
  AudioTrack? current,
}) async {
  if (tracks.length < 2) return null;
  final activeIdx = currentAudioTrackIndex(tracks, current ?? player.state.track.audio);
  final chosen = await showDialog<AudioTrack>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: UkoColors.card,
      title: const Text('Audio Track', style: TextStyle(color: Colors.white)),
      content: SizedBox(
        width: 320,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: tracks.length,
          itemBuilder: (ctx, i) {
            final t = tracks[i];
            final selected = i == activeIdx;
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              title: Text(
                formatAudioTrackLabel(t, i),
                style: TextStyle(
                  color: selected ? UkoColors.yellow : Colors.white,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
              trailing: selected ? const Icon(Icons.check, color: UkoColors.yellow, size: 18) : null,
              onTap: () => Navigator.of(ctx).pop(t),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
        ),
      ],
    ),
  );
  if (chosen == null) return null;
  try {
    await player.setAudioTrack(chosen);
    final idx = tracks.indexWhere((t) => t.id == chosen.id);
    final displayIdx = idx == -1 ? 0 : idx;
    if (context.mounted) {
      showUkoSnack(
        context,
        'Audio',
        '${formatAudioTrackLabel(chosen, displayIdx)} (${displayIdx + 1}/${tracks.length})',
      );
    }
    return chosen;
  } catch (e) {
    debugPrint('setAudioTrack error: $e');
    return null;
  }
}

/// Circular transport button that appears only when multiple audio tracks are
/// available. Tap cycles to the next audio track; long-press opens a picker.
class PlayerAudioTrackButton extends StatelessWidget {
  const PlayerAudioTrackButton({
    super.key,
    required this.width,
    required this.tracks,
    required this.currentTrack,
    required this.onToggle,
    this.onPick,
    this.marginPct = 0.005,
  });

  final double width;
  final List<AudioTrack> tracks;
  final AudioTrack? currentTrack;
  final VoidCallback onToggle;
  final VoidCallback? onPick;
  final double marginPct;

  @override
  Widget build(BuildContext context) {
    if (tracks.length < 2) return const SizedBox.shrink();
    final activeIdx = currentAudioTrackIndex(tracks, currentTrack);
    final badgeText = '${activeIdx + 1}/${tracks.length}';
    return Container(
      margin: EdgeInsets.all(width * marginPct),
      width: (width * 0.06).clamp(42.0, 64.0),
      height: 50,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.5),
        shape: BoxShape.circle,
      ),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onToggle,
        onLongPress: onPick,
        child: Stack(
          alignment: Alignment.center,
          children: [
            const Icon(Icons.audiotrack, color: Colors.black, size: 22),
            Positioned(
              bottom: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  badgeText,
                  style: const TextStyle(
                    color: UkoColors.yellow,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Handle registered by an active player screen so selecting a new collection
/// item can immediately stop/close the playing player and destroy its server
/// client stream before starting the new one.
class ActivePlayerHandle {
  const ActivePlayerHandle({
    required this.stopAndClose,
    this.id,
    this.index,
  });

  final VoidCallback stopAndClose;
  final dynamic id;
  final dynamic index;
}

/// Singleton registry of the currently active player screen.
class ActivePlayerRegistry {
  ActivePlayerRegistry._();
  static final ActivePlayerRegistry instance = ActivePlayerRegistry._();

  Object? _ownerToken;
  ActivePlayerHandle? _handle;

  bool get hasActive => _handle != null;

  Object register(ActivePlayerHandle handle) {
    final token = Object();
    _ownerToken = token;
    _handle = handle;
    return token;
  }

  void unregister(Object? token) {
    if (token != null && identical(_ownerToken, token)) {
      _ownerToken = null;
      _handle = null;
    }
  }

  /// Destroys the server client stream and, in production, asks speed service
  /// to reset UKOclient and reinstall remaining active clients.
  Future<void> destroyClientStream(dynamic id, dynamic index) async {
    final destroyUrl = Api.destroyToken;
    if (destroyUrl.isEmpty || !truthy(id) || index == null) return;
    String userKey = '';
    try {
      userKey = (await Prefs.user)?.trim() ?? '';
    } catch (_) {}
    try {
      await Http.postJson(destroyUrl, {
        'id': id,
        'index': index,
        if (userKey.isNotEmpty) 'userKey': userKey,
      }).timeout(const Duration(seconds: 2));
    } catch (_) {}

    final resetUrl = Api.resetClientLive;
    if (resetUrl.isNotEmpty) {
      try {
        await Http.postJson(resetUrl, {
          'id': id,
          'index': index,
        }).timeout(const Duration(seconds: 25));
      } catch (_) {}
    }
  }

  /// Destroys the active server client stream when the player screen is
  /// disposed directly (e.g., user presses Back). No-op if already cleared by
  /// [closeActive].
  void destroyOnDispose(Object? token) {
    if (token == null || !identical(_ownerToken, token)) return;
    final handle = _handle;
    _ownerToken = null;
    _handle = null;
    if (handle != null && truthy(handle.id) && handle.index != null) {
      unawaited(destroyClientStream(handle.id, handle.index));
    }
  }

  /// Stops and closes any currently playing player immediately, and awaits
  /// destroying its client stream (bounded by a short timeout) so a subsequent
  /// `/client/play` never races with `/client/destroy`.
  Future<void> closeActive() async {
    final handle = _handle;
    _ownerToken = null;
    _handle = null;
    if (handle == null) return;
    try {
      handle.stopAndClose();
    } catch (e) {
      debugPrint('ActivePlayerRegistry.closeActive failed: $e');
    }
    await destroyClientStream(handle.id, handle.index);
  }
}
