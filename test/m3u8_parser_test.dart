import 'package:flutter_test/flutter_test.dart';
import 'package:daniewatch_app/services/m3u8_parser.dart';

void main() {
  final parser = M3u8Parser();

  group('M3u8Parser.parseContent', () {
    test('parses master playlist with blank and comment lines before variant URIs', () {
      const playlist = '''
#EXTM3U
#EXT-X-VERSION:4
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",LANGUAGE="en",NAME="English",DEFAULT=YES,URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",LANGUAGE="hi",NAME="Hindi 5.1",DEFAULT=NO,URI="audio/hi.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",LANGUAGE="en",NAME="English CC",DEFAULT=YES,URI="/subs/en.vtt"

#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aud"
# Vendor comment between tag and URI

1080p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2200000,RESOLUTION=1280x720,AUDIO="aud"

720p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=950000,RESOLUTION=854x480,AUDIO="aud"
480p/index.m3u8
''';

      final info = parser.parseContent(
        playlist,
        'https://cdn.example.com:8443/live/movie/master.m3u8',
      );

      expect(info.isMasterPlaylist, isTrue);
      expect(info.variants.length, equals(3));

      // Variants sorted ascending by bandwidth
      expect(info.variants[0].qualityLabel, equals('480p'));
      expect(info.variants[1].qualityLabel, equals('720p'));
      expect(info.variants[2].qualityLabel, equals('1080p'));

      // Custom port (:8443) preserved in both relative and root-relative URLs
      expect(
        info.variants[1].url,
        equals('https://cdn.example.com:8443/live/movie/720p/index.m3u8'),
      );
      expect(
        info.subtitles.single.url,
        equals('https://cdn.example.com:8443/subs/en.vtt'),
      );

      // Default variant prefers 720p; default audio prefers Hindi
      expect(info.defaultVariant?.qualityLabel, equals('720p'));
      expect(info.defaultAudio?.language, equals('hi'));
    });

    test('does not misclassify English words containing "hin" as Hindi audio', () {
      const playlist = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Behind the Machine",DEFAULT=YES,URI="audio/main.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Commentary",DEFAULT=NO,URI="audio/comm.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720,AUDIO="aud"
720p.m3u8
''';

      final info = parser.parseContent(
        playlist,
        'https://stream.example.org/hls/master.m3u8',
      );

      expect(info.audioTracks.length, equals(2));
      expect(info.audioTracks.first.language, isNot(equals('hi')));
      expect(info.defaultAudio?.name, equals('Behind the Machine'));
    });

    test('wraps media playlist as single variant with isMasterPlaylist=false', () {
      const mediaPlaylist = '''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXTINF:6.000,
seg-001.ts
#EXTINF:6.000,
seg-002.ts
#EXT-X-ENDLIST
''';

      const url = 'https://cdn.example.com/streams/720p/index.m3u8';
      final info = parser.parseContent(mediaPlaylist, url);

      expect(info.isMasterPlaylist, isFalse);
      expect(info.variants.length, equals(1));
      expect(info.variants.single.url, equals(url));
    });
  });
}
