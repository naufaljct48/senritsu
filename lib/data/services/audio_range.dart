/// A 206 Content-Length describes only this segment. The full file size
/// is the denominator in Content-Range.
typedef AudioRange = ({int start, int end, int? total});

final _contentRange = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$', caseSensitive: false);

AudioRange? parseAudioRange(String? header) {
  if (header == null) return null;
  final match = _contentRange.firstMatch(header.trim());
  if (match == null) return null;
  final start = int.tryParse(match[1]!);
  final end = int.tryParse(match[2]!);
  final total = int.tryParse(match[3]!);
  if (start == null || end == null || end < start ||
      (total != null && end >= total)) {
    return null;
  }
  return (start: start, end: end, total: total);
}

bool isErrorDocument(String? contentType, {required bool partial}) {
  final mime = contentType?.split(';').first.trim().toLowerCase();
  // Some servers default to text/plain even for binary ranges. A 206 must
  // still pass the Content-Range and body length checks at the call site.
  return mime == 'text/html' ||
      mime == 'application/json' ||
      (!partial && mime == 'text/plain');
}
