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

  test('dispatches an exercise.asset.processed record onto the exercise service, and has nothing to retry', () async {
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
    expect(res.status, 200);
    expect((jsonDecode(res.body) as Map)['batchItemFailures'], isEmpty);
    verify(
      app.db.setExerciseMedia(
        key: 'squat',
        asset: anyNamed('asset'),
        thumbnail: anyNamed('thumbnail'),
      ),
    ).called(1);
  });

  /// The endpoint's contract with SQS (heart-api#540). The adapter hands SQS
  /// whatever this answers as a successful invocation, so a record to deliver
  /// again is named in the answer (`ReportBatchItemFailures`), and every other
  /// record of the batch is done with.
  group('SQS outcome semantics', () {
    String assetRecord(String key) => jsonEncode({
      'type': 'exercise.asset.processed',
      'key': key,
      'asset': {'key': 'exercises/$key/asset.gif', 'width': 200, 'height': 150},
      'thumbnail': {'key': 'exercises/$key/thumb.gif', 'width': 100, 'height': 75},
    });

    Future<({int status, String body, Map<String, String> headers})> sendRecords(List<Map<String, Object>> records) {
      return app.send('POST', '/events', body: {'Records': records});
    }

    List<Object?> retried(String body) {
      return [
        for (final failure in (jsonDecode(body) as Map)['batchItemFailures'] as List)
          (failure as Map)['itemIdentifier'],
      ];
    }

    void fails(String key, Object error) {
      when(
        app.db.setExerciseMedia(key: key, asset: anyNamed('asset'), thumbnail: anyNamed('thumbnail')),
      ).thenThrow(error);
    }

    setUp(() {
      when(app.config.allowNonHttpEvents).thenReturn(true);
      when(app.config.cdnAssetUrl(any)).thenReturn('https://cdn.example/asset');
      when(
        app.db.setExerciseMedia(key: anyNamed('key'), asset: anyNamed('asset'), thumbnail: anyNamed('thumbnail')),
      ).thenAnswer((_) async {});
    });

    test('a transient failure names its record alone, and the rest of the batch is done with', () async {
      fails('bench', StateError('connection pool exhausted'));

      final answer = await sendRecords([
        {'messageId': 'm1', 'body': assetRecord('squat')},
        {'messageId': 'm2', 'body': assetRecord('bench')},
        {'messageId': 'm3', 'body': assetRecord('deadlift')},
      ]);
      expect(answer.status, 200);
      expect(retried(answer.body), ['m2']);
      verify(
        app.db.setExerciseMedia(key: 'deadlift', asset: anyNamed('asset'), thumbnail: anyNamed('thumbnail')),
      ).called(1);
    });

    test('a 5xx the service raises is transient too', () async {
      fails('squat', const NotImplemented(reason: 'not yet'));
      final answer = await sendRecords([
        {'messageId': 'm1', 'body': assetRecord('squat')},
      ]);
      expect(retried(answer.body), ['m1']);
    });

    test('a permanent failure is done with: a 4xx, a shape it cannot read, a body that is not JSON', () async {
      fails('squat', const NotFound(type: 'Exercise', id: 'squat'));
      fails('bench', TypeError());

      final answer = await sendRecords([
        {'messageId': 'm1', 'body': assetRecord('squat')},
        {'messageId': 'm2', 'body': assetRecord('bench')},
        {'messageId': 'm3', 'body': 'not json'},
        {'messageId': 'm4'},
      ]);
      expect(answer.status, 200);
      expect(retried(answer.body), isEmpty);
    });
  });
}
