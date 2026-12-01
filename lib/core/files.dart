import 'package:flutter/services.dart';

/// Saving and opening a file the user picks (Downloads, Drive, …) through
/// Android's own file dialogs; no storage permission needed.
abstract class FilePort {
  /// Asks where to save [bytes] as [fileName]; false when the user cancels.
  Future<bool> save(String fileName, String mimeType, List<int> bytes);

  /// Asks for a file to open; its bytes, or null when the user cancels.
  Future<Uint8List?> open();
}

/// Storage Access Framework dialogs, see `MainActivity.kt`.
class PlatformFiles implements FilePort {
  const PlatformFiles();

  static const _channel = MethodChannel('com.musicra.app/files');

  @override
  Future<bool> save(String fileName, String mimeType, List<int> bytes) async =>
      await _channel.invokeMethod<bool>('save', {
        'name': fileName,
        'mime': mimeType,
        'bytes': Uint8List.fromList(bytes),
      }) ??
      false;

  @override
  Future<Uint8List?> open() => _channel.invokeMethod<Uint8List>('open');
}
