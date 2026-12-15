import 'package:spd1305x/spd1305x_client.dart';

/// A power supply that exists in memory only, for widget tests: those run
/// on a fake clock, which real sockets do not follow.
class FakeDevice {
  double voltageSetpoint = 5;
  double currentSetpoint = 1;
  bool outputOn = false;
  bool fourWire = false;

  /// The error queue.
  List<String> errors = [];

  /// Every command that changes the device, in the order it was sent.
  final List<String> sent = [];

  /// Commands the device reads but does not act on.
  final Set<String> ignored = {};

  /// The device stops answering the status query.
  bool statusFails = false;

  /// The clients that were opened, the current one last.
  final List<FakeClient> clients = [];

  SPD1305XClient connect(String host, int port) {
    final client = FakeClient(this, host, port);
    clients.add(client);
    return client;
  }

  /// Ends the connection as a device does that is switched off.
  void drop() => clients.last.drop('Connection closed by the device');
}

/// The part of [SPD1305XClient] the app uses, on a [FakeDevice].
class FakeClient implements SPD1305XClient {
  FakeClient(this.device, this.host, this.port);

  final FakeDevice device;

  @override
  final String host;

  @override
  final int port;

  @override
  void Function(String reason)? onDisconnect;

  bool _open = false;

  @override
  bool get isConnected => _open;

  @override
  Future<void> connect() async => _open = true;

  @override
  void close() => _open = false;

  void drop(String reason) {
    _open = false;
    onDisconnect?.call(reason);
  }

  Future<T> _answer<T>(T Function() value) async {
    if (!_open) {
      throw const ScpiException(
        ScpiErrorKind.notConnected,
        'Not connected to the device',
      );
    }
    return value();
  }

  Future<void> _send(String command, void Function() effect) => _answer(() {
    device.sent.add(command);
    if (!device.ignored.contains(command)) effect();
  });

  @override
  Future<String> identify() =>
      _answer(() => 'Siglent Technologies,SPD1305X,SN,2.1.1.9,V1.0');

  @override
  Future<String> getSystemVersion() => _answer(() => '2.1.1.9');

  @override
  Future<String> getSystemError() => _answer(
    () => device.errors.isEmpty ? '0  No Error' : device.errors.removeAt(0),
  );

  @override
  Future<SystemStatus> getSystemStatus() => _answer(() {
    if (device.statusFails) {
      throw const ScpiException(
        ScpiErrorKind.noResponse,
        'No answer to "SYSTem:STATus?" within 3 s',
      );
    }
    return SystemStatus.tryParse(
      '0x${((device.outputOn ? 0x10 : 0) | (device.fourWire ? 0x20 : 0)).toRadixString(16)}',
    )!;
  });

  double get _volts => device.outputOn ? device.voltageSetpoint : 0;

  @override
  Future<double> measureVoltage() => _answer(() => _volts);

  @override
  Future<double> measureCurrent() => _answer(() => _volts / 10);

  @override
  Future<double> measurePower() => _answer(() => _volts * _volts / 10);

  @override
  Future<double> getVoltageSetpoint() => _answer(() => device.voltageSetpoint);

  @override
  Future<double> getCurrentSetpoint() => _answer(() => device.currentSetpoint);

  @override
  Future<void> setVoltage(double volts) => _send(
    'CH1:VOLTage ${volts.toStringAsFixed(3)}',
    () => device.voltageSetpoint = volts,
  );

  @override
  Future<void> setCurrent(double amps) => _send(
    'CH1:CURRent ${amps.toStringAsFixed(3)}',
    () => device.currentSetpoint = amps,
  );

  @override
  Future<void> setOutput(bool enabled) => _send(
    'OUTP CH1,${enabled ? 'ON' : 'OFF'}',
    () => device.outputOn = enabled,
  );

  @override
  Future<void> setWireMode(WireMode mode) => _send(
    'MODE:SET ${mode.label}',
    () => device.fourWire = mode == WireMode.fourWire,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
