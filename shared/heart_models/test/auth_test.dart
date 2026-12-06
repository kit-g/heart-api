import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

void main() {
  group(
    'User Class Tests',
    () {
      test(
        'Constructor initializes all fields correctly',
        () {
          final user = User(
            displayName: 'John Doe',
            email: 'johndoe@example.com',
            avatar: 'https://example.com/avatar.jpg',
            id: 'user123',
            createdAt: DateTime.parse('2025-01-01T12:00:00Z'),
          );

          expect(user.displayName, 'John Doe');
          expect(user.email, 'johndoe@example.com');
          expect(user.remoteAvatar, 'https://example.com/avatar.jpg');
          expect(user.id, 'user123');
          expect(user.createdAt, DateTime.parse('2025-01-01T12:00:00Z'));
        },
      );

      test(
        'toMap returns correct map representation',
        () {
          final user = User(
            displayName: 'John Doe',
            email: 'johndoe@example.com',
            avatar: 'https://example.com/avatar.jpg',
            id: 'user123',
            createdAt: DateTime.parse('2025-01-01T12:00:00Z'),
          );

          final map = user.toMap();
          expect(
            map,
            {
              'displayName': 'John Doe',
              'email': 'johndoe@example.com',
              'avatar': 'https://example.com/avatar.jpg',
              'id': 'user123',
              'createdAt': '2025-01-01T12:00:00.000Z',
              'settings': <String, dynamic>{},
              'entitlements': <String>[],
            },
          );
        },
      );

      test(
        'copyWith creates a new User with updated fields',
        () {
          final user = User(
            displayName: 'John Doe',
            email: 'johndoe@example.com',
            avatar: 'https://example.com/avatar.jpg',
            id: 'user123',
            createdAt: DateTime.parse('2025-01-01T12:00:00Z'),
          );

          final updatedUser = user.copyWith(displayName: 'Jane Doe', email: 'janedoe@example.com');

          expect(updatedUser.displayName, 'Jane Doe');
          expect(updatedUser.email, 'janedoe@example.com');
          expect(updatedUser.remoteAvatar, 'https://example.com/avatar.jpg');
          expect(updatedUser.id, 'user123');
          expect(updatedUser.createdAt, DateTime.parse('2025-01-01T12:00:00Z'));
        },
      );

      test(
        'copyWith keeps original fields when no arguments are passed',
        () {
          final user = User(
            displayName: 'John Doe',
            email: 'johndoe@example.com',
            avatar: 'https://example.com/avatar.jpg',
            id: 'user123',
            createdAt: DateTime.parse('2025-01-01T12:00:00Z'),
          );

          final updatedUser = user.copyWith();

          expect(updatedUser.displayName, 'John Doe');
          expect(updatedUser.email, 'johndoe@example.com');
          expect(updatedUser.remoteAvatar, 'https://example.com/avatar.jpg');
          expect(updatedUser.id, 'user123');
          expect(updatedUser.createdAt, DateTime.parse('2025-01-01T12:00:00Z'));
        },
      );

      test(
        'Handles null fields correctly',
        () {
          final user = User(
            id: 'user123',
          );

          expect(user.displayName, null);
          expect(user.email, null);
          expect(user.remoteAvatar, null);
          expect(user.id, 'user123');
          expect(user.createdAt, null);
        },
      );
    },
  );

  group('Profile', () {
    test('reads the name as the server sends it, as earlier builds stored it, and from a user', () {
      final sent = Profile.fromJson({'id': 'coach-1', 'name': 'Coach', 'avatar': 'a.png'});
      expect(sent.name, 'Coach');
      expect(Profile.fromJson({'id': 'coach-1', 'username': 'Stored'}).name, 'Stored');
      expect(Profile.fromJson({'id': 'coach-1', 'name': 'Coach', 'username': 'Stored'}).name, 'Coach');
      expect(Profile.fromJson(User(id: 'u1', displayName: 'Dana').toMap()).name, 'Dana');

      final again = Profile.fromJson(sent.toMap());
      expect(again.id, 'coach-1');
      expect(again.name, 'Coach');
      expect(again.avatar, 'a.png');
    });

    test('writes the name where earlier builds read it too', () {
      final map = Profile(id: 'coach-1', name: 'Coach').toMap();
      expect(map['name'], 'Coach');
      expect(map['username'], 'Coach');
    });

    test('a template rebuilt from its own map keeps who assigned it', () {
      final template = Template.fromJson({
        'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6',
        'name': 'Day A',
        'order': 0,
        'exercises': <Object>[],
        'assignedBy': {'id': 'coach-1', 'username': 'Coach'},
      });
      final rebuilt = Template.fromJson(template.toMap());
      expect(rebuilt.assignedBy?.name, 'Coach');
    });
  });
}
