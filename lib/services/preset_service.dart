import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'settings_store.dart';

@immutable
class Preset {
  const Preset({
    required this.id,
    required this.name,
    required this.voltage,
    required this.current,
    this.description = '',
  });

  /// Throws a [FormatException] or [TypeError] if [json] is not a preset.
  factory Preset.fromJson(Map<String, dynamic> json) {
    final voltage = (json['voltage'] as num).toDouble();
    final current = (json['current'] as num).toDouble();
    if (!voltage.isFinite || !current.isFinite) {
      throw const FormatException('Preset values must be finite');
    }
    return Preset(
      id: json['id'] as String,
      name: json['name'] as String,
      voltage: voltage,
      current: current,
      description: json['description'] as String? ?? '',
    );
  }

  final String id;
  final String name;
  final double voltage;
  final double current;
  final String description;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'voltage': voltage,
    'current': current,
    'description': description,
  };

  @override
  bool operator ==(Object other) =>
      other is Preset &&
      other.id == id &&
      other.name == name &&
      other.voltage == voltage &&
      other.current == current &&
      other.description == description;

  @override
  int get hashCode => Object.hash(id, name, voltage, current, description);
}

/// The user's voltage/current presets, kept in a [SettingsStore].
class PresetService extends ChangeNotifier {
  PresetService(this._store) {
    _presets = _load() ?? List.of(defaultPresets);
  }

  static const storageKey = 'presets';

  /// What a fresh installation starts with. Like any other preset, these
  /// can be edited and removed.
  static const List<Preset> defaultPresets = [
    Preset(
      id: 'default_3v3',
      name: '3.3V/1.0A',
      voltage: 3.3,
      current: 1.0,
      description: '3.3V logic supply',
    ),
    Preset(
      id: 'default_5v',
      name: '5.0V/1.0A',
      voltage: 5.0,
      current: 1.0,
      description: '5V logic supply',
    ),
    Preset(
      id: 'default_7v4',
      name: '7.4V/1.0A',
      voltage: 7.4,
      current: 1.0,
      description: '7.4V supply (2S LiPo)',
    ),
    Preset(
      id: 'default_12v',
      name: '12V/1.0A',
      voltage: 12.0,
      current: 1.0,
      description: '12V system supply',
    ),
  ];

  final SettingsStore _store;
  late List<Preset> _presets;

  List<Preset> get presets => List.unmodifiable(_presets);

  Future<Preset> add({
    required String name,
    required double voltage,
    required double current,
    String description = '',
  }) async {
    final preset = Preset(
      id: _newId(),
      name: name,
      voltage: voltage,
      current: current,
      description: description,
    );
    _presets.add(preset);
    await _changed();
    return preset;
  }

  /// Replaces the preset with the same id. Returns false if there is none.
  Future<bool> update(Preset preset) async {
    final index = _presets.indexWhere((p) => p.id == preset.id);
    if (index < 0) return false;
    _presets[index] = preset;
    await _changed();
    return true;
  }

  Future<void> remove(String id) async {
    _presets.removeWhere((p) => p.id == id);
    await _changed();
  }

  String _newId() {
    var counter = 1;
    while (_presets.any((p) => p.id == 'custom_preset_$counter')) {
      counter++;
    }
    return 'custom_preset_$counter';
  }

  Future<void> _changed() {
    notifyListeners();
    return _store.write(
      storageKey,
      jsonEncode([for (final preset in _presets) preset.toJson()]),
    );
  }

  /// The stored presets, or null if there are none or they are unreadable.
  /// An empty list is a valid answer: the user removed every preset.
  List<Preset>? _load() {
    final stored = _store.read(storageKey);
    if (stored == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(stored);
    } on FormatException {
      return null;
    }
    if (decoded is! List) return null;

    // One entry that cannot be read does not cost the others.
    final presets = <Preset>[];
    for (final entry in decoded) {
      try {
        final preset = Preset.fromJson(entry as Map<String, dynamic>);
        if (presets.every((p) => p.id != preset.id)) presets.add(preset);
      } catch (_) {
        continue;
      }
    }
    return presets.isEmpty && decoded.isNotEmpty ? null : presets;
  }
}
