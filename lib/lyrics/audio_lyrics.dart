import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../data/library_repository.dart';
import '../youtube/models.dart';
import '../youtube/youtube_repository.dart';
import 'lyrics.dart';
import 'lyrics_repository.dart';

/// Speech to text that runs on the phone.
abstract class SpeechRecognizer {
  /// Size of the one-time model download, shown before it starts.
  int get modelBytes;

  /// The model is on the phone.
  Future<bool> isReady();

  /// Downloads the model; [onProgress] gets 0..1.
  Future<void> prepare(void Function(double progress) onProgress);

  /// Recognised speech in a 16 kHz mono WAV file.
  Future<List<TranscriptSegment>> transcribe(String wavPath);
}

/// Turns a song file into what the recogniser reads.
abstract class AudioDecoder {
  /// Decodes [input] (any format Android can play) to 16 kHz mono 16-bit WAV.
  Future<void> toWav16k(String input, String output);
}

/// Android's own decoders (MediaCodec), see `WavDecoder.kt`.
class PlatformAudioDecoder implements AudioDecoder {
  const PlatformAudioDecoder();

  static const _channel = MethodChannel('com.musicra.app/audio');

  @override
  Future<void> toWav16k(String input, String output) =>
      _channel.invokeMethod<void>('toWav16k', {'input': input, 'output': output});
}

enum AudioLyricsStep {
  /// Downloading the speech model (first time only).
  model,

  /// Fetching the song's audio (songs that are not downloaded).
  audio,

  /// Converting the audio for the recogniser.
  decode,

  /// Recognising the singing.
  listen,
}

class AudioLyricsState {
  const AudioLyricsState({this.songId, this.step, this.progress, this.error});

  /// Song being worked on, or last worked on.
  final String? songId;

  /// Current step while working; null when idle.
  final AudioLyricsStep? step;

  /// 0..1 when the step can tell.
  final double? progress;

  /// Why the last attempt failed.
  final String? error;

  bool get busy => step != null;

  bool busyWith(String id) => busy && songId == id;
}

/// Makes timed lyrics for a song from its own audio when no lyrics source
/// has any: fetches the audio, converts it and runs speech recognition, all
/// on the phone. The result is stored as one more lyrics version.
class AudioLyricsController extends StateNotifier<AudioLyricsState> {
  AudioLyricsController({
    required this.recognizer,
    required this.decoder,
    required this.youtube,
    required this.library,
    required this.lyrics,
    required this.workDir,
    this.onDone,
    http.Client? client,
  })  : _http = client ?? http.Client(),
        super(const AudioLyricsState());

  final SpeechRecognizer recognizer;
  final AudioDecoder decoder;
  final YouTubeRepository youtube;
  final LibraryRepository library;
  final LyricsRepository lyrics;
  final Future<Directory> Function() workDir;

  /// Called with the song once its lyrics are stored.
  final void Function(Song song)? onDone;
  final http.Client _http;

  static const source = 'Dari audio (AI)';
  static const _chunk = 2 * 1024 * 1024;

  Future<void> generate(Song song) async {
    if (state.busy) return;
    final dir = Directory('${(await workDir()).path}/transcribe');
    File? fetched;
    File? wav;
    try {
      await dir.create(recursive: true);
      if (!await recognizer.isReady()) {
        _step(song, AudioLyricsStep.model, 0);
        await recognizer.prepare((p) => _step(song, AudioLyricsStep.model, p));
      }

      var input = library.downloadPath(song.id);
      if (input == null || !await File(input).exists()) {
        _step(song, AudioLyricsStep.audio, 0);
        fetched = File('${dir.path}/${song.id}.audio');
        await _fetchAudio(song, fetched);
        input = fetched.path;
      }

      _step(song, AudioLyricsStep.decode, null);
      wav = File('${dir.path}/${song.id}.wav');
      await decoder.toWav16k(input, wav.path);

      _step(song, AudioLyricsStep.listen, null);
      final lines = linesFromTranscript(await recognizer.transcribe(wav.path));
      if (lines.isEmpty) throw const _NoSinging();

      await lyrics.addGenerated(
        song,
        Lyrics(lines: lines, synced: true, source: source, fromAudio: true),
      );
      state = AudioLyricsState(songId: song.id);
      onDone?.call(song);
    } catch (e) {
      state = AudioLyricsState(songId: song.id, error: describe(e));
    } finally {
      for (final f in [fetched, wav]) {
        try {
          await f?.delete();
        } catch (_) {}
      }
    }
  }

  void _step(Song song, AudioLyricsStep step, double? progress) =>
      state = AudioLyricsState(songId: song.id, step: step, progress: progress);

  /// Downloads the song's audio stream in 2 MB ranges (one long request is
  /// throttled), getting a fresh URL if the old one is refused.
  Future<void> _fetchAudio(Song song, File to) async {
    var stream = await youtube.stream(song.id);
    var total = stream.contentLength;
    var written = 0;
    var refreshes = 0;
    final sink = to.openWrite();
    try {
      while (total == null || written < total) {
        final end = total == null ? null : min(written + _chunk, total) - 1;
        final req = http.Request('GET', Uri.parse(stream.url))
          ..headers['User-Agent'] = stream.userAgent
          ..headers['Range'] = 'bytes=$written-${end ?? ''}';
        final res = await _http.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200 && res.statusCode != 206) {
          await res.stream.drain<void>();
          if (++refreshes > 3) throw HttpException('HTTP ${res.statusCode}');
          stream = await youtube.stream(song.id, forceRefresh: true);
          continue;
        }
        if (res.statusCode == 200 && written > 0) {
          await res.stream.drain<void>();
          throw const HttpException('Range not supported');
        }
        total ??= _totalFrom(res.headers['content-range']) ?? (res.statusCode == 200 ? res.contentLength : null);
        await for (final bytes in res.stream.timeout(const Duration(seconds: 30))) {
          sink.add(bytes);
          written += bytes.length;
          if (total != null && total > 0) _step(song, AudioLyricsStep.audio, written / total);
        }
        if (total == null) break;
      }
    } finally {
      await sink.close();
    }
  }

  static int? _totalFrom(String? contentRange) {
    final m = RegExp(r'/(\d+)$').firstMatch(contentRange ?? '');
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// A short explanation for the lyrics screen.
  static String describe(Object e) {
    if (e is _NoSinging) return 'Tidak ada suara nyanyian yang bisa dikenali di lagu ini.';
    if (e is ModelDownloadException) return 'Gagal mengunduh model pengenal suara. Coba lagi.';
    if (e is PlatformException) return 'Audio lagu ini tidak bisa dibaca.';
    final s = e.toString();
    if (e is SocketException || e is TimeoutException || e is http.ClientException || s.contains('SocketException')) {
      return 'Tidak ada koneksi internet.';
    }
    return 'Gagal membuat lirik dari audio.';
  }
}

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);

  final String message;

  @override
  String toString() => 'ModelDownloadException: $message';
}

class _NoSinging implements Exception {
  const _NoSinging();
}
