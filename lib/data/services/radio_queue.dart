import '../models/track.dart';

final RegExp _bracketSegmentRe = RegExp(r'\s*(?:\(([^()]*)\)|\[([^\[\]]*)\])');
final RegExp _versionKeywordRe = RegExp(
  r'\b('
  r'official|video|audio|mv|m/v|pv|visualizer|lyric|lyrics|'
  r'ver\.?|version|cover|covered|live|acoustic|remix|remaster|remastered|'
  r'edit|radio|short|full|tv\s*size|karaoke|instrumental|inst\.?|'
  r'off\s*vocal|nightcore|slowed|sped\s*up|speed\s*up|reverb|8d|'
  r'hd|hq|4k|feat\.?|ft\.?|featuring|prod\.?|topic|'
  r'first\s*take|concert|tour|session|unplugged|single|album|'
  r'piano|guitar|drum|drums|bass|music\s*box|orchestra|orchestral|'
  r'english|japanese|indonesian|indo|eng|jpn?|romaji|sub|'
  r'op|ed|opening|ending|ost|soundtrack|mix|movie'
  r')\b|'
  r'歌ってみた|弾いてみた|カバー|ライブ|オフボーカル|カラオケ|公式',
  caseSensitive: false,
);
final RegExp _yearRe = RegExp(r'\b(19|20)\d{2}\b');
final RegExp _trailingFeatRe = RegExp(
  r'\s+(?:feat\.?|ft\.?|featuring)\s+.+$',
  caseSensitive: false,
);
final RegExp _separatorRe = RegExp(r'\s+(?:-|\||//|~)\s+');
final RegExp _nonWordRe = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _hasLatinRe = RegExp(r'[a-z]');
final RegExp _hasNonLatinLetterRe = RegExp(
  r'[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}\p{Script=Hangul}]',
  unicode: true,
);
final RegExp _strongNoiseRe = RegExp(
  r'\b(karaoke|off\s*vocal|nightcore|sped\s*up|speed\s*up|slowed|8d\s*audio)\b|'
  r'\bcover(?:ed)?\s+by\b|'
  r'歌ってみた|弾いてみた|カバー|オフボーカル|カラオケ',
  caseSensitive: false,
);
final RegExp _tagCoverNoiseRe = RegExp(
  r'\b(cover|covered|karaoke|off\s*vocal|nightcore|sped\s*up|speed\s*up|slowed|8d|instrumental|inst\.?)\b|'
  r'歌ってみた|弾いてみた|カバー|オフボーカル|カラオケ',
  caseSensitive: false,
);

String _foldPunctuation(String input) => input
    .toLowerCase()
    .replaceAll('（', '(')
    .replaceAll('）', ')')
    .replaceAll('【', '[')
    .replaceAll('】', ']')
    .replaceAll('「', '(')
    .replaceAll('」', ')')
    .replaceAll('『', '(')
    .replaceAll('』', ')')
    .replaceAll('\u3000', ' ')
    .replaceAll('’', "'")
    .replaceAll('‘', "'")
    .replaceAll('–', '-')
    .replaceAll('—', '-')
    .trim();

final List<RegExp> _artistSuffixPatterns = [
  RegExp(r'\s*-\s*topic$', caseSensitive: false),
  RegExp(r'\s*vevo$', caseSensitive: false),
  RegExp(
    r'\s*[\(\[]\s*official(?:\s+(?:music|channel|artist))?\s*[\)\]]$',
    caseSensitive: false,
  ),
  RegExp(
    r'(?:\s*-\s*|\s+)official(?:\s+(?:music|channel|artist))?$',
    caseSensitive: false,
  ),
];
final RegExp _artistSplitRe = RegExp(
  r',|、|&|\s+x\s+|\s+and\s+|(?:^|[\s(\[])(?:feat\.|ft\.|featuring(?:\s|$)|(?:feat|ft)(?:\s|$))\s*',
  caseSensitive: false,
);
final RegExp _primaryArtistSplitRe = RegExp(
  r',|、|\s+x\s+|(?:^|[\s(\[])(?:feat\.|ft\.|featuring(?:\s|$)|(?:feat|ft)(?:\s|$))\s*',
  caseSensitive: false,
);

String _compactKey(String input) =>
    input.replaceAll(_nonWordRe, ' ').trim();

String _artistKey(String input) => _compactKey(
      _foldPunctuation(input).replaceAll('＆', '&').replaceAll('&', ' and '),
    );

String _stripArtistNoise(String input) {
  var s = input.replaceAll('–', '-').replaceAll('—', '-').trim();
  var changed = true;
  while (changed) {
    changed = false;
    for (final re in _artistSuffixPatterns) {
      final next = s.replaceFirst(re, '').trim();
      if (next != s && next.isNotEmpty) {
        s = next;
        changed = true;
      }
    }
  }
  return s;
}

/// Normalized individual artist keys with YouTube channel suffixes (`- Topic`,
/// trailing `VEVO`, trailing `Official`) stripped and collaborations split.
Set<String> normalizedArtistKeys(String raw) {
  final folded = _stripArtistNoise(_foldPunctuation(raw).replaceAll('＆', '&'));
  if (folded.isEmpty) return const {};
  final keys = <String>{};
  for (final part in folded.split(_artistSplitRe)) {
    final key = _compactKey(_stripArtistNoise(part));
    if (key.isNotEmpty) keys.add(key);
  }
  return keys;
}

/// Primary artist text for lookup queries: drops channel suffixes and trailing
/// collaborator tags without splitting band names containing `&` or `and`.
String primaryArtistForLookup(String raw) {
  final cleaned = _stripArtistNoise(raw.replaceAll('＆', '&'));
  if (cleaned.isEmpty) return '';
  for (final part in cleaned.split(_primaryArtistSplitRe)) {
    final candidate = _stripArtistNoise(part);
    if (candidate.isNotEmpty) return candidate;
  }
  return cleaned;
}

String _stripTitleDecorations(
  String segment, {
  bool Function(String)? isArtistPrefix,
}) {
  var s = segment.trim();
  // Remove bracketed version tags anywhere and any trailing parenthetical qualifiers.
  var changed = true;
  while (changed) {
    changed = false;
    s = s.replaceAllMapped(_bracketSegmentRe, (m) {
      final inner = (m[1] ?? m[2] ?? '').trim();
      final isTrailing = m.end == s.length;
      if (_versionKeywordRe.hasMatch(inner) || _yearRe.hasMatch(inner) || isTrailing) {
        changed = true;
        return '';
      }
      return m[0]!;
    }).trim();
  }
  s = s.replaceAll(_trailingFeatRe, '').trim();
  if (isArtistPrefix != null) {
    final parts = s.split(_separatorRe);
    if (parts.length >= 2 && isArtistPrefix(parts.first)) {
      s = parts.sublist(1).join(' - ').trim();
    }
  }
  return s;
}

bool _isBilingualPair(String left, String right) {
  final leftNonLatin = _hasNonLatinLetterRe.hasMatch(left);
  final rightNonLatin = _hasNonLatinLetterRe.hasMatch(right);
  final leftLatin = _hasLatinRe.hasMatch(left);
  final rightLatin = _hasLatinRe.hasMatch(right);
  return left.isNotEmpty &&
      right.isNotEmpty &&
      ((leftNonLatin && !leftLatin && rightLatin) ||
          (rightNonLatin && !rightLatin && leftLatin));
}

List<String> _extractTitleParts(String title, {String artist = ''}) {
  final folded = _foldPunctuation(title);
  final fullArtist = _artistKey(
    _stripArtistNoise(_foldPunctuation(artist).replaceAll('＆', '&')),
  );
  final artistParts = normalizedArtistKeys(artist);
  bool isArtistPrefix(String segment) {
    if (fullArtist.isEmpty && artistParts.isEmpty) return false;
    final cleaned = _artistKey(_stripArtistNoise(segment.replaceAll('＆', '&')));
    if (cleaned.isEmpty) return false;
    return cleaned == fullArtist || artistParts.contains(cleaned);
  }

  final parts = folded.split(_separatorRe);
  final keptParts = <String>[];
  for (var i = 0; i < parts.length; i++) {
    final raw = parts[i].trim();
    if (raw.isEmpty) continue;
    if (i == 0 && parts.length >= 2 && isArtistPrefix(raw)) {
      continue;
    }
    if (keptParts.isNotEmpty &&
        (_versionKeywordRe.hasMatch(raw) || _yearRe.hasMatch(raw))) {
      // Wait: keep a translated title part like `Seishun (NARUTO Opening MIX)`
      // when stripping its bracketed suffix still leaves a distinct core title.
      final withoutBrackets = _stripTitleDecorations(raw);
      if (withoutBrackets.isEmpty ||
          _versionKeywordRe.hasMatch(withoutBrackets) ||
          _yearRe.hasMatch(withoutBrackets)) {
        continue;
      }
      keptParts.add(withoutBrackets);
      continue;
    }
    final cleaned = _stripTitleDecorations(raw);
    if (cleaned.isNotEmpty) keptParts.add(cleaned);
  }
  if (keptParts.isEmpty) {
    final fallback = _stripTitleDecorations(folded, isArtistPrefix: isArtistPrefix);
    if (fallback.isNotEmpty) keptParts.add(fallback);
  }
  return keptParts;
}

/// Core song title cleaned for external lyrics lookups (drops `Artist - ` prefix,
/// featured artists, bracketed version tags, and prefers the native half of a
/// bilingual `<native> - <romanized>` title).
String cleanTitleForLookup(String title, {String artist = ''}) {
  final keptParts = _extractTitleParts(title, artist: artist);
  if (keptParts.isEmpty) return title.trim();
  if (keptParts.length == 2) {
    final left = _compactKey(keptParts[0]);
    final right = _compactKey(keptParts[1]);
    if (_isBilingualPair(left, right)) {
      return _hasNonLatinLetterRe.hasMatch(left) ? keptParts[0] : keptParts[1];
    }
  }
  return keptParts.join(' - ');
}

/// Normalized comparison keys for [title]'s core song title so covers, live
/// takes, remasters, and bilingual `JP - Romaji` duplicates share a key.
Set<String> normalizedTitleKeys(String title, {String artist = ''}) {
  final keptParts = _extractTitleParts(title, artist: artist);
  final keys = <String>{};
  if (keptParts.isEmpty) return keys;

  final joined = _compactKey(keptParts.join(' '));
  if (joined.isNotEmpty) keys.add(joined);

  // YouTube Music formats many non-Latin tracks as `<native> - <romanized>`.
  // Indexing both halves matches single-script versions without colliding on
  // unrelated songs from the same anime/album inside parentheses.
  if (keptParts.length == 2) {
    final left = _compactKey(keptParts[0]);
    final right = _compactKey(keptParts[1]);
    if (_isBilingualPair(left, right)) {
      keys.add(left);
      keys.add(right);
    }
  }
  return keys;
}

/// Normalized comparison keys for [track]'s core song title.
Set<String> trackTitleKeys(Track track) =>
    normalizedTitleKeys(track.title, artist: track.artist);

/// True when [title] advertises a cover, karaoke, instrumental, nightcore, or
/// speed/reverb remix (ignoring ordinary titles such as "Cover Me").
bool isRadioVariantNoise(String title) {
  final folded = _foldPunctuation(title);
  if (_strongNoiseRe.hasMatch(folded)) return true;
  for (final m in _bracketSegmentRe.allMatches(folded)) {
    final inner = (m[1] ?? m[2] ?? '').trim();
    if (_tagCoverNoiseRe.hasMatch(inner)) return true;
  }
  final parts = folded.split(_separatorRe);
  for (var i = 1; i < parts.length; i++) {
    if (_tagCoverNoiseRe.hasMatch(parts[i])) return true;
  }
  return false;
}

/// Filters radio recommendations against [existing] queue tracks and duplicates
/// within [candidates], matching on track id, YouTube `videoId`, and core title.
/// Also drops cover/karaoke/nightcore variants unless [seed] itself is one.
List<Track> filterRadioCandidates(
  Iterable<Track> candidates, {
  required Iterable<Track> existing,
  Track? seed,
}) {
  final seenIds = <String>{};
  final seenVideoIds = <String>{};
  final seenTitles = <String>{};

  void remember(Track t) {
    seenIds.add(t.id);
    if (t.videoId != null && t.videoId!.isNotEmpty) {
      seenVideoIds.add(t.videoId!);
    }
    seenTitles.addAll(trackTitleKeys(t));
  }

  for (final t in existing) {
    remember(t);
  }
  if (seed != null) {
    remember(seed);
  }
  final allowVariantNoise = seed != null && isRadioVariantNoise(seed.title);

  final out = <Track>[];
  for (final candidate in candidates) {
    if (seenIds.contains(candidate.id)) continue;
    final vid = candidate.videoId;
    if (vid != null && vid.isNotEmpty && seenVideoIds.contains(vid)) continue;
    if (!allowVariantNoise && isRadioVariantNoise(candidate.title)) continue;
    final keys = trackTitleKeys(candidate);
    if (keys.any(seenTitles.contains)) continue;
    remember(candidate);
    out.add(candidate);
  }
  return out;
}
