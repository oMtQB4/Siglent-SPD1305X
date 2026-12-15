import 'dart:async';

import 'package:flutter/foundation.dart';

import 'connection_tester.dart';
import 'services/settings_store.dart';
import 'spd1305x_client.dart';

enum DeviceConnectionState { disconnected, connecting, connected }

typedef ClientFactory = SPD1305XClient Function(String host, int port);

/// The app's view of the power supply: connection, live readings and the
/// operations the UI offers.
///
/// Operations that change the device return null on success and a message
/// for the user otherwise.
class DeviceProvider extends ChangeNotifier {
  DeviceProvider({
    SettingsStore? store,
    ClientFactory? clientFactory,
    this.pollInterval = const Duration(seconds: 1),
    this.readbackRetryDelay = const Duration(milliseconds: 250),
  }) : _store = store ?? MemorySettingsStore(),
       _clientFactory = clientFactory ?? SPD1305XClient.new {
    _host = _store.read(_hostKey) ?? defaultHost;
    _port = int.tryParse(_store.read(_portKey) ?? '') ?? defaultPort;
  }

  static const defaultHost = 'spd1305x';
  static const defaultPort = SPD1305XClient.defaultPort;
  static const maxVoltage = SPD1305XClient.maxVoltage;
  static const maxCurrent = SPD1305XClient.maxCurrent;

  static const _hostKey = 'host';
  static const _portKey = 'port';

  /// The device resolves 1 mV and 1 mA; a setpoint read back within this
  /// distance of the requested one counts as accepted.
  static const _setpointTolerance = 0.0015;

  /// The error queue is only looked at every this many polling rounds.
  static const _errorPollEvery = 5;

  final SettingsStore _store;
  final ClientFactory _clientFactory;

  /// Pause between two rounds of reading the device.
  final Duration pollInterval;

  /// How long to wait before reading a changed setting back once more.
  final Duration readbackRetryDelay;

  /// The current connection. A client that is no longer this one has been
  /// abandoned, and nothing it still reports may touch the state.
  SPD1305XClient? _client;
  Timer? _pollTimer;
  Completer<void>? _pollWake;
  bool _errorQueryAnswered = true;
  bool _disposed = false;

  DeviceConnectionState _state = DeviceConnectionState.disconnected;
  String _connectionStatus = 'Disconnected';
  bool _connectionProblem = false;
  late String _host;
  late int _port;

  String _deviceInfo = '';
  String _systemVersion = '';
  String _lastError = '';
  DateTime? _lastErrorTime;
  SystemStatus? _systemStatus;
  bool? _outputWhenLastSeen;
  Future<void> _operations = Future<void>.value();
  double? _voltage;
  double? _current;
  double? _power;
  double? _voltageSetpoint;
  double? _currentSetpoint;

  DeviceConnectionState get connectionState => _state;
  bool get isConnected => _state == DeviceConnectionState.connected;
  bool get isConnecting => _state == DeviceConnectionState.connecting;
  String get connectionStatus => _connectionStatus;

  /// Whether the connection ended, or never came about, for another reason
  /// than the user asking for it.
  bool get hasConnectionProblem => _connectionProblem;
  String get host => _host;
  int get port => _port;

  String get deviceInfo => _deviceInfo;
  String get systemVersion => _systemVersion;

  /// The latest entry read from the device's error queue, or empty.
  String get lastError => _lastError;

  /// When [lastError] was read from the device.
  DateTime? get lastErrorTime => _lastErrorTime;

  /// What the device last reported about itself. Null while unknown: without
  /// a connection, or when the device did not answer the last time.
  SystemStatus? get systemStatus => _systemStatus;

  /// Measured values. Null while unknown.
  double? get voltage => _voltage;
  double? get current => _current;
  double? get power => _power;

  /// Configured values. Null while unknown.
  double? get voltageSetpoint => _voltageSetpoint;
  double? get currentSetpoint => _currentSetpoint;

  /// Whether the output is on, or null while that is unknown. The output
  /// of the device stays as it is when the connection ends, so no connection
  /// never means "off".
  bool? get outputState => _systemStatus?.isOutputOn;

  /// What the output was when the device last said, for as long as
  /// [outputState] is unknown.
  bool? get outputWhenLastSeen => _outputWhenLastSeen;
  WireMode? get wireMode => _systemStatus?.wireMode;

  /// Counts successful connections, so listeners can tell a new session
  /// from an update within one.
  int get sessionCount => _sessionCount;
  int _sessionCount = 0;

  void setConnectionSettings(String host, int port) {
    if (host == _host && port == _port) return;
    _host = host;
    _port = port;
    // Another device: what the output of the old one was says nothing.
    _outputWhenLastSeen = null;
    _store.write(_hostKey, host);
    _store.write(_portKey, '$port');
    _notify();
  }

  /// Connects to the configured host. Returns whether the device is now
  /// connected; [connectionStatus] says why not. [disconnect] cancels an
  /// attempt in progress.
  Future<bool> connect() async {
    if (_state != DeviceConnectionState.disconnected) return isConnected;

    final client = _clientFactory(_host, _port);
    _client = client;
    _state = DeviceConnectionState.connecting;
    _connectionProblem = false;
    _connectionStatus = 'Connecting to $_host:$_port…';
    _notify();

    var socketOpen = false;
    try {
      await client.connect();
      socketOpen = true;
      final deviceInfo = await client.identify();
      final version = await client.getSystemVersion();
      final status = await client.getSystemStatus();
      final voltageSetpoint = await client.getVoltageSetpoint();
      final currentSetpoint = await client.getCurrentSetpoint();
      if (!identical(_client, client)) return false;

      _deviceInfo = deviceInfo;
      _systemVersion = version;
      _setStatus(status);
      _voltageSetpoint = voltageSetpoint;
      _currentSetpoint = currentSetpoint;
      _lastError = '';
      _lastErrorTime = null;
      _errorQueryAnswered = true;
      _state = DeviceConnectionState.connected;
      _connectionStatus = 'Connected';
      _sessionCount++;
      // Only from here on: a connection that breaks while it is being set
      // up fails the query in progress and is reported below.
      client.onDisconnect = (reason) {
        if (identical(_client, client)) _release('Connection lost: $reason');
      };
      _notify();
      unawaited(_poll(client));
      return true;
    } on ScpiException catch (e) {
      // Cancelled or lost meanwhile: whoever did that has set the status.
      if (!identical(_client, client)) return false;
      final message = connectionFailureMessage(
        e,
        host: client.host,
        port: client.port,
        connected: socketOpen,
      );
      final hint = connectionHint(e, port: _port, connected: socketOpen);
      _release(hint == null ? message : '$message. $hint');
      return false;
    }
  }

  /// Closes the connection, or cancels a connection attempt.
  void disconnect() {
    if (_state == DeviceConnectionState.disconnected) return;
    _release('Disconnected', problem: false);
  }

  Future<String?> setVoltage(double volts) {
    final invalid = _voltageRangeError(volts);
    if (invalid != null) return Future.value(invalid);
    return _run((client) => _sendVoltage(client, volts));
  }

  Future<String?> setCurrent(double amps) {
    final invalid = _currentRangeError(amps);
    if (invalid != null) return Future.value(invalid);
    return _run((client) => _sendCurrent(client, amps));
  }

  /// Sets voltage and current as one step, as a preset does.
  ///
  /// The one that goes down is sent first, so that on the way the output
  /// never gets the new, higher voltage together with the old, higher
  /// current limit. If only the first of the two could be set, the message
  /// says so.
  Future<String?> setSetpoints({
    required double voltage,
    required double current,
  }) {
    final invalid = _voltageRangeError(voltage) ?? _currentRangeError(current);
    if (invalid != null) return Future.value(invalid);
    return _run((client) async {
      final currentNow = _currentSetpoint;
      final currentFirst = currentNow != null && current < currentNow;
      Future<String?> sendVoltage() => _sendVoltage(client, voltage);
      Future<String?> sendCurrent() => _sendCurrent(client, current);

      final firstError = await (currentFirst ? sendCurrent() : sendVoltage());
      if (firstError != null) return firstError;
      String? secondError;
      try {
        secondError = await (currentFirst ? sendVoltage() : sendCurrent());
      } on ScpiException catch (e) {
        secondError = e.message;
      }
      if (secondError == null) return null;
      return currentFirst
          ? 'Current set to ${current.toStringAsFixed(3)} A, '
                'but the voltage was not set. $secondError'
          : 'Voltage set to ${voltage.toStringAsFixed(3)} V, '
                'but the current was not set. $secondError';
    });
  }

  Future<String?> setOutput(bool enabled) {
    // Switching off does not wait its turn behind other operations: the
    // command goes to the device now. It is sent once more when its turn
    // comes, so that off is also what the device is left with if switching
    // on was asked for just before; then the result is read back.
    final client = _client;
    if (!enabled && client != null && isConnected) {
      client.setOutput(false).ignore();
    }
    return _changeStatus(
      (client) => client.setOutput(enabled),
      accepted: (status) => status.isOutputOn == enabled,
      rejection:
          'The device did not switch the output ${enabled ? 'on' : 'off'}',
    );
  }

  Future<String?> setWireMode(WireMode mode) {
    return _changeStatus(
      (client) => client.setWireMode(mode),
      accepted: (status) => status.wireMode == mode,
      rejection: 'The device did not switch to ${mode.label} mode',
    );
  }

  /// Forgets [lastError], once the user has seen it.
  void clearLastError() {
    if (_lastError.isEmpty) return;
    _lastError = '';
    _lastErrorTime = null;
    _notify();
  }

  /// Reads the setpoints from the device right now.
  Future<String?> refreshSettings() {
    return _run((client) async {
      final voltage = await client.getVoltageSetpoint();
      final current = await client.getCurrentSetpoint();
      if (!identical(_client, client)) return _notConnected;
      _voltageSetpoint = voltage;
      _currentSetpoint = current;
      _notify();
      return null;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _stopSession();
    super.dispose();
  }

  // --- changing the device ------------------------------------------------

  static const _notConnected = 'Not connected to the device';

  /// Runs [operation] on the current connection, after the operations
  /// asked for before it. One at a time: each sends a command and then reads
  /// back what the device made of it, and two of them interleaved would read
  /// each other's result.
  Future<String?> _run(
    Future<String?> Function(SPD1305XClient client) operation,
  ) {
    final client = _client;
    if (client == null || !isConnected) return Future.value(_notConnected);

    final result = _operations.then((_) async {
      // Asked for on a connection that has ended since.
      if (!identical(_client, client)) return _notConnected;
      try {
        return await operation(client);
      } on ScpiException catch (e) {
        return e.message;
      }
    });
    _operations = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  static String? _rangeError(
    double value,
    double max,
    String quantity,
    String unit,
  ) => value.isFinite && value >= 0 && value <= max
      ? null
      : '$quantity must be between 0 and ${max.toStringAsFixed(0)} $unit';

  static String? _voltageRangeError(double volts) =>
      _rangeError(volts, maxVoltage, 'Voltage', 'V');

  static String? _currentRangeError(double amps) =>
      _rangeError(amps, maxCurrent, 'Current', 'A');

  Future<String?> _sendVoltage(SPD1305XClient client, double volts) =>
      _sendSetpoint(
        client,
        volts,
        unit: 'V',
        write: client.setVoltage,
        read: client.getVoltageSetpoint,
        store: (value) => _voltageSetpoint = value,
      );

  Future<String?> _sendCurrent(SPD1305XClient client, double amps) =>
      _sendSetpoint(
        client,
        amps,
        unit: 'A',
        write: client.setCurrent,
        read: client.getCurrentSetpoint,
        store: (value) => _currentSetpoint = value,
      );

  Future<String?> _sendSetpoint(
    SPD1305XClient client,
    double value, {
    required String unit,
    required Future<void> Function(double) write,
    required Future<double> Function() read,
    required void Function(double) store,
  }) async {
    await write(value);
    // The command has no reply, so read the setpoint back to learn whether
    // the device took it.
    bool accepted(double actual) =>
        (actual - value).abs() <= _setpointTolerance;
    var actual = await read();
    if (!accepted(actual)) {
      await Future<void>.delayed(readbackRetryDelay);
      actual = await read();
    }
    if (!identical(_client, client)) return _notConnected;
    store(actual);
    _notify();
    return accepted(actual)
        ? null
        : 'The device did not accept ${value.toStringAsFixed(3)} $unit; '
              'it is set to ${actual.toStringAsFixed(3)} $unit';
  }

  Future<String?> _changeStatus(
    Future<void> Function(SPD1305XClient) write, {
    required bool Function(SystemStatus) accepted,
    required String rejection,
  }) {
    return _run((client) async {
      await write(client);
      var status = await client.getSystemStatus();
      if (!accepted(status)) {
        await Future<void>.delayed(readbackRetryDelay);
        status = await client.getSystemStatus();
      }
      if (!identical(_client, client)) return _notConnected;
      _setStatus(status);
      _notify();
      return accepted(status) ? null : rejection;
    });
  }

  // --- reading the device -------------------------------------------------

  /// Reads the device over and over for as long as [client] is the current
  /// connection. Each round starts only after the previous one is done.
  Future<void> _poll(SPD1305XClient client) async {
    bool current() => identical(_client, client) && client.isConnected;

    for (var round = 0; current(); round++) {
      await _pollOnce(client, includeErrors: round % _errorPollEvery == 0);
      if (!current()) return;

      final wake = _pollWake = Completer<void>();
      _pollTimer = Timer(pollInterval, wake.complete);
      await wake.future;
    }
  }

  Future<void> _pollOnce(
    SPD1305XClient client, {
    required bool includeErrors,
  }) async {
    // One failed reading must not cost the others. A dead connection is
    // noticed by the client, which reports it through onDisconnect.
    Future<void> read<T extends Object>(
      Future<T> Function() query,
      void Function(T?) store,
    ) async {
      T? value;
      try {
        value = await query();
      } on ScpiException {
        // Unknown from now on: an old reading shown as the present one
        // would be worse than none, the state of the output above all.
      }
      if (identical(_client, client)) store(value);
    }

    await read(client.measureVoltage, (v) => _voltage = v);
    await read(client.measureCurrent, (v) => _current = v);
    await read(client.measurePower, (v) => _power = v);
    await read(client.getSystemStatus, _setStatus);
    await read(client.getVoltageSetpoint, (v) => _voltageSetpoint = v);
    await read(client.getCurrentSetpoint, (v) => _currentSetpoint = v);
    if (includeErrors && _errorQueryAnswered) await _readErrorQueue(client);

    if (identical(_client, client)) _notify();
  }

  Future<void> _readErrorQueue(SPD1305XClient client) async {
    try {
      // Reading an entry removes it from the device's queue, so take a few
      // at once and keep the newest.
      for (var i = 0; i < 4; i++) {
        final entry = await client.getSystemError();
        if (!identical(_client, client) || isNoError(entry)) return;
        _lastError = entry;
        _lastErrorTime = DateTime.now();
      }
    } on ScpiException catch (e) {
      // A device that does not answer this query is not asked again: each
      // unanswered query stalls everything else for the response timeout.
      if (e.kind == ScpiErrorKind.noResponse) _errorQueryAnswered = false;
    }
  }

  /// Whether [entry] of the error queue says that the queue is empty, as in
  /// `0  No Error` or `+0,"No error"`.
  @visibleForTesting
  static bool isNoError(String entry) {
    final code = RegExp(r'^\s*[+-]?(\d+)').firstMatch(entry)?.group(1);
    if (code != null) return int.parse(code) == 0;
    return entry.trim().isEmpty || entry.toLowerCase().contains('no error');
  }

  // --- ending -------------------------------------------------------------

  void _release(String status, {bool problem = true}) {
    _stopSession();
    _state = DeviceConnectionState.disconnected;
    _connectionStatus = status;
    _connectionProblem = problem;
    // Without a connection none of these is known any more. The device
    // itself carries on as it was, output included.
    _setStatus(null);
    _voltage = null;
    _current = null;
    _power = null;
    _voltageSetpoint = null;
    _currentSetpoint = null;
    _notify();
  }

  /// Takes [status] as the state of the device, null meaning unknown, and
  /// remembers what the output was the last time it was known.
  void _setStatus(SystemStatus? status) {
    final seen = (status ?? _systemStatus)?.isOutputOn;
    if (seen != null) _outputWhenLastSeen = seen;
    _systemStatus = status;
  }

  void _stopSession() {
    final client = _client;
    _client = null;
    client?.onDisconnect = null;
    client?.close();
    _pollTimer?.cancel();
    _pollTimer = null;
    final wake = _pollWake;
    _pollWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}
