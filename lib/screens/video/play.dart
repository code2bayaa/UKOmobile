// Media Kit player component combining all features from:
// - mobile/app/video/vlc.tsx & mobile-flutter/lib/screens/video/vlc.dart
// - web-app/src/components/player.jsx & web-app/src/midlleware/video.jsx
// - web-app/src/components/speed.jsx & mobile-flutter/lib/screens/video/speed.dart
// Features: Media Kit playback, Download (with video & subtitle progress + 100 credit check),
// Subtitles (stored/speed/fallback tracks + selectable track list + caption toggle),
// Remote Control (PLAY/SLIDE/SUBTITLE/MUTE/Route sync + ON/OFF toggle),
// More Seasons & Episodes (GraphQL + TMDB fallback, pagination, direct episode play & auto-next),
// Name from logo path (renders logo image when available, fallback to title text),
// Likes, Views, More Quality, and Watch Party reactions.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/entry.dart';
import '../../core/env.dart';
import '../../core/http.dart';
import '../../core/theme.dart';
import '../../core/util.dart';
import '../../routes.dart';
import '../../services/graphql.dart';
import '../../services/keys.dart';
import '../../services/party.dart';
import '../../services/prefs.dart';
import '../../services/remote.dart';
import '../../widgets/common.dart';
import '../../widgets/eden_image.dart';
import '../../widgets/picture.dart';
import '../movies/detail_common.dart' show pickBestImagePath, pickBestLogoPath;
import '../offline/file_system.dart';
import '../party/party_panel.dart';
import '../tv/season_episode_parts.dart' show kAddImageMutation, kFetchImageQuery;
import 'now_store.dart';
import 'player_shared.dart';

// ---------------------------------------------------------------------------
// GraphQL documents
// ---------------------------------------------------------------------------

const String _fetchCombinedQuery = r'''
        query TvPayload (
            $image: IMAGE_TV_ARGUMENTS!
            $tv: SINGLE_TV_ARGUMENTS!
            $credit: CREDIT_ITEM_TV_ARGUMENTS!
        ) {
            tvPayload(
                image: $image,
                tv: $tv,
                credit: $credit
            ) {
                image {
                    data {
                        id
                        path
                        logo
                    }
                    success
                    error
                }
                tv {
                    adult
                    backdrop_path
                    created_by {
                        id
                        credit_id
                        name
                        gender
                        profile_path
                    }
                    episode_run_time
                    first_air_date
                    genres {
                        id
                        name
                    }
                    homepage
                    id
                    in_production
                    languages
                    last_air_date
                    last_episode_to_air {
                        name
                        air_date
                        episode_number
                        id
                        overview
                        production_code
                        runtime
                        season_number
                        show_id
                        still_path
                        vote_average
                        vote_count
                    }
                    name
                    next_episode_to_air {
                        name
                        air_date
                        episode_number
                        id
                        overview
                        production_code
                        runtime
                        season_number
                        show_id
                        still_path
                        vote_average
                        vote_count
                    }
                    networks {
                        id
                        logo_path
                        name
                        origin_country
                    }
                    number_of_episodes
                    number_of_seasons
                    origin_country
                    original_language
                    original_name
                    overview
                    popularity
                    poster_path
                    production_companies {
                        id
                        logo_path
                        name
                        origin_country
                    }
                    production_countries {
                        iso_3166_1
                        name
                    }
                    seasons {
                        air_date
                        episode_count
                        id
                        name
                        overview
                        poster_path
                        season_number
                        vote_average
                    }
                    spoken_languages {
                        english_name
                        iso_639_1
                        name
                    }
                    status
                    tagline
                    type
                    vote_average
                    vote_count
                    error
                    message
                    success
                }
                credit {
                    cast {
                        adult
                        gender
                        id
                        known_for_department
                        name
                        original_name
                        popularity
                        profile_path
                        cast_id
                        character
                        credit_id
                        order
                    }
                    crew {
                        adult
                        gender
                        id
                        known_for_department
                        name
                        original_name
                        popularity
                        profile_path
                        credit_id
                        department
                        job
                    }
                    success
                    error
                    message
                }
                success
                error
            }
        }
    ''';

const String _insertTvMutation = r'''
        mutation addTV(
            $single:COLLECT_TV_INPUT
        ) {
            addTV(
                single:$single
            ) {
                success
                message
            }
        }
    ''';

const String _fetchSeasonQuery = r'''
        query Season (
            $id: Int!
        ){
            season(
                id:$id
            ) {
                adult
                episodes {
                    air_date
                    episode_number
                    episode_type
                    id
                    name
                    overview
                    production_code
                    runtime
                    season_number
                    show_id
                    still_path
                    vote_average
                    vote_count
                    url {
                        fileName
                        week
                        quality
                    }
                    player {
                        type
                        index
                        token
                        quality
                        size
                        stream
                    }
                }
                air_date
                id
                name
                overview
                popularity
                poster_path
                vote_average
                vote_count
                season_number
                success
            }
        }
    ''';

const String _insertSeasonMutation = r'''
        mutation AddSeason(
            $single:COLLECT_SEASON_INPUT
        ) {
            addSeason(
                single:$single
            ) {
                success
                message
            }
        }
    ''';

const String _fetchSingleMovieQuery = r'''
        query Single (
            $id: ID!
        ){
            single(
                id:$id
            ) {
                adult
                backdrop_path
                genre_ids
                genres {
                    id
                    name
                }
                id
                original_language
                original_title
                overview
                popularity
                poster_path
                release_date
                title
                video
                runtime
                vote_average
                vote_count
                url {
                    fileName
                }
                success
            }
        }
    ''';

const String _fetchEpisodeQuery = r'''
        query Episode ($id: Int!) {
            episode(id: $id) {
                air_date
                episode_number
                id
                name
                overview
                runtime
                season_number
                still_path
                vote_average
                vote_count
                success
            }
        }
    ''';

class VideoPlayScreen extends StatefulWidget {
  const VideoPlayScreen({super.key, this.params = const {}});
  final Map<String, dynamic> params;

  @override
  State<VideoPlayScreen> createState() => _VideoPlayScreenState();
}

class _VideoPlayScreenState extends State<VideoPlayScreen> {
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
  final List<void Function()> _remoteUnsub = [];
  Timer? _hideTimer;
  Object? _activePlayerToken;
  ModalRoute<dynamic>? _route;
  bool _resourcesCleaned = false;
  bool _playerDisposed = false;
  bool _openingMoreQuality = false;
  double? _pendingResumeMs;
  int _lastPositionUiUpdateMs = 0;
  int _lastManualHideMs = 0;
  static const Duration _idleDuration = Duration(minutes: 5);

  // Player state
  bool _paused = false;
  double _duration = 0; // ms
  double _currentTime = 0; // ms
  bool _seeking = false;
  double? _seekTargetMs;
  int _seekGuardUntilMs = 0;
  bool _controlsVisible = false;
  bool _isLoadingVideo = true;
  bool _videoLoaded = false;
  bool _playerUpdated = false;
  bool _paymentProcessed = false;
  bool _autoNextTriggered = false;

  // Subtitles state
  bool _caption = true;
  bool _subtitleReady = false;
  List<String> _subFiles = [];
  int _selectedSubIndex = 0;

  // Audio tracks state (multiple embedded audio streams)
  List<AudioTrack> _audioTracks = const [];
  AudioTrack? _currentAudioTrack;

  // Social / engagement state
  bool _liked = false;
  int _views = 0;
  bool _mute = false;

  // Download state
  bool _download = false;
  int _progress = 0;
  int _subtitleProgress = 0;

  // TV seasons & episodes state
  final List<Map<String, dynamic>> _tv = [];
  List<Map<String, dynamic>> _seasonsList = [];
  int _seasonsToShow = 4;
  bool _loadingMoreSeasons = false;
  bool _openingEpisode = false;

  // Background & Logo state
  String? _images;
  String? _logoPath;

  // Watch party state (PRD #11)
  PartyRoom? _party;
  bool _partyPanel = false;
  bool _tvViewing = false;
  bool _creatingParty = false;

  // Route parameters & `player` variable (matching player.jsx & video.jsx)
  Map<String, dynamic> get p => widget.params;
  Map<String, dynamic>? get _playerObj =>
      p['player'] is Map ? Map<String, dynamic>.from(p['player'] as Map) : null;
  dynamic get _id => p['id'] ?? _playerObj?['id'];
  dynamic get _index => p['index'] ?? _playerObj?['index'] ?? 0;
  dynamic get _type => p['type'] ?? _playerObj?['type'] ?? 'mp4';
  dynamic get _token => p['token'] ?? _playerObj?['token'];
  dynamic get _quality => p['quality'] ?? _playerObj?['quality'];
  dynamic get _size => p['size'] ?? _playerObj?['size'];
  dynamic get _stream => p['stream'] ?? _playerObj?['stream'];
  dynamic get _mode => p['mode'] ?? _playerObj?['mode'];
  dynamic get _serieID => p['serieID'];
  dynamic get _serieName => or([p['serie_name'], p['name'], p['many']]);
  dynamic get _season => p['season'];
  dynamic get _episode => p['episode'];
  dynamic get _background => p['background'];
  dynamic get _date => p['date'];
  dynamic get _year => p['year'];
  dynamic get _imdbId => p['imdbId'];
  dynamic get _anime => p['anime'];
  bool get _eden => truthy(p['eden']);
  dynamic get _edenSeries => p['eden_series'];
  bool get _isTv =>
      truthy(_season) ||
      truthy(_episode) ||
      truthy(_serieID) ||
      _stream == 'tv' ||
      _stream == 'series' ||
      _stream == 'season' ||
      _stream == 'episode' ||
      _mode == 'tv';

  /// Matches `player={{ index, type, id, token, quality, size, stream, mode }}`
  /// in web-app/src/components/player.jsx passed into midlleware/video.jsx.
  Map<String, dynamic> get _playerVar {
    final isTv = truthy(_season) ||
        truthy(_serieID) ||
        _stream == 'tv' ||
        _stream == 'series' ||
        _stream == 'season' ||
        _stream == 'episode' ||
        _mode == 'tv';
    final streamMode = isTv ? 'tv' : 'movie';
    return {
      'index': _index,
      'type': _type ?? 'movie',
      'id': _id ?? 0,
      'token': _token,
      'quality': _quality,
      'size': _size,
      'stream': streamMode,
      'mode': streamMode,
    };
  }

  List<dynamic>? get _seasonsArr => parseMaybeArray(p['seasons']);
  List<dynamic>? get _episodesArr => parseMaybeArray(p['episodes']);

  String get _videoUrl {
    final directUrl = P.str(p, 'videoUrl') ?? (p['url'] is String ? P.str(p, 'url') : null);
    if (directUrl != null && directUrl.startsWith('http')) return withMediaAccessKey(directUrl);
    if (truthy(p['speed'])) {
      final mode = _stream == 'tv' || _stream == 'series' || _stream == 'episode' || truthy(_season)
          ? 'tv'
          : 'movie';
      return withMediaAccessKey('${Api.speedPlay}/${js(_id)}/$mode/${truthy(p['dash']) ? 'dash' : ' false'}');
    }
    final cleanName = js(_serieName).replaceAll(RegExp(r'\s+'), '.').trim();
    if (truthy(_season) && truthy(_episode)) {
      return withMediaAccessKey('${Api.hostPlay}/${js(_id)}/${js(_index)}/$cleanName/${js(_season)}/${js(_episode)}');
    }
    return withMediaAccessKey('${Api.hostPlay}/${js(_id)}/${js(_index)}/$cleanName');
  }

  @override
  void initState() {
    super.initState();
    final isClientStream = !truthy(p['speed']) && !_eden;
    _activePlayerToken = ActivePlayerRegistry.instance.register(
      ActivePlayerHandle(
        stopAndClose: _stopAndClose,
        id: isClientStream ? _id : null,
        index: isClientStream ? _index : null,
      ),
    );
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);

    _logoPath = P.logo(p);
    _images = P.str(p, 'background');
    if (_seasonsArr != null && _seasonsArr!.isNotEmpty) {
      _seasonsList = asMapList(_seasonsArr);
    }

    // Remote control listeners
    _remoteUnsub.addAll([
      RemoteService.instance.onPlayerEvent('PLAY', (v) {
        if (!mounted || _guestLocked) return;
        final paused = !truthy(v);
        setState(() => _paused = paused);
        paused ? _player.pause() : _player.play();
      }),
      RemoteService.instance.onPlayerEvent('SLIDE', (v) {
        if (!mounted || _guestLocked) return;
        final sec = toNum(v).toDouble();
        final ms = sec * 1000.0;
        setState(() {
          _currentTime = ms;
          _seekTargetMs = ms;
        });
        _seekGuardUntilMs = DateTime.now().millisecondsSinceEpoch + 1500;
        _player.seek(Duration(milliseconds: ms.round()));
      }),
    ]);

    // Media Kit stream listeners (including canPlay / loadedData checks like video.jsx)
    final st = _player.stream;
    _subs.addAll([
      st.duration.listen((d) {
        final ms = d.inMilliseconds.toDouble();
        if (ms > 0) {
          _videoLoaded = true;
          final resumeMs = _pendingResumeMs;
          if (resumeMs != null) {
            _pendingResumeMs = null;
            if (resumeMs > 500) {
              _seekTargetMs = resumeMs;
              _seekGuardUntilMs = DateTime.now().millisecondsSinceEpoch + 1500;
              unawaited(_player.seek(Duration(milliseconds: resumeMs.round())));
            }
          }
          if (mounted) {
            setState(() {
              _duration = ms;
              if (!_player.state.buffering) {
                _isLoadingVideo = false;
              }
            });
          }
          // onLoadedData / onCanPlay -> updatePlayer()
          _handleCanPlay();
        }
      }),
      st.tracks.listen((tracks) {
        final audio = selectableAudioTracks(tracks.audio);
        if (mounted && audio.length != _audioTracks.length) {
          setState(() => _audioTracks = audio);
        } else {
          _audioTracks = audio;
        }
        if (tracks.video.isNotEmpty || tracks.audio.isNotEmpty) {
          // Media tracks ready (canPlay) -> updatePlayer()
          _handleCanPlay();
        }
      }),
      st.track.listen((track) {
        if (mounted && _currentAudioTrack?.id != track.audio.id) {
          setState(() => _currentAudioTrack = track.audio);
        }
      }),
      st.position.listen((pos) {
        if (_seeking || !mounted) return;
        final posMs = pos.inMilliseconds.toDouble();
        final now = DateTime.now().millisecondsSinceEpoch;
        if (_seekTargetMs != null) {
          if ((posMs - _seekTargetMs!).abs() <= 1500 || now >= _seekGuardUntilMs) {
            _seekTargetMs = null;
          } else {
            return;
          }
        }
        _currentTime = posMs;
        if (_controlsVisible) {
          if (now - _lastPositionUiUpdateMs >= 250) {
            _lastPositionUiUpdateMs = now;
            setState(() {});
          }
        }
      }),
      st.playing.listen((playing) {
        if (mounted && _guestLocked && _paused != !playing) {
          setState(() => _paused = !playing);
        }
        if (playing) {
          _videoLoaded = true;
          if (_isLoadingVideo && !_player.state.buffering && mounted) {
            setState(() => _isLoadingVideo = false);
          }
          _handleCanPlay();
          if (!_paymentProcessed) {
            _paymentProcessed = true;
            _processPayment();
          }
        }
      }),
      st.buffering.listen((buffering) {
        if (mounted && _videoLoaded) {
          setState(() => _isLoadingVideo = buffering);
        }
        if (!buffering && _player.state.duration > Duration.zero) {
          // onCanPlayThrough -> updatePlayer()
          _handleCanPlay();
        }
      }),
      st.completed.listen((completed) {
        if (completed && !_autoNextTriggered) {
          _autoNextTriggered = true;
          _onVideoCompleted();
        }
      }),
      st.error.listen((e) {
        debugPrint('media_kit player error: $e');
        if (mounted) setState(() => _isLoadingVideo = false);
      }),
    ]);

    _openMedia();
    _fetchSubtitles();
    _insertViews();

    if (!_eden && (truthy(_season) || truthy(_serieID))) {
      _oneRing();
    } else if (!_eden) {
      _fetchMovieLogoIfNeeded();
    }

    final partyCode = P.str(p, 'party') ?? P.str(p, 'partyCode');
    if (partyCode != null && partyCode.isNotEmpty) {
      _startParty(partyCode, asRole: P.str(p, 'partyRole') ?? 'member');
    } else if (P.boolOf(p, 'startParty')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _party == null) _createParty();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
  }

  void _cleanupPlayerResources() {
    if (_resourcesCleaned) return;
    _resourcesCleaned = true;
    ActivePlayerRegistry.instance.destroyOnDispose(_activePlayerToken);
    _activePlayerToken = null;
    _hideTimer?.cancel();
    for (final u in _remoteUnsub) {
      u();
    }
    _remoteUnsub.clear();
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _party?.dispose();
    _party = null;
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

  // ---------------------------------------------------------------------------
  // Watch Party (PRD #11)
  // ---------------------------------------------------------------------------

  bool get _guestLocked => _party != null && _party!.role != null && !_party!.isHost;

  bool _refuseGuest() {
    if (!_guestLocked) return false;
    showUkoAlert(context, 'Watch party', 'Only the host can pause or seek in a watch party.');
    return true;
  }

  void _startParty(String code, {String? asRole}) {
    _party?.dispose();
    final room = PartyRoom(code, initialRole: asRole)..attachPlayer(_player);
    final tv = RemoteService.instance.connected;
    setState(() {
      _party = room;
      _partyPanel = true;
      _tvViewing = tv;
    });
    if (tv) _player.setVolume(0);
    room.start();
    if (tv) {
      RemoteService.instance.route(TvPaths.party, {'code': code});
    }
  }

  void _leaveParty() {
    final room = _party;
    setState(() {
      _party = null;
      _tvViewing = false;
    });
    _player.setVolume(_mute ? 0 : 100);
    room?.dispose();
  }

  Map<String, dynamic> get _partyLaunch => {
        for (final k in [
          'id',
          'type',
          'stream',
          'name',
          'serie_name',
          'serieID',
          'season',
          'episode',
          'anime',
          'date',
          'year',
          'imdbId',
          'eden',
          'eden_series',
          'background',
          'player',
          'index',
          'token',
          'quality',
          'size',
          'url',
        ])
          if (p[k] != null && '${p[k]}' != 'null') k: p[k],
        if (p['player'] == null && truthy(_token)) 'player': _playerVar,
        if (truthy(_logoPath ?? P.logo(p))) 'logo': _logoPath ?? P.logo(p),
        'content': truthy(_season) ? 'tv' : 'movie',
        if (truthy(_serieID)) 'series': _serieID,
      };

  Future<void> _createParty() async {
    if (_creatingParty) return;
    var feeInput = '0';
    var listed = true;
    String? feeError;
    final choice = await showDialog<({int fee, bool listed})>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setDialog) => AlertDialog(
          title: const Text('Start a watch party'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Up to 10 people watch this in sync, with camera, mic and chat. Everyone pays the normal play charge plus 200 credits to UKO on join. '
                  'You can also charge guests a fee - you get 80% (4:1), UKO keeps 20%. Fees paid with bought or ad credits reach your profile wallet as money you can withdraw to M-PESA; fees paid with free credits come to you as credits.',
                  style: TextStyle(fontSize: 13),
                ),
                TextFormField(
                  initialValue: feeInput,
                  keyboardType: TextInputType.number,
                  onChanged: (v) {
                    feeInput = v;
                    if (feeError != null) setDialog(() => feeError = null);
                  },
                  decoration: InputDecoration(
                    labelText: 'Fee to join, in credits (0 = free)',
                    errorText: feeError,
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: listed,
                  onChanged: (v) => setDialog(() => listed = v),
                  title: const Text('Public', style: TextStyle(fontSize: 14)),
                  subtitle: const Text(
                    'List it on Watch Parties so anyone can find and join',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            TextButton(
              onPressed: () {
                final trimmed = feeInput.trim();
                final v = trimmed.isEmpty ? 0 : int.tryParse(trimmed);
                if (v == null || v < 0 || v > 1000) {
                  setDialog(() => feeError = 'Enter a whole number from 0 to 1000');
                  return;
                }
                Navigator.pop(c, (fee: v, listed: listed));
              },
              child: const Text('Start watch party'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    _creatingParty = true;
    try {
      final created = await PartyApi.post('create', {
        'launch': _partyLaunch,
        'fee': choice.fee,
        'listed': choice.listed,
      });
      if (!mounted) return;
      if (created['status'] != true) {
        showUkoAlert(context, 'Watch party', '${created['message'] ?? 'Could not start the watch party'}');
        return;
      }
      final code = '${(created['party'] as Map)['code']}';
      _startParty(code, asRole: 'host');
      showUkoAlert(
        context,
        'Watch party started',
        'Share the code $code${choice.listed ? ' - it is also listed on Watch Parties' : ''}. Friends join from the menu: watch parties.',
      );
    } catch (e) {
      if (mounted) showUkoAlert(context, 'Watch party', 'Could not start the watch party: $e');
    } finally {
      _creatingParty = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Media Kit playback & player database update
  // ---------------------------------------------------------------------------

  Future<void> _configureNativeMpv() async {
    final dynamic platform = _player.platform;
    if (platform == null) return;
    const props = <String, String>{
      'hwdec': 'auto-safe',
      'network-timeout': '60',
      'force-seekable': 'yes',
      'hr-seek': 'yes',
      'demuxer-seekable-cache': 'yes',
      'demuxer-max-bytes': '67108864',
      'demuxer-max-back-bytes': '33554432',
      'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
    };
    for (final entry in props.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {}
    }
  }

  Future<void> _openMedia({double? resumeAtMs}) async {
    try {
      _pendingResumeMs = resumeAtMs;
      await _configureNativeMpv();
      final url = _videoUrl;
      await _player.open(
        Media(url, httpHeaders: isDirectMediaUrl(Uri.parse(url)) ? mediaAccessHeaders() : const {}),
        play: true,
      );
    } catch (e) {
      _pendingResumeMs = null;
      debugPrint('media_kit open error: $e');
      if (mounted) setState(() => _isLoadingVideo = false);
    }
  }

  /// Port of midlleware/video.jsx `handleCanPlay()` -> `updatePlayer()`.
  void _handleCanPlay() {
    // Don't hide spinner here — wait for actual "playing"
    _updatePlayer();
  }

  /// Port of midlleware/video.jsx `updatePlayer()` on canPlay:
  /// sends `id` and `player: playerData` (`index`, `type`, `id`, `token`, `quality`, `size`, `stream`, `mode`).
  Future<void> _updatePlayer() async {
    if (_playerUpdated) return;
    final player = _playerVar;
    _playerUpdated = true;

    final streamMode = (player['mode'] == 'tv' || player['stream'] == 'tv')
        ? 'tv'
        : (player['mode'] == 'movie' || player['stream'] == 'movie')
            ? 'movie'
            : (truthy(_season) || truthy(_serieID))
                ? 'tv'
                : 'movie';

    final playerData = {
      'index': player['index'],
      'type': player['type'],
      'id': player['id'] ?? _id,
      'token': player['token'],
      'quality': player['quality'],
      'size': player['size'],
      'stream': truthy(player['stream']) ? player['stream'] : streamMode,
      'mode': truthy(player['mode']) ? player['mode'] : streamMode,
    };

    if (Api.updatePlayer.isEmpty) return;

    // replays arrive without token/quality (player:true flag) - don't overwrite the stored play data with nulls
    if (!truthy(playerData['token']) || !truthy(playerData['quality'])) {
      debugPrint(
        'updatePlayer skipped: token or quality missing '
        '(token: ${playerData['token']}, quality: ${playerData['quality']})',
      );
      return;
    }

    try {
      await Http.postJson(Api.updatePlayer, {
        'id': playerData['id'],
        'player': playerData,
      });
    } catch (e) {
      debugPrint('updatePlayer failed: $e');
    }
  }

  Future<void> _processPayment() async {
    final email = await Prefs.user;
    final paidRes = await Http.postJson(Api.userPaid, {'id': _id, 'email': email});
    if (!mounted || paidRes is! Map) return;
    if (truthy(paidRes['status'])) {
      final res = await Http.postJson(Api.updateUserCredits, {
        'type': _type,
        'id': _id,
        'email': email,
      });
      if (!mounted || res is! Map) return;
      if (!truthy(res['success'])) {
        Navigator.of(context).maybePop();
      }
      return;
    }

    final res = await Http.postJson(Api.payUserCredits, {
      'credit': 50,
      'data': {
        'receipt': 'player',
        'player-type': [_type],
        'title': _id,
        if (_eden) ...{
          'eden': true,
          'content': truthy(_edenSeries) ? 'tv' : 'movie',
          'series': _edenSeries,
        } else ...{
          'content': _isTv ? 'tv' : 'movie',
          'series': _serieID,
        },
      },
      'email': email,
    });
    if (!mounted || res is! Map) return;
    if (truthy(res['status'])) {
      final paidWith = paidWithOf(res);
      showAwesomeAlert(context, 'success', paidWith ?? 'paid with credits');
    } else {
      Navigator.of(context).maybePop();
    }
  }

  // ---------------------------------------------------------------------------
  // Subtitles (subFiles from SpeedSubtitlesStoredFiles -> SpeedSubtitlesFiles -> StoreSub -> HostSub fallback)
  // Subtitles URL as in web app player and vlc.dart
  // ---------------------------------------------------------------------------

  String _buildSubUri(String file) {
    if (file.startsWith('http://') || file.startsWith('https://')) {
      return withMediaAccessKey(file);
    }
    if (file.startsWith('movie/') || file.startsWith('tv/')) {
      return withMediaAccessKey('${Api.hostSub}/$file');
    }
    final prefix = _isTv ? 'tv/${js(_id)}' : 'movie/${js(_id)}';
    return withMediaAccessKey('${Api.hostSub}/$prefix/$file');
  }

  static List<String> _extractSubtitleNames(dynamic filesList) {
    if (filesList is! List) return const [];
    final List<String> result = [];
    for (final item in filesList) {
      if (item is Map) {
        final names = item['names'];
        if (names is List) {
          for (final n in names) {
            if (n != null) {
              final s = '$n'.trim();
              if (s.isNotEmpty) result.add(s);
            }
          }
        } else if (item['file'] != null || item['name'] != null || item['uri'] != null) {
          final s = '${or([item['file'], item['name'], item['uri']])}'.trim();
          if (s.isNotEmpty) result.add(s);
        }
      } else if (item != null) {
        final s = '$item'.trim();
        if (s.isNotEmpty) result.add(s);
      }
    }
    return result;
  }

  Future<void> _fetchSubtitles() async {
    List<String> files = [];
    final isTv = _isTv;
    try {
      if (Api.speedSubtitlesStoredFiles.isNotEmpty) {
        final typesToTry = isTv ? ['episode', 'tv'] : ['movie'];
        for (final t in typesToTry) {
          final cached = await Http.postJson(Api.speedSubtitlesStoredFiles, {
            'id': _id,
            'type': t,
            if (truthy(_serieID)) 'serieID': _serieID,
          });
          if (cached is Map && truthy(cached['status']) && cached['files'] is List) {
            files = _extractSubtitleNames(cached['files']);
            if (files.isNotEmpty) break;
          }
        }

        if (files.isEmpty && isTv && truthy(_serieID) && _serieID != _id) {
          for (final t in ['tv', 'episode']) {
            final cached = await Http.postJson(Api.speedSubtitlesStoredFiles, {
              'id': _serieID,
              'type': t,
            });
            if (cached is Map && truthy(cached['status']) && cached['files'] is List) {
              files = _extractSubtitleNames(cached['files']);
              if (files.isNotEmpty) break;
            }
          }
        }
      }

    } catch (e) {
      debugPrint('Subtitles fetch error: $e');
    }

    if (!mounted) return;
    setState(() {
      _subFiles = files;
      _selectedSubIndex = 0;
      _subtitleReady = true;
      if (_videoLoaded) _isLoadingVideo = false;
    });
    await _applySubtitle();
  }

  Future<void> _applySubtitle() async {
    try {
      if (!_caption || _subFiles.isEmpty) {
        await _player.setSubtitleTrack(SubtitleTrack.no());
        return;
      }
      final idx = _selectedSubIndex.clamp(0, _subFiles.length - 1);
      final file = _subFiles[idx];
      final uri = _buildSubUri(file);
      final title = file.split('/').last.split('.').first;
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(uri, title: title.isNotEmpty ? title : 'English', language: 'en'),
      );
    } catch (e) {
      debugPrint('setSubtitleTrack error: $e');
    }
  }

  void _selectSubtitleTrack(int index) {
    if (index < 0 || index >= _subFiles.length) return;
    setState(() {
      _selectedSubIndex = index;
      _caption = true;
    });
    _applySubtitle();
    RemoteService.instance.subtitle(true);
    _showControls();
    _downloadSelectedSubtitle(index);
  }

  String _buildDownloadSubUrl(String subFile, String idStr) {
    if (subFile.startsWith('http://') || subFile.startsWith('https://')) {
      return subFile;
    }
    if (Api.downloadSubtitle.isNotEmpty) {
      if (subFile.startsWith('movie/') || subFile.startsWith('tv/')) {
        return '${Api.downloadSubtitle}/$subFile';
      }
      final prefix = _isTv ? 'tv/$idStr' : 'movie/$idStr';
      return '${Api.downloadSubtitle}/$prefix/$subFile';
    }
    return _buildSubUri(subFile);
  }

  Future<String?> _downloadSelectedSubtitle([int? index]) async {
    final idStr = js(_id);
    if (idStr.isEmpty || idStr == 'null') return null;

    if (_subFiles.isEmpty && !_subtitleReady) {
      await _fetchSubtitles();
    }

    String? subUrl;
    String? fallbackUrl;

    if (_subFiles.isNotEmpty) {
      final idx = (index ?? _selectedSubIndex).clamp(0, _subFiles.length - 1);
      final subFile = _subFiles[idx];
      subUrl = _buildDownloadSubUrl(subFile, idStr);
      fallbackUrl = _buildSubUri(subFile);
    } else if (Api.hostSub.isNotEmpty) {
      final prefix = _isTv ? 'tv/$idStr' : 'movie/$idStr';
      subUrl = '${Api.hostSub}/$prefix';
    }

    if (subUrl == null || subUrl.isEmpty) return null;

    if (mounted) setState(() => _subtitleProgress = 0);

    String? subtitlePath;
    try {
      debugPrint('Downloading subtitle from: $subUrl');
      subtitlePath = await OfflineStore.downloadFile(
        'subtitle',
        subUrl,
        idStr,
        onProgress: (p) {
          if (mounted) setState(() => _subtitleProgress = p);
        },
      );
    } catch (e) {
      debugPrint('subtitle download failed: $e');
    }

    if (subtitlePath == null && fallbackUrl != null && fallbackUrl != subUrl) {
      try {
        debugPrint('Fallback downloading subtitle from: $fallbackUrl');
        subtitlePath = await OfflineStore.downloadFile(
          'subtitle',
          fallbackUrl,
          idStr,
          onProgress: (p) {
            if (mounted) setState(() => _subtitleProgress = p);
          },
        );
      } catch (e) {
        debugPrint('fallback subtitle download failed: $e');
      }
    }

    if (subtitlePath != null && mounted) {
      setState(() => _subtitleProgress = 100);
      try {
        await OfflineStore.updateSubtitle(idStr, subtitlePath);
      } catch (_) {}
    }

    return subtitlePath;
  }

  // ---------------------------------------------------------------------------
  // Logo & TV Seasons / Episodes (GraphQL + TMDB fallback + More Seasons)
  // ---------------------------------------------------------------------------

  Future<void> _fetchMovieLogoIfNeeded() async {
    if (truthy(_logoPath)) return;
    final idInt = parseIntOr(_id, -1);
    if (idInt < 0) return;
    final keys = KeyService.instance;
    await keys.ready;

    try {
      final fetched = await Gql.query(kFetchImageQuery, {
        'type': 'movie',
        'episode': -1,
        'season': -1,
        'id': idInt,
      });
      final image = fetched?['image'];
      if (image is Map && truthy(image['success']) && image['data'] is Map) {
        final data = image['data'] as Map;
        final path = data['path']?.toString();
        final logo = data['logo']?.toString();
        if (mounted) {
          setState(() {
            if (truthy(path) && !truthy(_images)) _images = path;
            if (truthy(logo)) _logoPath = logo;
          });
        }
        if (truthy(_logoPath)) return;
      }

      if (keys.movieDb.isNotEmpty && keys.apiKey.isNotEmpty) {
        final json = await Http.getJson('${keys.movieDb}movie/${js(_id)}/images?api_key=${keys.apiKey}');
        if (json is Map && mounted) {
          final data = Map<String, dynamic>.from(json);
          final path = pickBestImagePath(data);
          final logo = pickBestLogoPath(data);
          Gql.mutate(kAddImageMutation, {
            'meta_data': {
              'type': 'movie',
              'season': -1,
              'episode': -1,
              'id': idInt,
            },
            'data': {
              'id': data['id'],
              'path': path,
              if (logo != null && logo.isNotEmpty) 'logo': logo,
            },
          });
          setState(() {
            if (truthy(path) && !truthy(_images)) _images = path;
            if (truthy(logo)) _logoPath = logo;
          });
        }
      }
    } catch (e) {
      debugPrint('_fetchMovieLogoIfNeeded error: $e');
    }
  }

  Future<void> _imageRing(Map<String, dynamic>? payload) async {
    final keys = KeyService.instance;
    final tvId = _serieID ?? _id;
    final tvIdInt = parseIntOr(tvId, -1);

    Future<({String path, String? logo})> freshFetch() async {
      final json = await Http.getJson('${keys.movieDb}tv/${js(tvId)}/images?api_key=${keys.apiKey}');
      final data = json is Map ? Map<String, dynamic>.from(json) : <String, dynamic>{};
      final path = pickBestImagePath(data);
      final logo = pickBestLogoPath(data);
      Gql.mutate(kAddImageMutation, {
        'meta_data': {
          'type': 'tv',
          'season': -1,
          'episode': -1,
          'id': tvIdInt,
        },
        'data': {
          'id': data['id'],
          'path': path,
          if (logo != null && logo.isNotEmpty) 'logo': logo,
        },
      });
      return (path: path, logo: logo);
    }

    if (payload != null && truthy(payload['success']) && payload['data'] is Map) {
      final data = payload['data'] as Map;
      final path = data['path']?.toString();
      final logo = data['logo']?.toString();
      if (mounted) {
        setState(() {
          if (truthy(path)) _images = path;
          if (truthy(logo) && !truthy(_logoPath)) _logoPath = logo;
        });
      }
      if (!truthy(_logoPath) && keys.movieDb.isNotEmpty && keys.apiKey.isNotEmpty) {
        final fresh = await freshFetch();
        if (mounted && truthy(fresh.logo)) {
          setState(() => _logoPath = fresh.logo);
        }
      }
    } else if (keys.movieDb.isNotEmpty && keys.apiKey.isNotEmpty) {
      final fresh = await freshFetch();
      if (mounted) {
        setState(() {
          if (truthy(fresh.path)) _images = fresh.path;
          if (truthy(fresh.logo) && !truthy(_logoPath)) _logoPath = fresh.logo;
        });
      }
    }
  }

  Future<void> _fetchTV(dynamic seasonNumber, dynamic seasonID) async {
    final keys = KeyService.instance;
    final tvId = _serieID ?? _id;

    Future<Map<String, dynamic>> freshFetch() async {
      final json = await Http.getJson(
          '${keys.movieDb}tv/${js(tvId)}/season/${js(seasonNumber)}?api_key=${keys.apiKey}');
      if (json is! Map) return <String, dynamic>{};
      final data = Map<String, dynamic>.from(json);
      final newData = Map<String, dynamic>.from(data);
      newData['episodes'] = asMapList(data['episodes'])
          .map((e) => Map<String, dynamic>.from(e)
            ..remove('crew')
            ..remove('guest_stars')
            ..remove('cast'))
          .toList();
      Gql.mutate(_insertSeasonMutation, {'single': newData});
      return data;
    }

    final fetched = await Gql.query(_fetchSeasonQuery, {'id': parseIntOr(seasonID, -1)});
    final s = fetched?['season'];
    Map<String, dynamic> tvData;
    if (s is Map && s['episodes'] == null) {
      tvData = await freshFetch();
    } else if (s is Map && truthy(s['success'])) {
      tvData = Map<String, dynamic>.from(stripTypename(s) as Map);
    } else {
      tvData = await freshFetch();
    }
    if (!mounted || tvData.isEmpty) return;
    setState(() {
      final sn = tvData['season_number'];
      final existingIdx = _tv.indexWhere((x) => x['season_number'] == sn);
      if (existingIdx >= 0) {
        _tv[existingIdx] = tvData;
      } else {
        _tv.add(tvData);
        _tv.sort((a, b) => toNum(a['season_number']).compareTo(toNum(b['season_number'])));
      }
    });
  }

  Future<void> _tvRing(Map<String, dynamic>? payload) async {
    final keys = KeyService.instance;
    final tvId = _serieID ?? _id;

    Future<Map<String, dynamic>?> freshSingleFetch() async {
      final json = await Http.getJson('${keys.movieDb}tv/${js(tvId)}?api_key=${keys.apiKey}');
      if (json is! Map) return null;
      final data = Map<String, dynamic>.from(json);
      Gql.mutate(_insertTvMutation, {'single': data});
      return data;
    }

    Map<String, dynamic>? serie;
    if (payload != null && payload['seasons'] == null) {
      serie = await freshSingleFetch();
    } else if (payload != null && truthy(payload['success'])) {
      serie = Map<String, dynamic>.from(stripTypename(payload) as Map);
    } else {
      serie = await freshSingleFetch();
    }

    if (serie != null && serie['seasons'] is List) {
      final seasons = asMapList(serie['seasons']);
      if (mounted) {
        setState(() => _seasonsList = seasons);
      }
      for (final s in seasons) {
        final sn = toNum(s['season_number']).toInt();
        if (sn > 0) {
          await _fetchTV(sn, s['id']);
        }
      }
    }
  }

  Future<void> _oneRing() async {
    final keys = KeyService.instance;
    await keys.ready;
    final tvId = _serieID ?? _id;
    final tvIdInt = parseIntOr(tvId, -1);
    final fetched = await Gql.query(_fetchCombinedQuery, {
      'tv': {'id': '$tvId'},
      'image': {'type': 'tv', 'episode': -1, 'season': -1, 'id': tvIdInt},
      'credit': {'id': tvIdInt, 'season': -1, 'episode': -1},
    });
    final tp = fetched?['tvPayload'];
    if (tp is Map) {
      _tvRing(tp['tv'] is Map ? Map<String, dynamic>.from(tp['tv'] as Map) : null);
      _imageRing(tp['image'] is Map ? Map<String, dynamic>.from(tp['image'] as Map) : null);
    } else {
      _tvRing(null);
      _imageRing(null);
    }
  }

  void _loadMoreSeasons() {
    if (_loadingMoreSeasons) return;
    if (_seasonsToShow < _tv.length) {
      setState(() {
        _loadingMoreSeasons = true;
        _seasonsToShow += 4;
        _loadingMoreSeasons = false;
      });
    }
  }

  static int _currentWeek() {
    final now = DateTime.now();
    final startOfYear = DateTime(now.year);
    final pastDaysOfYear = now.difference(startOfYear).inMilliseconds / 86400000;
    return ((pastDaysOfYear + (startOfYear.weekday % 7) + 1) / 7).ceil();
  }

  /// Port of player.jsx / speed.jsx `openPlay(season_number, episode_number, episodeID)` + vlc.dart `_renderEpisodes`.
  Future<void> _openEpisode(Map<String, dynamic> item) async {
    if (_openingEpisode) return;
    _openingEpisode = true;
    try {
      final episodeID = item['id'];
      final seasonNum = item['season_number'];
      final episodeNum = item['episode_number'];
      final bgPath = or([_images, item['still_path'], P.str(p, 'background')]);

      // Check if episode has a direct UKO upload (url.fileName)
      final urlObj = item['url'];
      if (urlObj is Map && truthy(urlObj['fileName'])) {
        final isExpiredCam = urlObj['quality'] == 'CAM' && _currentWeek() > toNum(urlObj['week']);
        if (!isExpiredCam) {
          final speedState = {
            'stream': 'tv',
            'id': episodeID,
            'name': _serieName,
            'season': seasonNum,
            'episode': episodeNum,
            'background': bgPath,
            'logo': _logoPath,
            'dash': urlObj.containsKey('dash'),
            'serieID': _serieID ?? _id,
            'serie_name': _serieName,
            'date': item['air_date'],
            'anime': _anime,
            'url_path': urlObj['fileName'],
          };
          _navRoute(Routes.videoSpeed, speedState, tvPath: TvPaths.videoSpeed);
          return;
        }
      }

      // Check if episode has a cached player token
      final playerObj = item['player'];
      if (playerObj is Map && truthy(playerObj['token'])) {
        final airDate = '${item['air_date'] ?? ''}';
        unawaited(storeForPlayer(
          player: playerObj,
          url: item['url'],
          id: episodeID,
          serieID: _serieID ?? _id,
          anime: _anime,
          stream: 'episode',
          name: _serieName,
          season: seasonNum,
          episode: episodeNum,
          imdbId: _imdbId,
          year: airDate.length >= 4 ? airDate.substring(0, 4) : airDate,
          date: item['air_date'],
        ));
        final res = await Http.postJson(Api.play, {
          'token': playerObj['token'],
          'id': episodeID,
          'index': playerObj['index'],
          'quality': playerObj['quality'],
          'stream': playerObj['stream'],
          'size': playerObj['size'],
        });
        if (!mounted) return;
        if (res is Map && truthy(res['status'])) {
          final airDate = '${item['air_date'] ?? ''}';
          final playState = {
            'id': episodeID,
            'index': playerObj['index'],
            'type': playerObj['type'],
            'background': bgPath,
            'logo': _logoPath,
            'player': {
              'index': playerObj['index'],
              'type': playerObj['type'] ?? 'movie',
              'id': episodeID,
              'token': playerObj['token'],
              'quality': playerObj['quality'],
              'size': playerObj['size'],
              'stream': 'tv',
              'mode': 'tv',
            },
            'serieID': _serieID ?? _id,
            'serie_name': _serieName,
            'season': seasonNum,
            'episode': episodeNum,
            'date': item['air_date'],
            'year': airDate.length >= 4 ? airDate.substring(0, 4) : airDate,
            'anime': _anime,
            'token': playerObj['token'],
            'quality': playerObj['quality'],
            'size': playerObj['size'],
            'stream': playerObj['stream'] ?? 'episode',
            'url': res['url'],
          };
          _navRoute(Routes.videoPlay, playState, replace: true, tvPath: TvPaths.third);
          return;
        }
      }

      // Fallback: open the episode screen
      _navRoute(
        Routes.tvEpisode,
        {
          'stream': 'series',
          'id': _serieID ?? _id,
          'episodeID': episodeID,
          'season': seasonNum,
          'episode': episodeNum,
          'name': _serieName,
          'background': item['still_path'] ?? _images,
          'logo': _logoPath,
          'anime': _anime,
          if (_seasonsList.isNotEmpty) 'moveSeasons': jsonEncode(_seasonsList),
          if (_episodesArr != null) 'moveEpisodes': jsonEncode(_episodesArr),
        },
        tvPath: TvPaths.tvEpisode,
      );
    } finally {
      _openingEpisode = false;
    }
  }

  /// Auto-next episode when playback completes (port of player.jsx & speed.jsx `autoNext`).
  void _onVideoCompleted() {
    if (!truthy(_season) || !truthy(_episode) || _tv.isEmpty) return;
    final curSeason = parseIntOr(_season, -1);
    final curEpisode = parseIntOr(_episode, -1);
    if (curSeason < 0 || curEpisode < 0) return;

    Map<String, dynamic>? nextEp;
    final seasonMap = _tv.where((s) => parseIntOr(s['season_number'], -1) == curSeason).firstOrNull;
    if (seasonMap != null) {
      final eps = asMapList(seasonMap['episodes']);
      nextEp = eps.where((e) => parseIntOr(e['episode_number'], -1) == curEpisode + 1).firstOrNull;
    }
    if (nextEp == null) {
      final nextSeasonMap = _tv.where((s) => parseIntOr(s['season_number'], -1) == curSeason + 1).firstOrNull;
      if (nextSeasonMap != null) {
        final eps = asMapList(nextSeasonMap['episodes']);
        nextEp = eps.where((e) => parseIntOr(e['episode_number'], -1) == 1).firstOrNull;
      }
    }

    if (nextEp != null && mounted) {
      _openEpisode(nextEp);
    }
  }

  // ---------------------------------------------------------------------------
  // Views, Likes & Controls
  // ---------------------------------------------------------------------------

  Future<void> _insertViews() async {
    final res = await Http.postJson(Api.insertViews, {
      'movies_id': _id,
      'email': await Prefs.user,
      'platform': 'mobile',
      'wireframe': 'vlc',
      'type': {
        'name': _serieName,
        'season': _season,
        'episode': _episode,
        'id': _id,
        'serieID': _serieID,
        'anime': _anime,
        'background': _background,
        'mode': _isTv ? 'tv' : 'movie',
      },
    });
    if (res is Map && truthy(res['status']) && mounted) {
      setState(() => _views += toNum(res['count']).toInt());
    }
  }

  Future<void> _changeLike() async {
    final url = _liked ? Api.removeLikes : Api.insertLikes;
    final res = await Http.postJson(url, {
      'movies_id': _id,
      'email': await Prefs.user,
      'platform': 'mobile',
    });
    debugPrint('${res is Map ? res['status'] : null} :status ${_liked ? "remove " : ""}liked');
    if (mounted) setState(() => _liked = !_liked);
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
    if (_refuseGuest()) return;
    setState(() => _paused = !_paused);
    _paused ? _player.pause() : _player.play();
    RemoteService.instance.play(!_paused);
    if (_party != null && _party!.isHost) {
      _party!.syncNow(_paused ? 'pause' : 'play', null, !_paused);
    }
    _showControls();
  }

  void _changeSubtitle() {
    setState(() => _caption = !_caption);
    _applySubtitle();
    RemoteService.instance.subtitle(_caption);
    _showControls();
  }

  void _changeMute() {
    setState(() => _mute = !_mute);
    _player.setVolume(_mute ? 0 : 100);
    RemoteService.instance.mute(_mute);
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

  Future<void> _slideSeek(double value) async {
    if (_refuseGuest()) {
      setState(() => _seeking = false);
      return;
    }
    _showControls();
    final maxMs = _duration > 0 ? _duration : value;
    final targetMs = value.clamp(0.0, maxMs).toDouble();
    final targetDuration = Duration(milliseconds: targetMs.round());
    setState(() {
      _currentTime = targetMs;
      _seekTargetMs = targetMs;
      _seeking = true;
      _paused = false;
      _autoNextTriggered = false;
    });
    _seekGuardUntilMs = DateTime.now().millisecondsSinceEpoch + 1500;
    try {
      await _player.seek(targetDuration);
      if (_paused || !_player.state.playing) {
        await _player.play();
      }
    } catch (e) {
      debugPrint('seek error: $e');
    } finally {
      if (mounted) {
        setState(() {
          _currentTime = targetMs;
          _seeking = false;
        });
      }
    }
    RemoteService.instance.slide(targetMs / 1000.0);
    if (_party != null && _party!.isHost) _party!.syncNow('seek', targetDuration, !_paused);
  }

  Future<void> _skipByMs(double deltaMs) async {
    final baseMs = _seekTargetMs ?? _currentTime;
    final maxMs = _duration > 0 ? _duration : (baseMs + deltaMs.abs());
    final targetMs = (baseMs + deltaMs).clamp(0.0, maxMs).toDouble();
    await _slideSeek(targetMs);
  }

  void _navRoute(String route, Map<String, dynamic> state, {bool replace = false, String? tvPath}) {
    if (replace) {
      Nav.replace(context, route, state);
    } else {
      Nav.push(context, route, state);
    }
    if (tvPath != null) {
      RemoteService.instance.route(tvPath, state);
    } else if (route.contains('episode')) {
      RemoteService.instance.route(TvPaths.tvEpisode, state);
    } else if (route.contains('season')) {
      RemoteService.instance.route(TvPaths.tvSeason, state);
    }
  }

  Future<void> _moreQuality() async {
    if (_openingMoreQuality) return;
    _openingMoreQuality = true;
    final resumeMs = _currentTime;
    final isClientStream = !truthy(p['speed']) && !_eden && truthy(_token) && _index != null;
    try {
      await _player.pause().catchError((_) {});
      if (mounted) setState(() => _paused = true);

      if (isClientStream) {
        await _player.stop().catchError((_) {});
        ActivePlayerRegistry.instance.unregister(_activePlayerToken);
        _activePlayerToken = ActivePlayerRegistry.instance.register(
          ActivePlayerHandle(stopAndClose: _stopAndClose),
        );
        await ActivePlayerRegistry.instance.destroyClientStream(_id, _index);
      }

      if (!mounted) return;
      final resolvedYear = (_year != null && '$_year'.isNotEmpty && '$_year' != 'null')
          ? '$_year'
          : (_date != null && '$_date'.length >= 4 ? '$_date'.substring(0, 4) : null);
      final state = <String, dynamic>{
        'stream': truthy(_season) ? 'episode' : 'movie',
        'id': _id,
        'serieID': _serieID,
        'season': _season,
        'episode': _episode,
        'name': _serieName,
        'background': _images ?? _background,
        'logo': _logoPath,
        'date': _date,
        'year': resolvedYear,
        'imdbId': _imdbId,
        'anime': _anime,
        'fromMoreQuality': true,
      };
      RemoteService.instance.route(TvPaths.videoStream, state);
      await Nav.push(context, Routes.videoStream, state);

      if (isClientStream && mounted && !_resourcesCleaned) {
        ActivePlayerRegistry.instance.unregister(_activePlayerToken);
        _activePlayerToken = ActivePlayerRegistry.instance.register(
          ActivePlayerHandle(
            stopAndClose: _stopAndClose,
            id: _id,
            index: _index,
          ),
        );
        final streamMode = truthy(_season) || truthy(_serieID) ? 'tv' : 'movie';
        if (mounted) {
          setState(() {
            _isLoadingVideo = true;
            _paused = false;
          });
        }
        await Http.postJson(Api.play, {
          'token': _token,
          'id': _id,
          'index': _index,
          'quality': _quality,
          'stream': p['stream'] ?? streamMode,
          'size': p['size'],
        }).catchError((_) => null);
        if (mounted && !_resourcesCleaned) {
          await _openMedia(resumeAtMs: resumeMs);
        }
      }
    } finally {
      _openingMoreQuality = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Offline Download (with video & subtitle progress + 100 credit check)
  // ---------------------------------------------------------------------------

  bool get _isEpisode =>
      truthy(_episode) || _stream == 'tv' || _stream == 'series' || _stream == 'episode';

  Future<({Map<String, dynamic> data, String? posterUrl, String? logoUrl})> _downloadDetails(String idStr) async {
    final idInt = int.tryParse(idStr);
    final fallbackTitle = '${or([p['name'], _serieName, 'Download $idStr'])}';
    final fallbackPoster = P.str(p, 'background') ?? _images;

    if (!_eden && !truthy(_logoPath)) {
      try {
        final keys = KeyService.instance;
        await keys.ready;
        if (keys.movieDb.isNotEmpty && keys.apiKey.isNotEmpty) {
          final tvId = _serieID ?? _id;
          final endpoint = _isEpisode
              ? '${keys.movieDb}tv/${js(tvId)}/images?api_key=${keys.apiKey}'
              : '${keys.movieDb}movie/${js(idStr)}/images?api_key=${keys.apiKey}';
          final json = await Http.getJson(endpoint);
          if (json is Map) {
            final logo = pickBestLogoPath(Map<String, dynamic>.from(json));
            if (truthy(logo)) _logoPath = logo;
          }
        }
      } catch (e) {
        debugPrint('download logo fetch failed: $e');
      }
    }

    String? logoUrl;
    if (truthy(_logoPath)) {
      final lStr = '$_logoPath';
      if (lStr.startsWith('http')) {
        logoUrl = lStr;
      } else if (lStr.startsWith('//')) {
        logoUrl = 'https:$lStr';
      } else if (_eden || EdenImage.isStudio(lStr)) {
        logoUrl = EdenImage.publicUrl(lStr);
      } else {
        final k = KeyService.instance;
        await k.ready;
        logoUrl = '${k.imgPoster}$lStr';
      }
    }

    if (_isEpisode) {
      Map<String, dynamic>? ep;
      if (idInt != null) {
        final data = await Gql.query(_fetchEpisodeQuery, {'id': idInt});
        final e = data?['episode'];
        if (e is Map && truthy(e['success'])) {
          ep = Map<String, dynamic>.from(stripTypename(e) as Map);
        }
      }
      final epName = or([ep?['name'], p['name']]);
      final show = _serieName;
      final sNum = or([_season, ep?['season_number']]);
      final eNum = or([_episode, ep?['episode_number']]);
      final tag = truthy(sNum) && truthy(eNum) ? 'S${js(sNum)}E${js(eNum)}' : '';
      final title = [
        if (truthy(show)) '$show',
        if (tag.isNotEmpty) tag,
        if (truthy(epName) && epName != show) '$epName',
      ].join(' - ');
      final poster = or([ep?['still_path'], fallbackPoster]);
      String? posterUrl;
      if (truthy(poster)) {
        final pStr = '$poster';
        if (pStr.startsWith('http')) {
          posterUrl = pStr;
        } else if (_eden || EdenImage.isStudio(pStr)) {
          posterUrl = EdenImage.publicUrl(pStr);
        } else {
          final k = KeyService.instance;
          await k.ready;
          posterUrl = '${k.imgPoster}$pStr';
        }
      }
      return (
        data: <String, dynamic>{
          ...?ep,
          'id': _id,
          'media_type': 'episode',
          'serie_id': _serieID,
          'serie_name': show,
          'season_number': sNum,
          'episode_number': eNum,
          'title': title.isNotEmpty ? title : fallbackTitle,
          'name': or([epName, fallbackTitle]),
          'poster_path': poster,
          if (truthy(_logoPath)) 'logo': _logoPath,
          'release_date': or([ep?['air_date'], _date]),
          if (_eden) 'eden': true,
        },
        posterUrl: posterUrl,
        logoUrl: logoUrl,
      );
    }

    final fetched = await Gql.query(_fetchSingleMovieQuery, {'id': idStr});
    final single = fetched?['single'] is Map
        ? Map<String, dynamic>.from(stripTypename(fetched!['single']) as Map)
        : <String, dynamic>{};
    final poster = or([single['poster_path'], single['backdrop_path'], fallbackPoster]);
    String? posterUrl;
    if (truthy(poster)) {
      final pStr = '$poster';
      if (pStr.startsWith('http')) {
        posterUrl = pStr;
      } else if (_eden || EdenImage.isStudio(pStr)) {
        posterUrl = EdenImage.publicUrl(pStr);
      } else {
        final k = KeyService.instance;
        await k.ready;
        posterUrl = '${k.imgPoster}$pStr';
      }
    }
    return (
      data: <String, dynamic>{
        ...single,
        'id': single['id'] ?? _id,
        'media_type': 'movie',
        'title': or([single['title'], single['original_title'], fallbackTitle]),
        'name': or([single['title'], single['original_title'], fallbackTitle]),
        'poster_path': poster,
        if (truthy(_logoPath)) 'logo': _logoPath,
        if (_eden) 'eden': true,
      },
      posterUrl: posterUrl,
      logoUrl: logoUrl,
    );
  }

  Future<void> _offlineDownload() async {
    final idStr = js(_id);
    if (idStr.isEmpty || idStr == 'null' || _download) return;

    List<String> keys;
    try {
      keys = await OfflineStore.listVideoKeys();
    } catch (_) {
      keys = [];
    }
    if (!mounted) return;

    if (keys.contains(idStr) || keys.contains('video_$idStr')) {
      final open = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: UkoColors.card,
          title: const Text('Already downloaded', style: TextStyle(color: Colors.white)),
          content: const Text(
            'This title is already in your downloads.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Close', style: TextStyle(color: Colors.white70)),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text(
                'Open Downloads',
                style: TextStyle(color: UkoColors.yellow, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      );
      if (open == true && mounted) Nav.push(context, Routes.offlineDownloads);
      return;
    }

    if (keys.length >= 15) {
      showUkoAlert(context, 'Error', 'storage is full');
      return;
    }

    final email = await Prefs.user;
    final res = await Http.postJson(Api.checkUserCredits, {'username': email});
    if (!mounted) return;
    final sum = res is Map ? res['sum'] : null;
    if (!(truthy(sum) && toNum(sum) > 99)) {
      showUkoAlert(context, 'Error', '100 CREDITS REQUIRED');
      return;
    }

    setState(() {
      _download = true;
      _progress = 0;
      _subtitleProgress = 0;
    });

    // Start downloading subtitle in parallel with video download
    final subtitleFuture = _downloadSelectedSubtitle();

    String? videoPath;
    var paid = false;
    String? paidWith;
    try {
      // 1. Download video (try downloadTwo first, then fallback to download)
      // if (Api.downloadTwo.isNotEmpty && _index != null) {
        final twoUrl = '${Api.downloadTwo}/$idStr/${js(_index)}';
        debugPrint('$twoUrl download url');
        try {
          videoPath = await OfflineStore.downloadFile(
            'video',
            twoUrl,
            idStr,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
            format: '$_type',
          );
        } catch (e) {
          debugPrint('downloadTwo failed: $e');
        }
      // }
      // if (videoPath == null && Api.download.isNotEmpty) {
      //   final fallbackUrl = '${Api.download}/$idStr/${_isEpisode ? "tv" : "movie"}';
      //   try {
      //     videoPath = await OfflineStore.downloadFile(
      //       'video',
      //       fallbackUrl,
      //       idStr,
      //       onProgress: (p) {
      //         if (mounted) setState(() => _progress = p);
      //       },
      //       format: 'mp4',
      //     );
      //   } catch (e) {
      //     debugPrint('download fallback failed: $e');
      //   }
      // }

      if (!mounted) return;
      if (videoPath == null) {
        showUkoAlert(context, 'Not Ready', 'Wait...');
        return;
      }

      // 2. Charge 100 credits only once the video is on disk
      final pay = await Http.postJson(Api.payUserCredits, {
        'credit': 100,
        'data': {
          'receipt': 'download',
          'player-type': [_type],
          'title': _id,
          if (_eden) ...{
            'eden': true,
            'content': truthy(_edenSeries) ? 'tv' : 'movie',
            'series': _edenSeries,
          } else ...{
            'content': _isTv ? 'tv' : 'movie',
            'series': _serieID,
          },
        },
        'email': email,
      });
      if (!mounted) return;
      if (!(pay is Map && truthy(pay['status']))) {
        showUkoAlert(
          context,
          'Payment failed',
          pay is Map && pay['message'] is String
              ? pay['message'] as String
              : 'Your credits could not be used. Try again.',
        );
        return;
      }
      paid = true;
      paidWith = paidWithOf(pay);

      // 3. Download subtitle, details & poster
      String? subtitlePath = await subtitleFuture;
      subtitlePath ??= await _downloadSelectedSubtitle();

      final details = await _downloadDetails(idStr);
      String? imagePath;
      if (details.posterUrl != null) {
        try {
          imagePath = await OfflineStore.downloadFile('image', details.posterUrl!, idStr);
        } catch (e) {
          debugPrint('poster download failed: $e');
        }
      }
      String? logoPath;
      if (details.logoUrl != null && details.logoUrl!.isNotEmpty) {
        try {
          logoPath = await OfflineStore.downloadFile('logo', details.logoUrl!, idStr);
        } catch (e) {
          debugPrint('logo download failed: $e');
        }
      }

      final saved = await OfflineStore.saveVideo(
        videoPath,
        subtitlePath,
        imagePath,
        details.data,
        idStr,
        'mp4',
        logoUri: logoPath,
      );
      if (!mounted) return;
      if (saved.status) {
        showUkoAlert(
          context,
          'Download',
          'Download completed successfully.${paidWith != null ? ' Paid with $paidWith.' : ''}',
        );
      } else {
        showUkoAlert(context, 'Not Downloaded', saved.error ?? 'Could not save video.');
      }
    } catch (e) {
      debugPrint('Download error $e');
      if (mounted) showUkoAlert(context, 'Download failed', '');
    } finally {
      if (!paid && videoPath != null) {
        try {
          final f = File(videoPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (mounted) setState(() => _download = false);
    }
  }

  // ---------------------------------------------------------------------------
  // UI Builders (styled to match SpeedPlayerScreen)
  // ---------------------------------------------------------------------------

  Widget _renderSubtitles(String subFile, int index, double width) {
    final selected = _caption && _selectedSubIndex == index;
    final label = subFile.split('/').last.split('.').first;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: InkWell(
        onTap: () => _selectSubtitleTrack(index),
        child: Container(
          width: width * 0.28,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.65),
            border: Border(
              left: BorderSide(
                color: selected ? UkoColors.yellow : Colors.white,
                width: selected ? 4 : 2,
              ),
            ),
          ),
          alignment: Alignment.centerLeft,
          child: Text(
            label.isNotEmpty ? label : 'Sub ${index + 1}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? UkoColors.yellow : Colors.white,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Widget _renderEpisodes(Map<String, dynamic> item, double width) {
    final isCurrent = truthy(_season) &&
        truthy(_episode) &&
        parseIntOr(item['season_number'], -1) == parseIntOr(_season, -2) &&
        parseIntOr(item['episode_number'], -1) == parseIntOr(_episode, -2);
    final hasFastPlay = (item['url'] is Map && truthy((item['url'] as Map)['fileName'])) ||
        (item['player'] is Map && truthy((item['player'] as Map)['token']));

    return InkWell(
      onTap: () => _openEpisode(item),
      child: Container(
        width: width * 0.45,
        margin: EdgeInsets.all(width * 0.45 * 0.005),
        padding: const EdgeInsets.only(left: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          border: Border(
            left: BorderSide(
              color: isCurrent ? UkoColors.yellow : Colors.white,
              width: isCurrent ? 4 : 2,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${item['name'] ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isCurrent ? UkoColors.yellow : Colors.white,
                fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
              ),
            ),
            Text(
              'episode ${js(item['episode_number'])}${hasFastPlay ? ' • Ready' : ''}',
              style: const TextStyle(color: Colors.white),
            ),
            Row(
              children: [
                const Icon(Icons.star_border, size: 18, color: UkoColors.yellow),
                Text(
                  ' ${toFixed1(item['vote_average'])}',
                  style: const TextStyle(color: UkoColors.yellow),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _renderSeasons(Map<String, dynamic> item, double width) {
    final count = toNum(item['episode_count']);
    final epWord = count > 1 ? 'episodes' : '.episode';
    return InkWell(
      onTap: () => _navRoute(
        Routes.tvSeason,
        {
          'stream': 'series',
          'id': _serieID ?? _id,
          'seasonID': item['id'],
          'season': item['season_number'],
          'name': _serieName,
          'seasons': _seasonsList.isNotEmpty ? jsonEncode(_seasonsList) : null,
          'anime': _anime,
          'background': truthy(item['poster_path']) ? item['poster_path'] : '/image/logo3.png',
          'logo': _logoPath,
        },
        tvPath: TvPaths.tvSeason,
      ),
      child: Container(
        width: width * 0.45,
        margin: EdgeInsets.all(width * 0.45 * 0.005),
        padding: const EdgeInsets.only(left: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          border: const Border(left: BorderSide(color: Colors.white, width: 2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${item['name'] ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white),
            ),
            Text(
              'season ${js(item['season_number'])} || (${js(item['episode_count'])} $epWord)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white),
            ),
            Row(
              children: [
                const Icon(Icons.star_border, size: 18, color: UkoColors.yellow),
                Text(
                  ' ${toFixed1(item['vote_average'])}',
                  style: const TextStyle(color: UkoColors.yellow),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTitleOrLogo() {
    final seasonEpisodeSuffix = [
      if (truthy(_season)) 'Season ${js(_season)}',
      if (truthy(_episode)) 'Episode ${js(_episode)}',
    ].join(' || ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (truthy(_logoPath))
          SizedBox(
            height: 65,
            width: 240,
            child: _eden
                ? EdenImage(
                    path: _logoPath,
                    fit: BoxFit.contain,
                  )
                : Picture(
                    picture: _logoPath,
                    fit: BoxFit.contain,
                    alignment: Alignment.centerLeft,
                  ),
          )
        else
          Text(
            'Playing ${_serieName ?? ''}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
        if (seasonEpisodeSuffix.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              seasonEpisodeSuffix,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final visibleSeasons = _tv.take(_seasonsToShow).toList();

    return Scaffold(
      backgroundColor: Colors.black,
      body: ListenableBuilder(
        listenable: RemoteService.instance,
        builder: (context, _) {
          final connected = RemoteService.instance.connected;
          return Listener(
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
                // Fullscreen Media Kit Video
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Video(
                      controller: _controller,
                      controls: NoVideoControls,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),

                // Loading / Buffering Overlay (suppressed during watch party syncing)
                if (_isLoadingVideo && _party == null) const PlayerLoadingOverlay(),

                // Controls & Seasons/Subtitles Overlay
                if (_controlsVisible)
                  Positioned.fill(
                    child: NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        _resetIdleTimer();
                        if (notification.metrics.pixels >=
                            notification.metrics.maxScrollExtent - 100) {
                          _loadMoreSeasons();
                        }
                        return false;
                      },
                      child: ListView(
                        padding: const EdgeInsets.only(top: 16, left: 12, right: 12, bottom: 32),
                        children: [
                          // Header: Logo (or serie_name), Season/Episode, Views, More Quality
                          SizedBox(height: size.width * 0.05),
                          _buildTitleOrLogo(),
                          Row(
                            children: [
                              Text('$_views ', style: const TextStyle(color: Colors.white)),
                              const Icon(Icons.visibility_outlined, color: Colors.white),
                              const SizedBox(width: 16),
                              InkWell(
                                onTap: _moreQuality,
                                child: const Text(
                                  'More Quality',
                                  style: TextStyle(
                                    color: Colors.white,
                                    decoration: TextDecoration.underline,
                                    decorationColor: Colors.white,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              PlayerHidePill(onTap: _hideControls),
                            ],
                          ),
                          const SizedBox(height: 4),
                          InkWell(
                            onTap: _moreQuality,
                            child: const Text(
                              'If movie is not playing, click More Quality',
                              style: TextStyle(
                                color: UkoColors.yellow,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          SizedBox(height: size.width * 0.16),

                          // Player Transport Controls Row
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (!_guestLocked) ...[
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
                              ],
                              PlayerRoundButton(
                                width: size.width,
                                onTap: _changeLike,
                                child: Icon(
                                  Icons.thumb_up_outlined,
                                  color: _liked ? UkoColors.yellow : Colors.black,
                                ),
                              ),
                              PlayerRoundButton(
                                width: size.width,
                                onTap: _download ? null : _offlineDownload,
                                child: Icon(
                                  Icons.arrow_downward,
                                  color: _download ? UkoColors.yellow : Colors.black,
                                ),
                              ),
                              PlayerRoundButton(
                                width: size.width,
                                marginPct: 0.005,
                                onTap: _changeSubtitle,
                                child: Icon(
                                  Icons.closed_caption_outlined,
                                  color: _caption ? UkoColors.yellow : Colors.black,
                                ),
                              ),
                              PlayerRoundButton(
                                width: size.width,
                                marginPct: 0.005,
                                onTap: _changeMute,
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

                          // Watch Party & Remote Control Row
                          Row(
                            children: [
                              InkWell(
                                onTap: _party == null
                                    ? _createParty
                                    : () => setState(() => _partyPanel = !_partyPanel),
                                child: Container(
                                  margin: EdgeInsets.all(size.width * 0.01),
                                  height: 50,
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  decoration: BoxDecoration(
                                    color: Colors.black,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: UkoColors.yellow, width: 2),
                                  ),
                                  alignment: Alignment.center,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.groups, color: UkoColors.yellow, size: 18),
                                      const SizedBox(width: 6),
                                      Text(
                                        _party == null
                                            ? 'Start a watch party'
                                            : (_partyPanel ? 'Hide watch party' : 'Show watch party'),
                                        style: const TextStyle(color: UkoColors.yellow),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              InkWell(
                                onTap: () => RemoteService.instance.toggle(),
                                child: Container(
                                  margin: EdgeInsets.all(size.width * 0.01),
                                  width: size.width * 0.1,
                                  height: 50,
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.black,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: UkoColors.yellow, width: 2),
                                  ),
                                  alignment: Alignment.center,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      'Remote: ${connected ? "ON" : "OFF"}',
                                      style: const TextStyle(color: UkoColors.yellow),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),

                          // Offline Download Progress Bars
                          if (_download) ...[
                            const Text('Video Progress', style: TextStyle(color: Colors.white)),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: 256,
                              height: 16,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: (_progress.clamp(0, 100)) / 100.0,
                                  backgroundColor: const Color(0xFFE5E7EB),
                                  valueColor: const AlwaysStoppedAnimation(Color(0xFF22C55E)),
                                ),
                              ),
                            ),
                            Text('$_progress%', style: const TextStyle(color: Colors.white)),
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              children: [
                                const Text('Subtitle Progress', style: TextStyle(color: Colors.white)),
                                if (_subFiles.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: UkoColors.yellow.withValues(alpha: 0.25),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(color: UkoColors.yellow, width: 0.8),
                                    ),
                                    child: const Text(
                                      'click subtitle below to download',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: UkoColors.yellow,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: 256,
                              height: 16,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: (_subtitleProgress.clamp(0, 100)) / 100.0,
                                  backgroundColor: const Color(0xFFE5E7EB),
                                  valueColor: const AlwaysStoppedAnimation(Color(0xFF22C55E)),
                                ),
                              ),
                            ),
                            Text('$_subtitleProgress%', style: const TextStyle(color: Colors.white)),
                          ],

                          // Subtitles Track Selector List
                          if (_subFiles.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Container(
                                  height: 36,
                                  alignment: Alignment.centerLeft,
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  color: Colors.white.withValues(alpha: 0.8),
                                  child: Text(
                                    'Subtitles (${_subFiles.length})',
                                    style: const TextStyle(
                                      fontSize: 16,
                                      color: Colors.black,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: UkoColors.yellow.withValues(alpha: 0.25),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: UkoColors.yellow, width: 1),
                                  ),
                                  child: const Text(
                                    'click subtitle below to download',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(
                              height: 64,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                itemCount: _subFiles.length,
                                itemBuilder: (context, index) =>
                                    _renderSubtitles(_subFiles[index], index, size.width),
                              ),
                            ),
                          ] else ...[
                            const SizedBox(height: 8),
                            const Text('No subtitles', style: TextStyle(color: Colors.white70, fontSize: 13)),
                          ],

                          // Seasons & Episodes Lists (with More Seasons pagination)
                          if (truthy(_season) && visibleSeasons.isNotEmpty) ...[
                            for (final item in visibleSeasons)
                              Container(
                                margin: const EdgeInsets.only(top: 5),
                                height: 150,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      height: 40,
                                      width: size.width * 0.3,
                                      alignment: Alignment.centerLeft,
                                      padding: const EdgeInsets.symmetric(horizontal: 8),
                                      color: Colors.white.withValues(alpha: 0.8),
                                      child: Text(
                                        'Season ${js(item['season_number'])}',
                                        style: const TextStyle(
                                          fontSize: 18,
                                          color: Colors.black,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        child: ListView.builder(
                                          scrollDirection: Axis.horizontal,
                                          itemCount: asMapList(item['episodes']).length,
                                          itemBuilder: (context, i) => _renderEpisodes(
                                            asMapList(item['episodes'])[i],
                                            size.width,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (_tv.length > _seasonsToShow)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                    onPressed: _loadMoreSeasons,
                                    style: TextButton.styleFrom(
                                      backgroundColor: Colors.black.withValues(alpha: 0.75),
                                      side: const BorderSide(color: UkoColors.yellow, width: 1.5),
                                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                    ),
                                    icon: const Icon(Icons.expand_more, color: UkoColors.yellow),
                                    label: Text(
                                      'More Seasons (${_tv.length - _seasonsToShow} more)',
                                      style: const TextStyle(
                                        color: UkoColors.yellow,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],

                          // All Seasons Horizontal List
                          if (_seasonsList.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Container(
                              height: 40,
                              width: size.width * 0.3,
                              alignment: Alignment.centerLeft,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              color: Colors.white.withValues(alpha: 0.8),
                              child: const Text(
                                'Seasons',
                                style: TextStyle(
                                  fontSize: 18,
                                  color: Colors.black,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            SizedBox(
                              height: 110,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: ListView.builder(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: _seasonsList.length,
                                  itemBuilder: (context, i) =>
                                      _renderSeasons(_seasonsList[i], size.width),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                // Watch Party Floating Reactions Layer
                if (_party != null)
                  Positioned.fill(child: PartyReactionsLayer(room: _party!)),

                // Watch Party Drawer Panel
                if (_party != null && _partyPanel)
                  Positioned(
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: size.width * 0.34,
                    child: SafeArea(
                      left: false,
                      child: PartyPanel(
                        room: _party!,
                        onLeave: _leaveParty,
                        tvViewing: _tvViewing,
                        onShowOnTv: () {
                          setState(() => _tvViewing = true);
                          _player.setVolume(0);
                          RemoteService.instance.route(
                            TvPaths.party,
                            {'code': _party!.code},
                            true,
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
      ),
    );
  }
}
