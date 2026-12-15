import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Where the app keeps what should survive a restart: the connection
/// settings and the presets.
abstract interface class SettingsStore {
  String? read(String key);

  Future<void> write(String key, String value);

  /// What the user should know about their settings, such as that they
  /// cannot be saved. Null while all is well.
  ValueListenable<String?> get problem;
}

/// Keeps settings for the lifetime of the app only.
class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([Map<String, String>? initial, String? problem])
    : values = {...?initial},
      problem = ValueNotifier(problem);

  final Map<String, String> values;

  @override
  final ValueNotifier<String?> problem;

  @override
  String? read(String key) => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

/// Keeps settings in a JSON file.
///
/// Plain `dart:io` on purpose: a storage plugin would add native code, and
/// with it build requirements, to every platform for the sake of one small
/// file.
class FileSettingsStore implements SettingsStore {
  FileSettingsStore._(this._file, this._values, String? problem)
    : problem = ValueNotifier(problem);

  static const fileName = 'settings.json';

  static const _notKept =
      'Settings and presets cannot be saved here; they last until the app '
      'is closed.';

  /// Opens the settings in [directory], by default the place the platform
  /// reserves for application data. Where there is no such place, or it
  /// cannot be read, the app still works: it just starts with defaults and
  /// forgets its settings when it is closed, and [problem] says so.
  static Future<SettingsStore> open({Directory? directory}) async {
    try {
      final path = directory?.path ?? defaultDirectory();
      if (path == null) return MemorySettingsStore(null, _notKept);
      final file = File('$path${Platform.pathSeparator}$fileName');
      final (values, problem) = await _read(file);
      return FileSettingsStore._(file, values, problem);
    } catch (_) {
      return MemorySettingsStore(null, _notKept);
    }
  }

  /// The directory for the app's settings on [operatingSystem], worked out
  /// from the [environment] the way each platform lays out its application
  /// data. Returns null if the platform has no such place.
  static String? defaultDirectory({
    String? operatingSystem,
    Map<String, String>? environment,
    String? temporaryDirectory,
  }) {
    final os = operatingSystem ?? Platform.operatingSystem;
    final env = environment ?? Platform.environment;
    const app = 'spd1305x';
    String? under(String? base, String rest) =>
        base == null || base.isEmpty ? null : '$base/$rest';

    switch (os) {
      case 'windows':
        final base = env['APPDATA'];
        return base == null || base.isEmpty ? null : '$base\\$app';
      case 'macos' || 'ios':
        // In a sandboxed app, HOME is the app's own container.
        return under(env['HOME'], 'Library/Application Support/$app');
      case 'linux':
        final config = env['XDG_CONFIG_HOME'];
        return config != null && config.isNotEmpty
            ? '$config/$app'
            : under(env['HOME'], '.config/$app');
      case 'android':
        // There is no environment to ask. The temporary directory is the
        // app's cache folder, a sibling of its "files" folder.
        final temp = temporaryDirectory ?? Directory.systemTemp.path;
        final end = temp.lastIndexOf('/');
        return end <= 0 ? null : '${temp.substring(0, end)}/files/$app';
      default:
        return null;
    }
  }

  /// The values in [file], and what to tell the user about it, if anything.
  static Future<(Map<String, String>, String?)> _read(File file) async {
    if (!await file.exists()) return (<String, String>{}, null);
    try {
      final decoded = jsonDecode(await file.readAsString());
      return (
        {
          for (final MapEntry(:key, :value) in (decoded as Map).entries)
            if (key is String && value is String) key: value,
        },
        null,
      );
    } catch (_) {
      // The next write replaces the file. Keep what is in it now: it may be
      // a hand-edited file with one comma too many and a lot of presets.
      final kept = '${file.path}.bad';
      try {
        await file.copy(kept);
        return (
          <String, String>{},
          'The settings file could not be read, so the app started with '
              'defaults. The old file was kept as $kept',
        );
      } catch (_) {
        return (
          <String, String>{},
          'The settings file could not be read, so the app started with '
              'defaults.',
        );
      }
    }
  }

  final File _file;
  final Map<String, String> _values;
  Future<void> _saving = Future<void>.value();

  @override
  final ValueNotifier<String?> problem;

  @override
  String? read(String key) => _values[key];

  @override
  Future<void> write(String key, String value) {
    _values[key] = value;
    // One save after the other, each with the values as they are by then.
    return _saving = _saving.then((_) => _save());
  }

  Future<void> _save() async {
    try {
      await _file.parent.create(recursive: true);
      // Write next to the file and rename, so that a crash halfway never
      // leaves a truncated settings file behind.
      // The name is this process's own, so that a second running app does
      // not write into the same temporary file.
      final temporary = File('${_file.path}.$pid.tmp');
      await temporary.writeAsString(jsonEncode(_values), flush: true);
      await temporary.rename(_file.path);
      if (problem.value == _notSaved) problem.value = null;
    } catch (_) {
      // The app carries on with what it has in memory, and says so rather
      // than let the user build a list of presets that is gone tomorrow.
      problem.value = _notSaved;
    }
  }

  static const _notSaved =
      'Settings and presets could not be saved; changes last until the app '
      'is closed.';
}
