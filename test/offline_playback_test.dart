// Playing downloaded songs while offline: whatever happened before, the
// native player must really be playing the downloaded song (the clock moving
// on screen with no sound means it is not).
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:musicra/data/library_repository.dart';
import 'package:musicra/player/audio_handler.dart';
import 'package:musicra/youtube/innertube.dart';
import 'package:musicra/youtube/models.dart';
import 'package:musicra/youtube/stream_resolver.dart';
import 'package:musicra/youtube/youtube_repository.dart';

const _a = Song(id: 'aaaaaaaaaaa', title: 'A', artist: 'X', durationSec: 200);
const _b = Song(id: 'bbbbbbbbbbb', title: 'B', artist: 'X', durationSec: 200);
const _c = Song(id: 'ccccccccccc', title: 'C', artist: 'X', durationSec: 200);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const audioSessionChannel = MethodChannel('com.ryanheise.audio_session');

  late Directory dir;
  late _Native native;
  late _YouTube yt;
  late _Library lib;
  late MusicRaAudioHandler handler;
  late int focusClaims;

  Future<void> settle([int ms = 200]) => Future<void>.delayed(Duration(milliseconds: ms));

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
    dir = await Directory.systemTemp.createTemp('offline_playback_test');
    native = _Native();
    JustAudioPlatform.instance = native;
    yt = _YouTube();
    lib = _Library(dir);
    focusClaims = 0;
    handler = MusicRaAudioHandler(yt, lib, claimAudioFocus: () async => focusClaims++)
      ..autoplay = false
      ..retryDelay = const Duration(milliseconds: 5);
  });
  tearDown(() => dir.delete(recursive: true));

  void goOffline() {
    yt.online = false;
    native.online = false;
  }

  void expectPlayingFile(Song s) {
    final p = native.player;
    expect(p.loaded, 'file:${s.id}', reason: 'the downloaded file should be loaded');
    expect(p.playWhenReady, isTrue, reason: 'the native player should be playing it');
    expect(handler.playbackState.value.playing, isTrue);
  }

  group('a fresh native player per song, for Android car head units', () {
    // On some head units only the first song of a native player is heard:
    // after it, songs play silently (clock moving) until the app is closed,
    // which is the only thing that makes a new player. So each song gets one.
    test('every new song starts on a new native player, the old one released', () async {
      lib.download(_a);
      lib.download(_b);
      await handler.playSongs([_a, _b]);
      await settle();
      final first = native.inits;

      native.player.complete(); // on to B by itself
      await settle();
      expect(native.inits, first + 1);
      expect(native.disposes, greaterThanOrEqualTo(1));
      expectPlayingFile(_b);

      await handler.skipToQueueItem(0); // a song picked from the list
      await settle();
      expect(native.inits, first + 2);
      expectPlayingFile(_a);
    });

    test('the notification keeps showing "playing" while the next song loads', () async {
      lib.download(_a);
      lib.download(_b);
      await handler.playSongs([_a, _b]);
      await settle();
      final seen = <bool>[];
      final sub = handler.playbackState.listen((s) => seen.add(s.playing));
      addTearDown(sub.cancel);

      native.player.complete();
      await settle();
      // A dip to "paused" would let Android stop the music service.
      expect(seen, isNotEmpty);
      expect(seen, everyElement(isTrue));
    });
  });

  group('audio focus, for Android car head units', () {
    // A head unit moves its speakers away when the app's audio output closes
    // between songs and only hands them back to an app that asks again;
    // audio_session asks once and treats later requests as done.
    test('is asked for again for every new song, even while already playing', () async {
      lib.download(_a);
      lib.download(_b);
      await handler.playSongs([_a, _b]);
      await settle();
      expect(focusClaims, 1);

      native.player.complete(); // on to B without a pause
      await settle();
      expect(focusClaims, 2);
      expectPlayingFile(_b);

      await handler.skipToQueueItem(0); // a song picked from the list
      await settle();
      expect(focusClaims, 3);
    });

    test('is asked for again when play is pressed', () async {
      lib.download(_a);
      await handler.playSongs([_a]);
      await settle();
      await handler.pause();
      await settle();
      final before = focusClaims;

      await handler.play();
      await settle();
      expect(focusClaims, before + 1);
    });
  });

  test('a downloaded song after a finished downloaded song plays', () async {
    lib.download(_a);
    lib.download(_b);
    await handler.playSongs([_a, _b]);
    await settle();
    goOffline();

    native.player.complete();
    await settle();
    expectPlayingFile(_b);
  });

  test('skipping to a downloaded song while a streamed one waits for the network', () async {
    lib.download(_b);
    await handler.playSongs([_a, _b]);
    await settle();
    goOffline();
    native.player.dieAt(const Duration(seconds: 30)); // A's stream drops
    await settle(50);

    await handler.skipToNext();
    await settle();
    expectPlayingFile(_b);
  });

  test('after giving up on a streamed song, the next downloaded one plays', () async {
    lib.download(_b);
    await handler.playSongs([_a, _b]);
    await settle();
    goOffline();
    native.player.dieAt(const Duration(seconds: 30));
    await settle(1500); // all retries fail, player paused

    await handler.skipToNext();
    await settle();
    expectPlayingFile(_b);
  });

  test('a streamed song that cannot load offline, then a downloaded one', () async {
    lib.download(_a);
    lib.download(_c);
    yt.cachedOffline.add(_b.id); // B's URL was fetched while online
    await handler.playSongs([_a, _b, _c]);
    await settle();
    goOffline();

    native.player.complete(); // A ends, B (streamed) fails to load
    await settle(50);
    await handler.skipToNext(); // on to C, downloaded
    await settle();
    expectPlayingFile(_c);
  });

  test('starting offline on a streamed song, then skipping to a downloaded one', () async {
    goOffline();
    lib.download(_b);
    await handler.playSongs([_a, _b]);
    await settle(50);

    await handler.skipToNext();
    await settle();
    expectPlayingFile(_b);
  });
}

/// Hands out URLs only online, except songs whose URL was cached earlier.
class _YouTube implements YouTubeRepository {
  bool online = true;
  final cachedOffline = <String>{};

  @override
  final StreamResolver streams = StreamResolver(InnerTube());

  @override
  Future<AudioStream> stream(String videoId, {bool forceRefresh = false}) async {
    if (!online && (forceRefresh || !cachedOffline.contains(videoId))) {
      throw StreamUnavailableException(videoId, 'offline', retryable: true);
    }
    return AudioStream(
      url: 'https://example.com/$videoId.webm',
      mimeType: 'audio/webm',
      bitrate: 160000,
      userAgent: 'test',
      expiresAt: DateTime.now().add(const Duration(hours: 6)),
    );
  }

  @override
  Future<List<Song>> radio(String videoId) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Library implements LibraryRepository {
  _Library(this.dir);

  final Directory dir;
  final _files = <String, String>{};

  void download(Song s) {
    final f = File('${dir.path}/${s.id}.webm')..writeAsBytesSync([1, 2, 3]);
    _files[s.id] = f.path;
  }

  @override
  String? downloadPath(String songId) => _files[songId];

  @override
  bool isDownloaded(String songId) => _files.containsKey(songId);

  @override
  Future<void> recordPlay(Song song) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Native extends JustAudioPlatform {
  _Player? _player;
  bool _online = true;

  _Player get player => _player!;

  set online(bool value) {
    _online = value;
    _player?.online = value;
  }

  int inits = 0;
  int disposes = 0;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    // A new native player per activation, like just_audio on Android.
    inits++;
    return _player = _Player(request.id)..online = _online;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
    disposes++;
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();
}

/// ExoPlayer as just_audio drives it: play/pause set playWhenReady, which a
/// new load keeps; a stream that cannot be reached fails to load; a native
/// error leaves the last reported state as it was.
class _Player extends AudioPlayerPlatform {
  _Player(super.id);

  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();
  bool online = true;
  bool playWhenReady = false;
  String? loaded;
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

  void complete() {
    _position = const Duration(seconds: 200);
    _state = ProcessingStateMessage.completed;
    _emit();
  }

  void dieAt(Duration at) {
    _position = at;
    _state = ProcessingStateMessage.buffering;
    _emit();
    _events.addError(PlatformException(code: '0', message: 'Source error'));
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final uri = (request.audioSourceMessage as UriAudioSourceMessage).uri;
    _state = ProcessingStateMessage.loading;
    _emit();
    if (uri.startsWith('http') && !online) {
      loaded = null;
      _events.addError(PlatformException(code: '0', message: 'Unable to connect'));
      throw PlatformException(code: '0', message: 'Unable to connect');
    }
    final name = Uri.parse(uri).pathSegments.last.split('.').first;
    loaded = uri.startsWith('file') ? 'file:$name' : 'http:$name';
    _position = request.initialPosition ?? Duration.zero;
    _state = ProcessingStateMessage.ready;
    _emit();
    return LoadResponse(duration: const Duration(seconds: 200));
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    playWhenReady = true;
    _data.add(PlayerDataMessage(playing: true));
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    playWhenReady = false;
    _data.add(PlayerDataMessage(playing: false));
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async => SeekResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async => SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async => SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async => SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async => SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async => SetShuffleModeResponse();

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
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(SetPreferredPeakBitRateRequest request) async =>
      SetPreferredPeakBitRateResponse();

  @override
  Future<SetAllowsExternalPlaybackResponse> setAllowsExternalPlayback(
          SetAllowsExternalPlaybackRequest request) async =>
      SetAllowsExternalPlaybackResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async => DisposeResponse();
}
