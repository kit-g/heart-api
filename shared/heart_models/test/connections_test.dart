import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'wire.dart';

void main() {
  group('ConnectionRole', () {
    test('fromString parses correctly', () {
      expect(ConnectionRole.fromString('COACH'), equals(ConnectionRole.coach));
      expect(
        ConnectionRole.fromString('student'),
        equals(ConnectionRole.student),
      );
      expect(ConnectionRole.fromString('PeEr'), equals(ConnectionRole.peer));
    });

    // It used to fall back to peer, so asking to be someone's coach and typo'ing
    // it produced a peer connection and a 200.
    test('fromString throws on an unknown role rather than defaulting', () {
      expect(() => ConnectionRole.fromString('unknown'), throwsArgumentError);
      expect(() => ConnectionRole.fromString(''), throwsArgumentError);
    });

    test('reciprocal returns the opposite role', () {
      expect(ConnectionRole.coach.reciprocal, equals(ConnectionRole.student));
      expect(ConnectionRole.student.reciprocal, equals(ConnectionRole.coach));
      expect(ConnectionRole.peer.reciprocal, equals(ConnectionRole.peer));
    });
  });

  group('ConnectionDomain', () {
    test('fromString parses correctly', () {
      expect(
        ConnectionDomain.fromString('fitness'),
        equals(ConnectionDomain.fitness),
      );
      expect(
        ConnectionDomain.fromString('SWIMMING'),
        equals(ConnectionDomain.swimming),
      );
      expect(
        ConnectionDomain.fromString('RuNnInG'),
        equals(ConnectionDomain.running),
      );
      expect(
        ConnectionDomain.fromString('general'),
        equals(ConnectionDomain.general),
      );
    });

    test('fromString throws on an unknown domain rather than defaulting', () {
      expect(() => ConnectionDomain.fromString('unknown'), throwsArgumentError);
    });
  });

  group('ConnectionStatus', () {
    test('fromString parses correctly', () {
      expect(
        ConnectionStatus.fromString('pending'),
        equals(ConnectionStatus.pending),
      );
      expect(
        ConnectionStatus.fromString('ACTIVE'),
        equals(ConnectionStatus.active),
      );
      expect(
        ConnectionStatus.fromString('blocked'),
        equals(ConnectionStatus.blocked),
      );
    });

    test('fromString throws on an unknown status rather than defaulting', () {
      expect(() => ConnectionStatus.fromString('unknown'), throwsArgumentError);
    });

    test('accepting and declining are the target\'s alone', () {
      expect(ConnectionStatus.active.isTheTargetsAlone, isTrue);
      expect(ConnectionStatus.declined.isTheTargetsAlone, isTrue);
      for (final other in [
        ConnectionStatus.pending,
        ConnectionStatus.paused,
        ConnectionStatus.severed,
        ConnectionStatus.blocked,
      ]) {
        expect(
          other.isTheTargetsAlone,
          isFalse,
          reason: '${other.name} is either party\'s to make',
        );
      }
    });

    test('canTransitionTo enforces valid state changes', () {
      // Same state transition is blocked
      expect(
        ConnectionStatus.active.canTransitionTo(ConnectionStatus.active),
        isFalse,
      );

      // Pending transitions
      expect(
        ConnectionStatus.pending.canTransitionTo(ConnectionStatus.active),
        isTrue,
      );
      expect(
        ConnectionStatus.pending.canTransitionTo(ConnectionStatus.declined),
        isTrue,
      );
      expect(
        ConnectionStatus.pending.canTransitionTo(ConnectionStatus.severed),
        isFalse,
      );

      // Active transitions
      expect(
        ConnectionStatus.active.canTransitionTo(ConnectionStatus.paused),
        isTrue,
      );
      expect(
        ConnectionStatus.active.canTransitionTo(ConnectionStatus.severed),
        isTrue,
      );
      expect(
        ConnectionStatus.active.canTransitionTo(ConnectionStatus.pending),
        isFalse,
      );

      // Paused transitions
      expect(
        ConnectionStatus.paused.canTransitionTo(ConnectionStatus.active),
        isTrue,
      );
      expect(
        ConnectionStatus.paused.canTransitionTo(ConnectionStatus.severed),
        isTrue,
      );

      // Blocked transitions
      expect(
        ConnectionStatus.blocked.canTransitionTo(ConnectionStatus.severed),
        isTrue,
      );
      expect(
        ConnectionStatus.blocked.canTransitionTo(ConnectionStatus.active),
        isFalse,
      );
    });
  });

  group('Connection', () {
    final now = DateTime.utc(2025, 1, 1, 12, 0, 0);

    test('fromRow parses database row correctly', () {
      final row = {
        'target_id': 'user_123',
        'role': 'COACH',
        'domain': 'fitness',
        'status': 'active',
        'created_at': now.toIso8601String(),
      };

      final connection = Connection.fromRow(row);

      expect(connection.targetId, equals('user_123'));
      expect(connection.role, equals(ConnectionRole.coach));
      expect(connection.domain, equals(ConnectionDomain.fitness));
      expect(connection.status, equals(ConnectionStatus.active));
      expect(connection.createdAt, equals(now));
    });

    test('toMap converts model to JSON format', () {
      final connection = Connection(
        targetId: 'user_123',
        role: ConnectionRole.student,
        domain: ConnectionDomain.swimming,
        status: ConnectionStatus.pending,
        createdAt: now,
      );

      final map = connection.toMap();

      expect(
        map,
        equals({
          'targetId': 'user_123',
          'role': 'student',
          'domain': 'swimming',
          'status': 'pending',
          'createdAt': now.toIso8601String(),
          'shares': <String>[],
        }),
      );
    });
  });

  group('ConnectionListResponse', () {
    test('toMap serializes list of connections', () {
      final now = DateTime.utc(2025, 1, 1, 12, 0, 0);
      final c1 = Connection(
        targetId: 'user_1',
        role: ConnectionRole.peer,
        domain: ConnectionDomain.general,
        status: ConnectionStatus.active,
        createdAt: now,
      );

      final response = ConnectionListResponse([c1]);

      expect(
        response.toMap(),
        equals({
          'connections': [
            {
              'targetId': 'user_1',
              'role': 'peer',
              'domain': 'general',
              'status': 'active',
              'createdAt': now.toIso8601String(),
              'shares': <String>[],
            },
          ],
        }),
      );
    });
  });

  group('coaching fields', () {
    test('read from a row, and written back', () {
      final connection = Connection.fromRow({
        'connection_id': '01900000-0000-7000-8000-000000000001',
        'target_id': 'u',
        'role': 'COACH',
        'domain': 'fitness',
        'status': 'active',
        'created_at': DateTime.utc(2026),
        'accepted_at': DateTime.utc(2026, 2),
        'shares': ['goals', 'a_later_share'],
      });
      expect(
        connection.toMap(),
        containsPair('connectionId', '01900000-0000-7000-8000-000000000001'),
      );
      expect(
        connection.toMap(),
        containsPair('acceptedAt', '2026-02-01T00:00:00.000Z'),
      );
      expect(connection.shares, [
        'goals',
        'a_later_share',
      ], reason: 'a share this build does not know is kept');
    });

    test('says whether the reader gave the other person their name, false when not said', () {
      final row = {
        'target_id': 'u',
        'role': 'COACH',
        'domain': 'fitness',
        'status': 'active',
        'created_at': DateTime.utc(2026),
        'username': 'Sam',
      };
      final named = Connection.fromRow({...row, 'named_by_you': true});
      expect(named.namedByYou, isTrue);
      expect(Connection.fromJson(named.toMap()).namedByYou, isTrue);
      expect(Connection.fromRow(row).namedByYou, isFalse);
      expect(
        Connection.fromJson(
          Connection.fromRow(row).toMap()..remove('namedByYou'),
        ).namedByYou,
        isFalse,
      );
    });

    test('says whether the reader set the name, and what taking it back returns to, absent when not said', () {
      final row = {
        'target_id': 'u',
        'role': 'COACH',
        'domain': 'fitness',
        'status': 'active',
        'created_at': DateTime.utc(2026),
        'username': 'Sam',
        'named_by_you': true,
      };
      final set = Connection.fromRow({
        ...row,
        'name_set_by_you': true,
        'fallback_name': 'Sam from the gym',
      });
      final read = Connection.fromJson(set.toMap());
      expect(
        (read.nameSetByYou, read.fallbackName),
        (true, 'Sam from the gym'),
      );

      final invited = Connection.fromRow(row).toMap();
      expect(
        invited.containsKey('nameSetByYou') || invited.containsKey('fallbackName'),
        isFalse,
      );
      expect(
        (
          Connection.fromJson(invited).nameSetByYou,
          Connection.fromJson(invited).fallbackName,
        ),
        (false, null),
      );
    });

    test('says who the other person is, and reads one that does not', () {
      final connection = Connection.fromRow({
        'target_id': 'u',
        'role': 'STUDENT',
        'domain': 'fitness',
        'status': 'active',
        'created_at': DateTime.utc(2026),
        'username': 'Alex',
        'avatar_url': 'https://example.com/a.jpg',
      });
      final read = Connection.fromJson(connection.toMap());
      expect((read.name, read.avatar), ('Alex', 'https://example.com/a.jpg'));

      final unnamed = Connection.fromJson({
        'targetId': 'u',
        'role': 'student',
        'domain': 'fitness',
        'status': 'active',
        'createdAt': '2026-01-01T00:00:00.000Z',
      });
      expect((unnamed.name, unnamed.avatar), (null, null));
      expect(unnamed.toMap().keys, isNot(contains('name')));
    });

    test('ConnectionShare refuses an unknown value', () {
      expect(ConnectionShare.fromString('goals'), ConnectionShare.goals);
      expect(
        ConnectionShare.fromString('assistant'),
        ConnectionShare.assistant,
      );
      expect(() => ConnectionShare.fromString('photos'), throwsArgumentError);
    });
  });

  test('HiddenWorkout round-trips', () {
    final hidden = HiddenWorkout(id: 'w', at: DateTime.utc(2026));
    expect(HiddenWorkout.fromJson(hidden.toMap()).at, DateTime.utc(2026));
  });

  test('User carries entitlements', () {
    final user = User.fromRow({
      'id': 'u',
      'entitlements': ['coach'],
    });
    expect(user.toMap()['entitlements'], ['coach']);
    expect(User.fromJson(user.toMap()).entitlements, ['coach']);
    expect(User.fromRow({'id': 'u'}).entitlements, isEmpty);
  });

  group('invitations', () {
    test('an invitation round-trips, and a status this build does not know is kept', () {
      final invitation = Invitation.fromJson({
        'id': 'i',
        'name': 'Alex',
        'status': 'a_later_status',
        'role': 'COACH',
        'domain': 'fitness',
        'expiresAt': '2026-01-08T00:00:00.000Z',
        'createdAt': '2026-01-01T00:00:00.000Z',
      });
      expect(invitation.status, 'a_later_status');
      expect(invitation.toMap().containsKey('token'), isFalse);
    });

    test('a preview says who is asking and whether the link is good', () {
      expect(InvitationPreview(good: false).toMap(), {'good': false});
      expect(
        InvitationPreview.fromJson({'inviterName': 'Alex', 'good': true}).inviterName,
        'Alex',
      );
    });
  });

  group('keys', () {
    test(
      'a device round-trips, with a single-use key when it answers a claim',
      () {
        final device = CryptoDevice.fromJson({
          'id': 'd',
          'userId': 'u',
          'identityKey': 'i',
          'signingKey': 's',
          'fallbackKey': 'f',
          'createdAt': '2026-01-01T00:00:00.000Z',
          'oneTimeKeyId': 'k',
          'oneTimeKey': 'v',
        });
        expect(device.toMap()['oneTimeKey'], 'v');
        expect(device.toMap().containsKey('signature'), isFalse);
      },
    );

    test('a queued item round-trips', () {
      final item = QueuedItem(
        id: 'q',
        recipientDeviceId: 'd',
        kind: 'key',
        content: 'sealed',
        createdAt: DateTime.utc(2026),
      );
      expect(QueuedItem.fromJson(item.toMap()).content, 'sealed');
    });
  });
  group('Connection on the wire', () {
    const connection = '01900000-0000-7000-8000-000000000001';
    final at = DateTime.utc(2026, 11, 1, 9, 30);
    final later = DateTime.utc(2026, 11, 2, 18);

    final accepted = Connection.fromRow({
      'target_id': 'coach',
      'role': 'COACH',
      'domain': 'fitness',
      'status': 'active',
      'created_at': at,
      'connection_id': connection,
      'accepted_at': later,
      'shares': ['history'],
    });

    test('Connection round-trips, as a list too', () {
      expectRoundTrip(accepted, Connection.fromJson);
      expectRoundTrip(
        ConnectionListResponse([accepted]),
        ConnectionListResponse.fromJson,
      );
    });

    test('Connection reads the API body, a share it does not know too', () {
      final read = Connection.fromJson({
        ...wire(accepted),
        'shares': ['history', 'something_new'],
      });
      expect(
        (read.role, read.domain, read.status),
        (
          ConnectionRole.coach,
          ConnectionDomain.fitness,
          ConnectionStatus.active,
        ),
      );
      expect(read.acceptedAt, later);
      expect(read.shares, ['history', 'something_new']);
    });

    test('the upper-case words an earlier server wrote still read', () {
      final read = Connection.fromJson({
        ...wire(accepted),
        'role': 'COACH',
        'domain': 'FITNESS',
      });
      expect(
        (read.role, read.domain),
        (ConnectionRole.coach, ConnectionDomain.fitness),
      );
    });

    test('a connection in a status this build does not know leaves the rest of the list', () {
      final read = ConnectionListResponse.fromJson({
        'connections': [
          {...wire(accepted), 'status': 'something_new'},
          wire(accepted),
        ],
      });
      expect(read.connections, hasLength(1));
    });
  });
}
