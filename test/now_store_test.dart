import 'package:flutter_test/flutter_test.dart';
import 'package:uko_mobile/screens/video/now_store.dart';

void main() {
  test('hasCloudUrl checks fileName map entries and strings', () {
    expect(hasCloudUrl(null), isFalse);
    expect(hasCloudUrl({}), isFalse);
    expect(hasCloudUrl({'fileName': ''}), isFalse);
    expect(hasCloudUrl({'fileName': 'movie/1/videos/1.mp4'}), isTrue);
    expect(hasCloudUrl('movie.mp4'), isTrue);
  });

  test('sortMoviesForStore retains unitless fallback token for TV and movie', () {
    final tv = sortMoviesForStore(
      [
        {'token': 'p1', 'quality': '720p'},
      ],
      season: 1,
      episode: 2,
    );
    expect(tv.length, 1);
    expect(tv.first['token'], 'p1');

    final movie = sortMoviesForStore(
      [
        {'token': 'p2', 'quality': '1080p'},
      ],
    );
    expect(movie.length, 1);
    expect(movie.first['token'], 'p2');
  });

  test('sortMoviesForStore places CAM after non-CAM qualities', () {
    final sorted = sortMoviesForStore([
      {'token': 'cam', 'quality': 'CAM', 'size': '1.2 GB', 'rank': 1},
      {'token': 'hd', 'quality': '1080p', 'size': '2.0 GB', 'rank': 2},
    ]);
    expect(sorted.map((e) => e['token']).toList(), ['hd', 'cam']);
  });
}
