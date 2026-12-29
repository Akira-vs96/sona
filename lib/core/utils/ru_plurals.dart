/// Russian grammatical pluralization helper.
/// Example: `pluralizeRu(1, 'трек', 'трека', 'треков')` -> `'трек'`.
String pluralizeRu(int count, String one, String few, String many) {
  final n = count.abs();
  final mod100 = n % 100;
  final mod10 = n % 10;
  if (mod100 >= 11 && mod100 <= 14) return many;
  if (mod10 == 1) return one;
  if (mod10 >= 2 && mod10 <= 4) return few;
  return many;
}

/// Formats track count with proper Russian inflection: `1 трек`, `2 трека`, `5 треков`.
String formatTrackCountRu(int count) {
  return '$count ${pluralizeRu(count, 'трек', 'трека', 'треков')}';
}

/// Formats saved-queue playlist name with zero-padded minutes: `Очередь 14:05`.
String formatQueuePlaylistName(DateTime dt) {
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return 'Очередь $hh:$mm';
}
