import 'dart:async';

import 'spd1305x_client.dart';

class ConnectionTestResult {
  const ConnectionTestResult({
    required this.success,
    required this.message,
    this.deviceInfo,
    this.hint,
  });

  final bool success;
  final String message;

  /// The device's answer to `*IDN?`.
  final String? deviceInfo;

  /// What to check, if the test failed.
  final String? hint;
}

/// A connection test in progress.
abstract interface class ConnectionTest {
  /// Completes with the outcome, or with null if the test was cancelled.
  Future<ConnectionTestResult?> get result;

  /// Abandons the test. [result] completes right away.
  void cancel();
}

typedef ConnectionTestStarter = ConnectionTest Function(String host, int port);

/// Connects to [host], asks the device to identify itself and disconnects.
///
/// The test takes at most [connectTimeout] plus [responseTimeout].
ConnectionTest startConnectionTest(
  String host,
  int port, {
  Duration connectTimeout = const Duration(seconds: 5),
  Duration responseTimeout = const Duration(seconds: 3),
}) {
  return _ClientConnectionTest(
    SPD1305XClient(
      host,
      port,
      connectTimeout: connectTimeout,
      responseTimeout: responseTimeout,
    ),
  );
}

class _ClientConnectionTest implements ConnectionTest {
  _ClientConnectionTest(this._client) {
    result = _run();
  }

  final SPD1305XClient _client;

  @override
  late final Future<ConnectionTestResult?> result;

  @override
  void cancel() => _client.close();

  Future<ConnectionTestResult?> _run() async {
    final target = '${_client.host}:${_client.port}';
    var connected = false;
    try {
      await _client.connect();
      connected = true;
      final identification = await _client.identify();
      return ConnectionTestResult(
        success: true,
        message: 'Connected to $target',
        deviceInfo: identification,
      );
    } on ScpiException catch (e) {
      if (e.kind == ScpiErrorKind.cancelled) return null;
      return ConnectionTestResult(
        success: false,
        message: connectionFailureMessage(
          e,
          host: _client.host,
          port: _client.port,
          connected: connected,
        ),
        hint: connectionHint(e, port: _client.port, connected: connected),
      );
    } catch (e) {
      return ConnectionTestResult(success: false, message: '$e');
    } finally {
      _client.close();
    }
  }
}

/// What to tell the user about a connection that could not be set up.
/// [connected] says whether the socket was open when the failure happened.
String connectionFailureMessage(
  ScpiException error, {
  required String host,
  required int port,
  bool connected = false,
}) {
  if (connected && error.kind == ScpiErrorKind.connectionLost) {
    // The bare reason ("Broken pipe") says little without what it was about.
    return 'Connection dropped by $host:$port (${error.message})';
  }
  return error.message;
}

/// Advice for the user on a failed connection. [connected] says whether
/// the socket was open when the failure happened.
String? connectionHint(
  ScpiException error, {
  required int port,
  bool connected = false,
}) {
  const inUse =
      'The device serves one client at a time. Close any other program '
      'that is connected to it.';
  switch (error.kind) {
    case ScpiErrorKind.lookupFailed:
      return 'Check the spelling of the host name, or enter the IP address '
          'shown in the device\'s LAN settings.';
    case ScpiErrorKind.refused:
      return port == SPD1305XClient.defaultPort
          ? 'The host is reachable but does not accept SCPI connections. '
                'Check that the address belongs to the power supply.'
          : 'The host is reachable but nothing listens on port $port. '
                'The SPD1305X uses port ${SPD1305XClient.defaultPort}.';
    case ScpiErrorKind.reset:
      return inUse;
    case ScpiErrorKind.connectionLost:
      return connected ? inUse : null;
    case ScpiErrorKind.timeout:
      return 'Check that the device is switched on, connected to the '
          'network and that the address is correct.';
    case ScpiErrorKind.unreachable:
      return 'Check that this computer is in the same network as the device.';
    case ScpiErrorKind.noResponse:
    case ScpiErrorKind.badResponse:
      return 'Something accepted the connection but does not answer like '
          'an SPD1305X. Check address and port.';
    case ScpiErrorKind.cancelled:
    case ScpiErrorKind.notConnected:
    case ScpiErrorKind.other:
      return null;
  }
}
