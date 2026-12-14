import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:uko_mobile/core/entry.dart';

void main() {
  test('shouldInterceptEntry allows local service ports and excludes subdomains/media/sockets (#22, #23)', () {
    expect(shouldInterceptEntry(Uri.parse('http://localhost:4502/user/signin/android')), isTrue);
    expect(shouldInterceptEntry(Uri.parse('http://192.168.100.3:4502/user/signin/android')), isTrue);
    expect(shouldInterceptEntry(Uri.parse('http://localhost:4502/credits/sum/android')), isTrue);
    expect(shouldInterceptEntry(Uri.parse('http://localhost:4520/reactions/list')), isTrue);

    expect(shouldInterceptEntry(Uri.parse('https://user.uko-app.co.ke/credits/sum/android')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://reactions.uko-app.co.ke/reactions/list')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://play.uko-app.co.ke/download/123')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://play.uko-app.co.ke/speed/123')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://speed.uko-app.co.ke/dash/1/1.mpd')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://play.uko-app.co.ke/proxy-image?url=x')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://socket.uko-app.co.ke/socket.io/')), isFalse);
    expect(shouldInterceptEntry(Uri.parse('https://eden.uko-app.co.ke/cinema/poster')), isFalse);
  });

  test('buildEntryEnvelope wraps JSON POST, GET, and reserved keys', () {
    final post = buildEntryEnvelope('http://127.0.0.1:4502/user/keys', 'POST', '{"email":"a@b.c"}',
        isJsonContentType: true);
    expect(post.isRaw, isFalse);
    expect(jsonDecode(post.jsonBody!), {'url': 'http://127.0.0.1:4502/user/keys', 'email': 'a@b.c'});

    final get = buildEntryEnvelope('http://127.0.0.1:4520/reactions/list', 'GET', '', isJsonContentType: true);
    expect(get.isRaw, isFalse);
    expect(jsonDecode(get.jsonBody!), {'url': 'http://127.0.0.1:4520/reactions/list', '__method': 'GET'});

    final reserved = buildEntryEnvelope('http://127.0.0.1:4500/database/check-url', 'POST', '{"url":"https://x"}',
        isJsonContentType: true);
    expect(jsonDecode(reserved.jsonBody!), {
      'url': 'http://127.0.0.1:4500/database/check-url',
      '__body': {'url': 'https://x'},
    });
  });

  test('EntrySelector (#24) runs client balancer from X-Entry-Load and cools down failures', () {
    final dev = EntrySelector(
      production: false,
      devUrl: 'http://localhost:7002',
      servers: {'PR': 'https://mobile-entry.uko-app.co.ke', 'DR': 'https://mobile-entry-dr.uko-app.co.ke'},
    );
    expect(dev.currentUrl, 'http://localhost:7002');
    dev.recordResponse({'x-entry-load': '[PR:9,DR:1]'});
    expect(dev.currentUrl, 'http://localhost:7002');

    final t0 = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final prod = EntrySelector(
      production: true,
      devUrl: 'http://localhost:7002',
      servers: {'PR': 'https://mobile-entry.uko-app.co.ke', 'DR': 'https://mobile-entry-dr.uko-app.co.ke'},
      cooldownMs: 30000,
    );
    expect(prod.currentUrlAt(t0), 'https://mobile-entry.uko-app.co.ke');
    // Client picks min load from X-Entry-Load even when X-Entry-Next disagrees
    prod.recordResponse({'x-entry-load': '[PR:5,DR:1]', 'x-entry-next': 'PR'}, t0);
    expect(prod.currentUrlAt(t0), 'https://mobile-entry-dr.uko-app.co.ke');
    prod.recordResponse({'x-entry-load': 'PR:1,DR:9'}, t0);
    expect(prod.currentUrlAt(t0), 'https://mobile-entry.uko-app.co.ke');
    // Failure places PR on cooldown
    prod.markFailed('PR', t0.add(const Duration(seconds: 1)));
    expect(prod.currentUrlAt(t0.add(const Duration(seconds: 2))), 'https://mobile-entry-dr.uko-app.co.ke');
    prod.recordResponse({'x-entry-load': 'PR:0,DR:9'}, t0.add(const Duration(seconds: 5)));
    expect(prod.currentUrlAt(t0.add(const Duration(seconds: 5))), 'https://mobile-entry-dr.uko-app.co.ke');
    prod.recordResponse({'x-entry-load': 'PR:0,DR:9'}, t0.add(const Duration(seconds: 40)));
    expect(prod.currentUrlAt(t0.add(const Duration(seconds: 40))), 'https://mobile-entry.uko-app.co.ke');
  });

  test('EntryClient signs requests and fails over GET on network or 502 error in production', () async {
    var calls = 0;
    final mock = MockClient((req) async {
      calls++;
      if (req.url.host == 'mobile-entry.uko-app.co.ke') {
        if (calls == 1) throw http.ClientException('network down');
        return http.Response('{"status":false}', 503);
      }
      expect(req.url.toString(), 'https://mobile-entry-dr.uko-app.co.ke/');
      expect(req.headers['X-Entry-Key'], 'k1');
      expect(req.headers['X-Uko-Client'], 'mobile');
      expect(req.headers['X-Device-Id'], 'dev-123');
      expect(req.headers['X-Uko-Sig'], isNotEmpty);
      return http.Response('{"ok":true}', 200);
    });

    final client = EntryClient(
      inner: mock,
      apiKey: 'k1',
      enabled: true,
      deviceIdProvider: () async => 'dev-123',
      selector: EntrySelector(
        production: true,
        devUrl: 'http://localhost:7002',
        servers: {'PR': 'https://mobile-entry.uko-app.co.ke', 'DR': 'https://mobile-entry-dr.uko-app.co.ke'},
      ),
    );

    final res = await client.get(Uri.parse('http://localhost:4502/user/keys'));
    expect(res.statusCode, 200);
    expect(calls, 2);
  });

  test('auth-aligned routes send to both PR and DR in production', () async {
    expect(isAuthEntryUrl(Uri.parse('http://localhost:4502/user/signin/android')), isTrue);
    expect(isAuthEntryUrl(Uri.parse('http://localhost:4502/user/signup/verify')), isTrue);
    expect(isAuthEntryUrl(Uri.parse('http://localhost:4502/user/keys')), isFalse);

    final hosts = <String>[];
    final mock = MockClient((req) async {
      hosts.add(req.url.host);
      return http.Response('{"status":true,"server":"${req.url.host}"}', 200);
    });

    final client = EntryClient(
      inner: mock,
      apiKey: 'k1',
      enabled: true,
      deviceIdProvider: () async => 'dev-123',
      selector: EntrySelector(
        production: true,
        devUrl: 'http://localhost:7002',
        servers: {'PR': 'https://mobile-entry.uko-app.co.ke', 'DR': 'https://mobile-entry-dr.uko-app.co.ke'},
      ),
    );

    final res = await client.post(
      Uri.parse('http://localhost:4502/user/signin/android'),
      headers: {'Content-Type': 'application/json'},
      body: '{"email":"a@b.c"}',
    );
    expect(res.statusCode, 200);
    expect(hosts, containsAll(['mobile-entry.uko-app.co.ke', 'mobile-entry-dr.uko-app.co.ke']));
    expect(hosts.length, 2);
  });

  test('checkHealth checks /health and falls back from PR to DR in production', () async {
    final mock = MockClient((req) async {
      expect(req.url.path, '/health');
      if (req.url.host == 'mobile-entry.uko-app.co.ke') {
        throw http.ClientException('PR down');
      }
      return http.Response('{"status":true}', 200);
    });

    final sel = EntrySelector(
      production: true,
      devUrl: 'http://localhost:7002',
      servers: {'PR': 'https://mobile-entry.uko-app.co.ke', 'DR': 'https://mobile-entry-dr.uko-app.co.ke'},
    );
    final client = EntryClient(inner: mock, apiKey: 'k1', enabled: true, selector: sel);
    expect(await client.checkHealth(), isTrue);
    expect(sel.currentUrl, 'https://mobile-entry-dr.uko-app.co.ke');
  });

  test('withMediaAccessKey appends api_key only to direct media/download/subtitle URLs', () {
    expect(
      withMediaAccessKey('https://play.uko-app.co.ke/speed/movie-1.mp4', key: 'mk1'),
      'https://play.uko-app.co.ke/speed/movie-1.mp4?api_key=mk1',
    );
    expect(
      withMediaAccessKey('https://play.uko-app.co.ke/download/subtitles/movie/1/en.vtt', key: 'mk1'),
      'https://play.uko-app.co.ke/download/subtitles/movie/1/en.vtt?api_key=mk1',
    );
    expect(
      withMediaAccessKey('https://client.uko-app.co.ke/client/mobile-playing/1/0/name', key: 'mk1'),
      'https://client.uko-app.co.ke/client/mobile-playing/1/0/name?api_key=mk1',
    );
    expect(
      withMediaAccessKey('https://image.tmdb.org/t/p/w500/a.jpg', key: 'mk1'),
      'https://image.tmdb.org/t/p/w500/a.jpg',
    );
    expect(mediaAccessHeaders(key: 'mk1'), {'X-Media-Key': 'mk1', 'X-Entry-Key': 'mk1'});
  });
}
