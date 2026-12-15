import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../device_provider.dart';
import '../services/preset_service.dart';

/// Reads a number the way users type it, with either `.` or `,` as the
/// decimal separator.
double? parseDecimal(String text) =>
    double.tryParse(text.trim().replaceAll(',', '.'));

/// Lets only text through that can still become a non-negative decimal.
class DecimalInputFormatter extends TextInputFormatter {
  const DecimalInputFormatter();

  static final _pattern = RegExp(r'^\d*[.,]?\d*$');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => _pattern.hasMatch(newValue.text) ? newValue : oldValue;
}

class ControlPanel extends StatefulWidget {
  const ControlPanel({super.key});

  @override
  State<ControlPanel> createState() => _ControlPanelState();
}

class _ControlPanelState extends State<ControlPanel> {
  final _voltageController = TextEditingController();
  final _currentController = TextEditingController();
  late final DeviceProvider _device;
  int _shownSession = -1;
  String? _selectedPresetId;
  Timer? _selectionTimer;
  bool _editingPresets = false;

  /// The controls whose command is on its way to the device.
  final _busy = <_Control>{};

  @override
  void initState() {
    super.initState();
    _device = context.read<DeviceProvider>();
    _device.addListener(_onDeviceChanged);
    // Whether a field holds a value the device does not have is shown
    // below it, so every keystroke counts.
    _voltageController.addListener(_onTyped);
    _currentController.addListener(_onTyped);
    _onDeviceChanged();
  }

  @override
  void dispose() {
    _device.removeListener(_onDeviceChanged);
    _selectionTimer?.cancel();
    _voltageController.dispose();
    _currentController.dispose();
    super.dispose();
  }

  void _onTyped() {
    if (mounted) setState(() {});
  }

  /// Fills the fields with the device's setpoints once per connection.
  /// After that they belong to the user; the live setpoints are shown
  /// below the fields.
  void _onDeviceChanged() {
    if (!_device.isConnected || _device.sessionCount == _shownSession) return;
    _shownSession = _device.sessionCount;
    _showSetpoints();
  }

  void _showSetpoints() {
    final voltage = _device.voltageSetpoint;
    final current = _device.currentSetpoint;
    if (voltage != null) _voltageController.text = voltage.toStringAsFixed(3);
    if (current != null) _currentController.text = current.toStringAsFixed(3);
  }

  /// Whether [controller] holds a value other than the device's [setpoint]:
  /// typed, but not sent.
  static bool _isUnsent(TextEditingController controller, double? setpoint) {
    final typed = parseDecimal(controller.text);
    return typed != null &&
        setpoint != null &&
        (typed - setpoint).abs() >= 0.0005;
  }

  static String _format(double? value, String unit) =>
      '${value == null ? '—' : value.toStringAsFixed(3)} $unit';

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final presets = context.watch<PresetService>();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Channel 1 Controls',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: provider.isConnected ? _refreshValues : null,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Refresh', style: TextStyle(fontSize: 12)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.grey[200],
                    foregroundColor: Colors.black87,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: const Size(60, 28),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _buildOutputControl(provider),
            const SizedBox(height: 16),
            _buildSetpointControl(
              title: 'Voltage Setting',
              label: 'Voltage (V)',
              unit: 'V',
              icon: Icons.electrical_services,
              color: Colors.blue,
              controller: _voltageController,
              setpoint: provider.voltageSetpoint,
              enabled: provider.isConnected,
              control: _Control.voltage,
              onSet: _setVoltage,
            ),
            const SizedBox(height: 12),
            _buildSetpointControl(
              title: 'Current Setting',
              label: 'Current (A)',
              unit: 'A',
              icon: Icons.flash_on,
              color: Colors.orange,
              controller: _currentController,
              setpoint: provider.currentSetpoint,
              enabled: provider.isConnected,
              control: _Control.current,
              onSet: _setCurrent,
            ),
            const SizedBox(height: 16),
            _buildPresets(presets),
          ],
        ),
      ),
    );
  }

  Widget _buildOutputControl(DeviceProvider provider) {
    final state = provider.outputState;
    final wasOn = provider.outputWhenLastSeen == true;
    final setpoints =
        '${_format(provider.voltageSetpoint, 'V')} / '
        '${_format(provider.currentSetpoint, 'A')}';
    // Without word from the device the output is not "off": it stays as it
    // was when the connection ended.
    final (label, detail, color, icon) = switch (state) {
      true => ('ON', 'Supplying $setpoints', Colors.green, Icons.power),
      false => ('OFF', 'Set to $setpoints', Colors.grey, Icons.power_off),
      null when wasOn => (
        'Unknown',
        'It was ON when last seen and may still be',
        Colors.orange,
        Icons.warning_amber,
      ),
      null => (
        'Unknown',
        provider.isConnected ? 'The device did not report it' : 'Not connected',
        Colors.grey,
        Icons.help_outline,
      ),
    };

    final Widget? control;
    if (_busy.contains(_Control.output)) {
      control = const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (!provider.isConnected) {
      control = null;
    } else if (state == null) {
      // A switch would have to show one of the two states. Switching off is
      // the one thing that is safe to offer without knowing.
      control = OutlinedButton(
        onPressed: () => _setOutput(false),
        child: const Text('Switch off'),
      );
    } else {
      control = Switch(
        value: state,
        onChanged: _setOutput,
        activeTrackColor: Colors.green,
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color),
      ),
      // One node for screen readers: "Output, ON, …, switch".
      child: MergeSemantics(
        child: Row(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Output', style: Theme.of(context).textTheme.titleSmall),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(color: color, fontWeight: FontWeight.bold),
                  ),
                  Text(detail, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            ?control,
          ],
        ),
      ),
    );
  }

  Widget _buildSetpointControl({
    required String title,
    required String label,
    required String unit,
    required IconData icon,
    required Color color,
    required TextEditingController controller,
    required double? setpoint,
    required bool enabled,
    required _Control control,
    required VoidCallback onSet,
  }) {
    final busy = _busy.contains(control);
    final unsent = enabled && _isUnsent(controller, setpoint);
    final caption = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: color, size: 18),
            const SizedBox(width: 6),
            Text(title, style: Theme.of(context).textTheme.titleSmall),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                enabled: enabled,
                decoration: InputDecoration(
                  labelText: label,
                  suffixText: unit,
                  border: const OutlineInputBorder(),
                  hintText: '0.000',
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                ),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: const [DecimalInputFormatter()],
                onSubmitted: (_) => onSet(),
              ),
            ),
            const SizedBox(width: 6),
            ElevatedButton(
              onPressed: enabled && !busy ? onSet : null,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                minimumSize: const Size(50, 32),
              ),
              child: const Text('Set', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: 'Setpoint: ${_format(setpoint, unit)}',
                style: caption?.copyWith(color: color),
              ),
              if (unsent)
                TextSpan(
                  text: '  ·  typed value not sent',
                  style: caption?.copyWith(
                    color: Colors.deepOrange,
                    fontWeight: FontWeight.bold,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPresets(PresetService presets) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Presets',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (presets.presets.isNotEmpty)
              IconButton(
                onPressed: () =>
                    setState(() => _editingPresets = !_editingPresets),
                icon: Icon(
                  _editingPresets ? Icons.check : Icons.edit,
                  size: 18,
                ),
                tooltip: _editingPresets ? 'Done' : 'Edit Presets',
              ),
            IconButton(
              onPressed: () => _editPreset(null),
              icon: const Icon(Icons.add, size: 18),
              tooltip: 'Add Custom Preset',
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final preset in presets.presets)
              _editingPresets
                  ? _buildEditablePresetChip(preset)
                  : _buildPresetChip(preset),
          ],
        ),
        if (presets.presets.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            _editingPresets
                ? 'Tap a preset to change it, or its cross to remove it'
                : 'Tap a preset to send its voltage and current to the device',
            style: TextStyle(
              fontSize: 10,
              color: Colors.grey.shade600,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ],
    );
  }

  static String _presetValues(Preset preset) =>
      '${_format(preset.voltage, 'V')} / ${_format(preset.current, 'A')}';

  Widget _buildPresetChip(Preset preset) {
    final values = _presetValues(preset);
    // The tooltip shows on hover only. Its own long-press would win over
    // the one below and leave touch users no way to the options.
    return Tooltip(
      message: preset.description.isEmpty
          ? values
          : '${preset.description}\n$values',
      triggerMode: TooltipTriggerMode.manual,
      child: GestureDetector(
        onLongPress: () => _showPresetOptions(preset),
        onSecondaryTap: () => _showPresetOptions(preset),
        child: FilterChip(
          selected: _selectedPresetId == preset.id,
          visualDensity: VisualDensity.compact,
          label: Text(preset.name, style: const TextStyle(fontSize: 11)),
          onSelected: (_) => _applyPreset(preset),
        ),
      ),
    );
  }

  Widget _buildEditablePresetChip(Preset preset) {
    return InputChip(
      visualDensity: VisualDensity.compact,
      label: Text(preset.name, style: const TextStyle(fontSize: 11)),
      onPressed: () => _editPreset(preset),
      onDeleted: () => _deletePreset(preset),
      deleteButtonTooltipMessage: 'Delete ${preset.name}',
    );
  }

  // --- device -------------------------------------------------------------

  /// Runs [operation] with [control] marked as busy.
  Future<String?> _whileBusy(
    _Control control,
    Future<String?> Function() operation,
  ) async {
    setState(() => _busy.add(control));
    try {
      return await operation();
    } finally {
      if (mounted) setState(() => _busy.remove(control));
    }
  }

  Future<void> _setOutput(bool enabled) async {
    if (_busy.contains(_Control.output)) return;
    if (enabled && !await _confirmUnsentValues()) return;
    final error = await _whileBusy(
      _Control.output,
      () => _device.setOutput(enabled),
    );
    if (error != null) _showMessage(error, isError: true);
  }

  /// Before the output goes on: a value typed into a field but not sent is
  /// not what the output will get. Asks, and returns whether to go on.
  Future<bool> _confirmUnsentValues() async {
    final voltage = _device.voltageSetpoint;
    final current = _device.currentSetpoint;
    final unsent = [
      if (_isUnsent(_voltageController, voltage))
        '${_voltageController.text.trim()} V',
      if (_isUnsent(_currentController, current))
        '${_currentController.text.trim()} A',
    ];
    if (unsent.isEmpty) return true;

    return await _confirm(
      title: 'Switch output on?',
      message:
          'The output will supply ${_format(voltage, 'V')}, limited to '
          '${_format(current, 'A')}.\n\n'
          'You typed ${unsent.join(' and ')}, but did not send '
          '${unsent.length == 1 ? 'it' : 'them'} to the device.',
      action: 'Switch on',
    );
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return confirmed == true && mounted;
  }

  Future<void> _setVoltage() => _setFromField(
    _voltageController,
    control: _Control.voltage,
    quantity: 'voltage',
    send: _device.setVoltage,
  );

  Future<void> _setCurrent() => _setFromField(
    _currentController,
    control: _Control.current,
    quantity: 'current',
    send: _device.setCurrent,
  );

  Future<void> _setFromField(
    TextEditingController controller, {
    required _Control control,
    required String quantity,
    required Future<String?> Function(double) send,
  }) async {
    if (_busy.contains(control)) return;
    final typed = controller.text;
    final value = parseDecimal(typed);
    if (value == null) {
      _showMessage('Enter a $quantity value', isError: true);
      return;
    }
    final error = await _whileBusy(control, () => send(value));
    if (!mounted) return;
    if (error != null) {
      _showMessage(error, isError: true);
    } else if (controller.text == typed) {
      // Tidy up what was sent, unless the user has typed on meanwhile.
      controller.text = value.toStringAsFixed(3);
    }
  }

  Future<void> _refreshValues() async {
    final error = await _device.refreshSettings();
    if (!mounted) return;
    if (error == null) _showSetpoints();
    _showMessage(
      error ?? 'Values refreshed from device',
      isError: error != null,
    );
  }

  Future<void> _applyPreset(Preset preset) async {
    if (!_device.isConnected) {
      _showMessage('Connect to device first', isError: true);
      return;
    }
    // A preset is one tap, and next to it sits another one. With the output
    // on, or not known to be off, what it does to the load is worth a look.
    if (_device.outputState != false) {
      final confirmed = await _confirm(
        title: 'Apply "${preset.name}"?',
        message:
            '${_device.outputState == true ? 'The output is on' : 'The output may be on'}. '
            'It changes to ${_presetValues(preset)} at once.',
        action: 'Apply',
      );
      if (!confirmed) return;
    }

    _selectionTimer?.cancel();
    setState(() => _selectedPresetId = preset.id);

    final error = await _device.setSetpoints(
      voltage: preset.voltage,
      current: preset.current,
    );
    if (!mounted) return;
    _showSetpoints();
    _showMessage(
      error ?? 'Applied preset: ${preset.name}',
      isError: error != null,
    );

    // The highlight only confirms the tap; a preset is not a lasting state.
    _selectionTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _selectedPresetId = null);
    });
  }

  // --- presets ------------------------------------------------------------

  void _showPresetOptions(Preset preset) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit),
              title: const Text('Edit Preset'),
              onTap: () {
                Navigator.pop(sheetContext);
                _editPreset(preset);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete, color: Colors.red),
              title: const Text('Delete Preset'),
              onTap: () {
                Navigator.pop(sheetContext);
                _deletePreset(preset);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Opens the editor for [existing], or for a new preset if it is null.
  Future<void> _editPreset(Preset? existing) async {
    final presets = context.read<PresetService>();
    final draft = await showDialog<PresetDraft>(
      context: context,
      builder: (context) => PresetDialog(
        existing: existing,
        initialVoltage: _voltageController.text,
        initialCurrent: _currentController.text,
      ),
    );
    if (draft == null) return;

    if (existing == null) {
      await presets.add(
        name: draft.name,
        voltage: draft.voltage,
        current: draft.current,
        description: draft.description,
      );
      _showMessage('Preset added');
    } else {
      await presets.update(
        Preset(
          id: existing.id,
          name: draft.name,
          voltage: draft.voltage,
          current: draft.current,
          description: draft.description,
        ),
      );
      _showMessage('Preset updated');
    }
  }

  Future<void> _deletePreset(Preset preset) async {
    final presets = context.read<PresetService>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Preset'),
        content: Text('Are you sure you want to delete "${preset.name}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await presets.remove(preset.id);
    if (mounted && presets.presets.isEmpty) {
      setState(() => _editingPresets = false);
    }
    _showMessage('Preset deleted');
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Colors.red : Colors.green,
          duration: Duration(seconds: isError ? 4 : 2),
        ),
      );
  }
}

enum _Control { output, voltage, current }

typedef PresetDraft = ({
  String name,
  double voltage,
  double current,
  String description,
});

/// Editor for a preset. Pops with a [PresetDraft], or with null if the
/// user cancels.
class PresetDialog extends StatefulWidget {
  const PresetDialog({
    super.key,
    this.existing,
    this.initialVoltage = '',
    this.initialCurrent = '',
  });

  /// The preset being edited, or null for a new one.
  final Preset? existing;

  /// What the fields of a new preset start with.
  final String initialVoltage;
  final String initialCurrent;

  @override
  State<PresetDialog> createState() => _PresetDialogState();
}

class _PresetDialogState extends State<PresetDialog> {
  late final _nameController = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final _voltageController = TextEditingController(
    text: widget.existing?.voltage.toString() ?? widget.initialVoltage,
  );
  late final _currentController = TextEditingController(
    text: widget.existing?.current.toString() ?? widget.initialCurrent,
  );
  late final _descriptionController = TextEditingController(
    text: widget.existing?.description ?? '',
  );
  String? _nameError;
  String? _voltageError;
  String? _currentError;

  @override
  void dispose() {
    _nameController.dispose();
    _voltageController.dispose();
    _currentController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameController.text.trim();
    final voltage = parseDecimal(_voltageController.text);
    final current = parseDecimal(_currentController.text);
    final voltageMax = DeviceProvider.maxVoltage;
    final currentMax = DeviceProvider.maxCurrent;

    final nameError = name.isEmpty ? 'Enter a name' : null;
    final voltageError = voltage == null || voltage > voltageMax
        ? 'Enter 0 – ${voltageMax.toStringAsFixed(0)} V'
        : null;
    final currentError = current == null || current > currentMax
        ? 'Enter 0 – ${currentMax.toStringAsFixed(0)} A'
        : null;
    setState(() {
      _nameError = nameError;
      _voltageError = voltageError;
      _currentError = currentError;
    });
    if (nameError != null || voltageError != null || currentError != null) {
      return;
    }

    Navigator.pop<PresetDraft>(context, (
      name: name,
      voltage: voltage!,
      current: current!,
      description: _descriptionController.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    const decimal = TextInputType.numberWithOptions(decimal: true);
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Add Custom Preset' : 'Edit Preset',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Preset Name',
                hintText: 'e.g., My Custom Preset',
                errorText: _nameError,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _voltageController,
              decoration: InputDecoration(
                labelText: 'Voltage (V)',
                hintText: '0.0 - ${DeviceProvider.maxVoltage}',
                errorText: _voltageError,
              ),
              keyboardType: decimal,
              inputFormatters: const [DecimalInputFormatter()],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _currentController,
              decoration: InputDecoration(
                labelText: 'Current (A)',
                hintText: '0.0 - ${DeviceProvider.maxCurrent}',
                errorText: _currentError,
              ),
              keyboardType: decimal,
              inputFormatters: const [DecimalInputFormatter()],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _descriptionController,
              decoration: const InputDecoration(
                labelText: 'Description',
                hintText: 'Optional description',
              ),
              maxLines: 2,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _save,
          child: Text(widget.existing == null ? 'Add' : 'Save'),
        ),
      ],
    );
  }
}
