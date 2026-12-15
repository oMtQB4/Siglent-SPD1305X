import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:spd1305x/connection_tester.dart';
import 'package:spd1305x/device_provider.dart';
import 'package:spd1305x/main.dart';
import 'package:spd1305x/services/preset_service.dart';
import 'package:spd1305x/services/settings_store.dart';
import 'package:spd1305x/spd1305x_client.dart';
import 'package:spd1305x/widgets/connection_panel.dart';

/// A connection test whose outcome the widget test decides.
class FakeConnectionTest implements ConnectionTest {
  final _result = Completer<ConnectionTestResult?>();
  bool cancelled = false;
  String? host;
  int? port;

  @override
  Future<ConnectionTestResult?> get result => _result.future;

  @override
  void cancel() {
    cancelled = true;
    if (!_result.isCompleted) _result.complete(null);
  }

  /// What the test reports if it has not been cancelled by then.
  void finish(ConnectionTestResult result) {
    if (!_result.isCompleted) _result.complete(result);
  }
}

void main() {
  late FakeConnectionTest connectionTest;
  late int testsStarted;

  // The fake is created when the app asks for a test, so that its future
  // belongs to the widget test's fake clock like everything else.
  ConnectionTest startFakeTest(String host, int port) {
    testsStarted++;
    return connectionTest = FakeConnectionTest()
      ..host = host
      ..port = port;
  }

  setUp(() => testsStarted = 0);

  Future<MemorySettingsStore> pumpApp(
    WidgetTester tester, {
    Size size = const Size(1200, 1000),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = MemorySettingsStore();
    await tester.pumpWidget(
      SPD1305XApp(store: store, startTest: startFakeTest),
    );
    return store;
  }

  const success = ConnectionTestResult(
    success: true,
    message: 'Connected to spd1305x:5025',
    deviceInfo: 'Siglent Technologies,SPD1305X,SN,2.1.1.9,V1.0',
  );

  group('main screen', () {
    testWidgets('shows every panel while disconnected', (tester) async {
      await pumpApp(tester);

      expect(find.text('SPD1305X Power Supply Controller'), findsOneWidget);
      expect(find.text('Status: Disconnected'), findsOneWidget);
      expect(find.text('Connect'), findsOneWidget);
      expect(find.text('Channel 1 Measurements'), findsOneWidget);
      expect(find.text('— V'), findsOneWidget);
      expect(find.text('Setpoint: — A'), findsOneWidget);
      expect(find.text('Not Connected'), findsOneWidget);
      for (final preset in PresetService.defaultPresets) {
        expect(find.text(preset.name), findsOneWidget);
      }
    });

    testWidgets('fits a phone screen', (tester) async {
      await pumpApp(tester, size: const Size(320, 640));

      expect(find.text('Connect'), findsOneWidget);
      expect(find.text('Test'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('connection test', () {
    testWidgets('can be cancelled while it runs', (tester) async {
      await pumpApp(tester);

      await tester.tap(find.text('Test'));
      await tester.pump();
      expect(
        find.textContaining('Testing connection to spd1305x:5025'),
        findsOneWidget,
      );
      expect(connectionTest.cancelled, isFalse);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(connectionTest.cancelled, isTrue);
      expect(find.byType(ConnectionTestDialog), findsNothing);
      expect(find.text('Status: Disconnected'), findsOneWidget);

      // A test that finishes after all must not bring anything back.
      connectionTest.finish(success);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Connect'), findsOneWidget);
    });

    testWidgets('is cancelled when the dialog is closed another way', (
      tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(find.text('Test'));
      await tester.pump();

      // What the Android back button does.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(connectionTest.cancelled, isTrue);
      expect(find.byType(ConnectionTestDialog), findsNothing);
      expect(find.text('Connect'), findsOneWidget);
    });

    testWidgets('shows the device it reached', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Test'));
      await tester.pump();

      connectionTest.finish(success);
      await tester.pumpAndSettle();

      expect(find.text('Connection Test Successful'), findsOneWidget);
      expect(find.textContaining('SPD1305X,SN'), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Connect'), findsOneWidget);
    });

    testWidgets('shows why it failed and what to check', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Test'));
      await tester.pump();

      connectionTest.finish(
        const ConnectionTestResult(
          success: false,
          message: 'No answer from spd1305x:5025 within 5 s',
          hint: 'Check that the device is switched on.',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connection Test Failed'), findsOneWidget);
      expect(
        find.text('No answer from spd1305x:5025 within 5 s'),
        findsOneWidget,
      );
      expect(
        find.text('Check that the device is switched on.'),
        findsOneWidget,
      );
    });

    testWidgets('uses the address typed into the fields', (tester) async {
      final store = await pumpApp(tester);

      await tester.enterText(find.byType(TextField).at(0), ' 192.168.1.50 ');
      await tester.enterText(find.byType(TextField).at(1), '5026');
      await tester.tap(find.text('Test'));
      await tester.pump();

      expect(connectionTest.host, '192.168.1.50');
      expect(connectionTest.port, 5026);
      expect(store.values, {'host': '192.168.1.50', 'port': '5026'});
    });

    testWidgets('does not start with an unusable address', (tester) async {
      await pumpApp(tester);

      await tester.enterText(find.byType(TextField).at(0), '');
      await tester.enterText(find.byType(TextField).at(1), '70000');
      await tester.tap(find.text('Test'));
      await tester.pump();

      expect(testsStarted, 0);
      expect(find.byType(ConnectionTestDialog), findsNothing);
      expect(find.text('Required'), findsOneWidget);
      expect(find.text('1 – 65535'), findsOneWidget);
    });
  });

  testWidgets('connecting can be cancelled', (tester) async {
    final provider = DeviceProvider(
      // A host that never answers, without touching the network.
      clientFactory: (host, port) => SPD1305XClient(
        '192.0.2.1',
        port,
        connector: (address, port) async =>
            ConnectionTask.fromSocket(Completer<Socket>().future, () {}),
      ),
    );
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChangeNotifierProvider.value(
            value: provider,
            child: ConnectionPanel(startTest: startFakeTest),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Connect'));
    await tester.pump();

    expect(provider.isConnecting, isTrue);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Connect'), findsNothing);
    expect(find.textContaining('Connecting to spd1305x:5025'), findsOneWidget);
    // No second attempt and no test while one is running.
    await tester.tap(find.text('Test'));
    await tester.pump();
    expect(testsStarted, 0);

    await tester.tap(find.text('Cancel'));
    await tester.pump();

    expect(provider.connectionState, DeviceConnectionState.disconnected);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.text('Status: Disconnected'), findsOneWidget);
  });

  group('presets', () {
    testWidgets('can be added and are remembered', (tester) async {
      final store = await pumpApp(tester);

      await tester.tap(find.byTooltip('Add Custom Preset'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Preset Name'),
        'Motor',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Voltage (V)').last,
        '24',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Current (A)').last,
        '2,5',
      );
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Motor'), findsOneWidget);
      final stored = PresetService(store).presets.last;
      expect(stored.name, 'Motor');
      expect(stored.voltage, 24.0);
      expect(stored.current, 2.5);
    });

    testWidgets('are not saved with values the device cannot do', (
      tester,
    ) async {
      await pumpApp(tester);

      await tester.tap(find.byTooltip('Add Custom Preset'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Voltage (V)').last,
        '31',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Current (A)').last,
        '6',
      );
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a name'), findsOneWidget);
      expect(find.text('Enter 0 – 30 V'), findsOneWidget);
      expect(find.text('Enter 0 – 5 A'), findsOneWidget);
      expect(find.text('Add'), findsOneWidget);
    });

    testWidgets('need a connection to be applied', (tester) async {
      await pumpApp(tester);

      await tester.tap(find.text('12V/1.0A'));
      await tester.pump();

      expect(find.text('Connect to device first'), findsOneWidget);
    });
  });
}
