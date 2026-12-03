import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../lyrics/audio_lyrics.dart';
import '../../lyrics/lyrics.dart';
import '../../providers.dart';
import '../../youtube/models.dart';
import '../layout.dart';
import '../widgets/states.dart';
import 'paste_lyrics_screen.dart';

void openLyrics(BuildContext context) {
  Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 320),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, __, ___) => const LyricsScreen(),
    transitionsBuilder: (_, anim, __, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(
          CurvedAnimation(parent: anim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic)),
      child: child,
    ),
  ));
}

/// Full-screen lyrics of the song that is playing. Synced lyrics follow the
/// music and a tap on a line jumps there; unsynced ones are shown as text.
class LyricsScreen extends ConsumerWidget {
  const LyricsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = ref.watch(mediaItemProvider).valueOrNull;
    if (item == null) return const Scaffold(body: SizedBox.shrink());
    final current = ref.read(audioHandlerProvider).currentSong;
    var song = current != null && current.id == item.id
        ? current
        : Song(id: item.id, title: item.title, artist: item.artist ?? '', album: item.album);
    if (song.durationSec == null && item.duration != null) {
      song = song.copyWith(durationSec: item.duration!.inSeconds);
    }
    final artSrc = item.artUri == null
        ? null
        : (item.artUri!.isScheme('file') ? item.artUri!.toFilePath() : item.artUri.toString());
    final tint = artSrc == null ? null : ref.watch(paletteProvider(artSrc)).valueOrNull;
    final bg = Color.lerp(tint ?? AppColors.primaryDeep, Colors.black, 0.1)!;
    final t = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
                    tooltip: 'Tutup',
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                        Text(item.artist ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodyMedium?.copyWith(color: Colors.white70)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (isTablet(context)) ...[
              // Tablets: a readable column, controls of a comfortable width.
              Expanded(child: MaxWidth(maxWidth: 820, child: _LyricsBody(key: ValueKey(song.id), song: song))),
              MaxWidth(maxWidth: 720, child: _Controls(duration: item.duration)),
            ] else ...[
              Expanded(child: _LyricsBody(key: ValueKey(song.id), song: song)),
              _Controls(duration: item.duration),
            ],
          ],
        ),
      ),
    );
  }
}

class _LyricsBody extends ConsumerStatefulWidget {
  const _LyricsBody({super.key, required this.song});

  final Song song;

  @override
  ConsumerState<_LyricsBody> createState() => _LyricsBodyState();
}

class _LyricsBodyState extends ConsumerState<_LyricsBody> {
  /// Keys of the rendered lines, to scroll the sung one into view.
  List<GlobalKey> _keys = const [];
  int _active = -1;

  /// Which of the versions found is shown (sources can differ in timing).
  int _choice = 0;
  Lyrics? _shown;

  Lyrics? _current(List<Lyrics>? options) =>
      options == null || options.isEmpty ? null : options[_choice.clamp(0, options.length - 1)];

  /// Auto-scroll pauses for a moment while the user reads ahead or back.
  DateTime _userScrolledAt = DateTime(0);

  /// Sung lines light up slightly early, like reading along.
  static const _lead = Duration(milliseconds: 250);

  /// Where the sung line sits, as a fraction of the lyrics area from the top.
  /// Lines come up from below and leave above it, like Spotify.
  static const anchor = 0.32;

  void _follow({bool jump = false}) {
    if (!jump && DateTime.now().difference(_userScrolledAt) < const Duration(seconds: 3)) return;
    final i = _active < 0 ? 0 : _active;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || i >= _keys.length) return;
      final ctx = _keys[i].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: anchor,
        duration: jump ? Duration.zero : const Duration(milliseconds: 600),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _seekTo(LyricLine line) {
    final handler = ref.read(audioHandlerProvider);
    handler.seek(line.time);
    if (!handler.playbackState.value.playing) handler.play();
    _userScrolledAt = DateTime(0);
  }

  /// Lyrics from the song's own audio: asks before the one-time model
  /// download, then runs in the background (see [AudioLyricsController]).
  Future<void> _makeFromAudio() async {
    final making = ref.read(audioLyricsProvider);
    if (making.busy && making.songId != widget.song.id) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Masih membuat lirik untuk lagu lain, tunggu sebentar.')));
      return;
    }
    final recognizer = ref.read(speechRecognizerProvider);
    if (!await recognizer.isReady()) {
      if (!mounted) return;
      final mb = (recognizer.modelBytes / (1024 * 1024)).round();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Buat lirik dari audio?'),
          content: Text('Lirik dikenali langsung dari suara lagu, di HP ini. Pertama kali perlu mengunduh '
              'model pengenal suara ±$mb MB (sekali saja, sebaiknya lewat Wi-Fi).\n\n'
              'Prosesnya sekitar 1–3 menit per lagu, dan beberapa kata bisa salah, terutama untuk '
              'lagu berbahasa daerah.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Unduh dan buat')),
          ],
        ),
      );
      if (ok != true) return;
    }
    unawaited(ref.read(audioLyricsProvider.notifier).generate(widget.song));
  }

  /// Lyrics the user copied from elsewhere, timed automatically or by tapping.
  Future<void> _paste() async {
    final saved = await openPasteLyrics(context, widget.song);
    if (saved != true || !mounted) return;
    ref.invalidate(lyricsProvider(widget.song));
    setState(() {
      _choice = 0;
      _shown = null;
    });
  }

  /// Deletes lyrics made on the phone (a wrong paste, a poor recognition);
  /// the versions found by the sources stay.
  Future<void> _delete(Lyrics l) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus lirik ini?'),
        content: Text('${l.fromAudio ? 'Lirik yang dibuat dari audio' : 'Lirik yang kamu tempel atau sinkronkan'} '
            'untuk lagu ini dihapus dari HP. Lirik dari sumber lain tetap ada.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(lyricsRepositoryProvider).deleteOwn(widget.song, l);
    if (!mounted) return;
    ref.invalidate(lyricsProvider(widget.song));
    setState(() {
      _choice = 0;
      _shown = null;
    });
    messenger.showSnackBar(const SnackBar(content: Text('Lirik dihapus')));
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = ref.watch(lyricsProvider(widget.song));
    final making = ref.watch(audioLyricsProvider);

    // Show the lyrics just made from the audio.
    ref.listen<AudioLyricsState>(audioLyricsProvider, (prev, next) {
      if ((prev?.busyWith(widget.song.id) ?? false) && !next.busy && next.error == null) {
        setState(() {
          _choice = 0;
          _shown = null;
        });
      }
    });

    if (making.busyWith(widget.song.id)) return _MakingView(state: making);
    final failed = making.songId == widget.song.id && !making.busy ? making.error : null;

    ref.listen<AsyncValue<Duration>>(positionProvider, (_, next) {
      final l = _current(ref.read(lyricsProvider(widget.song)).valueOrNull);
      final pos = next.valueOrNull;
      if (l == null || !l.synced || pos == null) return;
      final i = l.lineAt(pos + _lead);
      if (i != _active) {
        setState(() => _active = i);
        _follow();
      }
    });

    return lyrics.when(
      loading: () => const _Message(icon: Icons.lyrics_outlined, title: 'Mencari lirik…', loading: true),
      error: (e, _) => Center(
        child: ErrorView(error: e, onRetry: () => ref.invalidate(lyricsProvider(widget.song))),
      ),
      data: (options) {
        final l = _current(options);
        if (l == null) {
          return _Message(
            icon: Icons.lyrics_outlined,
            title: 'Lirik belum tersedia',
            message: failed ?? 'Belum ada lirik untuk lagu ini di semua sumber.',
            action: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: _makeFromAudio,
                  icon: const Icon(Icons.graphic_eq_rounded),
                  label: Text(failed == null ? 'Buat lirik dari audio' : 'Coba lagi'),
                ),
                OutlinedButton.icon(
                  onPressed: _paste,
                  icon: const Icon(Icons.content_paste_rounded),
                  label: const Text('Tempel lirik'),
                ),
              ],
            ),
          );
        }
        if (l.instrumental) {
          return const _Message(icon: Icons.music_note_rounded, title: 'Lagu instrumental');
        }
        if (!identical(l, _shown)) {
          _shown = l;
          _keys = List.generate(l.lines.length, (_) => GlobalKey());
          _active = l.synced ? l.lineAt(ref.read(audioHandlerProvider).position + _lead) : -1;
          _follow(jump: true);
        }
        return _buildLines(l, options);
      },
    );
  }

  /// "Lirik dari …": switch between the versions found, or make one from
  /// the song's audio.
  Widget _sourcePicker(Lyrics l, List<Lyrics> options) {
    final t = Theme.of(context).textTheme;
    const fromAudio = -1;
    const paste = -2;
    const delete = -3;
    return PopupMenuButton<int>(
      tooltip: 'Pilih sumber lirik',
      color: AppColors.surfaceHigher,
      initialValue: _choice,
      onSelected: (i) => switch (i) {
        fromAudio => _makeFromAudio(),
        paste => _paste(),
        delete => _delete(l),
        _ => setState(() => _choice = i),
      },
      itemBuilder: (_) => [
        for (var i = 0; i < options.length; i++) PopupMenuItem(value: i, child: Text(options[i].source)),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: paste,
          child: Row(children: [
            Icon(Icons.content_paste_rounded, size: 20),
            SizedBox(width: 10),
            Flexible(child: Text('Tempel lirik', overflow: TextOverflow.ellipsis)),
          ]),
        ),
        const PopupMenuItem(
          value: fromAudio,
          child: Row(children: [
            Icon(Icons.graphic_eq_rounded, size: 20),
            SizedBox(width: 10),
            Flexible(child: Text('Buat lirik dari audio', overflow: TextOverflow.ellipsis)),
          ]),
        ),
        // Only versions made on the phone; found ones would just come back.
        if (l.fromUser || l.fromAudio)
          const PopupMenuItem(
            value: delete,
            child: Row(children: [
              Icon(Icons.delete_outline_rounded, size: 20),
              SizedBox(width: 10),
              Flexible(child: Text('Hapus lirik ini', overflow: TextOverflow.ellipsis)),
            ]),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Text('Lirik dari ${l.source}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(color: Colors.white70)),
          ),
          if (options.length > 1) ...[
            const SizedBox(width: 6),
            Text('· ${options.length} sumber', style: t.bodySmall?.copyWith(color: Colors.white54)),
          ],
          const Icon(Icons.arrow_drop_down_rounded, color: Colors.white70),
        ]),
      ),
    );
  }

  Widget _buildLines(Lyrics l, List<Lyrics> options) {
    final t = Theme.of(context).textTheme;
    final tablet = isTablet(context);
    final base =
        t.headlineSmall?.copyWith(fontSize: tablet ? 32 : 24, fontWeight: FontWeight.w800, height: 1.3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sourcePicker(l, options),
              if (!l.synced || l.estimated || l.fromAudio)
                Text(
                    l.fromAudio
                        ? 'Dibuat otomatis dari suara lagu, beberapa kata bisa salah.'
                        : l.fromUser && l.estimated
                            ? 'Waktunya diperkirakan. Agar pas, buka Tempel lirik lalu Sinkronkan sendiri.'
                            : l.estimated
                            ? 'Waktu lirik diperkirakan, sumbernya tidak punya versi tersinkron.'
                            : 'Lirik ini tidak mengikuti waktu lagu.',
                    style: t.bodySmall?.copyWith(color: Colors.white60)),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => ShaderMask(
              // Lines fade in at the bottom edge and out at the top.
              shaderCallback: (rect) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
                stops: [0, 0.08, 0.86, 1],
              ).createShader(rect),
              blendMode: BlendMode.dstIn,
              child: NotificationListener<UserScrollNotification>(
                // Only drags send these (not our own ensureVisible), including
                // the final idle one, so the pause counts from when the finger
                // lifts.
                onNotification: (_) {
                  _userScrolledAt = DateTime.now();
                  return false;
                },
                child: SingleChildScrollView(
                  // Synced lyrics start at the anchor and rise from there; room
                  // below lets the last line reach it too.
                  padding: l.synced
                      ? EdgeInsets.fromLTRB(24, box.maxHeight * anchor, 24, box.maxHeight * (1 - anchor))
                      : const EdgeInsets.fromLTRB(24, 16, 24, 48),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _lineWidgets(l, base),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _lineWidgets(Lyrics l, TextStyle? base) {
    return [
      for (var i = 0; i < l.lines.length; i++)
        l.synced
            ? GestureDetector(
                key: _keys[i],
                behavior: HitTestBehavior.opaque,
                onTap: () => _seekTo(l.lines[i]),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 260),
                    style: base!.copyWith(
                      color: i == _active
                          ? Colors.white
                          : (i < _active ? Colors.white.withOpacity(0.7) : Colors.white.withOpacity(0.35)),
                    ),
                    child: Text(l.lines[i].isGap ? '♪' : l.lines[i].text),
                  ),
                ),
              )
            : Padding(
                key: _keys[i],
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(l.lines[i].text,
                    style: base?.copyWith(
                        fontSize: isTablet(context) ? 26 : 20, color: Colors.white.withOpacity(0.9))),
              ),
    ];
  }
}

/// Progress of making lyrics from the song's audio.
class _MakingView extends StatelessWidget {
  const _MakingView({required this.state});

  final AudioLyricsState state;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = state.progress;
    final (title, detail) = switch (state.step) {
      AudioLyricsStep.model => ('Mengunduh model pengenal suara…', 'Hanya sekali, untuk lagu-lagu berikutnya tidak perlu lagi.'),
      AudioLyricsStep.audio => ('Mengambil audio lagu…', null),
      AudioLyricsStep.decode => ('Menyiapkan audio…', null),
      _ => ('Mendengarkan lagu…', 'Biasanya 1–3 menit.'),
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.graphic_eq_rounded, size: 52, color: Colors.white70),
            const SizedBox(height: 16),
            Text(title, style: t.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: p,
                minHeight: 4,
                backgroundColor: Colors.white24,
                color: Colors.white,
              ),
            ),
            if (p != null) ...[
              const SizedBox(height: 6),
              Text('${(p * 100).round()}%', style: t.bodySmall?.copyWith(color: Colors.white70)),
            ],
            const SizedBox(height: 10),
            Text(
              [if (detail != null) detail, 'Halaman ini boleh ditutup, liriknya tetap tersimpan.'].join(' '),
              style: t.bodySmall?.copyWith(color: Colors.white60),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.title, this.message, this.loading = false, this.action});

  final IconData icon;
  final String title;
  final String? message;
  final bool loading;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            loading
                ? const SizedBox(
                    width: 36,
                    height: 36,
                    child: CircularProgressIndicator(strokeWidth: 2.6, color: Colors.white))
                : Icon(icon, size: 52, color: Colors.white54),
            const SizedBox(height: 16),
            Text(title, style: t.titleMedium, textAlign: TextAlign.center),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(message!,
                  style: t.bodyMedium?.copyWith(color: Colors.white70), textAlign: TextAlign.center),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// Progress and play/pause, so the lyrics page works on its own.
class _Controls extends ConsumerWidget {
  const _Controls({this.duration});

  final Duration? duration;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(positionProvider).valueOrNull ?? Duration.zero;
    final playing = ref.watch(playbackStateProvider.select((s) => s.valueOrNull?.playing ?? false));
    final handler = ref.read(audioHandlerProvider);
    final total = duration ?? Duration.zero;
    final value =
        total.inMilliseconds <= 0 ? 0.0 : (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: value,
              minHeight: 3,
              backgroundColor: Colors.white24,
              color: Colors.white,
            ),
          ),
          Row(
            children: [
              Text(formatDuration(pos), style: small),
              const Spacer(),
              IconButton(
                iconSize: 44,
                tooltip: playing ? 'Jeda' : 'Putar',
                icon: Icon(playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded),
                onPressed: playing ? handler.pause : handler.play,
              ),
              const Spacer(),
              Text(total.inMilliseconds <= 0 ? '--:--' : formatDuration(total), style: small),
            ],
          ),
        ],
      ),
    );
  }
}
