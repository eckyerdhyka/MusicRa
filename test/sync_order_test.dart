import 'package:flutter_test/flutter_test.dart';
import 'package:musicra/data/sync_order.dart';

void main() {
  test('songs added at the top on YouTube come in at the top', () {
    final r = mergeSyncOrder(['a', 'b', 'c'], ['d', 'a', 'b', 'c']);
    expect(r.order, ['d', 'a', 'b', 'c']);
    expect(r.added, 1);
  });

  test('songs added at the end stay at the end', () {
    final r = mergeSyncOrder(['a', 'b', 'c'], ['a', 'b', 'c', 'd']);
    expect(r.order, ['a', 'b', 'c', 'd']);
    expect(r.added, 1);
  });

  test('songs gone from YouTube or added here are kept, below the YouTube ones', () {
    // b was removed on YouTube, x was added in the app.
    final r = mergeSyncOrder(['a', 'b', 'x', 'c'], ['d', 'a', 'c']);
    expect(r.order, ['d', 'a', 'c', 'b', 'x']);
    expect(r.added, 1);
  });

  test('a reordered YouTube playlist is followed, with nothing new', () {
    final r = mergeSyncOrder(['a', 'b', 'c'], ['c', 'a', 'b']);
    expect(r.order, ['c', 'a', 'b']);
    expect(r.added, 0);
  });

  test('repeated songs on YouTube appear once', () {
    final r = mergeSyncOrder([], ['a', 'b', 'a']);
    expect(r.order, ['a', 'b']);
    expect(r.added, 2);
  });
}
