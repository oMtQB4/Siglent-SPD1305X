import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../device_provider.dart';
import '../spd1305x_client.dart';

class ModePanel extends StatelessWidget {
  const ModePanel({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<DeviceProvider>(
      builder: (context, provider, child) {
        final mode = provider.wireMode;
        final is2W = mode == WireMode.twoWire;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.settings_input_component, size: 20),
                    const SizedBox(width: 8),
                    const Text(
                      'Wire Mode',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    if (mode != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: is2W
                              ? Colors.blue.withValues(alpha: 0.2)
                              : Colors.green.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: is2W ? Colors.blue : Colors.green,
                          ),
                        ),
                        child: Text(
                          mode.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: is2W
                                ? Colors.blue.shade700
                                : Colors.green.shade700,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),

                // Mode description
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Text(
                    _getModeDescription(mode),
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ),

                const SizedBox(height: 16),

                // Mode switching buttons
                if (provider.isConnected) ...[
                  const Text(
                    'Switch Mode:',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: is2W
                              ? null
                              : () => _setWireMode(
                                  context,
                                  provider,
                                  WireMode.twoWire,
                                ),
                          icon: const Icon(Icons.looks_two, size: 18),
                          label: const Text('2-Wire'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: is2W ? Colors.blue.shade100 : null,
                            foregroundColor: is2W ? Colors.blue.shade700 : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: mode == WireMode.fourWire
                              ? null
                              : () => _setWireMode(
                                  context,
                                  provider,
                                  WireMode.fourWire,
                                ),
                          icon: const Icon(Icons.looks_4, size: 18),
                          label: const Text('4-Wire'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: mode == WireMode.fourWire
                                ? Colors.green.shade100
                                : null,
                            foregroundColor: mode == WireMode.fourWire
                                ? Colors.green.shade700
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.orange.shade300),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          color: Colors.orange.shade700,
                          size: 16,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Connect to device to switch wire mode',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.orange.shade700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  String _getModeDescription(WireMode? mode) {
    switch (mode) {
      case WireMode.twoWire:
        return '2-Wire mode: Uses the same wires for current sourcing and voltage sensing. Simpler setup but less accurate for high current measurements.';
      case WireMode.fourWire:
        return '4-Wire mode: Uses separate wires for current sourcing and voltage sensing. More accurate measurements, especially at high currents.';
      case null:
        return 'Wire mode determines how the power supply measures voltage and current.';
    }
  }

  Future<void> _setWireMode(
    BuildContext context,
    DeviceProvider provider,
    WireMode mode,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    if (provider.outputState != false) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Switch to ${mode.label} mode?'),
          content: Text(
            '${provider.outputState == true ? 'The output is on' : 'The output may be on'}. '
            'Changing how the voltage is sensed can change the voltage at '
            'the load.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Switch'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    final error = await provider.setWireMode(mode);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(error ?? 'Wire mode set to ${mode.label}'),
          backgroundColor: error == null ? Colors.green : Colors.red,
          duration: Duration(seconds: error == null ? 2 : 4),
        ),
      );
  }
}
