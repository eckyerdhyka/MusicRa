import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/data/library_repository.dart';
import 'package:musicra/lyrics/audio_lyrics.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/player/audio_handler.dart';
import 'package:musicra/providers.dart';
import 'package:musicra/ui/screens/lyrics_screen.dart';
import 'package:musicra/youtube/models.dart';
import 'package:musicra/youtube/youtube_repository.dart';
import 'package:rxdart/rxdart.dart';

const _song = Song(id: 'aaaaaaaaaaa', title: 'Lagu A', artist: 'Penyanyi', durationSec: 200);

const _synced = Lyrics(
  synced: true,
  source: 'LRCLIB',
  lines: [
    LyricLine(Duration(seconds: 10), 'Baris satu'),
    LyricLine(Duration(seconds: 20), 'Baris dua'),
    LyricLine(Duration(seconds: 30), 'Baris tiga'),
  ],
);

void main() {
  late _FakeHandler handler;
  late StreamController<Duration> position;
  late _FakeRecognizer recognizer;
  late _RecordingController making;

  /// With [repo], the lyrics come from that repository instead of [lyrics].
  Future<void> pumpLyrics(WidgetTester tester, Lyrics? lyrics,
      {List<Lyrics>? options, bool modelReady = false, LyricsRepository? repo}) async {
    handler = _FakeHandler();
    position = StreamController<Duration>.broadcast();
    addTearDown(position.close);
    recognizer = _FakeRecognizer(modelReady);
    making = _RecordingController(recognizer);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        speechRecognizerProvider.overrideWithValue(recognizer),
        audioLyricsProvider.overrideWith((_) => making),
        audioHandlerProvider.overrideWithValue(handler),
        mediaItemProvider.overrideWith((_) => Stream.value(
            const MediaItem(id: 'aaaaaaaaaaa', title: 'Lagu A', artist: 'Penyanyi', duration: Duration(seconds: 200)))),
        positionProvider.overrideWith((_) => position.stream),
        playbackStateProvider.overrideWith((_) => Stream.value(PlaybackState(playing: true))),
        if (repo != null)
          lyricsRepositoryProvider.overrideWithValue(repo)
        else
          lyricsProvider.overrideWith((ref, song) async => options ?? [if (lyrics != null) lyrics]),
      ],
      child: const MaterialApp(home: LyricsScreen()),
    ));
    await tester.pumpAndSettle();
  }

  // Nearest one: Material higher up has its own.
  Color? colorOf(WidgetTester tester, String text) => tester
      .widgetList<AnimatedDefaultTextStyle>(
          find.ancestor(of: find.text(text), matching: find.byType(AnimatedDefaultTextStyle)))
      .first
      .style
      .color;

  testWidgets('lights up the line being sung', (tester) async {
    await pumpLyrics(tester, _synced);
    expect(find.text('Baris satu'), findsOneWidget);
    expect(find.text('Lirik dari LRCLIB'), findsOneWidget);

    position.add(const Duration(seconds: 21));
    await tester.pumpAndSettle();

    expect(colorOf(tester, 'Baris dua'), Colors.white);
    expect(colorOf(tester, 'Baris satu'), isNot(Colors.white));
    expect(colorOf(tester, 'Baris tiga'), isNot(Colors.white));
  });

  testWidgets('lines rise from below and the sung one stays a third down', (tester) async {
    final many = Lyrics(
      synced: true,
      source: 'LRCLIB',
      lines: [for (var i = 0; i < 30; i++) LyricLine(Duration(seconds: 10 + i * 5), 'Baris ke $i')],
    );
    await pumpLyrics(tester, many);
    final area = tester.getRect(find.byType(SingleChildScrollView));
    double topOf(String text) => tester.getTopLeft(find.text(text)).dy;
    final anchorY = area.top + area.height * 0.32;

    // Before the singing starts, the first line already waits at the anchor.
    expect(topOf('Baris ke 0'), closeTo(anchorY, 30));

    position.add(const Duration(seconds: 10 + 20 * 5 + 1));
    await tester.pumpAndSettle();
    expect(topOf('Baris ke 20'), closeTo(anchorY, 30));
    expect(topOf('Baris ke 0'), lessThan(area.top)); // gone up and out
    expect(topOf('Baris ke 21'), greaterThan(anchorY)); // the next one below
  });

  testWidgets('tapping a line jumps there', (tester) async {
    await pumpLyrics(tester, _synced);
    await tester.tap(find.text('Baris tiga'));
    await tester.pump();
    expect(handler.seeks, [const Duration(seconds: 30)]);
  });

  testWidgets('says so when there are no lyrics', (tester) async {
    await pumpLyrics(tester, null);
    expect(find.text('Lirik belum tersedia'), findsOneWidget);
  });

  group('lyrics from the audio', () {
    testWidgets('offered when no source has lyrics; asks before the model download', (tester) async {
      await pumpLyrics(tester, null);
      await tester.tap(find.text('Buat lirik dari audio'));
      await tester.pumpAndSettle();

      expect(find.text('Buat lirik dari audio?'), findsOneWidget);
      expect(find.textContaining('141 MB'), findsOneWidget);
      await tester.tap(find.text('Unduh dan buat'));
      // The progress bar keeps moving, so no pumpAndSettle from here on.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(making.started, [_song.id]);
      expect(find.text('Mendengarkan lagu…'), findsOneWidget);
    });

    testWidgets('cancelling the download starts nothing', (tester) async {
      await pumpLyrics(tester, null);
      await tester.tap(find.text('Buat lirik dari audio'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();
      expect(making.started, isEmpty);
    });

    testWidgets('starts right away once the model is on the phone', (tester) async {
      await pumpLyrics(tester, null, modelReady: true);
      await tester.tap(find.text('Buat lirik dari audio'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Buat lirik dari audio?'), findsNothing);
      expect(making.started, [_song.id]);
    });

    testWidgets('shows the progress of each step', (tester) async {
      await pumpLyrics(tester, null);
      making.show(const AudioLyricsState(songId: 'aaaaaaaaaaa', step: AudioLyricsStep.model, progress: 0.42));
      await tester.pump();
      expect(find.text('Mengunduh model pengenal suara…'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
    });

    testWidgets('a failed attempt says why and can be retried', (tester) async {
      await pumpLyrics(tester, null, modelReady: true);
      making.show(const AudioLyricsState(songId: 'aaaaaaaaaaa', error: 'Audio lagu ini tidak bisa dibaca.'));
      await tester.pump();
      expect(find.text('Audio lagu ini tidak bisa dibaca.'), findsOneWidget);
      await tester.tap(find.text('Coba lagi'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(making.started, [_song.id]);
    });

    testWidgets('can be asked for from the source menu too', (tester) async {
      await pumpLyrics(tester, _synced, modelReady: true);
      await tester.tap(find.text('Lirik dari LRCLIB'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Buat lirik dari audio'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(making.started, [_song.id]);
    });

    testWidgets('lyrics can be pasted instead', (tester) async {
      await pumpLyrics(tester, null);
      await tester.tap(find.text('Tempel lirik'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Tempel lirik'), findsOneWidget);
    });

    testWidgets('lyrics made from audio carry a note', (tester) async {
      await pumpLyrics(
        tester,
        const Lyrics(
          synced: true,
          fromAudio: true,
          source: 'Dari audio (AI)',
          lines: [LyricLine(Duration(seconds: 12), 'Wes tak lilakke lungamu')],
        ),
      );
      expect(find.textContaining('Dibuat otomatis dari suara lagu'), findsOneWidget);
      expect(find.text('Wes tak lilakke lungamu'), findsOneWidget);
    });
  });

  testWidgets('shows unsynced lyrics as text', (tester) async {
    await pumpLyrics(tester, Lyrics.plain('Satu\nDua', source: 'YouTube Music · LyricFind'));
    expect(find.text('Satu'), findsOneWidget);
    expect(find.text('Lirik ini tidak mengikuti waktu lagu.'), findsOneWidget);
    expect(find.text('Lirik dari YouTube Music · LyricFind'), findsOneWidget);
  });

  testWidgets('estimated timing still lights lines up, and says it is a guess', (tester) async {
    final guess = Lyrics.estimated(Lyrics.plain('Satu\nDua\nTiga', source: 'LRCLIB'), const Duration(seconds: 200));
    await pumpLyrics(tester, guess);
    expect(find.textContaining('diperkirakan'), findsOneWidget);

    position.add(guess.lines[1].time + const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(colorOf(tester, 'Dua'), Colors.white);
  });

  testWidgets('another source can be picked when there are several', (tester) async {
    const other = Lyrics(
      synced: true,
      source: 'YouTube Music · LyricFind',
      lines: [LyricLine(Duration(seconds: 12), 'Versi YouTube')],
    );
    await pumpLyrics(tester, null, options: [_synced, other]);
    expect(find.text('Baris satu'), findsOneWidget);
    expect(find.text('· 2 sumber'), findsOneWidget);

    await tester.tap(find.text('Lirik dari LRCLIB'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('YouTube Music · LyricFind').last);
    await tester.pumpAndSettle();

    expect(find.text('Versi YouTube'), findsOneWidget);
    expect(find.text('Baris satu'), findsNothing);
    expect(find.text('Lirik dari YouTube Music · LyricFind'), findsOneWidget);
  });

  group('deleting lyrics', () {
    testWidgets('your own lyrics can be deleted after a confirmation', (tester) async {
      final repo = LyricsRepository(
        client: MockClient((req) async => req.url.path == '/api/get'
            ? http.Response(jsonEncode({'syncedLyrics': '[00:10.00] Dari LRCLIB', 'instrumental': false}), 200)
            : http.Response('[]', 404)),
      );
      await tester.runAsync(() async {
        await repo.optionsFor(_song);
        await repo.saveOwn(_song, Lyrics.fromUserText('[00:05.00] Salah tempel\n[00:09.00] Baris kedua'));
      });
      await pumpLyrics(tester, null, repo: repo);
      expect(find.text('Salah tempel'), findsOneWidget);

      await tester.tap(find.text('Lirik dari ${Lyrics.userSource}'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hapus lirik ini'));
      await tester.pumpAndSettle();
      expect(find.text('Hapus lirik ini?'), findsOneWidget);
      await tester.tap(find.text('Hapus'));
      await tester.pumpAndSettle();

      expect(find.text('Salah tempel'), findsNothing);
      expect(find.text('Dari LRCLIB'), findsOneWidget);
      expect(find.text('Lirik dari LRCLIB'), findsOneWidget);
      expect(find.text('Lirik dihapus'), findsOneWidget);
    });

    testWidgets('cancelling keeps them', (tester) async {
      final repo = LyricsRepository(client: MockClient((_) async => http.Response('[]', 404)));
      await tester.runAsync(() => repo.saveOwn(_song, Lyrics.fromUserText('[00:05.00] Tetap ada\n[00:09.00] Baris kedua')));
      await pumpLyrics(tester, null, repo: repo);

      await tester.tap(find.text('Lirik dari ${Lyrics.userSource}'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hapus lirik ini'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();

      expect(find.text('Tetap ada'), findsOneWidget);
    });

    testWidgets('not offered for lyrics found by a source', (tester) async {
      await pumpLyrics(tester, _synced);
      await tester.tap(find.text('Lirik dari LRCLIB'));
      await tester.pumpAndSettle();
      expect(find.text('Tempel lirik'), findsOneWidget);
      expect(find.text('Hapus lirik ini'), findsNothing);
    });
  });
}

class _FakeRecognizer implements SpeechRecognizer {
  _FakeRecognizer(this.ready);

  bool ready;

  @override
  int get modelBytes => 147951465;

  @override
  Future<bool> isReady() async => ready;

  @override
  Future<void> prepare(void Function(double progress) onProgress) async {}

  @override
  Future<List<TranscriptSegment>> transcribe(String wavPath) async => const [];
}

/// Records what is asked of it; the test sets the state it reports.
class _RecordingController extends AudioLyricsController {
  _RecordingController(SpeechRecognizer recognizer)
      : super(
          recognizer: recognizer,
          decoder: const PlatformAudioDecoder(),
          youtube: _Unused(),
          library: _Unused(),
          lyrics: LyricsRepository(),
          workDir: () async => Directory.systemTemp,
        );

  final started = <String>[];

  @override
  Future<void> generate(Song song) async {
    started.add(song.id);
    state = AudioLyricsState(songId: song.id, step: AudioLyricsStep.listen);
  }

  void show(AudioLyricsState s) => state = s;
}

class _Unused implements YouTubeRepository, LibraryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHandler implements MusicRaAudioHandler {
  final seeks = <Duration>[];

  @override
  Song? get currentSong => _song;

  @override
  Duration get position => Duration.zero;

  @override
  final BehaviorSubject<PlaybackState> playbackState = BehaviorSubject.seeded(PlaybackState(playing: true));

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
