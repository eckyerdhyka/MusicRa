import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/youtube/models.dart';

const _ndx = Song(id: 'RVLlq0s0Yp8', title: 'Lilakne Lungamu', artist: 'NDX A.K.A.', durationSec: 231);
const _other = Song(id: 'bbbbbbbbbbb', title: 'Lagu Lain', artist: 'Y', durationSec: 200);

const _mine = Lyrics(
  synced: true,
  source: Lyrics.userSource,
  fromUser: true,
  lines: [LyricLine(Duration(seconds: 12), 'Wes tak lilakke lungamu'), LyricLine(Duration(seconds: 15), 'Ora butuh')],
);
const _ai = Lyrics(
  synced: true,
  source: 'Dari audio (AI)',
  fromAudio: true,
  lines: [LyricLine(Duration(seconds: 3), 'Hasil AI')],
);

void main() {
  late List<Directory> dirs;

  Future<LyricsRepository> repo({bool lrclibHas = false}) async {
    final dir = await Directory.systemTemp.createTemp('lyrics_backup_test');
    dirs.add(dir);
    return LyricsRepository(
      cacheDir: dir,
      client: MockClient((req) async => lrclibHas && req.url.path == '/api/get'
          ? http.Response(
              jsonEncode({'syncedLyrics': '[00:10.00] Dari LRCLIB', 'plainLyrics': 'x', 'instrumental': false}), 200)
          : http.Response('[]', 404)),
    );
  }

  setUp(() => dirs = []);
  tearDown(() async {
    for (final d in dirs) {
      await d.delete(recursive: true);
    }
  });

  test('exports your lyrics and the AI ones, with the song names; not the found ones', () async {
    final r = await repo(lrclibHas: true);
    await r.optionsFor(_ndx); // LRCLIB version cached too
    await r.saveOwn(_ndx, _mine);
    await r.saveOwn(_other, _ai);

    final backup = await r.exportOwn();
    expect(backup.count, 2);
    final json = jsonDecode(backup.json) as Map<String, Object?>;
    expect(json['type'], 'musicra-lyrics');
    final items = (json['items'] as List).cast<Map<String, Object?>>();
    final ndx = items.firstWhere((i) => i['id'] == _ndx.id);
    expect(ndx['title'], 'Lilakne Lungamu');
    expect(ndx['artist'], 'NDX A.K.A.');
    expect((ndx['lyrics'] as List).map((l) => (l as Map)['source']), [Lyrics.userSource]);
  });

  test('nothing of your own: an empty backup', () async {
    final r = await repo(lrclibHas: true);
    await r.optionsFor(_ndx);
    expect((await r.exportOwn()).count, 0);
  });

  test('importing on a fresh install brings your lyrics back, first in line', () async {
    final old = await repo();
    await old.saveOwn(_ndx, _mine);
    await old.saveOwn(_other, _ai);
    final backup = await old.exportOwn();

    final fresh = await repo(lrclibHas: true);
    expect(await fresh.importOwn(backup.json), 2);

    final options = await fresh.optionsFor(_ndx);
    expect(options.first.fromUser, isTrue);
    expect(options.first.lines.first.text, 'Wes tak lilakke lungamu');
    expect(options.map((o) => o.source), contains('LRCLIB')); // found ones still offered
    // AI lyrics come back too, below real ones a source has.
    expect((await fresh.optionsFor(_other)).map((o) => o.source), ['LRCLIB', 'Dari audio (AI)']);
  });

  test('imported lyrics stay on the phone afterwards', () async {
    final old = await repo();
    await old.saveOwn(_ndx, _mine);
    final backup = await old.exportOwn();

    final fresh = await repo();
    await fresh.importOwn(backup.json);
    final reopened = LyricsRepository(
      cacheDir: dirs.last,
      client: MockClient((_) async => http.Response('', 404)),
    );
    expect((await reopened.lyricsFor(_ndx))!.fromUser, isTrue);
  });

  test('a file that is not a lyrics backup is refused', () async {
    final r = await repo();
    await expectLater(r.importOwn('bukan json'), throwsFormatException);
    await expectLater(r.importOwn('{"type":"something-else","items":[]}'), throwsFormatException);
  });

  test('broken entries are skipped, good ones imported', () async {
    final r = await repo();
    final json = jsonEncode({
      'type': 'musicra-lyrics',
      'version': 1,
      'items': [
        {'id': _ndx.id, 'title': 'x', 'artist': 'y', 'lyrics': [_mine.toJson()]},
        {'title': 'tanpa id', 'lyrics': [_mine.toJson()]},
        {'id': _other.id, 'lyrics': 'bukan daftar'},
      ],
    });
    expect(await r.importOwn(json), 1);
    expect((await r.lyricsFor(_ndx))!.fromUser, isTrue);
  });
}
