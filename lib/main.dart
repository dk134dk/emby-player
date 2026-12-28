import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'emby_api.dart';
import 'models.dart';
import 'screens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    await windowManager.ensureInitialized();
    // Hills-style: hide the native title bar, we draw our own
    // floating window controls.
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    await windowManager.setTitle('Emby Player');
  }
  runApp(const EmbyPlayerApp());
}

class EmbyPlayerApp extends StatefulWidget {
  const EmbyPlayerApp({super.key});

  @override
  State<EmbyPlayerApp> createState() => _EmbyPlayerAppState();
}

class _EmbyPlayerAppState extends State<EmbyPlayerApp> {
  EmbySession? _session;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final session = await SessionStore().load();
    if (!mounted) return;
    setState(() {
      _session = session;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Emby Player',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        // Clean UI sans like Hills instead of Flutter's default
        // fallback on Windows; YaHei UI first, then platform CJK fonts.
        fontFamily: 'NotoSansSC',
        fontFamilyFallback: const [
          'Microsoft YaHei',
          'PingFang SC',
          'Noto Sans CJK SC',
          'Noto Sans SC',
          'Segoe UI',
          'Microsoft YaHei UI',
          'sans-serif',
        ],
        // Hills text hierarchy: medium body, tight titles, relaxed
        // line height. Variable font weight via fontVariations.
        textTheme: const TextTheme(
          bodyLarge: TextStyle(
            fontSize: 16,
            height: 1.45,
            fontWeight: FontWeight.w400,
          ),
          bodyMedium: TextStyle(
            fontSize: 15,
            height: 1.5,
            fontWeight: FontWeight.w400,
          ),
          bodySmall: TextStyle(
            fontSize: 12.5,
            height: 1.4,
            color: Color(0xFF9AA3AF),
            fontWeight: FontWeight.w400,
          ),
          titleLarge: TextStyle(
            fontSize: 22,
            height: 1.25,
            letterSpacing: -0.3,
            fontWeight: FontWeight.w700,
          ),
          titleMedium: TextStyle(
            fontSize: 16,
            height: 1.3,
            fontWeight: FontWeight.w600,
          ),
        ),
        scaffoldBackgroundColor: const Color(0xFF0B0E13),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF2DD4BF),
          secondary: Color(0xFF2DD4BF),
          surface: Color(0xFF151D27),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0A0E13),
          foregroundColor: Colors.white,
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
        useMaterial3: true,
      ),
      builder: (context, child) {
        final isDesktop =
            Platform.isWindows || Platform.isLinux || Platform.isMacOS;
        if (!isDesktop || child == null) return child ?? const SizedBox();
        return Stack(
          children: [
            child,
            // Drag region along the top edge.
            Positioned(
              top: 0,
              left: 0,
              right: 180,
              height: 28,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => windowManager.startDragging(),
                onDoubleTap: () async {
                  if (await windowManager.isMaximized()) {
                    await windowManager.unmaximize();
                  } else {
                    await windowManager.maximize();
                  }
                },
              ),
            ),
            Positioned(
              top: 14,
              right: 16,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _WindowButton(
                      icon: Icons.remove_rounded,
                      onTap: () => windowManager.minimize(),
                    ),
                    _WindowButton(
                      icon: Icons.crop_square_rounded,
                      onTap: () async {
                        if (await windowManager.isMaximized()) {
                          await windowManager.unmaximize();
                        } else {
                          await windowManager.maximize();
                        }
                      },
                    ),
                    _WindowButton(
                      icon: Icons.close_rounded,
                      danger: true,
                      onTap: () => windowManager.close(),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
      home: _loading
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : _session == null
          ? LoginPage(onLoggedIn: (s) => setState(() => _session = s))
          : HomePage(
              session: _session!,
              onLogout: () => setState(() => _session = null),
            ),
    );
  }
}


class _WindowButton extends StatefulWidget {
  const _WindowButton({
    required this.icon,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final bool danger;

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 44,
          height: 36,
          decoration: BoxDecoration(
            color: _hover
                ? (widget.danger
                      ? const Color(0xFFE81123)
                      : Colors.white24)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Icon(widget.icon, size: 16, color: Colors.white),
        ),
      ),
    );
  }
}
