// Checks against a real SPD1305X. Skipped unless the device's address is
// given:
//
//   SPD1305X_HOST=192.168.178.84 flutter test test/hardware_test.dart
//
// Read-only by default: only queries are sent, so the output and the
// setpoints stay as they are. The device must not be in use by another
// program.
//
// One more check sends set commands, and runs only when asked for:
//
//   SPD1305X_HOST=192.168.178.84 SPD1305X_ALLOW_WRITES=1 \
//       flutter test test/hardware_test.dart
//
// It sends the setpoints and the wire mode the device already has, so
// nothing changes, and it sends nothing if the output is on. It never
// switches the output.
//
// What the device reports is printed, since reading it is half the point.
// ignore_for_file: avoid_print

@Timeout(Duration(seconds: 60))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spd1305x/connection_tester.dart';
import 'package:spd1305x/device_provider.dart';
import 'package:spd1305x/services/settings_store.dart';
import 'package:spd1305x/spd1305x_client.dart';

void main() {
  final host = Platform.environment['SPD1305X_HOST'];
  final port =
      int.tryParse(Platform.environment['SPD1305X_PORT'] ?? '') ??
      SPD1305XClient.defaultPort;
  final skip = host == null || host.isEmpty
      ? 'Set SPD1305X_HOST to run the hardware checks'
      : null;
  final skipWrites =
      skip ??
      (Platform.environment['SPD1305X_ALLOW_WRITES'] == '1'
          ? null
          : 'Set SPD1305X_ALLOW_WRITES=1 to send set commands');

  DeviceProvider providerForDevice() => DeviceProvider(
    store: MemorySettingsStore({'host': host ?? '', 'port': '$port'}),
  );

  /// Completes once [condition] holds for [provider].
  Future<void> until(DeviceProvider provider, bool Function() condition) {
    if (condition()) return Future.value();
    final done = Completer<void>();
    void check() {
      if (condition() && !done.isCompleted) done.complete();
    }

    provider.addListener(check);
    return done.future
        .timeout(const Duration(seconds: 10))
        .whenComplete(() => provider.removeListener(check));
  }

  test('the connection test finds the device, twice in a row', () async {
    for (var run = 1; run <= 2; run++) {
      final stopwatch = Stopwatch()..start();
      final result = (await startConnectionTest(host!, port).result)!;
      printOnFailure('run $run: ${result.message} ${result.hint ?? ''}');

      expect(result.success, isTrue, reason: result.message);
      expect(result.deviceInfo, contains('SPD1'));
      print(
        'connection test $run: ${stopwatch.elapsedMilliseconds} ms, '
        '${result.deviceInfo}',
      );
    }
  }, skip: skip);

  test('connecting shows the state of the device and keeps it up to date', () async {
    final provider = providerForDevice();
    addTearDown(provider.dispose);
    var updates = 0;
    provider.addListener(() => updates++);

    expect(await provider.connect(), isTrue, reason: provider.connectionStatus);
    expect(provider.deviceInfo, contains('SPD1'));
    expect(provider.systemVersion, isNotEmpty);
    expect(provider.systemStatus, isNotNull);
    expect(provider.voltageSetpoint, inInclusiveRange(0, 30));
    expect(provider.currentSetpoint, inInclusiveRange(0, 5));
    final voltageSetpoint = provider.voltageSetpoint;
    final currentSetpoint = provider.currentSetpoint;
    final output = provider.outputState;
    final wireMode = provider.wireMode;

    await until(provider, () => provider.power != null);
    print(
      'device: ${provider.deviceInfo}\n'
      'version: ${provider.systemVersion}\n'
      'setpoints: $voltageSetpoint V / $currentSetpoint A\n'
      'measured: ${provider.voltage} V / ${provider.current} A / '
      '${provider.power} W\n'
      'output: ${output! ? 'ON' : 'OFF'}, ${provider.systemStatus!.modeString}, '
      '${wireMode!.label}',
    );

    // Several rounds of polling: nothing may drift, which it would if a
    // reply were ever taken for the answer to another query.
    final before = updates;
    await Future<void>.delayed(const Duration(seconds: 6));
    print('polling rounds in 6 s: ${updates - before}');

    expect(updates - before, greaterThanOrEqualTo(4));
    expect(provider.isConnected, isTrue, reason: provider.connectionStatus);
    expect(provider.voltageSetpoint, voltageSetpoint);
    expect(provider.currentSetpoint, currentSetpoint);
    expect(provider.outputState, output);
    expect(provider.wireMode, wireMode);
    expect(provider.voltage, inInclusiveRange(0, 36));
    expect(provider.current, inInclusiveRange(0, 6));
    expect(provider.lastError, isEmpty);
  }, skip: skip);

  test('a second client is turned away with a useful hint', () async {
    final provider = providerForDevice();
    addTearDown(provider.dispose);
    expect(await provider.connect(), isTrue, reason: provider.connectionStatus);

    final result = (await startConnectionTest(host!, port).result)!;
    print('second client: ${result.message} | ${result.hint}');

    expect(result.success, isFalse);
    expect(result.hint, contains('one client at a time'));
    // The first connection is not disturbed by the attempt.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(provider.isConnected, isTrue, reason: provider.connectionStatus);
  }, skip: skip);

  test('disconnecting frees the device at once', () async {
    final first = providerForDevice();
    addTearDown(first.dispose);
    expect(await first.connect(), isTrue, reason: first.connectionStatus);
    first.disconnect();

    final second = providerForDevice();
    addTearDown(second.dispose);
    final stopwatch = Stopwatch()..start();
    final connected = await second.connect();
    print(
      'reconnect right after disconnect: '
      '${connected ? 'ok' : second.connectionStatus} '
      'in ${stopwatch.elapsedMilliseconds} ms',
    );

    expect(connected, isTrue, reason: second.connectionStatus);
  }, skip: skip);

  test('sending the settings the device already has changes nothing', () async {
    final provider = providerForDevice();
    addTearDown(provider.dispose);
    expect(await provider.connect(), isTrue, reason: provider.connectionStatus);

    final voltageSetpoint = provider.voltageSetpoint!;
    final currentSetpoint = provider.currentSetpoint!;
    final wireMode = provider.wireMode!;
    // Only when the device says that its output is off. On, or no word
    // about it, sends nothing.
    if (provider.outputState != false) {
      markTestSkipped(
        'The output is ${provider.outputState == true ? 'on' : 'unknown'}: '
        'no set command was sent',
      );
      return;
    }

    final stopwatch = Stopwatch()..start();
    expect(await provider.setVoltage(voltageSetpoint), isNull);
    final voltageTime = stopwatch.elapsedMilliseconds;
    expect(await provider.setCurrent(currentSetpoint), isNull);
    final currentTime = stopwatch.elapsedMilliseconds;
    expect(await provider.setWireMode(wireMode), isNull);
    print(
      'set $voltageSetpoint V: $voltageTime ms, '
      'set $currentSetpoint A: ${currentTime - voltageTime} ms, '
      'set ${wireMode.label}: ${stopwatch.elapsedMilliseconds - currentTime} ms',
    );

    // Long enough for the error queue to be read again. A reply to a set
    // command would show up here as values that moved to the wrong place.
    await Future<void>.delayed(const Duration(seconds: 7));
    print(
      'afterwards: ${provider.voltageSetpoint} V / '
      '${provider.currentSetpoint} A, '
      'output ${provider.outputState == false ? 'OFF' : 'NOT OFF'}, '
      '${provider.wireMode?.label}, last error "${provider.lastError}"',
    );

    expect(provider.isConnected, isTrue, reason: provider.connectionStatus);
    expect(provider.voltageSetpoint, voltageSetpoint);
    expect(provider.currentSetpoint, currentSetpoint);
    expect(provider.wireMode, wireMode);
    expect(provider.outputState, isFalse);
    expect(provider.lastError, isEmpty);
  }, skip: skipWrites);
}
