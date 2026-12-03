import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/youtube/models.dart';

void main() {
  group('pasted lyrics', () {
    test('copied credits and headings are dropped, verses kept', () {
      const copied = 'Lirik\n'
          'Wes tak lilakke lungamu\n'
          'Ora butuh wong sing seneng dolanan ati\n'
          '\n'
          'Pokoke loss, aku ra peduli\n'
          'Penulis lagu: Seseorang\n'
          'Sumber: Musixmatch\n';
      expect(cleanPastedLyrics(copied), [
        'Wes tak lilakke lungamu',
        'Ora butuh wong sing seneng dolanan ati',
        '',
        'Pokoke loss, aku ra peduli',
      ]);
    });

    test('LRC with timestamps is recognised and used as it is', () {
      const lrc = '[00:12.10] Wes tak lilakke lungamu\n[00:15.20] Ora butuh wong sing seneng dolanan ati';
      expect(looksLikeLrc(lrc), isTrue);
      final l = Lyrics.fromUserText(lrc, length: const Duration(minutes: 4));
      expect(l.synced && !l.estimated, isTrue);
      expect(l.fromUser, isTrue);
      expect(l.source, Lyrics.userSource);
      expect(l.lines.first, const LyricLine(Duration(milliseconds: 12100), 'Wes tak lilakke lungamu'));
    });

    test('plain text gets an estimated timing over the song', () {
      expect(looksLikeLrc('Satu\nDua'), isFalse);
      final l = Lyrics.fromUserText('Satu\n\nDua\nTiga', length: const Duration(minutes: 3));
      expect(l.synced, isTrue);
      expect(l.estimated, isTrue);
      expect(l.fromUser, isTrue);
      expect(l.lines.map((e) => e.text), ['Satu', 'Dua', 'Tiga']);
    });

    test('plain text for a song of unknown length stays plain', () {
      final l = Lyrics.fromUserText('Satu\nDua');
      expect(l.synced, isFalse);
      expect(l.fromUser, isTrue);
    });
  });

  group('tap-to-sync timing', () {
    const lines = ['Satu', 'Dua', 'Tiga', 'Empat'];

    test('every tapped line starts when it was tapped, minus reaction time', () {
      final out = timedFromTaps(
        lines,
        const [Duration(seconds: 10), Duration(seconds: 14), Duration(seconds: 19), Duration(seconds: 25)],
        const Duration(minutes: 3),
      );
      expect(out.map((l) => l.time.inMilliseconds), [9800, 13800, 18800, 24800]);
      expect(out.map((l) => l.text), lines);
    });

    test('lines left untapped are spread over the rest of the song', () {
      final out = timedFromTaps(lines, const [Duration(seconds: 10), Duration(seconds: 14)], const Duration(minutes: 3));
      expect(out, hasLength(4));
      expect(out[2].time, greaterThan(const Duration(seconds: 14)));
      expect(out[3].time, greaterThan(out[2].time));
      expect(out[3].time, lessThan(const Duration(minutes: 3)));
    });

    test('a tap right at the start is not pushed before zero', () {
      final out = timedFromTaps(['Satu'], const [Duration(milliseconds: 50)], const Duration(minutes: 3));
      expect(out.single.time, Duration.zero);
    });
  });

  group('storing your own lyrics', () {
    const song = Song(id: 'aaaaaaaaaaa', title: 'Lagu', artist: 'X', durationSec: 200);
    final record = jsonEncode({'syncedLyrics': '[00:10.00] Dari LRCLIB', 'plainLyrics': 'x', 'instrumental': false});

    LyricsRepository repo({Directory? cacheDir}) => LyricsRepository(
          cacheDir: cacheDir,
          client: MockClient((req) async =>
              req.url.path == '/api/get' ? http.Response(record, 200) : http.Response('[]', 404)),
        );

    test('your version comes first, replaces your earlier one, keeps the others', () async {
      final r = repo();
      await r.optionsFor(song);
      await r.saveOwn(song, Lyrics.fromUserText('Pertama', length: const Duration(minutes: 3)));
      await r.saveOwn(song, Lyrics.fromUserText('Kedua', length: const Duration(minutes: 3)));

      final options = await r.optionsFor(song);
      expect(options.map((o) => o.source), [Lyrics.userSource, 'LRCLIB']);
      expect(options.first.lines.single.text, 'Kedua');
    });

    test('is kept on the phone and survives a later lookup', () async {
      final dir = await Directory.systemTemp.createTemp('user_lyrics_test');
      addTearDown(() => dir.delete(recursive: true));
      await repo(cacheDir: dir).saveOwn(song, Lyrics.fromUserText('[00:01.00] Punyaku\n[00:05.00] Juga'));

      final again = await repo(cacheDir: dir).optionsFor(song);
      expect(again.first.fromUser, isTrue);
      expect(again.first.lines.first.text, 'Punyaku');
    });

    test('can be deleted, the found versions stay, also after a restart', () async {
      final dir = await Directory.systemTemp.createTemp('user_lyrics_test');
      addTearDown(() => dir.delete(recursive: true));
      final r = repo(cacheDir: dir);
      await r.optionsFor(song);
      await r.saveOwn(song, Lyrics.fromUserText('Salah tempel', length: const Duration(minutes: 3)));

      await r.deleteOwn(song, (await r.optionsFor(song)).first);

      expect((await r.optionsFor(song)).map((o) => o.source), ['LRCLIB']);
      expect((await repo(cacheDir: dir).optionsFor(song)).map((o) => o.source), ['LRCLIB']);
    });

    test('deleting lyrics made from the audio keeps yours', () async {
      final r = repo();
      await r.saveOwn(song, const Lyrics(
        synced: true,
        fromAudio: true,
        source: 'Dari audio (AI)',
        lines: [LyricLine(Duration(seconds: 3), 'Kata yang salah')],
      ));
      await r.saveOwn(song, Lyrics.fromUserText('[00:01.00] Punyaku'));

      await r.deleteOwn(song, (await r.optionsFor(song)).firstWhere((o) => o.fromAudio));

      final left = await r.optionsFor(song);
      expect(left.map((o) => o.source), [Lyrics.userSource]);
    });

    test('with nothing else left, the sources are asked again', () async {
      final dir = await Directory.systemTemp.createTemp('user_lyrics_test');
      addTearDown(() => dir.delete(recursive: true));
      var asked = 0;
      LyricsRepository counting() => LyricsRepository(
            cacheDir: dir,
            client: MockClient((_) async {
              asked++;
              return http.Response('[]', 404);
            }),
          );
      final r = counting();
      await r.saveOwn(song, Lyrics.fromUserText('[00:01.00] Satu-satunya'));
      await r.deleteOwn(song, (await r.optionsFor(song)).single);
      expect(asked, 0);

      expect(await r.optionsFor(song), isEmpty);
      expect(asked, greaterThan(0));
      // Nothing of yours comes back from the phone's storage either.
      expect(await counting().optionsFor(song), isEmpty);
    });

    test('lyrics found by a source cannot be deleted', () async {
      final r = repo();
      final found = await r.optionsFor(song);
      await r.deleteOwn(song, found.single);
      expect((await r.optionsFor(song)).map((o) => o.source), ['LRCLIB']);
    });
  });
}
