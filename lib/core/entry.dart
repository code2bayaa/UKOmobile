import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../services/prefs.dart';
import 'env.dart';

/// Client-side PR/DR entry server balancer (security.txt #12, #24).
/// In development, always stays on [devUrl].
/// In production, parses X-Entry-Load (e.g. PR:5,DR:1 or [PR:5,DR:1]), chooses the least-loaded healthy server
/// on the client (ties go to configured server order, PR first), and places failed/502-504 servers on cooldown.
class EntrySelector {
  EntrySelector({
    required this.production,
    required this.devUrl,
    required Map<String, String> servers,
    this.cooldownMs = 30000,
  }) : _servers = {
          for (final e in servers.entries)
            if (e.value.trim().isNotEmpty) e.key.toUpperCase(): e.value.trim().replaceAll(RegExp(r'/+$'), ''),
        } {
    _order = _servers.keys.toList();
    _current = _order.contains('PR') ? 'PR' : (_order.isNotEmpty ? _order.first : 'PR');
  }

  final bool production;
  final String devUrl;
  final int cooldownMs;
  final Map<String, String> _servers;
  final Map<String, DateTime> _cooldownUntil = {};
  late final List<String> _order;
  late String _current;

  bool _isHealthy(String name, DateTime now) {
    final until = _cooldownUntil[name];
    return until == null || !until.isAfter(now);
  }

  String _pickHealthyFallback(String excludeName, DateTime now) {
    final healthy = _order.firstWhere(
      (n) => n != excludeName && _isHealthy(n, now),
      orElse: () => '',
    );
    if (healthy.isNotEmpty) return healthy;
    return _order.firstWhere((n) => n != excludeName, orElse: () => _current);
  }

  String currentNameAt([DateTime? now]) {
    if (!production) return 'DEV';
    final ts = now ?? DateTime.now();
    if (!_isHealthy(_current, ts)) {
      _current = _pickHealthyFallback(_current, ts);
    }
    return _current;
  }

  String currentUrlAt([DateTime? now]) {
    if (!production) return devUrl.replaceAll(RegExp(r'/+$'), '');
    final name = currentNameAt(now);
    return _servers[name] ?? _servers['PR'] ?? devUrl.replaceAll(RegExp(r'/+$'), '');
  }

  String get currentName => currentNameAt();

  String get currentUrl => currentUrlAt();

  List<MapEntry<String, String>> get allServers {
    if (!production) {
      final clean = devUrl.replaceAll(RegExp(r'/+$'), '');
      return clean.isEmpty ? const [] : [MapEntry('DEV', clean)];
    }
    return _order.map((name) => MapEntry(name, _servers[name]!)).toList();
  }

  static List<MapEntry<String, int>> parseLoadHeader(String? header) {
    if (header == null || header.trim().isEmpty) return const [];
    final trimmed = header.trim().replaceAll(RegExp(r'^\[|\]$'), '');
    if (trimmed.isEmpty) return const [];
    final out = <MapEntry<String, int>>[];
    for (final part in trimmed.split(',')) {
      final idx = part.indexOf(':');
      if (idx <= 0) continue;
      final name = part.substring(0, idx).trim().toUpperCase();
      final count = int.tryParse(part.substring(idx + 1).trim());
      if (name.isNotEmpty && count != null) out.add(MapEntry(name, count));
    }
    return out;
  }

  void recordResponse(Map<String, String> headers, [DateTime? now]) {
    if (!production) return;
    final ts = now ?? DateTime.now();
    final lower = {for (final e in headers.entries) e.key.toLowerCase(): e.value};

    // #24: Client picks least-loaded healthy server from X-Entry-Load directly.
    final allLoads = parseLoadHeader(lower['x-entry-load']).where((e) => _servers.containsKey(e.key)).toList();
    final healthyLoads = allLoads.where((e) => _isHealthy(e.key, ts)).toList();
    final candidates = healthyLoads.isNotEmpty ? healthyLoads : allLoads;
    if (candidates.isNotEmpty) {
      candidates.sort((a, b) {
        final cmp = a.value.compareTo(b.value);
        return cmp != 0 ? cmp : _order.indexOf(a.key).compareTo(_order.indexOf(b.key));
      });
      _current = candidates.first.key;
      return;
    }

    final next = (lower['x-entry-next'] ?? '').trim().toUpperCase();
    if (next.isNotEmpty && _servers.containsKey(next) && _isHealthy(next, ts)) {
      _current = next;
    }
  }

  String markFailed(String failedName, [DateTime? now]) {
    if (!production || _order.length < 2) return _current;
    final ts = now ?? DateTime.now();
    _cooldownUntil[failedName] = ts.add(Duration(milliseconds: cooldownMs));
    _current = _pickHealthyFallback(failedName, ts);
    return _current;
  }
}

// Local service ports on PR/DR servers (Node or Docker); API subdomains removed (#22, #23).
const _servicePorts = {4500, 4501, 4502, 4504, 4505, 4510, 4520};

// Endpoints that must stay direct (security.txt #10 sockets, #11 media/downloads/images):
// - /download, /download/subtitles: video & subtitle file downloads
// - /dash, /hls, /speed: video streaming manifests, segments, and direct speed streams
// - /client/playing, /client/subtitles (but NOT /client/subtitles/files): raw media/subtitle playback
// - /subtitles (when NOT /subtitles/files): raw subtitle file streams
// - /proxy-image: image proxy URLs
// - /socket.io: socket polling/upgrades
final _excludedPath = RegExp(
  r'^/(download(/|$)|dash(/|$)|hls(/|$)|speed(/|$)|client/playing(/|$)|client/subtitles(?!/files)(/|$)|subtitles(?!/files)(/|$)|proxy-image(/|$)|socket\.io(/|$))',
  caseSensitive: false,
);

final _directMediaPath = RegExp(
  r'^/(download(/|$)|speed(/|$)|dash(/|$)|hls(/|$)|subtitles(?!/files)(/|$)|proxy-image(/|$)|client/((?:tv-|mobile-|kit-|vlc-|test-|test-small-)?playing|subtitles(?!/files)|download|hls)(/|$))',
  caseSensitive: false,
);

String get mediaAccessKey => Env.mediaKey.isNotEmpty ? Env.mediaKey : Env.entryKey;

bool isDirectMediaUrl(Uri uri) {
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  return _directMediaPath.hasMatch(uri.path);
}

String withMediaAccessKey(String rawUrl, {String? key}) {
  final k = key ?? mediaAccessKey;
  if (rawUrl.isEmpty || k.isEmpty) return rawUrl;
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || !isDirectMediaUrl(uri)) return rawUrl;
  if (uri.queryParameters.containsKey('api_key') || uri.queryParameters.containsKey('key')) {
    return rawUrl;
  }
  final params = Map<String, String>.from(uri.queryParameters)..['api_key'] = k;
  return uri.replace(queryParameters: params).toString();
}

Map<String, String> mediaAccessHeaders({String? key}) {
  final k = key ?? mediaAccessKey;
  if (k.isEmpty) return const {};
  return {'X-Media-Key': k, 'X-Entry-Key': k};
}

bool shouldInterceptEntry(Uri uri) {
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  final isBackend = uri.hasPort && _servicePorts.contains(uri.port);
  if (!isBackend) return false;
  return !_excludedPath.hasMatch(uri.path);
}

final _authPath = RegExp(
  r'^/user/(signin|signup|signout|authentication|forgot|change|email|twofactor|tv)(/|$)',
  caseSensitive: false,
);

/// Auth-aligned routes that must be sent to both PR and DR when live (security.txt #18).
bool isAuthEntryUrl(Uri uri) => shouldInterceptEntry(uri) && _authPath.hasMatch(uri.path);

String signEntryRequest(String apiKey, int tsSeconds, String targetUrl) {
  final mac = Hmac(sha256, utf8.encode(apiKey));
  return mac.convert(utf8.encode('$tsSeconds.$targetUrl')).toString();
}

class EntryEnvelope {
  const EntryEnvelope({required this.isRaw, this.jsonBody});
  final bool isRaw;
  final String? jsonBody;
}

EntryEnvelope buildEntryEnvelope(
  String targetUrl,
  String method,
  String? bodyText, {
  required bool isJsonContentType,
}) {
  final upperMethod = method.toUpperCase();
  if (bodyText == null || bodyText.isEmpty) {
    final map = <String, dynamic>{'url': targetUrl};
    if (upperMethod != 'POST') map['__method'] = upperMethod;
    return EntryEnvelope(isRaw: false, jsonBody: jsonEncode(map));
  }
  if (!isJsonContentType) {
    return const EntryEnvelope(isRaw: true);
  }
  dynamic parsed;
  try {
    parsed = jsonDecode(bodyText);
  } catch (_) {
    return const EntryEnvelope(isRaw: true);
  }
  final hasReserved = parsed is Map &&
      (parsed.containsKey('url') || parsed.containsKey('__method') || parsed.containsKey('__body'));
  final envelope = <String, dynamic>{'url': targetUrl};
  if (upperMethod != 'POST') envelope['__method'] = upperMethod;
  if (parsed is Map<String, dynamic> && !hasReserved) {
    envelope.addAll(parsed);
  } else {
    envelope['__body'] = parsed;
  }
  return EntryEnvelope(isRaw: false, jsonBody: jsonEncode(envelope));
}

class EntryClient extends http.BaseClient {
  EntryClient({
    http.Client? inner,
    EntrySelector? selector,
    String? apiKey,
    bool? enabled,
    Future<String> Function()? deviceIdProvider,
  })  : _inner = inner ?? http.Client(),
        _selector = selector ?? _defaultSelector(),
        _apiKey = apiKey ?? Env.entryKey,
        _enabled = enabled ?? (Env.entryEnabled != 'false'),
        _deviceIdProvider = deviceIdProvider ?? _loadOrCreateDeviceId;

  final http.Client _inner;
  final EntrySelector _selector;
  final String _apiKey;
  final bool _enabled;
  final Future<String> Function() _deviceIdProvider;
  static String? _cachedDeviceId;

  static EntrySelector _defaultSelector() => EntrySelector(
        production: Env.environment != 'development',
        devUrl: Env.entry.isNotEmpty ? Env.entry : 'http://localhost:7002',
        servers: {
          'PR': Env.entryLive.isNotEmpty ? Env.entryLive : 'https://mobile-entry.uko-app.co.ke',
          'DR': Env.entryDrLive.isNotEmpty ? Env.entryDrLive : 'https://mobile-entry-dr.uko-app.co.ke',
        },
      );

  static Future<String> _loadOrCreateDeviceId() async {
    if (_cachedDeviceId != null) return _cachedDeviceId!;
    const key = 'uko_entry_device_id';
    final existing = await Prefs.getItem(key);
    if (existing != null && existing.isNotEmpty) {
      _cachedDeviceId = existing;
      return existing;
    }
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final created = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    await Prefs.setItem(key, created);
    _cachedDeviceId = created;
    return created;
  }

  static String get _platformHeader {
    if (kIsWeb) return 'android';
    return Platform.isIOS ? 'ios' : 'android';
  }

  /// #20: check entry /health (falling back from PR to DR in production).
  Future<bool> checkHealth() async {
    if (!_enabled) {
      if (Api.online.isEmpty) return false;
      try {
        final res = await _inner.get(Uri.parse(Api.online)).timeout(const Duration(seconds: 2));
        return res.statusCode >= 200 && res.statusCode < 500;
      } catch (_) {
        return false;
      }
    }
    final servers = _selector.allServers;
    final ordered = servers.length > 1 && _selector.currentName == 'DR' ? servers.reversed.toList() : servers;
    for (final srv in ordered) {
      try {
        final res = await _inner.get(Uri.parse('${srv.value}/health')).timeout(const Duration(seconds: 2));
        if (res.statusCode >= 200 && res.statusCode < 500) return true;
      } catch (_) {
        if (_selector.production) _selector.markFailed(srv.key);
      }
    }
    return false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!_enabled || _apiKey.isEmpty || !shouldInterceptEntry(request.url)) {
      if (isDirectMediaUrl(request.url)) {
        request.headers.addAll(mediaAccessHeaders(key: _apiKey.isNotEmpty ? _apiKey : null));
      }
      return _inner.send(request);
    }

    final targetUrl = request.url.toString();
    final origMethod = request.method.toUpperCase();
    final deviceId = await _deviceIdProvider();

    List<int>? rawBytes;
    EntryEnvelope env = const EntryEnvelope(isRaw: true);
    if (request is http.Request) {
      final ct = (request.headers['content-type'] ?? request.headers['Content-Type'] ?? '').toLowerCase();
      final isJson = request.body.isEmpty || ct.isEmpty || ct.contains('application/json');
      env = buildEntryEnvelope(targetUrl, origMethod, request.body, isJsonContentType: isJson);
      if (env.isRaw) rawBytes = request.bodyBytes;
    } else {
      rawBytes = await request.finalize().toBytes();
    }

    Future<http.StreamedResponse> dispatch(String entryBaseUrl) {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final sig = signEntryRequest(_apiKey, ts, targetUrl);
      final req = http.Request('POST', Uri.parse('$entryBaseUrl/'));
      request.headers.forEach((k, v) {
        final lk = k.toLowerCase();
        if (lk == 'host' || lk == 'content-length' || (!env.isRaw && lk == 'content-type')) return;
        req.headers[k] = v;
      });
      req.headers['X-Entry-Key'] = _apiKey;
      req.headers['X-Uko-Client'] = 'mobile';
      req.headers['X-Platform'] = _platformHeader;
      req.headers['X-Device-Id'] = deviceId;
      req.headers['X-Uko-Ts'] = ts.toString();
      req.headers['X-Uko-Sig'] = sig;

      if (env.isRaw) {
        req.headers['X-Entry-Url'] = targetUrl;
        req.headers['X-Entry-Method'] = origMethod;
        if (rawBytes != null && rawBytes.isNotEmpty) req.bodyBytes = rawBytes;
      } else {
        req.headers['Content-Type'] = 'application/json';
        req.body = env.jsonBody!;
      }
      return _inner.send(req);
    }

    final authServers = _selector.production && isAuthEntryUrl(request.url) ? _selector.allServers : const <MapEntry<String, String>>[];
    if (authServers.length > 1) {
      http.StreamedResponse? chosen;
      Object? firstErr;
      StackTrace? firstSt;
      final results = await Future.wait(authServers.map((srv) async {
        try {
          return MapEntry<String, Object?>(srv.key, await dispatch(srv.value));
        } catch (e, st) {
          firstSt ??= st;
          return MapEntry<String, Object?>(srv.key, e);
        }
      }));
      for (final item in results) {
        if (item.value is http.StreamedResponse) {
          final res = item.value as http.StreamedResponse;
          _selector.recordResponse(res.headers);
          if (chosen == null || (chosen.statusCode >= 500 && res.statusCode < 500)) {
            if (chosen != null) await chosen.stream.drain<void>();
            chosen = res;
          } else {
            await res.stream.drain<void>();
          }
        } else {
          _selector.markFailed(item.key);
          firstErr ??= item.value;
        }
      }
      if (chosen != null) return chosen;
      Error.throwWithStackTrace(firstErr!, firstSt!);
    }

    final usedServer = _selector.currentName;
    final firstUrl = _selector.currentUrl;
    try {
      final res = await dispatch(firstUrl);
      if (_selector.production && res.statusCode >= 502 && res.statusCode <= 504) {
        _selector.markFailed(usedServer);
        final retryUrl = _selector.currentUrl;
        if (origMethod == 'GET' && retryUrl != firstUrl) {
          await res.stream.drain<void>();
          final retryRes = await dispatch(retryUrl);
          _selector.recordResponse(retryRes.headers);
          return retryRes;
        }
        return res;
      }
      _selector.recordResponse(res.headers);
      return res;
    } catch (_) {
      if (_selector.production) {
        _selector.markFailed(usedServer);
        final retryUrl = _selector.currentUrl;
        if (origMethod == 'GET' && retryUrl != firstUrl) {
          final res = await dispatch(retryUrl);
          _selector.recordResponse(res.headers);
          return res;
        }
      }
      rethrow;
    }
  }
}
