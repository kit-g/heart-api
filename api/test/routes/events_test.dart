import 'dart:convert';

import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import 'package:heart/models/errors.dart';

import '../helpers/app_harness.dart';

/// Route-level HTTP tests for `routes/events.dart`, the non-HTTP event fan-in.
/// `/events` is a public route, so no auth is involved. The DLQ error path
/// constructs an SQS client inline and is out of scope; covered here are the
/// access gate, an unrecognised payload, and one full dispatch (the exercise
/// asset pipeline callback) that lands back on an injected service.
void main() {
  late AppHarness app;

  setUp(() async => app = await AppHarness.start());
  tearDown(() => app.stop());

  test('forbids a networked request when non-http events are disabled (403)', () async {
    when(app.config.allowNonHttpEvents).thenReturn(false);
    // No x-amzn-request-context header → looks like a direct network call.
    expect((await app.send('POST', '/events', body: {'anything': true})).status, 403);
  });

  test('an unrecognised payload shape is a 500', () async {
    when(app.config.allowNonHttpEvents).thenReturn(true);
    expect((await app.send('POST', '/events', body: {'not': 'an event'})).status, 500);
  });

  test('dispatches an exercise.asset.processed record onto the exercise service (204)', () async {
    when(app.config.allowNonHttpEvents).thenReturn(true);
    when(app.config.cdnAssetUrl(any)).thenReturn('https://cdn.example/asset');
    when(
      app.db.setExerciseMedia(
        key: anyNamed('key'),
        asset: anyNamed('asset'),
        thumbnail: anyNamed('thumbnail'),
      ),
    ).thenAnswer((_) async {});

    final record = jsonEncode({
      'type': 'exercise.asset.processed',
      'key': 'squat',
      'asset': {'key': 'exercises/squat/asset.gif', 'width': 400, 'height': 300},
      'thumbnail': {'key': 'exercises/squat/thumb.gif', 'width': 100, 'height': 75},
    });

    final res = await app.send(
      'POST',
      '/events',
      body: {
        'Records': [
          {'body': record},
        ],
      },
    );
    expect(res.status, 204);
    verify(
      app.db.setExerciseMedia(
        key: 'squat',
        asset: anyNamed('asset'),
        thumbnail: anyNamed('thumbnail'),
      ),
    ).called(1);
  });

  /// The endpoint's contract with SQS, both directions.
  ///
  /// `204` meaning "processed" was always true and always tested. The converse
  /// is that every other answer is a normal Lambda result too, deleted the same,
  /// except the 599 the adapter is told to fail on (heart-api#540).
  group('SQS outcome semantics', () {
    String assetRecord() => jsonEncode({
      'type': 'exercise.asset.processed',
      'key': 'squat',
      'asset': {'key': 'exercises/squat/asset.gif', 'width': 200, 'height': 150},
      'thumbnail': {'key': 'exercises/squat/thumb.gif', 'width': 100, 'height': 75},
    });

    Future<({int status, String body, Map<String, String> headers})> sendAsset() => app.send(
      'POST',
      '/events',
      body: {
        'Records': [
          {'body': assetRecord()},
        ],
      },
    );

    setUp(() {
      when(app.config.allowNonHttpEvents).thenReturn(true);
      when(app.config.cdnAssetUrl(any)).thenReturn('https://cdn.example/asset');
    });

    test('a transient failure answers 599, the status that fails the invocation, so SQS redelivers', () async {
      when(
        app.db.setExerciseMedia(key: anyNamed('key'), asset: anyNamed('asset'), thumbnail: anyNamed('thumbnail')),
      ).thenThrow(StateError('connection pool exhausted'));

      final answer = await sendAsset();
      expect(answer.status, RetryEvent.status);
      expect(answer.body, isNot(contains('pool')), reason: "the error's own words stay in the log");
    });

    test('a 5xx the service raises is transient too', () async {
      when(
        app.db.setExerciseMedia(key: anyNamed('key'), asset: anyNamed('asset'), thumbnail: anyNamed('thumbnail')),
      ).thenThrow(const NotImplemented(reason: 'not yet'));

      expect((await sendAsset()).status, RetryEvent.status);
    });

    test('a permanent 4xx is absorbed, because redelivering it cannot change the outcome', () async {
      when(
        app.db.setExerciseMedia(key: anyNamed('key'), asset: anyNamed('asset'), thumbnail: anyNamed('thumbnail')),
      ).thenThrow(const NotFound(type: 'Exercise', id: 'squat'));

      // 204, so the message is consumed rather than retried three times for
      // nothing. The DLQ write is what records it; that path builds its own SQS
      // client and is out of scope here, as noted above.
      expect((await sendAsset()).status, 204);
    });
  });
}
