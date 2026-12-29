import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sona/core/sources/artwork_cache.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/shared/widgets/sona_logo.dart';

/// Memory-safe artwork widget with mandatory `cacheWidth`/`cacheHeight` decoding bounds.
class SonaArtwork extends StatelessWidget {
  const SonaArtwork({
    super.key,
    required this.url,
    required this.size,
    this.borderRadius = 6,
  });

  final String? url;
  final double size;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final decodePx = (size * 2).round().clamp(48, 512);

    Widget placeholder() {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: p.surfaceHover,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: p.border, width: 1),
        ),
        alignment: Alignment.center,
        child: SonaLogoMark(size: (size * 0.42).clamp(14, 64), color: p.textSecondary.withAlpha(110)),
      );
    }

    if (url == null || url!.isEmpty) {
      return placeholder();
    }

    final u = url!;
    ImageProvider provider;
    if (u.startsWith('file://')) {
      final path = u.replaceFirst('file://', '');
      provider = ResizeImage(FileImage(File(path)), width: decodePx, height: decodePx);
    } else if (u.startsWith('/')) {
      provider = ResizeImage(FileImage(File(u)), width: decodePx, height: decodePx);
    } else {
      final cached = ArtworkCache.lookupSync(u);
      if (cached != null) {
        provider = ResizeImage(FileImage(cached), width: decodePx, height: decodePx);
      } else {
        unawaited(ArtworkCache.cacheArtwork(u));
        provider = ResizeImage(
          NetworkImage(u, headers: ArtworkCache.headersForUrl(u)),
          width: decodePx,
          height: decodePx,
        );
      }
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Image(
        image: provider,
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        errorBuilder: (_, _, _) => placeholder(),
      ),
    );
  }
}
