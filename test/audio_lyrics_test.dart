import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/data/library_repository.dart';
import 'package:musicra/lyrics/audio_lyrics.dart';
import 'package:musicra/lyrics/lyrics.dart';
import 'package:musicra/lyrics/lyrics_repository.dart';
import 'package:musicra/youtube/models.dart';
import 'package:musicra/youtube/stream_resolver.dart';
import 'package:musicra/youtube/youtube_repository.dart';

const _streamed = Song(id: 'aaaaaaaaaaa', title: 'Lagu Stream', artist: 'X', durationSec: 200);
const _downloaded = Song(id: 'bbbbbbbbbbb', title: 'Lagu Unduhan', artist: 'X', durationSec: 200);

const _audioSize = 5 * 1024 * 1024 + 123; // three 2 MB ranges

void main() {
  late Directory work;
  late File localFile;
  late _FakeRecognizer recognizer;
  late _FakeDecoder decoder;
  late LyricsRepository lyrics;
  late List<String> ranges;
  late List<String> done;

  AudioLyricsController controller() => AudioLyricsController(
        recognizer: recognizer,
        decoder: decoder,
        youtube: _FakeYouTube(),
        library: _FakeLibrary({_downloaded.id: localFile.path}),
        lyrics: lyrics,
        workDir: () async => work,
        onDone: (s) => done.add(s.id),
        client: MockClient((req) async {
          // A googlevideo-like server that answers byte ranges.
          final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(req.headers['Range'] ?? '')!;
          final from = int.parse(m.group(1)!);
          final to = m.group(2)!.isEmpty ? _audioSize - 1 : int.parse(m.group(2)!);
          ranges.add('$from-$to');
          return http.Response.bytes(Uint8List(to - from + 1), 206,
              headers: {'content-range': 'bytes $from-$to/$_audioSize'});
        }),
      );

  setUp(() async {
    work = await Directory.systemTemp.createTemp('audio_lyrics_test');
    localFile = File('${work.path}/local.m4a')..writeAsBytesSync(Uint8List(1000));
    recognizer = _FakeRecognizer();
    decoder = _FakeDecoder();
    lyrics = LyricsRepository(client: MockClient((_) async => http.Response('', 404)));
    ranges = [];
    done = [];
  });

  tearDown(() => work.delete(recursive: true));

  test('a downloaded song: model fetched once, its file decoded, lyrics stored', () async {
    final c = controller();
    final steps = <AudioLyricsStep?>[];
    c.addListener((s) => steps.add(s.step), fireImmediately: false);

    await c.generate(_downloaded);

    expect(recognizer.prepared, isTrue);
    expect(steps, containsAllInOrder([AudioLyricsStep.model, AudioLyricsStep.decode, AudioLyricsStep.listen, null]));
    expect(steps, isNot(contains(AudioLyricsStep.audio)));
    expect(decoder.inputs.single, localFile.path);
    expect(ranges, isEmpty);

    final l = (await lyrics.lyricsFor(_downloaded))!;
    expect(l.fromAudio, isTrue);
    expect(l.synced, isTrue);
    expect(l.source, AudioLyricsController.source);
    expect(l.lines.first, const LyricLine(Duration(seconds: 12), 'Wes tak lilakke lungamu'));
    expect(done, [_downloaded.id]);
    expect(c.state.busy, isFalse);
    expect(c.state.error, isNull);
    // The WAV made for the recogniser is cleaned up.
    expect(work.listSync(recursive: true).whereType<File>().map((f) => f.uri.pathSegments.last), ['local.m4a']);
  });

  test('a streamed song: its audio is fetched in ranges first', () async {
    recognizer.ready = true;
    await controller().generate(_streamed);

    expect(recognizer.prepared, isFalse);
    expect(ranges, ['0-2097151', '2097152-4194303', '4194304-${_audioSize - 1}']);
    expect(decoder.sizes.single, _audioSize);
    expect((await lyrics.lyricsFor(_streamed))!.fromAudio, isTrue);
    expect(work.listSync(recursive: true).whereType<File>().map((f) => f.uri.pathSegments.last), ['local.m4a']);
  });

  test('says so when no singing is recognised, and stores nothing', () async {
    recognizer
      ..ready = true
      ..segments = const [TranscriptSegment(Duration.zero, Duration(seconds: 30), '[Musik]')];
    final c = controller();
    await c.generate(_downloaded);

    expect(c.state.error, contains('Tidak ada suara nyanyian'));
    expect(await lyrics.optionsFor(_downloaded), isEmpty);
    expect(done, isEmpty);
  });

  test('an audio file Android cannot read is reported', () async {
    recognizer.ready = true;
    decoder.fail = true;
    final c = controller();
    await c.generate(_downloaded);
    expect(c.state.error, 'Audio lagu ini tidak bisa dibaca.');
  });

  test('lyrics made from audio come first, the found ones stay selectable', () async {
    final withLyrics = LyricsRepository(
      client: MockClient((req) async => req.url.path == '/api/get'
          ? http.Response(
              '{"syncedLyrics":"[00:10.00] Dari LRCLIB","plainLyrics":"Dari LRCLIB","instrumental":false}', 200)
          : http.Response('[]', 404)),
    );
    expect((await withLyrics.lyricsFor(_downloaded))!.source, 'LRCLIB');
    lyrics = withLyrics;
    recognizer.ready = true;
    await controller().generate(_downloaded);

    final options = await withLyrics.optionsFor(_downloaded);
    expect(options.map((o) => o.source), [AudioLyricsController.source, 'LRCLIB']);
  });
}

class _FakeRecognizer implements SpeechRecognizer {
  bool ready = false;
  bool prepared = false;
  List<TranscriptSegment> segments = const [
    TranscriptSegment(Duration(seconds: 12), Duration(seconds: 15), 'Wes tak lilakke lungamu'),
    TranscriptSegment(Duration(seconds: 15), Duration(seconds: 18), 'Ora butuh wong sing seneng dolanan ati'),
  ];

  @override
  int get modelBytes => 148000000;

  @override
  Future<bool> isReady() async => ready;

  @override
  Future<void> prepare(void Function(double progress) onProgress) async {
    onProgress(0.5);
    onProgress(1);
    prepared = ready = true;
  }

  @override
  Future<List<TranscriptSegment>> transcribe(String wavPath) async {
    expect(File(wavPath).existsSync(), isTrue);
    return segments;
  }
}

class _FakeDecoder implements AudioDecoder {
  final inputs = <String>[];
  final sizes = <int>[];
  bool fail = false;

  @override
  Future<void> toWav16k(String input, String output) async {
    if (fail) throw PlatformException(code: 'decode', message: 'No audio track');
    inputs.add(input);
    sizes.add(File(input).lengthSync());
    File(output).writeAsBytesSync(Uint8List(44));
  }
}

class _FakeYouTube implements YouTubeRepository {
  @override
  Future<AudioStream> stream(String videoId, {bool forceRefresh = false}) async => AudioStream(
        url: 'https://media.example/$videoId.webm',
        mimeType: 'audio/webm',
        bitrate: 160000,
        userAgent: 'test',
        contentLength: _audioSize,
        expiresAt: DateTime.now().add(const Duration(hours: 6)),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLibrary implements LibraryRepository {
  _FakeLibrary(this.files);

  final Map<String, String> files;

  @override
  String? downloadPath(String songId) => files[songId];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
