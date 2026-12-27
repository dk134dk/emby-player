import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'emby_api.dart';
import 'models.dart';
import 'screens.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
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
      title: 'Emby Player 验证版',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: Brightness.dark,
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
