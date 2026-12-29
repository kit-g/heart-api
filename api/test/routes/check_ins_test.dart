import 'dart:convert';
import 'dart:math';

import 'package:heart/models/changes.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';

const _id = '019def00-0000-7000-8000-000000000070';
const _connection = '019def00-0000-7000-8000-000000000071';
const _at = '2026-12-29T18:00:00.000Z';

/// Base64 over bytes that look random, [length] characters of it.
String _content([int length = 512]) {
  final random = Random(length);
  return base64.encode([for (var i = 0; i < length; i++) random.nextInt(256)]).substring(0, length);
}

void main() {
  late AppHarness app;

  setUp(() async => app = await AppHarness.start());
  tearDown(() => app.stop());

  group('a schedule', () {
    const path = '/connections/$_connection/check-in-schedule';

    Map<String, dynamic> body([Map<String, dynamic> more = const {}]) {
      return {'every': 'half_month', 'startsOn': '2027-01-01', 'content': _content(), 'updatedAt': _at, ...more};
    }

    void stands(CheckInSchedule? Function(CheckInSchedule sent) schedule, {bool created = false}) {
      when(
        app.db.saveCheckInSchedule(coachId: anyNamed('coachId'), schedule: anyNamed('schedule')),
      ).thenAnswer((i) async => (schedule(i.namedArguments[#schedule] as CheckInSchedule), created));
    }

    test('a new one is 201 and comes back as it was sent, a change of it 200', () async {
      stands((sent) => sent, created: true);
      final created = await app.send('PUT', path, body: body());
      expect(created.status, 201);
      expect(jsonDecode(created.body), {'connectionId': _connection, ...body(), 'due': <Object>[]});

      stands((sent) => sent);
      expect((await app.send('PUT', path, body: body())).status, 200);
      final read = {
        ...jsonDecode(created.body) as Map<String, dynamic>,
        'due': [
          {'dueOn': '2027-01-15'},
          {'dueOn': '2027-01-01', 'checkInId': _id, 'sentAt': _at},
        ],
      };
      expect((await app.send('PUT', path, body: read)).status, 200, reason: 'sent whole, as read');
    });

    test('one stopped since is 409 schedule_removed', () async {
      stands((_) => null);
      final res = await app.send('PUT', path, body: body());
      expect(res.status, 409);
      expect(jsonDecode(res.body), containsPair('code', 'schedule_removed'));
    });

    test('what it asks for goes nowhere but the sealed text, and no refusal repeats it', () async {
      stands((sent) => sent);
      for (final more in [
        {'fields': 'waist'},
        {'content': 'waist'},
        {'content': _content(8192)},
        {'every': 'waist'},
        {'connectionId': 'waist'},
        {'due': 'waist'},
        for (final each in [
          'waist',
          {'dueOn': 'waist'},
          {'dueOn': '2027-01-01', 'sentAt': 'waist'},
          {'dueOn': '2027-01-01', 'checkInId': 'waist'},
          {'dueOn': '2027-01-01', 'waist': 71},
        ])
          {
            'due': [each],
          },
        {'every': null},
        {'startsOn': '2027-02-30'},
        {'startsOn': _at},
        {'startsOn': null},
        {'updatedAt': null},
      ]) {
        final res = await app.send('PUT', path, body: body(more));
        expect(res.status, 400, reason: '$more');
        expect(res.body, isNot(contains('waist')), reason: '$more');
      }
      verifyNever(app.db.saveCheckInSchedule(coachId: anyNamed('coachId'), schedule: anyNamed('schedule')));
    });

    test('stopping it is 204, or the schedule when it was changed since', () async {
      final schedule = CheckInSchedule.fromJson({'connectionId': _connection, ...body()});
      for (final (stays, status) in [(null, 204), (schedule, 200)]) {
        when(
          app.db.removeCheckInSchedule(
            coachId: anyNamed('coachId'),
            connectionId: anyNamed('connectionId'),
            at: anyNamed('at'),
          ),
        ).thenAnswer((_) async => stays);
        expect((await app.send('DELETE', '$path?at=$_at')).status, status);
      }
      verify(
        app.db.removeCheckInSchedule(
          coachId: anyNamed('coachId'),
          connectionId: _connection,
          at: DateTime.utc(2026, 12, 29, 18),
        ),
      ).called(2);
      expect((await app.send('DELETE', '$path?at=earlier')).status, 400);
    });

    test('whether the client is reminded is a yes or a no', () async {
      when(
        app.db.setCheckInReminders(
          clientId: anyNamed('clientId'),
          connectionId: anyNamed('connectionId'),
          on: anyNamed('on'),
          at: anyNamed('at'),
        ),
      ).thenAnswer(
        (i) async => .fromJson({'connectionId': _connection, ...body(), 'reminders': i.namedArguments[#on]}),
      );
      final res = await app.send('PUT', '$path/reminders', body: {'on': true, 'at': _at});
      expect((res.status, (jsonDecode(res.body) as Map)['reminders']), (200, true));
      expect((await app.send('PUT', '$path/reminders', body: {'on': false})).status, 200);
      expect((await app.send('PUT', '$path/reminders', body: {'on': true, 'at': 'earlier'})).status, 400);
      expect((await app.send('PUT', '$path/reminders', body: {'on': 'yes'})).status, 400);
      expect((await app.send('PUT', '$path/reminders', body: <String, dynamic>{})).status, 400);
      verifyInOrder([
        for (final (on, at) in [(true, DateTime.parse(_at)), (false, null)])
          app.db.setCheckInReminders(clientId: anyNamed('clientId'), connectionId: _connection, on: on, at: at),
      ]);
    });

    test('the caller\'s own list', () async {
      final schedule = CheckInSchedule.fromJson({'connectionId': _connection, ...body()});
      when(app.db.getCheckInSchedules(any)).thenAnswer((_) async => CheckInSchedules(schedules: [schedule]));
      final res = await app.send('GET', '/check-in-schedules');
      expect(res.status, 200);
      expect(jsonDecode(res.body), {
        'schedules': [schedule.toMap()],
      });
    });
  });

  group('a check-in', () {
    Map<String, dynamic> body([Map<String, dynamic> more = const {}]) {
      return {
        'connectionId': _connection,
        'dueOn': '2027-01-01',
        'content': _content(16384),
        'updatedAt': _at,
        ...more,
      };
    }

    void stands(CheckIn? Function(CheckIn sent) checkIn, {bool created = false, bool? arrived}) {
      when(app.db.saveCheckIn(any)).thenAnswer(
        (i) async => (
          checkIn: checkIn(i.positionalArguments.single as CheckIn),
          created: created,
          arrived: arrived ?? created,
          coachId: 'coach',
        ),
      );
      when(app.config.eventsQueueUrl).thenReturn('queue');
      when(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message'))).thenAnswer((_) async {});
    }

    test('a new one is 201 and tells the coach once, saying nothing of what it holds', () async {
      stands((sent) => sent, created: true);
      final created = await app.send('PUT', '/check-ins/$_id', body: body());
      expect(created.status, 201);
      final answer = jsonDecode(created.body) as Map<String, dynamic>;
      expect(answer, {'id': _id, ...body(), 'sentAt': _at, 'clientId': answer['clientId']});
      final sent = verify(app.events.publish(queueUrl: 'queue', message: captureAnyNamed('message'))).captured;
      expect(sent, [
        allOf(
          containsPair('topic', 'coaching.check_in_received'),
          containsPair('userId', 'coach'),
          containsPair('connectionId', _connection),
          containsPair('data', {'checkInId': _id, 'connectionId': _connection, 'clientId': answer['clientId']}),
        ),
      ]);

      stands((sent) => sent);
      expect((await app.send('PUT', '/check-ins/$_id', body: answer)).status, 200, reason: 'sent whole, as read');
      verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('one sent again to a coach who doesn\'t have it tells them too', () async {
      stands((sent) => sent, arrived: true);
      expect((await app.send('PUT', '/check-ins/$_id', body: body())).status, 200);
      verify(app.events.publish(queueUrl: 'queue', message: anyNamed('message'))).called(1);
    });

    test('a push that can\'t go out doesn\'t lose it', () async {
      stands((sent) => sent, created: true);
      when(
        app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ).thenThrow(StateError('no queue'));
      expect((await app.send('PUT', '/check-ins/$_id', body: body())).status, 201);
    });

    test('one nobody asked for has no due date', () async {
      stands((sent) => sent);
      final res = await app.send('PUT', '/check-ins/$_id', body: body()..remove('dueOn'));
      expect(res.status, 200);
      expect((jsonDecode(res.body) as Map).containsKey('dueOn'), isFalse);
    });

    test('one taken back since is 409 check_in_removed', () async {
      stands((_) => null);
      final res = await app.send('PUT', '/check-ins/$_id', body: body());
      expect(res.status, 409);
      expect(jsonDecode(res.body), containsPair('code', 'check_in_removed'));
    });

    test('a readable value is refused wherever it is put, and not repeated', () async {
      stands((sent) => sent);
      for (final more in [
        {'waist': 71},
        {'note': 'waist 71'},
        {'content': 'waist 71'},
        {'content': 'waist 71 '.padRight(512, '0')},
        {'dueOn': 'waist 71'},
        {'connectionId': 'waist 71'},
        {'id': 'waist 71'},
        {'clientId': 'waist 71'},
        {'sentAt': 'waist 71'},
        {'updatedAt': null},
      ]) {
        final res = await app.send('PUT', '/check-ins/$_id', body: body(more));
        expect(res.status, 400, reason: '$more');
        expect(res.body, isNot(contains('71')), reason: '$more');
      }
      expect((await app.send('PUT', '/check-ins/nope', body: body())).status, 400);
      verifyNever(app.db.saveCheckIn(any));
    });

    test('taking it back is 204, or the check-in when it was changed since', () async {
      final checkIn = CheckIn.fromJson({'id': _id, 'clientId': 'me', 'sentAt': _at, ...body()});
      for (final (stays, status) in [(null, 204), (checkIn, 200)]) {
        when(
          app.db.removeCheckIn(
            clientId: anyNamed('clientId'),
            checkInId: anyNamed('checkInId'),
            at: anyNamed('at'),
          ),
        ).thenAnswer((_) async => stays);
        expect((await app.send('DELETE', '/check-ins/$_id?at=$_at')).status, status);
      }
      expect((await app.send('DELETE', '/check-ins/nope')).status, 400);
    });

    test('a page of a connection\'s', () async {
      final checkIn = CheckIn.fromJson({'id': _id, 'clientId': 'me', 'sentAt': _at, ...body()});
      when(
        app.db.getCheckIns(
          userId: anyNamed('userId'),
          connectionId: anyNamed('connectionId'),
          since: anyNamed('since'),
          limit: anyNamed('limit'),
        ),
      ).thenAnswer(
        (_) async => CheckInChanges(
          checkIns: [checkIn],
          deleted: [(id: _connection, deletedAt: DateTime.utc(2026, 12, 29))],
          cursor: 'c',
          hasMore: false,
        ),
      );
      const cursor = ChangeCursor(xid: '7', id: _id);
      final res = await app.send('GET', '/connections/$_connection/check-ins?since=$cursor&limit=5');
      expect(res.status, 200);
      expect(jsonDecode(res.body), {
        'checkIns': [checkIn.toMap()],
        'deleted': [
          {'id': _connection, 'deletedAt': '2026-12-29T00:00:00.000Z'},
        ],
        'cursor': 'c',
        'hasMore': false,
      });
      expect((await app.send('GET', '/connections/nope/check-ins')).status, 404);
    });
  });
}
