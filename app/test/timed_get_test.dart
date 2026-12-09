/// The deadline on built-in requests (#67): a request that never answers has
/// to become an error, because a pane awaiting it otherwise hangs with it and
/// the refresh clock skips that pane for good.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:radar_app/data/timed_get.dart';

void main() {
  final uri = Uri.parse('https://example.invalid/list');

  test('a request that never answers throws after the deadline', () async {
    final stalled = MockClient((_) => Completer<http.Response>().future);
    await expectLater(
      timedGet(
        uri,
        client: stalled,
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('a prompt answer comes back untouched', () async {
    final ok = MockClient((req) async {
      expect(req.headers['User-Agent'], 'test');
      return http.Response('<Key>a</Key>', 200);
    });
    final resp = await timedGet(
      uri,
      client: ok,
      headers: {'User-Agent': 'test'},
    );
    expect(resp.statusCode, 200);
    expect(resp.body, '<Key>a</Key>');
  });

  test('a big file gets longer than a listing', () {
    expect(largeRequestTimeout > smallRequestTimeout, isTrue);
  });
}
