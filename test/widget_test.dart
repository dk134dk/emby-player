import 'package:emby_player/emby_api.dart';
import 'package:emby_player/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeBaseUrl', () {
    test('keeps host:port and strips trailing slash', () {
      expect(
        normalizeBaseUrl('http://192.168.1.10:8096/'),
        'http://192.168.1.10:8096',
      );
    });

    test('keeps reverse-proxy path prefix', () {
      expect(
        normalizeBaseUrl('https://example.com/emby/'),
        'https://example.com/emby',
      );
    });

    test('adds http scheme when missing', () {
      expect(normalizeBaseUrl('192.168.1.10:8096'), 'http://192.168.1.10:8096');
    });

    test('rejects empty input', () {
      expect(() => normalizeBaseUrl('  '), throwsA(isA<EmbyException>()));
    });
  });

  test('formatDuration', () {
    expect(formatDuration(const Duration(minutes: 5, seconds: 3)), '05:03');
    expect(
      formatDuration(const Duration(hours: 1, minutes: 2, seconds: 3)),
      '1:02:03',
    );
  });

  test('MediaItem resume parsing', () {
    final item = MediaItem.fromJson({
      'Id': '1',
      'Name': 'Movie',
      'Type': 'Movie',
      'RunTimeTicks': 3600 * 10000000,
      'UserData': {'PlaybackPositionTicks': 600 * 10000000},
    });
    expect(item.hasResume, isTrue);
    expect(item.resumePosition, const Duration(minutes: 10));
  });
}
