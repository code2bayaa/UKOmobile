import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/env.dart';
import '../../core/http.dart';
import '../../core/theme.dart';
import '../../core/util.dart';
import '../../services/graphql.dart';
import '../../services/remote.dart';
import '../../routes.dart';
import '../../widgets/common.dart';
import 'collection.dart';
import 'now_store.dart';
import 'player_shared.dart';

const String _fetchPlayQuery = r'''
    query Play (
        $type: String!
        $season: Int!
        $episode: Int!
        $id : Int!
    ){
        play(
            type:$type,
            episode:$episode,
            season:$season,
            id:$id
        ) {
            tokens {
                title
                link
                seeders
                leechers
                size
                dateUploaded
                quality
                imdbId
                imdbLink
                token
                portal
            }

            success
            error
        }
    }
  ''';

const String _updatePlayMutation = r'''
      mutation UpdatePlay(
          $tokens: [PLAY_DATA_INPUT!]
          $type: String!
          $season: Int!
          $episode: Int!
          $id : Int!
          $token_expire: String
      ) {
          updatePlay(
              tokens: $tokens
              type: $type
              season: $season
              episode: $episode
              id: $id
              token_expire: $token_expire
          ){
              success
              error
          }
      }
    ''';

/// Port of web play.jsx / app/video/stream.tsx: lists the torrent "collections" (qualities)
/// for a movie / episode. Cached tokens come from the `play` GraphQL query;
/// otherwise 5 parallel STREAM rounds (address 1..5) fetch fresh ones, store them
/// with `Api.store` / `Api.storeSub`, and save them with `updatePlay`.
class StreamScreen extends StatefulWidget {
  const StreamScreen({super.key, this.params = const {}});
  final Map<String, dynamic> params;

  @override
  State<StreamScreen> createState() => _StreamScreenState();
}

class _StreamScreenState extends State<StreamScreen> {
  List<Map<String, dynamic>>? _play;
  bool _noMoviesFound = false;
  num _maxRate = 0;
  Map<String, dynamic>? _bests;
  bool _cam = false;
  bool _isRefetching = false;
  int _totalAutoCount = 0;
  int _failedAutoCount = 0;
  bool _isResolved = false;
  int _autoProgress = 0;
  bool _isAutoTesting = false;
  List<dynamic>? _tokensToMutate;

  Map<String, dynamic> get p => widget.params;
  dynamic get _id => p['id'];
  dynamic get _stream => p['stream'];
  dynamic get _name => p['name'];
  dynamic get _year => p['year'];
  dynamic get _resolvedYear {
    if (_year != null && '$_year'.isNotEmpty && '$_year' != 'null') return _year;
    final now = _parseDate(_date);
    if (now != null) return now.year;
    if (_date != null && '$_date'.length >= 4) return int.tryParse('$_date'.substring(0, 4));
    return null;
  }
  dynamic get _date => p['date'];
  dynamic get _imdbId => p['imdbId'];
  dynamic get _season => p['season'];
  dynamic get _episode => p['episode'];
  dynamic get _background => p['background'];
  dynamic get _anime => p['anime'];
  bool get _isAnime => truthy(_anime) && '$_anime'.toLowerCase() != 'false' && '$_anime' != '0';
  dynamic get _serieID => p['serieID'];

  String get _type => _stream == 'series'
      ? 'tv'
      : _stream == 'season'
          ? 'season'
          : _stream == 'episode'
              ? 'episode'
              : 'movie';

  @override
  void initState() {
    super.initState();
    _fetchToken();
  }

  /// `new Date(date)`; null when invalid (JS Invalid Date).
  DateTime? _parseDate(dynamic v) {
    if (v == null) return null;
    return DateTime.tryParse('$v');
  }

  static bool _isSmall(dynamic size) =>
      truthy(size) && RegExp(r'mib|mb', caseSensitive: false).hasMatch('$size');
  static bool _isLarge(dynamic size) =>
      truthy(size) && RegExp(r'gib|gb', caseSensitive: false).hasMatch('$size');
  static num _sizeNum(dynamic size) {
    final m = RegExp(r'[\d.]+').firstMatch('$size');
    return m == null ? 0 : (num.tryParse(m.group(0)!) ?? 0);
  }

  /// JS Array.prototype.sort is stable; Dart's List.sort is not.
  static List<T> _stableSort<T>(List<T> list, int Function(T a, T b) cmp) {
    final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
    indexed.sort((a, b) {
      final c = cmp(a.$2, b.$2);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2];
  }

  List<Map<String, dynamic>> _smallThenLarge(List<Map<String, dynamic>> list) {
    final smallest = list.where((t) => _isSmall(t['size'])).toList();
    final largest = _stableSort(list.where((t) => _isLarge(t['size'])).toList(), (a, b) {
      final first = _sizeNum(a['size']);
      final second = _sizeNum(b['size']);
      if (first == 0 || second == 0) return 0;
      return (first - second).sign.toInt();
    });
    final otherSized = list.where((t) => !_isSmall(t['size']) && !_isLarge(t['size'])).toList();
    return [...smallest, ...largest, ...otherSized];
  }

  /// Appends deduplicated [incoming] streams after [existing] streams without
  /// re-filtering or reordering existing entries.
  List<Map<String, dynamic>> _mergeTokens(
    List<Map<String, dynamic>> existing,
    List<Map<String, dynamic>> incoming,
  ) {
    final seen = <String>{};
    final combined = <Map<String, dynamic>>[];

    String keyOf(Map<String, dynamic> t) {
      final token = t['token']?.toString() ?? '';
      final link = t['link']?.toString() ?? '';
      return token.isNotEmpty
          ? token
          : (link.isNotEmpty ? link : "${t['title']}_${t['quality']}_${t['size']}");
    }

    for (final t in existing) {
      final key = keyOf(t);
      if (key.isNotEmpty && seen.add(key)) {
        combined.add(t);
      }
    }

    for (final t in incoming) {
      final key = keyOf(t);
      if (key.isNotEmpty && seen.add(key)) {
        combined.add({
          ...t,
          'seeders': toNum(t['seeders']),
          'leechers': toNum(t['leechers']),
          'portal': t['portal'] == false ? 0 : (t['portal'] ?? 0),
        });
      }
    }

    return combined;
  }

  List<Map<String, dynamic>> _cleanTokens(
    List<Map<String, dynamic>> tokens, {
    bool updateState = true,
  }) {
    if (tokens.isEmpty) return [];
    var sorted = _stableSort(
        List<Map<String, dynamic>>.from(tokens), (a, b) => (toNum(b['seeders']) - toNum(a['seeders'])).sign.toInt());
    final maxRate = toNum(sorted[0]['seeders']);
    bool isBestChoice(Map<String, dynamic> t) =>
        truthy(t['quality']) && RegExp('best choice', caseSensitive: false).hasMatch('${t['quality']}');
    bool isAnimePortal(Map<String, dynamic> t) =>
        _isAnime && (t['portal'] == 0 || t['portal'] == false);
    bool isCam(Map<String, dynamic>? b) =>
        b != null && truthy(b['quality']) && RegExp('CAM', caseSensitive: false).hasMatch('${b['quality']}');
    Map<String, dynamic>? pickBest(List<Map<String, dynamic>> list) {
      var indexed = 0;
      var next = 1;
      Map<String, dynamic>? best = list.isNotEmpty ? list[indexed] : null;
      while (isCam(best) && list.length > next) {
        best = list[next];
        indexed = next;
        next += 1;
      }
      return best;
    }

    if (maxRate == 0) {
      final ordered = _smallThenLarge(sorted
          .map((t) => {
                ...t,
                'rate': 10,
                'seeders': toNum(t['seeders']),
                'leechers': toNum(t['leechers']),
                'portal': t['portal'] == false ? 0 : t['portal'],
              })
          .toList());
      final best = pickBest(ordered);
      if (updateState && mounted) {
        setState(() {
          _maxRate = 0;
          _bests = best != null ? {...best} : null;
        });
      }
      return ordered;
    } else {
      sorted = sorted.map((data) {
        final rate = isBestChoice(data) ? 10 : ((toNum(data['seeders']) / maxRate) * 10);
        return {...data, 'rate': rate};
      }).toList();
    }

    var target = 9.8;
    var newSorted = sorted.where((t) => toNum(t['rate']) > target || isBestChoice(t) || isAnimePortal(t)).toList();
    newSorted = _smallThenLarge(newSorted);

    var retry = 0;
    while (newSorted.length < 5 && retry < 6 && target > 0.3) {
      target -= 0.3;
      newSorted = sorted.where((t) => toNum(t['rate']) > target || isBestChoice(t) || isAnimePortal(t)).toList();
      newSorted = _smallThenLarge(newSorted);
      retry++;
    }

    final best = pickBest(newSorted);

    if (updateState && mounted) {
      setState(() {
        _bests = best != null ? {...best} : null;
        if (newSorted.isNotEmpty) _maxRate = maxRate;
      });
    }

    return newSorted
        .map((t) => {
              ...t,
              'seeders': truthy(t['seeders']) ? toNum(t['seeders']) : t['seeders'],
              'leechers': truthy(t['leechers']) ? toNum(t['leechers']) : t['leechers'],
              'portal': t['portal'] == false ? 0 : t['portal'],
            })
        .toList();
  }

  void _nowStore(List<Map<String, dynamic>> moviesToStore) {
    runNowStore(
      moviesToStore,
      id: _id,
      anime: _anime,
      stream: _stream,
      serieID: _serieID,
      name: _name,
      season: _season,
      episode: _episode,
      imdbId: _imdbId,
      year: _resolvedYear,
      date: _date,
      cam: _cam,
    );
  }

  bool _alertedNoMovies = false;
  bool _alertedTryLater = false;

  Future<void> _getMoreQualities() async {
    if (_isRefetching) return;
    setState(() {
      _isRefetching = true;
      _isAutoTesting = false;
    });

    try {
      final now = DateTime.tryParse(_date ?? '');
      final dayStr = now == null ? 'NaN' : now.day.toString().padLeft(2, '0');
      final monthStr = now == null ? 'NaN' : now.month.toString().padLeft(2, '0');
      final streamUrl = Api.stream;
      if (streamUrl.isEmpty) return;

      Future<dynamic> getStream(int round) async {
        Future<dynamic> fetchSource() => Http.post(Api.stream, {
              'name': _name,
              'anime': _isAnime,
              'imdbId': _imdbId,
              'year': _resolvedYear,
              'season': _season,
              'episode': _episode,
              'id': _id,
              'serieID': _serieID,
              'stream': _stream,
              'address': round,
              'day': dayStr,
              'month': monthStr,
            });

        dynamic response;
        bool ok(dynamic r) => r != null && r.statusCode >= 200 && r.statusCode < 300;
        var count = 1;
        while (!ok(response)) {
          if (count > 5) break;
          response = await fetchSource();
          if (!mounted) return false;
          if (count > 1) {
            await Future<void>.delayed(const Duration(seconds: 5));
            if (!mounted) return false;
          }
          count++;
        }

        if (!ok(response)) return false;
        dynamic body;
        try {
          body = jsonDecode(utf8.decode(response.bodyBytes));
        } catch (_) {
          return false;
        }
        if (body is! Map || !mounted) return false;
        if (truthy(body['status'])) {
          _cam = truthy(body['CAMconvert']);
          final movies = asMapList(body['movies']);
          if (movies.isNotEmpty) return movies;
        }
        return false;
      }

      final portalRounds = _isAnime ? [1, 2, 3, 4, 5] : [2, 3, 4, 5];
      final portals = await Future.wait([
        for (final iter in portalRounds)
          getStream(iter).then((movies) => (round: iter - 1, movies: movies)).catchError((Object e) {
            debugPrint('Stream rejected: $e');
            return (round: iter - 1, movies: false);
          }),
      ]);
      if (!mounted) return;

      final newlyFetchedTokens = <Map<String, dynamic>>[];
      for (final p in portals) {
        final round = p.round;
        final portalResult = p.movies;
        if (portalResult is! List<Map<String, dynamic>>) continue;

        final presentSeason = portalResult.where((t) => t['season'] is List && (t['season'] as List).isNotEmpty).firstOrNull;
        if (presentSeason != null) {
          final noSeason = portalResult
              .where((t) => t['season'] is! List || (t['season'] as List).isEmpty)
              .map((t) => {...t, 'portal': round})
              .toList();
          final withSeason = asMapList(presentSeason['season']).map((t) => {...t, 'portal': round}).toList();
          final cleanedNoSeason = _cleanTokens(noSeason, updateState: false);
          final cleanedWithSeason = _cleanTokens(withSeason, updateState: false);
          newlyFetchedTokens.addAll(cleanedNoSeason.map((t) => {...t, 'portal': round}));
          newlyFetchedTokens.addAll(cleanedWithSeason.map((t) => {...t, 'portal': round}));
        } else {
          final cleaned = _cleanTokens(
            portalResult.map((t) => {...t, 'portal': round}).toList(),
            updateState: false,
          );
          newlyFetchedTokens.addAll(cleaned);
        }
      }

      if (newlyFetchedTokens.isNotEmpty) {
        final existingTokens = (_play ?? []).whereType<Map<String, dynamic>>().toList();
        final combined = _mergeTokens(existingTokens, newlyFetchedTokens);
        num combinedMaxRate = 0;
        for (final t in combined) {
          final s = toNum(t['seeders']);
          if (s > combinedMaxRate) combinedMaxRate = s;
        }
        Map<String, dynamic>? nextBest = _bests;
        if (nextBest == null && combined.isNotEmpty) {
          nextBest = combined
                  .where((t) => !(truthy(t['quality']) && RegExp('CAM', caseSensitive: false).hasMatch('${t['quality']}')))
                  .firstOrNull ??
              combined.first;
        }

        if (mounted) {
          setState(() {
            _noMoviesFound = false;
            _play = combined;
            _tokensToMutate = combined;
            _maxRate = combinedMaxRate;
            if (nextBest != null) _bests = {...nextBest};
          });
        }
        _nowStore(combined);

        const allowedKeys = {
          'title',
          'link',
          'seeders',
          'leechers',
          'size',
          'dateUploaded',
          'quality',
          'imdbId',
          'imdbLink',
          'token',
          'portal',
        };
        try {
          await Gql.mutate(_updatePlayMutation, {
            'type': _type,
            'season': parseIntOr(_season, -1),
            'episode': parseIntOr(_episode, -1),
            'id': parseIntOr(_id, -1),
            'tokens': combined
                .map((v) => {
                      for (final e in v.entries)
                        if (allowedKeys.contains(e.key)) e.key: e.value,
                    })
                .toList(),
            'token_expire': jsIsoNow(),
          });
        } catch (err) {
          debugPrint('mutateUpdatePlay in getMoreQualities error: $err');
        }
      }
    } catch (e) {
      debugPrint('getMoreQualities error: $e');
    } finally {
      if (mounted) setState(() => _isRefetching = false);
    }
  }

  Future<void> _fetchFresh() async {
    final now = _parseDate(_date);
    final dayStr = now == null ? 'NaN' : '${now.day}'.padLeft(2, '0');
    final monthStr = now == null ? 'NaN' : '${now.month}'.padLeft(2, '0');
    _alertedNoMovies = false;
    _alertedTryLater = false;

    Future<dynamic> getStream(int round) async {
      Future<dynamic> fetchSource() => Http.post(Api.stream, {
            'name': _name,
            'anime': _isAnime,
            'imdbId': _imdbId,
            'year': _resolvedYear,
            'season': _season,
            'episode': _episode,
            'id': _id,
            'serieID': _serieID,
            'stream': _stream,
            'address': round,
            'day': dayStr,
            'month': monthStr,
          });

      dynamic response;
      bool ok(dynamic r) => r != null && r.statusCode >= 200 && r.statusCode < 300;
      var count = 1;
      while (!ok(response)) {
        if (count > 5) break;
        response = await fetchSource();
        if (!mounted) return false;
        if (count > 1) {
          await Future<void>.delayed(const Duration(seconds: 30));
          if (!mounted) return false;
        }
        count++;
      }

      if (!ok(response)) {
        if (!_alertedTryLater && mounted) {
          _alertedTryLater = true;
          showUkoAlert(context, 'error', 'try again later');
        }
        return false;
      }

      dynamic body;
      try {
        body = jsonDecode(utf8.decode(response.bodyBytes));
      } catch (_) {
        return false;
      }
      if (body is! Map || !mounted) return false;
      final error = body['error'];
      if (error != null && error == 'No movies found matching the criteria') {
        if (!_alertedNoMovies) {
          _alertedNoMovies = true;
          showUkoAlert(context, 'server $round: looking at next server', '$error');
        }
        return false;
      } else if (error != null && error == 'Network error. Try again later') {
        if (!_alertedTryLater) {
          _alertedTryLater = true;
          showUkoAlert(context, 'server $round:$error', '$error');
        }
        return false;
      }
      if (truthy(body['status'])) {
        _cam = truthy(body['CAMconvert']);
        final movies = asMapList(body['movies']);
        if (movies.isNotEmpty) {
          return movies;
        }
      }
      return false;
    }

    try {
      final portalRounds = _isAnime ? [1, 2, 3, 4, 5] : [2, 3, 4, 5];
      final portals = await Future.wait([
        for (final iter in portalRounds)
          getStream(iter).then((movies) => (round: iter - 1, movies: movies)).catchError((Object e) {
            debugPrint('Stream rejected: $e');
            return (round: iter - 1, movies: false);
          }),
      ]);
      if (!mounted) return;

      if (portals.every((p) => p.movies == false)) {
        setState(() {
          _noMoviesFound = true;
          _play = const [];
        });
        return;
      }

      final cleanedTokens = <Map<String, dynamic>>[];
      final portalGroups = <List<Map<String, dynamic>>>[];

      for (final p in portals) {
        final round = p.round;
        final portalResult = p.movies;
        if (portalResult is! List<Map<String, dynamic>>) continue;

        final presentSeason = portalResult.where((t) => t['season'] is List && (t['season'] as List).isNotEmpty).firstOrNull;
        if (presentSeason != null) {
          final noSeason = portalResult
              .where((t) => t['season'] is! List || (t['season'] as List).isEmpty)
              .map((t) => {...t, 'portal': round})
              .toList();
          final withSeason = asMapList(presentSeason['season']).map((t) => {...t, 'portal': round}).toList();
          final cleanedNoSeason = _cleanTokens(noSeason);
          final cleanedWithSeason = _cleanTokens(withSeason);

          final taggedNoSeason = cleanedNoSeason.map((t) => {...t, 'portal': round}).toList();
          final taggedWithSeason = cleanedWithSeason.map((t) => {...t, 'portal': round}).toList();

          portalGroups.add([...taggedNoSeason, ...taggedWithSeason]);
          cleanedTokens.addAll([...taggedNoSeason, ...taggedWithSeason]);
        } else {
          final cleaned = _cleanTokens(portalResult.map((t) => {...t, 'portal': round}).toList());
          portalGroups.add(cleaned);
          cleanedTokens.addAll(cleaned);
        }
      }

      final allTokens = [for (final g in portalGroups) ...g];
      if (allTokens.isNotEmpty) {
        _nowStore(allTokens);
      }
      _tokensToMutate = cleanedTokens;

      if (cleanedTokens.isEmpty) {
        if (mounted) {
          setState(() {
            _noMoviesFound = true;
            _play = const [];
          });
        }
        return;
      }

      final bestOverall = cleanedTokens
              .where((t) => !(truthy(t['quality']) && RegExp('CAM', caseSensitive: false).hasMatch('${t['quality']}')))
              .firstOrNull ??
          cleanedTokens.first;
      if (mounted) {
        setState(() {
          _bests = {...bestOverall};
          _play = [...cleanedTokens];
          if (_isAuto) {
            _totalAutoCount = _play!.length + (_bests != null ? 1 : 0);
            _failedAutoCount = 0;
            _isResolved = false;
            _autoProgress = 100;
            _isAutoTesting = true;
          }
        });
      }

      if (cleanedTokens.isNotEmpty) {
        final allowedKeys = {
          'title',
          'link',
          'seeders',
          'leechers',
          'size',
          'dateUploaded',
          'quality',
          'imdbId',
          'imdbLink',
          'token',
          'portal',
        };
        Gql.mutate(_updatePlayMutation, {
          'type': _type,
          'season': parseIntOr(_season, -1),
          'episode': parseIntOr(_episode, -1),
          'id': parseIntOr(_id, -1),
          'tokens': cleanedTokens
              .map((v) => {
                    for (final e in v.entries)
                      if (allowedKeys.contains(e.key)) e.key: e.value,
                  })
              .toList(),
          'token_expire': jsIsoNow(),
        });
      }
    } catch (e) {
      debugPrint('fetchFresh error $e');
    }
  }

  Future<void> _fetchToken([int round = 1]) async {
    if (_play != null) return;
    final data = await Gql.query(_fetchPlayQuery, {
      'type': _type,
      'episode': parseIntOr(_episode, -1),
      'season': parseIntOr(_season, -1),
      'id': parseIntOr(_id, -1),
    });
    if (!mounted) return;
    if (round == 1 && data == null) {
      await _fetchToken(2);
      return;
    }
    final play = data?['play'];
    final tokens = play is Map && play['tokens'] is List ? asMapList(stripTypename(play['tokens'])) : null;
    if (play is! Map ||
        play['error'] == 'no records found' ||
        play['error'] == 'no token found' ||
        play['error'] == 'no token(s) found' ||
        tokens == null ||
        tokens.isEmpty) {
      await _fetchFresh();
    } else {
      if (tokens.isNotEmpty) setState(() => _maxRate = toNum(tokens[0]['seeders']));
      final cleaned = _cleanTokens(tokens);
      if (cleaned.isNotEmpty) {
        debugPrint("now storing...");
        _nowStore(cleaned);
        if (mounted) {
          setState(() {
            _play = [...cleaned];
            if (_isAuto) {
              _totalAutoCount = _play!.length + (_bests != null ? 1 : 0);
              _failedAutoCount = 0;
              _isResolved = false;
              _autoProgress = 100;
              _isAutoTesting = true;
            }
          });
        }
      } else {
        await _fetchFresh();
      }
    }
  }

  void _alert(String title, String message) {
    if (!mounted) return;
    showAwesomeAlert(context, title, message);
  }

  bool get _isAuto => widget.params['auto'] == true;
  bool get _fromMoreQuality => truthy(p['fromMoreQuality']);

  void _handlePlaySuccess(Map<String, dynamic> navState) async {
    if (_isAuto) {
      if (_isResolved) return;
      _isResolved = true;
    }
    setState(() => _isAutoTesting = false);

    if (!_isAuto || _fromMoreQuality) {
      final tokenVal = navState['token'];
      final allTokens = <Map<String, dynamic>>[
        if (_bests != null) _bests!,
        ...?_play,
      ];
      final matched = allTokens.cast<Map<String, dynamic>?>().firstWhere(
            (t) => t != null && t['token'] == tokenVal,
            orElse: () => null,
          );
      replaceInCloudStore(
        <String, dynamic>{
          if (matched != null) ...matched,
          'token': tokenVal ?? matched?['token'],
          'quality': navState['quality'] ?? matched?['quality'],
          'size': navState['size'] ?? matched?['size'],
          'stream': navState['stream'] ?? _stream ?? matched?['stream'],
        },
        id: _id,
        anime: _isAnime,
        stream: _stream,
        serieID: _serieID,
        name: _name,
        season: _season,
        episode: _episode,
        imdbId: _imdbId,
        year: _resolvedYear,
        date: _date,
        cam: _cam,
      );
    }

    // mutate DB with tokens ONLY when response is true
    final tokensToSave = _tokensToMutate ?? _play;
    if (tokensToSave != null && tokensToSave.isNotEmpty) {
      const allowedKeys = {
        'title', 'link', 'seeders', 'leechers', 'size',
        'dateUploaded', 'quality', 'imdbId', 'imdbLink', 'token', 'portal',
      };
      try {
        await Gql.mutate(_updatePlayMutation, {
          'type': _type,
          'season': parseIntOr(_season, -1),
          'episode': parseIntOr(_episode, -1),
          'id': parseIntOr(_id, -1),
          'tokens': tokensToSave
              .map((v) => {
                    for (final e in (v as Map).entries)
                      if (allowedKeys.contains(e.key)) e.key: e.value,
                  })
              .toList(),
          'token_expire': jsIsoNow(),
        });
      } catch (err) {
        debugPrint("mutateUpdatePlay on success error: $err");
      }
    }

    await ActivePlayerRegistry.instance.closeActive();
    if (mounted) {
      Nav.push(context, Routes.videoPlay, navState);
    }
  }

  void _handlePlayFailure(int index) {
    if (_isResolved) return;
    _failedAutoCount++;
    final total = _totalAutoCount > 0 ? _totalAutoCount : 1;
    final remaining = (_totalAutoCount - _failedAutoCount).clamp(0, _totalAutoCount);
    final pct = ((remaining / total) * 100).round();
    setState(() {
      _autoProgress = pct;
    });

    if (_failedAutoCount >= total) {
      setState(() => _isAutoTesting = false);
      _alert('Movie not ready', 'try again later');
    }
  }

    Widget _collection(Map<String, dynamic> t, int index, bool connected, {Key? key}) {
    return Collection(
      key: key,
      id: _id,
      index: index,
      token: t['token'],
      quality: t['quality'],
      size: t['size'],
      seeders: t['seeders'],
      maxRate: _maxRate,
      title: t['title'],
      year: _resolvedYear,
      stream: _stream,
      background: _background,
      logo: P.logo(p),
      serieID: _serieID,
      anime: _anime,
      serieName: _name,
      season: _season,
      episode: _episode,
      connected: connected,
      onAlert: _alert,
      auto: _isAuto,
      onPlaySuccess: _handlePlaySuccess,
      onPlayFailure: _handlePlayFailure,
      autoProgress: _autoProgress,
      isAutoTesting: _isAutoTesting,
    );
  }

  @override
  Widget build(BuildContext context) {
    final play = _play;
    return Scaffold(
      backgroundColor: UkoColors.background,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: RemoteService.instance,
          builder: (context, _) {
            final connected = RemoteService.instance.connected;
            return ListView(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('COLLECTION', style: TextStyle(color: Colors.white, fontSize: 20)),
                    TextButton.icon(
                      onPressed: _isRefetching ? null : _getMoreQualities,
                      icon: _isRefetching
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2, color: UkoColors.yellow),
                            )
                          : const Icon(Icons.refresh, color: UkoColors.yellow, size: 18),
                      label: Text(
                        _isRefetching ? 'Fetching...' : 'Get New Quality',
                        style: const TextStyle(color: UkoColors.yellow, fontSize: 13, fontWeight: FontWeight.bold),
                      ),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        side: const BorderSide(color: UkoColors.yellow),
                      ),
                    ),
                  ],
                ),
                if (_isAuto && _isAutoTesting)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF15151E),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: UkoColors.yellow.withValues(alpha: 0.6)),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Testing stream sources...', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                            Text('$_autoProgress%', style: const TextStyle(color: UkoColors.yellow, fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: (_autoProgress.clamp(0, 100)) / 100.0,
                            minHeight: 8,
                            backgroundColor: Colors.grey.shade800,
                            valueColor: const AlwaysStoppedAnimation<Color>(UkoColors.yellow),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_bests != null && play != null && play.isNotEmpty) ...[
                  const Text('Best Quality', style: TextStyle(color: UkoColors.yellow)),
                  _collection(_bests!, play.length, connected, key: ValueKey('best-${_bests!['token'] ?? '0'}')),
                  const Text('Other Qualities', style: TextStyle(color: UkoColors.yellow)),
                ],
                if (_noMoviesFound)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        const Text('Not Accessible In Your Region', style: TextStyle(color: UkoColors.yellow, fontSize: 18)),
                        const SizedBox(height: 12),
                        TextButton.icon(
                          onPressed: _isRefetching ? null : _getMoreQualities,
                          icon: _isRefetching
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: UkoColors.yellow),
                                )
                              : const Icon(Icons.refresh, color: UkoColors.yellow, size: 18),
                          label: Text(
                            _isRefetching ? 'Fetching...' : 'Get New Quality',
                            style: const TextStyle(color: UkoColors.yellow, fontSize: 14, fontWeight: FontWeight.bold),
                          ),
                          style: TextButton.styleFrom(
                            side: const BorderSide(color: UkoColors.yellow),
                          ),
                        ),
                      ],
                    ),
                  )
                else if (play != null && play.isNotEmpty)
                  for (var i = 0; i < play.length; i++)
                    _collection(play[i], i, connected, key: ValueKey('c-$i-${play[i]['token'] ?? ''}'))
                else
                  SizedBox(
                    height: MediaQuery.of(context).size.height * 0.8,
                    child: const LoadingView(),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
