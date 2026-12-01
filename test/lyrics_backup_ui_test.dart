import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/core/files.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/providers.dart';
import 'package:musicra/ui/widgets/lyrics_backup.dart';
import 'package:musicra/youtube/models.dart';

const _song = Song(id: 'RVLlq0s0Yp8', title: 'Lilakne Lungamu', artist: 'NDX A.K.A.', durationSec: 231);

void main() {
  late Directory dir;
  late LyricsRepository repo;
  late _FakeFiles files;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lyrics_backup_ui_test');
    repo = LyricsRepository(cacheDir: dir, client: MockClient((_) async => http.Response('', 404)));
    files = _FakeFiles();
  });
  tearDown(() => dir.delete(recursive: true));

  /// Two buttons that call the helpers, like the Koleksi menu does.
  Future<void> pump(WidgetTester tester) => tester.pumpWidget(ProviderScope(
        overrides: [
          lyricsRepositoryProvider.overrideWithValue(repo),
          filesProvider.overrideWithValue(files),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Column(children: [
                TextButton(onPressed: () => exportLyrics(context, ref), child: const Text('ekspor')),
                TextButton(onPressed: () => importLyrics(context, ref), child: const Text('impor')),
              ]),
            ),
          ),
        ),
      ));

  Future<void> tapAndSettle(WidgetTester tester, String label) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('saves your lyrics to a dated JSON file the user picks', (tester) async {
    await tester.runAsync(() => repo.saveOwn(_song, Lyrics.fromUserText('[00:12.00] Wes tak lilakke\n[00:15.00] Ora butuh')));
    await pump(tester);
    await tapAndSettle(tester, 'ekspor');

    expect(files.savedName, matches(RegExp(r'^musicra-lirik-\d{4}-\d{2}-\d{2}\.json$')));
    expect(files.savedMime, 'application/json');
    final json = jsonDecode(utf8.decode(files.savedBytes!)) as Map<String, Object?>;
    expect((json['items'] as List).single, containsPair('title', 'Lilakne Lungamu'));
    expect(find.textContaining('1 lirik dicadangkan'), findsOneWidget);
  });

  testWidgets('says so when there is nothing to back up', (tester) async {
    await pump(tester);
    await tapAndSettle(tester, 'ekspor');
    expect(files.savedName, isNull);
    expect(find.text('Belum ada lirik buatanmu untuk dicadangkan.'), findsOneWidget);
  });

  testWidgets('restores lyrics from a backup file', (tester) async {
    final backup = await tester.runAsync(() async {
      final old = LyricsRepository(
        cacheDir: await Directory(dir.path).createTemp('old'),
        client: MockClient((_) async => http.Response('', 404)),
      );
      await old.saveOwn(_song, Lyrics.fromUserText('[00:12.00] Wes tak lilakke\n[00:15.00] Ora butuh'));
      return old.exportOwn();
    });
    files.toOpen = Uint8List.fromList(utf8.encode(backup!.json));
    await pump(tester);
    await tapAndSettle(tester, 'impor');

    expect(find.text('1 lirik dipulihkan'), findsOneWidget);
    final l = await tester.runAsync(() => repo.lyricsFor(_song));
    expect(l!.fromUser, isTrue);
  });

  testWidgets('a file that is not a backup is refused with a clear message', (tester) async {
    files.toOpen = Uint8List.fromList(utf8.encode('[00:01.00] cuma lrc'));
    await pump(tester);
    await tapAndSettle(tester, 'impor');
    expect(find.text('Bukan file cadangan lirik musicRa.'), findsOneWidget);
  });

  testWidgets('cancelling the file dialog does nothing', (tester) async {
    await pump(tester);
    await tapAndSettle(tester, 'impor');
    expect(find.byType(SnackBar), findsNothing);
  });
}

class _FakeFiles implements FilePort {
  String? savedName;
  String? savedMime;
  List<int>? savedBytes;
  Uint8List? toOpen;

  @override
  Future<bool> save(String fileName, String mimeType, List<int> bytes) async {
    savedName = fileName;
    savedMime = mimeType;
    savedBytes = bytes;
    return true;
  }

  @override
  Future<Uint8List?> open() async => toOpen;
}
