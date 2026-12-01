import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/youtube/models.dart';
import 'package:musicra/youtube/parsers.dart';

const _lrc = '''
[ar: Tulus]
[ti: Hati-Hati di Jalan]
[00:13.24] Perjalanan membawamu
[00:18.10] Bertemu <00:18.50>denganku
[00:26.58] Sepertimu yang kucari
[00:31.00]
[00:31.57] Konon aku juga
[00:40.32]
[00:53.11] Kukira kita
[01:02.5][01:30.000] Reff berulang
[01:40.00]
''';

void main() {
  group('parseLrc', () {
    final lines = parseLrc(_lrc);

    test('reads stamps, skips tags and strips word stamps', () {
      expect(lines.first, const LyricLine(Duration(seconds: 13, milliseconds: 240), 'Perjalanan membawamu'));
      expect(lines[1].text, 'Bertemu denganku');
      expect(lines.any((l) => l.text.contains('ar:')), isFalse);
    });

    test('expands a line with several stamps, in time order', () {
      final reff = lines.where((l) => l.text == 'Reff berulang').map((l) => l.time).toList();
      expect(reff, [const Duration(minutes: 1, seconds: 2, milliseconds: 500), const Duration(minutes: 1, seconds: 30)]);
      for (var i = 1; i < lines.length; i++) {
        expect(lines[i].time >= lines[i - 1].time, isTrue);
      }
    });

    test('keeps only long instrumental breaks, never a trailing one', () {
      // 00:31.00 → 00:31.57 is too short; 00:40.32 → 00:53.11 is a real break.
      expect(lines.where((l) => l.isGap).map((l) => l.time).toList(),
          [const Duration(seconds: 40, milliseconds: 320)]);
      expect(lines.last.isGap, isFalse);
    });
  });

  test('lineAt finds the line being sung', () {
    final l = Lyrics(lines: parseLrc(_lrc), synced: true, source: 'x');
    expect(l.lineAt(const Duration(seconds: 5)), -1);
    expect(l.lineAt(const Duration(seconds: 13, milliseconds: 240)), 0);
    expect(l.lineAt(const Duration(seconds: 20)), 1);
    expect(l.lines[l.lineAt(const Duration(minutes: 5))].text, 'Reff berulang');
    expect(Lyrics.plain('a\nb', source: 'x').lineAt(const Duration(seconds: 20)), -1);
  });

  test('plain lyrics drop blank edges and survive a JSON round trip', () {
    final l = Lyrics.plain('\n\nSatu\n\nDua\n\n', source: 'LRCLIB');
    expect(l.lines.map((e) => e.text).toList(), ['Satu', '', 'Dua']);
    final back = Lyrics.fromJson(jsonDecode(jsonEncode(l.toJson())) as Map<String, Object?>);
    expect(back.lines, l.lines);
    expect(back.synced, isFalse);
    expect(back.source, 'LRCLIB');
  });

  group('cleanTitle', () {
    test('removes video noise', () {
      expect(cleanTitle('Hati-Hati di Jalan (Official Music Video)', 'Tulus'), 'Hati-Hati di Jalan');
      expect(cleanTitle('Monokrom [Lirik]', 'Tulus'), 'Monokrom');
      expect(cleanTitle('Teh Hijau | Official Audio', 'Tulus'), 'Teh Hijau');
      expect(cleanTitle('Señorita (feat. Young Miko)', 'Wisin'), 'Señorita');
      expect(cleanTitle('Lagu ft. Orang Lain', 'X'), 'Lagu');
    });

    test('drops the "Artist - " prefix of video uploads only', () {
      expect(cleanTitle('Tulus - Hati-Hati di Jalan (Video Lirik)', 'Tulus'), 'Hati-Hati di Jalan');
      expect(cleanTitle('Bukan Cinta Biasa - Live', 'Afgan'), 'Bukan Cinta Biasa - Live');
    });

    test('keeps titles that are only brackets', () {
      expect(cleanTitle('(Official Video)', 'X'), '(Official Video)');
    });

    test('recognises the artist however it is spelled', () {
      // Channel "NDXAKA", credited as "NDX A.K.A." elsewhere.
      expect(cleanTitle('NDX AKA - Lilakne Lungamu (Official Music Video)', 'NDXAKA'), 'Lilakne Lungamu');
    });
  });

  group('video titles', () {
    test('"Artist - Song" is split, whoever uploaded it', () {
      final s = splitArtistTitle('NDX AKA - Lilakne Lungamu | HipHop Dangdut Version | Lirik')!;
      expect(s.artist, 'NDX AKA');
      expect(s.title, 'Lilakne Lungamu');
      expect(splitArtistTitle('Lilakne Lungamu'), isNull);
    });

    test('the core title drops every bracket and tail', () {
      expect(coreTitle('Lilakne Lungamu (WONG AYU KOYO AKU MAHARE BMW PITU)'), 'Lilakne Lungamu');
      expect(coreTitle('Lilakne Lungamu (Hiphop Dangdut Version)'), 'Lilakne Lungamu');
      expect(coreTitle('Sisa Rasa [Lirik] | Official'), 'Sisa Rasa');
      expect(coreTitle('(Intro)'), '(Intro)');
    });

    test('names match ignoring case, spaces and dots', () {
      expect(sameName('NDX A.K.A.', 'NDXAKA'), isTrue);
      expect(sameName('ndx aka', 'NDX A.K.A.'), isTrue);
      expect(sameName('Tulus', 'Raisa'), isFalse);
    });
  });

  test('primaryArtist takes the first credit', () {
    expect(primaryArtist('Wisin, Young Miko'), 'Wisin');
    expect(primaryArtist('Tulus & Teman'), 'Tulus');
    expect(primaryArtist('Max - Topic'), 'Max');
    expect(primaryArtist('Florence and the Machine'), 'Florence and the Machine');
  });

  group('YouTube lyrics parsers', () {
    test('find the lyrics tab', () {
      final next = {
        'tabs': [
          {'tabRenderer': {'title': 'Berikutnya'}},
          {'tabRenderer': {'endpoint': {'browseEndpoint': {'browseId': 'MPLYt_abc'}}}},
          {'tabRenderer': {'endpoint': {'browseEndpoint': {'browseId': 'MPTRt_abc'}}}},
        ],
      };
      expect(parseLyricsBrowseId(next), 'MPLYt_abc');
      expect(parseLyricsBrowseId({'tabs': []}), isNull);
    });

    test('read the text and the credit', () {
      final browse = {
        'contents': {
          'musicDescriptionShelfRenderer': {
            'description': {'runs': [{'text': 'Baris satu\nBaris dua'}]},
            'footer': {'runs': [{'text': 'Sumber: LyricFind'}]},
          },
        },
      };
      final r = parseLyrics(browse)!;
      expect(r.text, 'Baris satu\nBaris dua');
      expect(r.source, 'LyricFind');
    });
  });

  group('more lyric formats', () {
    test('TTML lines join their syllables and keep word gaps', () {
      const ttml = '<tt><body dur="4:02.000"><div begin="13.274">'
          '<p begin="13.274" end="17.779"><span begin="13.274">Perja</span><span begin="13.674">la</span>'
          '<span begin="15.347">nan</span> <span begin="15.787">mem</span><span begin="16.004">bawamu</span></p>'
          '<p begin="1:02.500" end="1:05"><span begin="62.5">Aku &amp; kamu</span></p>'
          '</div></body></tt>';
      expect(parseTtml(ttml), const [
        LyricLine(Duration(seconds: 13, milliseconds: 274), 'Perjalanan membawamu'),
        LyricLine(Duration(minutes: 1, seconds: 2, milliseconds: 500), 'Aku & kamu'),
      ]);
    });

    test('YouTube Music timed lines turn the note sign into breaks', () {
      final lines = fromTimedLines(const [(0, '♪'), (12110, 'Perjalanan membawamu'), (17190, 'Bertemu')]);
      expect(lines.first, const LyricLine(Duration(milliseconds: 12110), 'Perjalanan membawamu'));
      expect(lines, hasLength(2)); // no break before the first sung line
    });

    test('timed YouTube Music page is parsed', () {
      final browse = {
        'contents': {
          'elementRenderer': {
            'newElement': {
              'type': {
                'componentType': {
                  'model': {
                    'timedLyricsModel': {
                      'lyricsData': {
                        'timedLyricsData': [
                          {'lyricLine': '♪', 'cueRange': {'startTimeMilliseconds': '0'}},
                          {'lyricLine': 'Satu', 'cueRange': {'startTimeMilliseconds': '12110'}},
                        ],
                        'sourceMessage': 'Sumber: LyricFind',
                      },
                    },
                  },
                },
              },
            },
          },
        },
      };
      final r = parseTimedLyrics(browse)!;
      expect(r.timed, [(0, '♪'), (12110, 'Satu')]);
      expect(r.text, 'Satu');
      expect(r.source, 'LyricFind');
    });

    test('plain lyrics get an estimated timing that fills the song', () {
      final plain = Lyrics.plain('Satu\n\nDua yang lebih panjang\nTiga', source: 'X');
      final l = Lyrics.estimated(plain, const Duration(minutes: 3));
      expect(l.synced, isTrue);
      expect(l.estimated, isTrue);
      expect(l.lines.map((e) => e.text), ['Satu', 'Dua yang lebih panjang', 'Tiga']);
      expect(l.lines.first.time, greaterThan(Duration.zero)); // an intro
      expect(l.lines.last.time, lessThan(const Duration(minutes: 3)));
      expect(l.lines[1].time - l.lines[0].time, lessThan(l.lines[2].time - l.lines[1].time));
      // Unknown length: left as it is.
      expect(identical(Lyrics.estimated(plain, Duration.zero), plain), isTrue);
    });
  });

  group('LyricsRepository', () {
    const song = Song(id: 'E7kHvjvU6JY', title: 'Hati-Hati di Jalan', artist: 'Tulus', durationSec: 242);
    final record = {
      'trackName': 'Hati-Hati di Jalan',
      'artistName': 'Tulus',
      'duration': 242.0,
      'instrumental': false,
      'plainLyrics': 'Perjalanan membawamu',
      'syncedLyrics': '[00:13.24] Perjalanan membawamu',
    };
    const ttml = '<tt><body><div><p begin="13.300"><span>Dari</span> <span>Apple</span></p></div></body></tt>';
    const ytTimed = YouTubeLyrics(
      text: 'Perjalanan membawamu',
      source: 'LyricFind',
      timed: [(0, '♪'), (12110, 'Perjalanan membawamu')],
    );

    /// Answers like the real services; [lrclib] and [better] say who has the song.
    Future<http.Response> Function(http.Request) services({
      bool lrclib = true,
      bool better = false,
      List<Map<String, Object?>>? search,
      List<Uri>? asked,
    }) =>
        (req) async {
          asked?.add(req.url);
          final u = req.url;
          if (u.host == 'lrclib.net' && u.path == '/api/get') {
            return lrclib ? http.Response(jsonEncode(record), 200) : http.Response('{}', 404);
          }
          if (u.host == 'lrclib.net' && u.path == '/api/search') {
            return http.Response(jsonEncode(search ?? (lrclib ? [record] : [])), 200);
          }
          if (u.host == 'lyrics-api.boidu.dev') {
            return better
                ? http.Response(jsonEncode({'ttml': ttml}), 200)
                : http.Response('{"error":"API key required"}', 401);
          }
          return http.Response('', 500);
        };

    LyricsRepository repo(Future<http.Response> Function(http.Request) handler,
            {YouTubeLyricsFetcher? youtube, Directory? cacheDir}) =>
        LyricsRepository(client: MockClient(handler), youtube: youtube, cacheDir: cacheDir);

    test('asks every source and offers each synced version, YouTube Music first', () async {
      final asked = <Uri>[];
      final r = repo(services(better: true, asked: asked), youtube: (_) async => ytTimed);
      final options = await r.optionsFor(song);

      expect(options.map((o) => o.source), ['YouTube Music · LyricFind', 'LRCLIB', 'BetterLyrics']);
      expect(options.every((o) => o.synced && !o.estimated), isTrue);
      expect(options.first.lines.first, const LyricLine(Duration(milliseconds: 12110), 'Perjalanan membawamu'));
      expect(asked.map((u) => u.host).toSet(), {'lrclib.net', 'lyrics-api.boidu.dev'});
      expect(asked.firstWhere((u) => u.path == '/api/get').queryParameters, containsPair('duration', '242'));

      final count = asked.length;
      await r.optionsFor(song); // remembered
      expect(asked, hasLength(count));
    });

    test('finds synced lyrics when YouTube Music and LRCLIB have none', () async {
      final r = repo(services(lrclib: false, better: true), youtube: (_) async => null);
      final l = (await r.lyricsFor(song))!;
      expect(l.source, 'BetterLyrics');
      expect(l.lines.single.text, 'Dari Apple');
    });

    test('LRCLIB search picks the synced hit closest in length', () async {
      final r = repo(
          services(lrclib: false, search: [
            {...record, 'duration': 300.0, 'syncedLyrics': '[00:01.00] Versi lain'},
            {...record, 'duration': 243.0, 'syncedLyrics': null, 'plainLyrics': 'Tanpa waktu'},
            {...record, 'duration': 240.0, 'syncedLyrics': '[00:02.00] Yang benar'},
          ]),
          youtube: (_) async => null);
      expect((await r.lyricsFor(song))!.lines.single.text, 'Yang benar');
    });

    test('unsynced lyrics still scroll along, with an estimated timing', () async {
      final r = repo(services(lrclib: false),
          youtube: (_) async => const YouTubeLyrics(text: 'Satu\nDua', source: 'LyricFind'));
      final l = (await r.lyricsFor(song))!;
      expect(l.synced, isTrue);
      expect(l.estimated, isTrue);
      expect(l.source, 'YouTube Music · LyricFind');
      expect(l.lines.map((e) => e.text), ['Satu', 'Dua']);
    });

    test('one source failing does not stop the others', () async {
      final r = repo(services(), youtube: (_) async => throw const SocketException('reset'));
      expect((await r.lyricsFor(song))!.source, 'LRCLIB');
    });

    test('nothing anywhere gives no lyrics', () async {
      final r = repo(services(lrclib: false), youtube: (_) async => null);
      expect(await r.optionsFor(song), isEmpty);
    });

    test('an empty answer while a source failed is not remembered', () async {
      var ytUp = false;
      final r = repo(services(lrclib: false), youtube: (_) async {
        if (!ytUp) throw const SocketException('reset');
        return ytTimed;
      });
      expect(await r.optionsFor(song), isEmpty);
      ytUp = true;
      expect((await r.lyricsFor(song))!.source, 'YouTube Music · LyricFind');
    });

    test('throws when every source is unreachable, and can retry', () async {
      var online = false;
      final r = repo((req) async {
        if (!online) throw http.ClientException('Failed host lookup');
        return services()(req);
      }, youtube: (_) async => throw const SocketException('offline'));
      await expectLater(r.optionsFor(song), throwsA(anything));
      online = true;
      expect(await r.lyricsFor(song), isNotNull);
    });

    test('serves lyrics from the disk cache when offline', () async {
      final dir = await Directory.systemTemp.createTemp('lyrics_test');
      addTearDown(() => dir.delete(recursive: true));
      await repo(services(), youtube: (_) async => ytTimed, cacheDir: dir).optionsFor(song);

      final offline = repo((_) async => throw http.ClientException('offline'),
          youtube: (_) async => throw const SocketException('offline'), cacheDir: dir);
      final options = await offline.optionsFor(song);
      expect(options.map((o) => o.source), ['YouTube Music · LyricFind', 'LRCLIB']);
      expect(options.first.synced, isTrue);
    });

    group('a video upload of the song', () {
      // The official video: no lyrics tab of its own, a noisy title, and the
      // channel name for an artist.
      const video = Song(
        id: '1uegiLXTxRs',
        title: 'NDX AKA - Lilakne Lungamu (WONG AYU KOYO AKU MAHARE BMW PITU)',
        artist: 'NDXAKA',
        durationSec: 231,
      );
      const track = Song(
        id: 'RVLlq0s0Yp8',
        title: 'Lilakne Lungamu (Hiphop Dangdut Version)',
        artist: 'NDX A.K.A.',
        durationSec: 231,
      );
      final ndxRecord = {
        'trackName': 'Lilakne Lungamu (Hiphop Dangdut Version)',
        'artistName': 'NDX A.K.A.',
        'duration': 231.0,
        'instrumental': false,
        'plainLyrics': 'Wes tak lilakke lungamu',
        'syncedLyrics': '[00:10.00] Wes tak lilakke lungamu',
      };

      /// LRCLIB only finds it by a free-text search on the plain title.
      Future<http.Response> lrclibByTitle(http.Request req) async {
        final u = req.url;
        if (u.path == '/api/search' && u.queryParameters['q'] == 'Lilakne Lungamu') {
          return http.Response(jsonEncode([ndxRecord]), 200);
        }
        if (u.path == '/api/search') return http.Response('[]', 200);
        return http.Response('{}', 404);
      }

      test('finds LRCLIB lyrics by its plain title and length', () async {
        final r = repo(lrclibByTitle, youtube: (_) async => null);
        final l = (await r.lyricsFor(video))!;
        expect(l.source, 'LRCLIB');
        expect(l.synced, isTrue);
        expect(l.lines.single.text, 'Wes tak lilakke lungamu');
      });

      test('borrows the timed lyrics of the matching YouTube Music song', () async {
        final searched = <String>[];
        final r = LyricsRepository(
          client: MockClient((_) async => http.Response('{}', 404)),
          youtube: (id) async => id == track.id ? ytTimed : null,
          searchSongs: (q) async {
            searched.add(q);
            return [
              const Song(id: 'qY_pt31IDNc', title: 'Lilakne Lungamu (feat. Seto)', artist: 'Ajeng Febria', durationSec: 307),
              track,
            ];
          },
        );
        final l = (await r.lyricsFor(video))!;
        expect(l.source, 'YouTube Music · LyricFind');
        expect(l.synced && !l.estimated, isTrue);
        expect(searched.single, 'NDX AKA Lilakne Lungamu');
      });

      test('a remix with a messy title still gets the words of the song it is built on', () async {
        const remix = Song(
          id: 'jj1bhpEQikw',
          title: 'DJ LILAKNE LUNGAMU (WONG AYU KOYO AKU MAHARE BMW PITU) NDX AKA FULL SONG VIRAL TIKTOK 2026',
          artist: 'DJ Oped',
          durationSec: 407,
        );
        final r = LyricsRepository(
          client: MockClient((_) async => http.Response('{}', 404)),
          youtube: (id) async => id == track.id ? ytTimed : null,
          searchSongs: (q) async => [
            const Song(id: 'xxxxxxxxxxx', title: 'Viral', artist: 'Someone', durationSec: 200),
            track,
          ],
        );
        final l = (await r.lyricsFor(remix))!;
        expect(l.estimated, isTrue); // a 407 s remix: the song's timing would not fit
        expect(l.lines.single.text, 'Perjalanan membawamu');
      });

      test('a full-album video does not get one song stretched over an hour', () async {
        const album = Song(
          id: 'HAVk2MR6t1o',
          title: 'NDX AKA FULL ALBUM VIRAL TERBARU 2026 | LILAKNE LUNGAMU, JANJI LAMIS',
          artist: 'Zulfahmi Anwar',
          durationSec: 4190,
        );
        final r = LyricsRepository(
          client: MockClient(lrclibByTitle),
          youtube: (id) async => id == track.id ? ytTimed : null,
          searchSongs: (q) async => [track],
        );
        expect(await r.optionsFor(album), isEmpty);
      });

      test('falls back to another version of the song, with estimated timing', () async {
        const cover = Song(id: 'pq2VXNMrjHo', title: 'Lilakne Lungamu', artist: 'Ajeng Febria', durationSec: 367);
        final r = repo(lrclibByTitle, youtube: (_) async => null);
        final l = (await r.lyricsFor(cover))!;
        expect(l.estimated, isTrue);
        expect(l.lines.single.text, 'Wes tak lilakke lungamu');
        expect(l.lines.single.time, greaterThan(Duration.zero));
      });
    });

    test('ignores the old single-version cache so songs can get synced lyrics', () async {
      final dir = await Directory.systemTemp.createTemp('lyrics_test');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/${song.id}.json')
          .writeAsStringSync(jsonEncode(Lyrics.plain('Lama', source: 'YouTube Music').toJson()));
      final r = repo(services(), youtube: (_) async => ytTimed, cacheDir: dir);
      expect((await r.lyricsFor(song))!.source, 'YouTube Music · LyricFind');
    });
  });
}
