import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../lyrics/lyrics.dart';
import '../../providers.dart';
import '../../youtube/models.dart';

/// Opens the paste screen; true once the user's lyrics were saved.
Future<bool?> openPasteLyrics(BuildContext context, Song song) => Navigator.of(context, rootNavigator: true)
    .push<bool>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => PasteLyricsScreen(song: song)));

/// Lyrics the user copied from anywhere (a search result, a lyrics site).
/// LRC with timestamps is used as it is; plain text gets an estimated timing
/// or is synced by tapping along ([SyncLyricsScreen]).
class PasteLyricsScreen extends ConsumerStatefulWidget {
  const PasteLyricsScreen({super.key, required this.song});

  final Song song;

  @override
  ConsumerState<PasteLyricsScreen> createState() => _PasteLyricsScreenState();
}

class _PasteLyricsScreenState extends ConsumerState<PasteLyricsScreen> {
  final _text = TextEditingController();

  @override
  void initState() {
    super.initState();
    _pasteFromClipboard(auto: true);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// Fills the box from the clipboard; on opening only when it holds
  /// something that looks like lyrics (several lines).
  Future<void> _pasteFromClipboard({bool auto = false}) async {
    String text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    } catch (_) {
      text = ''; // some phones refuse clipboard access
    }
    if (!mounted) return;
    if (text.isEmpty || (auto && !text.contains('\n'))) {
      if (!auto) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Clipboard kosong. Salin liriknya dulu.')));
      }
      return;
    }
    setState(() => _text.text = text);
  }

  /// Loads an .lrc or .txt file into the box.
  Future<void> _openFile() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = await ref.read(filesProvider).open();
      if (bytes == null || !mounted) return;
      setState(() => _text.text = utf8.decode(bytes, allowMalformed: true).trim());
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('Gagal membuka file.')));
    }
  }

  bool get _isLrc => looksLikeLrc(_text.text);

  List<String> get _lines => cleanPastedLyrics(_text.text).where((l) => l.isNotEmpty).toList();

  Duration? get _length => widget.song.durationSec == null ? null : Duration(seconds: widget.song.durationSec!);

  Future<void> _saveWithAutoTiming() async {
    await ref.read(lyricsRepositoryProvider).saveOwn(widget.song, Lyrics.fromUserText(_text.text, length: _length));
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _syncByTapping() async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => SyncLyricsScreen(song: widget.song, lines: _lines)),
    );
    if (saved == true && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lines = _lines;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tempel lirik'),
        actions: [
          IconButton(
            tooltip: 'Buka file LRC atau teks',
            onPressed: _openFile,
            icon: const Icon(Icons.folder_open_rounded),
          ),
          TextButton.icon(
            onPressed: () => _pasteFromClipboard(),
            icon: const Icon(Icons.content_paste_rounded),
            label: const Text('Tempel'),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${widget.song.title} — ${widget.song.artist}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall),
              const SizedBox(height: 10),
              Expanded(
                child: TextField(
                  controller: _text,
                  expands: true,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: 'Tempel lirik di sini.\n\nBisa teks biasa, atau format LRC yang sudah ada '
                        'waktunya, misalnya:\n[00:12.34] baris pertama',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                lines.isEmpty
                    ? 'Salin lirik dari mana saja, misalnya hasil pencarian Google, lalu tempel di atas.'
                    : _isLrc
                        ? 'Format LRC terdeteksi: waktunya langsung dipakai.'
                        : '${lines.length} baris. Pilih cara memberi waktu:',
                style: t.bodySmall?.copyWith(color: _isLrc ? AppColors.primary : AppColors.textMuted),
              ),
              const SizedBox(height: 10),
              if (_isLrc)
                FilledButton(onPressed: _saveWithAutoTiming, child: const Text('Simpan'))
              else
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: lines.isEmpty ? null : _saveWithAutoTiming,
                        child: const Text('Waktu otomatis'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: lines.isEmpty ? null : _syncByTapping,
                        child: const Text('Sinkronkan sendiri'),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Timing lyrics by hand: the song plays from the start and the user taps
/// as each highlighted line begins. Lines not reached get an estimated time.
class SyncLyricsScreen extends ConsumerStatefulWidget {
  const SyncLyricsScreen({super.key, required this.song, required this.lines});

  final Song song;
  final List<String> lines;

  @override
  ConsumerState<SyncLyricsScreen> createState() => _SyncLyricsScreenState();
}

class _SyncLyricsScreenState extends ConsumerState<SyncLyricsScreen> {
  final _taps = <Duration>[];
  bool _started = false;
  bool _saving = false;
  late final List<GlobalKey> _keys = List.generate(widget.lines.length, (_) => GlobalKey());

  bool get _done => _taps.length >= widget.lines.length;

  void _start() {
    final handler = ref.read(audioHandlerProvider);
    handler.seek(Duration.zero);
    handler.play();
    setState(() => _started = true);
    _scrollToNext();
  }

  void _tap() {
    if (!_started) return _start();
    if (_done) return;
    setState(() => _taps.add(ref.read(audioHandlerProvider).position));
    if (_done) {
      unawaited(_finish());
    } else {
      _scrollToNext();
    }
  }

  /// Takes the last tap back and replays from a little before it.
  void _undo() {
    if (_taps.isEmpty) return;
    final last = _taps.removeLast();
    final back = last - const Duration(seconds: 3);
    ref.read(audioHandlerProvider).seek(back.isNegative ? Duration.zero : back);
    setState(() {});
    _scrollToNext();
  }

  void _scrollToNext() {
    final i = _taps.length.clamp(0, widget.lines.length - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _keys[i].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, alignment: 0.35, duration: const Duration(milliseconds: 250));
      }
    });
  }

  Future<void> _finish() async {
    if (_saving) return;
    _saving = true;
    final item = ref.read(mediaItemProvider).valueOrNull;
    final length = widget.song.durationSec != null
        ? Duration(seconds: widget.song.durationSec!)
        : (item?.duration ?? const Duration(minutes: 5));
    final lines = timedFromTaps(widget.lines, _taps, length);
    await ref.read(lyricsRepositoryProvider).saveOwn(
          widget.song,
          Lyrics(lines: lines, synced: true, source: Lyrics.userSource, fromUser: true),
        );
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final pos = ref.watch(positionProvider).valueOrNull ?? Duration.zero;
    final next = _taps.length;

    // The song ended and the next one began: keep what was tapped.
    ref.listen(mediaItemProvider, (_, item) {
      final id = item.valueOrNull?.id;
      if (_started && id != null && id != widget.song.id && _taps.isNotEmpty) unawaited(_finish());
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sinkronkan lirik'),
        actions: [
          TextButton(onPressed: _taps.isEmpty ? null : _finish, child: const Text('Selesai')),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                _started
                    ? 'Ketuk tombol tepat saat baris yang disorot mulai dinyanyikan. ${formatDuration(pos)}'
                    : 'Lagu diputar dari awal. Ketuk tombol tepat saat tiap baris mulai dinyanyikan; '
                        'kalau meleset, ketuk Mundur.',
                style: t.bodySmall?.copyWith(color: AppColors.textMuted),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < widget.lines.length; i++)
                      Padding(
                        key: _keys[i],
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 52,
                              child: Text(i < next ? formatDuration(_taps[i]) : '',
                                  style: t.bodySmall?.copyWith(color: AppColors.textMuted)),
                            ),
                            Expanded(
                              child: Text(
                                widget.lines[i],
                                style: (i == next ? t.titleLarge : t.bodyLarge)?.copyWith(
                                  fontWeight: i == next ? FontWeight.w800 : FontWeight.w500,
                                  color: i == next
                                      ? AppColors.text
                                      : (i < next ? AppColors.textMuted : AppColors.textFaint),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _taps.isEmpty ? null : _undo,
                    icon: const Icon(Icons.undo_rounded),
                    label: const Text('Mundur'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 64,
                      child: FilledButton(
                        onPressed: _done || _saving ? null : _tap,
                        child: Text(
                          !_started ? 'Mulai' : 'Baris ini mulai',
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
