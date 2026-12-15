import 'package:flutter_test/flutter_test.dart';
import 'package:spd1305x/connection_tester.dart';
import 'package:spd1305x/spd1305x_client.dart';

import 'support/fake_spd.dart';

void main() {
  late FakeSpd device;

  ConnectionTest testOf(FakeSpd device) => startConnectionTest(
    device.host,
    device.port,
    connectTimeout: const Duration(seconds: 2),
    responseTimeout: const Duration(milliseconds: 200),
  );

  setUp(() async {
    device = await FakeSpd.start();
  });

  tearDown(() => device.stop());

  test('succeeds with the device identification', () async {
    final result = (await testOf(device).result)!;

    expect(result.success, isTrue);
    expect(result.deviceInfo, FakeSpd.identification);
    expect(result.message, 'Connected to ${device.host}:${device.port}');
    expect(device.received, ['*IDN?']);
  });

  test('succeeds when the answer arrives in pieces', () async {
    device.chunked = true;

    final result = (await testOf(device).result)!;

    expect(result.success, isTrue);
    expect(result.deviceInfo, FakeSpd.identification);
  });

  test('leaves the device free for the next connection', () async {
    await testOf(device).result;
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final result = (await testOf(device).result)!;

    expect(result.success, isTrue);
    expect(device.connectionCount, 2);
  });

  test('fails when nothing listens on the port', () async {
    final test = testOf(device);
    await test.result;
    await device.stop();

    final result = (await testOf(device).result)!;

    expect(result.success, isFalse);
    expect(result.message, contains('refused'));
    expect(result.hint, isNotNull);
  });

  test('fails when the port is open but nothing answers', () async {
    device.silent = true;
    final stopwatch = Stopwatch()..start();

    final result = (await testOf(device).result)!;

    expect(result.success, isFalse);
    expect(result.message, contains('No answer to "*IDN?"'));
    expect(result.hint, contains('does not answer like'));
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('explains a device that is in use', () async {
    device.resetOnAccept = true;

    final result = (await testOf(device).result)!;

    expect(result.success, isFalse);
    expect(result.hint, contains('one client at a time'));
  });

  test('ends at once when cancelled', () async {
    device.silent = true;
    final test = startConnectionTest(
      device.host,
      device.port,
      responseTimeout: const Duration(seconds: 30),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final stopwatch = Stopwatch()..start();

    test.cancel();

    expect(await test.result, isNull);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('can be cancelled before it has started', () async {
    final test = testOf(device);

    test.cancel();

    expect(await test.result, isNull);
  });

  group('hints', () {
    String? hintFor(ScpiErrorKind kind, {int port = 5025}) =>
        connectionHint(ScpiException(kind, 'failed'), port: port);

    test('point at the usual port when another one is refused', () {
      expect(hintFor(ScpiErrorKind.refused, port: 8080), contains('5025'));
      expect(hintFor(ScpiErrorKind.refused), isNot(contains('5025')));
    });

    test('cover every way a connection fails', () {
      for (final kind in [
        ScpiErrorKind.lookupFailed,
        ScpiErrorKind.refused,
        ScpiErrorKind.reset,
        ScpiErrorKind.timeout,
        ScpiErrorKind.unreachable,
        ScpiErrorKind.noResponse,
      ]) {
        expect(hintFor(kind), isNotNull, reason: '$kind');
      }
    });
  });
}
