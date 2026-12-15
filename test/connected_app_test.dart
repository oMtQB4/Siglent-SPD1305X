// The app while it is connected to a device, which here exists in memory
// only.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spd1305x/main.dart';
import 'package:spd1305x/services/settings_store.dart';

import 'support/fake_client.dart';

void main() {
  late FakeDevice device;

  setUp(() => device = FakeDevice());

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = const Size(1200, 1600),
    SettingsStore? store,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SPD1305XApp(
        store: store ?? MemorySettingsStore(),
        clientFactory: device.connect,
      ),
    );
  }

  Future<void> pumpConnectedApp(
    WidgetTester tester, {
    Size size = const Size(1200, 1600),
  }) async {
    await pumpApp(tester, size: size);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Status: Connected'), findsOneWidget);
  }

  /// Taps [finder], scrolling to it first if the screen is small.
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  final voltageField = find.widgetWithText(TextField, 'Voltage (V)');
  final currentField = find.widgetWithText(TextField, 'Current (A)');
  final notSent = find.textContaining(
    'typed value not sent',
    findRichText: true,
  );

  String textIn(WidgetTester tester, Finder field) =>
      tester.widget<TextField>(field).controller!.text;

  group('the output', () {
    testWidgets('shows what the device is set to', (tester) async {
      device
        ..voltageSetpoint = 12
        ..currentSetpoint = 0.5;
      await pumpConnectedApp(tester);

      expect(textIn(tester, voltageField), '12.000');
      expect(textIn(tester, currentField), '0.500');
      expect(find.text('OFF'), findsWidgets);
      expect(find.text('Set to 12.000 V / 0.500 A'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(notSent, findsNothing);
    });

    testWidgets('switches on and off', (tester) async {
      await pumpConnectedApp(tester);

      await tap(tester, find.byType(Switch));
      expect(device.sent, ['OUTP CH1,ON']);
      expect(find.text('Supplying 5.000 V / 1.000 A'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

      await tap(tester, find.byType(Switch));
      // Off goes out at once, and again in its turn after other commands.
      expect(device.sent, ['OUTP CH1,ON', 'OUTP CH1,OFF', 'OUTP CH1,OFF']);
      expect(find.text('Set to 5.000 V / 1.000 A'), findsOneWidget);
    });

    testWidgets('asks first when a typed value was never sent', (tester) async {
      await pumpConnectedApp(tester);

      await tester.enterText(voltageField, '3.3');
      await tester.pump();
      expect(notSent, findsOneWidget);

      // The output would get the 5 V of the device, not the 3.3 V on screen.
      await tap(tester, find.byType(Switch));
      expect(find.text('Switch output on?'), findsOneWidget);
      expect(find.textContaining('will supply 5.000 V'), findsOneWidget);
      expect(find.textContaining('You typed 3.3 V'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(device.sent, isEmpty);

      await tap(tester, find.byType(Switch));
      await tap(tester, find.text('Switch on'));
      expect(device.sent, ['OUTP CH1,ON']);
    });

    testWidgets('does not ask when off is what was asked for', (tester) async {
      device.outputOn = true;
      await pumpConnectedApp(tester);
      await tester.enterText(voltageField, '3.3');
      await tester.pump();

      await tap(tester, find.byType(Switch));

      expect(device.sent, ['OUTP CH1,OFF', 'OUTP CH1,OFF']);
    });

    testWidgets('is unknown, not off, once the connection is lost', (
      tester,
    ) async {
      device.outputOn = true;
      await pumpConnectedApp(tester);
      expect(find.text('Supplying 5.000 V / 1.000 A'), findsOneWidget);

      device.drop();
      await tester.pumpAndSettle();

      expect(find.textContaining('Connection lost'), findsOneWidget);
      expect(find.text('Unknown'), findsOneWidget);
      expect(
        find.text('It was ON when last seen and may still be'),
        findsOneWidget,
      );
      expect(find.byType(Switch), findsNothing);
      // What the setpoints are by now is not known either.
      expect(find.textContaining('Setpoint: — V'), findsOneWidget);
    });

    testWidgets('can still be switched off when the device hides its state', (
      tester,
    ) async {
      device.outputOn = true;
      await pumpConnectedApp(tester);

      device.statusFails = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();

      expect(find.text('Unknown'), findsOneWidget);
      // No switch: it would have to show on or off.
      expect(find.byType(Switch), findsNothing);
      await tap(tester, find.text('Switch off'));
      expect(device.sent, ['OUTP CH1,OFF', 'OUTP CH1,OFF']);
    });
  });

  group('setpoints', () {
    testWidgets('are sent with Enter, and the field is tidied', (tester) async {
      await pumpConnectedApp(tester);

      await tester.enterText(voltageField, '3,3');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(device.sent, ['CH1:VOLTage 3.300']);
      expect(textIn(tester, voltageField), '3.300');
      expect(find.textContaining('Setpoint: 3.300 V'), findsOneWidget);
      expect(notSent, findsNothing);
    });

    testWidgets('are sent with the button', (tester) async {
      await pumpConnectedApp(tester);

      await tester.enterText(currentField, '2.5');
      await tap(tester, find.text('Set').last);

      expect(device.sent, ['CH1:CURRent 2.500']);
      expect(textIn(tester, currentField), '2.500');
    });

    testWidgets('say so when the device did not take the value', (
      tester,
    ) async {
      device.ignored.add('CH1:VOLTage 9.000');
      await pumpConnectedApp(tester);

      await tester.enterText(voltageField, '9');
      await tap(tester, find.text('Set').first);

      expect(find.textContaining('did not accept 9.000 V'), findsOneWidget);
      // What was typed stays, marked as not on the device.
      expect(textIn(tester, voltageField), '9');
      expect(notSent, findsOneWidget);
    });

    testWidgets('out of range are not sent', (tester) async {
      await pumpConnectedApp(tester);

      await tester.enterText(voltageField, '31');
      await tap(tester, find.text('Set').first);

      expect(find.textContaining('between 0 and 30 V'), findsOneWidget);
      expect(device.sent, isEmpty);
    });
  });

  group('presets', () {
    testWidgets('are sent at once while the output is off', (tester) async {
      await pumpConnectedApp(tester);

      await tap(tester, find.text('12V/1.0A'));

      expect(device.sent, ['CH1:VOLTage 12.000', 'CH1:CURRent 1.000']);
      expect(textIn(tester, voltageField), '12.000');
      expect(find.text('Applied preset: 12V/1.0A'), findsOneWidget);
    });

    testWidgets('ask first while the output is on', (tester) async {
      device.outputOn = true;
      await pumpConnectedApp(tester);

      await tap(tester, find.text('12V/1.0A'));
      expect(find.text('Apply "12V/1.0A"?'), findsOneWidget);
      expect(find.textContaining('The output is on'), findsOneWidget);
      expect(find.textContaining('12.000 V / 1.000 A'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(device.sent, isEmpty);

      await tap(tester, find.text('12V/1.0A'));
      await tap(tester, find.text('Apply'));
      expect(device.sent, ['CH1:VOLTage 12.000', 'CH1:CURRent 1.000']);
    });

    testWidgets('say what was set when only one value was', (tester) async {
      device.ignored.add('CH1:CURRent 1.000');
      device.currentSetpoint = 0.2;
      await pumpConnectedApp(tester);

      await tap(tester, find.text('12V/1.0A'));

      expect(
        find.textContaining('Voltage set to 12.000 V, but the current was not'),
        findsOneWidget,
      );
      expect(find.textContaining('Applied preset'), findsNothing);
    });

    testWidgets('open their options on a long press', (tester) async {
      await pumpApp(tester);

      await tester.longPress(find.text('5.0V/1.0A'));
      await tester.pumpAndSettle();

      expect(find.text('Edit Preset'), findsOneWidget);
      expect(find.text('Delete Preset'), findsOneWidget);
    });

    testWidgets('can be changed and removed without a long press', (
      tester,
    ) async {
      await pumpApp(tester);

      await tap(tester, find.byTooltip('Edit Presets'));
      await tap(tester, find.text('5.0V/1.0A'));
      expect(find.text('Save'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Preset Name'),
        'Logic',
      );
      await tap(tester, find.text('Save'));
      expect(find.text('Logic'), findsOneWidget);
      expect(find.text('5.0V/1.0A'), findsNothing);

      await tap(tester, find.byTooltip('Delete Logic'));
      await tap(tester, find.text('Delete'));
      expect(find.text('Logic'), findsNothing);

      // Back to normal: a tap applies again.
      await tap(tester, find.byTooltip('Done'));
      await tap(tester, find.text('12V/1.0A'));
      expect(find.text('Connect to device first'), findsOneWidget);
    });
  });

  group('disconnecting with the output on', () {
    setUp(() => device.outputOn = true);

    testWidgets('can leave it on, and says that it may still be', (
      tester,
    ) async {
      await pumpConnectedApp(tester);

      await tap(tester, find.text('Disconnect'));
      expect(find.text('The output is on'), findsOneWidget);
      expect(find.textContaining('keeps supplying 5.000 V'), findsOneWidget);
      await tap(tester, find.text('Leave on'));

      expect(find.text('Status: Disconnected'), findsOneWidget);
      expect(device.sent, isEmpty);
      expect(
        find.text('It was ON when last seen and may still be'),
        findsOneWidget,
      );
    });

    testWidgets('can switch it off first', (tester) async {
      await pumpConnectedApp(tester);

      await tap(tester, find.text('Disconnect'));
      await tap(tester, find.text('Switch off'));

      expect(device.sent, ['OUTP CH1,OFF', 'OUTP CH1,OFF']);
      expect(find.text('Status: Disconnected'), findsOneWidget);
      expect(
        find.text('It was ON when last seen and may still be'),
        findsNothing,
      );
    });

    testWidgets('can be called off', (tester) async {
      await pumpConnectedApp(tester);

      await tap(tester, find.text('Disconnect'));
      await tap(tester, find.text('Cancel'));

      expect(find.text('Status: Connected'), findsOneWidget);
      expect(device.sent, isEmpty);
    });

    testWidgets('stays connected if the output did not switch off', (
      tester,
    ) async {
      device.ignored.add('OUTP CH1,OFF');
      await pumpConnectedApp(tester);

      await tap(tester, find.text('Disconnect'));
      await tap(tester, find.text('Switch off'));

      expect(find.textContaining('Output not switched off'), findsOneWidget);
      expect(find.text('Status: Connected'), findsOneWidget);
    });

    testWidgets('is not asked about while the output is off', (tester) async {
      device.outputOn = false;
      await pumpConnectedApp(tester);

      await tap(tester, find.text('Disconnect'));

      expect(find.text('Status: Disconnected'), findsOneWidget);
    });
  });

  group('the wire mode', () {
    testWidgets('switches at once while the output is off', (tester) async {
      await pumpConnectedApp(tester);

      await tap(tester, find.text('4-Wire'));

      expect(device.sent, ['MODE:SET 4W']);
      expect(find.text('Wire mode set to 4W'), findsOneWidget);
    });

    testWidgets('asks first while the output is on', (tester) async {
      device.outputOn = true;
      await pumpConnectedApp(tester);

      await tap(tester, find.text('4-Wire'));
      expect(find.text('Switch to 4W mode?'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(device.sent, isEmpty);

      await tap(tester, find.text('4-Wire'));
      await tap(tester, find.text('Switch'));
      expect(device.sent, ['MODE:SET 4W']);
    });
  });

  testWidgets('an error of the device is shown with its time and can be put '
      'away', (tester) async {
    device.errors = ['3  Parameter overflow'];
    await pumpConnectedApp(tester);

    expect(find.text('3  Parameter overflow'), findsOneWidget);
    expect(find.textContaining('Last Error, reported at'), findsOneWidget);

    await tap(tester, find.byTooltip('Dismiss'));
    expect(find.text('3  Parameter overflow'), findsNothing);
  });

  testWidgets('fits a phone screen while connected', (tester) async {
    device.outputOn = true;
    await pumpConnectedApp(tester, size: const Size(320, 640));
    await tester.enterText(voltageField, '3.3');
    await tester.enterText(currentField, '0.25');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    device.statusFails = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Switch off'), findsOneWidget);
    expect(tester.takeException(), isNull);

    device.drop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings that cannot be saved are pointed out', (tester) async {
    const problem = 'Settings and presets cannot be saved here.';
    await pumpApp(tester, store: MemorySettingsStore(null, problem));
    expect(find.text(problem), findsOneWidget);

    await tap(tester, find.byTooltip('Dismiss'));
    expect(find.text(problem), findsNothing);
  });
}
