import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

/// 番号 subtitle lookup via SubtitleCat, ported from the owner's
/// HGhubX subtitle module (subtitleCore.ts): detect 番号 from the
/// title, search subtitlecat.com, parse entry pages for Chinese
/// .srt variants, prefer Simplified over Traditional, human/original
/// over machine translation, then downloads and thumbs.

class SubtitleCandidate {
  const SubtitleCandidate({
    required this.title,
    required this.srtPath,
    required this.language,
    required this.machineTranslated,
    required this.downloads,
    required this.thumbsUp,
    required this.thumbsDown,
  });

  final String title;
  final String srtPath;

  /// zh-CN or zh-TW
  final String language;
  final bool machineTranslated;
  final int downloads;
  final int thumbsUp;
  final int thumbsDown;

  String get url => 'https://subtitlecat.com$srtPath';

  double get score {
    var value = math.log(downloads + 1) / math.ln10 * 12;
    value += (thumbsUp - thumbsDown) * 2;
    if (!machineTranslated) value += 30;
    return value;
  }
}

class _SearchEntry {
  const _SearchEntry({
    required this.entryPath,
    required this.stem,
    required this.title,
    required this.downloads,
    required this.thumbsUp,
    required this.thumbsDown,
  });

  final String entryPath;
  final String stem;
  final String title;
  final int downloads;
  final int thumbsUp;
  final int thumbsDown;
}

/// Detect a 番号 (e.g. XXX-001) inside a title or filename.
/// Handles XXX-001 / XXX_001 / XXX 001 / XXX001 and leading-digit
/// studio prefixes like 300MAAN-001.
String? detectCode(String text) {
  if (text.isEmpty) return null;
  final upper = text.toUpperCase();
  const rejectPrefix = {
    'H',
    'X',
    'HD',
    'FHD',
    'UHD',
    'MP',
    'WEB',
    'DL',
    'AAC',
    'HEVC',
    'AVC',
  };
  final sep = RegExp(
    r'(?<![A-Z0-9])([0-9]{0,4}[A-Z]{2,10})[-_ ](\d{2,6})(?![0-9])',
  );
  for (final m in sep.allMatches(upper)) {
    final prefix = m.group(1)!;
    final digits = m.group(2)!;
    if (rejectPrefix.contains(prefix.replaceFirst(RegExp(r'^\d+'), ''))) {
      continue;
    }
    if (RegExp(r'^(360|480|540|720|1080|1440|2160|4320)$').hasMatch(digits)) {
      continue;
    }
    if (RegExp(r'^(19|20)\d{2}$').hasMatch(digits) && prefix.length <= 2) {
      continue;
    }
    return '$prefix-$digits';
  }
  final glued = RegExp(r'(?<![A-Z0-9])([A-Z]{3,10})(\d{3,5})(?![0-9A-Z])');
  for (final m in glued.allMatches(upper)) {
    final prefix = m.group(1)!;
    final digits = m.group(2)!;
    if (rejectPrefix.contains(prefix)) continue;
    if (prefix.endsWith('P') &&
        RegExp(r'^(720|1080|2160)$').hasMatch(digits)) {
      continue;
    }
    return '$prefix-$digits';
  }
  return null;
}

String _cleanHtml(String raw) {
  return raw
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

int _parseCount(String? raw) {
  if (raw == null) return 0;
  return int.tryParse(raw.replaceAll(RegExp(r'[,_ ]'), '')) ?? 0;
}

List<_SearchEntry> _parseSearchEntries(String html) {
  final entries = <_SearchEntry>[];
  final seen = <String>{};
  final linkRe = RegExp(
    r'<a[^>]+href="(?:https?://[^"/]+)?/?(subs/(\d+)/([^"]+)\.html)"[^>]*>([\s\S]*?)</a>',
    caseSensitive: false,
  );

  void consume(String chunk) {
    final m = linkRe.firstMatch(chunk);
    if (m == null) return;
    final entryPath = '/${m.group(1)}';
    if (!seen.add(entryPath)) return;
    var stem = m.group(3)!;
    try {
      stem = Uri.decodeComponent(stem);
    } catch (_) {
      // keep raw
    }
    final cells = RegExp(
      r'<td[^>]*>([\s\S]*?)</td>',
      caseSensitive: false,
    ).allMatches(chunk).map((c) => _cleanHtml(c.group(1)!)).toList();
    var downloads = 0;
    for (final cell in cells.skip(1)) {
      final num = RegExp(r'^([\d,]+)$').firstMatch(cell);
      if (num != null) {
        downloads = math.max(downloads, _parseCount(num.group(1)));
      }
    }
    final up =
        RegExp(
          r'fa-thumbs-up[^<]*</i>\s*([\d,]+)',
          caseSensitive: false,
        ).firstMatch(chunk) ??
        RegExp(
          r'thumbs-up[\s\S]{0,80}?([\d,]+)',
          caseSensitive: false,
        ).firstMatch(chunk);
    final down =
        RegExp(
          r'fa-thumbs-down[^<]*</i>\s*([\d,]+)',
          caseSensitive: false,
        ).firstMatch(chunk) ??
        RegExp(
          r'thumbs-down[\s\S]{0,80}?([\d,]+)',
          caseSensitive: false,
        ).firstMatch(chunk);
    final title = _cleanHtml(m.group(4)!);
    entries.add(
      _SearchEntry(
        entryPath: entryPath,
        stem: stem,
        title: title.isEmpty ? stem : title,
        downloads: downloads,
        thumbsUp: _parseCount(up?.group(1)),
        thumbsDown: _parseCount(down?.group(1)),
      ),
    );
  }

  var matchedRow = false;
  for (final row in RegExp(
    r'<tr[^>]*>([\s\S]*?)</tr>',
    caseSensitive: false,
  ).allMatches(html)) {
    if (linkRe.hasMatch(row.group(1)!)) {
      matchedRow = true;
      consume(row.group(1)!);
    }
  }
  if (!matchedRow) {
    for (final a in RegExp(
      r'<a[^>]+href="(?:https?://[^"/]+)?/?subs/\d+/[^"]+\.html"[^>]*>[\s\S]*?</a>',
      caseSensitive: false,
    ).allMatches(html)) {
      consume(a.group(0)!);
    }
  }
  return entries;
}

final _simplifiedHint = RegExp(
  r'(chs|zh[-_. ]?hans|zh[-_. ]?cn|简体|簡體中文|简中)',
  caseSensitive: false,
);
final _traditionalHint = RegExp(
  r'(cht|zh[-_. ]?hant|zh[-_. ]?tw|zh[-_. ]?hk|繁体|繁體|繁中)',
  caseSensitive: false,
);

List<SubtitleCandidate> _parseEntryVariants(String html, _SearchEntry entry) {
  final out = <SubtitleCandidate>[];
  final seen = <String>{};
  for (final m in RegExp(
    r'href="(/subs/\d+/[^"]+\.srt)"',
    caseSensitive: false,
  ).allMatches(html)) {
    final srtPath = m.group(1)!;
    if (!seen.add(srtPath)) continue;
    var fileName = srtPath.split('/').last;
    try {
      fileName = Uri.decodeComponent(fileName);
    } catch (_) {
      // keep raw
    }
    final variantStem = fileName.replaceFirst(
      RegExp(r'\.srt$', caseSensitive: false),
      '',
    );
    if (!variantStem.startsWith(entry.stem)) continue;
    final suffix = variantStem.substring(entry.stem.length);
    final lower = suffix.toLowerCase();
    var machineTranslated = false;
    final String language;
    final langMatch = RegExp(r'-zh-(cn|tw|hant|hans)$').firstMatch(lower);
    if (langMatch != null) {
      final tag = langMatch.group(1)!;
      language = (tag == 'cn' || tag == 'hans') ? 'zh-CN' : 'zh-TW';
      final chain = lower.substring(0, langMatch.start);
      machineTranslated =
          RegExp(r'-[a-z]{2,3}(-[a-z]{2,4})?$').hasMatch(chain) &&
          !chain.endsWith('-orig');
    } else if (lower.endsWith('-orig') || lower.isEmpty) {
      if (_simplifiedHint.hasMatch(entry.stem) &&
          !_traditionalHint.hasMatch(entry.stem)) {
        language = 'zh-CN';
      } else if (_traditionalHint.hasMatch(entry.stem) &&
          !_simplifiedHint.hasMatch(entry.stem)) {
        language = 'zh-TW';
      } else {
        continue;
      }
    } else {
      continue;
    }
    out.add(
      SubtitleCandidate(
        title: entry.title,
        srtPath: srtPath,
        language: language,
        machineTranslated: machineTranslated,
        downloads: entry.downloads,
        thumbsUp: entry.thumbsUp,
        thumbsDown: entry.thumbsDown,
      ),
    );
  }
  return out;
}

class SubtitleCat {
  SubtitleCat({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _timeout = Duration(seconds: 15);
  static const _headers = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
  };

  Future<String?> _get(String url) async {
    try {
      final res = await _client
          .get(Uri.parse(url), headers: _headers)
          .timeout(_timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      return res.body;
    } catch (_) {
      return null;
    }
  }

  /// Search candidates for a 番号, ranked best-first. Simplified pool
  /// wins outright; Traditional only when no Simplified exists.
  Future<List<SubtitleCandidate>> search(String code) async {
    final html = await _get(
      'https://subtitlecat.com/index.php?search=${Uri.encodeQueryComponent(code)}',
    );
    if (html == null) return const [];
    final entries = _parseSearchEntries(html).take(8).toList();
    final candidates = <SubtitleCandidate>[];
    for (final entry in entries) {
      final entryHtml = await _get('https://subtitlecat.com${entry.entryPath}');
      if (entryHtml == null) continue;
      candidates.addAll(_parseEntryVariants(entryHtml, entry));
    }
    final pool = candidates.any((c) => c.language == 'zh-CN')
        ? candidates.where((c) => c.language == 'zh-CN').toList()
        : candidates;
    pool.sort((a, b) => b.score.compareTo(a.score));
    return pool;
  }

  Future<SubtitleCandidate?> bestForTitle(String title) async {
    final code = detectCode(title);
    if (code == null) return null;
    final results = await search(code);
    return results.isEmpty ? null : results.first;
  }

  /// Download the .srt to a local file. mpv opening the https URL
  /// directly fails on some builds (TLS/UA), and that error must
  /// never take the video down with it.
  Future<String?> downloadTo(SubtitleCandidate candidate, Directory dir) async {
    try {
      final res = await _client
          .get(Uri.parse(candidate.url), headers: _headers)
          .timeout(_timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      if (res.bodyBytes.isEmpty) return null;
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final name = candidate.srtPath.split('/').last;
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      await file.writeAsBytes(res.bodyBytes);
      return file.path;
    } catch (_) {
      return null;
    }
  }
}
