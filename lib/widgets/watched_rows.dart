import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/env.dart';
import '../core/http.dart';
import '../core/theme.dart';
import '../core/util.dart';
import '../routes.dart';
import '../services/prefs.dart';
import 'common.dart';
import 'eden_image.dart';
import 'picture.dart';
import 'sweet_page.dart';

/// "watched recently" and "what neighbors are watching" rows at the top of the
/// movies / TV lists (web-app components/watched.jsx). [tv] picks which half of
/// the response is shown. A row that comes back empty (or fails) is hidden.
///
/// - recently: POST Api.recent (…/user/recent, matching web-app REACT_APP_RECENT_VIEWS)
///   with `{session, page}`.
/// - neighbors: POST Api.neighbors (…/user/neighbors, matching web-app REACT_APP_NEIGHBORS_VIEWS)
///   with `{location, session, page}`.
class WatchedRows extends StatefulWidget {
  const WatchedRows({super.key, required this.tv});
  final bool tv;

  @override
  State<WatchedRows> createState() => _WatchedRowsState();
}

class _Row {
  _Row({
    required this.title,
    required this.type,
    required this.page,
    required this.totalPages,
    required this.totalResults,
    required this.items,
  });

  final String title;
  final String type;
  int page;
  int totalPages;
  int totalResults;
  List<Map<String, dynamic>> items;
}

class _WatchedRowsState extends State<WatchedRows> {
  List<_Row> _rows = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant WatchedRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tv != widget.tv) {
      _load();
    }
  }

  Future<void> _load() async {
    final loaded = await Future.wait([
      _loadRow(source: 'recent', title: 'watched recently', page: 1),
      _loadRow(source: 'neighbors', title: 'what neighbors are watching', page: 1),
    ]);
    if (!mounted) return;
    setState(() => _rows = loaded.whereType<_Row>().where((r) => r.items.isNotEmpty).toList());
  }

  Future<_Row?> _loadRow({
    required String source,
    required String title,
    required int page,
  }) async {
    try {
      final url = source == 'recent' ? Api.recent : Api.neighbors;
      final session = await Prefs.session;
      final email = await Prefs.user;
      final body = <String, dynamic>{
        'session': session,
        'page': page,
      };
      if (email != null && email.isNotEmpty) {
        body['email'] = email;
      }
      if (source == 'neighbors') {
        final location = await _location();
        body['location'] = location;
      }
      final res = await Http.postJson(url, body);
      if (res is! Map || res['status'] != true) return null;

      final target = widget.tv ? res['tv'] : (res['movie'] ?? res['movies']);
      final List rawData;
      final int totalResults;
      if (target is Map) {
        rawData = target['data'] is List ? target['data'] as List : const [];
        totalResults = toNum(target['total_results']).toInt();
      } else if (target is List) {
        rawData = target;
        totalResults = target.length;
      } else {
        return null;
      }

      final items = _parseItems(rawData);
      final totalPages = (totalResults / 20).ceil().clamp(1, 999999);

      return _Row(
        title: title,
        type: source,
        page: page,
        totalPages: totalPages,
        totalResults: totalResults,
        items: items,
      );
    } catch (e) {
      debugPrint('$source row failed: $e');
      return null;
    }
  }

  Future<void> _onPageChange(_Row row, int newPage) async {
    final updated = await _loadRow(
      source: row.type,
      title: row.title,
      page: newPage,
    );
    if (!mounted || updated == null) return;
    setState(() {
      row.page = newPage;
      row.totalPages = updated.totalPages;
      row.totalResults = updated.totalResults;
      row.items = updated.items;
    });
  }

  /// The "location" pref holds expo-style placemarks; the web stores views with
  /// ipinfo keys (country = ISO code), which is what /neighbors matches on.
  Future<Map<String, dynamic>> _location() async {
    try {
      final raw = await Prefs.getItem(PrefKeys.location);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      final p = decoded is List && decoded.isNotEmpty ? decoded.first : decoded;
      if (p is! Map) return const {};
      final out = <String, dynamic>{};
      void put(String key, dynamic value) {
        if (value != null && '$value'.isNotEmpty) out[key] = value;
      }
      put('city', p['city']);
      put('region', p['region']);
      put('country', p['isoCountryCode'] ?? p['country']);
      put('postal', p['postalCode'] ?? p['postal']);
      if (p['latitude'] != null && p['longitude'] != null) {
        out['loc'] = '${p['latitude']},${p['longitude']}';
      }
      return out;
    } catch (e) {
      debugPrint('watched rows location: $e');
      return const {};
    }
  }

  bool _isEden(Map<String, dynamic> item) =>
      truthy(item['eden']) || EdenImage.isStudio(item['background']?.toString());

  /// One card per title: a series watched episode by episode shows once, on
  /// its series detail.
  List<Map<String, dynamic>> _parseItems(List rows) {
    final seen = <String>{};
    final items = <Map<String, dynamic>>[];
    for (final row in rows) {
      if (row is! Map) continue;
      try {
        final type = row['movie_type'];
        final item = type is String ? jsonDecode(type) : type;
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final key = '${_isEden(map) ? 'eden:' : ''}${widget.tv ? (map['serieID'] ?? map['id']) : map['id']}';
        if (!seen.add(key)) continue;
        items.add(map);
      } catch (_) {
        continue;
      }
    }
    return items;
  }

  void _open(Map<String, dynamic> item) {
    final eden = _isEden(item);
    if (widget.tv) {
      Nav.push(context, eden ? Routes.tvEden : Routes.tvId, {'id': item['serieID'] ?? item['id']});
    } else {
      Nav.push(context, eden ? Routes.moviesEden : Routes.moviesId, {'id': item['id']});
    }
  }

  @override
  Widget build(BuildContext context) {
    final itemWidth = MediaQuery.of(context).size.width * 0.45;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in _rows) ...[
          SectionHeader(row.title),
          SweetPage(
            page: row.page,
            totalPages: row.totalPages,
            onPageChange: (p) => _onPageChange(row, p),
          ),
          SizedBox(
            height: 230,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: row.items.length,
              itemBuilder: (context, i) {
                final item = row.items[i];
                final season = item['season'];
                return Padding(
                  padding: EdgeInsets.only(right: itemWidth * 0.011 + 2),
                  child: SizedBox(
                    width: itemWidth,
                    child: InkWell(
                      onTap: () => _open(item),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SizedBox(
                              width: double.infinity,
                              child: EdenImage.isStudio(item['background'] as String?)
                                  ? EdenImage(path: item['background'] as String?)
                                  : Picture(picture: item['background'] as String?),
                            ),
                          ),
                          SizedBox(
                            height: 22,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '${item['name'] ?? ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white),
                              ),
                            ),
                          ),
                          if (season != null && '$season'.isNotEmpty)
                            Text(
                              'season $season | episode ${item['episode'] ?? ''}',
                              maxLines: 1,
                              style: const TextStyle(color: UkoColors.yellow, fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}
