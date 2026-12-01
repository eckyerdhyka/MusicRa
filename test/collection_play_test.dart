// The big play button on a playlist page.
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicra/data/library_repository.dart';
import 'package:musicra/download/download_manager.dart';
import 'package:musicra/player/audio_handler.dart';
import 'package:musicra/providers.dart';
import 'package:musicra/ui/screens/collection_screen.dart';
import 'package:musicra/youtube/models.dart';
import 'package:musicra/youtube/youtube_repository.dart';
import 'package:rxdart/rxdart.dart';

const _a = Song(id: 'aaaaaaaaaaa', title: 'Lagu A', artist: 'X');
const _b = Song(id: 'bbbbbbbbbbb', title: 'Lagu B', artist: 'X');

void main() {
  late _FakeHandler handler;

  Future<void> pumpPlaylist(WidgetTester tester) async {
    handler = _FakeHandler();
    final lib = _FakeLibrary([_a, _b]);
    final yt = _NoYouTube();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        libraryProvider.overrideWith((_) => lib),
        youtubeProvider.overrideWithValue(yt),
        downloadsProvider.overrideWith((_) => DownloadManager(yt, lib)),
        audioHandlerProvider.overrideWithValue(handler),
        mediaItemProvider.overrideWith((_) => handler.mediaItem),
        playbackStateProvider.overrideWith((_) => handler.playbackState),
      ],
      child: const MaterialApp(home: CollectionScreen(source: LocalPlaylistCollection(1))),
    ));
    await tester.pump();
    await tester.pump();
  }

  Finder playButtonIcon(IconData icon) => find.descendant(
        of: find.byKey(const ValueKey('collection-play')),
        matching: find.byIcon(icon),
      );

  testWidgets('starts the playlist, then shows pause while it plays', (tester) async {
    await pumpPlaylist(tester);
    expect(playButtonIcon(Icons.play_arrow_rounded), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('collection-play')));
    await tester.pump();
    expect(handler.started, ['local:1']);

    handler.playing(true);
    await tester.pump();
    expect(playButtonIcon(Icons.pause_rounded), findsOneWidget);
  });

  testWidgets('while this playlist plays, the button pauses and resumes instead of restarting', (tester) async {
    await pumpPlaylist(tester);
    await tester.tap(find.byKey(const ValueKey('collection-play')));
    await tester.pump();
    handler.playing(true);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('collection-play')));
    await tester.pump();
    expect(handler.paused, 1);
    expect(handler.started, hasLength(1)); // not restarted

    handler.playing(false);
    await tester.pump();
    expect(playButtonIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('collection-play')));
    await tester.pump();
    expect(handler.resumed, 1);
    expect(handler.started, hasLength(1));
  });

  testWidgets('music from somewhere else playing: the button still starts this playlist', (tester) async {
    await pumpPlaylist(tester);
    handler.playFrom('liked');
    handler.playing(true);
    await tester.pump();

    expect(playButtonIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('collection-play')));
    await tester.pump();
    expect(handler.started, ['local:1']);
  });
}

class _FakeHandler implements MusicRaAudioHandler {
  final started = <String?>[];
  int paused = 0;
  int resumed = 0;

  @override
  final BehaviorSubject<String?> sourceKey = BehaviorSubject.seeded(null);

  @override
  final BehaviorSubject<PlaybackState> playbackState = BehaviorSubject.seeded(PlaybackState());

  @override
  final BehaviorSubject<MediaItem?> mediaItem = BehaviorSubject.seeded(null);

  void playFrom(String key) => sourceKey.add(key);

  void playing(bool on) => playbackState.add(playbackState.value.copyWith(playing: on));

  @override
  Future<void> playSongs(List<Song> list, {int index = 0, String? from, String? key, bool shuffle = false}) async {
    started.add(key);
    sourceKey.add(key);
  }

  @override
  Future<void> pause() async => paused++;

  @override
  Future<void> play() async => resumed++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoYouTube implements YouTubeRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLibrary extends ChangeNotifier implements LibraryRepository {
  _FakeLibrary(this.songs);

  final List<Song> songs;

  @override
  Future<List<LocalPlaylist>> playlists() async => [LocalPlaylist(id: 1, name: 'Favorit', songCount: songs.length)];

  @override
  Future<List<Song>> playlistSongs(int id) async => songs;

  @override
  bool isDownloaded(String songId) => false;

  @override
  bool isLiked(String songId) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
