import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicra/youtube/innertube.dart';
import 'package:musicra/youtube/stream_resolver.dart';
import 'package:musicra/youtube/youtube_repository.dart';

/// Every InnerTube call fails as if the phone were offline.
class _OfflineTube extends InnerTube {
  @override
  Future<Map<String, dynamic>> post(String endpoint, Map<String, dynamic> body,
          {YtClient client = YtClient.webRemix,
          Map<String, String>? query,
          Duration timeout = const Duration(seconds: 20)}) async =>
      throw const SocketException('Failed host lookup');
}

/// Answers every player request with the given playability status.
class _StatusTube extends InnerTube {
  _StatusTube(this.status, this.reason);

  final String status;
  final String reason;

  @override
  Future<Map<String, dynamic>> post(String endpoint, Map<String, dynamic> body,
          {YtClient client = YtClient.webRemix,
          Map<String, String>? query,
          Duration timeout = const Duration(seconds: 20)}) async =>
      {
        'playabilityStatus': {'status': status, 'reason': reason},
      };
}

void main() {
  // Under the test binding every HttpClient request gets a 400, so the
  // youtube_explode fallback fails too without touching the network.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a failed playlist load is reported, not returned as an empty playlist', () async {
    final repo = YouTubeRepository(tube: _OfflineTube());
    await expectLater(repo.collection('PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI'),
        throwsA(isA<SocketException>()));
  });

  group('stream failures say whether trying again can help', () {
    Future<StreamUnavailableException> failure(InnerTube tube) async {
      try {
        await StreamResolver(tube).resolve('E7kHvjvU6JY');
      } on StreamUnavailableException catch (e) {
        return e;
      }
      fail('resolve should have failed');
    }

    test('offline: yes', () async {
      expect((await failure(_OfflineTube())).retryable, isTrue);
    });

    test('bot check on this IP: yes', () async {
      final e = await failure(_StatusTube('LOGIN_REQUIRED', 'Login untuk mengonfirmasi bahwa Anda bukan bot'));
      expect(e.retryable, isTrue);
    });

    test('song removed or age-gated: no', () async {
      expect((await failure(_StatusTube('ERROR', 'Video tidak tersedia'))).retryable, isFalse);
      expect((await failure(_StatusTube('LOGIN_REQUIRED', 'Login untuk mengonfirmasi usia Anda'))).retryable,
          isFalse);
    });
  });
}
