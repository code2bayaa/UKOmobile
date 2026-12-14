// Eden studio images. Their paths are bucket keys ("eden/6/images/..." or
// "6/images/..."), not TMDB paths, so Picture's IMG_POSTER prefix does not apply:
// resolve them directly as public Backblaze B2 URL strings (UKOpublic bucket).
import 'package:flutter/material.dart';

import '../core/env.dart';
import 'picture.dart';
import '../core/theme.dart';

class EdenImage extends StatelessWidget {
  const EdenImage({
    super.key,
    required this.path,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
  });

  final String? path;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;

  static final RegExp _studioImage = RegExp(r'^(?:eden/)?\d+/images/');

  /// Studio uploads live in Eden's public Backblaze bucket; anything else (a TMDB path, a full URL) is Picture's.
  static bool isStudio(String? path) =>
      path != null && _studioImage.hasMatch(path.trim().replaceFirst(RegExp(r'^/+'), ''));

  /// Resolves an Eden studio bucket key to its direct public Backblaze B2 URL string.
  static String? publicUrl(String? path) {
    if (path == null) return null;
    final clean = path.trim();
    if (clean.isEmpty) return null;
    if (clean.startsWith('http://') || clean.startsWith('https://')) return clean;
    final key = clean.replaceFirst(RegExp(r'^/+'), '');
    if (key.isEmpty) return null;
    final base = Api.edenPublicB2Url.replaceFirst(RegExp(r'/+$'), '');
    final encoded = key.split('/').map(Uri.encodeComponent).join('/');
    return '$base/$encoded';
  }

  Widget _fallback() => Image.asset('assets/images/alt.webp', fit: fit, width: width, height: height);

  @override
  Widget build(BuildContext context) {
    final p = path;
    Widget child;
    if (!isStudio(p)) {
      child = Picture(picture: p, fit: fit, width: width, height: height);
    } else {
      final url = publicUrl(p);
      if (url == null) {
        child = _fallback();
      } else {
        child = Image.network(
          url,
          fit: fit,
          width: width,
          height: height,
          gaplessPlayback: true,
          loadingBuilder: (context, img, progress) => progress == null
              ? img
              : SizedBox(
                  width: width,
                  height: height,
                  child: const ColoredBox(color: UkoColors.border),
                ),
          errorBuilder: (context, e, st) => _fallback(),
        );
      }
    }
    final radius = borderRadius;
    return radius == null ? child : ClipRRect(borderRadius: radius, child: child);
  }
}
