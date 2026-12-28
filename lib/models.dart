// Data models for the Emby playback-validation MVP.

class EmbySession {
  const EmbySession({
    required this.baseUrl,
    required this.username,
    required this.userId,
    required this.token,
    required this.deviceId,
  });

  /// Normalized server base, e.g. `http://192.168.1.10:8096`
  /// or `https://example.com/emby` (no trailing slash).
  final String baseUrl;
  final String username;
  final String userId;
  final String token;
  final String deviceId;

  Map<String, String> toMap() => {
    'baseUrl': baseUrl,
    'username': username,
    'userId': userId,
    'token': token,
    'deviceId': deviceId,
  };

  static EmbySession? fromMap(Map<String, String?> m) {
    final baseUrl = m['baseUrl'];
    final username = m['username'];
    final userId = m['userId'];
    final token = m['token'];
    final deviceId = m['deviceId'];
    if (baseUrl == null ||
        username == null ||
        userId == null ||
        token == null ||
        deviceId == null ||
        token.isEmpty) {
      return null;
    }
    return EmbySession(
      baseUrl: baseUrl,
      username: username,
      userId: userId,
      token: token,
      deviceId: deviceId,
    );
  }
}

class LibraryView {
  const LibraryView({
    required this.id,
    required this.name,
    this.collectionType,
  });

  final String id;
  final String name;
  final String? collectionType;

  factory LibraryView.fromJson(Map<String, dynamic> j) => LibraryView(
    id: j['Id']?.toString() ?? '',
    name: j['Name']?.toString() ?? '未命名媒体库',
    collectionType: j['CollectionType']?.toString(),
  );
}

class MediaItem {
  const MediaItem({
    required this.id,
    required this.name,
    required this.type,
    this.productionYear,
    this.overview,
    this.communityRating,
    this.runTimeTicks,
    this.playbackPositionTicks = 0,
    this.playedPercentage,
    this.seriesName,
    this.indexNumber,
    this.parentIndexNumber,
    this.genres = const [],
    this.officialRating,
    this.hasBackdrop = false,
    this.seriesId,
    this.childCount,
    this.isFavorite = false,
    this.isPlayed = false,
    this.unplayedCount,
    this.parentBackdropItemId,
    this.primaryImageTag,
    this.thumbImageTag,
    this.seriesPrimaryImageTag,
    this.people = const [],
  });

  final String id;
  final String name;

  /// Movie / Series / Episode / ...
  final String type;
  final int? productionYear;
  final String? overview;
  final double? communityRating;
  final int? runTimeTicks;
  final int playbackPositionTicks;
  final double? playedPercentage;
  final String? seriesName;
  final int? indexNumber;
  final int? parentIndexNumber;
  final List<String> genres;
  final String? officialRating;

  /// Whether the server has a Backdrop image for this item (from
  /// BackdropImageTags / ParentBackdropImageTags in the payload).
  final bool hasBackdrop;
  final String? seriesId;
  final int? childCount;
  final bool isFavorite;
  final bool isPlayed;
  final int? unplayedCount;
  final String? parentBackdropItemId;
  final String? primaryImageTag;
  final String? thumbImageTag;
  final String? seriesPrimaryImageTag;
  final List<Person> people;

  bool get isFolder => type == 'Folder' || type == 'CollectionFolder';

  bool get isSeries => type == 'Series';
  bool get isEpisode => type == 'Episode';

  Duration get duration => Duration(microseconds: (runTimeTicks ?? 0) ~/ 10);

  Duration get resumePosition =>
      Duration(microseconds: playbackPositionTicks ~/ 10);

  bool get hasResume =>
      playbackPositionTicks > 10 * 10000000 &&
      (runTimeTicks == null ||
          playbackPositionTicks < runTimeTicks! - 30 * 10000000);

  String get displayTitle {
    if (isEpisode && indexNumber != null) {
      final s = parentIndexNumber != null
          ? 'S${parentIndexNumber.toString().padLeft(2, '0')}'
          : '';
      final e = 'E${indexNumber.toString().padLeft(2, '0')}';
      return '$s$e $name';
    }
    return name;
  }

  factory MediaItem.fromJson(Map<String, dynamic> j) {
    final userData = (j['UserData'] as Map?)?.cast<String, dynamic>();
    return MediaItem(
      id: j['Id']?.toString() ?? '',
      name: j['Name']?.toString() ?? '未命名',
      type: j['Type']?.toString() ?? '',
      productionYear: (j['ProductionYear'] as num?)?.toInt(),
      overview: j['Overview']?.toString(),
      communityRating: (j['CommunityRating'] as num?)?.toDouble(),
      runTimeTicks: (j['RunTimeTicks'] as num?)?.toInt(),
      playbackPositionTicks:
          (userData?['PlaybackPositionTicks'] as num?)?.toInt() ?? 0,
      playedPercentage: (userData?['PlayedPercentage'] as num?)?.toDouble(),
      seriesName: j['SeriesName']?.toString(),
      indexNumber: (j['IndexNumber'] as num?)?.toInt(),
      parentIndexNumber: (j['ParentIndexNumber'] as num?)?.toInt(),
      genres: (j['Genres'] as List? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(growable: false),
      officialRating: j['OfficialRating']?.toString(),
      hasBackdrop:
          (j['BackdropImageTags'] as List? ?? const []).isNotEmpty ||
          (j['ParentBackdropImageTags'] as List? ?? const []).isNotEmpty,
      seriesId: j['SeriesId']?.toString(),
      childCount: (j['ChildCount'] as num?)?.toInt(),
      isFavorite: userData?['IsFavorite'] == true,
      isPlayed: userData?['Played'] == true,
      unplayedCount: (userData?['UnplayedItemCount'] as num?)?.toInt(),
      parentBackdropItemId: j['ParentBackdropItemId']?.toString(),
      primaryImageTag: (j['ImageTags'] as Map?)?['Primary']?.toString(),
      thumbImageTag: (j['ImageTags'] as Map?)?['Thumb']?.toString(),
      seriesPrimaryImageTag: j['SeriesPrimaryImageTag']?.toString(),
      people: [
        for (final p in (j['People'] as List? ?? const []))
          if (p is Map) Person.fromJson(p.cast<String, dynamic>()),
      ],
    );
  }
}

class EmbyStream {
  const EmbyStream({
    required this.index,
    required this.type,
    this.codec,
    this.language,
    this.displayTitle,
    this.title,
    this.isExternal = false,
    this.isDefault = false,
    this.deliveryUrl,
    this.deliveryMethod,
  });

  final int index;

  /// Video / Audio / Subtitle
  final String type;
  final String? codec;
  final String? language;
  final String? displayTitle;
  final String? title;
  final bool isExternal;
  final bool isDefault;
  final String? deliveryUrl;
  final String? deliveryMethod;

  String get label =>
      displayTitle ??
      title ??
      [language, codec].where((e) => e != null && e.isNotEmpty).join(' · ');

  factory EmbyStream.fromJson(Map<String, dynamic> j) => EmbyStream(
    index: (j['Index'] as num?)?.toInt() ?? 0,
    type: j['Type']?.toString() ?? '',
    codec: j['Codec']?.toString(),
    language: j['Language']?.toString(),
    displayTitle: j['DisplayTitle']?.toString(),
    title: j['Title']?.toString(),
    isExternal: j['IsExternal'] == true,
    isDefault: j['IsDefault'] == true,
    deliveryUrl: j['DeliveryUrl']?.toString(),
    deliveryMethod: j['DeliveryMethod']?.toString(),
  );
}

class PlaybackSource {
  const PlaybackSource({
    required this.mediaSourceId,
    required this.streamUrl,
    required this.playMethod,
    this.playSessionId,
    this.container,
    this.streams = const [],
  });

  final String mediaSourceId;
  final String streamUrl;

  /// DirectPlay / DirectStream / Transcode
  final String playMethod;
  final String? playSessionId;
  final String? container;
  final List<EmbyStream> streams;

  List<EmbyStream> get externalSubtitles => streams
      .where((s) => s.type == 'Subtitle' && s.isExternal)
      .toList(growable: false);
}

String formatDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}


class Person {
  const Person({required this.id, required this.name, this.role, this.type});

  factory Person.fromJson(Map<String, dynamic> j) => Person(
    id: j['Id']?.toString() ?? '',
    name: j['Name']?.toString() ?? '',
    role: j['Role']?.toString(),
    type: j['Type']?.toString(),
  );

  final String id;
  final String name;
  final String? role;
  final String? type;
}
