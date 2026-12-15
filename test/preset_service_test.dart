import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:spd1305x/services/preset_service.dart';
import 'package:spd1305x/services/settings_store.dart';

void main() {
  test('starts with the default presets', () {
    final service = PresetService(MemorySettingsStore());

    expect(service.presets, PresetService.defaultPresets);
  });

  test('remembers added, changed and removed presets', () async {
    final store = MemorySettingsStore();
    final service = PresetService(store);

    final added = await service.add(
      name: 'Motor',
      voltage: 24,
      current: 2.5,
      description: 'Test bench',
    );
    await service.update(
      Preset(id: 'default_5v', name: 'USB', voltage: 5.1, current: 0.5),
    );
    await service.remove('default_3v3');

    final reloaded = PresetService(store);
    expect(reloaded.presets, service.presets);
    expect(reloaded.presets.map((p) => p.name), [
      'USB',
      '7.4V/1.0A',
      '12V/1.0A',
      'Motor',
    ]);
    expect(reloaded.presets.last, added);
    expect(reloaded.presets.first.voltage, 5.1);
  });

  test('gives every added preset its own id', () async {
    final service = PresetService(MemorySettingsStore());

    final first = await service.add(name: 'A', voltage: 1, current: 1);
    final second = await service.add(name: 'B', voltage: 2, current: 1);
    await service.remove(first.id);
    final third = await service.add(name: 'C', voltage: 3, current: 1);

    expect({second.id, third.id}, hasLength(2));
  });

  test('keeps the list empty once every preset is removed', () async {
    final store = MemorySettingsStore();
    final service = PresetService(store);
    for (final preset in service.presets) {
      await service.remove(preset.id);
    }

    expect(PresetService(store).presets, isEmpty);
  });

  test('does not update a preset that is gone', () async {
    final service = PresetService(MemorySettingsStore());

    final updated = await service.update(
      const Preset(id: 'missing', name: 'X', voltage: 1, current: 1),
    );

    expect(updated, isFalse);
    expect(service.presets, PresetService.defaultPresets);
  });

  test('tells listeners about changes', () async {
    final service = PresetService(MemorySettingsStore());
    var notified = 0;
    service.addListener(() => notified++);

    await service.add(name: 'A', voltage: 1, current: 1);
    await service.remove('default_5v');

    expect(notified, 2);
  });

  test('falls back to the defaults when the stored presets are unreadable', () {
    for (final stored in [
      'not json',
      '{"id": "x"}',
      '[{"id": "x", "name": "X"}]',
      '[{"id": "x", "name": "X", "voltage": "5", "current": 1}]',
    ]) {
      final service = PresetService(
        MemorySettingsStore({PresetService.storageKey: stored}),
      );

      expect(service.presets, PresetService.defaultPresets, reason: stored);
    }
  });

  test('keeps the presets it can read when one of them is damaged', () {
    final stored = jsonEncode([
      {'id': 'a', 'name': 'A', 'voltage': 3.3, 'current': 1},
      {'id': 'b', 'name': 'B', 'voltage': '5', 'current': 1},
      'not a preset',
      {'id': 'a', 'name': 'Same id again', 'voltage': 9, 'current': 1},
      {'id': 'c', 'name': 'C', 'voltage': 24, 'current': 0.5},
    ]);

    final service = PresetService(
      MemorySettingsStore({PresetService.storageKey: stored}),
    );

    expect(service.presets.map((p) => p.name), ['A', 'C']);
  });

  test('ignores stored fields it does not know', () {
    final stored = jsonEncode([
      {
        'id': 'custom_preset_1',
        'name': 'Old',
        'voltage': 9,
        'current': 0.3,
        'description': 'Bench',
        'isBuiltIn': false,
      },
    ]);

    final service = PresetService(
      MemorySettingsStore({PresetService.storageKey: stored}),
    );

    expect(service.presets.single.name, 'Old');
    expect(service.presets.single.voltage, 9.0);
  });
}
