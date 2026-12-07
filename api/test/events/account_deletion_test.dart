import 'package:heart/events/account_deletion.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/middleware/apple.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart_models/heart_models.dart' show User;
import 'package:mockito/mockito.dart';
import 'package:relic_core/relic_core.dart';
import 'package:test/test.dart';

import '../helpers/request.dart';
import '../mocks.mocks.dart';

Request _request() => bareRequest(path: '/events');

void main() {
  group('accountDeletion', () {
    late MockApiImageDbService imageDb;
    late MockApiImageStorageService imageStorage;
    late MockApiProfileService profileService;
    late MockEventPublisher publisher;
    late MockAppleIdentityService apple;
    late MockAppConfig config;
    late Request request;

    setUp(() {
      imageDb = MockApiImageDbService();
      imageStorage = MockApiImageStorageService();
      profileService = MockApiProfileService();
      publisher = MockEventPublisher();
      apple = MockAppleIdentityService();
      config = MockAppConfig();
      when(config.firebaseEventsQueueUrl).thenReturn('https://sqs.test/heart-firebase-events');
      when(
        publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ).thenAnswer((_) async {});
      // The common case: no Apple grant to revoke.
      when(profileService.getAppleGrant(userId: anyNamed('userId'))).thenAnswer((_) async => null);
      when(
        apple.revokeGrant(refreshToken: anyNamed('refreshToken'), clientId: anyNamed('clientId')),
      ).thenAnswer((_) async {});

      request = _request()
        ..imageDbService = imageDb
        ..imageStorageService = imageStorage
        ..profileService = profileService
        ..config = config
        ..events = publisher
        ..apple = apple;
    });

    test('deletes profile and fans out to firebase when user has no images', () async {
      when(imageDb.getUserImageKeys(userId: 'u1')).thenAnswer((_) async => []);
      when(profileService.deleteAccount(userId: 'u1')).thenAnswer((_) async {});

      await accountDeletion(request, 'u1');

      verify(imageDb.getUserImageKeys(userId: 'u1')).called(1);
      verify(profileService.deleteAccount(userId: 'u1')).called(1);
      // no row lists the avatar, so its key is deleted whether there is one or not
      verify(imageStorage.deleteObject(key: 'avatars/u1')).called(1);
      verifyNoMoreInteractions(imageStorage);
      verify(
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-firebase-events',
          message: {'type': 'account.delete', 'uid': 'u1'},
        ),
      ).called(1);
    });

    test('deletes each S3 image, then profile, then fans out to firebase', () async {
      when(
        imageDb.getUserImageKeys(userId: 'u1'),
      ).thenAnswer(
        (_) async => [
          'workouts/abc/img1.jpg',
          'workouts/abc/img2.jpg',
        ],
      );
      when(imageStorage.deleteObject(key: anyNamed('key'))).thenAnswer((_) async {});
      when(profileService.deleteAccount(userId: 'u1')).thenAnswer((_) async {});

      await accountDeletion(request, 'u1');

      verifyInOrder([
        imageStorage.deleteObject(key: 'workouts/abc/img1.jpg'),
        imageStorage.deleteObject(key: 'workouts/abc/img2.jpg'),
        profileService.deleteAccount(userId: 'u1'),
        publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ]);
    });

    test('does not delete profile or fan out if S3 cleanup throws', () async {
      when(imageDb.getUserImageKeys(userId: 'u1')).thenAnswer((_) async => ['workouts/x.jpg']);
      when(imageStorage.deleteObject(key: 'workouts/x.jpg')).thenThrow(Exception('S3 down'));

      expect(
        () => accountDeletion(request, 'u1'),
        throwsA(isA<Exception>()),
      );

      await pumpEventQueue();
      verifyNever(profileService.deleteAccount(userId: 'u1'));
      verifyNever(publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('a non-Apple account never reaches Apple', () async {
      when(imageDb.getUserImageKeys(userId: 'u1')).thenAnswer((_) async => []);
      when(profileService.deleteAccount(userId: 'u1')).thenAnswer((_) async {});

      await accountDeletion(request, 'u1');

      verifyNever(apple.revokeGrant(refreshToken: anyNamed('refreshToken'), clientId: anyNamed('clientId')));
    });

    test('revokes the Apple grant before the profile row that holds it is deleted', () async {
      when(imageDb.getUserImageKeys(userId: 'u1')).thenAnswer((_) async => ['workouts/x.jpg']);
      when(imageStorage.deleteObject(key: anyNamed('key'))).thenAnswer((_) async {});
      when(profileService.deleteAccount(userId: 'u1')).thenAnswer((_) async {});
      when(
        profileService.getAppleGrant(userId: 'u1'),
      ).thenAnswer((_) async => (refreshToken: 'r-token', clientId: 'me.heart-of.ios'));

      await accountDeletion(request, 'u1');

      verifyInOrder([
        profileService.getAppleGrant(userId: 'u1'),
        imageStorage.deleteObject(key: 'workouts/x.jpg'),
        apple.revokeGrant(refreshToken: 'r-token', clientId: 'me.heart-of.ios'),
        profileService.deleteAccount(userId: 'u1'),
        publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ]);
    });

    test('a revoke Apple refuses still deletes the account', () async {
      when(imageDb.getUserImageKeys(userId: 'u1')).thenAnswer((_) async => []);
      when(profileService.deleteAccount(userId: 'u1')).thenAnswer((_) async {});
      when(
        profileService.getAppleGrant(userId: 'u1'),
      ).thenAnswer((_) async => (refreshToken: 'expired', clientId: 'me.heart-of.ios'));

      await accountDeletion(request, 'u1');

      verify(profileService.deleteAccount(userId: 'u1')).called(1);
      verify(
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-firebase-events',
          message: {'type': 'account.delete', 'uid': 'u1'},
        ),
      ).called(1);
    });
  });

  group('overdue deletions', () {
    late MockApiImageDbService imageDb;
    late MockApiImageStorageService imageStorage;
    late MockApiProfileService profileService;
    late MockEventPublisher publisher;
    late MockAppConfig config;
    late Request request;

    const grace = Duration(hours: 1);

    User profile({DateTime? due}) => User(id: 'u1', email: 'u1@test.local', scheduledForDeletionAt: due);

    setUp(() {
      imageDb = MockApiImageDbService();
      imageStorage = MockApiImageStorageService();
      profileService = MockApiProfileService();
      publisher = MockEventPublisher();
      config = MockAppConfig();
      when(config.eventsQueueUrl).thenReturn('https://sqs.test/heart-events');
      when(config.firebaseEventsQueueUrl).thenReturn('https://sqs.test/heart-firebase-events');
      when(
        publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ).thenAnswer((_) async {});
      when(profileService.getAppleGrant(userId: anyNamed('userId'))).thenAnswer((_) async => null);
      when(profileService.deleteOverdueAccount(userId: anyNamed('userId'))).thenAnswer((_) async => true);
      when(imageDb.getUserImageKeys(userId: anyNamed('userId'))).thenAnswer((_) async => []);
      when(imageStorage.deleteObject(key: anyNamed('key'))).thenAnswer((_) async {});

      request = _request()
        ..imageDbService = imageDb
        ..imageStorageService = imageStorage
        ..profileService = profileService
        ..config = config
        ..events = publisher
        ..apple = MockAppleIdentityService();
    });

    test('the sweep sends each overdue account for deletion as an event of its own', () async {
      when(profileService.getOverdueDeletions(grace: grace, limit: 500)).thenAnswer((_) async => ['u1', 'u2']);

      await sweepOverdueDeletions(request);

      verifyInOrder([
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-events',
          message: {'type': 'account.deletion.overdue', 'userId': 'u1'},
        ),
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-events',
          message: {'type': 'account.deletion.overdue', 'userId': 'u2'},
        ),
      ]);
      verifyNever(profileService.deleteOverdueAccount(userId: anyNamed('userId')));
    });

    test('off the hourly schedule the sweep runs in one hour of the day', () async {
      when(profileService.getOverdueDeletions(grace: grace, limit: 500)).thenAnswer((_) async => ['u1']);

      await sweepOverdueDeletionsDaily(request, now: DateTime.utc(2026, 12, 6, overdueSweepHour - 1, 45));
      await sweepOverdueDeletionsDaily(request, now: DateTime.utc(2026, 12, 6, overdueSweepHour + 1, 45));
      verifyNever(profileService.getOverdueDeletions(grace: anyNamed('grace'), limit: anyNamed('limit')));

      await sweepOverdueDeletionsDaily(request, now: DateTime.utc(2026, 12, 6, overdueSweepHour, 45));
      verify(
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-events',
          message: {'type': 'account.deletion.overdue', 'userId': 'u1'},
        ),
      ).called(1);
    });

    test('with nothing overdue the sweep sends nothing', () async {
      when(profileService.getOverdueDeletions(grace: grace, limit: 500)).thenAnswer((_) async => []);
      await sweepOverdueDeletions(request);
      verifyNever(publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('an account still overdue is deleted, by the delete that checks the date again', () async {
      when(
        profileService.getProfile('u1'),
      ).thenAnswer((_) async => profile(due: DateTime.timestamp().subtract(const Duration(days: 2))));

      await overdueAccountDeletion(request, 'u1');

      verify(imageStorage.deleteObject(key: 'avatars/u1')).called(1);
      verify(profileService.deleteOverdueAccount(userId: 'u1')).called(1);
      verifyNever(profileService.deleteAccount(userId: anyNamed('userId')));
      verify(
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-firebase-events',
          message: {'type': 'account.delete', 'uid': 'u1'},
        ),
      ).called(1);
    });

    test('one whose deletion was called off since the sweep is left alone', () async {
      when(profileService.getProfile('u1')).thenAnswer((_) async => profile());

      await overdueAccountDeletion(request, 'u1');

      verifyNever(imageStorage.deleteObject(key: anyNamed('key')));
      verifyNever(profileService.deleteOverdueAccount(userId: anyNamed('userId')));
      verifyNever(publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('one called off while it was being deleted keeps its account, and Firebase is told nothing', () async {
      when(
        profileService.getProfile('u1'),
      ).thenAnswer((_) async => profile(due: DateTime.timestamp().subtract(const Duration(days: 2))));
      when(profileService.deleteOverdueAccount(userId: 'u1')).thenAnswer((_) async => false);

      await overdueAccountDeletion(request, 'u1');

      verifyNever(publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test('an account whose profile is already gone has only its last step sent again', () async {
      when(profileService.getProfile('u1')).thenAnswer((_) async => null);

      await overdueAccountDeletion(request, 'u1');

      verifyNever(profileService.deleteOverdueAccount(userId: anyNamed('userId')));
      verify(
        publisher.publish(
          queueUrl: 'https://sqs.test/heart-firebase-events',
          message: {'type': 'account.delete', 'uid': 'u1'},
        ),
      ).called(1);
    });

    test('a failure goes up, so the record is delivered again', () async {
      when(
        profileService.getProfile('u1'),
      ).thenAnswer((_) async => profile(due: DateTime.timestamp().subtract(const Duration(days: 2))));
      when(profileService.deleteOverdueAccount(userId: 'u1')).thenThrow(StateError('the database timed out'));

      await expectLater(overdueAccountDeletion(request, 'u1'), throwsA(isA<StateError>()));
      verifyNever(publisher.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });
  });
}
