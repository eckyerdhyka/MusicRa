import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../youtube/models.dart';
import 'lyrics.dart';

typedef YouTubeLyricsFetcher = Future<YouTubeLyrics?> Function(String videoId);

/// Finds lyrics for a song from several sources at once, so one source
/// missing a song (or being down) does not leave it without lyrics:
///
/// 1. YouTube Music's own lyrics, timed per line for the very video that is
///    playing (LyricFind).
/// 2. LRCLIB (lrclib.net), exact match on title, artist and duration.
/// 3. BetterLyrics (Apple Music lyrics with word timing).
/// 4. LRCLIB fuzzy search.
///
/// Every synced version found is offered, best first. When no source has
/// timing, plain lyrics get an estimated timing so they still scroll along.
/// Results are kept in memory and, when [cacheDir] is set, on disk, so lyrics
/// seen once (e.g. of downloaded songs) still show offline.
class LyricsRepository {
  LyricsRepository({
    this.youtube,
    this.searchSongs,
    http.Client? client,
    this.cacheDir,
    this.userAgent = 'musicRa/1.0 (Android)',
  }) : _http = client ?? http.Client();

  final YouTubeLyricsFetcher? youtube;

  /// YouTube Music song search, used to find the song behind a video upload
  /// that has no lyrics of its own.
  final Future<List<Song>> Function(String query)? searchSongs;
  final Directory? cacheDir;
  final String userAgent;
  final http.Client _http;

  static const _lrclib = 'https://lrclib.net/api';
  static const _betterLyrics = 'https://lyrics-api.boidu.dev/getLyrics';

  /// Lyrics without real timing are looked up again after this long, in case
  /// a source has added a synced version since.
  static const _recheckPlainAfter = Duration(days: 3);

  final _memory = <String, List<Lyrics>>{};
  final _inflight = <String, Future<List<Lyrics>>>{};

  /// Best lyrics for [song], or null when no source has any.
  Future<Lyrics?> lyricsFor(Song song) async {
    final all = await optionsFor(song);
    return all.isEmpty ? null : all.first;
  }

  /// Every usable version of the lyrics, best first; empty when no source
  /// has any. Throws only when every source failed (offline), so the caller
  /// can offer a retry.
  Future<List<Lyrics>> optionsFor(Song song) {
    final known = _memory[song.id];
    if (known != null) return Future.value(known);
    return _inflight[song.id] ??= _load(song).whenComplete(() {
      // Not an arrow: remove() returns this very future, which whenComplete
      // would then wait on forever.
      _inflight.remove(song.id);
    });
  }

  Future<List<Lyrics>> _load(Song song) async {
    final cached = await _readCache(song.id);
    if (cached != null && !cached.stale) return _memory[song.id] = cached.options;
    final ({List<Lyrics> options, bool complete}) fetched;
    try {
      fetched = await _fetch(song);
    } catch (_) {
      if (cached != null) return cached.options; // offline: what we had
      rethrow;
    }
    // Your own lyrics stay first; those made from the audio stay on offer.
    final mine = cached?.options.where((o) => o.fromUser) ?? const <Lyrics>[];
    final made = cached?.options.where((o) => o.fromAudio) ?? const <Lyrics>[];
    final own = [...mine, ...made];
    final options = [...mine, ...fetched.options.where((o) => !o.instrumental || own.isEmpty), ...made];
    // A source that failed may well have had them: only settle on a result
    // without real timing once every source has answered.
    if (fetched.complete || options.any(_realSync)) {
      _memory[song.id] = options;
      await _writeCache(song, options);
    }
    return options;
  }

  /// Timed for real (by a lyrics source or by the user), not guessed and not
  /// recognised from audio.
  static bool _realSync(Lyrics l) => l.synced && !l.estimated && !l.fromAudio;

  /// Keeps lyrics made from the song's audio ([Lyrics.fromAudio]) as the
  /// version shown first, with the other versions still selectable.
  Future<void> addGenerated(Song song, Lyrics made) => saveOwn(song, made);

  /// Stores lyrics made on the phone (pasted, synced by tapping, or
  /// recognised from the audio) as the version shown first. Replaces an
  /// earlier one of the same kind; the other versions stay selectable.
  ///
  /// With [lookUpOthers] (a restored backup, where nothing was looked up on
  /// this phone yet) the sources are asked again the next time the lyrics are
  /// opened, so their versions are offered too.
  Future<void> saveOwn(Song song, Lyrics own, {bool lookUpOthers = false}) async {
    bool sameKind(Lyrics o) => (o.fromUser && own.fromUser) || (o.fromAudio && own.fromAudio);
    final current = _memory[song.id] ?? (await _readCache(song.id))?.options ?? const <Lyrics>[];
    final options = [own, ...current.where((o) => !sameKind(o) && !o.instrumental)];
    if (lookUpOthers) {
      _memory.remove(song.id);
    } else {
      _memory[song.id] = options;
    }
    await _writeCache(song, options, at: lookUpOthers ? DateTime(1970) : null);
  }

  /// Deletes a version made on the phone (a wrong paste, a poor recognition);
  /// the other versions stay. Lyrics found by a source are not deleted. When
  /// no found version is left, the sources are asked again next time.
  Future<void> deleteOwn(Song song, Lyrics own) async {
    if (!own.fromUser && !own.fromAudio) return;
    bool sameKind(Lyrics o) => (o.fromUser && own.fromUser) || (o.fromAudio && own.fromAudio);
    final current = _memory[song.id] ?? (await _readCache(song.id))?.options ?? const <Lyrics>[];
    final options = current.where((o) => !sameKind(o)).toList();
    final found = options.any((o) => !o.fromUser && !o.fromAudio);
    if (options.isEmpty) {
      _memory.remove(song.id);
    } else {
      _memory[song.id] = options;
    }
    await _writeCache(song, options, at: found ? null : DateTime(1970));
  }

  Future<({List<Lyrics> options, bool complete})> _fetch(Song song) async {
    final artist = song.artist.replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '').trim();
    final primary = primaryArtist(artist);
    final title = cleanTitle(song.title, artist);
    // A video titled "Artist - Song" names the real artist; the uploader may
    // be a lyrics channel. Query with that pair first when there is one.
    final split = splitArtistTitle(song.title);
    final q = split ?? (artist: primary, title: title);
    final core = coreTitle(q.title);
    final secs = song.durationSec;

    final outcomes = await Future.wait([
      _attempt(() => _youTube(song, q.artist, core)),
      _attempt(() => _lrclibExact([
            (title: title, artist: artist),
            (title: title, artist: primary),
            if (split != null) (title: split.title, artist: split.artist),
          ], secs)),
      _attempt(() => _fromBetterLyrics(q.title, primaryArtist(q.artist), secs)),
      _attempt(() => _lrclibSearch(q.title, primaryArtist(q.artist), core, secs)),
    ]);

    if (outcomes.every((o) => o.error != null)) throw outcomes.first.error!;
    final complete = outcomes.every((o) => o.error == null);
    final found = [for (final o in outcomes) ...o.lyrics];

    // One version per source, synced ones first in source order.
    final synced = <Lyrics>[];
    for (final l in found.where((l) => l.synced && !l.estimated && l.lines.isNotEmpty)) {
      if (!synced.any((s) => s.source == l.source)) synced.add(l);
    }
    if (synced.isNotEmpty) return (options: synced, complete: complete);

    // Unsynced lyrics, or those of another version of the song (a cover, a
    // different edit): timing them to this song beats showing nothing.
    final words = found.where((l) => !l.instrumental && l.lines.isNotEmpty).firstOrNull;
    if (words != null) {
      final plain = words.synced ? _asPlain(words) : words;
      final best = secs == null ? plain : Lyrics.estimated(plain, Duration(seconds: secs));
      return (options: [best], complete: complete);
    }
    final instrumental = found.where((l) => l.instrumental).firstOrNull;
    return (options: instrumental == null ? const <Lyrics>[] : [instrumental], complete: complete);
  }

  static Lyrics _asPlain(Lyrics l) => Lyrics(
        lines: [for (final line in l.lines.where((x) => !x.isGap)) LyricLine(Duration.zero, line.text)],
        synced: false,
        source: l.source,
      );

  /// The song's own YouTube Music lyrics; for an upload without any, those of
  /// the YouTube Music song it is a video of.
  Future<List<Lyrics>> _youTube(Song song, String artist, String core) async {
    final yt = youtube;
    if (yt == null) return const [];
    final own = _fromYouTube(await yt(song.id));
    if (own.isNotEmpty) return own;
    final search = searchSongs;
    if (search == null) return const [];
    final match = _bestMatch(await search('$artist $core'), song, artist, core) ??
        // Titles like "DJ SONG (…) ARTIST FULL SONG VIRAL": search as written.
        _foundInTitle(await search(coreTitle(song.title)), song);
    if (match == null) return const [];
    final borrowed = _fromYouTube(await yt(match.song.id));
    // Another cut of the song: its timing would drift, keep only the words.
    return match.sameCut ? borrowed : [for (final l in borrowed) _otherCut(l)];
  }

  /// Picks the search result that is this song: same plain title and the
  /// same artist or the same length.
  static ({Song song, bool sameCut})? _bestMatch(List<Song> results, Song song, String artist, String core) {
    final secs = song.durationSec;
    ({Song song, bool sameCut})? loose;
    for (final r in results) {
      if (r.id == song.id || !sameName(coreTitle(r.title), core) || !_comparableLength(song, r)) continue;
      // Same title and length: the audio of this very video.
      final close = secs != null && r.durationSec != null && (r.durationSec! - secs).abs() <= 10;
      if (close) return (song: r, sameCut: true);
      final sameArtist = sameName(primaryArtist(r.artist), primaryArtist(artist)) || sameName(r.artist, artist);
      if (sameArtist) loose ??= (song: r, sameCut: false);
    }
    return loose;
  }

  /// A search result whose title and artist both appear in this upload's
  /// title (remixes, compilations with the song in the name).
  static ({Song song, bool sameCut})? _foundInTitle(List<Song> results, Song song) {
    final hay = nameKey('${song.title} ${song.artist}');
    final secs = song.durationSec;
    for (final r in results) {
      if (r.id == song.id || !_comparableLength(song, r)) continue;
      final t = nameKey(coreTitle(r.title));
      final a = nameKey(primaryArtist(r.artist));
      final byArtist = a.length >= 3 && hay.contains(a);
      // Short keys ("Viral", "DJ") would match anything; a long title is
      // specific enough on its own (a cover by another singer).
      if (!hay.contains(t) || t.length < (byArtist ? 5 : 10)) continue;
      final close = byArtist && secs != null && r.durationSec != null && (r.durationSec! - secs).abs() <= 10;
      return (song: r, sameCut: close);
    }
    return null;
  }

  /// Not a full album or an hour-long mix with the song somewhere in it.
  static bool _comparableLength(Song song, Song other) {
    final a = song.durationSec, b = other.durationSec;
    if (a == null || b == null || a <= 0 || b <= 0) return true;
    return a <= b * 2.5 && b <= a * 2.5;
  }

  /// Lyrics of a different version of the song: words only, never offered as
  /// real sync for this one.
  static Lyrics _otherCut(Lyrics l) => l.synced ? Lyrics(lines: l.lines, synced: true, source: l.source, estimated: true) : l;

  static Future<_Outcome> _attempt(Future<List<Lyrics>> Function() run) async {
    try {
      return _Outcome(await run());
    } catch (e) {
      return _Outcome(const [], e);
    }
  }

  List<Lyrics> _fromYouTube(YouTubeLyrics? r) {
    if (r == null) return const [];
    final source = r.source == null ? 'YouTube Music' : 'YouTube Music · ${r.source}';
    final timed = r.timed;
    if (timed != null) {
      final lines = fromTimedLines(timed);
      if (lines.isNotEmpty) return [Lyrics(lines: lines, synced: true, source: source)];
    }
    return [Lyrics.plain(r.text, source: source)];
  }

  /// LRCLIB's exact lookup for each (title, artist) reading of the song.
  Future<List<Lyrics>> _lrclibExact(List<({String title, String artist})> queries, int? secs) async {
    if (secs == null || secs <= 0) return const [];
    final seen = <String>{};
    for (final q in queries) {
      if (!seen.add('${q.title}\u0000${q.artist}')) continue;
      final hit = await _getJson('$_lrclib/get', {'track_name': q.title, 'artist_name': q.artist, 'duration': '$secs'});
      if (hit is Map) {
        final l = _fromLrclibRecord(hit);
        if (l != null) return [l];
      }
    }
    return const [];
  }

  /// LRCLIB search on title and artist, then free text on the bare title
  /// (which also finds "Song (Some Version)" entries and other spellings of
  /// the artist). A hit of the same length is real sync; failing that, one
  /// with the same title and artist gives the words for an estimated timing.
  Future<List<Lyrics>> _lrclibSearch(String title, String artist, String core, int? secs) async {
    final hits = <Map>[];
    final byFields = await _getJson('$_lrclib/search', {'track_name': title, 'artist_name': artist});
    if (byFields is List) hits.addAll(byFields.whereType<Map>());
    if (!hits.any((h) => _sameLength(h, secs))) {
      final byText = await _getJson('$_lrclib/search', {'q': core});
      if (byText is List) {
        hits.addAll(byText.whereType<Map>().where((h) => sameName(coreTitle('${h['trackName'] ?? ''}'), core)));
      }
    }
    if (hits.isEmpty) return const [];

    double gap(Map h) => secs == null ? 0 : (((h['duration'] as num?) ?? 0) - secs).abs().toDouble();
    int rank(Map h) => _hasText(h['syncedLyrics']) ? 0 : 1;
    final same = hits.where((h) => _sameLength(h, secs)).toList()
      ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : gap(a).compareTo(gap(b)));
    for (final h in same) {
      final l = _fromLrclibRecord(h);
      if (l != null) return [l];
    }
    // Another version of the song (a cover, a longer edit): words only. Not
    // for a full album or an hour-long mix with the song in its title.
    final other = hits
        .where((h) => sameName(coreTitle('${h['trackName'] ?? ''}'), core))
        .where((h) => secs == null || ((h['duration'] as num?) ?? 0) * 2.5 >= secs)
        .toList()
      ..sort((a, b) => gap(a).compareTo(gap(b)));
    for (final h in other) {
      final l = _fromLrclibRecord(h);
      if (l != null && !l.instrumental) return [_otherCut(l)];
    }
    return const [];
  }

  /// Within a few seconds of the song: the same recording, so the timing fits.
  static bool _sameLength(Map hit, int? secs) {
    if (secs == null) return true;
    final d = (hit['duration'] as num?)?.toDouble();
    return d != null && (d - secs).abs() <= 8;
  }

  Lyrics? _fromLrclibRecord(Map record) {
    if (record['instrumental'] == true) {
      return const Lyrics(lines: [], synced: false, source: 'LRCLIB', instrumental: true);
    }
    final synced = record['syncedLyrics'];
    if (_hasText(synced)) {
      final lines = parseLrc(synced as String);
      if (lines.isNotEmpty) return Lyrics(lines: lines, synced: true, source: 'LRCLIB');
    }
    final plain = record['plainLyrics'];
    if (_hasText(plain)) return Lyrics.plain(plain as String, source: 'LRCLIB');
    return null;
  }

  Future<List<Lyrics>> _fromBetterLyrics(String title, String artist, int? secs) async {
    final body = await _getJson(_betterLyrics, {
      's': title,
      'a': artist,
      if (secs != null && secs > 0) 'd': '$secs',
    });
    final ttml = body is Map ? body['ttml'] : null;
    if (!_hasText(ttml)) return const [];
    final lines = parseTtml(ttml as String);
    return lines.isEmpty ? const [] : [Lyrics(lines: lines, synced: true, source: 'BetterLyrics')];
  }

  static bool _hasText(Object? v) => v is String && v.trim().isNotEmpty;

  /// JSON body, or null when the source does not have the song (404) or
  /// only serves it to keyed clients (401/403).
  Future<Object?> _getJson(String url, Map<String, String> query) async {
    final res = await _http
        .get(Uri.parse(url).replace(queryParameters: query), headers: {'User-Agent': userAgent})
        .timeout(const Duration(seconds: 10));
    if (const {401, 403, 404}.contains(res.statusCode)) return null;
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode} from ${Uri.parse(url).host}');
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  // v2: several versions per song. Files from before are ignored, which also
  // retries songs that only had unsynced lyrics then.
  File? _cacheFile(String id) => cacheDir == null ? null : File('${cacheDir!.path}/$id.v2.json');

  Future<({List<Lyrics> options, bool stale})?> _readCache(String id) async {
    final f = _cacheFile(id);
    if (f == null) return null;
    try {
      if (!await f.exists()) return null;
      final json = jsonDecode(await f.readAsString()) as Map<String, Object?>;
      final options = [
        for (final o in (json['options'] as List?) ?? const []) Lyrics.fromJson(o as Map<String, Object?>),
      ];
      final at = DateTime.fromMillisecondsSinceEpoch((json['at'] as num?)?.toInt() ?? 0);
      // Only versions found by the sources settle it: your own lyrics do not
      // stop the sources from being asked again now and then.
      return (
        options: options,
        stale: !options.any((o) => _realSync(o) && !o.fromUser) && DateTime.now().difference(at) > _recheckPlainAfter,
      );
    } catch (_) {
      return null;
    }
  }

  /// Writes the versions of [song]'s lyrics, with the song's name so a backup
  /// can say what it holds.
  Future<void> _writeCache(Song song, List<Lyrics> options, {DateTime? at}) async {
    final f = _cacheFile(song.id);
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode({
        'at': (at ?? DateTime.now()).millisecondsSinceEpoch,
        'song': {'title': song.title, 'artist': song.artist, 'durationSec': song.durationSec},
        'options': [for (final o in options) o.toJson()],
      }));
    } catch (_) {}
  }

  static const _backupType = 'musicra-lyrics';

  /// A backup (JSON) of every lyrics version made on this phone: pasted,
  /// synced by tapping, or recognised from audio. Found ones are left out;
  /// they can be looked up again. [count] is the number of songs in it.
  Future<({String json, int count})> exportOwn() async {
    final items = <Map<String, Object?>>[];
    void add(String id, Map<String, Object?>? song, Iterable<Lyrics> options) {
      final own = options.where((o) => (o.fromUser || o.fromAudio) && o.lines.isNotEmpty).toList();
      if (own.isEmpty) return;
      items.add({
        'id': id,
        if (song != null) ...song,
        'lyrics': [for (final o in own) o.toJson()],
      });
    }

    final dir = cacheDir;
    if (dir == null) {
      _memory.forEach((id, options) => add(id, null, options));
    } else if (await dir.exists()) {
      await for (final f in dir.list()) {
        final name = f.uri.pathSegments.last;
        if (f is! File || !name.endsWith('.v2.json')) continue;
        try {
          final json = jsonDecode(await f.readAsString()) as Map<String, Object?>;
          add(
            name.substring(0, name.length - '.v2.json'.length),
            (json['song'] as Map?)?.cast<String, Object?>(),
            [for (final o in (json['options'] as List?) ?? const []) Lyrics.fromJson(o as Map<String, Object?>)],
          );
        } catch (_) {
          // An unreadable file holds nothing to save.
        }
      }
    }
    items.sort((a, b) => '${a['title'] ?? a['id']}'.compareTo('${b['title'] ?? b['id']}'));
    final json = const JsonEncoder.withIndent(' ').convert({
      'type': _backupType,
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'items': items,
    });
    return (json: json, count: items.length);
  }

  /// Restores a backup made by [exportOwn]: each song's lyrics come back as
  /// its first version, the found ones still selectable. Returns how many
  /// songs got lyrics; throws [FormatException] for a file that is not such
  /// a backup.
  Future<int> importOwn(String text) async {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const FormatException('Bukan file cadangan lirik musicRa.');
    }
    if (json is! Map || json['type'] != _backupType || json['items'] is! List) {
      throw const FormatException('Bukan file cadangan lirik musicRa.');
    }
    var restored = 0;
    for (final item in json['items'] as List) {
      if (item is! Map) continue;
      final id = item['id'];
      final raw = item['lyrics'];
      if (id is! String || id.isEmpty || raw is! List) continue;
      final own = <Lyrics>[];
      for (final l in raw) {
        try {
          final lyrics = Lyrics.fromJson((l as Map).cast<String, Object?>());
          if ((lyrics.fromUser || lyrics.fromAudio) && lyrics.lines.isNotEmpty) own.add(lyrics);
        } catch (_) {}
      }
      if (own.isEmpty) continue;
      final song = Song(
        id: id,
        title: '${item['title'] ?? ''}',
        artist: '${item['artist'] ?? ''}',
        durationSec: (item['durationSec'] as num?)?.toInt(),
      );
      // Saved one by one, each in front: yours last, so they end up first.
      for (final l in [...own.where((o) => !o.fromUser), ...own.where((o) => o.fromUser)]) {
        await saveOwn(song, l, lookUpOthers: true);
      }
      restored++;
    }
    return restored;
  }

  void close() => _http.close();
}

class _Outcome {
  const _Outcome(this.lyrics, [this.error]);

  final List<Lyrics> lyrics;
  final Object? error;
}
