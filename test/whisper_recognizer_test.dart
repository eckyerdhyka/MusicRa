import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicra/lyrics/audio_lyrics.dart';
import 'package:musicra/lyrics/whisper_recognizer.dart';

void main() {
  late Directory dir;
  final model = List<int>.generate(1000, (i) => i % 251);

  File modelFile() => File('${dir.path}/ggml-base.bin');
  File partFile() => File('${dir.path}/ggml-base.bin.part');

  setUp(() async => dir = await Directory.systemTemp.createTemp('whisper_test'));
  tearDown(() => dir.delete(recursive: true));

  WhisperRecognizer recognizer(Future<http.StreamedResponse> Function(http.BaseRequest) serve) =>
      WhisperRecognizer(client: MockClient.streaming((req, _) => serve(req)), modelDir: () async => dir);

  /// Serves [model], honouring Range unless [ignoreRange], and stops after
  /// [cutAt] bytes like a dropped connection.
  Future<http.StreamedResponse> Function(http.BaseRequest) server({bool ignoreRange = false, int? cutAt, List<String>? ranges}) =>
      (req) async {
        final range = req.headers['Range'];
        ranges?.add(range ?? '');
        var from = 0;
        if (range != null && !ignoreRange) from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        final body = model.sublist(from, cutAt ?? model.length);
        return http.StreamedResponse(
          Stream.value(body),
          from > 0 ? 206 : 200,
          contentLength: model.length - from,
        );
      };

  test('not ready until a complete model is in place', () async {
    final r = recognizer(server());
    expect(await r.isReady(), isFalse);
    final progress = <double>[];
    await r.prepare(progress.add);

    expect(await r.isReady(), isTrue);
    expect(modelFile().readAsBytesSync(), model);
    expect(partFile().existsSync(), isFalse);
    expect(progress.last, 1.0);
  });

  test('a dropped download leaves no model, and the next try resumes', () async {
    await expectLater(recognizer(server(cutAt: 400)).prepare((_) {}), throwsA(isA<ModelDownloadException>()));
    expect(modelFile().existsSync(), isFalse);
    expect(partFile().lengthSync(), 400);

    final ranges = <String>[];
    final r = recognizer(server(ranges: ranges));
    await r.prepare((_) {});
    expect(ranges, ['bytes=400-']);
    expect(modelFile().readAsBytesSync(), model);
    expect(await r.isReady(), isTrue);
  });

  test('a server that ignores the range sends it all again, and that is used', () async {
    partFile().writeAsBytesSync(List.filled(300, 7));
    await recognizer(server(ignoreRange: true)).prepare((_) {});
    expect(modelFile().readAsBytesSync(), model);
  });

  test('a model file without the completion marker is not trusted', () async {
    modelFile().writeAsBytesSync(model.sublist(0, 10)); // e.g. left by an earlier broken download
    expect(await recognizer(server()).isReady(), isFalse);
  });
}
