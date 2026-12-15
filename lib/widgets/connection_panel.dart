import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../connection_tester.dart';
import '../device_provider.dart';

class ConnectionPanel extends StatefulWidget {
  const ConnectionPanel({super.key, this.startTest = startConnectionTest});

  /// Runs the connection test; replaceable for widget tests.
  final ConnectionTestStarter startTest;

  @override
  State<ConnectionPanel> createState() => _ConnectionPanelState();
}

class _ConnectionPanelState extends State<ConnectionPanel> {
  final _hostController = TextEditingController();
  final _portController = TextEditingController();
  String? _hostError;
  String? _portError;

  @override
  void initState() {
    super.initState();
    final provider = context.read<DeviceProvider>();
    _hostController.text = provider.host;
    _portController.text = provider.port.toString();
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final idle = provider.connectionState == DeviceConnectionState.disconnected;

    final hostField = TextField(
      controller: _hostController,
      enabled: idle,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'IP Address / Hostname',
        hintText: DeviceProvider.defaultHost,
        errorText: _hostError,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => _clearError(host: true),
    );

    final portField = TextField(
      controller: _portController,
      enabled: idle,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(5),
      ],
      decoration: InputDecoration(
        labelText: 'Port',
        hintText: '${DeviceProvider.defaultPort}',
        errorText: _portError,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => _clearError(host: false),
      onSubmitted: (_) => _connect(provider),
    );

    final buttons = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _connectButton(provider),
        ElevatedButton.icon(
          onPressed: idle ? _testConnection : null,
          icon: const Icon(Icons.network_check),
          label: const Text('Test'),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue,
            foregroundColor: Colors.white,
          ),
        ),
      ],
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Connection Settings',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 640) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      hostField,
                      const SizedBox(height: 12),
                      portField,
                      const SizedBox(height: 12),
                      buttons,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: hostField),
                    const SizedBox(width: 16),
                    SizedBox(width: 120, child: portField),
                    const SizedBox(width: 16),
                    // Line the buttons up with the text inside the fields.
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: buttons,
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            _statusLine(provider),
            if (provider.isConnected && provider.deviceInfo.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Device: ${provider.deviceInfo}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _connectButton(DeviceProvider provider) {
    final (label, icon, color, action) = switch (provider.connectionState) {
      DeviceConnectionState.disconnected => (
        'Connect',
        Icons.link,
        Colors.green,
        () => _connect(provider),
      ),
      DeviceConnectionState.connecting => (
        'Cancel',
        Icons.close,
        Colors.orange,
        provider.disconnect,
      ),
      DeviceConnectionState.connected => (
        'Disconnect',
        Icons.link_off,
        Colors.red,
        () => _disconnect(provider),
      ),
    };
    return ElevatedButton.icon(
      onPressed: action,
      icon: Icon(icon),
      label: Text(label),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
      ),
    );
  }

  Widget _statusLine(DeviceProvider provider) {
    final Color color;
    final Widget indicator;
    switch (provider.connectionState) {
      case DeviceConnectionState.connected:
        color = Colors.green;
        indicator = Icon(Icons.check_circle, color: color, size: 20);
      case DeviceConnectionState.connecting:
        color = Colors.orange;
        indicator = SizedBox(
          width: 20,
          height: 20,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: CircularProgressIndicator(strokeWidth: 2, color: color),
          ),
        );
      case DeviceConnectionState.disconnected:
        final failed = provider.hasConnectionProblem;
        color = failed ? Colors.red : Colors.grey.shade700;
        indicator = Icon(
          failed ? Icons.error : Icons.link_off,
          color: color,
          size: 20,
        );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        indicator,
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Status: ${provider.connectionStatus}',
            style: TextStyle(color: color, fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }

  void _clearError({required bool host}) {
    if ((host ? _hostError : _portError) == null) return;
    setState(() {
      if (host) {
        _hostError = null;
      } else {
        _portError = null;
      }
    });
  }

  /// Checks the two fields and stores them. Returns false, with the fields
  /// marked, if they cannot be used.
  bool _applySettings() {
    final host = _hostController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    final hostError = host.isEmpty
        ? 'Required'
        : host.contains(RegExp(r'\s'))
        ? 'Must not contain spaces'
        : null;
    final portError = port == null || port < 1 || port > 65535
        ? '1 – 65535'
        : null;
    setState(() {
      _hostError = hostError;
      _portError = portError;
    });
    if (hostError != null || portError != null) return false;

    context.read<DeviceProvider>().setConnectionSettings(host, port!);
    return true;
  }

  /// Disconnects. The device keeps its output as it is, so with the output
  /// on the user decides first what becomes of it.
  Future<void> _disconnect(DeviceProvider provider) async {
    if (provider.outputState != true) {
      provider.disconnect();
      return;
    }

    final voltage = provider.voltageSetpoint;
    final switchOff = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('The output is on'),
        content: Text(
          'Disconnecting does not switch it off: the device keeps supplying '
          '${voltage == null ? 'its voltage' : '${voltage.toStringAsFixed(3)} V'}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Leave on'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Switch off'),
          ),
        ],
      ),
    );
    if (switchOff == null) return;

    if (switchOff) {
      final error = await provider.setOutput(false);
      if (error != null) {
        // Still connected if at all possible: the user will want to try
        // again, and to see what the output does.
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Output not switched off. $error'),
              backgroundColor: Colors.red,
            ),
          );
        return;
      }
    }
    provider.disconnect();
  }

  Future<void> _connect(DeviceProvider provider) async {
    if (!_applySettings()) return;
    // The outcome shows in the status line.
    await provider.connect();
  }

  void _testConnection() {
    if (!_applySettings()) return;
    final provider = context.read<DeviceProvider>();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => ConnectionTestDialog(
        host: provider.host,
        port: provider.port,
        startTest: widget.startTest,
      ),
    );
  }
}

/// Runs a connection test and shows first its progress, then its outcome.
///
/// The test belongs to the dialog: however the dialog is closed, the test
/// is cancelled with it.
class ConnectionTestDialog extends StatefulWidget {
  const ConnectionTestDialog({
    super.key,
    required this.host,
    required this.port,
    this.startTest = startConnectionTest,
  });

  final String host;
  final int port;
  final ConnectionTestStarter startTest;

  @override
  State<ConnectionTestDialog> createState() => _ConnectionTestDialogState();
}

class _ConnectionTestDialogState extends State<ConnectionTestDialog> {
  late final ConnectionTest _test;
  ConnectionTestResult? _result;

  @override
  void initState() {
    super.initState();
    _test = widget.startTest(widget.host, widget.port);
    _test.result.then(
      _show,
      onError: (Object error) => _show(
        ConnectionTestResult(success: false, message: 'Test failed: $error'),
      ),
    );
  }

  void _show(ConnectionTestResult? result) {
    // Null means cancelled, and then the dialog is already on its way out.
    if (!mounted || result == null) return;
    setState(() => _result = result);
  }

  @override
  void dispose() {
    _test.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    if (result == null) {
      return AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                'Testing connection to ${widget.host}:${widget.port}…',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
        ],
      );
    }

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            result.success ? Icons.check_circle : Icons.error,
            color: result.success ? Colors.green : Colors.red,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              result.success
                  ? 'Connection Test Successful'
                  : 'Connection Test Failed',
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(result.message),
            if (result.deviceInfo != null) ...[
              const SizedBox(height: 8),
              Text(
                'Device: ${result.deviceInfo}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
            if (result.hint != null) ...[
              const SizedBox(height: 12),
              Text(result.hint!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    );
  }
}
