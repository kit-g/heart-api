import 'package:heart/events/devices_changed.dart';
import 'package:heart/events/pushes.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/models/check_ins.dart';
import 'package:heart/notifications/notifier.dart';
import 'package:heart/notifications/topics.dart';
import 'package:mockito/mockito.dart';
import 'package:relic_core/relic_core.dart';
import 'package:test/test.dart';

import '../helpers/request.dart';
import '../mocks.mocks.dart';

Request _request() => bareRequest(path: '/events');

void main() {
  late MockPushService push;
  late MockKeyService keys;
  late MockCheckInService checkIns;
  late MockEventPublisher publisher;
  late MockAppConfig config;
  late Request request;

  setUp(() {
    push = MockPushService();
    keys = MockKeyService();
    checkIns = MockCheckInService();
    publisher = MockEventPublisher();
    config = MockAppConfig();

    when(config.firebaseEventsQueueUrl).thenReturn('https://sqs.test/heart-firebase-events');
    when(config.defaultLocale).thenReturn('en');
    when(
      publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
    ).thenAnswer((_) async {});
    when(push.getPushPreferences(userId: anyNamed('userId'))).thenAnswer((_) async => []);

    request = _request()
      ..pushService = push
      ..keyService = keys
      ..checkInService = checkIns
      ..events = publisher
      ..config = config;
  });

  void audience(
    String userId,
    List<({String token, String locale})> devices, {
    String? forTopic,
    String? actorName,
  }) {
    when(
      push.getPushAudience(
        userId: userId,
        topic: anyNamed('topic'),
        connectionId: anyNamed('connectionId'),
        actorId: anyNamed('actorId'),
      ),
    ).thenAnswer(
      (_) async => (blocked: false, forPerson: null, forTopic: forTopic, devices: devices, actorName: actorName),
    );
  }

  List<Map<String, dynamic>> sent() {
    return verify(
      publisher.publish(queueUrl: 'https://sqs.test/heart-firebase-events', message: captureAnyNamed('message')),
    ).captured.cast<Map<String, dynamic>>();
  }

  group('the daily digests', () {
    const digest = 'coaching.workout_digest';

    test('one person failing to get theirs does not cost the people after them', () async {
      when(push.claimDueDigests(localHour: anyNamed('localHour'))).thenAnswer(
        (_) async => [
          (userId: 'a', topic: digest),
          (userId: 'b', topic: digest),
          (userId: 'c', topic: digest),
        ],
      );
      audience('a', [(token: 't-a', locale: 'en')]);
      when(
        push.getPushAudience(
          userId: 'b',
          topic: anyNamed('topic'),
          connectionId: anyNamed('connectionId'),
          actorId: anyNamed('actorId'),
        ),
      ).thenThrow(Exception('pool timeout'));
      audience('c', [(token: 't-c', locale: 'en')]);

      await deliverDigests(request);

      expect([for (final message in sent()) ...message['tokens'] as List], ['t-a', 't-c']);
    });

    test('a digest one person still wants goes out though the topic is off', () async {
      when(push.getPushPreferences(userId: 'coach')).thenAnswer(
        (_) async => [
          (topic: digest, connectionId: null, delivery: 'off'),
          (topic: digest, connectionId: 'c-1', delivery: 'daily'),
        ],
      );
      audience('coach', [(token: 't', locale: 'en')], forTopic: 'off');

      await request.deliverDigest(userId: 'coach', topic: .coachingWorkoutDigest);

      expect(sent().single['title'], 'Your clients trained today');
    });

    test('nothing goes once the topic is off and nobody is wanted', () async {
      when(push.getPushPreferences(userId: 'coach')).thenAnswer(
        (_) async => [
          (topic: digest, connectionId: null, delivery: 'off'),
          (topic: 'coaching.message', connectionId: 'c-1', delivery: 'instant'),
        ],
      );
      audience('coach', [(token: 't', locale: 'en')], forTopic: 'off');

      await request.deliverDigest(userId: 'coach', topic: .coachingWorkoutDigest);

      verifyNever(publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('a digest says the same thing every time, so a newer one replaces one still waiting', () async {
      audience('coach', [(token: 't', locale: 'en')]);
      await request.deliverDigest(userId: 'coach', topic: .coachingWorkoutDigest);
      expect(sent().single['collapseKey'], digest);
    });
  });

  test('each client whose check-in is due is told so, and one that fails is theirs alone', () async {
    final due = [
      for (final id in ['a', 'b', 'gone', 'c'])
        (
          clientId: id,
          coachId: 'coach',
          connectionId: 'c-$id',
          dueOn: DateTime(2027, 1, 4),
          today: DateTime(2027, 1, 6),
        ),
    ];
    when(checkIns.dueCheckInReminders(fromHour: 9, toHour: 21)).thenAnswer((_) async => due);
    when(checkIns.claimCheckInReminders(any)).thenAnswer(
      (i) async => [
        ...(i.positionalArguments.single as List<CheckInReminder>).where((each) => each.clientId != 'gone'),
      ],
    );
    audience('a', [(token: 't-a', locale: 'en')], actorName: 'Alex');
    when(
      push.getPushAudience(
        userId: 'b',
        topic: anyNamed('topic'),
        connectionId: anyNamed('connectionId'),
        actorId: anyNamed('actorId'),
      ),
    ).thenThrow(Exception('pool timeout'));
    audience('c', [(token: 't-c', locale: 'ru')]);

    await remindOfCheckIns(request);

    final messages = sent();
    expect([for (final message in messages) message['title']], ['Your check-in is due', 'Пора отправить отчёт']);
    expect(messages.first['data'], {'topic': 'coaching.check_in_due', 'connectionId': 'c-a', 'dueOn': '2027-01-04'});
    expect(messages.first['collapseKey'], 'coaching.check_in_due:c-a');
    verify(push.getPushAudience(userId: 'a', topic: 'coaching.check_in_due', connectionId: 'c-a', actorId: 'coach'));
  });

  test('reminders are claimed a few at a time, so a run cut short loses only those', () async {
    when(checkIns.dueCheckInReminders(fromHour: 9, toHour: 21)).thenAnswer(
      (_) async => [
        for (var i = 0; i < 60; i++)
          (
            clientId: '$i',
            coachId: 'coach',
            connectionId: 'c-$i',
            dueOn: DateTime(2027, 1, 4),
            today: DateTime(2027, 1, 4),
          ),
      ],
    );
    when(checkIns.claimCheckInReminders(any)).thenAnswer((_) async => const []);
    await remindOfCheckIns(request);
    final claims = verify(checkIns.claimCheckInReminders(captureAny)).captured;
    expect([for (final claim in claims) (claim as List).length], [25, 25, 10]);
  });

  group('a requested push', () {
    test('someone with no name is still someone, in the push\'s language', () async {
      audience('coach', [(token: 't-en', locale: 'en'), (token: 't-ru', locale: 'ru')]);

      await pushRequested(request, {
        'type': 'push.requested',
        'userId': 'coach',
        'topic': PushTopic.invitationAccepted.key,
        'actorId': 'student',
      });

      expect(
        {for (final message in sent()) message['title']},
        {
          'Someone accepted your invitation',
          'Кто-то: приглашение принято',
        },
      );
    });

    test('two messages are two things to hear about, so neither replaces the other', () async {
      audience('coach', [(token: 't', locale: 'en')]);

      await pushRequested(request, {
        'type': 'push.requested',
        'userId': 'coach',
        'topic': PushTopic.coachingMessage.key,
        'name': 'Alex',
        'actorId': 'student',
      });

      final message = sent().single;
      expect(message['title'], 'Alex messaged you');
      expect(message.containsKey('collapseKey'), isFalse);
    });

    test('the name is the one their profile holds, and the sign-in\'s only without one', () async {
      audience('coach', [(token: 't', locale: 'en')], actorName: 'Alex Rivera');

      await pushRequested(request, {
        'type': 'push.requested',
        'userId': 'coach',
        'topic': PushTopic.coachingMessage.key,
        'name': 'alex@relay.example',
        'actorId': 'student',
      });

      expect(sent().single['title'], 'Alex Rivera messaged you');
    });

    test('a variant picks the wording, such as which thing a reaction is on', () async {
      audience('owner', [(token: 't', locale: 'en')], actorName: 'Alex');

      await pushRequested(request, {
        'type': 'push.requested',
        'userId': 'owner',
        'topic': PushTopic.reactionCreated.key,
        'variant': 'exercise_set',
        'actorId': 'friend',
      });

      expect(sent().single['title'], 'Alex reacted to your set');
    });

    test('a silent push has no words, so devices in two languages get one message', () async {
      audience('coach', [(token: 't-en', locale: 'en'), (token: 't-ru', locale: 'ru')]);

      await pushRequested(request, {
        'type': 'push.requested',
        'userId': 'coach',
        'topic': PushTopic.programChanged.key,
        'actorId': 'student',
      });

      final message = sent().single;
      expect(message['silent'], isTrue);
      expect(message['tokens'], ['t-en', 't-ru']);
    });
  });

  test('a wake for one device replaces a waiting wake for that device, and never one for another', () async {
    audience('coach', [(token: 't', locale: 'en')]);
    for (final deviceId in ['phone', 'tablet', 'phone']) {
      await pushRequested(request, {
        'type': 'push.requested',
        'userId': 'coach',
        'topic': PushTopic.queueWaiting.key,
        'actorId': 'student',
        'data': {'deviceId': deviceId},
      });
    }

    final messages = sent();
    expect(messages.map((message) => message['silent']), everyElement(isTrue));
    expect(messages.map((message) => (message['data'] as Map)['deviceId']), ['phone', 'tablet', 'phone']);
    // every app of the account hears each wake and acts only on its own device's
    expect(messages.map((message) => message['collapseKey']), [
      'security.queue_waiting:phone',
      'security.queue_waiting:tablet',
      'security.queue_waiting:phone',
    ]);
  });

  test('a change to someone\'s devices wakes their own and each person who shares keys with them', () async {
    when(keys.getKeyPeers(userId: 'student')).thenAnswer((_) async => ['coach', 'friend']);
    audience('student', [(token: 't-student', locale: 'en')]);
    audience('coach', [(token: 't-coach', locale: 'en')]);
    audience('friend', [(token: 't-friend', locale: 'en')]);

    await devicesChanged(request, {'type': 'devices.changed', 'userId': 'student'});

    final messages = sent();
    expect([for (final message in messages) ...message['tokens'] as List], ['t-student', 't-coach', 't-friend']);
    for (final message in messages) {
      expect(message['silent'], isTrue);
      expect(message['data'], {'topic': 'security.devices_changed', 'userId': 'student'});
      expect(message.containsKey('collapseKey'), isFalse, reason: 'one person\'s change mustn\'t hide another\'s');
    }
    verify(
      push.getPushAudience(
        userId: 'coach',
        topic: 'security.devices_changed',
        connectionId: anyNamed('connectionId'),
        actorId: 'student',
      ),
    );
  });
  test('a change only to their own devices wakes only those', () async {
    audience('student', [(token: 't-student', locale: 'en')]);

    await devicesChanged(request, {'type': 'devices.changed', 'userId': 'student', 'own': true});

    expect([for (final message in sent()) ...message['tokens'] as List], ['t-student']);
    verifyNever(keys.getKeyPeers(userId: anyNamed('userId')));
  });
}
