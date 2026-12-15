import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spd1305x/device_provider.dart';
import 'package:spd1305x/services/settings_store.dart';
import 'package:spd1305x/spd1305x_client.dart';

import 'support/fake_spd.dart';

void main() {
  late FakeSpd device;
  final providers = <DeviceProvider>[];

  DeviceProvider providerFor(
    FakeSpd device, {
    SettingsStore? store,
    ClientFactory? clientFactory,
  }) {
    final provider = DeviceProvider(
      store:
          store ??
          MemorySettingsStore({'host': device.host, 'port': '${device.port}'}),
      clientFactory:
          clientFactory ??
          (host, port) => SPD1305XClient(
            host,
            port,
            connectTimeout: const Duration(seconds: 2),
            responseTimeout: const Duration(milliseconds: 200),
            writeSettleTime: Duration.zero,
          ),
      pollInterval: const Duration(milliseconds: 10),
      readbackRetryDelay: const Duration(milliseconds: 10),
    );
    providers.add(provider);
    return provider;
  }

  /// Completes once [condition] holds for [provider].
  Future<void> until(DeviceProvider provider, bool Function() condition) {
    if (condition()) return Future.value();
    final done = Completer<void>();
    void check() {
      if (condition() && !done.isCompleted) done.complete();
    }

    provider.addListener(check);
    return done.future
        .timeout(const Duration(seconds: 3))
        .whenComplete(() => provider.removeListener(check));
  }

  setUp(() async {
    device = await FakeSpd.start();
  });

  tearDown(() async {
    for (final provider in providers) {
      provider.dispose();
    }
    providers.clear();
    await device.stop();
  });

  group('connection settings', () {
    test('start with the defaults', () {
      final provider = DeviceProvider();
      providers.add(provider);

      expect(provider.host, 'spd1305x');
      expect(provider.port, 5025);
    });

    test('are remembered', () {
      final store = MemorySettingsStore();
      providerFor(device, store: store).setConnectionSettings('10.0.0.7', 5026);

      final next = providerFor(device, store: store);
      expect(next.host, '10.0.0.7');
      expect(next.port, 5026);
    });
  });

  group('connecting', () {
    test('reads what the device is set to', () async {
      device
        ..voltageSetpoint = 12
        ..currentSetpoint = 0.5
        ..fourWire = true;
      final provider = providerFor(device);

      expect(await provider.connect(), isTrue);

      expect(provider.isConnected, isTrue);
      expect(provider.connectionStatus, 'Connected');
      expect(provider.deviceInfo, FakeSpd.identification);
      expect(provider.systemVersion, '2.1.1.9');
      expect(provider.voltageSetpoint, 12.0);
      expect(provider.currentSetpoint, 0.5);
      expect(provider.outputState, isFalse);
      expect(provider.wireMode, WireMode.fourWire);
      expect(provider.sessionCount, 1);
    });

    test('explains a closed port', () async {
      final provider = providerFor(device);
      await device.stop();

      expect(await provider.connect(), isFalse);

      expect(provider.connectionState, DeviceConnectionState.disconnected);
      expect(provider.hasConnectionProblem, isTrue);
      expect(provider.connectionStatus, contains('refused'));
    });

    test('explains a device that is in use', () async {
      device.resetOnAccept = true;
      final provider = providerFor(device);

      expect(await provider.connect(), isFalse);

      expect(provider.hasConnectionProblem, isTrue);
      expect(provider.connectionStatus, contains('one client at a time'));
    });

    test('explains a host that is not a power supply', () async {
      device.silent = true;
      final provider = providerFor(device);

      expect(await provider.connect(), isFalse);

      expect(provider.connectionStatus, contains('No answer to "*IDN?"'));
      expect(provider.connectionStatus, contains('does not answer like'));
      // Nothing may keep the device's only connection occupied.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      device.silent = false;
      expect(await provider.connect(), isTrue);
    });

    test('can be cancelled', () async {
      var created = 0;
      final provider = providerFor(
        device,
        clientFactory: (host, port) {
          created++;
          return SPD1305XClient(
            host,
            port,
            connectTimeout: const Duration(seconds: 30),
            connector: (address, port) async =>
                ConnectionTask.fromSocket(Completer<Socket>().future, () {}),
          );
        },
      );

      final attempt = provider.connect();
      expect(provider.isConnecting, isTrue);
      // A second request while connecting must not start a second attempt.
      expect(await provider.connect(), isFalse);

      provider.disconnect();

      expect(await attempt, isFalse);
      expect(created, 1);
      expect(provider.connectionState, DeviceConnectionState.disconnected);
      expect(provider.connectionStatus, 'Disconnected');
      expect(provider.hasConnectionProblem, isFalse);
    });

    test('works again after disconnecting', () async {
      final provider = providerFor(device);
      await provider.connect();
      provider.disconnect();
      expect(provider.isConnected, isFalse);
      expect(provider.hasConnectionProblem, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await provider.connect(), isTrue);
      expect(provider.sessionCount, 2);
      expect(device.connectionCount, 2);
    });
  });

  group('polling', () {
    test('shows live readings', () async {
      device
        ..voltageSetpoint = 10
        ..outputOn = true;
      final provider = providerFor(device);
      await provider.connect();

      await until(provider, () => provider.power != null);

      expect(provider.voltage, 10.0);
      expect(provider.current, 1.0);
      expect(provider.power, 10.0);
      expect(provider.outputState, isTrue);
    });

    test('follows changes made at the device', () async {
      final provider = providerFor(device);
      await provider.connect();

      device
        ..voltageSetpoint = 24
        ..outputOn = true
        ..fourWire = true;

      await until(
        provider,
        () =>
            provider.voltageSetpoint == 24.0 &&
            provider.outputState == true &&
            provider.wireMode == WireMode.fourWire,
      );
    });

    test('keeps readings apart while the user sends commands', () async {
      device
        ..voltageSetpoint = 20
        ..currentSetpoint = 3
        ..outputOn = true
        ..loadOhms = 40
        ..replyDelays['MEASure:VOLTage? CH1'] = const Duration(milliseconds: 15)
        ..replyDelays['CH1:CURRent?'] = const Duration(milliseconds: 15);
      final provider = providerFor(device);
      await provider.connect();

      for (var i = 0; i < 5; i++) {
        expect(await provider.setCurrent(3), isNull);
        expect(await provider.refreshSettings(), isNull);
        await until(provider, () => provider.power != null);

        expect(provider.voltage, 20.0);
        expect(provider.current, 0.5);
        expect(provider.power, 10.0);
        expect(provider.voltageSetpoint, 20.0);
        expect(provider.currentSetpoint, 3.0);
      }
    });

    test('shows errors the device reports', () async {
      device.errors = ['3  Parameter overflow', '5  Execution error'];
      final provider = providerFor(device);
      await provider.connect();

      await until(provider, () => provider.lastError.isNotEmpty);

      expect(provider.lastError, '5  Execution error');
      expect(
        DateTime.now().difference(provider.lastErrorTime!).inSeconds,
        lessThan(5),
      );

      // Once seen it can be put away, and an empty queue does not bring
      // it back.
      provider.clearLastError();
      expect(provider.lastError, isEmpty);
      expect(provider.lastErrorTime, isNull);
      final asked = device.received.where((c) => c == 'SYSTem:ERRor?').length;
      await until(
        provider,
        () => device.received.where((c) => c == 'SYSTem:ERRor?').length > asked,
      );
      expect(provider.lastError, isEmpty);
    });

    test('does not show an empty error queue as an error', () async {
      final provider = providerFor(device);
      await provider.connect();

      await until(
        provider,
        () => device.received.where((c) => c == 'SYSTem:ERRor?').length >= 2,
      );

      expect(provider.lastError, isEmpty);
    });

    test('stops asking for errors if that is never answered', () async {
      device.unanswered.add('SYSTem:ERRor?');
      final provider = providerFor(device);
      await provider.connect();

      // Enough rounds for the error queue to be due several times.
      await until(
        provider,
        () => device.received.where((c) => c == 'SYSTem:STATus?').length >= 14,
      );

      expect(provider.isConnected, isTrue);
      expect(device.received.where((c) => c == 'SYSTem:ERRor?'), hasLength(1));
    });

    test('ends when the device goes away', () async {
      device.outputOn = true;
      final provider = providerFor(device);
      await provider.connect();
      await until(provider, () => provider.power != null);

      device.dropClients();
      await until(provider, () => !provider.isConnected);

      expect(provider.hasConnectionProblem, isTrue);
      expect(provider.connectionStatus, startsWith('Connection lost'));
      expect(provider.voltage, isNull);
      expect(provider.systemStatus, isNull);
      // The setpoints may be changed at the device from now on.
      expect(provider.voltageSetpoint, isNull);
      expect(provider.currentSetpoint, isNull);
      // The output is not off: nobody knows, and it was on.
      expect(provider.outputState, isNull);
      expect(provider.outputWhenLastSeen, isTrue);
    });

    test('leaves the output unknown after disconnecting', () async {
      device.outputOn = true;
      final provider = providerFor(device);
      await provider.connect();
      expect(provider.outputState, isTrue);

      provider.disconnect();

      expect(provider.outputState, isNull);
      expect(provider.outputWhenLastSeen, isTrue);
      expect(device.received, isNot(contains('OUTP CH1,OFF')));

      // What one device did says nothing about another.
      provider.setConnectionSettings('other-device', 5025);
      expect(provider.outputWhenLastSeen, isNull);
    });

    test('does not pass off an old state as the present one', () async {
      device.outputOn = true;
      final provider = providerFor(device);
      await provider.connect();
      await until(provider, () => provider.power != null);

      device.unanswered.addAll(['SYSTem:STATus?', 'MEASure:VOLTage? CH1']);
      await until(provider, () => provider.outputState == null);

      expect(provider.isConnected, isTrue);
      expect(provider.outputWhenLastSeen, isTrue);
      await until(provider, () => provider.voltage == null);
      expect(provider.current, isNotNull);

      device.unanswered.clear();
      await until(provider, () => provider.outputState == true);
      await until(provider, () => provider.voltage != null);
    });

    test('ends when the device stops answering', () async {
      final provider = providerFor(device);
      await provider.connect();

      device.silent = true;
      await until(provider, () => !provider.isConnected);

      expect(provider.connectionStatus, contains('stopped answering'));
    });
  });

  group('setting', () {
    test('a voltage sends it and shows what the device took', () async {
      final provider = providerFor(device);
      await provider.connect();

      expect(await provider.setVoltage(3.3), isNull);

      expect(device.received, contains('CH1:VOLTage 3.300'));
      expect(device.voltageSetpoint, 3.3);
      expect(provider.voltageSetpoint, 3.3);
    });

    test('a current sends it and shows what the device took', () async {
      final provider = providerFor(device);
      await provider.connect();

      expect(await provider.setCurrent(2.5), isNull);

      expect(device.received, contains('CH1:CURRent 2.500'));
      expect(provider.currentSetpoint, 2.5);
    });

    test('a value outside the range sends nothing', () async {
      final provider = providerFor(device);
      await provider.connect();

      expect(await provider.setVoltage(30.001), contains('between 0 and 30 V'));
      expect(await provider.setVoltage(-1), contains('between 0 and 30 V'));
      expect(await provider.setVoltage(double.nan), isNotNull);
      expect(await provider.setCurrent(5.5), contains('between 0 and 5 A'));

      expect(
        device.received.where((c) => c.contains(' ')),
        everyElement(
          isNot(anyOf(startsWith('CH1:VOLTage '), startsWith('CH1:CURRent '))),
        ),
      );
      expect(await provider.setVoltage(30), isNull);
      expect(await provider.setCurrent(5), isNull);
    });

    test('reports a value the device did not take', () async {
      device.ignored.add('CH1:VOLTage 9.000');
      final provider = providerFor(device);
      await provider.connect();

      final error = await provider.setVoltage(9);

      expect(error, contains('did not accept 9.000 V'));
      expect(error, contains('5.000 V'));
      expect(provider.voltageSetpoint, 5.0);
    });

    test('the output switches it', () async {
      final provider = providerFor(device);
      await provider.connect();

      expect(await provider.setOutput(true), isNull);
      expect(device.outputOn, isTrue);
      expect(provider.outputState, isTrue);

      expect(await provider.setOutput(false), isNull);
      expect(device.outputOn, isFalse);
      expect(provider.outputState, isFalse);
    });

    test(
      'commands asked for together do not read each other\'s result',
      () async {
        final provider = providerFor(device);
        await provider.connect();

        final results = await Future.wait([
          provider.setVoltage(3.3),
          provider.setVoltage(12),
          provider.setOutput(true),
          provider.setOutput(false),
        ]);

        expect(results, everyElement(isNull));
        expect(provider.voltageSetpoint, 12);
        // On, then off: off is what the device is left with.
        expect(provider.outputState, isFalse);
        expect(device.outputOn, isFalse);
        // Each read its own result before the next one was sent.
        final first = device.received.indexOf('CH1:VOLTage 3.300');
        final second = device.received.indexOf('CH1:VOLTage 12.000');
        expect(
          device.received.sublist(first, second),
          contains('CH1:VOLTage?'),
        );
      },
    );

    test('a command still waiting is dropped with its connection', () async {
      device.replyDelays['CH1:VOLTage?'] = const Duration(milliseconds: 50);
      final provider = providerFor(device);
      await provider.connect();

      final voltage = provider.setVoltage(3.3);
      final current = provider.setCurrent(2);
      provider.disconnect();
      device.replyDelays.clear();
      expect(await provider.connect(), isTrue);

      await voltage;
      expect(await current, 'Not connected to the device');
      expect(device.received, isNot(contains('CH1:CURRent 2.000')));
      expect(device.currentSetpoint, 1);
    });

    test('voltage and current together: what goes down goes first', () async {
      device.currentSetpoint = 3;
      final provider = providerFor(device);
      await provider.connect();

      // Up in voltage, down in current: never 12 V at the old 3 A limit.
      expect(await provider.setSetpoints(voltage: 12, current: 0.5), isNull);
      expect(
        device.received.indexOf('CH1:CURRent 0.500'),
        lessThan(device.received.indexOf('CH1:VOLTage 12.000')),
      );

      // Down in voltage, up in current: never the old 12 V at 2 A.
      expect(await provider.setSetpoints(voltage: 3.3, current: 2), isNull);
      expect(
        device.received.indexOf('CH1:VOLTage 3.300'),
        lessThan(device.received.indexOf('CH1:CURRent 2.000')),
      );
      expect(provider.voltageSetpoint, 3.3);
      expect(provider.currentSetpoint, 2);
    });

    test(
      'voltage and current together: says what was set if only one was',
      () async {
        device.ignored.add('CH1:CURRent 2.000');
        final provider = providerFor(device);
        await provider.connect();

        final error = await provider.setSetpoints(voltage: 12, current: 2);

        expect(error, contains('Voltage set to 12.000 V'));
        expect(error, contains('current was not set'));
        expect(error, contains('it is set to 1.000 A'));
        expect(provider.voltageSetpoint, 12);
        expect(provider.currentSetpoint, 1);
      },
    );

    test(
      'voltage and current together: sends nothing if one is out of range',
      () async {
        final provider = providerFor(device);
        await provider.connect();

        expect(
          await provider.setSetpoints(voltage: 12, current: 6),
          contains('between 0 and 5 A'),
        );
        expect(device.received, isNot(contains('CH1:VOLTage 12.000')));
      },
    );

    test('switching off does not wait behind other commands', () async {
      device
        ..outputOn = true
        ..currentSetpoint = 3;
      final provider = providerFor(device);
      await provider.connect();

      final preset = provider.setSetpoints(voltage: 12, current: 0.5);
      final off = provider.setOutput(false);

      expect(await off, isNull);
      expect(await preset, isNull);
      expect(provider.outputState, isFalse);
      // Sent while the preset was still at its first value.
      expect(
        device.received.indexOf('OUTP CH1,OFF'),
        lessThan(device.received.indexOf('CH1:VOLTage 12.000')),
      );
    });

    test('reports an output the device did not switch', () async {
      device.ignored.add('OUTP CH1,ON');
      final provider = providerFor(device);
      await provider.connect();

      expect(await provider.setOutput(true), contains('did not switch'));
      expect(provider.outputState, isFalse);
    });

    test('the wire mode switches it', () async {
      final provider = providerFor(device);
      await provider.connect();
      expect(provider.wireMode, WireMode.twoWire);

      expect(await provider.setWireMode(WireMode.fourWire), isNull);

      expect(device.received, contains('MODE:SET 4W'));
      expect(provider.wireMode, WireMode.fourWire);
    });

    test('needs a connection', () async {
      final provider = providerFor(device);

      expect(await provider.setVoltage(5), 'Not connected to the device');
      expect(await provider.setOutput(true), 'Not connected to the device');
      expect(await provider.refreshSettings(), 'Not connected to the device');
      expect(device.connectionCount, 0);
    });
  });

  test('recognises an empty error queue', () {
    expect(DeviceProvider.isNoError('0  No Error'), isTrue);
    expect(DeviceProvider.isNoError('+0,"No error"'), isTrue);
    expect(DeviceProvider.isNoError('0'), isTrue);
    expect(DeviceProvider.isNoError('No Error'), isTrue);
    expect(DeviceProvider.isNoError('3  Parameter overflow'), isFalse);
    expect(DeviceProvider.isNoError('-113,"Undefined header"'), isFalse);
  });

  test('can be disposed while connected', () async {
    final provider = providerFor(device);
    await provider.connect();
    providers.remove(provider);

    provider.dispose();

    await Future<void>.delayed(const Duration(milliseconds: 50));
    final next = providerFor(device);
    expect(await next.connect(), isTrue);
  });
}
