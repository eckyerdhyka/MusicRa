/// Lyrics model, LRC parsing and the title clean-up used to look songs up.
/// Pure Dart.
library;

class LyricLine {
  const LyricLine(this.time, this.text);

  /// When the line starts. Always zero for unsynced lyrics.
  final Duration time;
  final String text;

  /// An instrumental break between sung lines.
  bool get isGap => text.trim().isEmpty;

  @override
  bool operator ==(Object other) => other is LyricLine && other.time == time && other.text == text;

  @override
  int get hashCode => Object.hash(time, text);

  @override
  String toString() => 'LyricLine($time, $text)';
}

class Lyrics {
  const Lyrics({
    required this.lines,
    required this.synced,
    required this.source,
    this.instrumental = false,
    this.estimated = false,
    this.fromAudio = false,
    this.fromUser = false,
  });

  /// Source name of lyrics the user pasted or synced themselves.
  static const userSource = 'Lirik kamu';

  /// Lyrics the user pasted: LRC (`[mm:ss.xx] …`) is used as it is; plain
  /// text gets an estimated timing over a song of [length] (left unsynced
  /// when the length is unknown).
  factory Lyrics.fromUserText(String text, {Duration? length}) {
    if (looksLikeLrc(text)) {
      return Lyrics(lines: parseLrc(text), synced: true, source: userSource, fromUser: true);
    }
    final plain = Lyrics(
      lines: [for (final l in cleanPastedLyrics(text)) LyricLine(Duration.zero, l)],
      synced: false,
      source: userSource,
    );
    final timed = length == null ? plain : Lyrics.estimated(plain, length);
    return Lyrics(
      lines: timed.lines,
      synced: timed.synced,
      source: userSource,
      estimated: timed.estimated,
      fromUser: true,
    );
  }

  /// Plain text, one line per row.
  factory Lyrics.plain(String text, {required String source}) => Lyrics(
        lines: _trimBlankEdges(text.replaceAll('\r', '').split('\n'))
            .map((l) => LyricLine(Duration.zero, l.trim()))
            .toList(),
        synced: false,
        source: source,
      );

  /// Gives unsynced lyrics a best-guess timing over a song of [duration] so
  /// they still scroll along: lines share the time between a short intro and
  /// outro in proportion to their length. Returns [plain] when that cannot
  /// work (unknown or too short a song).
  factory Lyrics.estimated(Lyrics plain, Duration duration) {
    final rows = plain.lines.where((l) => !l.isGap).toList();
    final total = duration.inMilliseconds;
    if (plain.synced || rows.isEmpty || total <= 0) return plain;
    final start = (total * 0.07).clamp(5000, 20000).round();
    final end = total - (total * 0.06).clamp(3000, 15000).round();
    final span = end - start;
    if (span < rows.length * 800) return plain;
    final weights = [for (final r in rows) r.text.length + 8];
    final sum = weights.fold<int>(0, (a, w) => a + w);
    var acc = 0;
    final lines = <LyricLine>[];
    for (var i = 0; i < rows.length; i++) {
      lines.add(LyricLine(Duration(milliseconds: start + span * acc ~/ sum), rows[i].text));
      acc += weights[i];
    }
    return Lyrics(lines: lines, synced: true, source: plain.source, estimated: true);
  }

  final List<LyricLine> lines;

  /// Each line carries the time it is sung.
  final bool synced;

  /// Where they came from, shown under the lyrics.
  final String source;

  /// The track has no vocals.
  final bool instrumental;

  /// The line times are a guess ([Lyrics.estimated]), not real sync.
  final bool estimated;

  /// Made on the phone by speech recognition from the song itself: timed,
  /// but words can be wrong.
  final bool fromAudio;

  /// Pasted or synced by the user ([userSource]).
  final bool fromUser;

  /// Index of the line being sung at [position], or -1 before the first one.
  int lineAt(Duration position) {
    if (!synced || lines.isEmpty || position < lines.first.time) return -1;
    var lo = 0, hi = lines.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (lines[mid].time <= position) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  Map<String, Object?> toJson() => {
        'synced': synced,
        'source': source,
        'instrumental': instrumental,
        'estimated': estimated,
        'fromAudio': fromAudio,
        'fromUser': fromUser,
        'lines': [for (final l in lines) [l.time.inMilliseconds, l.text]],
      };

  factory Lyrics.fromJson(Map<String, Object?> json) => Lyrics(
        synced: json['synced'] == true,
        source: (json['source'] as String?) ?? '',
        instrumental: json['instrumental'] == true,
        estimated: json['estimated'] == true,
        fromAudio: json['fromAudio'] == true,
        fromUser: json['fromUser'] == true,
        lines: [
          for (final l in (json['lines'] as List?) ?? const [])
            if (l is List && l.length == 2)
              LyricLine(Duration(milliseconds: (l[0] as num).toInt()), '${l[1]}'),
        ],
      );
}

List<String> _trimBlankEdges(List<String> lines) {
  var start = 0, end = lines.length;
  while (start < end && lines[start].trim().isEmpty) {
    start++;
  }
  while (end > start && lines[end - 1].trim().isEmpty) {
    end--;
  }
  return lines.sublist(start, end);
}

final _stamp = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
final _wordStamp = RegExp(r'<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>');

/// Instrumental breaks shorter than this are dropped: a "♪" flashing between
/// two sung lines is just noise.
const _minGap = Duration(seconds: 4);

/// Parses line-synced LRC (`[mm:ss.xx] text`). Tag lines such as `[ar:…]`
/// carry no timestamp and are skipped; a line may have several stamps
/// (repeated chorus) and enhanced word stamps (`<mm:ss.xx>`) are removed.
List<LyricLine> parseLrc(String lrc) {
  final all = <LyricLine>[];
  for (final raw in lrc.split('\n')) {
    final line = raw.trim();
    final times = <Duration>[];
    var rest = line;
    while (true) {
      final m = _stamp.matchAsPrefix(rest);
      if (m == null) break;
      final frac = m.group(3) ?? '0';
      final ms = switch (frac.length) { 1 => int.parse(frac) * 100, 2 => int.parse(frac) * 10, _ => int.parse(frac) };
      times.add(Duration(minutes: int.parse(m.group(1)!), seconds: int.parse(m.group(2)!), milliseconds: ms));
      rest = rest.substring(m.end);
    }
    if (times.isEmpty) continue;
    final text = rest.replaceAll(_wordStamp, '').replaceAll(RegExp(r'\s+'), ' ').trim();
    for (final t in times) {
      all.add(LyricLine(t, text));
    }
  }
  return _tidy(all);
}

/// Lines from YouTube Music's timed lyrics: (start in ms, text) pairs, with
/// "♪" marking instrumental parts.
List<LyricLine> fromTimedLines(List<(int, String)> timed) => _tidy([
      for (final (ms, text) in timed) LyricLine(Duration(milliseconds: ms), text.trim() == '♪' ? '' : text.trim()),
    ]);

/// Whether pasted text is LRC: at least two lines start with `[mm:ss…]`.
bool looksLikeLrc(String text) =>
    text.split('\n').where((l) => _stamp.matchAsPrefix(l.trim()) != null).length >= 2;

// Lines a copy from a lyrics page or search result brings along.
final _credit = RegExp(
  r'^(sumber|source|penulis lagu|pencipta lagu|pencipta|songwriters?|writers?|lirik oleh|lyrics (provided|licensed|powered) by)\b',
  caseSensitive: false,
);

/// The verses of copied lyrics: headings ("Lirik") and credits ("Sumber: …",
/// "Penulis lagu: …") dropped, blank lines between verses kept (once).
List<String> cleanPastedLyrics(String text) {
  final rows = text.replaceAll('\r', '').split('\n').map((l) => l.trim()).toList();
  if (rows.isNotEmpty && RegExp(r'^(lirik|lyrics)$', caseSensitive: false).hasMatch(rows.first)) rows.removeAt(0);
  final out = <String>[];
  for (final r in rows) {
    if (_credit.hasMatch(r)) continue;
    if (r.isEmpty && (out.isEmpty || out.last.isEmpty)) continue;
    out.add(r);
  }
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  return out;
}

/// Lines timed by tapping along: each tapped line starts where it was
/// tapped, less a typical [reaction] delay; lines not reached are spread over
/// the rest of a song of [length].
List<LyricLine> timedFromTaps(
  List<String> lines,
  List<Duration> taps,
  Duration length, {
  Duration reaction = const Duration(milliseconds: 200),
}) {
  final out = <LyricLine>[];
  for (var i = 0; i < taps.length && i < lines.length; i++) {
    final t = taps[i] - reaction;
    out.add(LyricLine(t.isNegative ? Duration.zero : t, lines[i]));
  }
  final rest = lines.skip(out.length).toList();
  if (rest.isNotEmpty) {
    final from = (out.isEmpty ? 0 : out.last.time.inMilliseconds + 2000);
    var to = length.inMilliseconds - 3000;
    if (to < from + rest.length * 1500) to = from + rest.length * 3000;
    out.addAll(_spread(rest, from, to));
  }
  return out;
}

/// [rows] placed from [startMs] to [endMs], each given time in proportion to
/// its length.
List<LyricLine> _spread(List<String> rows, int startMs, int endMs) {
  final weights = [for (final r in rows) r.length + 8];
  final sum = weights.fold<int>(0, (a, w) => a + w);
  final span = endMs - startMs;
  var acc = 0;
  final out = <LyricLine>[];
  for (var i = 0; i < rows.length; i++) {
    out.add(LyricLine(Duration(milliseconds: startMs + span * acc ~/ sum), rows[i]));
    acc += weights[i];
  }
  return out;
}

/// A stretch of recognised speech, as a speech-to-text model returns it.
class TranscriptSegment {
  const TranscriptSegment(this.start, this.end, this.text);

  final Duration start;
  final Duration end;
  final String text;
}

/// Recognisers write lines this long or longer as one sentence; lyrics read
/// better split.
const _maxLineLength = 48;

final _bracketed = RegExp(r'\[[^\]]*\]|\((?:[^)]*\b(?:musik|music|instrumental)\b[^)]*)\)', caseSensitive: false);
final _noiseOnly = RegExp(
  r'^[\s\[\]()*♪♫#~.,!-]*(musik|music|instrumental|tepuk tangan|applause|suara musik)?[\s\[\]()*♪♫#~.,!-]*$',
  caseSensitive: false,
);

// What Whisper tends to invent over instrumentals, learnt from video captions.
const _madeUpParts = [
  'telah menonton', 'sudah menonton', 'for watching', 'subtitle', 'amara.org', 'terjemahan oleh',
  'diterjemahkan oleh', 'transcribed by', 'jangan lupa subscribe', 'like and subscribe',
  'please subscribe', 'nantikan video', 'sampai jumpa di video',
];
const _madeUpWhole = {'terimakasih', 'thankyou', 'thanks', 'subscribe'};

/// Lyric lines from a speech-to-text transcript of a song: drops what the
/// recogniser makes up over music ("[Musik]", "Terima kasih telah
/// menonton"), cuts lines stuck on repeat, splits long sentences and marks
/// long silences as instrumental breaks.
List<LyricLine> linesFromTranscript(List<TranscriptSegment> segments) {
  final kept = <({Duration start, Duration end, String text})>[];
  var repeats = 0;
  for (final s in segments) {
    final text = s.text.replaceAll(_bracketed, ' ').replaceAll(RegExp('[♪♫]'), ' ')
        .replaceAll(RegExp(r'^\s*-\s*'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty || _noiseOnly.hasMatch(text)) continue;
    final lower = text.toLowerCase();
    if (_madeUpWhole.contains(nameKey(text)) || _madeUpParts.any(lower.contains)) continue;
    if (kept.isNotEmpty && nameKey(kept.last.text) == nameKey(text)) {
      if (++repeats >= 2) {
        // Still singing (or stuck), not a break: the time stays with that line.
        final last = kept.removeLast();
        kept.add((start: last.start, end: s.end, text: last.text));
        continue;
      }
    } else {
      repeats = 0;
    }
    kept.add((start: s.start, end: s.end, text: text));
  }

  final lines = <LyricLine>[];
  for (var i = 0; i < kept.length; i++) {
    final k = kept[i];
    final parts = _splitLong(k.text);
    final span = (k.end - k.start).inMilliseconds;
    final total = parts.fold<int>(0, (a, p) => a + p.length);
    var acc = 0;
    for (final p in parts) {
      lines.add(LyricLine(k.start + Duration(milliseconds: total == 0 ? 0 : span * acc ~/ total), p));
      acc += p.length;
    }
    if (i + 1 < kept.length && kept[i + 1].start - k.end >= _minGap) lines.add(LyricLine(k.end, ''));
  }
  return _tidy(lines);
}

/// Splits at the punctuation (else the space) closest to the middle until
/// every piece is short enough.
List<String> _splitLong(String text) {
  if (text.length <= _maxLineLength) return [text];
  final mid = text.length ~/ 2;
  int? at;
  for (final m in RegExp(r'[,.;!?]\s').allMatches(text)) {
    final p = m.start + 1;
    if (p >= 12 && text.length - p >= 12 && (at == null || (p - mid).abs() < (at - mid).abs())) at = p;
  }
  if (at == null) {
    for (var d = 0; d < mid; d++) {
      if (text[mid - d] == ' ') {
        at = mid - d;
        break;
      }
      if (mid + d < text.length && text[mid + d] == ' ') {
        at = mid + d;
        break;
      }
    }
  }
  if (at == null || at <= 0) return [text];
  return [..._splitLong(text.substring(0, at).trim()), ..._splitLong(text.substring(at).trim())];
}

final _ttmlP = RegExp(r'<p\b([^>]*)>(.*?)</p>', dotAll: true);
final _ttmlBegin = RegExp(r'\bbegin="([^"]+)"');
final _tag = RegExp(r'<[^>]+>');

/// Parses TTML lyrics (Apple Music style, as BetterLyrics serves them): one
/// `<p begin="…">` per line, words or syllables in `<span>`s.
List<LyricLine> parseTtml(String ttml) {
  final out = <LyricLine>[];
  for (final m in _ttmlP.allMatches(ttml)) {
    final begin = _ttmlBegin.firstMatch(m.group(1)!)?.group(1);
    final time = begin == null ? null : _ttmlTime(begin);
    if (time == null) continue;
    final text = _unescapeXml(m.group(2)!.replaceAll(_tag, '')).replaceAll(RegExp(r'\s+'), ' ').trim();
    out.add(LyricLine(time, text));
  }
  return _tidy(out);
}

/// "13.274", "4:02.000", "1:02:03.5" or "13.274s".
Duration? _ttmlTime(String s) {
  var secs = 0.0;
  for (final part in s.replaceAll('s', '').split(':')) {
    final v = double.tryParse(part);
    if (v == null) return null;
    secs = secs * 60 + v;
  }
  return Duration(milliseconds: (secs * 1000).round());
}

String _unescapeXml(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&');

/// Sorts lines and keeps only instrumental breaks worth showing: none before
/// the first sung line or at the end, and only gaps of [_minGap] or longer.
List<LyricLine> _tidy(List<LyricLine> lines) {
  final all = List.of(lines)..sort((a, b) => a.time.compareTo(b.time));
  final out = <LyricLine>[];
  for (var i = 0; i < all.length; i++) {
    final l = all[i];
    if (l.isGap) {
      if (out.isEmpty) continue; // nothing to mark before the first line
      if (out.last.isGap) continue;
      final next = i + 1 < all.length ? all[i + 1] : null;
      if (next != null && next.time - l.time < _minGap) continue;
    }
    out.add(l);
  }
  while (out.isNotEmpty && out.last.isGap) {
    out.removeLast();
  }
  return out;
}

// "(Official Music Video)", "[Lirik]", "(feat. X)", "(Video Lirik)", "(Audio)", …
final _bracketNoise = RegExp(
  r'\s*[(\[【][^)\]】]*\b(official|video|audio|lyrics?|lirik|lyrical|visuali[sz]er|mv|m/v|hd|hq|4k|explicit|remaster(?:ed)?|from|feat\.?|ft\.?|prod\.?)\b[^)\]】]*[)\]】]',
  caseSensitive: false,
);
final _featTail = RegExp(r'\s+(feat\.?|ft\.?)\s.*$', caseSensitive: false);

/// The plain song name LRCLIB indexes, from a YouTube title such as
/// `Tulus - Hati-Hati di Jalan (Official Music Video) | 2022`.
String cleanTitle(String title, String artist) {
  var t = title.split(' | ').first;
  t = t.replaceAll(_bracketNoise, '').replaceAll(_featTail, '');
  // Video uploads are often titled "Artist - Song".
  final dash = t.indexOf(' - ');
  if (dash > 0) {
    final left = nameKey(t.substring(0, dash));
    final a = nameKey(primaryArtist(artist));
    if (a.isNotEmpty && left.isNotEmpty && (left.contains(a) || a.contains(left))) t = t.substring(dash + 3);
  }
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.isEmpty ? title.trim() : t;
}

/// Lowercase letters and digits only: "NDX A.K.A." → "ndxaka".
String nameKey(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// Whether two names are the same apart from case, spacing and punctuation.
bool sameName(String a, String b) {
  final x = nameKey(a), y = nameKey(b);
  return x.isNotEmpty && x == y;
}

/// "NDX AKA - Lilakne Lungamu | HipHop Dangdut Version" → artist "NDX AKA",
/// title "Lilakne Lungamu". Many uploads (lyric videos, re-uploads) are named
/// like this by channels that are not the artist; null when the title has no
/// such dash.
({String artist, String title})? splitArtistTitle(String title) {
  final head = title.split(' | ').first;
  final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(head);
  if (m == null) return null;
  final artist = m.group(1)!.trim();
  final song = coreTitle(m.group(2)!);
  if (artist.isEmpty || song.isEmpty) return null;
  return (artist: artist, title: song);
}

/// The bare song name: every bracketed part, "| …" tail and "feat. …" tail
/// removed. Used to recognise the same song under different titles.
String coreTitle(String title) {
  final t = title
      .split(' | ')
      .first
      .replaceAll(RegExp(r'\s*[(\[【][^)\]】]*[)\]】]'), '')
      .replaceAll(_featTail, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return t.isEmpty ? title.trim() : t;
}

/// First credited artist: "Wisin, Young Miko" → "Wisin".
String primaryArtist(String artist) {
  final a = artist
      .replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '')
      .replaceAll(RegExp(r'VEVO$', caseSensitive: false), '')
      .split(RegExp(r'\s*(,|&|\bx\b|\bfeat\.?|\bft\.?)\s*', caseSensitive: false))
      .first
      .trim();
  return a.isEmpty ? artist.trim() : a;
}
