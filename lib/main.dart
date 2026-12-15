import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'connection_tester.dart';
import 'device_provider.dart';
import 'services/preset_service.dart';
import 'services/settings_store.dart';
import 'widgets/connection_panel.dart';
import 'widgets/measurement_panel.dart';
import 'widgets/control_panel.dart';
import 'widgets/status_panel.dart';
import 'widgets/mode_panel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(SPD1305XApp(store: await FileSettingsStore.open()));
}

class SPD1305XApp extends StatelessWidget {
  const SPD1305XApp({
    super.key,
    required this.store,
    this.startTest = startConnectionTest,
    this.clientFactory,
  });

  /// Where connection settings and presets are kept.
  final SettingsStore store;

  /// Runs the connection test; replaceable for widget tests.
  final ConnectionTestStarter startTest;

  /// Opens the connection to the device; replaceable for widget tests.
  final ClientFactory? clientFactory;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) =>
              DeviceProvider(store: store, clientFactory: clientFactory),
        ),
        ChangeNotifierProvider(create: (_) => PresetService(store)),
      ],
      child: MaterialApp(
        title: 'SPD1305X Power Supply Controller',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
          useMaterial3: true,
        ),
        home: MainScreen(startTest: startTest, settingsProblem: store.problem),
      ),
    );
  }
}

class MainScreen extends StatelessWidget {
  const MainScreen({
    super.key,
    this.startTest = startConnectionTest,
    this.settingsProblem,
  });

  final ConnectionTestStarter startTest;

  /// What to tell the user about their settings, if anything.
  final ValueListenable<String?>? settingsProblem;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('SPD1305X Power Supply Controller'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: 'Licenses',
            onPressed: () {
              showLicensePage(
                context: context,
                applicationName: 'SPD1305X Power Supply Controller',
              );
            },
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(8.0),
        child: SingleChildScrollView(
          child: Column(
            children: [
              if (settingsProblem case final problem?)
                SettingsWarning(problem: problem),

              // Connection panel
              ConnectionPanel(startTest: startTest),
              const SizedBox(height: 8),

              // Main content area
              LayoutBuilder(
                builder: (context, constraints) {
                  // Use column layout for narrow screens, row for wide screens
                  if (constraints.maxWidth < 800) {
                    return Column(
                      children: [
                        const MeasurementPanel(),
                        const SizedBox(height: 8),
                        const ControlPanel(),
                        const SizedBox(height: 8),
                        const StatusPanel(),
                        const SizedBox(height: 8),
                        const ModePanel(),
                      ],
                    );
                  } else {
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Left column - Measurements and Status
                          Expanded(
                            flex: 1,
                            child: Column(
                              children: [
                                const MeasurementPanel(),
                                const SizedBox(height: 8),
                                const Expanded(child: StatusPanel()),
                              ],
                            ),
                          ),

                          const SizedBox(width: 8),

                          // Right column - Controls and Mode
                          Expanded(
                            flex: 1,
                            child: Column(
                              children: [
                                const ControlPanel(),
                                const SizedBox(height: 8),
                                const ModePanel(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tells the user what is wrong with their settings, until they dismiss it.
class SettingsWarning extends StatefulWidget {
  const SettingsWarning({super.key, required this.problem});

  final ValueListenable<String?> problem;

  @override
  State<SettingsWarning> createState() => _SettingsWarningState();
}

class _SettingsWarningState extends State<SettingsWarning> {
  String? _dismissed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: widget.problem,
      builder: (context, problem, _) {
        if (problem == null || problem == _dismissed) {
          return const SizedBox.shrink();
        }
        return Card(
          color: Colors.orange.shade50,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            child: Row(
              children: [
                Icon(Icons.warning_amber, color: Colors.orange.shade800),
                const SizedBox(width: 12),
                Expanded(child: Text(problem)),
                IconButton(
                  onPressed: () => setState(() => _dismissed = problem),
                  icon: const Icon(Icons.close),
                  tooltip: 'Dismiss',
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
