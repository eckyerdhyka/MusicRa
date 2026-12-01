import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';

/// Saves every lyrics version made on this phone (pasted, tap-synced, from
/// audio) to a file the user picks, e.g. before reinstalling the app.
Future<void> exportLyrics(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  void snack(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  final backup = await ref.read(lyricsRepositoryProvider).exportOwn();
  if (backup.count == 0) {
    snack('Belum ada lirik buatanmu untuk dicadangkan.');
    return;
  }
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final name = 'musicra-lirik-${now.year}-${two(now.month)}-${two(now.day)}.json';
  try {
    final saved = await ref.read(filesProvider).save(name, 'application/json', utf8.encode(backup.json));
    if (saved) snack('${backup.count} lirik dicadangkan ke $name');
  } catch (_) {
    snack('Gagal menyimpan file cadangan lirik.');
  }
}

/// Brings lyrics back from a file made by [exportLyrics].
Future<void> importLyrics(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  void snack(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  try {
    final bytes = await ref.read(filesProvider).open();
    if (bytes == null) return; // cancelled
    final restored = await ref.read(lyricsRepositoryProvider).importOwn(utf8.decode(bytes, allowMalformed: true));
    ref.invalidate(lyricsProvider);
    snack(restored == 0 ? 'Tidak ada lirik di file ini.' : '$restored lirik dipulihkan');
  } on FormatException catch (e) {
    snack(e.message);
  } catch (_) {
    snack('Gagal membuka file.');
  }
}
