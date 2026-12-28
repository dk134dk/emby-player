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
        fontFamily: 'Segoe UI Variable Text',
        fontFamilyFallback: const [
          'Microsoft YaHei',
          'PingFang SC',
          'Noto Sans CJK SC',
          'Noto Sans SC',
          'Segoe UI',
          'Microsoft YaHei UI',
          'sans-serif',
        ],
        scaffoldBackgroundColor: const Color(0xFF000000),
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
