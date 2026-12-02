import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/library_repository.dart';
import '../../providers.dart';
import '../layout.dart';
import '../navigation.dart';
import '../widgets/artwork.dart';
import '../widgets/lyrics_backup.dart';
import '../widgets/playlist_sheets.dart';
import '../widgets/states.dart';
import 'collection_screen.dart';

enum _Filter { playlists, downloads }

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  _Filter? _filter;

  Future<void> _import() async {
    final id = await showImportPlaylistSheet(context);
    if (id != null && mounted) {
      pushInTab(context, CollectionScreen(source: LocalPlaylistCollection(id)));
    }
  }

  Future<void> _create() async {
    final name = await showPlaylistNameDialog(context);
    if (name == null) return;
    final id = await ref.read(libraryProvider).createPlaylist(name);
    if (mounted) pushInTab(context, CollectionScreen(source: LocalPlaylistCollection(id)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lib = ref.watch(libraryProvider);
    final playlists = ref.watch(playlistsProvider);
    final pending = ref.watch(downloadsProvider.select((d) => d.pendingCount));
    final showPlaylists = _filter != _Filter.downloads;
    final showDownloads = _filter != _Filter.playlists;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 4, 6),
                child: Row(
                  children: [
                    const CircleAvatar(
                      radius: 17,
                      backgroundColor: AppColors.primary,
                      child: Text('R',
                          style: TextStyle(color: AppColors.onPrimary, fontWeight: FontWeight.w900)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text('Koleksi Kamu', style: t.headlineSmall)),
                    IconButton(
                      tooltip: 'Tempel link playlist',
                      icon: const Icon(Icons.add_link_rounded),
                      onPressed: _import,
                    ),
                    IconButton(
                      tooltip: 'Buat playlist',
                      icon: const Icon(Icons.add_rounded, size: 28),
                      onPressed: _create,
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'Lainnya',
                      color: AppColors.surfaceHigher,
                      onSelected: (v) => v == 'export' ? exportLyrics(context, ref) : importLyrics(context, ref),
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'export',
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.upload_file_rounded),
                            title: Text('Cadangkan lirik'),
                            subtitle: Text('Simpan lirik buatanmu ke file'),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'import',
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.download_rounded),
                            title: Text('Pulihkan lirik'),
                            subtitle: Text('Ambil lirik dari file cadangan'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                child: Row(
                  children: [
                    if (_filter != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: ActionChip(
                          label: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setState(() => _filter = null),
                          padding: EdgeInsets.zero,
                        ),
                      ),
                    for (final f in _Filter.values)
                      if (_filter == null || _filter == f)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: ChoiceChip(
                            label: Text(f == _Filter.playlists ? 'Playlist' : 'Diunduh'),
                            selected: _filter == f,
                            onSelected: (_) => setState(() => _filter = _filter == f ? null : f),
                          ),
                        ),
                  ],
                ),
              ),
            ),
            if (isTablet(context))
              ..._tabletGrid(context, lib, playlists, pending, showPlaylists: showPlaylists, showDownloads: showDownloads)
            else ...[
            if (showPlaylists)
              SliverToBoxAdapter(
                child: _LibraryRow(
                  art: const GradientIconArt(icon: Icons.favorite_rounded, colors: likedGradient, size: 64),
                  title: 'Lagu yang Disukai',
                  subtitle: 'Playlist • ${lib.likedCount} lagu',
                  onTap: () => pushInTab(context, const CollectionScreen(source: LikedCollection())),
                ),
              ),
            if (showDownloads)
              SliverToBoxAdapter(
                child: _LibraryRow(
                  art: const GradientIconArt(icon: Icons.download_rounded, colors: downloadsGradient, size: 64),
                  title: 'Diunduh',
                  subtitle: pending > 0
                      ? 'Mengunduh $pending lagu…'
                      : '${lib.downloadCount} lagu • ${formatBytes(lib.downloadedBytes)}',
                  subtitleColor: pending > 0 ? AppColors.primary : null,
                  onTap: () => pushInTab(context, const CollectionScreen(source: DownloadsCollection())),
                ),
              ),
            if (showPlaylists)
              ...playlists.when(
                skipLoadingOnReload: true,
                loading: () => [const SliverToBoxAdapter(child: LoadingView())],
                error: (e, _) => [SliverToBoxAdapter(child: ErrorView(error: e))],
                data: (list) => [
                  SliverList.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) => _PlaylistRow(playlist: list[i]),
                  ),
                  if (list.isEmpty) SliverToBoxAdapter(child: _ImportCallout(onTap: _import)),
                ],
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }
}

extension on _LibraryScreenState {
  /// Tablets: the same entries as cards in a grid, cover on top.
  List<Widget> _tabletGrid(
    BuildContext context,
    LibraryRepository lib,
    AsyncValue<List<LocalPlaylist>> playlists,
    int pending, {
    required bool showPlaylists,
    required bool showDownloads,
  }) {
    final list = playlists.valueOrNull;
    final cards = <Widget>[
      if (showPlaylists)
        _LibraryCard(
          art: (size) => GradientIconArt(icon: Icons.favorite_rounded, colors: likedGradient, size: size),
          title: 'Lagu yang Disukai',
          subtitle: 'Playlist • ${lib.likedCount} lagu',
          onTap: () => pushInTab(context, const CollectionScreen(source: LikedCollection())),
        ),
      if (showDownloads)
        _LibraryCard(
          art: (size) => GradientIconArt(icon: Icons.download_rounded, colors: downloadsGradient, size: size),
          title: 'Diunduh',
          subtitle: pending > 0
              ? 'Mengunduh $pending lagu…'
              : '${lib.downloadCount} lagu • ${formatBytes(lib.downloadedBytes)}',
          subtitleColor: pending > 0 ? AppColors.primary : null,
          onTap: () => pushInTab(context, const CollectionScreen(source: DownloadsCollection())),
        ),
      if (showPlaylists)
        for (final p in list ?? const <LocalPlaylist>[])
          _LibraryCard(
            art: (size) => p.thumbnail != null
                ? Artwork(src: p.thumbnail, size: size)
                : MosaicArtwork(covers: p.covers, size: size),
            title: p.name,
            subtitle: ['${p.songCount} lagu', if (p.sourceId != null) 'dari YouTube'].join(' • '),
            onTap: () => pushInTab(context, CollectionScreen(source: LocalPlaylistCollection(p.id))),
          ),
    ];
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        sliver: SliverGrid.count(
          crossAxisCount: MediaQuery.sizeOf(context).width >= 1000 ? 6 : 4,
          mainAxisSpacing: 18,
          crossAxisSpacing: 16,
          childAspectRatio: 0.74,
          children: cards,
        ),
      ),
      if (showPlaylists && playlists.isLoading && list == null) const SliverToBoxAdapter(child: LoadingView()),
      if (showPlaylists && playlists.hasError && list == null)
        SliverToBoxAdapter(child: ErrorView(error: playlists.error!)),
      if (showPlaylists && list != null && list.isEmpty)
        SliverToBoxAdapter(child: MaxWidth(child: _ImportCallout(onTap: _import))),
    ];
  }
}

/// A library entry as a card (tablets).
class _LibraryCard extends StatelessWidget {
  const _LibraryCard({
    required this.art,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.subtitleColor,
  });

  final Widget Function(double size) art;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? subtitleColor;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(borderRadius: BorderRadius.circular(6), child: art(box.maxWidth)),
            const SizedBox(height: 8),
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: t.bodySmall?.copyWith(color: subtitleColor)),
          ],
        ),
      ),
    );
  }
}

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({
    required this.art,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.subtitleColor,
  });

  final Widget art;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? subtitleColor;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        child: Row(
          children: [
            art,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall?.copyWith(color: subtitleColor)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlaylistRow extends StatelessWidget {
  const _PlaylistRow({required this.playlist});

  final LocalPlaylist playlist;

  @override
  Widget build(BuildContext context) {
    final p = playlist;
    return _LibraryRow(
      art: p.thumbnail != null
          ? Artwork(src: p.thumbnail, size: 64)
          : MosaicArtwork(covers: p.covers, size: 64),
      title: p.name,
      subtitle: [
        'Playlist',
        '${p.songCount} lagu',
        if (p.sourceId != null) 'dari YouTube',
      ].join(' • '),
      onTap: () => pushInTab(context, CollectionScreen(source: LocalPlaylistCollection(p.id))),
    );
  }
}

class _ImportCallout extends StatelessWidget {
  const _ImportCallout({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          gradient: const LinearGradient(
            colors: [Color(0xFF103D25), AppColors.surfaceHigh],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Punya playlist di YouTube?', style: t.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Salin link playlist dari YouTube atau YouTube Music, lalu tempel di sini. '
              'Semua lagunya langsung jadi playlist di musicRa — tanpa login.',
              style: t.bodySmall?.copyWith(height: 1.4),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: onTap,
              icon: const Icon(Icons.content_paste_rounded, size: 18),
              label: const Text('Tempel link playlist'),
            ),
          ],
        ),
      ),
    );
  }
}
