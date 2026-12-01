import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:whisper_kit/whisper_kit.dart';

import 'audio_lyrics.dart';
import 'lyrics.dart';

/// Speech recognition with OpenAI Whisper (whisper.cpp through
/// `whisper_kit`), entirely on the phone. Uses the multilingual "base" model,
/// downloaded once from the whisper.cpp model repository.
///
/// The download is done here rather than by `whisper_kit`, which writes
/// straight to the final file: an interrupted download would then pass for a
/// model and every transcription would fail. Here it goes to a `.part` file,
/// resumes where it stopped, and only a complete file is put in place.
class WhisperRecognizer implements SpeechRecognizer {
  WhisperRecognizer({http.Client? client, Future<Directory> Function()? modelDir})
      : _http = client ?? http.Client(),
        _modelDir = modelDir ?? getApplicationSupportDirectory;

  final http.Client _http;

  /// Where `whisper_kit` looks for the model on Android: the app's support
  /// directory, unless a test says otherwise.
  final Future<Directory> Function() _modelDir;

  static const _model = WhisperModel.base;
  static const _url = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin';

  @override
  int get modelBytes => 147951465;

  Future<File> _modelFile() async => File(_model.getPath((await _modelDir()).path));

  Future<File> _marker() async => File('${(await _modelFile()).path}.ok');

  @override
  Future<bool> isReady() async => await (await _modelFile()).exists() && await (await _marker()).exists();

  @override
  Future<void> prepare(void Function(double progress) onProgress) async {
    final target = await _modelFile();
    final part = File('${target.path}.part');
    var have = await part.exists() ? await part.length() : 0;

    final req = http.Request('GET', Uri.parse(_url));
    if (have > 0) req.headers['Range'] = 'bytes=$have-';
    final res = await _http.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode == 200) {
      have = 0; // the server sent the whole file again
    } else if (res.statusCode != 206) {
      await res.stream.drain<void>();
      throw ModelDownloadException('HTTP ${res.statusCode}');
    }
    final total = have + (res.contentLength ?? (modelBytes - have));

    final sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
    var got = have;
    try {
      await for (final bytes in res.stream.timeout(const Duration(seconds: 60))) {
        sink.add(bytes);
        got += bytes.length;
        onProgress(min(got / total, 1));
      }
    } finally {
      await sink.close();
    }
    if (await part.length() != total) throw const ModelDownloadException('download incomplete');
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
    await (await _marker()).writeAsString('$total');
  }

  @override
  Future<List<TranscriptSegment>> transcribe(String wavPath) async {
    final res = await const Whisper(model: _model).transcribe(
      transcribeRequest: TranscribeRequest(
        audio: wavPath,
        language: 'auto',
        threads: min(max(Platform.numberOfProcessors - 1, 2), 6),
      ),
    );
    return [for (final s in res.segments ?? const []) TranscriptSegment(s.fromTs, s.toTs, s.text)];
  }
}
