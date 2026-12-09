/// A GET with a deadline, for the built-in NOAA and NWS requests.
///
/// `http.get` on its own waits forever. A request that stalls part way, which
/// a phone moving between cell towers does routinely, never completes and
/// never throws, so whatever awaited it hangs with it. For a pane that meant
/// `loadFrames` never returned, `_loading` stayed true, and the refresh clock
/// skipped the pane on every tick from then on: a spinner until the user
/// changed something (#67). With a deadline the stall becomes an ordinary
/// error, which the callers already handle, and the next tick tries again.
///
/// Addon sources have had a 20 s deadline since they were added; this brings
/// the built-in sources into line.
library;

import 'dart:async';

import 'package:http/http.dart' as http;

/// Listings, alerts and other small files.
const smallRequestTimeout = Duration(seconds: 20);

/// Level 2 volumes and MRMS mosaics: several megabytes over what may be a
/// slow phone connection, so a deadline that is generous but still finite.
const largeRequestTimeout = Duration(seconds: 60);

/// `http.get` that throws a [TimeoutException] after [timeout].
///
/// [client] is for tests; the app uses the package's shared default.
Future<http.Response> timedGet(
  Uri uri, {
  Map<String, String>? headers,
  Duration timeout = smallRequestTimeout,
  http.Client? client,
}) {
  final request = client != null
      ? client.get(uri, headers: headers)
      : http.get(uri, headers: headers);
  return request.timeout(
    timeout,
    onTimeout: () => throw TimeoutException(
      'No answer from ${uri.host} after ${timeout.inSeconds} s',
      timeout,
    ),
  );
}
