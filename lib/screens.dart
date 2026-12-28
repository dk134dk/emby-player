import 'dart:async';
import 'dart:io' show Directory, File, Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'emby_api.dart';
import 'models.dart';
import 'player_page.dart';
import 'portable_store.dart';

// ------------------------------------------------------------------ theme
//
// Hills-style dark cinema look: near-black blue-tinted background,
// teal accent, rounded poster cards with soft shadows, backdrop
// imagery with gradient scrims instead of flat app bars.

const kBg = Color(0xFF000000);
const kSurface = Color(0xFF141417);
const kSurfaceHi = Color(0xFF232328);
const kAccent = Color(0xFF2DD4BF);
const kTextDim = Color(0xFFA1A1AA);

BoxDecoration _cardDecoration() => BoxDecoration(
  borderRadius: BorderRadius.circular(14),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.45),
      blurRadius: 14,
      offset: const Offset(0, 6),
    ),
  ],
);

Widget _networkImage(
  String url, {
  BoxFit fit = BoxFit.cover,
  IconData fallbackIcon = Icons.movie_outlined,
}) {
  return Image.network(
    url,
    fit: fit,
    errorBuilder: (_, _, _) => Container(
      color: kSurfaceHi,
      alignment: Alignment.center,
      child: Icon(fallbackIcon, size: 40, color: kTextDim),
    ),
    loadingBuilder: (_, child, progress) => progress == null
        ? child
        : Container(color: kSurface),
  );
}

/// Image with a fallback chain: tries each URL in order until one
/// loads. Episodes often have no backdrop/still of their own, so we
/// fall back to the series backdrop/poster.
class _FallbackImage extends StatefulWidget {
  const _FallbackImage(this.urls);

  final List<String> urls;

  @override
  State<_FallbackImage> createState() => _FallbackImageState();
}

class _FallbackImageState extends State<_FallbackImage> {
  int _index = 0;
  final Set<int> _failed = {};

  @override
  void didUpdateWidget(_FallbackImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.urls.join() != widget.urls.join()) {
      _index = 0;
      _failed.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_index >= widget.urls.length) {
      return Container(
        color: kSurfaceHi,
        alignment: Alignment.center,
        child: const Icon(Icons.movie_outlined, size: 40, color: kTextDim),
      );
    }
    return Image.network(
      widget.urls[_index],
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) {
        // errorBuilder can fire repeatedly for the same failure;
        // only advance once per URL or fallbacks get skipped.
        if (_failed.add(_index)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _index++);
          });
        }
        return Container(color: kSurface);
      },
      loadingBuilder: (_, child, progress) => progress == null
          ? child
          : Container(color: kSurface),
    );
  }
}

/// Backdrop with series/poster fallbacks.
Widget _backdropImage(EmbyApi api, MediaItem item, {int maxWidth = 1920}) {
  return _FallbackImage([
    // Series backdrop first: episode backdrop/thumb are usually
    // missing on this server, and leading with 404s left cards blank.
    if (item.seriesId != null)
      api.backdropUrl(item.seriesId!, maxWidth: maxWidth),
    if (item.parentBackdropItemId != null)
      api.backdropUrl(item.parentBackdropItemId!, maxWidth: maxWidth),
    api.backdropUrl(item.id, maxWidth: maxWidth),
    if (item.thumbImageTag != null)
      api.thumbUrl(item.id, maxWidth: maxWidth, tag: item.thumbImageTag),
    if (item.seriesId != null)
      api.posterUrl(
        item.seriesId!,
        maxWidth: 800,
        tag: item.seriesPrimaryImageTag,
      ),
    api.posterUrl(item.id, maxWidth: 800, tag: item.primaryImageTag),
  ]);
}

/// Poster with series fallback (episode stills are often missing).
Widget _posterImage(EmbyApi api, MediaItem item, {int maxWidth = 400}) {
  return _FallbackImage([
    api.posterUrl(item.id, maxWidth: maxWidth, tag: item.primaryImageTag),
    if (item.thumbImageTag != null)
      api.thumbUrl(item.id, maxWidth: maxWidth, tag: item.thumbImageTag),
    api.backdropUrl(item.id, maxWidth: maxWidth),
    if (item.seriesId != null)
      api.posterUrl(
        item.seriesId!,
        maxWidth: maxWidth,
        tag: item.seriesPrimaryImageTag,
      ),
    if (item.parentBackdropItemId != null)
      api.backdropUrl(item.parentBackdropItemId!, maxWidth: maxWidth),
  ]);
}

Widget _progressBar(double? percent) {
  if (percent == null) return const SizedBox.shrink();
  return ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: LinearProgressIndicator(
      value: (percent / 100).clamp(0, 1),
      minHeight: 4,
      backgroundColor: Colors.white24,
      color: kAccent,
    ),
  );
}

String _metaLine(MediaItem item) {
  final parts = <String>[
    if (item.productionYear != null) '${item.productionYear}',
    if (item.communityRating != null)
      '★ ${item.communityRating!.toStringAsFixed(1)}',
    if (item.duration > Duration.zero) formatDuration(item.duration),
    if (item.genres.isNotEmpty) item.genres.take(2).join(' / '),
  ];
  return parts.join('  ·  ');
}

// ------------------------------------------------------------------ login

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.onLoggedIn});

  final void Function(EmbySession session) onLoggedIn;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _server = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _showPassword = false;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final deviceId = await SessionStore().loadOrCreateDeviceId();
      final session = await EmbyApi.login(
        baseUrlInput: _server.text,
        username: _username.text,
        password: _password.text,
        deviceId: deviceId,
      );
      await SessionStore().save(session);
      if (!mounted) return;
      widget.onLoggedIn(session);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _field(String label, String? hint, IconData icon) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: Icon(icon, color: kTextDim),
      filled: true,
      fillColor: kSurface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: kAccent, width: 1.4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0D1B22), kBg, Color(0xFF101623)],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(
                      Icons.play_circle_fill_rounded,
                      size: 72,
                      color: kAccent,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Emby Player',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '连接你的媒体库，开始观影',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kTextDim, fontSize: 14),
                    ),
                    const SizedBox(height: 36),
                    TextFormField(
                      controller: _server,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: _field(
                        '服务器地址',
                        'http://192.168.1.10:8096 或 https://域名/emby',
                        Icons.dns_outlined,
                      ),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? '请输入服务器地址' : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _username,
                      autocorrect: false,
                      decoration: _field('用户名', null, Icons.person_outline),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? '请输入用户名' : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _password,
                      obscureText: !_showPassword,
                      decoration: _field('密码', null, Icons.lock_outline)
                          .copyWith(
                            suffixIcon: IconButton(
                              icon: Icon(
                                _showPassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                                color: kTextDim,
                              ),
                              onPressed: () =>
                                  setState(() => _showPassword = !_showPassword),
                            ),
                          ),
                      onFieldSubmitted: (_) => _busy ? null : _submit(),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 26),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: kAccent,
                        foregroundColor: const Color(0xFF06231E),
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('登录'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------- home

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.session, required this.onLogout});

  final EmbySession session;
  final VoidCallback onLogout;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomeData {
  const _HomeData(this.views, this.resume, this.nextUp);
  final List<LibraryView> views;
  final List<MediaItem> resume;
  final List<MediaItem> nextUp;
}

class _HomePageState extends State<HomePage> {
  late final EmbyApi _api = EmbyApi(widget.session);
  late Future<_HomeData> _future = _load();

  Future<_HomeData> _load() async {
    final results = await Future.wait([
      _api.views(),
      _api.resumeItems(limit: 30).catchError((_) => <MediaItem>[]),
      _api.nextUpItems().catchError((_) => <MediaItem>[]),
    ]);
    return _HomeData(
      results[0] as List<LibraryView>,
      results[1] as List<MediaItem>,
      results[2] as List<MediaItem>,
    );
  }

  Future<void> _refresh() async {
    setState(() => _future = _load());
    await _future;
  }

  Future<void> _logout() async {
    await SessionStore().clear();
    widget.onLogout();
  }

  void _openDetail(MediaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(api: _api, item: item),
      ),
    );
  }

  void _play(MediaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(api: _api, item: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isPhone = (Platform.isAndroid || Platform.isIOS) &&
        MediaQuery.sizeOf(context).width < 700;
    return Scaffold(
      // Findroid-style bottom navigation on phones; desktop keeps
      // the top bar actions.
      bottomNavigationBar: isPhone
          ? NavigationBar(
              backgroundColor: const Color(0xFF0A0A0C),
              indicatorColor: kSurfaceHi,
              selectedIndex: 0,
              onDestinationSelected: (i) {
                if (i == 1) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SearchPage(api: _api),
                    ),
                  );
                } else if (i == 2) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SettingsPage(
                        session: widget.session,
                        onLogout: _logout,
                      ),
                    ),
                  );
                }
              },
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home_rounded),
                  label: '首页',
                ),
                NavigationDestination(
                  icon: Icon(Icons.search_rounded),
                  label: '搜索',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  label: '设置',
                ),
              ],
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: kAccent,
        child: FutureBuilder<_HomeData>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(
                child: CircularProgressIndicator(color: kAccent),
              );
            }
            if (snap.hasError) {
              return _ErrorView(
                message: snap.error.toString(),
                onRetry: _refresh,
              );
            }
            final data = snap.data!;
            if (data.views.isEmpty) {
              return const _EmptyView(message: '服务器上没有可访问的媒体库');
            }
            final hero = data.resume.isNotEmpty ? data.resume.first : null;
            final isDesktop = Platform.isWindows ||
                Platform.isLinux ||
                Platform.isMacOS;
            final scroll = CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverAppBar(
                  expandedHeight: hero == null ? 120 : (MediaQuery.sizeOf(context).width > 900 ? MediaQuery.sizeOf(context).height * 0.84 : 420),
                  pinned: true,
                  backgroundColor: kBg,
                  title: isDesktop ? null : const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.play_circle_fill_rounded,
                        color: kAccent,
                        size: 26,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Emby Player',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  actions: isDesktop ? null : [
                    IconButton(
                      tooltip: '搜索',
                      icon: const Icon(Icons.search_rounded),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => SearchPage(api: _api),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '设置',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => SettingsPage(
                            session: widget.session,
                            onLogout: _logout,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '退出登录（${widget.session.username}）',
                      icon: const Icon(Icons.logout_rounded),
                      onPressed: _logout,
                    ),
                  ],
                  flexibleSpace: hero == null
                      ? null
                      : FlexibleSpaceBar(
                          background: _HeroCarousel(
                            api: _api,
                            items: data.resume.take(5).toList(),
                            onPlay: _play,
                          ),
                        ),
                ),
                if (data.resume.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _Section(
                      title: '继续观看',
                      child: _ContinueRow(
                        api: _api,
                        items: data.resume,
                        onTap: _play,
                      ),
                    ),
                  ),
                if (data.nextUp.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _Section(
                      title: '接下来看',
                      child: _ContinueRow(
                        api: _api,
                        items: data.nextUp,
                        onTap: _play,
                      ),
                    ),
                  ),
                for (final view in data.views)
                  SliverToBoxAdapter(
                    child: _LibrarySection(
                      api: _api,
                      view: view,
                      onOpenLibrary: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => LibraryPage(api: _api, view: view),
                        ),
                      ),
                      onTapItem: _openDetail,
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 32)),
              ],
            );
            if (!isDesktop) return scroll;
            // Desktop: Hills-style floating pill navigation over hero.
            Widget pillItem(IconData icon, String label, bool selected,
                VoidCallback? onTap) {
              return Material(
                color: selected ? Colors.white24 : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(999),
                  hoverColor: Colors.white12,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 17, color: Colors.white),
                        const SizedBox(width: 7),
                        Text(label,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ),
              );
            }

            return Stack(
              children: [
                scroll,
                Positioned(
                  top: 16,
                  left: 20,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.play_circle_fill_rounded,
                            color: kAccent, size: 20),
                        const SizedBox(width: 8),
                        Text(widget.session.username,
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  top: 14,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          pillItem(Icons.home_rounded, '首页', true, null),
                          for (final view in data.views.take(3))
                            pillItem(
                              Icons.video_library_outlined,
                              view.name,
                              false,
                              () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      LibraryPage(api: _api, view: view),
                                ),
                              ),
                            ),
                          pillItem(
                            Icons.search_rounded,
                            '搜索',
                            false,
                            () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => SearchPage(api: _api),
                              ),
                            ),
                          ),
                          pillItem(
                            Icons.settings_outlined,
                            '设置',
                            false,
                            () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => SettingsPage(
                                  session: widget.session,
                                  onLogout: _logout,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}


/// Rotating featured hero (Moonfin media-bar style): auto-advances
/// through continue-watching items with backdrop art and dots.
class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.api,
    required this.items,
    required this.onPlay,
  });

  final EmbyApi api;
  final List<MediaItem> items;
  final void Function(MediaItem item) onPlay;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  final _page = PageController();
  Timer? _timer;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    if (widget.items.length > 1) {
      _timer = Timer.periodic(const Duration(seconds: 6), (_) {
        if (!mounted || !_page.hasClients) return;
        final next = (_index + 1) % widget.items.length;
        _page.animateToPage(
          next,
          duration: const Duration(milliseconds: 600),
          curve: Curves.easeInOut,
        );
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        PageView.builder(
          controller: _page,
          itemCount: widget.items.length,
          onPageChanged: (i) => setState(() => _index = i),
          itemBuilder: (context, i) {
            final hero = widget.items[i];
            return Stack(
              fit: StackFit.expand,
              children: [
                _backdropImage(widget.api, hero),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.black54, Colors.transparent, kBg],
                      stops: [0, 0.45, 1],
                    ),
                  ),
                ),
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: 52,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '继续观看',
                        style: TextStyle(
                          color: kAccent,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      // Hills-style title logo art, text fallback.
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 420,
                          maxHeight: 110,
                        ),
                        child: Image.network(
                          widget.api.logoUrl(hero.seriesId ?? hero.id),
                          fit: BoxFit.contain,
                          alignment: Alignment.centerLeft,
                          errorBuilder: (_, _, _) => Text(
                            hero.seriesName ?? hero.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 38,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        hero.isEpisode
                            ? '${hero.displayTitle}  ·  ${_metaLine(hero)}'
                            : _metaLine(hero),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kTextDim),
                      ),
                      if (hero.overview != null &&
                          hero.overview!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 560),
                          child: Text(
                            hero.overview!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        onPressed: () => widget.onPlay(hero),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 14,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(
                          '继续播放 ${formatDuration(hero.resumePosition)}',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        if (widget.items.length > 1) ...[
          Positioned(
            left: 14,
            top: 0,
            bottom: 0,
            child: Center(
              child: _HeroArrow(
                icon: Icons.chevron_left_rounded,
                onTap: () => _page.previousPage(
                  duration: const Duration(milliseconds: 450),
                  curve: Curves.easeOut,
                ),
              ),
            ),
          ),
          Positioned(
            right: 14,
            top: 0,
            bottom: 0,
            child: Center(
              child: _HeroArrow(
                icon: Icons.chevron_right_rounded,
                onTap: () => _page.nextPage(
                  duration: const Duration(milliseconds: 450),
                  curve: Curves.easeOut,
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 18,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < widget.items.length; i++)
                  Container(
                    width: i == _index ? 34 : 18,
                    height: 3,
                    margin: const EdgeInsets.symmetric(horizontal: 5),
                    decoration: BoxDecoration(
                      color: i == _index ? Colors.white : Colors.white38,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _HeroArrow extends StatelessWidget {
  const _HeroArrow({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black45,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        hoverColor: Colors.white24,
        child: SizedBox(
          width: 40,
          height: 64,
          child: Icon(icon, color: Colors.white),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.onMore});

  final String title;
  final Widget child;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              if (onMore != null)
                TextButton.icon(
                  onPressed: onMore,
                  icon: const Text('全部'),
                  label: const Icon(Icons.chevron_right_rounded, size: 18),
                  style: TextButton.styleFrom(foregroundColor: kTextDim),
                ),
            ],
          ),
        ),
        child,
      ],
    );
  }
}

class _LibrarySection extends StatelessWidget {
  const _LibrarySection({
    required this.api,
    required this.view,
    required this.onOpenLibrary,
    required this.onTapItem,
  });

  final EmbyApi api;
  final LibraryView view;
  final VoidCallback onOpenLibrary;
  final void Function(MediaItem item) onTapItem;

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: view.name,
      onMore: onOpenLibrary,
      child: FutureBuilder<List<MediaItem>>(
        future: api.latestItems(parentId: view.id, limit: 20),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 210,
              child: Center(
                child: CircularProgressIndicator(color: kAccent),
              ),
            );
          }
          final items = snap.data ?? const <MediaItem>[];
          if (items.isEmpty) {
            return const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Text('暂无内容', style: TextStyle(color: kTextDim)),
            );
          }
          return SizedBox(
            height: 252,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (_, i) => SizedBox(
                width: 132,
                child: _PosterCard(
                  api: api,
                  item: items[i],
                  onTap: () => onTapItem(items[i]),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ContinueRow extends StatelessWidget {
  const _ContinueRow({
    required this.api,
    required this.items,
    required this.onTap,
  });

  final EmbyApi api;
  final List<MediaItem> items;
  final void Function(MediaItem item) onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 196,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (_, i) {
          final item = items[i];
          return SizedBox(
            width: 280,
            child: InkWell(
              onTap: () => onTap(item),
              borderRadius: BorderRadius.circular(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 148,
                    decoration: _cardDecoration(),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _backdropImage(api, item, maxWidth: 1280),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Colors.black54],
                              ),
                            ),
                          ),
                          const Center(
                            child: Icon(
                              Icons.play_circle_fill_rounded,
                              size: 46,
                              color: Colors.white70,
                            ),
                          ),
                          Positioned(
                            left: 10,
                            right: 10,
                            bottom: 10,
                            child: _progressBar(item.playedPercentage),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.seriesName ?? item.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    [
                      if (item.isEpisode) item.displayTitle,
                      if (item.duration > Duration.zero)
                        '还剩 ${formatDuration(item.duration - item.resumePosition)}',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: kTextDim, fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------- library

class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key, required this.api, required this.view});

  final EmbyApi api;
  final LibraryView view;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 7,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: kBg,
          title: Text(
            view.name,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          actions: [
            IconButton(
              tooltip: '搜索',
              icon: const Icon(Icons.search_rounded),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SearchPage(api: api),
                ),
              ),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(58),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: kSurface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.08),
                  ),
                ),
                child: const TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(
                    color: kSurfaceHi,
                    borderRadius: BorderRadius.all(Radius.circular(999)),
                  ),
                  labelColor: Colors.white,
                  unselectedLabelColor: kTextDim,
                  labelStyle: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                  unselectedLabelStyle: TextStyle(fontSize: 15),
                  tabs: [
                    Tab(text: '全部'),
                    Tab(text: '继续观看'),
                    Tab(text: '收藏'),
                    Tab(text: '类型'),
                    Tab(text: '标签'),
                    Tab(text: '合集'),
                    Tab(text: '文件夹'),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: TabBarView(
          children: [
            _AllItemsTab(api: api, parentId: view.id),
            _ItemGridTab(
              api: api,
              loader: () => api.resumeItems(limit: 100, parentId: view.id),
              emptyMessage: '这个媒体库暂无继续观看',
              playOnTap: true,
            ),
            _ItemGridTab(
              api: api,
              loader: () => api.favoriteItems(view.id),
              emptyMessage: '这个媒体库暂无收藏',
            ),
            _CategoryTab(
              api: api,
              parentId: view.id,
              loader: () => api.genres(view.id),
              itemsLoader: (id) => api.itemsByGenre(view.id, id),
              emptyMessage: '暂无类型',
            ),
            _CategoryTab(
              api: api,
              parentId: view.id,
              loader: () => api.tags(view.id),
              itemsLoader: (id) => api.itemsByTag(view.id, id),
              emptyMessage: '暂无标签',
            ),
            _ItemGridTab(
              api: api,
              loader: () => api.boxSets(view.id),
              emptyMessage: '这个媒体库暂无合集',
              folderStyle: true,
            ),
            _FolderTab(api: api, parentId: view.id, title: view.name),
          ],
        ),
      ),
    );
  }
}

/// Generic poster grid tab （继续观看 / 收藏 / 合集）.
class _ItemGridTab extends StatefulWidget {
  const _ItemGridTab({
    required this.api,
    required this.loader,
    required this.emptyMessage,
    this.playOnTap = false,
    this.folderStyle = false,
  });

  final EmbyApi api;
  final Future<List<MediaItem>> Function() loader;
  final String emptyMessage;
  final bool playOnTap;
  final bool folderStyle;

  @override
  State<_ItemGridTab> createState() => _ItemGridTabState();
}

class _ItemGridTabState extends State<_ItemGridTab> {
  late Future<List<MediaItem>> _future = widget.loader();

  Future<void> _refresh() async {
    setState(() => _future = widget.loader());
    await _future;
  }

  void _open(MediaItem item) {
    if (widget.folderStyle) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(
              backgroundColor: kBg,
              title: Text(
                item.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            body: _FolderTab(
              api: widget.api,
              parentId: item.id,
              title: item.name,
            ),
          ),
        ),
      );
    } else if (widget.playOnTap) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(api: widget.api, item: item),
        ),
      );
    } else {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(api: widget.api, item: item),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refresh,
      color: kAccent,
      child: FutureBuilder<List<MediaItem>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(
              child: CircularProgressIndicator(color: kAccent),
            );
          }
          if (snap.hasError) {
            return _ErrorView(
              message: snap.error.toString(),
              onRetry: _refresh,
            );
          }
          final items = snap.data ?? const <MediaItem>[];
          if (items.isEmpty) return _EmptyView(message: widget.emptyMessage);
          return GridView.builder(
            padding: const EdgeInsets.all(18),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 176,
              crossAxisSpacing: 16,
              mainAxisSpacing: 20,
              childAspectRatio: 0.56,
            ),
            itemCount: items.length,
            itemBuilder: (context, i) => widget.folderStyle
                ? _FolderCard(
                    api: widget.api,
                    item: items[i],
                    onTap: () => _open(items[i]),
                  )
                : _PosterCard(
                    api: widget.api,
                    item: items[i],
                    onTap: () => _open(items[i]),
                  ),
          );
        },
      ),
    );
  }
}

/// Genre / tag index tab: category cards that open a poster grid.
class _CategoryTab extends StatelessWidget {
  const _CategoryTab({
    required this.api,
    required this.parentId,
    required this.loader,
    required this.itemsLoader,
    required this.emptyMessage,
  });

  final EmbyApi api;
  final String parentId;
  final Future<List<MediaItem>> Function() loader;
  final Future<List<MediaItem>> Function(String id) itemsLoader;
  final String emptyMessage;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<MediaItem>>(
      future: loader(),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(color: kAccent),
          );
        }
        if (snap.hasError) {
          return _ErrorView(
            message: snap.error.toString(),
            onRetry: () async {},
          );
        }
        final items = snap.data ?? const <MediaItem>[];
        if (items.isEmpty) return _EmptyView(message: emptyMessage);
        return GridView.builder(
          padding: const EdgeInsets.all(18),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 220,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
            childAspectRatio: 2.4,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final cat = items[i];
            return InkWell(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => Scaffold(
                    appBar: AppBar(
                      backgroundColor: kBg,
                      title: Text(
                        cat.name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    body: _ItemGridTab(
                      api: api,
                      loader: () => itemsLoader(cat.id),
                      emptyMessage: '暂无内容',
                    ),
                  ),
                ),
              ),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [kSurfaceHi, kSurface],
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.centerLeft,
                child: Text(
                  cat.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// All items in the library, paged as the user scrolls so libraries
/// with thousands of entries are not truncated.
class _AllItemsTab extends StatefulWidget {
  const _AllItemsTab({required this.api, required this.parentId});

  final EmbyApi api;
  final String parentId;

  @override
  State<_AllItemsTab> createState() => _AllItemsTabState();
}

class _AllItemsTabState extends State<_AllItemsTab> {
  static const _pageSize = 200;
  final _scroll = ScrollController();
  final List<MediaItem> _items = [];
  int _total = 0;
  String _sortBy = 'SortName';
  String _sortLabel = '文件名';
  bool _descending = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _restoreSort();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 800) {
      _loadMore();
    }
  }

  Future<void> _restoreSort() async {
    final saved = await PortableStore.getString('sort_${widget.parentId}');
    if (saved != null) {
      final parts = saved.split('|');
      if (parts.length == 3) {
        _sortBy = parts[0];
        _sortLabel = parts[1];
        _descending = parts[2] == 'desc';
      }
    }
    if (mounted) _loadFirst();
  }

  Future<void> _loadFirst() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (list, total) =
          await widget.api.itemsPage(
        widget.parentId,
        limit: _pageSize,
        sortBy: _sortBy,
        descending: _descending,
      );
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(list);
        _total = total;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _items.length >= _total) return;
    setState(() => _loadingMore = true);
    try {
      final (list, total) = await widget.api.itemsPage(
        widget.parentId,
        limit: _pageSize,
        startIndex: _items.length,
        sortBy: _sortBy,
        descending: _descending,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(list);
        _total = total;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: kAccent));
    }
    if (_error != null) {
      return _ErrorView(message: _error!, onRetry: _loadFirst);
    }
    if (_items.isEmpty) {
      return const _EmptyView(message: '这个媒体库里暂无电影 / 剧集');
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
          child: Row(
            children: [
              PopupMenuButton<(String, String)>(
                tooltip: '排序',
                color: kSurfaceHi,
                onSelected: (choice) {
                  setState(() {
                    _sortBy = choice.$1;
                    _sortLabel = choice.$2;
                  });
                  PortableStore.setValue(
                    'sort_${widget.parentId}',
                    '$_sortBy|$_sortLabel|${_descending ? 'desc' : 'asc'}',
                  );
                  _loadFirst();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: ('SortName', '文件名'), child: Text('文件名')),
                  PopupMenuItem(
                    value: ('DateCreated', '加入日期'),
                    child: Text('加入日期'),
                  ),
                  PopupMenuItem(
                    value: ('CommunityRating', '评分'),
                    child: Text('评分'),
                  ),
                  PopupMenuItem(
                    value: ('ProductionYear', '年份'),
                    child: Text('年份'),
                  ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: kSurface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.sort_rounded, size: 18),
                      const SizedBox(width: 6),
                      Text(_sortLabel),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: _descending ? '降序' : '升序',
                icon: Icon(
                  _descending
                      ? Icons.arrow_downward_rounded
                      : Icons.arrow_upward_rounded,
                  size: 20,
                ),
                onPressed: () {
                  setState(() => _descending = !_descending);
                  PortableStore.setValue(
                    'sort_${widget.parentId}',
                    '$_sortBy|$_sortLabel|${_descending ? 'desc' : 'asc'}',
                  );
                  _loadFirst();
                },
              ),
              const Spacer(),
              Text('$_total 项目', style: const TextStyle(color: kTextDim)),
            ],
          ),
        ),
        Expanded(
          child: GridView.builder(
            controller: _scroll,
            padding: const EdgeInsets.all(18),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 176,
              crossAxisSpacing: 16,
              mainAxisSpacing: 20,
              childAspectRatio: 0.56,
            ),
            itemCount: _items.length + (_loadingMore ? 1 : 0),
            itemBuilder: (context, i) {
              if (i >= _items.length) {
                return const Center(
                  child: CircularProgressIndicator(color: kAccent),
                );
              }
              return _PosterCard(
                api: widget.api,
                item: _items[i],
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        DetailPage(api: widget.api, item: _items[i]),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Folder browsing: direct children only, folders open another level,
/// media items open their detail page.
class _FolderTab extends StatefulWidget {
  const _FolderTab({
    required this.api,
    required this.parentId,
    required this.title,
  });

  final EmbyApi api;
  final String parentId;
  final String title;

  @override
  State<_FolderTab> createState() => _FolderTabState();
}

class _FolderTabState extends State<_FolderTab> {
  String _sortBy = 'SortName';
  String _sortLabel = '文件名';
  bool _descending = false;
  late Future<List<MediaItem>> _future = _restoreAndLoad();

  Future<List<MediaItem>> _restoreAndLoad() async {
    final saved = await PortableStore.getString('sort_${widget.parentId}');
    if (saved != null) {
      final parts = saved.split('|');
      if (parts.length == 3) {
        _sortBy = parts[0];
        _sortLabel = parts[1];
        _descending = parts[2] == 'desc';
        if (mounted) setState(() {});
      }
    }
    return _load();
  }

  Future<List<MediaItem>> _load() => widget.api.folderChildren(
    widget.parentId,
    sortBy: _sortBy,
    descending: _descending,
  );

  Future<void> _refresh() async {
    setState(() => _future = _load());
    await _future;
  }

  void _open(MediaItem item) {
    if (item.isFolder || item.type == 'BoxSet') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(
              backgroundColor: kBg,
              title: Text(
                item.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            body: _FolderTab(
              api: widget.api,
              parentId: item.id,
              title: item.name,
            ),
          ),
        ),
      );
    } else {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(api: widget.api, item: item),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refresh,
      color: kAccent,
      child: FutureBuilder<List<MediaItem>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(
              child: CircularProgressIndicator(color: kAccent),
            );
          }
          if (snap.hasError) {
            return _ErrorView(
              message: snap.error.toString(),
              onRetry: _refresh,
            );
          }
          final items = snap.data ?? const <MediaItem>[];
          if (items.isEmpty) {
            return const _EmptyView(message: '这个文件夹是空的');
          }
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
                child: Row(
                  children: [
                    PopupMenuButton<(String, String)>(
                      tooltip: '排序方式',
                      color: kSurfaceHi,
                      onSelected: (choice) {
                        setState(() {
                          _sortBy = choice.$1;
                          _sortLabel = choice.$2;
                          _future = _load();
                        });
                        PortableStore.setValue(
                          'sort_${widget.parentId}',
                          '$_sortBy|$_sortLabel|${_descending ? 'desc' : 'asc'}',
                        );
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: ('SortName', '文件名'),
                          child: Text('文件名'),
                        ),
                        PopupMenuItem(
                          value: ('DateCreated', '加入日期'),
                          child: Text('加入日期'),
                        ),
                        PopupMenuItem(
                          value: ('CommunityRating', '评分'),
                          child: Text('评分'),
                        ),
                        PopupMenuItem(
                          value: ('ProductionYear', '年份'),
                          child: Text('年份'),
                        ),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: kSurface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.sort_rounded, size: 18),
                            const SizedBox(width: 6),
                            Text(_sortLabel),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: _descending ? '降序' : '升序',
                      icon: Icon(
                        _descending
                            ? Icons.arrow_downward_rounded
                            : Icons.arrow_upward_rounded,
                        size: 20,
                      ),
                      onPressed: () {
                        setState(() {
                          _descending = !_descending;
                          _future = _load();
                        });
                        PortableStore.setValue(
                          'sort_${widget.parentId}',
                          '$_sortBy|$_sortLabel|${_descending ? 'desc' : 'asc'}',
                        );
                      },
                    ),
                    const Spacer(),
                    Text(
                      '${items.length} 项目',
                      style: const TextStyle(color: kTextDim),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.all(18),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 176,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 20,
                    childAspectRatio: 0.56,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final item = items[i];
              if (item.isFolder || item.type == 'BoxSet') {
                return _FolderCard(api: widget.api, item: item, onTap: () => _open(item));
              }
                    return _PosterCard(
                      api: widget.api,
                      item: item,
                      onTap: () => _open(item),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FolderCard extends StatefulWidget {
  const _FolderCard({
    required this.api,
    required this.item,
    required this.onTap,
  });

  final EmbyApi api;
  final MediaItem item;
  final VoidCallback onTap;

  @override
  State<_FolderCard> createState() => _FolderCardState();
}

class _FolderCardState extends State<_FolderCard> {
  // Collage covers are fetched per folder; cache across rebuilds.
  static final Map<String, Future<List<MediaItem>>> _coverCache = {};

  late final Future<List<MediaItem>> _cover = _coverCache.putIfAbsent(
    widget.item.id,
    () => widget.api.folderCoverItems(widget.item.id),
  );

  Widget _fallback() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [kSurfaceHi, kSurface],
        ),
      ),
      alignment: Alignment.center,
      child: const Icon(Icons.folder_rounded, size: 64, color: kAccent),
    );
  }

  Widget _coverImage(List<MediaItem> items) {
    if (items.isEmpty) return _fallback();
    if (items.length == 1) {
      return _networkImage(widget.api.posterUrl(items.first.id));
    }
    final cells = items.take(4).toList();
    return Column(
      children: [
        for (var row = 0; row < 2; row++)
          Expanded(
            child: Row(
              children: [
                for (var col = 0; col < 2; col++)
                  Expanded(
                    child: row * 2 + col < cells.length
                        ? _networkImage(
                            widget.api.posterUrl(
                              cells[row * 2 + col].id,
                              maxWidth: 300,
                            ),
                          )
                        : Container(color: kSurface),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: _cardDecoration(),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FutureBuilder<List<MediaItem>>(
                      future: _cover,
                      builder: (context, snap) {
                        if (snap.connectionState ==
                            ConnectionState.waiting) {
                          return Container(color: kSurface);
                        }
                        return _coverImage(snap.data ?? const []);
                      },
                    ),
                    Positioned(
                      right: 8,
                      top: 8,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.folder_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            item.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
          ),
          if (item.childCount != null)
            Text(
              '${item.childCount} 项目',
              style: const TextStyle(color: kTextDim, fontSize: 12),
            ),
        ],
      ),
    );
  }
}

class _PosterCard extends StatefulWidget {
  const _PosterCard({
    required this.api,
    required this.item,
    required this.onTap,
  });

  final EmbyApi api;
  final MediaItem item;
  final VoidCallback onTap;

  @override
  State<_PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<_PosterCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    final item = widget.item;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedScale(
        scale: _hover ? 1.035 : 1,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: InkWell(
          onTap: widget.onTap,
      borderRadius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: _cardDecoration(),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _posterImage(api, item),
                    if (item.communityRating != null)
                      Positioned(
                        left: 8,
                        top: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '★ ${item.communityRating!.toStringAsFixed(1)}',
                            style: const TextStyle(
                              color: Color(0xFFFFC94D),
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    if (item.unplayedCount != null && item.unplayedCount! > 0)
                      Positioned(
                        right: 8,
                        top: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: kAccent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${item.unplayedCount}',
                            style: const TextStyle(
                              color: Color(0xFF06231E),
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    if (item.hasResume && item.playedPercentage != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _progressBar(item.playedPercentage),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            item.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
          ),
          if (item.productionYear != null)
            Text(
              '${item.productionYear}',
              style: const TextStyle(color: kTextDim, fontSize: 12),
            ),
        ],
          ),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------- search

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.api});

  final EmbyApi api;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  Timer? _debounce;
  Future<List<MediaItem>>? _future;
  String _term = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      final term = value.trim();
      setState(() {
        _term = term;
        _future = term.isEmpty ? null : widget.api.searchItems(term);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kBg,
        title: TextField(
          controller: _controller,
          autofocus: true,
          onChanged: _onChanged,
          decoration: const InputDecoration(
            hintText: '搜索电影 / 剧集',
            border: InputBorder.none,
            hintStyle: TextStyle(color: kTextDim),
          ),
        ),
      ),
      body: _future == null
          ? const _EmptyView(message: '输入片名开始搜索')
          : FutureBuilder<List<MediaItem>>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: CircularProgressIndicator(color: kAccent),
                  );
                }
                if (snap.hasError) {
                  return _ErrorView(
                    message: snap.error.toString(),
                    onRetry: () async => _onChanged(_term),
                  );
                }
                final items = snap.data ?? const <MediaItem>[];
                if (items.isEmpty) {
                  return _EmptyView(message: '没有找到「$_term」');
                }
                return GridView.builder(
                  padding: const EdgeInsets.all(18),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 176,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 20,
                    childAspectRatio: 0.56,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, i) => _PosterCard(
                    api: widget.api,
                    item: items[i],
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            DetailPage(api: widget.api, item: items[i]),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// ----------------------------------------------------------------- detail

class _ToggleChip extends StatelessWidget {
  const _ToggleChip({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: active ? kAccent : Colors.white,
        side: BorderSide(color: active ? kAccent : Colors.white24),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      icon: Icon(icon, size: 19),
      label: Text(label),
    );
  }
}

class DetailPage extends StatefulWidget {
  const DetailPage({super.key, required this.api, required this.item});

  final EmbyApi api;
  final MediaItem item;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late Future<MediaItem> _detailFuture = widget.api.itemDetail(widget.item.id);
  Future<List<MediaItem>>? _episodesFuture;
  int? _season;

  @override
  void initState() {
    super.initState();
    if (widget.item.isSeries) {
      _episodesFuture = widget.api.episodes(widget.item.id);
    }
  }

  Future<void> _play(MediaItem item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(api: widget.api, item: item),
      ),
    );
    // Refresh resume progress after returning from playback.
    if (!mounted) return;
    setState(() {
      _detailFuture = widget.api.itemDetail(widget.item.id);
      if (widget.item.isSeries) {
        _episodesFuture = widget.api.episodes(widget.item.id);
      }
    });
  }

  Widget _chip(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Text(label, style: const TextStyle(fontSize: 12.5)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder<MediaItem>(
        future: _detailFuture,
        builder: (context, snap) {
          final item = snap.data ?? widget.item;
          return CustomScrollView(
            slivers: [
              SliverAppBar(
                expandedHeight: MediaQuery.sizeOf(context).width > 900 ? 440 : 340,
                pinned: true,
                backgroundColor: kBg,
                flexibleSpace: FlexibleSpaceBar(
                  background: Stack(
                    fit: StackFit.expand,
                    children: [
                      _backdropImage(widget.api, item),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black45,
                              Colors.transparent,
                              kBg,
                            ],
                            stops: [0, 0.4, 1],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        width: 128,
                        height: 192,
                        decoration: _cardDecoration(),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: _posterImage(widget.api, item),
                        ),
                      ),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.displayTitle,
                              style: const TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w700,
                                height: 1.15,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _metaLine(item),
                              style: const TextStyle(color: kTextDim),
                            ),
                            if (item.genres.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final g in item.genres.take(4))
                                    _chip(g),
                                  if (item.officialRating != null)
                                    _chip(item.officialRating!),
                                ],
                              ),
                            ],
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (!item.isSeries)
                                  FilledButton.icon(
                                onPressed: () => _play(item),
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: Colors.black,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 22,
                                    vertical: 14,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  textStyle: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                icon: const Icon(Icons.play_arrow_rounded),
                                  label: Text(
                                    item.hasResume &&
                                            item.duration > Duration.zero
                                        ? '继续播放 · 还剩 ${formatDuration(item.duration - item.resumePosition)}'
                                        : '播放',
                                  ),
                                ),
                                _ToggleChip(
                                  icon: item.isFavorite
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  label: '收藏',
                                  active: item.isFavorite,
                                  onTap: () async {
                                    await widget.api.setFavorite(
                                      item.id,
                                      !item.isFavorite,
                                    );
                                    if (!mounted) return;
                                    setState(() {
                                      _detailFuture = widget.api.itemDetail(
                                        widget.item.id,
                                      );
                                    });
                                  },
                                ),
                                _ToggleChip(
                                  icon: item.isPlayed
                                      ? Icons.check_circle_rounded
                                      : Icons.check_circle_outline_rounded,
                                  label: '已看',
                                  active: item.isPlayed,
                                  onTap: () async {
                                    await widget.api.setPlayed(
                                      item.id,
                                      !item.isPlayed,
                                    );
                                    if (!mounted) return;
                                    setState(() {
                                      _detailFuture = widget.api.itemDetail(
                                        widget.item.id,
                                      );
                                    });
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (item.hasResume && !item.isSeries)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                    child: _progressBar(item.playedPercentage),
                  ),
                ),
              if (snap.hasError)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                    child: Text(
                      '详情加载失败：${snap.error}',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              if (item.overview != null && item.overview!.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '简介',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          item.overview!,
                          style: const TextStyle(
                            color: Color(0xFFD6DCE5),
                            height: 1.6,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (item.isSeries)
                SliverToBoxAdapter(child: _episodesSection()),
              if (item.people.isNotEmpty)
                SliverToBoxAdapter(child: _castSection(item)),
              const SliverToBoxAdapter(child: SizedBox(height: 36)),
            ],
          );
        },
      ),
    );
  }

  Widget _castSection(MediaItem item) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 30, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '演职人员',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 150,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: item.people.length,
              separatorBuilder: (_, _) => const SizedBox(width: 18),
              itemBuilder: (context, i) {
                final person = item.people[i];
                return SizedBox(
                  width: 96,
                  child: Column(
                    children: [
                      ClipOval(
                        child: SizedBox(
                          width: 88,
                          height: 88,
                          child: Image.network(
                            widget.api.posterUrl(person.id, maxWidth: 300),
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Container(
                              color: kSurfaceHi,
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.person_outline,
                                color: kTextDim,
                                size: 36,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        person.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                      if (person.role != null && person.role!.isNotEmpty)
                        Text(
                          person.role!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: kTextDim,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _episodesSection() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 26, 20, 0),
      child: FutureBuilder<List<MediaItem>>(
        future: _episodesFuture,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                child: CircularProgressIndicator(color: kAccent),
              ),
            );
          }
          if (snap.hasError) {
            return Text('集数加载失败：${snap.error}');
          }
          final episodes = snap.data ?? const <MediaItem>[];
          if (episodes.isEmpty) return const Text('暂无集数');
          final seasons =
              episodes
                  .map((e) => e.parentIndexNumber ?? 1)
                  .toSet()
                  .toList()
                ..sort();
          final season = _season ?? seasons.first;
          final shown = episodes
              .where((e) => (e.parentIndexNumber ?? 1) == season)
              .toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '选集',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              if (seasons.length > 1) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final s in seasons)
                      ChoiceChip(
                        label: Text('第 $s 季'),
                        selected: s == season,
                        selectedColor: kAccent,
                        backgroundColor: kSurface,
                        labelStyle: TextStyle(
                          color: s == season
                              ? const Color(0xFF06231E)
                              : Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                        onSelected: (_) => setState(() => _season = s),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              // Horizontal episode cards (Pelagica-style): one row,
              // scroll sideways instead of a long vertical list.
              SizedBox(
                height: 228,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (_, i) => _episodeCard(shown[i]),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _episodeCard(MediaItem ep) {
    return SizedBox(
      width: 248,
      child: InkWell(
        onTap: () => _play(ep),
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                width: 248,
                height: 140,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _backdropImage(widget.api, ep, maxWidth: 800),
                    const Center(
                      child: Icon(
                        Icons.play_circle_fill_rounded,
                        color: Colors.white70,
                        size: 38,
                      ),
                    ),
                    if (ep.duration > Duration.zero)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            formatDuration(ep.duration),
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    if (ep.hasResume && ep.playedPercentage != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _progressBar(ep.playedPercentage),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              ep.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w500,
                fontSize: 15.5,
                height: 1.35,
              ),
            ),
            if (ep.hasResume)
              Text(
                '继续 ${formatDuration(ep.resumePosition)}',
                style: const TextStyle(color: kAccent, fontSize: 12),
              ),
          ],
        ),
      ),
    );
  }
}


// ---------------------------------------------------------------- settings

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.session,
    required this.onLogout,
  });

  final EmbySession session;
  final VoidCallback onLogout;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  double _defaultRate = 1.0;
  double _subFontSize = 60;
  double _subBottom = 48;
  bool _subBold = true;
  final _settingsScroll = ScrollController();
  final _sectionKeys = <String, GlobalKey>{};
  String _settingsCategory = '服务器';
  double _subOpacity = 1.0;
  double _subBorder = 2;
  String _subFont = 'sans-serif';
  double _defaultVolume = 60;
  bool _autoSubtitle = true;
  double _seekStep = 10;
  bool _doubleTapSeek = true;
  bool _swipeSeek = true;
  bool _verticalGesture = true;
  String _singleTapAction = 'chrome';
  String _doubleTapCenter = 'playpause';
  String _decoderMode = 'hard';
  String _subColor = 'FFFFFF';
  String _subBgColor = '000000';
  double _subBgOpacity = 0;

  @override
  void initState() {
    super.initState();
    () async {
      final rate = await PortableStore.getDouble('default_rate');
      final size = await PortableStore.getDouble('sub_font_size');
      final opacity = await PortableStore.getDouble('sub_opacity');
      final border = await PortableStore.getDouble('sub_border_size');
      final font = await PortableStore.getString('sub_font');
      final volume = await PortableStore.getDouble('default_volume');
      final autoSub = await PortableStore.getString('auto_subtitle');
      final seekStep = await PortableStore.getDouble('seek_step');
      final dtSeek = await PortableStore.getString('gesture_double_tap_seek');
      final swipeSeek = await PortableStore.getString('gesture_swipe_seek');
      final vertical = await PortableStore.getString('gesture_vertical');
      final singleTap = await PortableStore.getString('single_tap_action');
      final dtCenter = await PortableStore.getString('double_tap_center');
      final decoder = await PortableStore.getString('decoder_mode');
      final subColor = await PortableStore.getString('sub_color');
      final subBg = await PortableStore.getString('sub_bg_color');
      final subBgOpacity = await PortableStore.getDouble('sub_bg_opacity');
      final subBottom = await PortableStore.getDouble('sub_bottom');
      final subBold = await PortableStore.getString('sub_bold');
      if (!mounted) return;
      setState(() {
        _defaultRate = rate ?? 1.0;
        _subFontSize = (size ?? 60).clamp(50, 100).toDouble();
        _subOpacity = opacity ?? 1.0;
        _subBorder = border ?? 2;
        _subFont = font ?? 'sans-serif';
        _defaultVolume = volume ?? 60;
        _autoSubtitle = autoSub != 'off';
        _seekStep = seekStep ?? 10;
        _doubleTapSeek = dtSeek != 'off';
        _swipeSeek = swipeSeek != 'off';
        _verticalGesture = vertical != 'off';
        _singleTapAction = singleTap ?? 'chrome';
        _doubleTapCenter = dtCenter ?? 'playpause';
        _decoderMode = decoder ?? 'hard';
        _subColor = subColor ?? 'FFFFFF';
        _subBgColor = subBg ?? '000000';
        _subBgOpacity = subBgOpacity ?? 0;
        _subBottom = subBottom ?? 48;
        _subBold = subBold != 'off';
      });
      final fontFile = await PortableStore.getString('sub_font_file');
      if (fontFile != null && fontFile.isNotEmpty) {
        await _registerCustomFont(fontFile);
        if (mounted) setState(() => _subFont = 'CustomSubFont');
      }
    }();
  }


  Future<void> _registerCustomFont(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final loader = FontLoader('CustomSubFont')
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
    } catch (_) {
      // Invalid font file; preview falls back to system font.
    }
  }

  Future<void> _browseFont() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['ttf', 'otf', 'ttc'],
    );
    final path = result?.files.single.path;
    if (path == null) return;
    var fontPath = path;
    final dataDir = PortableStore.dataDir;
    if (dataDir != null) {
      final fontsDir = Directory(
        '${dataDir.path}${Platform.pathSeparator}fonts',
      );
      if (!fontsDir.existsSync()) fontsDir.createSync(recursive: true);
      final name = path.split(Platform.pathSeparator).last;
      fontPath = '${fontsDir.path}${Platform.pathSeparator}$name';
      await File(path).copy(fontPath);
    }
    final family = fontPath
        .split(Platform.pathSeparator)
        .last
        .replaceFirst(RegExp(r'\.(ttf|otf|ttc)$'), '');
    await PortableStore.setValue('sub_font_file', fontPath);
    await PortableStore.setValue('sub_font', family);
    await _registerCustomFont(fontPath);
    if (mounted) setState(() => _subFont = 'CustomSubFont');
  }

  /// Inline segmented choice: options are always visible as chips,
  /// one click to switch. No bottom sheets — desktop-style settings
  /// interaction that also works fine on phones.
  Widget _choiceTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required List<(String, String)> options,
    required String current,
    required Future<void> Function(String) onPick,
  }) {
    // Platform decides, not window width: a Windows window at high
    // DPI / not maximized can be <700 logical px and must still get
    // desktop interaction. Wide Android tablets also get chips.
    final isDesktop = Platform.isWindows ||
        Platform.isLinux ||
        Platform.isMacOS ||
        MediaQuery.sizeOf(context).width > 900;
    if (!isDesktop) {
      // Phone: tap row -> bottom sheet (mobile convention).
      final currentLabel = options
          .firstWhere((o) => o.$1 == current, orElse: () => options.first)
          .$2;
      return ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(currentLabel),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () async {
          final picked = await showModalBottomSheet<String>(
            context: context,
            backgroundColor: kSurface,
            builder: (sheetContext) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(title: Text(title)),
                  for (final (value, label) in options)
                    ListTile(
                      leading: Icon(
                        value == current
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: value == current ? kAccent : null,
                      ),
                      title: Text(label),
                      onTap: () => Navigator.pop(sheetContext, value),
                    ),
                ],
              ),
            ),
          );
          if (picked != null) await onPick(picked);
        },
      );
    }
    // Desktop: Hills-style dropdown pill on the right.
    final currentLabel = options
        .firstWhere((o) => o.$1 == current, orElse: () => options.first)
        .$2;
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle, style: const TextStyle(color: kTextDim)),
      trailing: PopupMenuButton<String>(
        color: const Color(0xFF1C2129),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        onSelected: (v) => onPick(v),
        itemBuilder: (_) => [
          for (final (value, label) in options)
            PopupMenuItem<String>(
              value: value,
              child: Row(
                children: [
                  Icon(
                    value == current
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: value == current ? Colors.white : kTextDim,
                  ),
                  const SizedBox(width: 10),
                  Text(label),
                ],
              ),
            ),
        ],
        child: Container(
          width: 220,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          decoration: BoxDecoration(
            color: const Color(0xFF232830),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white12),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  currentLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15),
                ),
              ),
              const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toggleTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required Future<void> Function(bool) onChanged,
  }) {
    return SwitchListTile(
      secondary: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      value: value,
      activeThumbColor: Colors.black,
      activeTrackColor: Colors.white,
      onChanged: (v) => onChanged(v),
    );
  }

  Widget _colorRow({
    required String title,
    required String current,
    required Future<void> Function(String) onPick,
  }) {
    const palette = <(String, String)>[
      ('FFFFFF', '白'),
      ('FFE600', '黄'),
      ('7CFC00', '绿'),
      ('00E5FF', '青'),
      ('FF6EC7', '粉'),
      ('FF8A00', '橙'),
      ('000000', '黑'),
      ('B0B0B0', '灰'),
    ];
    return ListTile(
      title: Text(title),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Wrap(
          spacing: 10,
          children: [
            for (final (hex, label) in palette)
              GestureDetector(
                onTap: () => onPick(hex),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: Color(int.parse('FF$hex', radix: 16)),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: current == hex ? kAccent : Colors.white24,
                      width: current == hex ? 3 : 1,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11,
                      color: hex == 'FFFFFF' || hex == 'FFE600'
                          ? Colors.black
                          : Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sliderTile({
    required String title,
    required double value,
    required double min,
    required double max,
    required String display,
    required ValueChanged<double> onChanged,
    required VoidCallback onDone,
  }) {
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    if (!isDesktop) {
      return ListTile(
        title: Row(
          children: [
            Expanded(child: Text(title)),
            Text(display, style: const TextStyle(color: kTextDim)),
          ],
        ),
        subtitle: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          activeColor: Colors.white,
          onChanged: onChanged,
          onChangeEnd: (_) => onDone(),
        ),
      );
    }
    return ListTile(
      title: Text(title),
      trailing: SizedBox(
        width: 300,
        child: Row(
          children: [
            Expanded(
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                activeColor: Colors.white,
                inactiveColor: Colors.white24,
                onChanged: onChanged,
                onChangeEnd: (_) => onDone(),
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(display, textAlign: TextAlign.right),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title) {
    final key = _sectionKeys.putIfAbsent(title, () => GlobalKey());
    return Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(20, 30, 20, 10),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _settingsNavItem(String label) {
    final selected = _settingsCategory == label;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Material(
        color: selected ? const Color(0xFF2A2F38) : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          hoverColor: const Color(0xFF1A1E26),
          onTap: () {
            setState(() => _settingsCategory = label);
            final ctx = _sectionKeys[label]?.currentContext;
            if (ctx != null) {
              Scrollable.ensureVisible(
                ctx,
                duration: const Duration(milliseconds: 350),
                curve: Curves.easeOut,
              );
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
            child: Text(
              label,
              style: TextStyle(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : kTextDim,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(
        scaffoldBackgroundColor: const Color(0xFF0B0E13),
        listTileTheme: const ListTileThemeData(
          titleTextStyle: TextStyle(fontSize: 16, color: Colors.white),
          subtitleTextStyle: TextStyle(fontSize: 13, color: Color(0xFF9AA3AF)),
          tileColor: Color(0xFF12161D),
          contentPadding: EdgeInsets.symmetric(horizontal: 28, vertical: 10),
          shape: Border(
            bottom: BorderSide(color: Color(0xFF1E242E)),
          ),
        ),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.all(Colors.white),
          trackColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? Colors.white
                : const Color(0xFF2A2F38),
          ),
        ),
      ),
      child: Scaffold(
      backgroundColor: const Color(0xFF0B0E13),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B0E13),
        title: const Text(
          '设置',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      body: Builder(
        builder: (context) {
          final isDesktop = Platform.isWindows ||
              Platform.isLinux ||
              Platform.isMacOS;
          final content = Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1600),
              child: ListView(
                controller: _settingsScroll,
            children: [
              _section('服务器'),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('服务器地址'),
            subtitle: Text(widget.session.baseUrl),
          ),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('当前账号'),
            subtitle: Text(widget.session.username),
          ),
          _section('播放'),
          _choiceTile(
            icon: Icons.speed_outlined,
            title: '默认倍速',
            subtitle: '打开播放时自动应用',
            options: const [
              ('0.5', '0.5x'),
              ('0.75', '0.75x'),
              ('1.0', '1x'),
              ('1.25', '1.25x'),
              ('1.5', '1.5x'),
              ('2.0', '2x'),
              ('3.0', '3x'),
              ('5.0', '5x'),
            ],
            current: '$_defaultRate',
            onPick: (v) async {
              final rate = double.parse(v);
              await PortableStore.setValue('default_rate', rate);
              if (mounted) setState(() => _defaultRate = rate);
            },
          ),
          _sliderTile(
            title: '默认音量',
            value: _defaultVolume,
            min: 0,
            max: 100,
            display: '${_defaultVolume.round()}',
            onChanged: (v) => setState(() => _defaultVolume = v),
            onDone: () =>
                PortableStore.setValue('default_volume', _defaultVolume),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.subtitles_outlined),
            title: const Text('番号自动字幕'),
            subtitle: const Text('无中文内嵌/外挂字幕时，按番号去 SubtitleCat 搜简体字幕'),
            value: _autoSubtitle,
            activeThumbColor: Colors.black,
      activeTrackColor: Colors.white,
            onChanged: (v) async {
              setState(() => _autoSubtitle = v);
              await PortableStore.setValue(
                'auto_subtitle',
                v ? 'on' : 'off',
              );
            },
          ),
          _choiceTile(
            icon: Icons.memory_outlined,
            title: '解码方式',
            subtitle: switch (_decoderMode) {
              'auto' => '自动（mpv auto-safe）',
              'soft' => '软解（CPU 解码，兼容性最好、最耗电）',
              'hard-copy' => '硬解兼容模式（copy-back）',
              _ => '硬解（零拷贝，Intel 核显推荐）',
            },
            options: const [
              ('hard', '硬解（零拷贝）'),
              ('hard-copy', '硬解兼容模式（copy-back）'),
              ('auto', '自动'),
              ('soft', '软解'),
            ],
            current: _decoderMode,
            onPick: (v) async {
              await PortableStore.setValue('decoder_mode', v);
              if (mounted) setState(() => _decoderMode = v);
            },
          ),
          _section('手势与快捷键'),
          _choiceTile(
            icon: Icons.fast_forward_outlined,
            title: '快进/快退幅度',
            subtitle: '双击和方向键每次 ${_seekStep.round()} 秒，横滑按此倍数放大',
            options: const [
              ('5', '5 秒'),
              ('10', '10 秒'),
              ('15', '15 秒'),
              ('20', '20 秒'),
              ('30', '30 秒'),
              ('60', '60 秒'),
            ],
            current: '${_seekStep.round()}',
            onPick: (v) async {
              final step = double.parse(v);
              await PortableStore.setValue('seek_step', step);
              if (mounted) setState(() => _seekStep = step);
            },
          ),
          _toggleTile(
            icon: Icons.touch_app_outlined,
            title: '双击左右快进/快退',
            subtitle: '双击屏幕左/右三分之一区域',
            value: _doubleTapSeek,
            onChanged: (v) async {
              setState(() => _doubleTapSeek = v);
              await PortableStore.setValue(
                'gesture_double_tap_seek',
                v ? 'on' : 'off',
              );
            },
          ),
          _toggleTile(
            icon: Icons.swipe_outlined,
            title: '横滑快进/快退',
            subtitle: '左右滑动屏幕，幅度跟随滑动距离',
            value: _swipeSeek,
            onChanged: (v) async {
              setState(() => _swipeSeek = v);
              await PortableStore.setValue(
                'gesture_swipe_seek',
                v ? 'on' : 'off',
              );
            },
          ),
          _toggleTile(
            icon: Icons.brightness_6_outlined,
            title: '竖滑亮度/音量',
            subtitle: '左半屏调亮度，右半屏调音量',
            value: _verticalGesture,
            onChanged: (v) async {
              setState(() => _verticalGesture = v);
              await PortableStore.setValue(
                'gesture_vertical',
                v ? 'on' : 'off',
              );
            },
          ),
          _choiceTile(
            icon: Icons.ads_click_outlined,
            title: '单击屏幕',
            subtitle: _singleTapAction == 'chrome' ? '显示/隐藏控件' : '播放/暂停',
            options: const [
              ('chrome', '显示/隐藏控件'),
              ('playpause', '播放/暂停'),
            ],
            current: _singleTapAction,
            onPick: (v) async {
              await PortableStore.setValue('single_tap_action', v);
              if (mounted) setState(() => _singleTapAction = v);
            },
          ),
          _choiceTile(
            icon: Icons.fullscreen_outlined,
            title: '双击屏幕中间',
            subtitle: _doubleTapCenter == 'fullscreen' ? '全屏/退出全屏' : '播放/暂停',
            options: const [
              ('playpause', '播放/暂停'),
              ('fullscreen', '全屏/退出全屏'),
            ],
            current: _doubleTapCenter,
            onPick: (v) async {
              await PortableStore.setValue('double_tap_center', v);
              if (mounted) setState(() => _doubleTapCenter = v);
            },
          ),
          const ListTile(
            leading: Icon(Icons.keyboard_outlined),
            title: Text('PC 快捷键'),
            subtitle: Text(
              '空格/K 播放暂停 · ←/→ 或 J/L 快退快进 · ↑/↓ 音量 · '
              'F/回车 全屏 · Esc 退出全屏 · M 静音 · [ ] 倍速',
            ),
          ),
          _section('字幕样式'),
          // Fixed-size preview (HGhubX style): the box never grows,
          // preview font is capped so layout stays put.
          Container(
            height: 96,
            margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF1A1A1E),
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              color: Color(
                int.parse('FF$_subBgColor', radix: 16),
              ).withValues(alpha: _subBgOpacity),
              child: Text(
                '字幕预览 Subtitle Preview',
                maxLines: 1,
                style: TextStyle(
                  fontWeight: _subBold ? FontWeight.w700 : FontWeight.normal,
                  fontFamily: _subFont == 'sans-serif' ? null : _subFont,
                  fontSize: (_subFontSize * 0.45).clamp(16, 30).toDouble(),
                  color: Color(
                    int.parse('FF$_subColor', radix: 16),
                  ).withValues(alpha: _subOpacity),
                  shadows: [
                    Shadow(
                      color: Colors.black,
                      blurRadius: _subBorder * 2,
                      offset: const Offset(1, 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _colorRow(
            title: '字幕颜色',
            current: _subColor,
            onPick: (hex) async {
              await PortableStore.setValue('sub_color', hex);
              if (mounted) setState(() => _subColor = hex);
            },
          ),
          _colorRow(
            title: '背景色',
            current: _subBgColor,
            onPick: (hex) async {
              await PortableStore.setValue('sub_bg_color', hex);
              if (mounted) setState(() => _subBgColor = hex);
            },
          ),
          _sliderTile(
            title: '背景不透明度',
            value: _subBgOpacity,
            min: 0,
            max: 1.0,
            display: '${(_subBgOpacity * 100).round()}%',
            onChanged: (v) => setState(() => _subBgOpacity = v),
            onDone: () =>
                PortableStore.setValue('sub_bg_opacity', _subBgOpacity),
          ),
          _sliderTile(
            title: '字号',
            value: _subFontSize,
            min: 50,
            max: 100,
            display: '${_subFontSize.round()}',
            onChanged: (v) => setState(() => _subFontSize = v),
            onDone: () =>
                PortableStore.setValue('sub_font_size', _subFontSize),
          ),
          _sliderTile(
            title: '不透明度',
            value: _subOpacity,
            min: 0.1,
            max: 1.0,
            display: '${(_subOpacity * 100).round()}%',
            onChanged: (v) => setState(() => _subOpacity = v),
            onDone: () => PortableStore.setValue('sub_opacity', _subOpacity),
          ),
          _sliderTile(
            title: '描边',
            value: _subBorder,
            min: 0,
            max: 6,
            display: _subBorder.toStringAsFixed(1),
            onChanged: (v) => setState(() => _subBorder = v),
            onDone: () =>
                PortableStore.setValue('sub_border_size', _subBorder),
          ),
          _sliderTile(
            title: '底部距离',
            value: _subBottom,
            min: 0,
            max: 200,
            display: '${_subBottom.round()}',
            onChanged: (v) => setState(() => _subBottom = v),
            onDone: () => PortableStore.setValue('sub_bottom', _subBottom),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.format_bold_outlined),
            title: const Text('字幕粗体'),
            value: _subBold,
            onChanged: (v) async {
              await PortableStore.setValue('sub_bold', v ? 'on' : 'off');
              if (mounted) setState(() => _subBold = v);
            },
          ),
          _choiceTile(
            icon: Icons.font_download_outlined,
            title: '字幕字体',
            subtitle: '当前：$_subFont',
            options: const [
              ('sans-serif', '默认'),
              ('Microsoft YaHei UI', '雅黑 UI'),
              ('KaiTi', '楷体'),
              ('STKaiti', '华文楷体'),
              ('SimSun', '宋体'),
            ],
            current: _subFont,
            onPick: (v) async {
              await PortableStore.setValue('sub_font', v);
              if (mounted) setState(() => _subFont = v);
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(72, 0, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _browseFont,
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: const Text('浏览本地字体文件…'),
              ),
            ),
          ),
          _section('数据'),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: const Text('数据目录（便携版）'),
            subtitle: Text(PortableStore.dataDirDescription),
          ),
          ListTile(
            leading: const Icon(Icons.tune_outlined),
            title: const Text('mpv 配置'),
            subtitle: const Text('mpv.conf，播放时应用'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const MpvConfigPage(),
              ),
            ),
          ),
          _section('关于'),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('Emby Player'),
            subtitle: Text('Flutter + media_kit / libmpv 直连播放'),
          ),
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onLogout();
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.redAccent,
                side: const BorderSide(color: Colors.redAccent),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.logout_rounded),
              label: const Text('退出登录'),
            ),
          ),
              const SizedBox(height: 32),
              ],
              ),
            ),
          );
          if (!isDesktop) return content;
          // Hills-style settings: left category nav, right content.
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 240,
                child: ListView(
                  padding: const EdgeInsets.only(top: 16),
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(30, 8, 20, 10),
                      child: Text(
                        '通用',
                        style: TextStyle(
                          color: kTextDim,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _settingsNavItem('服务器'),
                    _settingsNavItem('播放'),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(30, 22, 20, 10),
                      child: Text(
                        '播放器',
                        style: TextStyle(
                          color: kTextDim,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _settingsNavItem('手势与快捷键'),
                    _settingsNavItem('字幕样式'),
                    _settingsNavItem('数据'),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(30, 22, 20, 10),
                      child: Text(
                        '关于',
                        style: TextStyle(
                          color: kTextDim,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _settingsNavItem('关于'),
                  ],
                ),
              ),
              Expanded(child: content),
            ],
          );
        },
      ),
      ),
    );
  }
}


// ------------------------------------------------------------- mpv config

/// Default mpv.conf template, based on the owner's own mpv config
/// (subset that applies to embedded libmpv playback).
const _defaultMpvConf = '''# mpv 配置，# 为注释。保存后下次播放生效。
# 窗口/OSD/OSC 类选项在内嵌播放器里不生效，会被忽略。

## 解码/渲染（Intel 核显 10 代及以上优化）##
# QuickSync 硬解 + D3D11 零拷贝，帧不回读内存，GPU 占用最低
hwdec=d3d11va
d3d11va-zero-copy=yes
gpu-api=d3d11
# 核显缩放用 bilinear 就够，lanczos/ewa 在 4K 下会吃满核显
scale=bilinear
cscale=bilinear
dscale=bilinear
# 关掉昂贵的后处理，核显带不动还掉帧
deband=no
interpolation=no
video-sync=audio

## 缓存 ##
cache=yes
demuxer-max-bytes=64MiB
demuxer-max-back-bytes=32MiB
demuxer-readahead-secs=20
hr-seek=yes

## 音频/字幕 ##
audio-pitch-correction=yes
alang=zh,chi,chs,sc,zh-hans,en,eng
slang=zh,chi,chs,sc,zh-hans,en,eng
sub-auto=fuzzy
sub-font-size=44
sub-border-size=2
sub-ass-force-margins=yes

## 其它 ##
volume=60
volume-max=100
''';

class MpvConfigPage extends StatefulWidget {
  const MpvConfigPage({super.key});

  @override
  State<MpvConfigPage> createState() => _MpvConfigPageState();
}

class _MpvConfigPageState extends State<MpvConfigPage> {
  final _controller = TextEditingController();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    PortableStore.readMpvConf().then((content) {
      if (!mounted) return;
      setState(() {
        _controller.text = content ?? _defaultMpvConf;
        _loading = false;
      });
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await PortableStore.writeMpvConf(_controller.text);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已保存，下次播放生效')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kBg,
        title: const Text(
          'mpv 配置',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          TextButton(
            onPressed: () => setState(() => _controller.text = _defaultMpvConf),
            child: const Text('恢复默认'),
          ),
          FilledButton(
            onPressed: _loading ? null : _save,
            style: FilledButton.styleFrom(
              backgroundColor: kAccent,
              foregroundColor: const Color(0xFF06231E),
            ),
            child: const Text('保存'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kAccent))
          : Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '文件位置：${PortableStore.dataDirDescription}'
                    '${PortableStore.isDesktop ? '/mpv.conf' : ''}，'
                    '也可以直接用记事本编辑。',
                    style: const TextStyle(color: kTextDim, fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontFamilyFallback: ['monospace'],
                        fontSize: 13.5,
                        height: 1.5,
                      ),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: kSurface,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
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

// ------------------------------------------------------------------ misc

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 120),
        const Icon(Icons.cloud_off_outlined, size: 48, color: kTextDim),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(message, textAlign: TextAlign.center),
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton(
            onPressed: onRetry,
            style: FilledButton.styleFrom(
              backgroundColor: kAccent,
              foregroundColor: const Color(0xFF06231E),
            ),
            child: const Text('重试'),
          ),
        ),
      ],
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.inbox_outlined, size: 48, color: kTextDim),
          const SizedBox(height: 12),
          Text(message, style: const TextStyle(color: kTextDim)),
        ],
      ),
    );
  }
}
