import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A stand-in for the power supply: a loopback TCP server that speaks the
/// part of the SPD1000X command set the app uses. Like the real device,
/// commands without a `?` are not answered.
class FakeSpd {
  FakeSpd._(this._server);

  static Future<FakeSpd> start() async {
    final fake = FakeSpd._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    fake._server.listen(fake._onClient);
    return fake;
  }

  static const identification =
      'Siglent Technologies,SPD1305X,SPD13DCQ000001,2.1.1.9,V1.0';

  final ServerSocket _server;
  final List<Socket> _clients = [];
  final Map<Socket, Future<void>> _replyQueues = {};

  /// Every command received, in order.
  final List<String> received = [];

  double voltageSetpoint = 5;
  double currentSetpoint = 1;
  bool outputOn = false;
  bool fourWire = false;
  bool constantCurrent = false;
  double loadOhms = 10;
  List<String> errors = [];

  /// Drop new connections right after accepting them, as the device does
  /// while another client is connected.
  bool resetOnAccept = false;

  /// Accept commands but never answer.
  bool silent = false;

  /// Send every reply in two TCP packets.
  bool chunked = false;

  /// Commands that are read but ignored, as if the device rejected them.
  final Set<String> ignored = {};

  /// Queries that get no answer.
  final Set<String> unanswered = {};

  /// Delay before the answer to a query, by command.
  final Map<String, Duration> replyDelays = {};

  /// Override the answer to a query, by command.
  final Map<String, String> replies = {};

  int get port => _server.port;
  String get host => InternetAddress.loopbackIPv4.address;
  int get connectionCount => _connections;
  int _connections = 0;

  int get statusWord =>
      (constantCurrent ? 1 : 0) |
      (outputOn ? 1 << 4 : 0) |
      (fourWire ? 1 << 5 : 0) |
      0x0200;

  void _onClient(Socket client) {
    _connections++;
    if (resetOnAccept) {
      client.destroy();
      return;
    }
    _clients.add(client);
    var buffer = '';
    client.listen(
      (data) {
        buffer += latin1.decode(data);
        var newline = buffer.indexOf('\n');
        while (newline >= 0) {
          final command = buffer.substring(0, newline).trim();
          buffer = buffer.substring(newline + 1);
          if (command.isNotEmpty) _onCommand(client, command);
          newline = buffer.indexOf('\n');
        }
      },
      onError: (_) {},
      onDone: () {
        _clients.remove(client);
        _replyQueues.remove(client);
        client.destroy();
      },
    );
  }

  void _onCommand(Socket client, String command) {
    received.add(command);
    if (silent || ignored.contains(command) || unanswered.contains(command)) {
      return;
    }
    final reply = replies[command] ?? _execute(command);
    if (reply == null) return;
    // Like the device, answer strictly in the order of the queries: a slow
    // answer holds back the ones after it.
    final delay = replyDelays[command];
    _replyQueues[client] = (_replyQueues[client] ?? Future<void>.value()).then((
      _,
    ) async {
      if (delay != null) await Future<void>.delayed(delay);
      await _reply(client, reply);
    });
  }

  String? _execute(String command) {
    final measuredVolts = outputOn ? voltageSetpoint : 0.0;
    final measuredAmps = measuredVolts / loadOhms;
    switch (command) {
      case '*IDN?':
        return identification;
      case 'SYSTem:VERSion?':
        return '2.1.1.9';
      case 'SYSTem:STATus?':
        // Like the device: no leading zeros, as in `0x20`.
        return '0x${statusWord.toRadixString(16)}';
      case 'SYSTem:ERRor?':
        return errors.isEmpty ? '0  No Error' : errors.removeAt(0);
      case 'MEASure:VOLTage? CH1':
        return measuredVolts.toStringAsFixed(3);
      case 'MEASure:CURRent? CH1':
        return measuredAmps.toStringAsFixed(3);
      case 'MEASure:POWEr? CH1':
        return (measuredVolts * measuredAmps).toStringAsFixed(3);
      case 'CH1:VOLTage?':
        return voltageSetpoint.toStringAsFixed(3);
      case 'CH1:CURRent?':
        return currentSetpoint.toStringAsFixed(3);
      case 'OUTP CH1,ON':
        outputOn = true;
      case 'OUTP CH1,OFF':
        outputOn = false;
      case 'MODE:SET 2W':
        fourWire = false;
      case 'MODE:SET 4W':
        fourWire = true;
      default:
        final set = RegExp(r'^CH1:(VOLTage|CURRent) (\S+)$')
            .firstMatch(command);
        final value = set == null ? null : double.tryParse(set.group(2)!);
        if (value == null) {
          errors.add('1  Command error');
        } else if (set!.group(1) == 'VOLTage') {
          voltageSetpoint = value;
        } else {
          currentSetpoint = value;
        }
    }
    return null;
  }

  Future<void> _reply(Socket client, String reply) async {
    if (!_clients.contains(client)) return;
    try {
      if (chunked) {
        final half = reply.length ~/ 2;
        client.write(reply.substring(0, half));
        await client.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (!_clients.contains(client)) return;
        client.write('${reply.substring(half)}\n');
      } else {
        client.write('$reply\n');
      }
      await client.flush();
    } catch (_) {
      // The client went away.
    }
  }

  /// Sends raw text to every connected client.
  Future<void> push(String text) async {
    for (final client in _clients.toList()) {
      client.write(text);
      await client.flush();
    }
  }

  /// Drops every client, as when the device is switched off.
  void dropClients() {
    for (final client in _clients.toList()) {
      client.destroy();
    }
    _clients.clear();
  }

  Future<void> stop() async {
    dropClients();
    await _server.close();
  }
}
