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

String _compactKey(String input) =>
    input.replaceAll(_nonWordRe, ' ').trim();

String _artistKey(String input) => _compactKey(
      _foldPunctuation(input).replaceAll('＆', '&').replaceAll('&', ' and '),
    );

String _stripTitleDecorations(String segment, {String? artistKey}) {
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
  if (artistKey != null && artistKey.isNotEmpty) {
    final parts = s.split(_separatorRe);
    if (parts.length >= 2 && _artistKey(parts.first) == artistKey) {
      s = parts.sublist(1).join(' - ').trim();
    }
  }
  return s;
}

/// Normalized comparison keys for [track]'s core song title so covers, live
/// takes, remasters, and bilingual `JP - Romaji` duplicates share a key.
Set<String> trackTitleKeys(Track track) {
  final folded = _foldPunctuation(track.title);
  final artistKey = _artistKey(track.artist);
  final parts = folded.split(_separatorRe);

  final keptParts = <String>[];
  for (var i = 0; i < parts.length; i++) {
    final raw = parts[i].trim();
    if (raw.isEmpty) continue;
    if (i == 0 && parts.length >= 2 && artistKey.isNotEmpty && _artistKey(raw) == artistKey) {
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

  final keys = <String>{};
  if (keptParts.isEmpty) {
    final fallback = _compactKey(_stripTitleDecorations(folded, artistKey: artistKey));
    if (fallback.isNotEmpty) keys.add(fallback);
    return keys;
  }

  final joined = _compactKey(keptParts.join(' '));
  if (joined.isNotEmpty) keys.add(joined);

  // YouTube Music formats many non-Latin tracks as `<native> - <romanized>`.
  // Indexing both halves matches single-script versions without colliding on
  // unrelated songs from the same anime/album inside parentheses.
  if (keptParts.length == 2) {
    final left = _compactKey(keptParts[0]);
    final right = _compactKey(keptParts[1]);
    final leftNonLatin = _hasNonLatinLetterRe.hasMatch(left);
    final rightNonLatin = _hasNonLatinLetterRe.hasMatch(right);
    final leftLatin = _hasLatinRe.hasMatch(left);
    final rightLatin = _hasLatinRe.hasMatch(right);
    if (left.isNotEmpty &&
        right.isNotEmpty &&
        ((leftNonLatin && !leftLatin && rightLatin) ||
            (rightNonLatin && !rightLatin && leftLatin))) {
      keys.add(left);
      keys.add(right);
    }
  }
  return keys;
}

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
