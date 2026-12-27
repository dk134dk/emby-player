import 'package:material_ui/material_ui.dart';

import 'emby_api.dart';
import 'models.dart';
import 'player_page.dart';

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Emby Player 验证版')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.movie_outlined, size: 56),
                  const SizedBox(height: 12),
                  Text(
                    '登录 Emby 服务器',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _server,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: '服务器地址',
                      hintText: 'http://192.168.1.10:8096 或 https://域名/emby',
                      prefixIcon: Icon(Icons.dns_outlined),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? '请输入服务器地址' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _username,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: '用户名',
                      prefixIcon: Icon(Icons.person_outline),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? '请输入用户名' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _password,
                    obscureText: !_showPassword,
                    decoration: InputDecoration(
                      labelText: '密码',
                      prefixIcon: const Icon(Icons.lock_outline),
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showPassword
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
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
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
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

class _HomePageState extends State<HomePage> {
  late final EmbyApi _api = EmbyApi(widget.session);
  late Future<List<LibraryView>> _future = _api.views();

  Future<void> _refresh() async {
    setState(() => _future = _api.views());
    await _future;
  }

  Future<void> _logout() async {
    await SessionStore().clear();
    widget.onLogout();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('媒体库'),
        actions: [
          IconButton(
            tooltip: '退出登录（${widget.session.username}）',
            icon: const Icon(Icons.logout),
            onPressed: _logout,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<LibraryView>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return _ErrorView(
                message: snap.error.toString(),
                onRetry: _refresh,
              );
            }
            final views = snap.data ?? const <LibraryView>[];
            if (views.isEmpty) {
              return const _EmptyView(message: '服务器上没有可访问的媒体库');
            }
            return LayoutBuilder(
              builder: (context, constraints) {
                final cols = _columnsForWidth(constraints.maxWidth);
                return GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.4,
                  ),
                  itemCount: views.length,
                  itemBuilder: (context, i) {
                    final view = views[i];
                    return Card(
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => LibraryPage(api: _api, view: view),
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              view.collectionType == 'tvshows'
                                  ? Icons.live_tv_outlined
                                  : Icons.movie_outlined,
                              size: 40,
                            ),
                            const SizedBox(height: 8),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Text(
                                view.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// Poster-wall column count by available width:
/// phone / tablet / Windows desktop breakpoints.
int _columnsForWidth(double width) {
  if (width < 600) return 3; // phone portrait
  if (width < 900) return 4; // phone landscape / small tablet
  if (width < 1200) return 5; // tablet / small window
  if (width < 1600) return 6; // desktop window
  return 8; // large desktop
}

// ---------------------------------------------------------------- library

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.api, required this.view});

  final EmbyApi api;
  final LibraryView view;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  late Future<List<MediaItem>> _future = widget.api.items(widget.view.id);

  Future<void> _refresh() async {
    setState(() => _future = widget.api.items(widget.view.id));
    await _future;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.view.name)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<MediaItem>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return _ErrorView(
                message: snap.error.toString(),
                onRetry: _refresh,
              );
            }
            final items = snap.data ?? const <MediaItem>[];
            if (items.isEmpty) {
              return const _EmptyView(message: '这个媒体库里暂无电影 / 剧集');
            }
            return LayoutBuilder(
              builder: (context, constraints) {
                final cols = _columnsForWidth(constraints.maxWidth);
                return GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    // Poster (2:3) + title/year lines below.
                    childAspectRatio: 0.52,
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
            );
          },
        ),
      ),
    );
  }
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.api,
    required this.item,
    required this.onTap,
  });

  final EmbyApi api;
  final MediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(
                    api.posterUrl(item.id),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      child: const Icon(Icons.movie_outlined, size: 40),
                    ),
                    loadingBuilder: (_, child, progress) => progress == null
                        ? child
                        : Container(
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                            child: const Center(
                              child: CircularProgressIndicator(),
                            ),
                          ),
                  ),
                  if (item.hasResume && item.playedPercentage != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: (item.playedPercentage! / 100).clamp(0, 1),
                        minHeight: 4,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          if (item.productionYear != null)
            Text(
              '${item.productionYear}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------- detail

class DetailPage extends StatefulWidget {
  const DetailPage({super.key, required this.api, required this.item});

  final EmbyApi api;
  final MediaItem item;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late final Future<MediaItem> _detailFuture = widget.api.itemDetail(widget.item.id);
  Future<List<MediaItem>>? _episodesFuture;

  @override
  void initState() {
    super.initState();
    if (widget.item.isSeries) {
      _episodesFuture = widget.api.episodes(widget.item.id);
    }
  }

  void _play(MediaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(api: widget.api, item: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.item.name)),
      body: FutureBuilder<MediaItem>(
        future: _detailFuture,
        builder: (context, snap) {
          // Fall back to the list item while detail loads / on error so
          // the page is never a dead end.
          final item = snap.data ?? widget.item;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      widget.api.posterUrl(item.id, maxWidth: 300),
                      width: 140,
                      height: 210,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 140,
                        height: 210,
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                        child: const Icon(Icons.movie_outlined, size: 48),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.displayTitle,
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            if (item.productionYear != null)
                              Text('${item.productionYear}'),
                            if (item.communityRating != null)
                              Text(
                                '★ ${item.communityRating!.toStringAsFixed(1)}',
                              ),
                            if (item.duration > Duration.zero)
                              Text(formatDuration(item.duration)),
                            Text(item.isSeries ? '剧集' : '电影'),
                          ],
                        ),
                        if (item.hasResume) ...[
                          const SizedBox(height: 12),
                          LinearProgressIndicator(
                            value: item.playedPercentage == null
                                ? null
                                : (item.playedPercentage! / 100).clamp(0, 1),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '已看到 ${formatDuration(item.resumePosition)}'
                            '${item.duration > Duration.zero ? ' / ${formatDuration(item.duration)}' : ''}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                        if (!item.isSeries) ...[
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: () => _play(item),
                            icon: const Icon(Icons.play_arrow),
                            label: Text(
                              item.hasResume
                                  ? '继续播放 ${formatDuration(item.resumePosition)}'
                                  : '播放',
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (snap.hasError) ...[
                const SizedBox(height: 12),
                Text(
                  '详情加载失败：${snap.error}',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (item.overview != null && item.overview!.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('简介', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(item.overview!),
              ],
              if (item.isSeries) ...[
                const SizedBox(height: 20),
                Text('选集', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                FutureBuilder<List<MediaItem>>(
                  future: _episodesFuture,
                  builder: (context, epSnap) {
                    if (epSnap.connectionState == ConnectionState.waiting) {
                      return const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (epSnap.hasError) {
                      return Text('集数加载失败：${epSnap.error}');
                    }
                    final episodes = epSnap.data ?? const <MediaItem>[];
                    if (episodes.isEmpty) {
                      return const Text('暂无集数');
                    }
                    return Column(
                      children: [
                        for (final ep in episodes)
                          ListTile(
                            leading: const Icon(Icons.play_circle_outline),
                            title: Text(ep.displayTitle),
                            subtitle: Text(
                              [
                                if (ep.duration > Duration.zero)
                                  formatDuration(ep.duration),
                                if (ep.hasResume)
                                  '继续 ${formatDuration(ep.resumePosition)}',
                              ].join(' · '),
                            ),
                            trailing:
                                ep.hasResume && ep.playedPercentage != null
                                ? SizedBox(
                                    width: 64,
                                    child: LinearProgressIndicator(
                                      value: (ep.playedPercentage! / 100).clamp(
                                        0,
                                        1,
                                      ),
                                    ),
                                  )
                                : null,
                            onTap: () => _play(ep),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ],
          );
        },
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
        const Icon(Icons.cloud_off_outlined, size: 48),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(message, textAlign: TextAlign.center),
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton(onPressed: onRetry, child: const Text('重试')),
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
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 120),
        const Icon(Icons.inbox_outlined, size: 48),
        const SizedBox(height: 12),
        Text(message, textAlign: TextAlign.center),
      ],
    );
  }
}
