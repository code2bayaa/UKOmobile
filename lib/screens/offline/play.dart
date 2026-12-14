// Port of mobile/app/offline/play.tsx (react-native-vlc-media-player -> media_kit).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/theme.dart';
import '../../core/util.dart';
import '../../widgets/picture.dart';
import '../video/player_shared.dart';
import 'file_system.dart';
import 'media_crypto.dart';

class OfflinePlayScreen extends StatefulWidget {
  const OfflinePlayScreen({super.key, this.params = const {}});
  final Map<String, dynamic> params;

  @override
  State<OfflinePlayScreen> createState() => _OfflinePlayScreenState();
}

class _OfflinePlayScreenState extends State<OfflinePlayScreen> {
  late final Player _player = Player(
    configuration: const PlayerConfiguration(
      bufferSize: 64 * 1024 * 1024,
    ),
  );
  late final VideoController _controller = VideoController(
    _player,
    configuration: const VideoControllerConfiguration(
      enableHardwareAcceleration: true,
    ),
  );
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _hideTimer;
  LocalDecryptionServer? _decryptionServer;
  Object? _activePlayerToken;
  ModalRoute<dynamic>? _route;
  bool _resourcesCleaned = false;
  bool _playerDisposed = false;
  int _lastPositionUiUpdateMs = 0;
  int _lastManualHideMs = 0;
  static const Duration _idleDuration = Duration(minutes: 5);

  bool _paused = false;
  double _duration = 0; // ms
  double _currentTime = 0; // ms
  bool _seeking = false;
  double? _seekTargetMs;
  int _seekGuardUntilMs = 0;
  bool _controlsVisible = false;
  bool _isLoadingVideo = true;
  bool _opened = false;
  bool _caption = true;
  bool _hasSubtitle = false;
  bool _mute = false;
  String? _localLogo;
  List<AudioTrack> _audioTracks = const [];
  AudioTrack? _currentAudioTrack;

  String? get _video => P.str(widget.params, 'video');
  String? get _subtitle => P.str(widget.params, 'subtitle');
  String? get _name => P.str(widget.params, 'name');
  String? get _logo => P.str(widget.params, 'logo') ?? P.str(widget.params, 'logo_path');

  @override
  void initState() {
    super.initState();
    _activePlayerToken = ActivePlayerRegistry.instance.register(
      ActivePlayerHandle(stopAndClose: _stopAndClose),
    );
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    _localLogo = _logo;
    final st = _player.stream;
    _subs.addAll([
      st.duration.listen((d) {
        if (mounted) setState(() => _duration = d.inMilliseconds.toDouble());
      }),
      st.tracks.listen((tracks) {
        final audio = selectableAudioTracks(tracks.audio);
        if (mounted && audio.length != _audioTracks.length) {
          setState(() => _audioTracks = audio);
        } else {
          _audioTracks = audio;
        }
      }),
      st.track.listen((track) {
        if (mounted && _currentAudioTrack?.id != track.audio.id) {
          setState(() => _currentAudioTrack = track.audio);
        }
      }),
      st.position.listen((p) {
        if (_seeking || !mounted) return;
        final curMs = p.inMilliseconds.toDouble();
        final now = DateTime.now().millisecondsSinceEpoch;
        if (_seekTargetMs != null) {
          if ((curMs - _seekTargetMs!).abs() <= 1500 || now >= _seekGuardUntilMs) {
            _seekTargetMs = null;
          } else {
            return;
          }
        }
        _currentTime = curMs;
        if (_controlsVisible) {
          if (now - _lastPositionUiUpdateMs >= 250) {
            _lastPositionUiUpdateMs = now;
            setState(() {});
          }
        }
      }),
      st.buffering.listen((b) {
        if (mounted && _opened) setState(() => _isLoadingVideo = b);
      }),
      st.playing.listen((playing) {
        if (playing && _isLoadingVideo && !_player.state.buffering && mounted) {
          setState(() => _isLoadingVideo = false);
        }
      }),
      st.error.listen((e) {
        debugPrint('offline player error: $e');
        if (mounted) setState(() => _isLoadingVideo = false);
      }),
    ]);
    _open();
  }

  Future<void> _configureNativeMpv() async {
    final dynamic platform = _player.platform;
    if (platform == null) return;
    const props = <String, String>{
      'hwdec': 'auto-safe',
      'force-seekable': 'yes',
      'hr-seek': 'yes',
      'demuxer-seekable-cache': 'yes',
      'demuxer-max-bytes': '67108864',
      'demuxer-max-back-bytes': '33554432',
    };
    for (final entry in props.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {}
    }
  }

  Future<void> _open() async {
    final video = _video;
    if (video == null) return;
    try {
      final name = _name ?? P.str(widget.params, 'id');
      if (_localLogo == null && name != null) {
        final rec = await OfflineStore.getVideoRecord(name);
        if (rec != null && rec['logo'] is String && (rec['logo'] as String).isNotEmpty) {
          if (mounted) setState(() => _localLogo = rec['logo'] as String);
        }
      }

      final cleanPath = video.startsWith('file://') ? Uri.parse(video).toFilePath() : video;
      final isEnc = await MediaCrypto.isEncrypted(cleanPath);

      String playUrl;
      if (isEnc) {
        _decryptionServer = await LocalDecryptionServer.start(cleanPath);
        playUrl = _decryptionServer!.streamUrl;
      } else {
        playUrl = _asUri(video);
      }

      await _configureNativeMpv();
      await _player.open(Media(playUrl), play: true);
      _opened = true;
      final sub = _subtitle;
      if (sub != null && sub.isNotEmpty) {
        final cleanSub = sub.startsWith('file://') ? Uri.parse(sub).toFilePath() : sub;
        _hasSubtitle = await File(cleanSub).exists();
      }
      if (_hasSubtitle && _caption && sub != null) {
        await _player.setSubtitleTrack(SubtitleTrack.uri(_asUri(sub), title: 'English', language: 'en'));
      }
    } catch (e) {
      debugPrint('offline open error: $e');
      if (mounted) setState(() => _isLoadingVideo = false);
    }
  }

  /// Accepts both absolute paths (port) and `file://` URIs (old RN records).
  String _asUri(String p) => p.startsWith('file://') ? p : Uri.file(p).toString();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
  }

  void _cleanupPlayerResources() {
    if (_resourcesCleaned) return;
    _resourcesCleaned = true;
    ActivePlayerRegistry.instance.unregister(_activePlayerToken);
    _activePlayerToken = null;
    _hideTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _decryptionServer?.stop();
    _decryptionServer = null;
    unawaited(_player.stop().catchError((_) {}));
  }

  void _stopAndClose() {
    _cleanupPlayerResources();
    final route = _route;
    if (route != null && route.isActive && route.navigator != null) {
      route.navigator!.removeRoute(route);
    }
  }

  @override
  void dispose() {
    _cleanupPlayerResources();
    if (!_playerDisposed) {
      _playerDisposed = true;
      _player.dispose();
    }
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    super.dispose();
  }

  void _showControls() {
    if (mounted && !_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _resetIdleTimer();
  }

  void _resetIdleTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_idleDuration, () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  void _hideControls() {
    _lastManualHideMs = DateTime.now().millisecondsSinceEpoch;
    _hideTimer?.cancel();
    if (mounted) {
      setState(() => _controlsVisible = false);
    }
  }

  void _onUserInteraction() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastManualHideMs < 300) return;
    if (!_controlsVisible) {
      _showControls();
    } else {
      _resetIdleTimer();
    }
  }

  void _togglePlay() {
    setState(() => _paused = !_paused);
    _paused ? _player.pause() : _player.play();
    _showControls();
  }

  Future<void> _slideSeek(double value) async {
    _showControls();
    final maxMs = _duration > 0 ? _duration : value;
    final targetMs = value.clamp(0.0, maxMs).toDouble();
    setState(() {
      _currentTime = targetMs;
      _seekTargetMs = targetMs;
      _seeking = true;
      _paused = false;
    });
    _seekGuardUntilMs = DateTime.now().millisecondsSinceEpoch + 1500;
    try {
      await _player.seek(Duration(milliseconds: targetMs.round()));
      if (_paused || !_player.state.playing) {
        await _player.play();
      }
    } catch (e) {
      debugPrint('offline seek error: $e');
    } finally {
      if (mounted) {
        setState(() {
          _currentTime = targetMs;
          _seeking = false;
        });
      }
    }
  }

  Future<void> _skipByMs(int ms) async {
    final baseMs = _seekTargetMs ?? _currentTime;
    final maxMs = _duration > 0 ? _duration : (baseMs + ms.abs());
    final target = (baseMs + ms).clamp(0.0, maxMs).toDouble();
    await _slideSeek(target);
  }

  Future<void> _toggleSubtitle() async {
    setState(() => _caption = !_caption);
    await _applySubtitle();
    _showControls();
  }

  Future<void> _applySubtitle() async {
    try {
      final sub = _subtitle;
      if (_caption && _hasSubtitle && sub != null) {
        await _player.setSubtitleTrack(SubtitleTrack.uri(_asUri(sub), title: 'English', language: 'en'));
      } else {
        await _player.setSubtitleTrack(SubtitleTrack.no());
      }
    } catch (e) {
      debugPrint('offline setSubtitleTrack error: $e');
    }
  }

  void _toggleMute() {
    setState(() => _mute = !_mute);
    _player.setVolume(_mute ? 0 : 100);
    _showControls();
  }

  Future<void> _toggleAudioTrack() async {
    _showControls();
    final next = await togglePlayerAudioTrack(
      context: context,
      player: _player,
      tracks: _audioTracks,
      current: _currentAudioTrack,
    );
    if (next != null && mounted) {
      setState(() => _currentAudioTrack = next);
    }
  }

  Future<void> _pickAudioTrack() async {
    _showControls();
    final chosen = await showAudioTrackPicker(
      context: context,
      player: _player,
      tracks: _audioTracks,
      current: _currentAudioTrack,
    );
    if (chosen != null && mounted) {
      setState(() => _currentAudioTrack = chosen);
    }
  }

  Widget _buildTitleOrLogo() {
    final logoPath = _localLogo ?? _logo;
    Widget? logoWidget;
    if (logoPath != null && logoPath.isNotEmpty) {
      String cleanLogo = logoPath;
      if (cleanLogo.startsWith('file://')) {
        try {
          cleanLogo = Uri.parse(cleanLogo).toFilePath();
        } catch (_) {}
      }
      final file = File(cleanLogo);
      if (file.existsSync()) {
        logoWidget = Image.file(
          file,
          fit: BoxFit.contain,
          alignment: Alignment.centerLeft,
          errorBuilder: (_, __, ___) => _fallbackTitle(),
        );
      } else if (cleanLogo.startsWith('http') || cleanLogo.startsWith('//')) {
        final url = cleanLogo.startsWith('//') ? 'https:$cleanLogo' : cleanLogo;
        logoWidget = Image.network(
          url,
          fit: BoxFit.contain,
          alignment: Alignment.centerLeft,
          errorBuilder: (_, __, ___) => _fallbackTitle(),
        );
      } else {
        logoWidget = Picture(
          picture: cleanLogo,
          fit: BoxFit.contain,
          alignment: Alignment.centerLeft,
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (logoWidget != null)
          SizedBox(
            height: 65,
            width: 240,
            child: logoWidget,
          )
        else
          _fallbackTitle(),
      ],
    );
  }

  Widget _fallbackTitle() {
    return Text(
      'Playing ${_name ?? ''}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 18,
        color: Colors.white,
        fontWeight: FontWeight.bold,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _onUserInteraction(),
        onPointerMove: (_) => _onUserInteraction(),
        onPointerHover: (_) => _onUserInteraction(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (!_controlsVisible) {
              _showControls();
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Fullscreen Media Kit Video (widescreen)
              Positioned.fill(
                child: RepaintBoundary(
                  child: Video(
                    controller: _controller,
                    controls: NoVideoControls,
                    fit: BoxFit.contain,
                  ),
                ),
              ),

              // Loading / Buffering Overlay
              if (_isLoadingVideo) const PlayerLoadingOverlay(),

              // Controls Overlay (styled to match SpeedPlayerScreen)
              if (_controlsVisible)
                Positioned.fill(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      _resetIdleTimer();
                      return false;
                    },
                    child: ListView(
                      padding: const EdgeInsets.only(top: 16, left: 12, right: 12, bottom: 32),
                      children: [
                        SizedBox(height: size.width * 0.05),
                        _buildTitleOrLogo(),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            InkWell(
                              onTap: () => Navigator.of(context).maybePop(),
                              borderRadius: BorderRadius.circular(12),
                              child: const Padding(
                                padding: EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.arrow_back, color: Colors.white, size: 20),
                                    SizedBox(width: 4),
                                    Text('Back', style: TextStyle(color: Colors.white)),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 16),
                            const Icon(Icons.offline_pin_outlined, color: Colors.white70, size: 18),
                            const SizedBox(width: 4),
                            const Text('Offline', style: TextStyle(color: Colors.white70)),
                            const Spacer(),
                            PlayerHidePill(onTap: _hideControls),
                          ],
                        ),
                        SizedBox(height: size.width * 0.20),

                        // Transport Controls Row: Play/Pause, Rewind, Forward, Timeline Slider, Subtitles, Mute, Hide
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            PlayerRoundButton(
                              width: size.width,
                              onTap: _togglePlay,
                              child: Icon(
                                _paused ? Icons.play_circle_outline : Icons.pause_circle_outline,
                                size: 30,
                                color: Colors.black,
                              ),
                            ),
                            PlayerRoundButton(
                              width: size.width,
                              marginPct: 0.005,
                              onTap: () => _skipByMs(-10000),
                              child: const Icon(
                                Icons.replay_10,
                                size: 26,
                                color: Colors.black,
                              ),
                            ),
                            PlayerRoundButton(
                              width: size.width,
                              marginPct: 0.005,
                              onTap: () => _skipByMs(10000),
                              child: const Icon(
                                Icons.forward_10,
                                size: 26,
                                color: Colors.black,
                              ),
                            ),
                            PlayerSeekBar(
                              width: size.width,
                              currentTimeMs: _currentTime,
                              durationMs: _duration,
                              onChangeStart: (v) {
                                _showControls();
                                setState(() {
                                  _seeking = true;
                                  _currentTime = v;
                                });
                              },
                              onChanged: (v) {
                                _showControls();
                                setState(() {
                                  _seeking = true;
                                  _currentTime = v;
                                });
                              },
                              onChangeEnd: _slideSeek,
                            ),
                            PlayerRoundButton(
                              width: size.width,
                              marginPct: 0.005,
                              onTap: _toggleSubtitle,
                              child: Icon(
                                Icons.closed_caption_outlined,
                                color: _caption && _hasSubtitle ? UkoColors.yellow : Colors.black,
                              ),
                            ),
                            PlayerRoundButton(
                              width: size.width,
                              marginPct: 0.005,
                              onTap: _toggleMute,
                              child: Icon(
                                _mute ? Icons.volume_off_outlined : Icons.volume_up_outlined,
                                color: _mute ? UkoColors.yellow : Colors.black,
                              ),
                            ),
                            if (_audioTracks.length > 1)
                              PlayerAudioTrackButton(
                                width: size.width,
                                tracks: _audioTracks,
                                currentTrack: _currentAudioTrack,
                                onToggle: _toggleAudioTrack,
                                onPick: _pickAudioTrack,
                              ),
                            PlayerRoundButton(
                              width: size.width,
                              marginPct: 0.005,
                              onTap: _hideControls,
                              child: const Icon(
                                Icons.visibility_off_outlined,
                                color: Colors.black,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
