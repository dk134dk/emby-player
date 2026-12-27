import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'emby_api.dart';
import 'models.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.api, required this.item});

  final EmbyApi api;
  final MediaItem item;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);

  PlaybackSource? _source;
  String? _error;
  bool _started = false;
  Timer? _progressTimer;
  double _rate = 1.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    try {
      final source = await widget.api.playbackInfo(widget.item.id);
      if (!mounted) return;
      _source = source;
      final start = widget.item.hasResume ? widget.item.resumePosition : null;
      await _player.open(Media(source.streamUrl, start: start), play: true);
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
    const rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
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
      body: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  tooltip: '返回',
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                Expanded(
                  child: Text(
                    widget.item.seriesName == null
                        ? widget.item.displayTitle
                        : '${widget.item.seriesName} · ${widget.item.displayTitle}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.subtitles_outlined,
                    color: Colors.white,
                  ),
                  tooltip: '字幕',
                  onPressed: _source == null ? null : _showSubtitleMenu,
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
                  icon: const Icon(Icons.speed_outlined, color: Colors.white),
                  tooltip: '倍速',
                  onPressed: _source == null ? null : _showRateMenu,
                ),
              ],
            ),
            Expanded(
              child: _error != null
                  ? Center(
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
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        // AdaptiveVideoControls provides play/pause, seek
                        // bar with time, volume and fullscreen on both
                        // Android (touch) and Windows (desktop).
                        Video(
                          controller: _controller,
                          controls: AdaptiveVideoControls,
                        ),
                        if (_source == null)
                          const Center(
                            child: CircularProgressIndicator(
                              color: Colors.white,
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
