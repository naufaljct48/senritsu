import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lpinyin/lpinyin.dart';
import '../models/lyric_line.dart';

/// 100% OFFLINE pure-Dart Romanizer for:
/// - Japanese (Kanji + Hiragana + Katakana -> Hepburn Romaji via 58k JMdict+Kanjidic2 asset)
/// - Korean   (Hangul -> Revised Romanization via Unicode Jamo decomposition + liaison)
/// - Chinese  (Simplified & Traditional Hanzi -> Tone-marked Pinyin via lpinyin)
///
/// Zero network requests, 0ms lookup after one-time ~18ms dict load, zero rate limits!
class RomanizerService {
  static const _dictAssetPath = 'assets/dict/ja_readings.tsv.gz';

  @visibleForTesting
  static const memCacheMaxEntries = 2000;

  final Map<String, String> _jaDict = {};
  // Insertion-ordered (LinkedHashMap), so the first key is the oldest entry.
  final Map<String, String> _memCache = {};

  @visibleForTesting
  int get memCacheLength => _memCache.length;
  int _maxJaKeyLen = 1;
  bool _loaded = false;
  Future<void>? _loadingFuture;

  bool get isDictionaryLoaded => _loaded;

  static final _kanaRe = RegExp(r'[\u3040-\u309F\u30A0-\u30FF\u31F0-\u31FF]');
  static final _hangulRe = RegExp(r'[\uAC00-\uD7AF\u1100-\u11FF\u3130-\u318F]');
  static final _cjkRe = RegExp(r'[\u4E00-\u9FFF\u3400-\u4DBF]');

  /// High-frequency Simplified Chinese characters absent from modern Japanese Kanji.
  static final _simplifiedHanziRe = RegExp(
    r'[气爱简们这说听给为从时间欢风梦云蓝红绿书画词乐飞机车门灯伤泪忆错对长远难强热甜动边还进过里样点电话语请谢让认识觉见观视现亲贝买卖贵费资赚赢轮轻载输转软轰马骑骗验惊鸟鸡鸭鹅鱼鲜龙龟齐齿龄麦黄]',
  );

  static const _knownChineseLatinArtists = <String>{
    'jay chou',
    'jj lin',
    'g.e.m.',
    'gem',
    'eason chan',
    'eric chou',
    'mayday',
    'faye wong',
    'joker xue',
    'teresa teng',
    'lexie liu',
    'wang leehom',
    'jolin tsai',
    'stefanie sun',
    'david tao',
    'ronghao li',
    'mao buyi',
    'zhou shen',
    'silence wang',
    'hua chenyu',
    'jackson wang',
    'lay',
    'luhan',
    'xiao zhan',
    'wang yibo',
    'tfboys',
    'hebe tien',
    'a-mei',
    'fish leong',
    'crowd lu',
    'sodagreen',
    'accusefive',
  };

  /// Loads the 332KB gzipped JMdict+Kanjidic2 dictionary into memory once (~18ms).
  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadingFuture ??= _loadDictionaryInternal();
  }

  Future<void> _loadDictionaryInternal() async {
    try {
      Uint8List bytes;
      try {
        final data = await rootBundle.load(_dictAssetPath);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } catch (_) {
        // Fallback for headless unit tests where rootBundle isn't initialized
        final file = File(_dictAssetPath);
        if (!await file.exists()) {
          _loaded = true;
          return;
        }
        bytes = await file.readAsBytes();
      }

      final (dict, maxLen) = await Isolate.run(() => _parseDictionary(bytes));
      _jaDict.addAll(dict);
      _maxJaKeyLen = maxLen.clamp(1, 16);
      _loaded = true;
    } catch (e) {
      debugPrint('[RomanizerService] dict load error: $e');
      _loaded = true;
    }
  }

  /// Gunzips and parses the `key\treading` TSV. Runs off the UI isolate.
  static (Map<String, String>, int) _parseDictionary(Uint8List bytes) {
    final text = utf8.decode(gzip.decode(bytes));
    final dict = <String, String>{};
    int maxLen = 1;
    for (final line in const LineSplitter().convert(text)) {
      final tab = line.indexOf('\t');
      if (tab <= 0 || tab + 1 >= line.length) continue;
      final k = line.substring(0, tab);
      dict[k] = line.substring(tab + 1);
      if (k.length > maxLen) maxLen = k.length;
    }
    return (dict, maxLen);
  }

  /// Returns true if [text] contains Japanese Kana, Korean Hangul, or CJK Kanji/Hanzi.
  static bool needsRomanization(String text) {
    if (text.trim().isEmpty) return false;
    return _kanaRe.hasMatch(text) ||
        _hangulRe.hasMatch(text) ||
        _cjkRe.hasMatch(text);
  }

  static bool isPureKana(String text) {
    return _kanaRe.hasMatch(text) &&
        !_cjkRe.hasMatch(text) &&
        !_hangulRe.hasMatch(text);
  }

  static bool isPureHangul(String text) {
    return _hangulRe.hasMatch(text) &&
        !_cjkRe.hasMatch(text) &&
        !_kanaRe.hasMatch(text);
  }

  /// Detects `'ja'`, `'ko'`, or `'zh-CN'` using script cues + optional artist/album hint.
  static String detectLanguage(String text, {String? contextHint}) {
    if (_hangulRe.hasMatch(text)) return 'ko';
    if (_kanaRe.hasMatch(text)) return 'ja';

    final hint = contextHint ?? '';
    if (hint.isNotEmpty) {
      if (_hangulRe.hasMatch(hint)) return 'ko';
      if (_kanaRe.hasMatch(hint)) return 'ja';
      final lowerHint = hint.toLowerCase();
      for (final cn in _knownChineseLatinArtists) {
        if (lowerHint.contains(cn)) return 'zh-CN';
      }
      if (_cjkRe.hasMatch(hint) && !_kanaRe.hasMatch(hint)) {
        if (_simplifiedHanziRe.hasMatch(hint) ||
            _simplifiedHanziRe.hasMatch(text)) {
          return 'zh-CN';
        }
        final strippedHint = hint.replaceAll(RegExp(r'[\s,\-&·・]'), '');
        if (strippedHint.isNotEmpty &&
            strippedHint.runes.every(
              (r) =>
                  (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF),
            )) {
          return 'zh-CN';
        }
      }
    }

    if (_simplifiedHanziRe.hasMatch(text)) return 'zh-CN';
    return 'ja';
  }

  /// Synchronous 0ms romanization (works immediately for Kana, Hangul, Chinese,
  /// and Japanese Kanji once [ensureLoaded] completes).
  String? romanizeSync(String text, {String? contextHint, String? forcedLang}) {
    final trimmed = text.trim();
    if (!needsRomanization(trimmed)) return null;

    final lang = forcedLang ?? detectLanguage(trimmed, contextHint: contextHint);
    final cacheKey = '$lang|$trimmed';
    final cached = _memCache[cacheKey];
    if (cached != null) return cached;

    String? result;
    if (lang == 'ko') {
      result = hangulToRomanized(trimmed);
    } else if (lang == 'zh-CN') {
      result = chineseToPinyin(trimmed);
    } else {
      if (isPureKana(trimmed)) {
        result = kanaToRomaji(trimmed);
      } else if (_loaded) {
        result = japaneseToRomaji(trimmed);
      } else {
        return null; // Wait for 18ms dict load to finish
      }
    }

    if (result.isEmpty || result.toLowerCase() == trimmed.toLowerCase()) {
      return null;
    }
    // Avoid redundant titles like "紅蓮華 - Gurenge" -> "Gurenge - Gurenge"
    final asciiWordsInSource = RegExp(r'[A-Za-z]{4,}')
        .allMatches(trimmed)
        .map((m) => m.group(0)!.toLowerCase())
        .toSet();
    if (asciiWordsInSource.isNotEmpty) {
      final resultWords = RegExp(r'[A-Za-z]{4,}')
          .allMatches(result)
          .map((m) => m.group(0)!.toLowerCase())
          .toList();
      if (resultWords.length >= 2 &&
          resultWords.every(asciiWordsInSource.contains)) {
        return null;
      }
    }
    if (_memCache.length >= memCacheMaxEntries) {
      _memCache.remove(_memCache.keys.first);
    }
    _memCache[cacheKey] = result;
    return result;
  }

  /// Ensures dictionary is loaded, then romanizes a single string offline (0ms).
  Future<String?> romanizeSingle(String text, {String? contextHint}) async {
    if (!needsRomanization(text)) return null;
    await ensureLoaded();
    return romanizeSync(text, contextHint: contextHint);
  }

  /// Offline 1-to-1 romanization of an entire [LyricsResult] in < 5ms!
  Future<LyricsResult> romanizeLyrics(
    LyricsResult lyrics, {
    String? contextHint,
  }) async {
    if (lyrics.isEmpty) return lyrics;

    final combinedBody = lyrics.hasSynced
        ? lyrics.synced.map((l) => l.text).join('\n')
        : (lyrics.plain ?? '');

    if (!needsRomanization(combinedBody)) {
      return lyrics;
    }

    await ensureLoaded();
    final lang = detectLanguage(combinedBody, contextHint: contextHint);

    if (lyrics.hasSynced) {
      final updatedLines = lyrics.synced.map((line) {
        if (!needsRomanization(line.text)) return line;
        final rom = romanizeSync(line.text, forcedLang: lang);
        if (rom == null || rom.isEmpty) return line;
        return line.copyWith(romanized: rom);
      }).toList();
      return lyrics.copyWith(synced: updatedLines);
    }

    final plain = lyrics.plain;
    if (plain != null && plain.trim().isNotEmpty) {
      final rawLines = plain.split('\n');
      final outLines = rawLines.map((line) {
        if (!needsRomanization(line)) return line;
        final rom = romanizeSync(line, forcedLang: lang);
        if (rom == null || rom.isEmpty) return line;
        return '$line\n$rom';
      }).join('\n');
      return lyrics.copyWith(romanizedPlain: outLines);
    }

    return lyrics;
  }

  // ---------------------------------------------------------------------------
  // 1. Japanese Kanji + Kana -> Spaced Hepburn Romaji (Greedy Longest-Match)
  // ---------------------------------------------------------------------------

  static bool _isKanji(int codeUnit) =>
      (codeUnit >= 0x4E00 && codeUnit <= 0x9FFF) ||
      (codeUnit >= 0x3400 && codeUnit <= 0x4DBF) ||
      codeUnit == 0x3005; // 々

  static bool _isKana(int codeUnit) =>
      (codeUnit >= 0x3040 && codeUnit <= 0x309F) ||
      (codeUnit >= 0x30A0 && codeUnit <= 0x30FF);

  static bool _isKatakana(int codeUnit) =>
      (codeUnit >= 0x30A0 && codeUnit <= 0x30FF) && codeUnit != 0x30FB;

  static const _commonParticles = <String>{
    'は', 'が', 'を', 'に', 'で', 'と', 'の', 'も', 'へ', 'か', 'や',
  };

  /// Converts mixed Kanji + Hiragana + Katakana Japanese text to readable spaced Romaji.
  String japaneseToRomaji(String input) {
    if (input.trim().isEmpty) return '';
    if (isPureKana(input)) return kanaToRomaji(input);

    final tokens = <String>[];
    int i = 0;
    final len = input.length;
    String lastReading = '';

    while (i < len) {
      final cu = input.codeUnitAt(i);

      // Whitespace
      if (cu == 0x20 || cu == 0x3000 || cu == 0x09) {
        i++;
        continue;
      }

      // 1. Try longest dictionary match whenever substring contains a Kanji
      if (_isKanji(cu) || (i + 1 < len && _isKanji(input.codeUnitAt(i + 1)))) {
        final maxEnd = (i + _maxJaKeyLen < len) ? i + _maxJaKeyLen : len;
        String? matchedReading;
        int matchedLen = 0;

        for (int end = maxEnd; end > i; end--) {
          final sub = input.substring(i, end);
          final reading = _jaDict[sub];
          if (reading != null) {
            matchedReading = reading;
            matchedLen = end - i;
            break;
          }
        }

        if (matchedReading != null) {
          // Support spaced multi-word readings and particle は -> wa inside overrides
          final parts = matchedReading.split(' ');
          for (final p in parts) {
            final rom = p == 'は' ? 'wa' : _kanaToRomajiRaw(p);
            if (rom.isNotEmpty) {
              tokens.add(rom);
              lastReading = rom;
            }
          }
          i += matchedLen;
          continue;
        }

        // Iteration mark 々 fallback
        if (cu == 0x3005 && lastReading.isNotEmpty) {
          tokens.add(lastReading);
          i++;
          continue;
        }

        // An unknown kanji (or a leading 々) cannot enter the non-kanji
        // run below. Preserve it and advance even if the dictionary is empty.
        if (_isKanji(cu)) {
          tokens.add(input[i]);
          lastReading = '';
          i++;
          continue;
        }
      }

      // 2. Katakana loanword run (keep together as a single word, e.g. クラクラ -> kurakura)
      if (_isKatakana(cu)) {
        final start = i;
        while (i < len && _isKatakana(input.codeUnitAt(i))) {
          i++;
        }
        final rom = _kanaToRomajiRaw(input.substring(start, i));
        if (rom.isNotEmpty) {
          tokens.add(rom);
          lastReading = rom;
        }
        continue;
      }

      // 3. Hiragana run: split cleanly around common grammatical particles (は/を/の/に/で/が/も/と)
      if (_isKana(cu)) {
        final ch = input[i];
        // Handle topic particle は -> wa when preceded by a token and followed by Kanji/Katakana/end
        if (ch == 'は' && tokens.isNotEmpty) {
          final nextIsBoundary = i + 1 >= len ||
              _isKanji(input.codeUnitAt(i + 1)) ||
              _isKatakana(input.codeUnitAt(i + 1)) ||
              input[i + 1] == ' ' ||
              input[i + 1] == '　';
          if (nextIsBoundary) {
            tokens.add('wa');
            i++;
            continue;
          }
        }
        if (ch == 'へ' && tokens.isNotEmpty) {
          final nextIsBoundary = i + 1 >= len ||
              _isKanji(input.codeUnitAt(i + 1)) ||
              _isKatakana(input.codeUnitAt(i + 1));
          if (nextIsBoundary) {
            tokens.add('e');
            i++;
            continue;
          }
        }
        if (_commonParticles.contains(ch) &&
            tokens.isNotEmpty &&
            (i + 1 >= len ||
                _isKanji(input.codeUnitAt(i + 1)) ||
                _isKatakana(input.codeUnitAt(i + 1)))) {
          tokens.add(_kanaToRomajiRaw(ch));
          i++;
          continue;
        }

        final start = i;
        i++;
        while (i < len &&
            _isKana(input.codeUnitAt(i)) &&
            !_isKatakana(input.codeUnitAt(i))) {
          final curCh = input[i];
          // Don't split demonstrative あの / この / その / どの
          final isDemonstrativeNo = curCh == 'の' &&
              i > start &&
              'あこそど'.contains(input[i - 1]);
          if (!isDemonstrativeNo &&
              _commonParticles.contains(curCh) &&
              i + 1 < len &&
              (_isKanji(input.codeUnitAt(i + 1)) ||
                  _isKatakana(input.codeUnitAt(i + 1)))) {
            break;
          }
          i++;
        }
        final run = input.substring(start, i);
        final rom = _kanaToRomajiRaw(run);
        if (rom.isNotEmpty) {
          tokens.add(rom);
          lastReading = rom;
        }
        continue;
      }

      // 4. ASCII / Latin / Punctuation run
      final start = i;
      while (i < len &&
          !_isKanji(input.codeUnitAt(i)) &&
          !_isKana(input.codeUnitAt(i)) &&
          input.codeUnitAt(i) != 0x20 &&
          input.codeUnitAt(i) != 0x3000) {
        i++;
      }
      final raw = input
          .substring(start, i)
          .replaceAll('？', '?')
          .replaceAll('！', '!')
          .replaceAll('、', ',')
          .replaceAll('。', '.')
          .replaceAll('「', '"')
          .replaceAll('」', '"')
          .replaceAll('『', '"')
          .replaceAll('』', '"')
          .replaceAll('（', '(')
          .replaceAll('）', ')')
          .replaceAll('・', ' ');
      if (raw.trim().isNotEmpty) {
        tokens.add(raw.trim());
      }
    }

    return _cleanRomanized(tokens.join(' '));
  }

  // ---------------------------------------------------------------------------
  // 2. Chinese Simplified & Traditional Hanzi -> Tone-marked Pinyin (Offline!)
  // ---------------------------------------------------------------------------

  static String chineseToPinyin(String input) {
    if (input.trim().isEmpty) return '';
    final buf = StringBuffer();
    int i = 0;
    while (i < input.length) {
      final cu = input.codeUnitAt(i);
      if (_isKanji(cu)) {
        final start = i;
        while (i < input.length && _isKanji(input.codeUnitAt(i))) {
          i++;
        }
        final run = input.substring(start, i);
        final py = PinyinHelper.getPinyinE(
          run,
          separator: ' ',
          defPinyin: '',
          format: PinyinFormat.WITH_TONE_MARK,
        ).trim();
        if (py.isNotEmpty) {
          if (buf.isNotEmpty && !buf.toString().endsWith(' ')) buf.write(' ');
          buf.write(py);
        }
      } else {
        final ch = input[i];
        if (buf.isNotEmpty &&
            ch != ' ' &&
            !RegExp(r'[,!?.:;)\]]').hasMatch(ch) &&
            i > 0 &&
            _isKanji(input.codeUnitAt(i - 1))) {
          buf.write(' ');
        }
        buf.write(ch);
        i++;
      }
    }
    return _cleanRomanized(buf.toString());
  }

  // ---------------------------------------------------------------------------
  // 3. Pure-Dart Offline Hepburn Kana-to-Romaji Engine (0ms)
  // ---------------------------------------------------------------------------

  static String kanaToRomaji(String input) =>
      _cleanRomanized(_kanaToRomajiRaw(input));

  static String _kanaToRomajiRaw(String input) {
    if (input.isEmpty) return '';
    final norm = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0x30A1 && rune <= 0x30F6) {
        norm.writeCharCode(rune - 0x60);
      } else {
        norm.writeCharCode(rune);
      }
    }
    final s = norm.toString();
    final out = StringBuffer();
    int i = 0;
    while (i < s.length) {
      final ch = s[i];

      if (ch == 'っ') {
        if (i + 1 < s.length) {
          final nextPair = (i + 2 < s.length)
              ? _kanaDigraphs[s.substring(i + 1, i + 3)]
              : null;
          final nextSingle = _kanaSingles[s[i + 1]];
          final nextRom = nextPair ?? nextSingle;
          if (nextRom != null && nextRom.isNotEmpty) {
            final first = nextRom[0];
            if ('bcdfghjklmnpqrstvwxyz'.contains(first)) {
              out.write(first == 'c' ? 't' : first);
            }
          }
        }
        i++;
        continue;
      }

      if (ch == 'ー') {
        final built = out.toString();
        if (built.isNotEmpty) {
          final last = built[built.length - 1];
          const macrons = {
            'a': 'ā',
            'i': 'ī',
            'u': 'ū',
            'e': 'ē',
            'o': 'ō',
          };
          if (macrons.containsKey(last)) {
            final trimmed = built.substring(0, built.length - 1);
            out
              ..clear()
              ..write(trimmed)
              ..write(macrons[last]);
          }
        }
        i++;
        continue;
      }

      if (i + 1 < s.length) {
        final pair = s.substring(i, i + 2);
        final mappedPair = _kanaDigraphs[pair];
        if (mappedPair != null) {
          out.write(mappedPair);
          i += 2;
          continue;
        }
      }

      final mappedSingle = _kanaSingles[ch];
      if (mappedSingle != null) {
        out.write(mappedSingle);
      } else {
        out.write(ch);
      }
      i++;
    }

    // Long vowel contraction: ou -> ō inside Japanese words (e.g. ぐんじょう -> gunjō)
    return out
        .toString()
        .replaceAll('ou', 'ō')
        .replaceAll('uu', 'ū');
  }

  // ---------------------------------------------------------------------------
  // 4. Pure-Dart Offline Korean Hangul -> Revised Romanization (0ms!)
  // ---------------------------------------------------------------------------

  static const _hangulInitials = <String>[
    'g', 'kk', 'n', 'd', 'tt', 'r', 'm', 'b', 'pp', 's', 'ss', '', 'j', 'jj',
    'ch', 'k', 't', 'p', 'h',
  ];

  static const _hangulMedials = <String>[
    'a', 'ae', 'ya', 'yae', 'eo', 'e', 'yeo', 'ye', 'o', 'wa', 'wae', 'oe',
    'yo', 'u', 'wo', 'we', 'wi', 'yu', 'eu', 'ui', 'i',
  ];

  static const _hangulFinals = <String>[
    '', 'k', 'k', 'k', 'n', 'n', 'n', 't', 'l', 'k', 'm', 'p', 'l', 'l', 'l',
    'l', 'm', 'p', 'p', 't', 't', 'ng', 't', 't', 'k', 't', 'p', 't',
  ];

  static const _hangulLiaisonFinals = <int, String>{
    1: 'g',
    2: 'kk',
    4: 'n',
    7: 'd',
    8: 'r',
    16: 'm',
    17: 'b',
    19: 's',
    20: 'ss',
    22: 'j',
    23: 'ch',
    24: 'k',
    25: 't',
    26: 'p',
  };

  static String hangulToRomanized(String input) {
    if (input.isEmpty) return '';
    final runes = input.runes.toList();
    final out = StringBuffer();

    for (int i = 0; i < runes.length; i++) {
      final code = runes[i];
      if (code >= 0xAC00 && code <= 0xD7A3) {
        final sIdx = code - 0xAC00;
        final initial = sIdx ~/ 588;
        final medial = (sIdx % 588) ~/ 28;
        final fin = sIdx % 28;

        out.write(_hangulInitials[initial]);
        out.write(_hangulMedials[medial]);

        if (fin > 0) {
          bool nextIsSilentIeung = false;
          if (i + 1 < runes.length) {
            final nextCode = runes[i + 1];
            if (nextCode >= 0xAC00 && nextCode <= 0xD7A3) {
              nextIsSilentIeung = ((nextCode - 0xAC00) ~/ 588) == 11;
            }
          }
          if (nextIsSilentIeung && _hangulLiaisonFinals.containsKey(fin)) {
            out.write(_hangulLiaisonFinals[fin]);
          } else {
            out.write(_hangulFinals[fin]);
          }
        }
      } else {
        out.writeCharCode(code);
      }
    }

    return _cleanRomanized(out.toString());
  }

  static String _cleanRomanized(String raw) {
    var s = raw
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAllMapped(RegExp(r'\s+([,!?.:;)])'), (m) => m.group(1)!)
        .replaceAllMapped(RegExp(r'([(])\s+'), (m) => m.group(1)!)
        .trim();
    if (s.isEmpty) return '';
    return s[0].toUpperCase() + s.substring(1);
  }

  static const Map<String, String> _kanaDigraphs = {
    'きゃ': 'kya', 'きゅ': 'kyu', 'きょ': 'kyo',
    'しゃ': 'sha', 'しゅ': 'shu', 'しょ': 'sho',
    'ちゃ': 'cha', 'ちゅ': 'chu', 'ちょ': 'cho',
    'にゃ': 'nya', 'にゅ': 'nyu', 'にょ': 'nyo',
    'ひゃ': 'hya', 'ひゅ': 'hyu', 'ひょ': 'hyo',
    'みゃ': 'mya', 'みゅ': 'myu', 'みょ': 'myo',
    'りゃ': 'rya', 'りゅ': 'ryu', 'りょ': 'ryo',
    'ぎゃ': 'gya', 'ぎゅ': 'gyu', 'ぎょ': 'gyo',
    'じゃ': 'ja', 'じゅ': 'ju', 'じょ': 'jo',
    'びゃ': 'bya', 'びゅ': 'byu', 'びょ': 'byo',
    'ぴゃ': 'pya', 'ぴゅ': 'pyu', 'ぴょ': 'pyo',
    'てぃ': 'ti', 'でぃ': 'di', 'とぅ': 'tu', 'どぅ': 'du',
    'ふぁ': 'fa', 'ふぃ': 'fi', 'ふぇ': 'fe', 'ふぉ': 'fo',
    'うぃ': 'wi', 'うぇ': 'we', 'うぉ': 'wo',
    'しぇ': 'she', 'ちぇ': 'che', 'じぇ': 'je',
    'ヴぁ': 'va', 'ヴぃ': 'vi', 'ヴぇ': 've', 'ヴぉ': 'vo',
    'ゔぁ': 'va', 'ゔぃ': 'vi', 'ゔぇ': 've', 'ゔぉ': 'vo',
    'つぁ': 'tsa', 'つぃ': 'tsi', 'つぇ': 'tse', 'つぉ': 'tso',
  };

  static const Map<String, String> _kanaSingles = {
    'あ': 'a', 'い': 'i', 'う': 'u', 'え': 'e', 'お': 'o',
    'か': 'ka', 'き': 'ki', 'く': 'ku', 'け': 'ke', 'こ': 'ko',
    'さ': 'sa', 'し': 'shi', 'す': 'su', 'せ': 'se', 'そ': 'so',
    'た': 'ta', 'ち': 'chi', 'つ': 'tsu', 'て': 'te', 'と': 'to',
    'な': 'na', 'に': 'ni', 'ぬ': 'nu', 'ね': 'ne', 'の': 'no',
    'は': 'ha', 'ひ': 'hi', 'ふ': 'fu', 'へ': 'he', 'ほ': 'ho',
    'ま': 'ma', 'み': 'mi', 'む': 'mu', 'め': 'me', 'も': 'mo',
    'や': 'ya', 'ゆ': 'yu', 'よ': 'yo',
    'ら': 'ra', 'り': 'ri', 'る': 'ru', 'れ': 're', 'ろ': 'ro',
    'わ': 'wa', 'を': 'o', 'ん': 'n',
    'が': 'ga', 'ぎ': 'gi', 'ぐ': 'gu', 'げ': 'ge', 'ご': 'go',
    'ざ': 'za', 'じ': 'ji', 'ず': 'zu', 'ぜ': 'ze', 'ぞ': 'zo',
    'だ': 'da', 'ぢ': 'ji', 'づ': 'zu', 'で': 'de', 'ど': 'do',
    'ば': 'ba', 'び': 'bi', 'ぶ': 'bu', 'べ': 'be', 'ぼ': 'bo',
    'ぱ': 'pa', 'ぴ': 'pi', 'ぷ': 'pu', 'ぺ': 'pe', 'ぽ': 'po',
    'ゔ': 'vu',
    'ぁ': 'a', 'ぃ': 'i', 'ぅ': 'u', 'ぇ': 'e', 'ぉ': 'o',
    'ゃ': 'ya', 'ゅ': 'yu', 'ょ': 'yo',
    '・': ' ', '　': ' ', '「': '"', '」': '"', '『': '"', '』': '"',
    '、': ', ', '。': '. ', '！': '!', '？': '?', '（': '(', '）': ')',
  };
}
