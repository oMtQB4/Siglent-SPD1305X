import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spd1305x/services/settings_store.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('spd1305x_settings_');
  });

  tearDown(() => directory.delete(recursive: true));

  File settingsFile() =>
      File('${directory.path}${Platform.pathSeparator}settings.json');

  test('starts empty', () async {
    final store = await FileSettingsStore.open(directory: directory);

    expect(store.read('host'), isNull);
    expect(settingsFile().existsSync(), isFalse);
  });

  test('keeps values across restarts', () async {
    final store = await FileSettingsStore.open(directory: directory);
    await store.write('host', '10.0.0.7');
    await store.write('presets', '[{"name":"ä \\"quoted\\""}]');

    final reopened = await FileSettingsStore.open(directory: directory);

    expect(reopened.read('host'), '10.0.0.7');
    expect(reopened.read('presets'), '[{"name":"ä \\"quoted\\""}]');
  });

  test('keeps every value when several are written at once', () async {
    final store = await FileSettingsStore.open(directory: directory);

    await Future.wait([
      for (var i = 0; i < 20; i++) store.write('key$i', 'value$i'),
    ]);

    final reopened = await FileSettingsStore.open(directory: directory);
    for (var i = 0; i < 20; i++) {
      expect(reopened.read('key$i'), 'value$i');
    }
    expect(directory.listSync().map((f) => f.uri.pathSegments.last), [
      'settings.json',
    ]);
  });

  test('creates its directory when first writing', () async {
    final nested = Directory('${directory.path}/a/b');
    final store = await FileSettingsStore.open(directory: nested);

    await store.write('port', '5025');

    final reopened = await FileSettingsStore.open(directory: nested);
    expect(reopened.read('port'), '5025');
  });

  test('starts over from a file it cannot read', () async {
    for (final content in ['', 'not json', '[1, 2]', '{"host": 5}']) {
      settingsFile().writeAsStringSync(content);

      final store = await FileSettingsStore.open(directory: directory);
      expect(store.read('host'), isNull, reason: content);

      await store.write('host', 'spd1305x');
      final reopened = await FileSettingsStore.open(directory: directory);
      expect(reopened.read('host'), 'spd1305x', reason: content);
    }
  });

  test('keeps a file it cannot read, and says so', () async {
    // A hand-edited file with one comma too many, and a lot of presets.
    const content = '{"host": "10.0.0.7", "presets": "[…]",}';
    settingsFile().writeAsStringSync(content);

    final store = await FileSettingsStore.open(directory: directory);
    expect(store.problem.value, contains('could not be read'));
    expect(store.problem.value, contains('settings.json.bad'));
    await store.write('host', 'spd1305x');

    expect(File('${settingsFile().path}.bad').readAsStringSync(), content);
    expect(settingsFile().readAsStringSync(), contains('spd1305x'));
  });

  test('has nothing to report while all is well', () async {
    final store = await FileSettingsStore.open(directory: directory);
    expect(store.problem.value, isNull);

    await store.write('host', 'spd1305x');
    expect(store.problem.value, isNull);

    final reopened = await FileSettingsStore.open(directory: directory);
    expect(reopened.problem.value, isNull);
  });

  test('two running apps do not share a temporary file', () async {
    final store = await FileSettingsStore.open(directory: directory);
    // Left behind by another instance that is in the middle of saving.
    final other = File('${settingsFile().path}.1.tmp')..writeAsStringSync('{');

    await store.write('host', 'spd1305x');

    expect(other.readAsStringSync(), '{');
    final reopened = await FileSettingsStore.open(directory: directory);
    expect(reopened.read('host'), 'spd1305x');
  });

  test('works without a place to write to', () async {
    // A file where the directory should be makes every save fail.
    final blocked = Directory('${settingsFile().path}/below');
    settingsFile().writeAsStringSync('{}');
    final store = await FileSettingsStore.open(directory: blocked);

    expect(store.problem.value, isNull);
    await store.write('host', '10.0.0.7');

    expect(store.read('host'), '10.0.0.7');
    // The user learns that this will not survive a restart.
    expect(store.problem.value, contains('could not be saved'));
  });

  group('default directory', () {
    String? directoryOn(
      String os, [
      Map<String, String> environment = const {},
    ]) => FileSettingsStore.defaultDirectory(
      operatingSystem: os,
      environment: environment,
      temporaryDirectory: '/data/user/0/com.example.spd1305x/code_cache',
    );

    test('follows each platform', () {
      expect(
        directoryOn('macos', {'HOME': '/Users/me'}),
        '/Users/me/Library/Application Support/spd1305x',
      );
      expect(
        directoryOn('ios', {'HOME': '/var/mobile/Containers/Data/App/1'}),
        '/var/mobile/Containers/Data/App/1/Library/Application Support/spd1305x',
      );
      expect(
        directoryOn('linux', {'HOME': '/home/me'}),
        '/home/me/.config/spd1305x',
      );
      expect(
        directoryOn('linux', {'HOME': '/home/me', 'XDG_CONFIG_HOME': '/cfg'}),
        '/cfg/spd1305x',
      );
      expect(
        directoryOn('windows', {'APPDATA': r'C:\Users\me\AppData\Roaming'}),
        r'C:\Users\me\AppData\Roaming\spd1305x',
      );
      expect(
        directoryOn('android'),
        '/data/user/0/com.example.spd1305x/files/spd1305x',
      );
    });

    test('is missing where the platform offers none', () {
      expect(directoryOn('macos'), isNull);
      expect(directoryOn('linux', {'HOME': ''}), isNull);
      expect(directoryOn('windows'), isNull);
      expect(directoryOn('fuchsia', {'HOME': '/home/me'}), isNull);
    });
  });
}
