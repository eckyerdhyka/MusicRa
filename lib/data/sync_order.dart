/// Song order of an imported playlist after syncing it with YouTube.
library;

/// The playlist follows YouTube's order, so new songs land where YouTube has
/// them (many playlists add new songs at the top); songs YouTube no longer
/// has, or that were added in the app, are kept below, in their old order.
///
/// [current] and [remote] are song ids; [added] counts the songs that are new
/// to the playlist.
({List<String> order, int added}) mergeSyncOrder(List<String> current, List<String> remote) {
  final fromYouTube = <String>[];
  final seen = <String>{};
  for (final id in remote) {
    if (seen.add(id)) fromYouTube.add(id);
  }
  final had = current.toSet();
  return (
    order: [...fromYouTube, ...current.where((id) => !seen.contains(id))],
    added: fromYouTube.where((id) => !had.contains(id)).length,
  );
}
