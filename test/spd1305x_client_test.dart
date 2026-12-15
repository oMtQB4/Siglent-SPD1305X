import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spd1305x/spd1305x_client.dart';

import 'support/fake_spd.dart';

const _fast = Duration(milliseconds: 200);

/// A connection attempt that fails with [error]. The failure exists before
/// the client gets to look at it, which must not count as unhandled.
Future<Socket> _failing(Object error) => Future<Socket>.error(error)..ignore();

Matcher _fails(ScpiErrorKind kind) =>
    throwsA(isA<ScpiException>().having((e) => e.kind, 'kind', kind));

void main() {
  late FakeSpd device;
  final clients = <SPD1305XClient>[];

  SPD1305XClient clientFor(FakeSpd device, {Duration responseTimeout = _fast}) {
    final client = SPD1305XClient(
      device.host,
      device.port,
      connectTimeout: const Duration(seconds: 2),
      responseTimeout: responseTimeout,
      writeSettleTime: Duration.zero,
    );
    clients.add(client);
    return client;
  }

  setUp(() async {
    device = await FakeSpd.start();
  });

  tearDown(() async {
    for (final client in clients) {
      client.close();
    }
    clients.clear();
    await device.stop();
  });

  group('queries', () {
    test('returns the reply line', () async {
      final client = clientFor(device);
      await client.connect();

      expect(await client.identify(), FakeSpd.identification);
      expect(await client.getVoltageSetpoint(), 5.0);
    });

    test('joins a reply that arrives in several packets', () async {
      device.chunked = true;
      final client = clientFor(device);
      await client.connect();

      expect(await client.identify(), FakeSpd.identification);
      expect(await client.getSystemVersion(), '2.1.1.9');
    });

    test('accepts CRLF line endings', () async {
      device.replies['SYSTem:VERSion?'] = '2.1.1.9\r';
      final client = clientFor(device);
      await client.connect();

      expect(await client.getSystemVersion(), '2.1.1.9');
    });

    test('gives each concurrent caller its own reply', () async {
      device
        ..voltageSetpoint = 12
        ..currentSetpoint = 2.5
        ..outputOn = true
        ..replyDelays['CH1:VOLTage?'] = const Duration(milliseconds: 40);
      final client = clientFor(device);
      await client.connect();

      final results = await Future.wait([
        client.getVoltageSetpoint(),
        client.getCurrentSetpoint(),
        client.identify(),
        client.measureVoltage(),
        client.getSystemStatus().then((s) => s.isOutputOn),
      ]);

      expect(results, [12.0, 2.5, FakeSpd.identification, 12.0, true]);
    });

    test('ignores lines nobody asked for', () async {
      final client = clientFor(device);
      await client.connect();
      await client.identify();

      await device.push('unsolicited\n');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(await client.getCurrentSetpoint(), 1.0);
    });

    test('reports an answer that is not a number', () async {
      device.replies['CH1:VOLTage?'] = 'garbage';
      final client = clientFor(device);
      await client.connect();

      await expectLater(
        client.getVoltageSetpoint(),
        _fails(ScpiErrorKind.badResponse),
      );
    });

    test('line the replies up again after one that made no sense', () async {
      // A reply too many: from here on every query would get the answer
      // to the one before it.
      final client = clientFor(device);
      await client.connect();
      device.replies['CH1:VOLTage?'] = '0x20';
      await expectLater(
        client.getVoltageSetpoint(),
        _fails(ScpiErrorKind.badResponse),
      );
      device.replies.clear();
      device.received.clear();

      expect(await client.getCurrentSetpoint(), 1.0);
      expect(device.received, ['*IDN?', 'CH1:CURRent?']);
    });

    test('skip a line that is far too long, to its very end', () async {
      device.replyDelays['CH1:VOLTage?'] = const Duration(milliseconds: 100);
      final client = clientFor(device);
      await client.connect();
      // Answered, so the device has taken the connection in by now.
      await client.identify();

      await device.push('x' * 5000);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final voltage = client.getVoltageSetpoint();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // The end of the long line arrives while a query waits for its reply.
      await device.push('7.000\n');

      expect(await voltage, 5.0);
    });
  });

  group('commands without a reply', () {
    test('complete without waiting for one', () async {
      final client = clientFor(
        device,
        responseTimeout: const Duration(seconds: 5),
      );
      await client.connect();

      final stopwatch = Stopwatch()..start();
      await client.setVoltage(3.3);
      await client.setCurrent(0.25);
      await client.setOutput(true);
      await client.setWireMode(WireMode.fourWire);

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
      expect(await client.getVoltageSetpoint(), 3.3);
      expect(device.received.take(4), [
        'CH1:VOLTage 3.300',
        'CH1:CURRent 0.250',
        'OUTP CH1,ON',
        'MODE:SET 4W',
      ]);
      expect(device.outputOn, isTrue);
      expect(device.fourWire, isTrue);
    });

    test('refuse text that would be more than one command', () async {
      final client = clientFor(device);
      await client.connect();

      await expectLater(
        client.write('OUTP CH1,OFF\nOUTP CH1,ON'),
        throwsArgumentError,
      );
    });
  });

  group('unanswered queries', () {
    test('time out', () async {
      device.unanswered.add('SYSTem:ERRor?');
      final client = clientFor(device);
      await client.connect();

      await expectLater(
        client.getSystemError(),
        _fails(ScpiErrorKind.noResponse),
      );
      expect(client.isConnected, isTrue);
    });

    test('do not hand their late reply to the next query', () async {
      device.replyDelays['CH1:VOLTage?'] = const Duration(milliseconds: 350);
      final client = clientFor(device);
      await client.connect();

      await expectLater(
        client.getVoltageSetpoint(),
        _fails(ScpiErrorKind.noResponse),
      );
      // The late "5.000" arrives while the next query is being handled.
      expect(await client.getCurrentSetpoint(), 1.0);
      expect(await client.getSystemVersion(), '2.1.1.9');
    });

    test('do not hold up a command that has no reply', () async {
      device.unanswered.add('CH1:VOLTage?');
      final client = clientFor(device);
      await client.connect();
      await expectLater(
        client.getVoltageSetpoint(),
        _fails(ScpiErrorKind.noResponse),
      );
      // From now on the device answers nothing at all: lining the replies
      // up again cannot succeed. Switching off must still go out.
      device.silent = true;
      device.received.clear();

      await client.setOutput(false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(device.received, ['OUTP CH1,OFF']);
    });

    test('end the connection when the device stays silent', () async {
      final client = clientFor(device);
      final lost = Completer<String>();
      client.onDisconnect = lost.complete;
      await client.connect();
      await client.identify();

      device.silent = true;
      await expectLater(client.identify(), _fails(ScpiErrorKind.noResponse));
      await expectLater(
        client.getVoltageSetpoint(),
        _fails(ScpiErrorKind.connectionLost),
      );

      expect(await lost.future, contains('stopped answering'));
      expect(client.isConnected, isFalse);
    });
  });

  group('connecting', () {
    test('fails when nothing listens on the port', () async {
      final port = device.port;
      await device.stop();
      final client = SPD1305XClient('127.0.0.1', port);

      await expectLater(client.connect(), _fails(ScpiErrorKind.refused));
      expect(client.isConnected, isFalse);
    });

    test('fails when the host name does not resolve', () async {
      final client = SPD1305XClient(
        'spd.invalid',
        5025,
        lookup: (host) async =>
            throw const SocketException('Failed host lookup'),
      );

      await expectLater(client.connect(), _fails(ScpiErrorKind.lookupFailed));
    });

    test('gives up on a name lookup that hangs', () async {
      final client = SPD1305XClient(
        'spd.invalid',
        5025,
        connectTimeout: _fast,
        lookup: (host) => Completer<List<InternetAddress>>().future,
      );

      await expectLater(client.connect(), _fails(ScpiErrorKind.lookupFailed));
    });

    test('gives up on a host that does not answer', () async {
      var cancelled = false;
      final client = SPD1305XClient(
        '192.0.2.1',
        5025,
        connectTimeout: _fast,
        connector: (address, port) async => ConnectionTask.fromSocket(
          Completer<Socket>().future,
          () => cancelled = true,
        ),
      );

      await expectLater(client.connect(), _fails(ScpiErrorKind.timeout));
      expect(cancelled, isTrue);
    });

    test('can be cancelled while the socket is opening', () async {
      var cancelled = false;
      final client = SPD1305XClient(
        '192.0.2.1',
        5025,
        connectTimeout: const Duration(seconds: 30),
        connector: (address, port) async => ConnectionTask.fromSocket(
          Completer<Socket>().future,
          () => cancelled = true,
        ),
      );

      final attempt = client.connect();
      final stopwatch = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      client.close();

      await expectLater(attempt, _fails(ScpiErrorKind.cancelled));
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
      expect(cancelled, isTrue);
    });

    test('can be cancelled while the name is looked up', () async {
      final client = SPD1305XClient(
        'spd.invalid',
        5025,
        connectTimeout: const Duration(seconds: 30),
        lookup: (host) => Completer<List<InternetAddress>>().future,
      );

      final attempt = client.connect();
      client.close();

      await expectLater(attempt, _fails(ScpiErrorKind.cancelled));
    });

    test('closes a socket that opens after cancelling', () async {
      final opened = Completer<Socket>();
      final client = SPD1305XClient(
        device.host,
        device.port,
        connector: (address, port) async =>
            ConnectionTask.fromSocket(opened.future, () {}),
      );

      final attempt = client.connect();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      client.close();
      await expectLater(attempt, _fails(ScpiErrorKind.cancelled));

      final socket = await Socket.connect(device.host, device.port);
      final closed = socket.drain<void>().then((_) => true);
      opened.complete(socket);

      expect(await closed.timeout(const Duration(seconds: 2)), isTrue);
      expect(client.isConnected, isFalse);
    });

    test('recognises a reset that arrives as a bare OS error', () async {
      // What dart:io delivers when the device drops a second client.
      final client = SPD1305XClient(
        '192.0.2.1',
        5025,
        connector: (address, port) async => ConnectionTask.fromSocket(
          _failing(const OSError('Connection reset by peer')),
          () {},
        ),
      );

      await expectLater(client.connect(), _fails(ScpiErrorKind.reset));
    });

    test('tries an address only once', () async {
      final address = InternetAddress('192.0.2.1');
      var attempts = 0;
      final client = SPD1305XClient(
        'spd.invalid',
        5025,
        lookup: (host) async => [address, address],
        connector: (address, port) async {
          attempts++;
          return ConnectionTask.fromSocket(
            _failing(const SocketException('Connection refused')),
            () {},
          );
        },
      );

      await expectLater(client.connect(), _fails(ScpiErrorKind.refused));
      expect(attempts, 1);
    });

    test('rejects an impossible port', () async {
      final client = SPD1305XClient('127.0.0.1', 70000);

      await expectLater(client.connect(), _fails(ScpiErrorKind.other));
    });
  });

  group('ending', () {
    test('close fails a waiting query and stays silent', () async {
      device.silent = true;
      final client = clientFor(
        device,
        responseTimeout: const Duration(seconds: 30),
      );
      var notified = false;
      client.onDisconnect = (_) => notified = true;
      await client.connect();

      final pending = client.identify();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      client.close();

      await expectLater(pending, _fails(ScpiErrorKind.cancelled));
      expect(client.isConnected, isFalse);
      expect(notified, isFalse);
      await expectLater(client.identify(), _fails(ScpiErrorKind.notConnected));
    });

    test('close frees the device for the next client', () async {
      final client = clientFor(device);
      await client.connect();
      await client.identify();
      client.close();

      // The fake notices the closed socket like the device would.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final next = clientFor(device);
      await next.connect();
      expect(await next.identify(), FakeSpd.identification);
    });

    test('reports a connection the device drops', () async {
      final client = clientFor(
        device,
        responseTimeout: const Duration(seconds: 30),
      );
      final lost = Completer<String>();
      client.onDisconnect = lost.complete;
      await client.connect();
      device.silent = true;

      final pending = client.identify();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      device.dropClients();

      await expectLater(pending, _fails(ScpiErrorKind.connectionLost));
      expect(await lost.future, isNotEmpty);
      expect(client.isConnected, isFalse);
    });

    test('reports a device that drops the connection on arrival', () async {
      device.resetOnAccept = true;
      final client = clientFor(device);

      // Depending on timing the drop shows while connecting or right after.
      try {
        await client.connect();
        await expectLater(client.identify(), throwsA(isA<ScpiException>()));
      } on ScpiException catch (e) {
        expect(e.kind, ScpiErrorKind.reset);
      }
      expect(client.isConnected, isFalse);
    });
  });

  group('socket errors', () {
    SocketException error(int code, [String text = 'Fehler']) =>
        SocketException('Verbindungsfehler', osError: OSError(text, code));

    test('are told apart by number, whatever the language', () {
      const expected = {
        'macos': {
          61: ScpiErrorKind.refused,
          54: ScpiErrorKind.reset,
          22: ScpiErrorKind.reset,
          60: ScpiErrorKind.timeout,
          65: ScpiErrorKind.unreachable,
        },
        'linux': {
          111: ScpiErrorKind.refused,
          104: ScpiErrorKind.reset,
          110: ScpiErrorKind.timeout,
          113: ScpiErrorKind.unreachable,
        },
        'android': {111: ScpiErrorKind.refused, 104: ScpiErrorKind.reset},
        'windows': {
          10061: ScpiErrorKind.refused,
          10054: ScpiErrorKind.reset,
          10060: ScpiErrorKind.timeout,
          10065: ScpiErrorKind.unreachable,
        },
      };
      expected.forEach((os, codes) {
        codes.forEach((code, kind) {
          expect(
            classifySocketError(error(code), operatingSystem: os),
            kind,
            reason: '$os $code',
          );
        });
      });
    });

    test('do not mistake one platform\'s numbers for another\'s', () {
      // 61 is "connection refused" on macOS but "no data" on Linux.
      expect(
        classifySocketError(error(61), operatingSystem: 'linux'),
        ScpiErrorKind.other,
      );
    });

    test('are also understood as a bare OS error', () {
      expect(
        classifySocketError(const OSError('x', 54), operatingSystem: 'macos'),
        ScpiErrorKind.reset,
      );
    });

    test('fall back to the text for unknown numbers', () {
      expect(
        classifySocketError(
          error(9999, 'Connection refused'),
          operatingSystem: 'linux',
        ),
        ScpiErrorKind.refused,
      );
      expect(
        classifySocketError(
          const SocketException('Connection reset by peer'),
          operatingSystem: 'windows',
        ),
        ScpiErrorKind.reset,
      );
      expect(
        classifySocketError(error(9999), operatingSystem: 'macos'),
        ScpiErrorKind.other,
      );
    });
  });

  group('SystemStatus', () {
    test('decodes the documented example', () {
      final status = SystemStatus.tryParse('0x0224')!;

      expect(status.isCCMode, isFalse);
      expect(status.isOutputOn, isFalse);
      expect(status.is4WMode, isTrue);
      expect(status.isTimerOn, isFalse);
      expect(status.isWaveformDisplay, isFalse);
      expect(status.wireMode, WireMode.fourWire);
    });

    test('decodes every flag', () {
      final status = SystemStatus.tryParse('0151')!;

      expect(status.isCCMode, isTrue);
      expect(status.isOutputOn, isTrue);
      expect(status.is4WMode, isFalse);
      expect(status.isTimerOn, isTrue);
      expect(status.isWaveformDisplay, isTrue);
      expect(status.wireMode, WireMode.twoWire);
    });

    test('decodes a word without leading zeros, as the device sends it', () {
      final off = SystemStatus.tryParse('0x20')!;
      expect(off.isOutputOn, isFalse);
      expect(off.wireMode, WireMode.fourWire);

      final on = SystemStatus.tryParse('0x31')!;
      expect(on.isOutputOn, isTrue);
      expect(on.isCCMode, isTrue);
      expect(SystemStatus.tryParse('0x0')!.isOutputOn, isFalse);
    });

    test('rejects text that is not a status word', () {
      expect(SystemStatus.tryParse(''), isNull);
      expect(SystemStatus.tryParse('0  No Error'), isNull);
    });
  });
}
