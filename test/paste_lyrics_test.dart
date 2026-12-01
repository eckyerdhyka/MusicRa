import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/core/files.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/player/audio_handler.dart';
import 'package:musicra/providers.dart';
import 'package:musicra/ui/screens/paste_lyrics_screen.dart';
import 'package:musicra/youtube/models.dart';

const _song = Song(id: 'aaaaaaaaaaa', title: 'Lilakne Lungamu', artist: 'NDX A.K.A.', durationSec: 231);

void main() {
  late LyricsRepository repo;
  late _FakeHandler handler;
  late _FakeFiles files;

  Future<void> open(WidgetTester tester, {String? clipboard, String? file}) async {
    files = _FakeFiles(file);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' && clipboard != null ? {'text': clipboard} : null,
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    repo = LyricsRepository(client: MockClient((_) async => http.Response('', 404)));
    handler = _FakeHandler();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        lyricsRepositoryProvider.overrideWithValue(repo),
        filesProvider.overrideWithValue(files),
        audioHandlerProvider.overrideWithValue(handler),
        positionProvider.overrideWith((_) => Stream.value(Duration.zero)),
        mediaItemProvider.overrideWith((_) => Stream.value(const MediaItem(id: 'aaaaaaaaaaa', title: 'Lilakne Lungamu'))),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(onPressed: () => openPasteLyrics(context, _song), child: const Text('buka')),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('buka'));
    await tester.pumpAndSettle();
  }

  testWidgets('takes copied LRC from the clipboard and keeps its timing', (tester) async {
    await open(tester, clipboard: '[00:12.10] Wes tak lilakke lungamu\n[00:15.20] Ora butuh wong sing seneng dolanan ati');
    expect(find.text('Format LRC terdeteksi: waktunya langsung dipakai.'), findsOneWidget);

    await tester.tap(find.text('Simpan'));
    await tester.pumpAndSettle();

    final l = (await repo.lyricsFor(_song))!;
    expect(l.fromUser && l.synced && !l.estimated, isTrue);
    expect(l.lines.first, const LyricLine(Duration(milliseconds: 12100), 'Wes tak lilakke lungamu'));
    expect(find.text('buka'), findsOneWidget); // back on the page it came from
  });

  testWidgets('an LRC file can be opened instead of pasting', (tester) async {
    await open(tester, file: '[00:12.10] Dari file\n[00:15.20] Baris dua');
    await tester.tap(find.byTooltip('Buka file LRC atau teks'));
    await tester.pumpAndSettle();

    expect(find.text('Format LRC terdeteksi: waktunya langsung dipakai.'), findsOneWidget);
    await tester.tap(find.text('Simpan'));
    await tester.pumpAndSettle();
    expect((await repo.lyricsFor(_song))!.lines.first.text, 'Dari file');
  });

  testWidgets('plain text can be saved with automatic timing', (tester) async {
    await open(tester, clipboard: 'Lirik\nWes tak lilakke lungamu\nOra butuh wong sing seneng dolanan ati\nSumber: Musixmatch');
    expect(find.text('2 baris. Pilih cara memberi waktu:'), findsOneWidget);

    await tester.tap(find.text('Waktu otomatis'));
    await tester.pumpAndSettle();

    final l = (await repo.lyricsFor(_song))!;
    expect(l.fromUser && l.estimated, isTrue);
    expect(l.lines.map((e) => e.text), ['Wes tak lilakke lungamu', 'Ora butuh wong sing seneng dolanan ati']);
  });

  testWidgets('nothing to paste: the buttons wait for text', (tester) async {
    await open(tester, clipboard: null);
    final auto = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Waktu otomatis'));
    expect(auto.onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Satu\nDua');
    await tester.pump();
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Waktu otomatis')).onPressed, isNotNull);
  });

  testWidgets('sync by tapping: each tap times the highlighted line, Mundur takes one back', (tester) async {
    await open(tester, clipboard: 'Satu\nDua\nTiga');
    await tester.tap(find.text('Sinkronkan sendiri'));
    await tester.pumpAndSettle();
    expect(find.text('Sinkronkan lirik'), findsOneWidget);

    await tester.tap(find.text('Mulai'));
    await tester.pump();
    expect(handler.seeks, [Duration.zero]);
    expect(handler.played, isTrue);

    Future<void> tapAt(int seconds) async {
      handler.pos = Duration(seconds: seconds);
      await tester.tap(find.text('Baris ini mulai'));
      await tester.pump();
    }

    await tapAt(10);
    await tapAt(15); // too late
    await tester.tap(find.text('Mundur'));
    await tester.pump();
    expect(handler.seeks.last, const Duration(seconds: 12)); // replay from a little before
    await tapAt(14);
    await tapAt(20); // the last line: saved and closed
    await tester.pumpAndSettle();

    final l = (await repo.lyricsFor(_song))!;
    expect(l.fromUser && l.synced && !l.estimated, isTrue);
    expect(l.lines.map((e) => e.time.inMilliseconds), [9800, 13800, 19800]);
    expect(find.text('buka'), findsOneWidget);
  });

  testWidgets('finishing early keeps the taps and estimates the rest', (tester) async {
    await open(tester, clipboard: 'Satu\nDua\nTiga');
    await tester.tap(find.text('Sinkronkan sendiri'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mulai'));
    await tester.pump();
    handler.pos = const Duration(seconds: 10);
    await tester.tap(find.text('Baris ini mulai'));
    await tester.pump();
    await tester.tap(find.text('Selesai'));
    await tester.pumpAndSettle();

    final l = (await repo.lyricsFor(_song))!;
    expect(l.lines.first.time, const Duration(milliseconds: 9800));
    expect(l.lines, hasLength(3));
    expect(l.lines[2].time, greaterThan(l.lines[1].time));
  });
}

class _FakeFiles implements FilePort {
  _FakeFiles(this.content);

  final String? content;

  @override
  Future<Uint8List?> open() async => content == null ? null : Uint8List.fromList(utf8.encode(content!));

  @override
  Future<bool> save(String fileName, String mimeType, List<int> bytes) async => true;
}

class _FakeHandler implements MusicRaAudioHandler {
  Duration pos = Duration.zero;
  final seeks = <Duration>[];
  bool played = false;

  @override
  Duration get position => pos;

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> play() async => played = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
