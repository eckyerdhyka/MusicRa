import 'package:flutter_test/flutter_test.dart';
import 'package:musicra/lyrics/lyrics.dart';

TranscriptSegment seg(double from, double to, String text) => TranscriptSegment(
      Duration(milliseconds: (from * 1000).round()),
      Duration(milliseconds: (to * 1000).round()),
      text,
    );

List<String> texts(List<LyricLine> lines) => [for (final l in lines) l.isGap ? '♪' : l.text];

void main() {
  test('keeps sung lines with their start times', () {
    final lines = linesFromTranscript([
      seg(12.1, 15.0, ' Wes tak lilakke lungamu'),
      seg(15.2, 18.0, 'Ora butuh wong sing seneng dolanan ati '),
    ]);
    expect(lines, const [
      LyricLine(Duration(milliseconds: 12100), 'Wes tak lilakke lungamu'),
      LyricLine(Duration(milliseconds: 15200), 'Ora butuh wong sing seneng dolanan ati'),
    ]);
  });

  test("drops what the recogniser makes up over music", () {
    final lines = linesFromTranscript([
      seg(0, 10, '[Musik]'),
      seg(10, 12, '♪ ♪'),
      seg(12, 15, 'Pokoke loss, aku ra peduli'),
      seg(200, 205, 'Terima kasih telah menonton!'),
      seg(205, 207, 'Subtitle by Amara.org'),
      seg(207, 209, '(musik)'),
    ]);
    expect(texts(lines), ['Pokoke loss, aku ra peduli']);
  });

  test('a line stuck on repeat is cut to two', () {
    final lines = linesFromTranscript([
      for (var i = 0; i < 6; i++) seg(20.0 + i, 20.9 + i, 'Loss aku ora wedi'),
      seg(27, 30, 'Kelangan wong sing senenge ngapusi'),
    ]);
    expect(texts(lines), ['Loss aku ora wedi', 'Loss aku ora wedi', 'Kelangan wong sing senenge ngapusi']);
  });

  test('long recognised sentences are split into lyric-sized lines', () {
    final lines = linesFromTranscript([
      seg(40, 50, 'Mumet tenan mikir dapurmu koyo bajingan, nglarani atiku blas ra nganggo perasaan'),
    ]);
    expect(texts(lines), ['Mumet tenan mikir dapurmu koyo bajingan,', 'nglarani atiku blas ra nganggo perasaan']);
    expect(lines[0].time, const Duration(seconds: 40));
    expect(lines[1].time, greaterThan(const Duration(seconds: 44)));
    expect(lines[1].time, lessThan(const Duration(seconds: 50)));
  });

  test('a long silence between lines becomes an instrumental break', () {
    final lines = linesFromTranscript([
      seg(10, 14, 'Satu'),
      seg(30, 33, 'Dua'),
      seg(33.5, 36, 'Tiga'),
    ]);
    expect(texts(lines), ['Satu', '♪', 'Dua', 'Tiga']);
    expect(lines[1].time, const Duration(seconds: 14));
  });

  test('nothing recognised gives no lines', () {
    expect(linesFromTranscript([seg(0, 30, '[Music]'), seg(30, 31, '  ')]), isEmpty);
  });
}
