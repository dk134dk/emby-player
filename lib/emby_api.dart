import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'portable_store.dart';

class EmbyException implements Exception {
  EmbyException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() =>
      statusCode == null ? message : '$message (HTTP $statusCode)';
}

/// Normalizes a user-typed server address:
/// - adds `http://` when no scheme is present
/// - strips trailing slashes
/// - keeps a path prefix such as `/emby` for reverse-proxy setups
String normalizeBaseUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) {
    throw EmbyException('请输入服务器地址');
  }
  if (!s.contains('://')) {
    s = 'http://$s';
  }
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) {
    throw EmbyException('服务器地址格式不正确，例如 http://192.168.1.10:8096');
  }
  return s;
}

String generateDeviceId() {
  final rnd = Random.secure();
  String hex(int n) =>
      List.generate(n, (_) => rnd.nextInt(16).toRadixString(16)).join();
  return '${hex(8)}-${hex(4)}-4${hex(3)}-'
      '${(8 + rnd.nextInt(4)).toRadixString(16)}${hex(3)}-${hex(12)}';
}

/// Persists the login session in the portable data directory
/// (see PortableStore). Token is plain local storage for now.
class SessionStore {
  static const _keys = ['baseUrl', 'username', 'userId', 'token', 'deviceId'];

  Future<EmbySession?> load() async {
    return EmbySession.fromMap({
      for (final k in _keys) k: await PortableStore.getString('session.$k'),
    });
  }

  Future<String> loadOrCreateDeviceId() async {
    var id = await PortableStore.getString('session.deviceId');
    if (id == null || id.isEmpty) {
      id = generateDeviceId();
      await PortableStore.setValue('session.deviceId', id);
    }
    return id;
  }

  Future<void> save(EmbySession session) async {
    for (final e in session.toMap().entries) {
      await PortableStore.setValue('session.${e.key}', e.value);
    }
  }

  Future<void> clear() async {
    final deviceId = await PortableStore.getString('session.deviceId');
    await PortableStore.removeKeys([
      for (final k in _keys) 'session.$k',
    ]);
    // Keep a stable DeviceId across logins so the server sees one device.
    if (deviceId != null) {
      await PortableStore.setValue('session.deviceId', deviceId);
    }
  }
}

class EmbyApi {
  EmbyApi(this.session, {http.Client? client})
    : _client = client ?? http.Client();

  final EmbySession session;
  final http.Client _client;

  static const _timeout = Duration(seconds: 20);

  String get _base => session.baseUrl;

  Map<String, String> _headers({bool auth = true}) => {
    'Content-Type': 'application/json',
    'X-Emby-Authorization':
        'MediaBrowser Client="EmbyPlayer", '
        'Device="Flutter", DeviceId="${session.deviceId}", '
        'Version="0.1.0"',
    if (auth) 'X-Emby-Token': session.token,
  };

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_base$path').replace(queryParameters: query);

  Future<dynamic> _getJson(String path, [Map<String, String>? query]) async {
    // Resume/NextUp return zeroed UserData (position 00:00) unless
    // user data is explicitly enabled.
    if (path.contains('/Items') || path.contains('/Shows/')) {
      query = {
        ...?query,
        'EnableUserData': 'true',
        // Without this some endpoints omit ImageTags, and poster
        // URLs without a tag 404 for items whose Primary image is
        // not the default (home rows showed blank posters).
        'EnableImageTypes': 'Primary,Backdrop,Thumb,Logo',
      };
    }
    final http.Response res;
    try {
      res = await _client
          .get(_uri(path, query), headers: _headers())
          .timeout(_timeout);
    } on TimeoutException {
      throw EmbyException('连接服务器超时，请检查地址和网络');
    } catch (e) {
      throw EmbyException('连接服务器失败：$e');
    }
    _ensureOk(res);
    if (res.body.isEmpty) return null;
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<dynamic> _postJson(
    String path,
    Map<String, dynamic> body, [
    Map<String, String>? query,
  ]) async {
    final http.Response res;
    try {
      res = await _client
          .post(_uri(path, query), headers: _headers(), body: jsonEncode(body))
          .timeout(_timeout);
    } on TimeoutException {
      throw EmbyException('连接服务器超时，请检查地址和网络');
    } catch (e) {
      throw EmbyException('连接服务器失败：$e');
    }
    _ensureOk(res);
    if (res.body.isEmpty) return null;
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<void> _send(String method, String path) async {
    final http.Response res;
    try {
      final request = http.Request(method, _uri(path))
        ..headers.addAll(_headers());
      res = await http.Response.fromStream(
        await _client.send(request).timeout(_timeout),
      );
    } on TimeoutException {
      throw EmbyException('连接服务器超时，请检查地址和网络');
    } catch (e) {
      throw EmbyException('连接服务器失败：$e');
    }
    _ensureOk(res);
  }

  void _ensureOk(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw EmbyException('登录已失效或无权限，请重新登录', statusCode: res.statusCode);
    }
    throw EmbyException('服务器返回错误', statusCode: res.statusCode);
  }

  // ---------------------------------------------------------------- login

  static Future<EmbySession> login({
    required String baseUrlInput,
    required String username,
    required String password,
    required String deviceId,
  }) async {
    final base = normalizeBaseUrl(baseUrlInput);
    final client = http.Client();
    try {
      final res = await client
          .post(
            Uri.parse('$base/Users/AuthenticateByName'),
            headers: {
              'Content-Type': 'application/json',
              'X-Emby-Authorization':
                  'MediaBrowser Client="EmbyPlayer", '
                  'Device="Flutter", DeviceId="$deviceId", Version="0.1.0"',
            },
            body: jsonEncode({'Username': username.trim(), 'Pw': password}),
          )
          .timeout(_timeout);
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw EmbyException('用户名或密码不正确', statusCode: res.statusCode);
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw EmbyException('登录失败', statusCode: res.statusCode);
      }
      final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final token = j['AccessToken']?.toString() ?? '';
      final user = (j['User'] as Map?)?.cast<String, dynamic>();
      final userId = user?['Id']?.toString() ?? '';
      if (token.isEmpty || userId.isEmpty) {
        throw EmbyException('服务器响应缺少 AccessToken / User.Id');
      }
      return EmbySession(
        baseUrl: base,
        username: user?['Name']?.toString() ?? username.trim(),
        userId: userId,
        token: token,
        deviceId: deviceId,
      );
    } on TimeoutException {
      throw EmbyException('连接服务器超时，请检查地址和网络');
    } on EmbyException {
      rethrow;
    } catch (e) {
      throw EmbyException('连接服务器失败：$e');
    } finally {
      client.close();
    }
  }

  // -------------------------------------------------------------- browsing

  Future<List<LibraryView>> views() async {
    final j = await _getJson('/Users/${session.userId}/Views');
    final items = (j as Map?)?['Items'] as List? ?? const [];
    return items
        .whereType<Map>()
        .map((e) => LibraryView.fromJson(e.cast<String, dynamic>()))
        .where((v) => v.id.isNotEmpty)
        .toList();
  }

  /// Items under a library view.
  ///
  /// `Recursive=true` is required: a view's direct children are folders,
  /// not Movie/Series items, so a non-recursive query filtered by
  /// IncludeItemTypes returns nothing (verified against a real server).
  /// Episodes stay out because they are not in IncludeItemTypes.
  /// `Video` covers loose video files that Emby did not identify as a
  /// movie or series.
  Future<List<MediaItem>> items(
    String parentId, {
    int limit = 200,
    int startIndex = 0,
  }) async {
    final (list, _) = await itemsPage(
      parentId,
      limit: limit,
      startIndex: startIndex,
    );
    return list;
  }

  /// One page of library items plus the server-side total count, so
  /// large libraries (thousands of entries) can page instead of
  /// silently truncating at the first [limit].
  Future<(List<MediaItem>, int)> itemsPage(
    String parentId, {
    int limit = 200,
    int startIndex = 0,
    String sortBy = 'SortName',
    bool descending = false,
  }) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Series,Video',
      'Fields': 'Overview,UserData,Genres,People',
      'SortBy': sortBy,
      'SortOrder': descending ? 'Descending' : 'Ascending',
      'Limit': '$limit',
      'StartIndex': '$startIndex',
    });
    final total = ((j as Map?)?['TotalRecordCount'] as num?)?.toInt() ?? 0;
    return (_parseItems(j), total);
  }

  /// Direct children of a library/folder for folder browsing
  /// (non-recursive, folders first). Mirrors the 文件夹 tab in Hills.
  Future<List<MediaItem>> folderChildren(
    String parentId, {
    String sortBy = 'SortName',
    bool descending = false,
    int limit = 500,
  }) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'false',
      'IncludeItemTypes': 'Folder,Movie,Series,Video,BoxSet',
      'Fields': 'Overview,UserData,Genres,ChildCount',
      'SortBy': 'IsFolder,$sortBy',
      'SortOrder': 'Descending,${descending ? 'Descending' : 'Ascending'}',
      'Limit': '$limit',
    });
    return _parseItems(j);
  }

  /// Most recently added descendant, used as the folder cover
  /// (the server has no Primary image for plain folders).
  Future<List<MediaItem>> folderCoverItems(String parentId) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Series,Video',
      'SortBy': 'DateCreated',
      'SortOrder': 'Descending',
      'Limit': '1',
    });
    return _parseItems(j);
  }


  List<MediaItem> _parseItems(dynamic j) {
    final list = (j as Map?)?['Items'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
        .where((i) => i.id.isNotEmpty)
        .toList();
  }

  /// Continue-watching row for the home screen.
  Future<List<MediaItem>> resumeItems({
    int limit = 20,
    String? parentId,
  }) async {
    final j = await _getJson('/Users/${session.userId}/Items/Resume', {
      'ParentId': ?parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Episode,Video',
      'Fields': 'Overview,UserData,Genres,People',
      'Limit': '$limit',
    });
    return _parseItems(j);
  }

  /// Next Up episodes across libraries (Moonfin-style home row).
  Future<List<MediaItem>> nextUpItems({int limit = 20}) async {
    final j = await _getJson('/Shows/NextUp', {
      'UserId': session.userId,
      'Fields': 'Overview,UserData,Genres,People',
      'Limit': '$limit',
    });
    return _parseItems(j);
  }

  Future<void> setFavorite(String itemId, bool favorite) async {
    await _send(
      favorite ? 'POST' : 'DELETE',
      '/Users/${session.userId}/FavoriteItems/$itemId',
    );
  }

  Future<void> setPlayed(String itemId, bool played) async {
    await _send(
      played ? 'POST' : 'DELETE',
      '/Users/${session.userId}/PlayedItems/$itemId',
    );
  }

  Future<List<MediaItem>> favoriteItems(String parentId) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Series,Video',
      'Filters': 'IsFavorite',
      'Fields': 'Overview,UserData,Genres,People',
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Limit': '500',
    });
    return _parseItems(j);
  }

  /// Collections （合集） inside a library.
  Future<List<MediaItem>> boxSets(String parentId) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'BoxSet',
      'Fields': 'Overview,UserData,ChildCount',
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Limit': '500',
    });
    return _parseItems(j);
  }

  Future<List<MediaItem>> genres(String parentId) async {
    final j = await _getJson('/Genres', {
      'ParentId': parentId,
      'UserId': session.userId,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
    });
    return _parseItems(j);
  }

  Future<List<MediaItem>> tags(String parentId) async {
    final j = await _getJson('/Tags', {
      'ParentId': parentId,
      'UserId': session.userId,
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
    });
    return _parseItems(j);
  }

  Future<List<MediaItem>> itemsByGenre(String parentId, String genreId) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Series,Video',
      'GenreIds': genreId,
      'Fields': 'Overview,UserData,Genres,People',
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Limit': '500',
    });
    return _parseItems(j);
  }

  Future<List<MediaItem>> itemsByTag(String parentId, String tagId) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'ParentId': parentId,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Series,Video',
      'TagIds': tagId,
      'Fields': 'Overview,UserData,Genres,People',
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Limit': '500',
    });
    return _parseItems(j);
  }

  /// Recently added items, optionally scoped to one library.
  Future<List<MediaItem>> latestItems({String? parentId, int limit = 20}) async {
    final j = await _getJson('/Users/${session.userId}/Items/Latest', {
      'ParentId': ?parentId,
      'IncludeItemTypes': 'Movie,Series,Video',
      'Fields': 'Overview,UserData,Genres,People',
      'Limit': '$limit',
    });
    // /Items/Latest returns a bare array, not an {Items: [...]} envelope.
    if (j is List) {
      return j
          .whereType<Map>()
          .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
          .where((i) => i.id.isNotEmpty)
          .toList();
    }
    return _parseItems(j);
  }

  Future<List<MediaItem>> searchItems(String term, {int limit = 60}) async {
    final j = await _getJson('/Users/${session.userId}/Items', {
      'SearchTerm': term,
      'Recursive': 'true',
      'IncludeItemTypes': 'Movie,Series,Video',
      'Fields': 'Overview,UserData,Genres,People',
      'SortBy': 'SortName',
      'SortOrder': 'Ascending',
      'Limit': '$limit',
    });
    return _parseItems(j);
  }

  Future<MediaItem> itemDetail(String itemId) async {
    final j = await _getJson('/Users/${session.userId}/Items/$itemId');
    return MediaItem.fromJson((j as Map).cast<String, dynamic>());
  }

  Future<List<MediaItem>> episodes(String seriesId) async {
    final j = await _getJson('/Shows/$seriesId/Episodes', {
      'UserId': session.userId,
      'Fields': 'Overview,UserData',
    });
    final list = (j as Map?)?['Items'] as List? ?? const [];
    return list
        .whereType<Map>()
        .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
        .where((i) => i.id.isNotEmpty)
        .toList();
  }

  /// Poster URL. `api_key` is used instead of a header so the image
  /// still loads if the server 302-redirects to another host.
  String posterUrl(String itemId, {int maxWidth = 800, String? tag}) =>
      '$_base/Items/$itemId/Images/Primary'
      '?maxWidth=$maxWidth&quality=95${tag == null ? '' : '&tag=$tag'}&api_key=${Uri.encodeQueryComponent(session.token)}';

  String logoUrl(String itemId, {int maxWidth = 800}) =>
      '$_base/Items/$itemId/Images/Logo'
      '?maxWidth=$maxWidth&quality=95&api_key=${session.token}';

  String thumbUrl(String itemId, {int maxWidth = 640, String? tag}) =>
      '$_base/Items/$itemId/Images/Thumb'
      '?maxWidth=$maxWidth&quality=95${tag == null ? '' : '&tag=$tag'}&api_key=${Uri.encodeQueryComponent(session.token)}';

  /// Wide backdrop image URL (hero / detail header / continue cards).
  /// Falls back server-side to a 404 when the item has no backdrop;
  /// callers pair this with an errorBuilder that shows the poster.
  String backdropUrl(String itemId, {int maxWidth = 1920}) =>
      '$_base/Items/$itemId/Images/Backdrop'
      '?maxWidth=$maxWidth&quality=95&api_key=${Uri.encodeQueryComponent(session.token)}';

  // -------------------------------------------------------------- playback

  Future<PlaybackSource> playbackInfo(String itemId) async {
    final body = <String, dynamic>{
      'UserId': session.userId,
      'MaxStreamingBitrate': 120000000,
      'EnableDirectPlay': true,
      'EnableDirectStream': true,
      // Transcoding stays enabled as a last resort; the stream URL
      // selection below always prefers DirectStreamUrl.
      'EnableTranscoding': true,
      'AutoOpenLiveStream': true,
      'DeviceProfile': {
        'MaxStreamingBitrate': 120000000,
        'MaxStaticBitrate': 120000000,
        'DirectPlayProfiles': [
          {
            'Container': 'mp4,mkv,avi,mov,wmv,mpg,mpeg,ts,m2ts,webm,flv,iso',
            'Type': 'Video',
            'VideoCodec': 'h264,hevc,h265,av1,vp9,mpeg2video,mpeg4,vc1',
            'AudioCodec':
                'aac,mp3,ac3,eac3,dts,truehd,flac,opus,vorbis,pcm_s16le',
          },
        ],
        'TranscodingProfiles': [
          {
            'Container': 'ts',
            'Type': 'Video',
            'Protocol': 'hls',
            'VideoCodec': 'h264',
            'AudioCodec': 'aac',
          },
        ],
        'SubtitleProfiles': [
          {'Format': 'srt', 'Method': 'External'},
          {'Format': 'ass', 'Method': 'External'},
          {'Format': 'ssa', 'Method': 'External'},
          {'Format': 'vtt', 'Method': 'External'},
        ],
      },
    };
    final j = await _postJson('/Items/$itemId/PlaybackInfo', body, {
      'UserId': session.userId,
    });
    final map = (j as Map?)?.cast<String, dynamic>() ?? const {};
    final sources = (map['MediaSources'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (sources.isEmpty) {
      throw EmbyException('服务器没有返回可播放的媒体源');
    }
    // Prefer a source the server says can direct-play/stream.
    final source = sources.firstWhere(
      (s) =>
          s['SupportsDirectPlay'] == true || s['SupportsDirectStream'] == true,
      orElse: () => sources.first,
    );
    final mediaSourceId = source['Id']?.toString() ?? itemId;
    final playSessionId = map['PlaySessionId']?.toString();
    final container = source['Container']?.toString();
    final streams = (source['MediaStreams'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => EmbyStream.fromJson(e.cast<String, dynamic>()))
        .toList();

    final directStreamUrl = source['DirectStreamUrl']?.toString();
    final transcodingUrl = source['TranscodingUrl']?.toString();
    final String streamUrl;
    final String playMethod;
    if (directStreamUrl != null && directStreamUrl.isNotEmpty) {
      streamUrl = _resolveWithApiKey(directStreamUrl);
      playMethod = source['SupportsDirectPlay'] == true
          ? 'DirectPlay'
          : 'DirectStream';
    } else if (source['SupportsDirectPlay'] == true ||
        source['SupportsDirectStream'] == true) {
      final ext = (container == null || container.isEmpty) ? 'mp4' : container;
      streamUrl =
          '$_base/Videos/$itemId/stream.$ext'
          '?Static=true'
          '&MediaSourceId=${Uri.encodeQueryComponent(mediaSourceId)}'
          '${playSessionId == null ? '' : '&PlaySessionId=${Uri.encodeQueryComponent(playSessionId)}'}'
          '&api_key=${Uri.encodeQueryComponent(session.token)}';
      playMethod = 'DirectPlay';
    } else if (transcodingUrl != null && transcodingUrl.isNotEmpty) {
      streamUrl = _resolveWithApiKey(transcodingUrl);
      playMethod = 'Transcode';
    } else {
      throw EmbyException('该媒体源不支持直连播放，服务器也未提供转码地址');
    }

    return PlaybackSource(
      mediaSourceId: mediaSourceId,
      streamUrl: streamUrl,
      playMethod: playMethod,
      playSessionId: playSessionId,
      container: container,
      streams: streams,
    );
  }

  /// Resolves a possibly-relative URL against the server base and makes
  /// sure `api_key` is present (headers are dropped on 302 redirects,
  /// e.g. STRM / cloud-drive direct links).
  String _resolveWithApiKey(String url) {
    final resolved = url.startsWith('http://') || url.startsWith('https://')
        ? url
        : '$_base${url.startsWith('/') ? '' : '/'}$url';
    if (resolved.contains('api_key=')) return resolved;
    final sep = resolved.contains('?') ? '&' : '?';
    return '$resolved${sep}api_key=${Uri.encodeQueryComponent(session.token)}';
  }

  /// URL for an external subtitle stream, for media_kit's
  /// `SubtitleTrack.uri(...)`.
  String externalSubtitleUrl(
    String itemId,
    PlaybackSource source,
    EmbyStream stream,
  ) {
    final delivery = stream.deliveryUrl;
    if (delivery != null && delivery.isNotEmpty) {
      return _resolveWithApiKey(delivery);
    }
    final format = (stream.codec == null || stream.codec!.isEmpty)
        ? 'srt'
        : stream.codec!;
    return '$_base/Videos/$itemId/${source.mediaSourceId}'
        '/Subtitles/${stream.index}/Stream.$format'
        '?api_key=${Uri.encodeQueryComponent(session.token)}';
  }

  // -------------------------------------------------------- progress report

  Map<String, dynamic> _reportBody({
    required String itemId,
    required PlaybackSource source,
    required Duration position,
    required bool isPaused,
  }) => {
    'ItemId': itemId,
    'MediaSourceId': source.mediaSourceId,
    if (source.playSessionId != null) 'PlaySessionId': source.playSessionId,
    // Emby ticks are 100ns units: seconds * 10^7.
    'PositionTicks': position.inMicroseconds * 10,
    'IsPaused': isPaused,
    'PlayMethod': source.playMethod,
    'CanSeek': true,
  };

  /// Progress reporting is best-effort: failures must never break playback.
  Future<void> _report(String path, Map<String, dynamic> body) async {
    try {
      await _postJson(path, body);
    } catch (_) {
      // Intentionally swallowed (see above).
    }
  }

  Future<void> reportStart(
    String itemId,
    PlaybackSource source,
    Duration position,
  ) => _report(
    '/Sessions/Playing',
    _reportBody(
      itemId: itemId,
      source: source,
      position: position,
      isPaused: false,
    ),
  );

  Future<void> reportProgress(
    String itemId,
    PlaybackSource source,
    Duration position, {
    required bool isPaused,
  }) => _report(
    '/Sessions/Playing/Progress',
    _reportBody(
      itemId: itemId,
      source: source,
      position: position,
      isPaused: isPaused,
    ),
  );

  Future<void> reportStopped(
    String itemId,
    PlaybackSource source,
    Duration position,
  ) => _report(
    '/Sessions/Playing/Stopped',
    _reportBody(
      itemId: itemId,
      source: source,
      position: position,
      isPaused: true,
    ),
  );
}
