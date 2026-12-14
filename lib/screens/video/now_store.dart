import '../../core/env.dart';
import '../../core/http.dart';
import '../../core/util.dart';
import '../../services/graphql.dart';

const String kPlayStoreTokensQuery = r'''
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

bool hasCloudUrl(dynamic url) {
  if (url == null) return false;
  if (url is Map) return truthy(url['fileName']);
  if (url is String) return url.trim().isNotEmpty;
  return truthy(url);
}

DateTime? _parseDate(dynamic v) => v == null ? null : DateTime.tryParse('$v');

bool _isSmallOrKb(dynamic size) =>
    truthy(size) && RegExp(r'mib|mb|kib|kb', caseSensitive: false).hasMatch('$size');

bool _isLarge(dynamic size) =>
    truthy(size) && RegExp(r'gib|gb', caseSensitive: false).hasMatch('$size');

num _sizeNum(dynamic size) {
  final m = RegExp(r'[\d.]+').firstMatch('$size');
  return m == null ? 0 : (num.tryParse(m.group(0)!) ?? 0);
}

int _parseIntOr(dynamic v, [int fallback = -1]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse('$v') ?? fallback;
}

List<T> _stableSort<T>(List<T> list, int Function(T a, T b) cmp) {
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = cmp(a.$2, b.$2);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

List<Map<String, dynamic>> sortMoviesForStore(
  List<Map<String, dynamic>> moviesToStore, {
  dynamic season,
  dynamic episode,
}) {
  if (moviesToStore.isEmpty) return [];

  List<Map<String, dynamic>> sizeSorted;
  if (truthy(season) || truthy(episode)) {
    final sorted = _stableSort(
      List<Map<String, dynamic>>.from(moviesToStore),
      (a, b) => (toNum(b['seeders']) - toNum(a['seeders'])).sign.toInt(),
    );
    final smallest = sorted.where((t) => _isSmallOrKb(t['size'])).toList();
    final largest = _stableSort(sorted.where((t) => _isLarge(t['size'])).toList(), (a, b) {
      final first = _sizeNum(a['size']);
      final second = _sizeNum(b['size']);
      return (first - second).sign.toInt();
    });
    if (smallest.isNotEmpty) {
      sizeSorted = [...smallest, ...largest];
    } else if (largest.isNotEmpty) {
      sizeSorted = [...largest];
    } else {
      sizeSorted = sorted;
    }
  } else {
    sizeSorted = _stableSort(
      List<Map<String, dynamic>>.from(moviesToStore),
      (a, b) => (toNum(a['rank']) - toNum(b['rank'])).sign.toInt(),
    ).where((t) {
      if (!truthy(t['size'])) return true;
      return _sizeNum(t['size']) < 13.0;
    }).toList();
  }

  bool matchTitle(Map<String, dynamic> t, String pattern) =>
      truthy(t['title']) && RegExp(pattern, caseSensitive: false).hasMatch('${t['title']}');
  final firstQ = sizeSorted.where((t) => matchTitle(t, '4K') || matchTitle(t, '2160')).toList();
  final secondQ = sizeSorted.where((t) => matchTitle(t, '1080')).toList();
  final thirdQ = sizeSorted.where((t) => matchTitle(t, '720')).toList();
  final fourthQ = sizeSorted.where((t) => matchTitle(t, '480')).toList();

  final base = (firstQ.isEmpty && secondQ.isEmpty && thirdQ.isEmpty && fourthQ.isEmpty)
      ? sizeSorted
      : [...firstQ, ...secondQ, ...thirdQ, ...fourthQ];
  bool isCam(Map<String, dynamic> t) =>
      truthy(t['quality']) && RegExp('CAM', caseSensitive: false).hasMatch('${t['quality']}');
  final notCam = base.where((t) => !isCam(t)).toList();
  final cam = base.where(isCam).toList();
  return [...notCam, ...cam];
}

dynamic _resolveYear(dynamic year, dynamic date, DateTime? now) {
  if (year != null && '$year'.isNotEmpty && '$year' != 'null') return year;
  if (now != null) return now.year;
  if (date != null && '$date'.length >= 4) return int.tryParse('$date'.substring(0, 4));
  return null;
}

/// Posts candidate tokens to cloud storage and subtitle storage unless a cloud `url` is already present.
void _postStorePayload({
  required List<Map<String, dynamic>> sorted,
  dynamic id,
  dynamic anime,
  dynamic stream,
  dynamic serieID,
  dynamic name,
  dynamic season,
  dynamic episode,
  dynamic imdbId,
  dynamic year,
  dynamic date,
  bool cam = false,
  bool replace = false,
}) {
  final now = _parseDate(date);
  final resolvedYear = _resolveYear(year, date, now);

  if (Api.store.isNotEmpty) {
    Http.post(Api.store, {
      'sorted': sorted,
      'id': id,
      'anime': anime,
      'stream': stream,
      'serieID': serieID,
      'name': name,
      'season': season,
      'episode': episode,
      'imdb': imdbId,
      'year': resolvedYear,
      'day': now?.day,
      'month': now?.month,
      'CAMconvert': cam,
      'autoStore': true,
      if (replace) 'replace': true,
    });
  }
  if (Api.storeSub.isNotEmpty) {
    Http.post(Api.storeSub, {
      'id': id,
      'name': name,
      'imdbId': imdbId,
      'serieID': serieID,
      'season': season,
      'episode': episode,
      'year': resolvedYear,
    });
  }
}

/// Posts candidate tokens to cloud storage (`Api.store`) and subtitle storage
/// (`Api.storeSub`) unless playback already uses a cloud URL.
void runNowStore(
  List<Map<String, dynamic>> moviesToStore, {
  dynamic url,
  dynamic id,
  dynamic anime,
  dynamic stream,
  dynamic serieID,
  dynamic name,
  dynamic season,
  dynamic episode,
  dynamic imdbId,
  dynamic year,
  dynamic date,
  bool cam = false,
}) {
  if (hasCloudUrl(url)) return;
  if (moviesToStore.isEmpty) return;

  final sorted = sortMoviesForStore(moviesToStore, season: season, episode: episode);
  if (sorted.isEmpty) return;

  _postStorePayload(
    sorted: sorted,
    id: id,
    anime: anime,
    stream: stream,
    serieID: serieID,
    name: name,
    season: season,
    episode: episode,
    imdbId: imdbId,
    year: year,
    date: date,
    cam: cam,
  );
}

/// Replaces the currently stored or processing cloud video for this title with
/// [selectedToken].
void replaceInCloudStore(
  Map<String, dynamic> selectedToken, {
  dynamic id,
  dynamic anime,
  dynamic stream,
  dynamic serieID,
  dynamic name,
  dynamic season,
  dynamic episode,
  dynamic imdbId,
  dynamic year,
  dynamic date,
  bool cam = false,
}) {
  if (!truthy(id) || !truthy(selectedToken['token'])) return;
  final tokenEntry = <String, dynamic>{
    ...selectedToken,
    if (season != null) 'season': season,
    if (episode != null) 'episode': episode,
  };
  _postStorePayload(
    sorted: [tokenEntry],
    id: id,
    anime: anime,
    stream: stream,
    serieID: serieID,
    name: name,
    season: season,
    episode: episode,
    imdbId: imdbId,
    year: year,
    date: date,
    cam: cam,
    replace: true,
  );
}

/// Queries GraphQL `play(...)` for cached torrent tokens first, falling back to `[player]`,
/// and delegates to `runNowStore` (which skips if `url`/`checkUrl` already exists).
Future<void> storeForPlayer({
  required dynamic player,
  dynamic url,
  dynamic checkUrl,
  dynamic id,
  dynamic anime = false,
  String stream = 'movie',
  dynamic serieID,
  dynamic name,
  dynamic season,
  dynamic episode,
  dynamic imdbId,
  dynamic year,
  dynamic date,
  bool cam = false,
}) async {
  if (hasCloudUrl(url) || hasCloudUrl(checkUrl)) return;
  if (player is! Map) return;

  final playType = stream == 'series'
      ? 'tv'
      : stream == 'season'
          ? 'season'
          : stream == 'episode'
              ? 'episode'
              : 'movie';

  final idInt = _parseIntOr(id, -1);
  List<Map<String, dynamic>> tokens = [];

  if (idInt > 0) {
    try {
      final data = await Gql.query(kPlayStoreTokensQuery, {
        'type': playType,
        'episode': _parseIntOr(episode, -1),
        'season': _parseIntOr(season, -1),
        'id': idInt,
      });
      final raw = data?['play']?['tokens'];
      if (raw is List) {
        tokens = raw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(stripTypename(e) as Map))
            .toList();
      }
    } catch (_) {}
  }

  if (tokens.isEmpty && truthy(player['token'])) {
    tokens = [Map<String, dynamic>.from(player)];
  }
  if (tokens.isEmpty) return;

  runNowStore(
    tokens,
    url: url,
    id: id,
    anime: anime,
    stream: stream,
    serieID: serieID,
    name: name,
    season: season,
    episode: episode,
    imdbId: imdbId,
    year: year,
    date: date,
    cam: cam,
  );
}
