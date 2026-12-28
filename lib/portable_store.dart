import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Portable data storage.
///
/// On desktop (Windows/Linux/macOS) all app data lives in a `data`
/// folder next to the executable — settings.json, mpv.conf — so the
/// app is truly portable: copy the folder, keep your login/settings,
/// delete the folder and nothing is left behind. If the program
/// directory is not writable (e.g. installed under Program Files),
/// it falls back to shared_preferences so the app still works.
/// Android keeps using shared_preferences (no portable concept there).
class PortableStore {
  PortableStore._();

  static bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// `<exe dir>/data`, or null when not desktop / not writable.
  static Directory? get dataDir {
    if (!isDesktop) return null;
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final dir = Directory('${exeDir.path}${Platform.pathSeparator}data');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // Probe writability once per call; cheap and always current.
      final probe = File('${dir.path}${Platform.pathSeparator}.write-test');
      probe.writeAsStringSync('ok');
      probe.deleteSync();
      return dir;
    } catch (_) {
      return null;
    }
  }

  static String get dataDirDescription {
    final dir = dataDir;
    if (dir != null) return dir.path;
    return isDesktop ? '程序目录不可写，已回退到系统应用数据目录' : '应用私有存储';
  }

  static File? get _settingsFile {
    final dir = dataDir;
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}settings.json');
  }

  static File? get mpvConfFile {
    final dir = dataDir;
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}mpv.conf');
  }

  static Future<Map<String, dynamic>> _readAll() async {
    final file = _settingsFile;
    if (file == null) {
      final prefs = await SharedPreferences.getInstance();
      return {
        for (final key in prefs.getKeys()) key: prefs.get(key),
      };
    }
    try {
      if (!file.existsSync()) return {};
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map ? decoded.cast<String, dynamic>() : {};
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeAll(Map<String, dynamic> values) async {
    final file = _settingsFile;
    if (file == null) {
      final prefs = await SharedPreferences.getInstance();
      for (final entry in values.entries) {
        final value = entry.value;
        if (value is String) {
          await prefs.setString(entry.key, value);
        } else if (value is double) {
          await prefs.setDouble(entry.key, value);
        } else if (value is int) {
          await prefs.setInt(entry.key, value);
        } else if (value is bool) {
          await prefs.setBool(entry.key, value);
        }
      }
      return;
    }
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(values),
    );
  }

  /// Synchronous read for values needed before async init finishes
  /// (e.g. decoder mode when constructing the player). Desktop reads
  /// settings.json directly; elsewhere returns the in-memory cache.
  static final Map<String, Object?> syncCache = {};

  static String? getStringSync(String key) {
    final cached = syncCache[key];
    if (cached is String) return cached;
    final file = _settingsFile;
    if (file == null) return null;
    try {
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map && decoded[key] is String) {
        return decoded[key] as String;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  static Future<String?> getString(String key) async {
    final value = (await _readAll())[key];
    return value is String ? value : null;
  }

  static Future<double?> getDouble(String key) async {
    final value = (await _readAll())[key];
    return value is num ? value.toDouble() : null;
  }

  static Future<void> setValue(String key, Object value) async {
    syncCache[key] = value;
    final values = await _readAll();
    values[key] = value;
    await _writeAll(values);
  }

  static Future<void> removeKeys(List<String> keys) async {
    final file = _settingsFile;
    if (file == null) {
      final prefs = await SharedPreferences.getInstance();
      for (final key in keys) {
        await prefs.remove(key);
      }
      return;
    }
    final values = await _readAll();
    for (final key in keys) {
      values.remove(key);
    }
    await _writeAll(values);
  }

  /// mpv.conf contents; stored as a real file in the data dir on
  /// desktop so it can also be edited externally, like mpv itself.
  static Future<String?> readMpvConf() async {
    final file = mpvConfFile;
    if (file != null) {
      try {
        if (file.existsSync()) return await file.readAsString();
      } catch (_) {
        return null;
      }
      return null;
    }
    return getString('mpv_conf');
  }

  static Future<void> writeMpvConf(String content) async {
    final file = mpvConfFile;
    if (file != null) {
      await file.writeAsString(content);
      return;
    }
    await setValue('mpv_conf', content);
  }
}
