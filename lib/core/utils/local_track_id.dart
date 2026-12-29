import 'dart:convert';

import 'package:path/path.dart' as p;

/// Computes a deterministic, cross-platform FNV-1a 32-bit track ID from a local file path.
/// Used consistently across Rust scanner bridge, pure-Dart fallback scanner, and playlist import
/// so the same file never produces duplicate library entries.
String localTrackIdForPath(String filePath) {
  final normalized = p.normalize(filePath);
  final bytes = utf8.encode(normalized);
  var hash = 0x811c9dc5;
  for (final b in bytes) {
    hash ^= b;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return 'local_${hash.toRadixString(16).padLeft(8, '0')}';
}
