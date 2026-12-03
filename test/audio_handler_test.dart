// Playback recovery when a stream dies mid-song. Runs MusicRaAudioHandler
// against a fake just_audio platform so a native player error can be fired
// on demand.
import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:musicra/data/library_repository.dart';
import 'package:musicra/player/audio_handler.dart';
import 'package:musicra/youtube/innertube.dart';
import 'package:musicra/youtube/models.dart';
import 'package:musicra/youtube/stream_resolver.dart';
import 'package:musicra/youtube/youtube_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const audioSessionChannel = MethodChannel('com.ryanheise.audio_session');

  late _FakePlatform platform;
  late _FakeYouTube yt;
  late MusicRaAudioHandler handler;

  const a = Song(id: 'aaaaaaaaaaa', title: 'Lagu A', artist: 'X', durationSec: 200);
  const b = Song(id: 'bbbbbbbbbbb', title: 'Lagu B', artist: 'X', durationSec: 200);
  const c = Song(id: 'ccccccccccc', title: 'Lagu C', artist: 'X', durationSec: 200);

  Future<void> settle([int ms = 150]) => Future<void>.delayed(Duration(milliseconds: ms));

  late List<String> messages;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
    platform = _FakePlatform();
    JustAudioPlatform.instance = platform;
    yt = _FakeYouTube();
    handler = MusicRaAudioHandler(yt, _FakeLibrary())
      ..autoplay = false
      ..retryDelay = const Duration(milliseconds: 5);
    messages = [];
    handler.messages.listen(messages.add);
    await handler.playSongs([a, b, c]);
    await settle();
  });

  test('buffers the whole song ahead, so the network is not needed mid-song', () {
    // Stream URLs are tied to the phone's IP. On mobile data in a moving car
    // the IP changes, and with just_audio's default 50 s buffer the next read
    // of the song was refused and playback stopped.
    final load = platform.initRequest!.audioLoadConfiguration!.androidLoadControl!;
    expect(load.minBufferDuration, greaterThanOrEqualTo(const Duration(minutes: 10)));
    expect(load.maxBufferDuration, greaterThanOrEqualTo(load.minBufferDuration));
    expect(load.prioritizeTimeOverSizeThresholds, isTrue);
    expect(load.backBufferDuration, greaterThanOrEqualTo(const Duration(minutes: 10)));
  });

  test('waits out a longer outage and carries on by itself', () async {
    yt.online = false;
    platform.player.dieAt(const Duration(seconds: 42));
    await settle(250);

    // Still trying, well past a handful of quick attempts.
    expect(yt.failedResolves, greaterThan(3));
    expect(handler.playbackState.value.processingState, AudioProcessingState.loading);
    expect(messages.where((m) => m.contains('Ketuk putar')), isEmpty);

    yt.online = true;
    await settle(400);
    expect(handler.currentIndex, 0);
    expect(platform.loads.last.songId, a.id);
    expect(platform.loads.last.position, const Duration(seconds: 42));
    expect(handler.playbackState.value.playing, isTrue);
  });

  test('a stale URL for the next song is refreshed instead of skipping the song', () async {
    // Prefetched before the IP changed: the old URL is now refused.
    yt.stale.add(b.id);
    await handler.skipToNext();
    await settle();

    expect(handler.currentIndex, 1);
    expect(platform.loads.last.songId, b.id);
    expect(messages, isEmpty);
  });

  test('a song that cannot start while offline is retried, not skipped', () async {
    yt.online = false;
    unawaited(handler.skipToNext());
    await settle(100);
    expect(handler.currentIndex, 1);

    yt.online = true;
    await settle(400);
    expect(handler.currentIndex, 1);
    expect(platform.loads.last.songId, b.id);
    expect(handler.playbackState.value.playing, isTrue);
    expect(messages.where((m) => m.contains('Tidak bisa memutar')), isEmpty);
  });

  test('a song YouTube refuses to play is still skipped', () async {
    yt.unplayable.add(b.id);
    await handler.skipToNext();
    await settle();

    expect(handler.currentIndex, 2);
    expect(platform.loads.last.songId, c.id);
  });

  test('resumes the same song from where the stream died', () async {
    expect(platform.loads.map((l) => l.songId), [a.id]);

    platform.player.dieAt(const Duration(seconds: 42));
    await settle(300);

    expect(handler.currentIndex, 0);
    final resume = platform.loads.last;
    expect(resume.songId, a.id);
    expect(resume.position, const Duration(seconds: 42));
    expect(handler.playbackState.value.playing, isTrue);
  });

  test('when resuming keeps failing it pauses, and play starts the song again', () async {
    yt.online = false;
    platform.player.dieAt(const Duration(seconds: 42));
    await settle(1500);

    // Gave up without skipping through the queue, on a play button.
    expect(handler.currentIndex, 0);
    final state = handler.playbackState.value;
    expect(state.playing, isFalse);
    expect(state.processingState, AudioProcessingState.ready);
    expect(messages.last, contains('Ketuk putar'));

    yt.online = true;
    final loadsBefore = platform.loads.length;
    await handler.play();
    await settle();

    expect(platform.loads.length, loadsBefore + 1);
    expect(platform.loads.last.songId, a.id);
    expect(platform.loads.last.position, const Duration(seconds: 42));
    expect(handler.currentIndex, 0);
    expect(handler.playbackState.value.playing, isTrue);
  });

  test('a failure while paused waits for play instead of resuming on its own', () async {
    await handler.pause();
    await settle();
    final loadsBefore = platform.loads.length;

    platform.player.dieAt(const Duration(seconds: 10));
    await settle(300);
    expect(platform.loads.length, loadsBefore);
    expect(handler.playbackState.value.playing, isFalse);

    await handler.play();
    await settle();
    expect(platform.loads.length, loadsBefore + 1);
    expect(platform.loads.last.position, const Duration(seconds: 10));
  });
}

class _FakeYouTube implements YouTubeRepository {
  bool online = true;
  int failedResolves = 0;

  /// Songs whose cached URL no longer works (handed out until refreshed).
  final stale = <String>{};

  /// Songs YouTube itself refuses to play.
  final unplayable = <String>{};

  @override
  final StreamResolver streams = StreamResolver(InnerTube());

  @override
  Future<AudioStream> stream(String videoId, {bool forceRefresh = false}) async {
    if (unplayable.contains(videoId)) throw StreamUnavailableException(videoId, 'Video tidak tersedia');
    if (!online) {
      failedResolves++;
      throw StreamUnavailableException(videoId, 'offline', retryable: true);
    }
    final isStale = stale.contains(videoId) && !forceRefresh;
    if (forceRefresh) stale.remove(videoId);
    return AudioStream(
      url: 'https://example.com/$videoId.m4a${isStale ? '?stale=1' : ''}',
      mimeType: 'audio/mp4',
      bitrate: 128000,
      userAgent: 'test',
      expiresAt: DateTime.now().add(const Duration(hours: 6)),
    );
  }

  @override
  Future<List<Song>> radio(String videoId) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLibrary implements LibraryRepository {
  @override
  String? downloadPath(String songId) => null;

  @override
  bool isDownloaded(String songId) => false;

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlatform extends JustAudioPlatform {
  late _FakePlayer player;

  /// Every load, across the native players (each song gets a new one).
  final loads = <_Load>[];
  InitRequest? initRequest;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    initRequest = request;
    return player = _FakePlayer(request.id, loads);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async =>
      DisposePlayerResponse();

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();
}

typedef _Load = ({String songId, Duration position});

/// Mimics just_audio's Android side: a native error is sent as a stream error
/// and the last processing state (buffering) is left as it was.
class _FakePlayer extends AudioPlayerPlatform {
  _FakePlayer(super.id, this.loads);

  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();
  final List<_Load> loads;
  var _state = ProcessingStateMessage.idle;
  var _position = Duration.zero;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  void _emit() => _events.add(PlaybackEventMessage(
        processingState: _state,
        updateTime: DateTime.now(),
        updatePosition: _position,
        bufferedPosition: _position,
        duration: const Duration(seconds: 200),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ));

  /// The stream is cut at [at]: ExoPlayer buffers, gives up, reports an error.
  void dieAt(Duration at) {
    _position = at;
    _state = ProcessingStateMessage.buffering;
    _emit();
    _events.addError(PlatformException(code: '0', message: 'Source error'));
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final uri = (request.audioSourceMessage as UriAudioSourceMessage).uri;
    // An URL issued for the phone's previous IP address.
    if (uri.contains('stale=1')) throw PlatformException(code: '403', message: 'Response code: 403');
    loads.add((
      songId: Uri.parse(uri).pathSegments.last.split('.').first,
      position: request.initialPosition ?? Duration.zero,
    ));
    _position = request.initialPosition ?? Duration.zero;
    _state = ProcessingStateMessage.ready;
    _emit();
    return LoadResponse(duration: const Duration(seconds: 200));
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _data.add(PlayerDataMessage(playing: true));
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _data.add(PlayerDataMessage(playing: false));
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _position = request.position ?? Duration.zero;
    _emit();
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async => SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async => SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async =>
      SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async => SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async =>
      SetShuffleModeResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse> setAutomaticallyWaitsToMinimizeStalling(
          SetAutomaticallyWaitsToMinimizeStallingRequest request) async =>
      SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
      setCanUseNetworkResourcesForLiveStreamingWhilePaused(
              SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request) async =>
          SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(
          SetPreferredPeakBitRateRequest request) async =>
      SetPreferredPeakBitRateResponse();

  @override
  Future<SetAllowsExternalPlaybackResponse> setAllowsExternalPlayback(
          SetAllowsExternalPlaybackRequest request) async =>
      SetAllowsExternalPlaybackResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async => DisposeResponse();
}
