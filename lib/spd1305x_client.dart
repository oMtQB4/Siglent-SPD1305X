import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';

/// Why a connection attempt or a command failed.
enum ScpiErrorKind {
  /// [SPD1305XClient.close] was called while the operation was running.
  cancelled,

  /// The host name could not be resolved.
  lookupFailed,

  /// The host answered, but nothing listens on the port.
  refused,

  /// The device dropped the connection. The SPD1000X series does this to
  /// every client but the first one.
  reset,

  /// There is no route to the host.
  unreachable,

  /// The host did not answer the connection attempt in time.
  timeout,

  /// The connection is open, but a query was not answered in time.
  noResponse,

  /// The device answered with something that could not be understood.
  badResponse,

  /// An established connection broke.
  connectionLost,

  /// A command was issued without an open connection.
  notConnected,

  /// Anything else the operating system reported.
  other,
}

class ScpiException implements Exception {
  const ScpiException(this.kind, this.message);

  final ScpiErrorKind kind;
  final String message;

  @override
  String toString() => message;
}

typedef HostLookup = Future<List<InternetAddress>> Function(String host);
typedef SocketConnector = Future<ConnectionTask<Socket>> Function(
  InternetAddress address,
  int port,
);

enum WireMode {
  twoWire('2W'),
  fourWire('4W');

  const WireMode(this.label);

  /// The spelling the device uses, which is also what the UI shows.
  final String label;
}

/// SCPI client for the Siglent SPD1305X over a raw TCP socket.
///
/// A client is used for one connection: [connect], any number of commands,
/// then [close]. Commands are executed strictly one after the other, so
/// callers may issue them concurrently without replies getting mixed up.
class SPD1305XClient {
  SPD1305XClient(
    this.host,
    this.port, {
    this.connectTimeout = const Duration(seconds: 5),
    this.responseTimeout = const Duration(seconds: 3),
    this.writeSettleTime = const Duration(milliseconds: 50),
    HostLookup? lookup,
    SocketConnector? connector,
  }) : _lookup = lookup ?? lookupPreferringIPv4,
       _connector = connector ?? Socket.startConnect;

  static const int defaultPort = 5025;
  static const double maxVoltage = 30.0;
  static const double maxCurrent = 5.0;
  static const String _channel = 'CH1';
  static const int _maxLineLength = 4096;

  final String host;
  final int port;

  /// Upper bound for resolving the host name and opening the socket.
  final Duration connectTimeout;

  /// How long a query may stay unanswered.
  final Duration responseTimeout;

  /// Pause after a command that has no reply, so the device can apply it
  /// before the next command arrives.
  final Duration writeSettleTime;

  final HostLookup _lookup;
  final SocketConnector _connector;

  /// Called once when an established connection breaks. Not called for
  /// [close].
  void Function(String reason)? onDisconnect;

  Socket? _socket;
  StreamSubscription<Uint8List>? _subscription;
  bool _connecting = false;
  bool _closed = false;
  final Set<void Function(ScpiException)> _aborts = {};
  Future<void> _queue = Future<void>.value();
  _PendingReply? _pending;
  String _received = '';
  bool _needsResync = false;
  bool _skippingLine = false;

  bool get isConnected => _socket != null;

  /// Opens the connection. Fails with a [ScpiException] that says why;
  /// calling [close] meanwhile ends the attempt at once with
  /// [ScpiErrorKind.cancelled].
  Future<void> connect() async {
    if (_closed) throw _cancelled;
    if (_connecting || _socket != null) {
      throw StateError('connect() may only be called once');
    }
    if (port < 1 || port > 65535) {
      throw ScpiException(ScpiErrorKind.other, 'Invalid port $port');
    }

    _connecting = true;
    final elapsed = Stopwatch()..start();
    Duration remaining() {
      final left = connectTimeout - elapsed.elapsed;
      return left.isNegative ? Duration.zero : left;
    }

    try {
      final addresses = await _resolve(remaining());
      ScpiException? lastError;
      for (final address in addresses) {
        try {
          final socket = await _open(address, remaining);
          if (_closed) {
            socket.destroy();
            throw _cancelled;
          }
          _attach(socket);
          return;
        } on ScpiException catch (e) {
          if (e.kind == ScpiErrorKind.cancelled) rethrow;
          lastError = e;
        }
      }
      throw lastError ?? _connectTimedOut();
    } finally {
      _connecting = false;
    }
  }

  /// Closes the connection, or abandons a connection attempt in progress.
  /// Commands still waiting fail with [ScpiErrorKind.cancelled].
  void close() {
    if (_closed) return;
    _closed = true;
    for (final abort in _aborts.toList()) {
      abort(_cancelled);
    }
    _teardown(_cancelled);
  }

  /// Sends a command that has no reply.
  ///
  /// It goes out as soon as the commands before it are done, even while the
  /// replies are out of step: nothing is read here, and switching the output
  /// off must not wait for a resync that may never succeed.
  Future<void> write(String command) {
    return _enqueue(() async {
      _send(command);
      if (writeSettleTime > Duration.zero) {
        await Future<void>.delayed(writeSettleTime);
      }
    });
  }

  /// Sends a query and returns the reply line.
  Future<String> query(String command) {
    return _enqueue(() async {
      await _resyncIfNeeded();
      _send(command);
      try {
        return await _nextLine(command);
      } on ScpiException catch (e) {
        if (e.kind == ScpiErrorKind.noResponse) _needsResync = true;
        rethrow;
      }
    });
  }

  Future<String> identify() => query('*IDN?');

  Future<String> getSystemVersion() => query('SYSTem:VERSion?');

  /// The oldest entry of the device's error queue.
  Future<String> getSystemError() => query('SYSTem:ERRor?');

  Future<SystemStatus> getSystemStatus() async {
    final reply = await query('SYSTem:STATus?');
    final status = SystemStatus.tryParse(reply);
    if (status == null) throw _badReply('SYSTem:STATus?', reply);
    return status;
  }

  Future<double> measureVoltage() => _queryNumber('MEASure:VOLTage? $_channel');

  Future<double> measureCurrent() => _queryNumber('MEASure:CURRent? $_channel');

  Future<double> measurePower() => _queryNumber('MEASure:POWEr? $_channel');

  Future<double> getVoltageSetpoint() => _queryNumber('$_channel:VOLTage?');

  Future<double> getCurrentSetpoint() => _queryNumber('$_channel:CURRent?');

  Future<void> setVoltage(double volts) =>
      write('$_channel:VOLTage ${volts.toStringAsFixed(3)}');

  Future<void> setCurrent(double amps) =>
      write('$_channel:CURRent ${amps.toStringAsFixed(3)}');

  Future<void> setOutput(bool enabled) =>
      write('OUTP $_channel,${enabled ? 'ON' : 'OFF'}');

  /// The device has no query for the wire mode; read it from
  /// [getSystemStatus].
  Future<void> setWireMode(WireMode mode) => write('MODE:SET ${mode.label}');

  Future<double> _queryNumber(String command) async {
    final reply = await query(command);
    final value = double.tryParse(reply);
    if (value == null || !value.isFinite) throw _badReply(command, reply);
    return value;
  }

  // --- connecting ---------------------------------------------------------

  Future<List<InternetAddress>> _resolve(Duration timeout) async {
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return [literal];

    final List<InternetAddress> found;
    try {
      found = await _guard(
        _lookup(host),
        timeout,
        onTimeout: () => ScpiException(
          ScpiErrorKind.lookupFailed,
          'Looking up "$host" took too long',
        ),
      );
    } on ScpiException {
      rethrow;
    } catch (_) {
      throw ScpiException(ScpiErrorKind.lookupFailed, 'Host "$host" not found');
    }
    if (found.isEmpty) {
      throw ScpiException(ScpiErrorKind.lookupFailed, 'Host "$host" not found');
    }
    // The device only speaks IPv4, so try those addresses first. A set,
    // because resolvers like to list the same address more than once.
    bool isV4(InternetAddress a) => a.type == InternetAddressType.IPv4;
    return {...found.where(isV4), ...found.where((a) => !isV4(a))}.toList();
  }

  Future<Socket> _open(
    InternetAddress address,
    Duration Function() remaining,
  ) async {
    ConnectionTask<Socket>? task;
    try {
      final started = task = await _guard<ConnectionTask<Socket>>(
        _connector(address, port),
        remaining(),
        onTimeout: _connectTimedOut,
        onLate: _discard,
      );
      return await _guard(
        started.socket,
        remaining(),
        onTimeout: _connectTimedOut,
        onLate: (socket) => socket.destroy(),
      );
    } on ScpiException {
      if (task != null) _discard(task);
      rethrow;
    } catch (e) {
      throw _classify(e);
    }
  }

  static void _discard(ConnectionTask<Socket> task) {
    task.socket.then((socket) => socket.destroy(), onError: (_) {});
    task.cancel();
  }

  /// Waits for [future], but gives up after [timeout] or when [close] is
  /// called. A result that arrives after giving up goes to [onLate], so
  /// nothing the abandoned operation opened is leaked.
  Future<T> _guard<T>(
    Future<T> future,
    Duration timeout, {
    required ScpiException Function() onTimeout,
    void Function(T value)? onLate,
  }) {
    final completer = Completer<T>();
    late final Timer timer;
    late final void Function(ScpiException) abort;

    void settle() {
      timer.cancel();
      _aborts.remove(abort);
    }

    abort = (error) {
      if (completer.isCompleted) return;
      settle();
      completer.completeError(error);
    };
    _aborts.add(abort);
    timer = Timer(timeout, () => abort(onTimeout()));

    future.then(
      (value) {
        if (completer.isCompleted) {
          onLate?.call(value);
        } else {
          settle();
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (completer.isCompleted) return;
        settle();
        completer.completeError(error, stackTrace);
      },
    );
    return completer.future;
  }

  void _attach(Socket socket) {
    _socket = socket;
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {
      // Only an optimisation.
    }
    _subscription = socket.listen(
      _onData,
      onError: (Object error) => _connectionLost(_describe(error)),
      onDone: () => _connectionLost('Connection closed by the device'),
      cancelOnError: true,
    );
    // Failed writes surface here rather than on the stream.
    socket.done.then(
      (_) {},
      onError: (Object error) => _connectionLost(_describe(error)),
    );
    developer.log('Connected to $host:$port', name: 'spd1305x');
  }

  // --- talking ------------------------------------------------------------

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _queue.then((_) {
      if (_socket == null) throw _notConnected;
      return operation();
    });
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  void _send(String command) {
    final socket = _socket;
    if (socket == null) throw _notConnected;
    if (command.contains('\n') || command.contains('\r')) {
      throw ArgumentError.value(command, 'command', 'must be a single line');
    }
    try {
      socket.write('$command\n');
    } catch (e) {
      final reason = _describe(e);
      _connectionLost(reason);
      throw ScpiException(ScpiErrorKind.connectionLost, reason);
    }
  }

  Future<String> _nextLine(String command, {bool Function(String)? accept}) {
    final completer = Completer<String>();
    final timer = Timer(responseTimeout, () {
      if (!identical(_pending?.completer, completer)) return;
      _pending = null;
      completer.completeError(
        ScpiException(
          ScpiErrorKind.noResponse,
          'No answer to "$command" within ${_format(responseTimeout)}',
        ),
      );
    });
    _pending = _PendingReply(completer, timer, accept);
    return completer.future;
  }

  /// After an unanswered query its reply may still arrive and would be
  /// taken for the answer to the next query. Replies carry no tag, so ask
  /// for the identification, which no other reply resembles, and drop
  /// everything that arrives before it.
  Future<void> _resyncIfNeeded() async {
    if (!_needsResync) return;
    _send('*IDN?');
    try {
      await _nextLine('*IDN?', accept: _looksLikeIdentification);
      _needsResync = false;
    } on ScpiException catch (e) {
      if (e.kind != ScpiErrorKind.noResponse) rethrow;
      const reason = 'The device stopped answering';
      _connectionLost(reason);
      throw const ScpiException(ScpiErrorKind.connectionLost, reason);
    }
  }

  static bool _looksLikeIdentification(String line) =>
      ','.allMatches(line).length >= 3;

  void _onData(Uint8List data) {
    // latin1 maps every byte, so a stray byte can never throw here.
    _received += latin1.decode(data);
    var newline = _received.indexOf('\n');
    while (newline >= 0) {
      final line = _received.substring(0, newline).trim();
      _received = _received.substring(newline + 1);
      if (_skippingLine) {
        _skippingLine = false;
      } else if (line.isNotEmpty) {
        _onLine(line);
      }
      newline = _received.indexOf('\n');
    }
    if (_received.length > _maxLineLength) {
      // Not a reply of this device. Its end, when it comes, is no reply
      // either.
      _received = '';
      _skippingLine = true;
    }
  }

  void _onLine(String line) {
    final pending = _pending;
    if (pending == null || !(pending.accept?.call(line) ?? true)) {
      developer.log('Dropped unexpected reply "$line"', name: 'spd1305x');
      return;
    }
    _pending = null;
    pending.timer.cancel();
    pending.completer.complete(line);
  }

  // --- ending -------------------------------------------------------------

  void _connectionLost(String reason) {
    if (_socket == null) return;
    _closed = true;
    _teardown(ScpiException(ScpiErrorKind.connectionLost, reason));
    developer.log('Connection lost: $reason', name: 'spd1305x');
    onDisconnect?.call(reason);
  }

  void _teardown(ScpiException error) {
    final socket = _socket;
    _socket = null;
    _subscription?.cancel();
    _subscription = null;
    // destroy() rather than close(): close() only shuts down our sending
    // side, and the device accepts no new client until the old connection
    // is gone completely.
    socket?.destroy();
    _received = '';
    _skippingLine = false;
    final pending = _pending;
    _pending = null;
    if (pending != null) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(error);
      }
    }
  }

  // --- errors -------------------------------------------------------------

  static const _cancelled = ScpiException(
    ScpiErrorKind.cancelled,
    'Connection closed',
  );

  static const _notConnected = ScpiException(
    ScpiErrorKind.notConnected,
    'Not connected to the device',
  );

  ScpiException _connectTimedOut() => ScpiException(
    ScpiErrorKind.timeout,
    'No answer from $host:$port within ${_format(connectTimeout)}',
  );

  /// A reply that cannot belong to [command]. Most likely the replies are
  /// out of step, so line them up again before the next query.
  ScpiException _badReply(String command, String reply) {
    _needsResync = true;
    return ScpiException(
      ScpiErrorKind.badResponse,
      'Unexpected answer to "$command": "$reply"',
    );
  }

  ScpiException _classify(Object e) {
    final target = '$host:$port';
    switch (classifySocketError(e)) {
      case ScpiErrorKind.refused:
        return ScpiException(
          ScpiErrorKind.refused,
          'Connection refused by $target',
        );
      case ScpiErrorKind.reset:
        return ScpiException(
          ScpiErrorKind.reset,
          'Connection dropped by $target',
        );
      case ScpiErrorKind.timeout:
        return _connectTimedOut();
      case ScpiErrorKind.unreachable:
        return ScpiException(ScpiErrorKind.unreachable, 'No route to $target');
      default:
        return ScpiException(ScpiErrorKind.other, _describe(e));
    }
  }

  static String _describe(Object error) {
    if (error is SocketException) {
      return error.osError?.message ?? error.message;
    }
    if (error is OSError) return error.message;
    return '$error';
  }

  static String _format(Duration duration) {
    final seconds = duration.inMilliseconds / 1000;
    return '${seconds.toStringAsFixed(seconds < 1 ? 1 : 0)} s';
  }
}

/// Resolves [host] to its IPv4 addresses, and only if it has none to
/// whatever else it resolves to.
///
/// The device is IPv4 only, and asking for both families makes mDNS names
/// (`spd1305x.local`) wait seconds for an IPv6 answer that never comes.
Future<List<InternetAddress>> lookupPreferringIPv4(String host) async {
  try {
    final found = await InternetAddress.lookup(
      host,
      type: InternetAddressType.IPv4,
    );
    if (found.isNotEmpty) return found;
  } on SocketException {
    // Try without the restriction.
  }
  return InternetAddress.lookup(host);
}

/// Says what kind of failure the operating system reported for a connection
/// attempt: [ScpiErrorKind.refused], [ScpiErrorKind.reset],
/// [ScpiErrorKind.timeout], [ScpiErrorKind.unreachable] or
/// [ScpiErrorKind.other].
///
/// Goes by the error number, since the text comes in the system's language;
/// the text only decides where the number is missing or unknown.
ScpiErrorKind classifySocketError(Object error, {String? operatingSystem}) {
  // dart:io reports most failures as a SocketException, but a connection
  // that is reset while being set up arrives as a bare OSError.
  final (String message, OSError? osError) = switch (error) {
    SocketException() => (error.message, error.osError),
    OSError() => ('', error),
    _ => ('$error', null),
  };
  final os = operatingSystem ?? Platform.operatingSystem;
  final codes = switch (os) {
    'macos' || 'ios' => _darwinErrors,
    'windows' => _windowsErrors,
    _ => _linuxErrors,
  };
  final byCode = codes[osError?.errorCode];
  if (byCode != null) return byCode;

  final text = '$message ${osError?.message ?? ''}'.toLowerCase();
  if (text.contains('refused')) return ScpiErrorKind.refused;
  if (text.contains('reset') || text.contains('aborted')) {
    return ScpiErrorKind.reset;
  }
  if (text.contains('timed out')) return ScpiErrorKind.timeout;
  if (text.contains('unreachable') ||
      text.contains('no route') ||
      text.contains('network is down')) {
    return ScpiErrorKind.unreachable;
  }
  return ScpiErrorKind.other;
}

// errno values of <sys/errno.h> on macOS and iOS.
const _darwinErrors = {
  // EINVAL: what connect() reports there when the peer resets the
  // connection while it is being set up.
  22: ScpiErrorKind.reset,
  50: ScpiErrorKind.unreachable, // ENETDOWN
  51: ScpiErrorKind.unreachable, // ENETUNREACH
  53: ScpiErrorKind.reset, // ECONNABORTED
  54: ScpiErrorKind.reset, // ECONNRESET
  60: ScpiErrorKind.timeout, // ETIMEDOUT
  61: ScpiErrorKind.refused, // ECONNREFUSED
  64: ScpiErrorKind.unreachable, // EHOSTDOWN
  65: ScpiErrorKind.unreachable, // EHOSTUNREACH
};

// errno values of Linux, which Android shares.
const _linuxErrors = {
  100: ScpiErrorKind.unreachable, // ENETDOWN
  101: ScpiErrorKind.unreachable, // ENETUNREACH
  103: ScpiErrorKind.reset, // ECONNABORTED
  104: ScpiErrorKind.reset, // ECONNRESET
  110: ScpiErrorKind.timeout, // ETIMEDOUT
  111: ScpiErrorKind.refused, // ECONNREFUSED
  112: ScpiErrorKind.unreachable, // EHOSTDOWN
  113: ScpiErrorKind.unreachable, // EHOSTUNREACH
};

// Winsock error codes.
const _windowsErrors = {
  10050: ScpiErrorKind.unreachable, // WSAENETDOWN
  10051: ScpiErrorKind.unreachable, // WSAENETUNREACH
  10053: ScpiErrorKind.reset, // WSAECONNABORTED
  10054: ScpiErrorKind.reset, // WSAECONNRESET
  10060: ScpiErrorKind.timeout, // WSAETIMEDOUT
  10061: ScpiErrorKind.refused, // WSAECONNREFUSED
  10064: ScpiErrorKind.unreachable, // WSAEHOSTDOWN
  10065: ScpiErrorKind.unreachable, // WSAEHOSTUNREACH
};

class _PendingReply {
  _PendingReply(this.completer, this.timer, this.accept);

  final Completer<String> completer;
  final Timer timer;
  final bool Function(String line)? accept;
}

/// Decoded reply of `SYSTem:STATus?`.
class SystemStatus {
  const SystemStatus({
    required this.isCCMode,
    required this.isOutputOn,
    required this.is4WMode,
    required this.isTimerOn,
    required this.isWaveformDisplay,
  });

  /// Parses the hexadecimal status word, e.g. `0x0224`. Returns null if
  /// [reply] is not one.
  static SystemStatus? tryParse(String reply) {
    var hex = reply.trim().toLowerCase();
    if (hex.startsWith('0x')) hex = hex.substring(2);
    final value = int.tryParse(hex, radix: 16);
    if (value == null) return null;

    return SystemStatus(
      isCCMode: value & (1 << 0) != 0,
      isOutputOn: value & (1 << 4) != 0,
      is4WMode: value & (1 << 5) != 0,
      isTimerOn: value & (1 << 6) != 0,
      isWaveformDisplay: value & (1 << 8) != 0,
    );
  }

  final bool isCCMode;
  final bool isOutputOn;
  final bool is4WMode;
  final bool isTimerOn;
  final bool isWaveformDisplay;

  WireMode get wireMode => is4WMode ? WireMode.fourWire : WireMode.twoWire;

  String get modeString => isCCMode ? 'CC' : 'CV';
  String get outputString => isOutputOn ? 'ON' : 'OFF';
  String get wireString => wireMode.label;
  String get timerString => isTimerOn ? 'ON' : 'OFF';
  String get displayString => isWaveformDisplay ? 'Waveform' : 'Digital';
}
