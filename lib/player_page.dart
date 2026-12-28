import 'dart:async';
import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'emby_api.dart';
import 'models.dart';
import 'portable_store.dart';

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
    configuration: VideoControllerConfiguration(
      hwdec: Platform.isWindows ? 'd3d11va' : null,
    ),
  );

  PlaybackSource? _source;
  String? _error;
  bool _started = false;
  Timer? _progressTimer;
  double _rate = 1.0;
  StreamSubscription<String>? _errorSub;
  bool _showStats = false;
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

  Future<void> _showMoreMenu() async {
    _chromeTimer?.cancel();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF151D27),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('更多')),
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
    // libmpv reports open/decode failures asynchronously; without this
    // a dead remote .strm just shows a black screen forever.
    _errorSub = _player.stream.error.listen((e) {
      if (mounted && e.isNotEmpty) setState(() => _error = '播放失败：$e');
    });
    _pokeChrome();
    _init();
  }

  /// Low-cost rendering + network cache tuning. The expensive defaults
  /// (high-quality scalers, debanding) buy little on a TV-distance
  /// picture but can saturate an integrated GPU and drop frames.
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
      final defaultRate = await PortableStore.getDouble('default_rate') ?? 1.0;
      if (defaultRate != 1.0) await _player.setRate(defaultRate);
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

  Future<void> _showSubtitleMenu() async {
    final source = _source;
    final tracks = _player.state.tracks.subtitle;
    final current = _player.state.track.subtitle;
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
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
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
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
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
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
      body: MouseRegion(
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
                    '缓存: ${_stats['demuxer-cache-duration'] ?? '-'}s',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      height: 1.5,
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
    );
  }
}
