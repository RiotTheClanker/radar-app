/// Real-time lightning strikes from the Blitzortung.org community network.
///
/// Protocol: connect to wss://ws{1,7,8}.blitzortung.org, send `{"a": 111}`,
/// and receive LZW-compressed JSON objects, one strike per message.
/// Community network, free for non-commercial use — we credit them in the UI.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

class Strike {
  final DateTime time;
  final LatLng pos;
  Strike(this.time, this.pos);
}

/// Blitzortung's custom LZW variant (ported from their web client).
String _lzwDecode(String b) {
  final dict = <int, String>{};
  final data = b.split('');
  var currChar = data[0];
  var oldPhrase = currChar;
  final out = StringBuffer(currChar);
  var code = 256;
  for (var i = 1; i < data.length; i++) {
    final currCode = data[i].codeUnitAt(0);
    String phrase;
    if (currCode < 256) {
      phrase = data[i];
    } else {
      phrase = dict[currCode] ?? (oldPhrase + currChar);
    }
    out.write(phrase);
    currChar = phrase[0];
    dict[code] = oldPhrase + currChar;
    code++;
    oldPhrase = phrase;
  }
  return out.toString();
}

/// One open connection to a Blitzortung server, reduced to what the client
/// needs. A seam so the reconnect logic can be tested without a socket.
abstract class StrikeChannel {
  Stream<dynamic> get messages;
  void send(String text);
  void close();
}

class _SocketChannel implements StrikeChannel {
  _SocketChannel(this._socket);
  final WebSocket _socket;
  @override
  Stream<dynamic> get messages => _socket;
  @override
  void send(String text) => _socket.add(text);
  @override
  void close() => unawaited(_socket.close());
}

Future<StrikeChannel> _connectSocket(String host) async {
  final socket =
      await WebSocket.connect(host).timeout(const Duration(seconds: 10));
  // A connection that died without a close frame (a phone changing networks,
  // a NAT dropping the mapping) otherwise looks open forever.
  socket.pingInterval = const Duration(seconds: 20);
  return _SocketChannel(socket);
}

/// Decode one message into a strike, or null if it is not one.
Strike? parseStrikeMessage(Object? msg) {
  if (msg is! String || msg.isEmpty) return null;
  try {
    final json = jsonDecode(_lzwDecode(msg)) as Map<String, dynamic>;
    final lat = (json['lat'] as num?)?.toDouble();
    final lon = (json['lon'] as num?)?.toDouble();
    final timeNs = (json['time'] as num?)?.toInt();
    if (lat == null || lon == null || timeNs == null) return null;
    return Strike(
      DateTime.fromMillisecondsSinceEpoch(timeNs ~/ 1000000, isUtc: true),
      LatLng(lat, lon),
    );
  } catch (_) {
    return null;
  }
}

class BlitzortungClient {
  /// [connect], [idleLimit] and [backoff] are for tests.
  BlitzortungClient({
    Future<StrikeChannel> Function(String host)? connect,
    this.idleLimit = const Duration(seconds: 60),
    Duration Function()? backoff,
  })  : _connect = connect ?? _connectSocket,
        _backoff = backoff ?? _jitteredBackoff;

  static const _hosts = [
    'wss://ws1.blitzortung.org/',
    'wss://ws7.blitzortung.org/',
    'wss://ws8.blitzortung.org/',
  ];

  /// How long a connection may go without a single message before it is
  /// treated as dead. The feed is worldwide, so even a quiet day is several
  /// strikes a second; a minute of nothing means the socket, not the
  /// weather. Without this a half-open connection left the layer silently
  /// empty until the app was restarted.
  final Duration idleLimit;

  final Future<StrikeChannel> Function(String host) _connect;
  final Duration Function() _backoff;

  final _controller = StreamController<Strike>.broadcast();
  StrikeChannel? _channel;

  /// Bumped by every [start] and [stop], so a loop left over from an earlier
  /// start (asleep in its backoff when [stop] came) sees it is stale and
  /// ends, instead of running alongside the new one as a second connection.
  int _generation = 0;
  bool _running = false;
  int _hostIndex = 0;

  /// How many connections have been opened, for tests.
  int connects = 0;

  Stream<Strike> get strikes => _controller.stream;

  bool get running => _running;

  /// Completes once the connection loop is running, not when it connects.
  Future<void> start() async {
    if (_running) return;
    _running = true;
    unawaited(_connectLoop(++_generation));
  }

  static Duration _jitteredBackoff() =>
      Duration(seconds: 2 + math.Random().nextInt(28));

  Future<void> _connectLoop(int gen) async {
    while (gen == _generation) {
      final host = _hosts[_hostIndex % _hosts.length];
      _hostIndex++;
      try {
        final channel = await _connect(host);
        if (gen != _generation) {
          channel.close();
          return;
        }
        connects++;
        _channel = channel;
        channel.send('{"a": 111}');
        final idle = channel.messages.timeout(
          idleLimit,
          onTimeout: (sink) {
            channel.close();
            sink.close();
          },
        );
        await for (final msg in idle) {
          final s = parseStrikeMessage(msg);
          if (s != null) _controller.add(s);
        }
      } catch (_) {
        // fall through to reconnect
      }
      if (gen != _generation) return;
      await Future<void>.delayed(_backoff());
    }
  }

  void stop() {
    _running = false;
    _generation++;
    _channel?.close();
    _channel = null;
  }
}
