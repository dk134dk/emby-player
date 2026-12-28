import 'dart:async';
import 'dart:io' show Directory, File, Platform;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import 'emby_api.dart';
import 'models.dart';
import 'portable_store.dart';
import 'subtitle_cat.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.api, required this.item});

  final EmbyApi api;
  final MediaItem item;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late final Player _player = Player();
  // On Windows pin the zero-copy D3D11VA decoder. The default `auto`
  // can pick a copy-back path (d3d11va-copy / dxva2-copy) that uploads
  // every frame through the GPU again and drops frames on weaker GPUs.
  // Other platforms keep their platform default (Android: mediacodec).
  late final VideoController _controller = VideoController(
    _player,
    configuration: VideoControllerConfiguration(hwdec: _hwdecMode()),
  );

  /// Decoder mode from Settings: auto / hard / hard-copy / soft.
  /// Default is hard (zero-copy d3d11va on Windows, mediacodec on
  /// Android) because auto can pick a copy-back path that drops
  /// frames on Intel iGPUs.
  static String? _hwdecMode() {
    final mode = PortableStore.getStringSync('decoder_mode') ?? 'hard';
    switch (mode) {
      case 'soft':
        return 'no';
      case 'auto':
        return 'auto-safe';
      case 'hard-copy':
        if (Platform.isWindows) return 'd3d11va-copy';
        if (Platform.isAndroid) return 'mediacodec-copy';
        return 'auto-copy';
      case 'hard':
      default:
        if (Platform.isWindows) return 'd3d11va';
        if (Platform.isAndroid) return 'mediacodec';
        return 'auto';
    }
  }

  PlaybackSource? _source;
  String? _error;
  bool _started = false;
  Timer? _progressTimer;
  double _rate = 1.0;
  StreamSubscription<String>? _errorSub;
  bool _showStats = false;
  // media_kit renders subtitles in Flutter (SubtitleView), NOT via
  // mpv's sub-* properties, so style must be passed to Video widget.
  double _subFontSize = 60;
  double _subBottom = 48;
  double _subDelay = 0;
  bool _subBold = true;
  double _subOpacity = 1.0;
  double _subBorder = 2;
  String _subColor = 'FFFFFF';
  String _subBgColor = '000000';
  double _subBgOpacity = 0;
  String? _subFont;
  Timer? _statsTimer;
  Map<String, String> _stats = const {};
  // Immersive chrome: top bar auto-hides, mouse move / tap brings it
  // back. Low-frequency actions live in the "more" sheet, mirroring
  // the owner's HGhubX layout (subtitle/audio/speed stay visible).
  bool _chromeVisible = true;
  Timer? _chromeTimer;
  BoxFit _fit = BoxFit.contain;
  Timer? _sleepTimer;
  int? _sleepMinutes;
  // Gesture / shortcut settings (Settings page, portable store).
  double _seekStep = 10;
  bool _doubleTapSeek = true;
  bool _swipeSeek = true;
  bool _verticalGesture = true;
  String _singleTapAction = 'chrome';
  String _doubleTapCenter = 'playpause';
  String? _hud;
  Timer? _hudTimer;
  Offset? _doubleTapPos;
  double _dragSeekSeconds = 0;
  bool _muted = false;
  double _brightness = 0;

  void _showHud(String text) {
    if (!mounted) return;
    setState(() => _hud = text);
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _hud = null);
    });
  }

  Future<void> _seekBy(double seconds) async {
    final target = _player.state.position +
        Duration(milliseconds: (seconds * 1000).round());
    final duration = _player.state.duration;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (duration > Duration.zero && target > duration
            ? duration
            : target);
    await _player.seek(clamped);
    _showHud(
      '${seconds >= 0 ? '+' : ''}${seconds.round()}s  '
      '${formatDuration(clamped)} / ${formatDuration(duration)}',
    );
  }

  Future<void> _togglePlay() async {
    await _player.playOrPause();
    _showHud(_player.state.playing ? '播放' : '暂停');
  }

  Future<void> _toggleFullscreen() async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final full = await windowManager.isFullScreen();
      await windowManager.setFullScreen(!full);
    } else {
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
      );
    }
  }

  Future<void> _loadGestureSettings() async {
    final step = await PortableStore.getDouble('seek_step');
    final dt = await PortableStore.getString('gesture_double_tap_seek');
    final swipe = await PortableStore.getString('gesture_swipe_seek');
    final vertical = await PortableStore.getString('gesture_vertical');
    final single = await PortableStore.getString('single_tap_action');
    final center = await PortableStore.getString('double_tap_center');
    if (!mounted) return;
    setState(() {
      _seekStep = step ?? 10;
      _doubleTapSeek = dt != 'off';
      _swipeSeek = swipe != 'off';
      _verticalGesture = vertical != 'off';
      _singleTapAction = single ?? 'chrome';
      _doubleTapCenter = center ?? 'playpause';
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.keyK) {
      unawaited(_togglePlay());
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.keyJ) {
      unawaited(_seekBy(-_seekStep));
    } else if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.keyL) {
      unawaited(_seekBy(_seekStep));
    } else if (key == LogicalKeyboardKey.arrowUp) {
      final v = (_player.state.volume + 5).clamp(0, 100).toDouble();
      unawaited(_player.setVolume(v));
      _showHud('音量 ${v.round()}');
    } else if (key == LogicalKeyboardKey.arrowDown) {
      final v = (_player.state.volume - 5).clamp(0, 100).toDouble();
      unawaited(_player.setVolume(v));
      _showHud('音量 ${v.round()}');
    } else if (key == LogicalKeyboardKey.keyF ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      unawaited(_toggleFullscreen());
    } else if (key == LogicalKeyboardKey.escape) {
      unawaited(() async {
        if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
          if (await windowManager.isFullScreen()) {
            await windowManager.setFullScreen(false);
          }
        }
      }());
    } else if (key == LogicalKeyboardKey.keyM) {
      _muted = !_muted;
      unawaited(_player.setVolume(_muted ? 0 : 60));
      _showHud(_muted ? '静音' : '取消静音');
    } else if (key == LogicalKeyboardKey.bracketLeft) {
      _rate = (_rate - 0.25).clamp(0.25, 5);
      unawaited(_player.setRate(_rate));
      _showHud('倍速 ${_rate}x');
    } else if (key == LogicalKeyboardKey.bracketRight) {
      _rate = (_rate + 0.25).clamp(0.25, 5);
      unawaited(_player.setRate(_rate));
      _showHud('倍速 ${_rate}x');
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _pokeChrome() {
    if (!_chromeVisible && mounted) setState(() => _chromeVisible = true);
    _chromeTimer?.cancel();
    _chromeTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _chromeVisible = false);
    });
  }

  void _setSleep(int? minutes) {
    _sleepTimer?.cancel();
    setState(() => _sleepMinutes = minutes);
    if (minutes != null) {
      _sleepTimer = Timer(Duration(minutes: minutes), () {
        _player.pause();
      });
    }
  }

  Future<void> _showSubtitleSettings() async {
    await _showMenuPanel(
      (panelContext) => StatefulBuilder(
        builder: (context, setPanelState) {
          void update(void Function() fn) {
            fn();
            setPanelState(() {});
            if (mounted) setState(() {});
          }

          Widget sliderRow(
            String label,
            double value,
            double min,
            double max,
            String display,
            ValueChanged<double> onChanged,
            VoidCallback onDone,
          ) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(label)),
                      Text(display,
                          style: const TextStyle(color: Colors.white60)),
                    ],
                  ),
                  Slider(
                    value: value.clamp(min, max),
                    min: min,
                    max: max,
                    activeColor: Colors.white,
                    onChanged: (v) => update(() => onChanged(v)),
                    onChangeEnd: (_) => onDone(),
                  ),
                ],
              ),
            );
          }

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(title: Text('字幕设置')),
                sliderRow(
                  '字幕大小',
                  _subFontSize,
                  50,
                  100,
                  '${_subFontSize.round()}',
                  (v) => _subFontSize = v,
                  () => PortableStore.setValue('sub_font_size', _subFontSize),
                ),
                sliderRow(
                  '字幕位置（底部距离）',
                  _subBottom,
                  0,
                  200,
                  '${_subBottom.round()}',
                  (v) => _subBottom = v,
                  () => PortableStore.setValue('sub_bottom', _subBottom),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                  child: Row(
                    children: [
                      const Expanded(child: Text('字幕同步')),
                      IconButton(
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: () => update(() {
                          _subDelay -= 0.5;
                          _applySubDelay();
                        }),
                      ),
                      Text('${_subDelay.toStringAsFixed(1)}s'),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: () => update(() {
                          _subDelay += 0.5;
                          _applySubDelay();
                        }),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          );
        },
      ),
    );
    _pokeChrome();
  }

  void _applySubDelay() {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      platform.setProperty('sub-delay', _subDelay.toStringAsFixed(1));
    }
  }

  Future<void> _showMoreMenu() async {
    _chromeTimer?.cancel();
    await _showMenuPanel(
      (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('更多')),
            ListTile(
              leading: const Icon(Icons.subtitles_outlined),
              title: const Text('字幕设置'),
              subtitle: const Text('字号 / 位置 / 同步延迟，实时生效'),
              onTap: () {
                Navigator.pop(sheetContext);
                _showSubtitleSettings();
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(_showStats ? '关闭播放诊断' : '播放诊断'),
              onTap: () {
                Navigator.pop(sheetContext);
                _toggleStats();
              },
            ),
            ListTile(
              leading: const Icon(Icons.aspect_ratio_outlined),
              title: const Text('画面尺寸'),
              subtitle: Text(switch (_fit) {
                BoxFit.contain => '适应',
                BoxFit.cover => '裁切填满',
                _ => '拉伸填满',
              }),
              onTap: () {
                setState(() {
                  _fit = switch (_fit) {
                    BoxFit.contain => BoxFit.cover,
                    BoxFit.cover => BoxFit.fill,
                    _ => BoxFit.contain,
                  };
                });
                Navigator.pop(sheetContext);
              },
            ),
            for (final m in [15, 30, 60])
              ListTile(
                leading: Icon(
                  _sleepMinutes == m
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text('睡眠定时 $m 分钟'),
                onTap: () {
                  _setSleep(m);
                  Navigator.pop(sheetContext);
                },
              ),
            if (_sleepMinutes != null)
              ListTile(
                leading: const Icon(Icons.timer_off_outlined),
                title: const Text('取消睡眠定时'),
                onTap: () {
                  _setSleep(null);
                  Navigator.pop(sheetContext);
                },
              ),
          ],
        ),
      ),
    );
    _pokeChrome();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadGestureSettings());
    unawaited(_loadSubtitleStyle());
    // libmpv reports open/decode failures asynchronously; without this
    // a dead remote .strm just shows a black screen forever.
    _errorSub = _player.stream.error.listen((e) {
      if (!mounted || e.isEmpty) return;
      // Subtitle/external-file failures are non-fatal: mpv keeps
      // playing video+audio, so never swap the video for an error
      // screen because a subtitle could not be opened.
      final lower = e.toLowerCase();
      if (lower.contains('external file') ||
          lower.contains('subtitle') ||
          lower.contains('.srt') ||
          lower.contains('.ass') ||
          lower.contains('.vtt')) {
        _showHud('字幕加载失败，已跳过');
        return;
      }
      if (!_started) setState(() => _error = '播放失败：$e');
    });
    _pokeChrome();
    _init();
  }

  /// Low-cost rendering + network cache tuning. The expensive defaults
  /// (high-quality scalers, debanding) buy little on a TV-distance
  /// picture but can saturate an integrated GPU and drop frames.
  Future<void> _loadSubtitleStyle() async {
    final size = await PortableStore.getDouble('sub_font_size');
    final opacity = await PortableStore.getDouble('sub_opacity');
    final border = await PortableStore.getDouble('sub_border_size');
    final color = await PortableStore.getString('sub_color');
    final bgColor = await PortableStore.getString('sub_bg_color');
    final bgOpacity = await PortableStore.getDouble('sub_bg_opacity');
    final bottom = await PortableStore.getDouble('sub_bottom');
    final bold = await PortableStore.getString('sub_bold');
    var font = await PortableStore.getString('sub_font');
    // Custom font file must be registered with Flutter's FontLoader;
    // mpv's sub-fonts-dir does nothing for Flutter-rendered subtitles.
    final fontFile = await PortableStore.getString('sub_font_file');
    if (fontFile != null && fontFile.isNotEmpty) {
      try {
        final bytes = await File(fontFile).readAsBytes();
        final loader = FontLoader('CustomSubFont')
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
        font = 'CustomSubFont';
      } catch (_) {
        // Fall back to system font choice.
      }
    }
    if (!mounted) return;
    setState(() {
      if (size != null) _subFontSize = size;
      if (opacity != null) _subOpacity = opacity;
      if (border != null) _subBorder = border;
      if (color != null) _subColor = color;
      if (bgColor != null) _subBgColor = bgColor;
      if (bgOpacity != null) _subBgOpacity = bgOpacity;
      if (bottom != null) _subBottom = bottom;
      _subBold = bold != 'off';
      _subFont = font;
    });
  }

  Color _hexColor(String hex, double opacity) {
    final v = int.tryParse(hex, radix: 16) ?? 0xFFFFFF;
    return Color(0xFF000000 | v).withValues(alpha: opacity.clamp(0, 1));
  }

  Future<void> _applyMpvTuning() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    // Tuned for Intel iGPUs (10th gen+): zero-copy QuickSync decode,
    // cheap bilinear scaling, no expensive post-processing.
    const props = {
      'd3d11va-zero-copy': 'yes',
      'scale': 'bilinear',
      'cscale': 'bilinear',
      'dscale': 'bilinear',
      'deband': 'no',
      'interpolation': 'no',
      'video-sync': 'audio',
      'cache': 'yes',
      'demuxer-max-bytes': '64MiB',
      'demuxer-max-back-bytes': '32MiB',
      'demuxer-readahead-secs': '20',
      'hr-seek': 'yes',
      'network-timeout': '30',
    };
    for (final e in props.entries) {
      try {
        await platform.setProperty(e.key, e.value);
      } catch (_) {
        // Tuning is best-effort; an unsupported property must not
        // block playback.
      }
    }
    // User mpv.conf (Settings → mpv 配置) applied last so it wins.
    // Window/OSC/OSD options don't apply to embedded libmpv and are
    // ignored by mpv or fail silently here.
    try {
      final conf = await PortableStore.readMpvConf();
      if (conf != null) {
        for (final rawLine in conf.split('\n')) {
          final line = rawLine.trim();
          if (line.isEmpty || line.startsWith('#')) continue;
          final eq = line.indexOf('=');
          if (eq <= 0) continue;
          final key = line.substring(0, eq).trim();
          var value = line.substring(eq + 1).trim();
          if (value.length >= 2 &&
              value.startsWith('"') &&
              value.endsWith('"')) {
            value = value.substring(1, value.length - 1);
          }
          try {
            await platform.setProperty(key, value);
          } catch (_) {
            // Unsupported in embedded mode; skip.
          }
        }
      }
    } catch (_) {
      // A broken mpv.conf must not block playback.
    }
    // Subtitle style from Settings wins over mpv.conf.
    // ASS subtitles ignore sub-font-size/sub-color unless the style
    // is forced over the script's own styling.
    try {
      await platform.setProperty('sub-ass-override', 'force');
      final size = await PortableStore.getDouble('sub_font_size');
      final opacity = await PortableStore.getDouble('sub_opacity');
      final border = await PortableStore.getDouble('sub_border_size');
      final font = await PortableStore.getString('sub_font');
      if (size != null) {
        await platform.setProperty('sub-font-size', size.round().toString());
      }
      final color = await PortableStore.getString('sub_color') ?? 'FFFFFF';
      final alpha = ((opacity ?? 1.0).clamp(0.1, 1.0) * 255).round();
      await platform.setProperty(
        'sub-color',
        '#${alpha.toRadixString(16).padLeft(2, '0')}$color',
      );
      final bgColor =
          await PortableStore.getString('sub_bg_color') ?? '000000';
      final bgOpacity =
          await PortableStore.getDouble('sub_bg_opacity') ?? 0;
      final bgAlpha = (bgOpacity.clamp(0, 1.0) * 255).round();
      await platform.setProperty(
        'sub-back-color',
        '#${bgAlpha.toRadixString(16).padLeft(2, '0')}$bgColor',
      );
      if (border != null) {
        await platform.setProperty(
          'sub-border-size',
          border.toStringAsFixed(1),
        );
      }
      if (font != null && font.isNotEmpty) {
        await platform.setProperty('sub-font', font);
      }
      final fontFile = await PortableStore.getString('sub_font_file');
      if (fontFile != null && fontFile.isNotEmpty) {
        final dir = fontFile.substring(
          0,
          fontFile.lastIndexOf(Platform.pathSeparator),
        );
        await platform.setProperty('sub-fonts-dir', dir);
      }
    } catch (_) {
      // Style is best-effort.
    }
  }

  /// Language preference score: simplified Chinese first, then
  /// traditional, then any Chinese, then English (owner's habit
  /// from HGhubX subtitle selection).
  int _langScore(String? language, String? title) {
    final text = '${language ?? ''} ${title ?? ''}'.toLowerCase();
    if (text.contains('简体') ||
        text.contains('简中') ||
        text.contains('chs') ||
        text.contains('zh-hans') ||
        text.contains('zh_hans') ||
        text.contains('sc')) {
      return 100;
    }
    if (text.contains('繁体') ||
        text.contains('繁中') ||
        text.contains('cht') ||
        text.contains('zh-hant') ||
        text.contains('zh_hant') ||
        text.contains('tc')) {
      return 80;
    }
    if (text.contains('中文') ||
        text.contains('chi') ||
        text.contains('zho') ||
        text.contains('zh')) {
      return 60;
    }
    if (text.contains('eng') || text.contains('en')) return 10;
    return 0;
  }

  /// Auto-select Chinese subtitle/audio after opening. Embedded
  /// tracks first; if no Chinese embedded subtitle, load the best
  /// external subtitle from the server.
  Future<void> _autoSelectTracks(PlaybackSource source) async {
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    try {
      final audioTracks = _player.state.tracks.audio
          .where((t) => t.id != 'no' && t.id != 'auto')
          .toList();
      AudioTrack? bestAudio;
      var bestAudioScore = 0;
      for (final t in audioTracks) {
        final score = _langScore(t.language, t.title);
        if (score > bestAudioScore) {
          bestAudioScore = score;
          bestAudio = t;
        }
      }
      if (bestAudio != null && bestAudioScore >= 60) {
        await _player.setAudioTrack(bestAudio);
      }

      final subTracks = _player.state.tracks.subtitle
          .where((t) => t.id != 'no' && t.id != 'auto')
          .toList();
      SubtitleTrack? bestSub;
      var bestSubScore = 0;
      for (final t in subTracks) {
        final score = _langScore(t.language, t.title);
        if (score > bestSubScore) {
          bestSubScore = score;
          bestSub = t;
        }
      }
      if (bestSub != null && bestSubScore >= 60) {
        await _player.setSubtitleTrack(bestSub);
        return;
      }
      EmbyStream? bestExternal;
      var bestExternalScore = 0;
      for (final stream in source.externalSubtitles) {
        final score = _langScore(stream.language, stream.label);
        if (score > bestExternalScore) {
          bestExternalScore = score;
          bestExternal = stream;
        }
      }
      if (bestExternal != null && bestExternalScore >= 60) {
        await _player.setSubtitleTrack(
          SubtitleTrack.uri(
            widget.api.externalSubtitleUrl(
              widget.item.id,
              source,
              bestExternal,
            ),
            title: bestExternal.label,
            language: bestExternal.language,
          ),
        );
        return;
      }
      // No Chinese subtitle on the server: try 番号 lookup on
      // SubtitleCat (same behaviour as the owner's HGhubX).
      final autoSub = await PortableStore.getString('auto_subtitle');
      if (autoSub == 'off') return;
      final title = widget.item.seriesName == null
          ? widget.item.name
          : '${widget.item.seriesName} ${widget.item.name}';
      final cat = SubtitleCat();
      final candidate = await cat.bestForTitle(title);
      if (candidate != null && mounted) {
        final cacheDir = PortableStore.dataDir == null
            ? Directory.systemTemp
            : Directory(
                '${PortableStore.dataDir!.path}${Platform.pathSeparator}subtitles',
              );
        final localPath = await cat.downloadTo(candidate, cacheDir);
        if (localPath != null && mounted) {
          await _player.setSubtitleTrack(
            SubtitleTrack.uri(
              localPath,
              title: 'SubtitleCat ${candidate.language}',
              language: candidate.language,
            ),
          );
        }
      }
    } catch (_) {
      // Auto-selection is best-effort; manual menus still work.
    }
  }

  Future<void> _refreshStats() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    const keys = [
      'hwdec-current',
      'video-codec',
      'width',
      'height',
      'container-fps',
      'frame-drop-count',
      'decoder-frame-drop-count',
      'demuxer-cache-duration',
      'sub-font-size',
      'sub-color',
    ];
    final next = <String, String>{};
    for (final k in keys) {
      try {
        next[k] = await platform.getProperty(k);
      } catch (_) {
        next[k] = '-';
      }
    }
    if (mounted && _showStats) setState(() => _stats = next);
  }

  void _toggleStats() {
    setState(() => _showStats = !_showStats);
    _statsTimer?.cancel();
    if (_showStats) {
      _refreshStats();
      _statsTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _refreshStats(),
      );
    }
  }

  Future<void> _init() async {
    try {
      final source = await widget.api.playbackInfo(widget.item.id);
      if (!mounted) return;
      _source = source;
      await _applyMpvTuning();
      final start = widget.item.hasResume ? widget.item.resumePosition : null;
      await _player.open(Media(source.streamUrl, start: start), play: true);
      // Re-apply after open: loading media can reset subtitle style
      // properties, which made Settings style appear ineffective.
      await _applyMpvTuning();
      final defaultRate = await PortableStore.getDouble('default_rate') ?? 1.0;
      if (defaultRate != 1.0) await _player.setRate(defaultRate);
      final defaultVolume = await PortableStore.getDouble('default_volume');
      if (defaultVolume != null) {
        await _player.setVolume(defaultVolume.clamp(0, 100));
      }
      // Tracks populate asynchronously after open; wait for them
      // or embedded subtitle auto-selection sees an empty list.
      unawaited(() async {
        try {
          await _player.stream.tracks
              .firstWhere((t) => t.subtitle.isNotEmpty)
              .timeout(const Duration(seconds: 8));
        } catch (_) {}
        await _autoSelectTracks(source);
      }());
      _started = true;
      await widget.api.reportStart(
        widget.item.id,
        source,
        start ?? Duration.zero,
      );
      _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        _reportProgress();
      });
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  void _reportProgress() {
    final source = _source;
    if (source == null || !_started) return;
    widget.api.reportProgress(
      widget.item.id,
      source,
      _player.state.position,
      isPaused: !_player.state.playing,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _reportProgress();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressTimer?.cancel();
    _statsTimer?.cancel();
    _chromeTimer?.cancel();
    _sleepTimer?.cancel();
    _errorSub?.cancel();
    final source = _source;
    if (source != null && _started) {
      // Fire-and-forget: dispose() cannot await, and the report is
      // best-effort by design (see EmbyApi._report).
      widget.api.reportStopped(widget.item.id, source, _player.state.position);
    }
    _player.dispose();
    super.dispose();
  }

  String _trackLabel(String? title, String? language, String id) {
    final parts = [
      if (title != null && title.isNotEmpty) title,
      if (language != null && language.isNotEmpty) language,
    ];
    return parts.isEmpty ? '轨道 $id' : parts.join(' · ');
  }

  /// Hills-style menu: right-side panel on desktop, bottom sheet
  /// on phones.
  Future<void> _showMenuPanel(Widget Function(BuildContext) builder) {
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    if (!isDesktop) {
      return showModalBottomSheet<void>(
        context: context,
        backgroundColor: const Color(0xFF14181F),
        builder: builder,
      );
    }
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'menu',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (dialogContext, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: const Color(0xFF14181F),
          child: SizedBox(
            width: 400,
            height: double.infinity,
            child: SafeArea(child: builder(dialogContext)),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) => SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOut)),
        child: child,
      ),
    );
  }

  Future<void> _showSubtitleMenu() async {
    final source = _source;
    final tracks = _player.state.tracks.subtitle;
    final current = _player.state.track.subtitle;
    await _showMenuPanel(
      (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('字幕')),
            ListTile(
              leading: Icon(
                current.id == 'no'
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: const Text('关闭字幕'),
              onTap: () {
                _player.setSubtitleTrack(SubtitleTrack.no());
                Navigator.pop(sheetContext);
              },
            ),
            for (final t in tracks.where((t) => t.id != 'no' && t.id != 'auto'))
              ListTile(
                leading: Icon(
                  current.id == t.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(_trackLabel(t.title, t.language, t.id)),
                subtitle: const Text('内嵌字幕'),
                onTap: () {
                  _player.setSubtitleTrack(t);
                  Navigator.pop(sheetContext);
                },
              ),
            if (source != null)
              for (final s in source.externalSubtitles)
                ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: Text(s.label.isEmpty ? '外挂字幕 ${s.index}' : s.label),
                  subtitle: const Text('外挂字幕（服务器）'),
                  onTap: () {
                    _player.setSubtitleTrack(
                      SubtitleTrack.uri(
                        widget.api.externalSubtitleUrl(
                          widget.item.id,
                          source,
                          s,
                        ),
                        title: s.label,
                        language: s.language,
                      ),
                    );
                    Navigator.pop(sheetContext);
                  },
                ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAudioMenu() async {
    final tracks = _player.state.tracks.audio;
    final current = _player.state.track.audio;
    await _showMenuPanel(
      (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('音轨')),
            for (final t in tracks.where((t) => t.id != 'no' && t.id != 'auto'))
              ListTile(
                leading: Icon(
                  current.id == t.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(_trackLabel(t.title, t.language, t.id)),
                onTap: () {
                  _player.setAudioTrack(t);
                  Navigator.pop(sheetContext);
                },
              ),
            if (tracks.where((t) => t.id != 'no' && t.id != 'auto').isEmpty)
              const ListTile(title: Text('暂无可选音轨（可能还在加载）')),
          ],
        ),
      ),
    );
  }

  Future<void> _showRateMenu() async {
    const rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 5.0];
    await _showMenuPanel(
      (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('倍速')),
            for (final r in rates)
              ListTile(
                leading: Icon(
                  _rate == r
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text('${r}x'),
                onTap: () {
                  _player.setRate(r);
                  setState(() => _rate = r);
                  Navigator.pop(sheetContext);
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: MouseRegion(
        onHover: (_) => _pokeChrome(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Colors.white,
                        size: 48,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              )
            else
              Video(
                controller: _controller,
                fit: _fit,
                controls: AdaptiveVideoControls,
                subtitleViewConfiguration: SubtitleViewConfiguration(
                  style: TextStyle(
                    fontSize: _subFontSize * 0.6,
                    height: 1.25,
                    color: _hexColor(_subColor, _subOpacity),
                    backgroundColor: _subBgOpacity > 0
                        ? _hexColor(_subBgColor, _subBgOpacity)
                        : Colors.transparent,
                    fontFamily: (_subFont == null || _subFont!.isEmpty)
                        ? null
                        : _subFont,
                    fontWeight: _subBold ? FontWeight.w700 : FontWeight.normal,
                    shadows: _subBorder <= 0
                        ? null
                        : [
                            for (final o in const [
                              Offset(1, 0),
                              Offset(-1, 0),
                              Offset(0, 1),
                              Offset(0, -1),
                            ])
                              Shadow(
                                offset: o * (_subBorder / 2),
                                color: Colors.black,
                                blurRadius: _subBorder,
                              ),
                          ],
                  ),
                  textAlign: TextAlign.center,
                  padding: EdgeInsets.fromLTRB(24, 0, 24, _subBottom),
                ),
              ),
            if (_source == null && _error == null)
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            if (_showStats)
              Positioned(
                left: 12,
                top: 76,
                child: Container(
                  padding: const EdgeInsets.all(10),
                  color: Colors.black54,
                  child: Text(
                    '硬解: ${_stats['hwdec-current'] ?? '-'}\n'
                    '编码: ${_stats['video-codec'] ?? '-'} '
                    '${_stats['width'] ?? '-'}x${_stats['height'] ?? '-'} '
                    '@${_stats['container-fps'] ?? '-'}fps\n'
                    '掉帧: 渲染 ${_stats['frame-drop-count'] ?? '-'} / '
                    '解码 ${_stats['decoder-frame-drop-count'] ?? '-'}\n'
                    '缓存: ${_stats['demuxer-cache-duration'] ?? '-'}s\n'
                    '字幕: 字号 ${_stats['sub-font-size'] ?? '-'} '
                    '颜色 ${_stats['sub-color'] ?? '-'}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            // Gesture layer (above video, below chrome; bottom strip
            // left free for the built-in control bar). Gestures never
            // wake the chrome, mirroring the owner's HGhubX habit.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              bottom: 96,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  return GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () {
                      if (_singleTapAction == 'playpause') {
                        unawaited(_togglePlay());
                      } else if (_chromeVisible) {
                        _chromeTimer?.cancel();
                        setState(() => _chromeVisible = false);
                      } else {
                        _pokeChrome();
                      }
                    },
                    onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
                    onDoubleTap: () {
                      // Desktop convention: double-click toggles
                      // fullscreen anywhere.
                      if (Platform.isWindows ||
                          Platform.isLinux ||
                          Platform.isMacOS) {
                        unawaited(_toggleFullscreen());
                        return;
                      }
                      final x = _doubleTapPos?.dx ?? width / 2;
                      if (_doubleTapSeek && x < width / 3) {
                        unawaited(_seekBy(-_seekStep));
                      } else if (_doubleTapSeek && x > width * 2 / 3) {
                        unawaited(_seekBy(_seekStep));
                      } else if (_doubleTapCenter == 'fullscreen') {
                        unawaited(_toggleFullscreen());
                      } else {
                        unawaited(_togglePlay());
                      }
                    },
                    onHorizontalDragStart: (_) => _dragSeekSeconds = 0,
                    onHorizontalDragUpdate: (d) {
                      if (!_swipeSeek) return;
                      // Full-width swipe = 6x the configured step.
                      _dragSeekSeconds +=
                          d.delta.dx / width * _seekStep * 6;
                      final target = _player.state.position +
                          Duration(
                            milliseconds:
                                (_dragSeekSeconds * 1000).round(),
                          );
                      _showHud(
                        '${_dragSeekSeconds >= 0 ? '+' : ''}'
                        '${_dragSeekSeconds.round()}s  '
                        '${formatDuration(target < Duration.zero ? Duration.zero : target)}',
                      );
                    },
                    onHorizontalDragEnd: (_) {
                      if (!_swipeSeek || _dragSeekSeconds == 0) return;
                      unawaited(_seekBy(_dragSeekSeconds));
                      _dragSeekSeconds = 0;
                    },
                    onVerticalDragUpdate: (d) {
                      if (!_verticalGesture) return;
                      final x = d.localPosition.dx;
                      if (x < width / 2) {
                        _brightness =
                            (_brightness - d.delta.dy * 0.2).clamp(-50, 50);
                        final platform = _player.platform;
                        if (platform is NativePlayer) {
                          unawaited(
                            platform.setProperty(
                              'brightness',
                              _brightness.round().toString(),
                            ),
                          );
                        }
                        _showHud('亮度 ${_brightness.round()}');
                      } else {
                        final v = (_player.state.volume -
                                d.delta.dy * 0.25)
                            .clamp(0, 100)
                            .toDouble();
                        unawaited(_player.setVolume(v));
                        _showHud('音量 ${v.round()}');
                      }
                    },
                  );
                },
              ),
            ),
            if (_hud != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _hud!,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            // Immersive top chrome: gradient scrim, auto-hides.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: AnimatedOpacity(
                opacity: _chromeVisible ? 1 : 0,
                duration: const Duration(milliseconds: 250),
                child: IgnorePointer(
                  ignoring: !_chromeVisible,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black87, Colors.transparent],
                      ),
                    ),
                    child: SafeArea(
                      bottom: false,
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(
                              Icons.arrow_back_rounded,
                              color: Colors.white,
                            ),
                            tooltip: '返回',
                            onPressed: () =>
                                Navigator.of(context).maybePop(),
                          ),
                          Expanded(
                            child: Text(
                              widget.item.seriesName == null
                                  ? widget.item.displayTitle
                                  : '${widget.item.seriesName} · ${widget.item.displayTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.subtitles_outlined,
                              color: Colors.white,
                            ),
                            tooltip: '字幕',
                            onPressed: _source == null
                                ? null
                                : _showSubtitleMenu,
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.audiotrack_outlined,
                              color: Colors.white,
                            ),
                            tooltip: '音轨',
                            onPressed: _source == null ? null : _showAudioMenu,
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.speed_outlined,
                              color: Colors.white,
                            ),
                            tooltip: '倍速',
                            onPressed: _source == null ? null : _showRateMenu,
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.more_horiz_rounded,
                              color: Colors.white,
                            ),
                            tooltip: '更多',
                            onPressed: _showMoreMenu,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
