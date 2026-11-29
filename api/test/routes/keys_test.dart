import 'dart:convert';

import 'package:heart/inputs/inputs.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:relic_core/relic_core.dart' show MimeType;
import 'package:test/test.dart';

import '../helpers/app_harness.dart';
import '../helpers/request.dart';

void main() {
  late AppHarness app;

  setUp(() async => app = await AppHarness.start());
  tearDown(() => app.stop());

  const device = '01900000-0000-7000-8000-000000000001';
  const other = '01900000-0000-7000-8000-000000000002';
  const item = '01900000-0000-7000-8000-000000000003';

  Map<String, dynamic> body(Object? content) => {
    'id': item,
    'recipientDeviceId': device,
    'senderDeviceId': other,
    'kind': 'key',
    'content': content,
  };

  group('POST /keys/queue', () {
    void stub({String? notify}) {
      when(
        app.db.enqueue(
          userId: anyNamed('userId'),
          id: anyNamed('id'),
          recipientDeviceId: anyNamed('recipientDeviceId'),
          senderDeviceId: anyNamed('senderDeviceId'),
          kind: anyNamed('kind'),
          content: anyNamed('content'),
        ),
      ).thenAnswer((_) async => (delivered: true, notify: notify));
      when(app.config.eventsQueueUrl).thenReturn('https://sqs.test/events');
    }

    test('an arrival wakes the recipient with a silent push naming only the device', () async {
      stub(notify: 'them');
      when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});

      final res = await app.send('POST', '/keys/queue', body: body('sealed'));

      expect(res.status, 204);
      final message =
          verify(app.events.publish(queueUrl: anyNamed('queueUrl'), message: captureAnyNamed('message')))
                  .captured
                  .single
              as Map;
      expect(message, {
        'type': 'push.requested',
        'userId': 'them',
        'topic': 'security.queue_waiting',
        'actorId': 'u1',
        'data': {'deviceId': device},
      });
    });

    test('nothing to wake for sends no push', () async {
      stub();
      final res = await app.send('POST', '/keys/queue', body: body('sealed'));
      expect(res.status, 204);
      verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('a push that cannot go out leaves the delivered item delivered', () async {
      stub(notify: 'them');
      when(
        app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ).thenThrow(Exception('sqs down'));

      final res = await app.send('POST', '/keys/queue', body: body('sealed'));
      expect(res.status, 204);
    });

    test('takes a string', () async {
      stub();
      final res = await app.send('POST', '/keys/queue', body: body('sealed'));
      expect(res.status, 204);
    });

    test('an object is refused, so nothing readable rides in structure', () async {
      final res = await app.send('POST', '/keys/queue', body: body({'text': 'hello'}));
      expect(res.status, 400);
    });

    test('over 1 KB is refused', () async {
      final res = await app.send('POST', '/keys/queue', body: body('x' * 1025));
      expect(res.status, 400);
    });

    test('a NUL, which the database can\'t store, is refused up front', () async {
      final res = await app.send('POST', '/keys/queue', body: body('sealed\u0000'));
      expect(res.status, 400);
      verifyZeroInteractions(app.db);
    });

    test('ids go on in lower case, so the wake names the device as its app knows it', () async {
      stub(notify: 'them');
      when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});

      final res = await app.send(
        'POST',
        '/keys/queue',
        body: {
          'id': item.toUpperCase(),
          'recipientDeviceId': device.toUpperCase(),
          'senderDeviceId': other.toUpperCase(),
          'kind': 'key',
          'content': 'sealed',
        },
      );

      expect(res.status, 204);
      verify(
        app.db.enqueue(
          userId: 'u1',
          id: item,
          recipientDeviceId: device,
          senderDeviceId: other,
          kind: 'key',
          content: 'sealed',
        ),
      ).called(1);
      final message =
          verify(
                app.events.publish(queueUrl: anyNamed('queueUrl'), message: captureAnyNamed('message')),
              ).captured.single
              as Map;
      expect(message['data'], {'deviceId': device});
    });
  });

  void stubPublish({required bool added, bool waiting = false}) {
    when(
      app.db.publishDevice(
        userId: anyNamed('userId'),
        id: anyNamed('id'),
        identityKey: anyNamed('identityKey'),
        signingKey: anyNamed('signingKey'),
        fallbackKey: anyNamed('fallbackKey'),
        signature: anyNamed('signature'),
        vouchedBy: anyNamed('vouchedBy'),
        kind: anyNamed('kind'),
      ),
    ).thenAnswer(
      (_) async => (
        device: CryptoDevice(
          id: device,
          userId: 'u',
          identityKey: 'i',
          signingKey: 's',
          fallbackKey: 'f',
          createdAt: DateTime.utc(2026),
        ),
        added: added,
        waiting: waiting,
      ),
    );
  }

  group('POST /keys/queue/batch', () {
    const second = '01900000-0000-7000-8000-000000000004';
    const third = '01900000-0000-7000-8000-000000000005';
    const phone = '01900000-0000-7000-8000-000000000006';

    Map<String, dynamic> one(String id, {String to = device, Object? kind = 'key', Object? content = 'sealed'}) {
      return {'id': id, 'recipientDeviceId': to, 'kind': kind, 'content': content};
    }

    Future<({int status, Map body})> send(Object? items, {Object? sender = other}) async {
      final res = await app.send('POST', '/keys/queue/batch', body: {'senderDeviceId': sender, 'items': items});
      return (status: res.status, body: jsonDecode(res.body) as Map);
    }

    void stub(List<({String id, String? refused, String? notify})> outcomes) {
      when(
        app.db.enqueueAll(
          userId: anyNamed('userId'),
          senderDeviceId: anyNamed('senderDeviceId'),
          items: anyNamed('items'),
        ),
      ).thenAnswer((_) async => outcomes);
      when(app.config.eventsQueueUrl).thenReturn('https://sqs.test/events');
      when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});
    }

    test('answers each item, taken or refused, and wakes each device once', () async {
      stub([
        (id: item, refused: null, notify: 'them'),
        (id: second, refused: 'forbidden', notify: null),
        (id: third, refused: null, notify: 'them'),
      ]);

      final res = await send([one(item), one(second, to: phone), one(third)]);

      expect(res.status, 200);
      expect(res.body, {
        'items': [
          {'id': item, 'queued': true},
          {'id': second, 'queued': false, 'code': 'forbidden'},
          {'id': third, 'queued': true},
        ],
      });
      final sent = verify(
        app.db.enqueueAll(
          userId: 'u1',
          senderDeviceId: other,
          items: captureAnyNamed('items'),
        ),
      ).captured.single;
      expect(sent, [
        (id: item, recipientDeviceId: device, kind: 'key', content: 'sealed'),
        (id: second, recipientDeviceId: phone, kind: 'key', content: 'sealed'),
        (id: third, recipientDeviceId: device, kind: 'key', content: 'sealed'),
      ]);
      final woken = verify(
        app.events.publish(queueUrl: anyNamed('queueUrl'), message: captureAnyNamed('message')),
      ).captured;
      expect(woken, [
        {
          'type': 'push.requested',
          'userId': 'them',
          'topic': 'security.queue_waiting',
          'actorId': 'u1',
          'data': {'deviceId': device},
        },
      ]);
    });

    test('a push that cannot go out leaves the items taken', () async {
      stub([(id: item, refused: null, notify: 'them')]);
      when(
        app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ).thenThrow(Exception('sqs down'));

      expect((await send([one(item)])).status, 200);
    });

    test('a sending device that cannot send refuses the request', () async {
      when(
        app.db.enqueueAll(
          userId: anyNamed('userId'),
          senderDeviceId: anyNamed('senderDeviceId'),
          items: anyNamed('items'),
        ),
      ).thenThrow(const NotFound(type: 'Device', id: other));

      final res = await send([one(item)]);
      expect((res.status, res.body['code']), (404, 'not_found'));
    });

    test('is one to fifty items, each as a single one is, each id once, from one device', () async {
      stub([(id: item, refused: null, notify: null)]);
      expect((await send([one(item.toUpperCase(), to: device.toUpperCase())])).status, 200);
      final sent =
          verify(
                app.db.enqueueAll(
                  userId: anyNamed('userId'),
                  senderDeviceId: anyNamed('senderDeviceId'),
                  items: captureAnyNamed('items'),
                ),
              ).captured.single
              as List<OutgoingItem>;
      expect((sent.single.id, sent.single.recipientDeviceId), (item, device), reason: 'ids in lower case');
      expect((await send([one(item)], sender: other.toUpperCase())).status, 200);
      verify(app.db.enqueueAll(userId: 'u1', senderDeviceId: other, items: anyNamed('items'))).called(1);

      String id(int i) => '01900000-0000-7000-8000-${i.toString().padLeft(12, '0')}';
      for (final (items, why) in [
        (null, 'no items'),
        (<Object>[], 'an empty list'),
        ({'id': item}, 'not a list'),
        ([for (var i = 0; i < 51; i++) one(id(i))], 'more than fifty'),
        ([one(item), one(item)], 'an id twice'),
        ([one(item), one(item.toUpperCase())], 'an id twice, in another case'),
        ([one('nope')], 'an id that is none'),
        ([one(item, to: 'nope')], 'a device that is none'),
        ([one(item, kind: 'Session Key')], 'a kind that is no word'),
        (
          [
            one(item, content: {'text': 'hello'}),
          ],
          'an object, so nothing readable rides in structure',
        ),
        ([one(item, content: '')], 'nothing'),
        ([one(item, content: 'x' * 1025)], 'over 1 KB'),
        ([one(item), one(second, content: 'sealed\u0000')], 'a NUL, which the database can\'t store'),
        (['sealed'], 'not an object'),
      ]) {
        final res = await send(items);
        expect((res.status, res.body['code']), (400, 'bad_request'), reason: why);
      }
      expect((await send([one(item)], sender: 'nope')).status, 400);
      expect((await send([one(item)], sender: null)).status, 400);
      verifyNoMoreInteractions(app.db);
    });

    test('fifty are taken', () async {
      String id(int i) => '01900000-0000-7000-8000-${i.toString().padLeft(12, '0')}';
      stub([for (var i = 0; i < 50; i++) (id: id(i), refused: null, notify: null)]);
      final res = await send([for (var i = 0; i < 50; i++) one(id(i))]);
      expect((res.status, (res.body['items'] as List).length), (200, 50));
    });
  });

  group('the key backup', () {
    const revision = '01900000-0000-7000-8000-00000000000a';
    const next = '01900000-0000-7000-8000-00000000000b';
    final stored = KeyBackup(revision: revision, updatedAt: DateTime.utc(2026, 11, 29));

    void stubSave(({KeyBackup? stored, String? standing}) answer) {
      when(
        app.db.saveKeyBackup(
          userId: anyNamed('userId'),
          content: anyNamed('content'),
          revision: anyNamed('revision'),
          replaces: anyNamed('replaces'),
        ),
      ).thenAnswer((_) async => answer);
    }

    Future<(int, Map)> put(Map<String, Object?> body) async {
      final res = await app.send('PUT', '/keys/backup', body: body);
      return (res.status, jsonDecode(res.body) as Map);
    }

    test('GET answers the sealed backup, or 404 when the account keeps none', () async {
      when(app.db.getKeyBackup(userId: 'u1')).thenAnswer(
        (_) async => KeyBackup(content: 'sealed', revision: revision, updatedAt: DateTime.utc(2026, 11, 29)),
      );
      final res = await app.send('GET', '/keys/backup');
      expect(res.status, 200);
      expect(jsonDecode(res.body), {
        'content': 'sealed',
        'revision': revision,
        'updatedAt': '2026-11-29T00:00:00.000Z',
      });

      when(app.db.getKeyBackup(userId: 'u1')).thenAnswer((_) async => null);
      final none = await app.send('GET', '/keys/backup');
      expect((none.status, (jsonDecode(none.body) as Map)['code']), (404, 'not_found'));
    });

    test('PUT stores the first, or replaces the one it names, and answers the revision without the content', () async {
      stubSave((stored: stored, standing: null));

      final (status, body) = await put({'content': 'sealed', 'revision': revision});
      expect(status, 200);
      expect(body, {'revision': revision, 'updatedAt': '2026-11-29T00:00:00.000Z'});
      verify(app.db.saveKeyBackup(userId: 'u1', content: 'sealed', revision: revision, replaces: null)).called(1);

      final (replaced, _) = await put({
        'content': 'sealed-2',
        'revision': next.toUpperCase(),
        'replaces': revision.toUpperCase(),
      });
      expect(replaced, 200);
      verify(app.db.saveKeyBackup(userId: 'u1', content: 'sealed-2', revision: next, replaces: revision)).called(1);
    });

    test('PUT over another backup says which stands, and over none says it was turned off', () async {
      stubSave((stored: null, standing: next));
      final (changed, body) = await put({'content': 'sealed', 'revision': uuidV7(), 'replaces': revision});
      expect((changed, body['code'], body['revision']), (409, 'backup_changed', next));

      stubSave((stored: null, standing: null));
      final (off, gone) = await put({'content': 'sealed', 'revision': uuidV7(), 'replaces': revision});
      expect((off, gone['code']), (409, 'no_backup'));
      expect(gone.containsKey('revision'), isFalse);
    });

    test('the content is text of at most a megabyte that the database can store, and nothing else', () async {
      stubSave((stored: stored, standing: null));
      final (most, _) = await put({'content': 'x' * KeyBackup.maxLength, 'revision': revision});
      expect(most, 200);
      // counted as the database counts: a character outside the BMP is one
      final (astral, _) = await put({'content': '\u{1F512}' * 600000, 'revision': revision});
      expect(astral, 200);

      final (over, body) = await put({'content': 'x' * (KeyBackup.maxLength + 1), 'revision': revision});
      expect((over, body['code']), (400, 'backup_too_large'));

      for (final body in <Map<String, Object?>>[
        {'revision': revision},
        {'content': '', 'revision': revision},
        {'content': null, 'revision': revision},
        {
          'content': {'keys': 'readable'},
          'revision': revision,
        },
        {
          'content': ['sealed'],
          'revision': revision,
        },
        {'content': 'sealed\u0000', 'revision': revision},
        {'content': 'sealed'},
        {'content': 'sealed', 'revision': 'nope'},
        {'content': 'sealed', 'revision': revision, 'replaces': 'nope'},
        {'content': 'sealed', 'revision': revision, 'replaces': 3},
        {'content': 'sealed', 'revision': revision, 'replaces': revision},
      ]) {
        final (status, answer) = await put(body);
        expect((status, answer['code']), (400, 'bad_request'), reason: '$body');
      }
      verify(
        app.db.saveKeyBackup(
          userId: anyNamed('userId'),
          content: anyNamed('content'),
          revision: anyNamed('revision'),
          replaces: anyNamed('replaces'),
        ),
      ).called(2);
    });

    test('DELETE turns off the backup it names, 204 when that one or none is left', () async {
      when(
        app.db.deleteKeyBackup(userId: anyNamed('userId'), revision: anyNamed('revision')),
      ).thenAnswer((_) async => null);
      expect((await app.send('DELETE', '/keys/backup?revision=${revision.toUpperCase()}')).status, 204);
      verify(app.db.deleteKeyBackup(userId: 'u1', revision: revision)).called(1);
    });

    test('DELETE leaves another backup standing, and says which', () async {
      when(
        app.db.deleteKeyBackup(userId: anyNamed('userId'), revision: anyNamed('revision')),
      ).thenAnswer((_) async => next);
      final res = await app.send('DELETE', '/keys/backup?revision=$revision');
      final body = jsonDecode(res.body) as Map;
      expect((res.status, body['code'], body['revision']), (409, 'backup_changed', next));
    });

    test('DELETE names a revision', () async {
      for (final query in ['', '?revision=nope', '?revision=']) {
        expect((await app.send('DELETE', '/keys/backup$query')).status, 400, reason: query);
      }
      verifyNever(app.db.deleteKeyBackup(userId: anyNamed('userId'), revision: anyNamed('revision')));
    });

    test('needs a sign-in', () async {
      for (final method in ['GET', 'PUT', 'DELETE']) {
        expect((await app.send(method, '/keys/backup', token: null)).status, 401, reason: method);
      }
      verifyZeroInteractions(app.db);
    });
  });

  test('publishing and removing a device tell the people who share keys, through the real app', () async {
    stubPublish(added: true);
    when(
      app.db.removeDevice(
        userId: anyNamed('userId'),
        deviceId: anyNamed('deviceId'),
        removedBy: anyNamed('removedBy'),
        signedAt: anyNamed('signedAt'),
        signature: anyNamed('signature'),
      ),
    ).thenAnswer((_) async => (placed: true));
    when(app.config.eventsQueueUrl).thenReturn('https://sqs.test/events');
    when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});

    final published = await app.send(
      'POST',
      '/keys/devices',
      body: {'id': device, 'identityKey': 'i', 'signingKey': 's', 'fallbackKey': 'f'},
    );
    expect(published.status, 201);

    final removed = await app.send('DELETE', '/keys/devices/$device?removedBy=$other&signedAt=1764000000&signature=s');
    expect(removed.status, 204);

    verify(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).called(2);
  });

  test('a device refused for the limit is told it waits, and the account is told it asked', () async {
    stubPublish(added: true, waiting: true);
    when(app.config.eventsQueueUrl).thenReturn('https://sqs.test/events');
    when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});

    final res = await app.send(
      'POST',
      '/keys/devices',
      body: {'id': device, 'identityKey': 'i', 'signingKey': 's', 'fallbackKey': 'f'},
    );
    final body = jsonDecode(res.body) as Map;
    expect((res.status, body['code']), (409, 'device_waiting'));
    final told = verify(
      app.events.publish(queueUrl: anyNamed('queueUrl'), message: captureAnyNamed('message')),
    ).captured.single;
    expect(told, {'type': 'devices.changed', 'userId': 'u1', 'own': true}, reason: 'its own devices alone');
  });

  test('a device publishing itself again tells nobody', () async {
    stubPublish(added: false);

    final published = await app.send(
      'POST',
      '/keys/devices',
      body: {'id': device, 'identityKey': 'i', 'signingKey': 's', 'fallbackKey': 'f'},
    );
    expect(published.status, 201);
    verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
  });

  test('removing a device nobody had tells nobody', () async {
    when(
      app.db.removeDevice(
        userId: anyNamed('userId'),
        deviceId: anyNamed('deviceId'),
        removedBy: anyNamed('removedBy'),
        signedAt: anyNamed('signedAt'),
        signature: anyNamed('signature'),
      ),
    ).thenThrow(const NotFound(type: 'Device', id: device));

    final res = await app.send('DELETE', '/keys/devices/$device?removedBy=$other&signedAt=1764000000&signature=s');
    expect(res.status, 404);
    verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
  });

  group('DELETE /keys/devices/:deviceId', () {
    void stub() {
      when(
        app.db.removeDevice(
          userId: anyNamed('userId'),
          deviceId: anyNamed('deviceId'),
          removedBy: anyNamed('removedBy'),
          signedAt: anyNamed('signedAt'),
          signature: anyNamed('signature'),
        ),
      ).thenAnswer((_) async => (placed: true));
      when(app.config.eventsQueueUrl).thenReturn('https://sqs.test/events');
      when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});
    }

    test('names the device asking, when it signed, and its signature, a + left unescaped read as one', () async {
      stub();
      final res = await app.send(
        'DELETE',
        '/keys/devices/$device?removedBy=$other&signedAt=1764000000&signature=a+b/c%2Bd',
      );

      expect(res.status, 204);
      verify(
        app.db.removeDevice(
          userId: 'u1',
          deviceId: device,
          removedBy: other,
          signedAt: 1764000000,
          signature: 'a+b/c+d',
        ),
      ).called(1);
    });

    test('is the device asking, when it signed, and its signature, all three', () async {
      stub();
      for (final query in [
        '',
        'removedBy=$other',
        'signature=sig',
        'removedBy=$other&signature=sig',
        'signedAt=1764000000',
        'removedBy=$other&signedAt=soon&signature=sig',
        'removedBy=nope&signedAt=1764000000&signature=sig',
        'removedBy=$other&signedAt=1764000000&signature=',
        'removedBy=$other&signedAt=1764000000000&signature=sig',
        'removedBy=$other&signedAt=-1&signature=sig',
      ]) {
        final res = await app.send('DELETE', '/keys/devices/$device?$query');
        expect(res.status, 400, reason: query);
      }
      verifyNever(
        app.db.removeDevice(
          userId: anyNamed('userId'),
          deviceId: anyNamed('deviceId'),
          removedBy: anyNamed('removedBy'),
          signedAt: anyNamed('signedAt'),
          signature: anyNamed('signature'),
        ),
      );
    });

    test('a refusal says why, and tells nobody', () async {
      when(
        app.db.removeDevice(
          userId: anyNamed('userId'),
          deviceId: anyNamed('deviceId'),
          removedBy: anyNamed('removedBy'),
          signedAt: anyNamed('signedAt'),
          signature: anyNamed('signature'),
        ),
      ).thenThrow(
        const Forbidden(code: 'device_too_new', reason: 'no', payload: {'removableAt': '2026-11-27T03:00:00.000Z'}),
      );

      final res = await app.send('DELETE', '/keys/devices/$device?removedBy=$other&signedAt=1764000000&signature=s');
      final body = jsonDecode(res.body) as Map;
      expect((res.status, body['code'], body['removableAt']), (403, 'device_too_new', '2026-11-27T03:00:00.000Z'));
      verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });
  });

  test('a device in the path that cannot be one is not there, and a query one is refused', () async {
    for (final (method, path, body) in [
      ('DELETE', '/keys/devices/nope', null),
      ('PUT', '/keys/devices/nope/fallback', {'key': 'k'}),
      ('PUT', '/keys/devices/nope/vouch', {'vouchedBy': other, 'signature': 'sig'}),
      ('GET', '/keys/devices/nope/one-time-keys', null),
      (
        'POST',
        '/keys/devices/nope/one-time-keys',
        {
          'keys': [
            {'id': 'k', 'key': 'v'},
          ],
        },
      ),
    ]) {
      final res = await app.send(method, path, body: body);
      expect(res.status, 404, reason: '$method $path');
    }
    expect((await app.send('GET', '/keys/queue?deviceId=nope')).status, 400);
    expect((await app.send('GET', '/keys/queue')).status, 400);
    verifyZeroInteractions(app.db);
  });

  test('a device may say what kind it is, one of a few words and nothing finer', () async {
    stubPublish(added: false);
    const keys = {'id': device, 'identityKey': 'i', 'signingKey': 's', 'fallbackKey': 'f'};
    DeviceKind? said() {
      return verify(
            app.db.publishDevice(
              userId: anyNamed('userId'),
              id: anyNamed('id'),
              identityKey: anyNamed('identityKey'),
              signingKey: anyNamed('signingKey'),
              fallbackKey: anyNamed('fallbackKey'),
              signature: anyNamed('signature'),
              vouchedBy: anyNamed('vouchedBy'),
              kind: captureAnyNamed('kind'),
            ),
          ).captured.single
          as DeviceKind?;
    }

    for (final kind in DeviceKind.values) {
      expect((await app.send('POST', '/keys/devices', body: {...keys, 'kind': kind.value})).status, 201);
      expect(said(), kind);
    }
    expect((await app.send('POST', '/keys/devices', body: keys)).status, 201);
    expect(said(), isNull, reason: 'a build from before kinds says none');

    for (final kind in [
      'iPhone',
      'iphone 15 pro',
      'Muffin\'s phone',
      'watch',
      '',
      7,
      ['ipad'],
    ]) {
      final res = await app.send('POST', '/keys/devices', body: {...keys, 'kind': kind});
      expect((res.status, (jsonDecode(res.body) as Map)['code']), (400, 'unknown_device_kind'), reason: '$kind');
    }
    verifyNever(
      app.db.publishDevice(
        userId: anyNamed('userId'),
        id: anyNamed('id'),
        identityKey: anyNamed('identityKey'),
        signingKey: anyNamed('signingKey'),
        fallbackKey: anyNamed('fallbackKey'),
        signature: anyNamed('signature'),
        vouchedBy: anyNamed('vouchedBy'),
        kind: anyNamed('kind'),
      ),
    );
  });

  test('a vouch is a signature and the device that made it, or nothing', () async {
    for (final vouch in [
      {'vouchedBy': other},
      {'signature': 'sig'},
      {'vouchedBy': other, 'signature': ''},
    ]) {
      final res = await app.send(
        'POST',
        '/keys/devices',
        body: {'id': device, 'identityKey': 'i', 'signingKey': 's', 'fallbackKey': 'f', ...vouch},
      );
      expect(res.status, 400, reason: '$vouch');
    }
  });

  test('one-time keys are a list of {id, key}, each id once, no more than a device holds', () async {
    for (final keys in [
      [],
      {'k': 'v'},
      [
        {'id': 'k', 'key': 1},
      ],
      [
        {'id': '', 'key': 'v'},
      ],
      [
        {'id': 'k', 'key': 'v'},
        {'id': 'k', 'key': 'w'},
      ],
      [
        for (var i = 0; i < 51; i++) {'id': 'k$i', 'key': 'v'},
      ],
    ]) {
      final res = await app.send('POST', '/keys/devices/$device/one-time-keys', body: {'keys': keys});
      expect(res.status, 400, reason: '$keys');
    }
    verifyZeroInteractions(app.db);
  });

  test('a key id that reads like a health field is only a value, so it gets through', () async {
    when(
      app.db.addOneTimeKeys(userId: anyNamed('userId'), deviceId: anyNamed('deviceId'), keys: anyNamed('keys')),
    ).thenAnswer((_) async => 1);

    final res = await app.send(
      'POST',
      '/keys/devices/$device/one-time-keys',
      body: {
        'keys': [
          {'id': 'aHRvSleep', 'key': 'v'},
        ],
      },
    );
    expect(res.status, 200);
  });

  group('PUT /keys/devices/:deviceId/vouch', () {
    void stub({required bool changed}) {
      when(
        app.db.vouchForDevice(
          userId: anyNamed('userId'),
          deviceId: anyNamed('deviceId'),
          vouchedBy: anyNamed('vouchedBy'),
          signature: anyNamed('signature'),
        ),
      ).thenAnswer(
        (_) async => (
          device: CryptoDevice(
            id: device,
            userId: 'u1',
            identityKey: 'i',
            signingKey: 's',
            fallbackKey: 'f',
            signature: 'sig',
            vouchedBy: other,
            createdAt: DateTime.utc(2026),
          ),
          changed: changed,
        ),
      );
      when(app.config.eventsQueueUrl).thenReturn('https://sqs.test/events');
      when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});
    }

    test('vouches for the caller\'s device and tells the people who share keys', () async {
      stub(changed: true);
      final res = await app.send('PUT', '/keys/devices/$device/vouch', body: {'vouchedBy': other, 'signature': 'sig'});

      expect(res.status, 200);
      expect(CryptoDevice.fromJson(jsonDecode(res.body) as Map).id, device);
      verify(app.db.vouchForDevice(userId: 'u1', deviceId: device, vouchedBy: other, signature: 'sig')).called(1);
      verify(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).called(1);
    });

    test('the same vouch again tells nobody', () async {
      stub(changed: false);
      final res = await app.send('PUT', '/keys/devices/$device/vouch', body: {'vouchedBy': other, 'signature': 'sig'});

      expect(res.status, 200);
      verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('a vouch is both a device and a signature', () async {
      for (final vouch in [
        {'vouchedBy': other},
        {'signature': 'sig'},
        {'vouchedBy': 'nope', 'signature': 'sig'},
        {'vouchedBy': other, 'signature': ''},
        {'vouchedBy': other, 'signature': 'x' * 257},
      ]) {
        final res = await app.send('PUT', '/keys/devices/$device/vouch', body: vouch);
        expect(res.status, 400, reason: '$vouch');
      }
      verifyZeroInteractions(app.db);
    });
  });

  test('confirmations must be item ids', () async {
    final res = await app.send(
      'POST',
      '/keys/queue/confirmations',
      body: {
        'deviceId': device,
        'ids': ['nope'],
      },
    );
    expect(res.status, 400);
  });

  test('the routes need a sign-in', () async {
    final res = await app.send('GET', '/keys/devices', token: null);
    expect(res.status, 401);
  });

  CryptoDevice published({String userId = 'them'}) => CryptoDevice(
    id: device,
    userId: userId,
    identityKey: 'i',
    signingKey: 's',
    fallbackKey: 'f',
    createdAt: DateTime.utc(2026),
  );

  group('reading devices', () {
    setUp(() {
      when(
        app.db.getDevices(readerId: anyNamed('readerId'), ownerId: anyNamed('ownerId')),
      ).thenAnswer((_) async => CryptoDevices([published()]));
    });

    test('someone else\'s, as the caller reads them', () async {
      final res = await app.send('GET', '/keys/devices?userId=them');

      expect(res.status, 200);
      expect(CryptoDevices.fromJson(jsonDecode(res.body) as Map).devices.single.id, device);
      verify(app.db.getDevices(readerId: 'u1', ownerId: 'them')).called(1);
    });

    test('the caller\'s own when nobody else is named', () async {
      final res = await app.send('GET', '/keys/devices');

      expect(res.status, 200);
      verify(app.db.getDevices(readerId: 'u1', ownerId: 'u1')).called(1);
    });
  });

  test('a new fallback key goes on the caller\'s device, 204', () async {
    when(
      app.db.replaceFallbackKey(userId: anyNamed('userId'), deviceId: anyNamed('deviceId'), key: anyNamed('key')),
    ).thenAnswer((_) async {});

    final res = await app.send('PUT', '/keys/devices/$device/fallback', body: {'key': 'k2'});

    expect(res.status, 204);
    verify(app.db.replaceFallbackKey(userId: 'u1', deviceId: device, key: 'k2')).called(1);
  });

  test('adding one-time keys answers how many the device holds now, and counting them does too', () async {
    when(
      app.db.addOneTimeKeys(userId: anyNamed('userId'), deviceId: anyNamed('deviceId'), keys: anyNamed('keys')),
    ).thenAnswer((_) async => 7);
    when(
      app.db.countOneTimeKeys(userId: anyNamed('userId'), deviceId: anyNamed('deviceId')),
    ).thenAnswer((_) async => 7);

    final added = await app.send(
      'POST',
      '/keys/devices/$device/one-time-keys',
      body: {
        'keys': [
          {'id': 'k1', 'key': 'v1'},
        ],
      },
    );
    expect(added.status, 200);
    expect(OneTimeKeyCount.fromJson(jsonDecode(added.body) as Map).count, 7);
    verify(app.db.addOneTimeKeys(userId: 'u1', deviceId: device, keys: {'k1': 'v1'})).called(1);

    final counted = await app.send('GET', '/keys/devices/$device/one-time-keys');
    expect(counted.status, 200);
    expect(OneTimeKeyCount.fromJson(jsonDecode(counted.body) as Map).count, 7);
    verify(app.db.countOneTimeKeys(userId: 'u1', deviceId: device)).called(1);
  });

  group('POST /keys/claims/:ownerId', () {
    setUp(() {
      when(
        app.db.claimKeys(
          claimerId: anyNamed('claimerId'),
          ownerId: anyNamed('ownerId'),
          deviceIds: anyNamed('deviceIds'),
        ),
      ).thenAnswer((_) async => [published()]);
    });

    test('takes one from each of the owner\'s devices, as the caller', () async {
      final res = await app.send('POST', '/keys/claims/them', body: {});

      expect(res.status, 200);
      expect(CryptoDevices.fromJson(jsonDecode(res.body) as Map).devices, hasLength(1));
      verify(app.db.claimKeys(claimerId: 'u1', ownerId: 'them')).called(1);
    });

    test('with no body at all, too, whatever its content type says', () async {
      for (final headers in [
        const <String, String>{},
        {'content-type': 'application/json'},
      ]) {
        final res = await app.send('POST', '/keys/claims/them', extraHeaders: headers);
        expect(res.status, 200, reason: '$headers');
      }
      verify(app.db.claimKeys(claimerId: 'u1', ownerId: 'them')).called(2);
    });

    test('a body that is not JSON is refused, not read as asking for every device', () async {
      final req = textRequest(body: '{"deviceIds": ["$device"]}', mimeType: MimeType.plainText);
      await expectLater(ClaimKeysIn.fromRequest(req), throwsA(isA<UnsupportedMediaType>()));
    });

    test('only from the devices named, each once, whatever their case', () async {
      final res = await app.send(
        'POST',
        '/keys/claims/them',
        body: {
          'deviceIds': [device, device.toUpperCase()],
        },
      );
      expect(res.status, 200);
      verify(app.db.claimKeys(claimerId: 'u1', ownerId: 'them', deviceIds: [device])).called(1);
    });

    test('names one to ten devices', () async {
      for (final ids in [
        [],
        ['nope'],
        [for (var i = 0; i < 11; i++) '01900000-0000-7000-8000-0000000001${i.toString().padLeft(2, '0')}'],
        device,
      ]) {
        final res = await app.send('POST', '/keys/claims/them', body: {'deviceIds': ids});
        expect(res.status, 400, reason: '$ids');
      }
      verifyZeroInteractions(app.db);
    });
  });

  test('a device reads what waits for it, and confirms what it received', () async {
    when(app.db.getQueue(userId: anyNamed('userId'), deviceId: anyNamed('deviceId'))).thenAnswer(
      (_) async => [
        QueuedItem(id: item, recipientDeviceId: device, kind: 'key', content: 'sealed', createdAt: DateTime.utc(2026)),
      ],
    );
    when(
      app.db.confirm(userId: anyNamed('userId'), deviceId: anyNamed('deviceId'), ids: anyNamed('ids')),
    ).thenAnswer((_) async {});

    final read = await app.send('GET', '/keys/queue?deviceId=$device');
    expect(read.status, 200);
    expect(QueuedItems.fromJson(jsonDecode(read.body) as Map).items.single.id, item);
    verify(app.db.getQueue(userId: 'u1', deviceId: device)).called(1);

    final confirmed = await app.send(
      'POST',
      '/keys/queue/confirmations',
      body: {
        'deviceId': device,
        'ids': [item],
      },
    );
    expect(confirmed.status, 204);
    verify(app.db.confirm(userId: 'u1', deviceId: device, ids: [item])).called(1);
  });
}
