import 'package:heart/events/uploads.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/storage/keys.dart';
import 'package:heart_models/heart_models.dart';
import 'package:aws_common/aws_common.dart';
import 'package:heart/models/errors.dart';
import 'package:mockito/mockito.dart';
import 'package:relic_core/relic_core.dart';
import 'package:test/test.dart';

import '../helpers/request.dart';
import '../mocks.mocks.dart';

Request _request() => bareRequest(path: '/events');

void main() {
  late MockApiImageDbService imageDb;
  late MockApiImageStorageService imageStorage;
  late MockApiProfileService profileService;
  late MockAppConfig config;
  late Request request;
  late List<Object> errors;

  Future<void> onError(Object error, [StackTrace? st]) async => errors.add(error);

  setUp(() {
    imageDb = MockApiImageDbService();
    imageStorage = MockApiImageStorageService();
    profileService = MockApiProfileService();
    config = MockAppConfig();
    errors = [];

    when(config.cdnAssetUrl(any)).thenAnswer((inv) => 'https://cdn.example/${inv.positionalArguments.first}');
    when(imageStorage.copyObject(fromKey: anyNamed('fromKey'), toKey: anyNamed('toKey'))).thenAnswer((_) async {});
    when(imageStorage.deleteObject(key: anyNamed('key'))).thenAnswer((_) async {});
    final dummyImage = WorkoutImage.fromJson({
      'id': 'i',
      'workoutId': 'w',
      'key': '/k',
      'url': 'https://cdn/k',
    });
    final dummyUser = User(id: 'u1');
    when(
      imageDb.recordImage(
        userId: anyNamed('userId'),
        workoutId: anyNamed('workoutId'),
        key: anyNamed('key'),
        imageUrl: anyNamed('imageUrl'),
      ),
    ).thenAnswer((_) async => dummyImage);
    when(
      profileService.updateAvatarUrl(
        userId: anyNamed('userId'),
        avatarUrl: anyNamed('avatarUrl'),
      ),
    ).thenAnswer((_) async => dummyUser);

    request = _request()
      ..imageDbService = imageDb
      ..imageStorageService = imageStorage
      ..profileService = profileService
      ..config = config;
  });

  group('imageUpload — workout image branch', () {
    const bucket = 'content-bucket';
    const uploadKey = 'uploads/abc123.jpg';

    AWSHttpException answered(int status) => AWSHttpException(
      AWSHttpRequest(method: AWSHttpMethod.get, uri: Uri.parse('https://$bucket.s3.amazonaws.com/$uploadKey')),
      'AWS API Error: $status\nBody: <Error/>',
    );

    test('an upload already gone was handled by an earlier delivery: nothing to do', () async {
      when(imageStorage.getObjectTagging(bucket, uploadKey)).thenThrow(answered(404));

      await imageUpload(request, bucket, uploadKey, onError: onError);

      verifyNever(imageStorage.copyObject(fromKey: anyNamed('fromKey'), toKey: anyNamed('toKey')));
      expect(errors, isEmpty);
    });

    test('any other failure to read the tags goes up, to be tried again', () async {
      when(imageStorage.getObjectTagging(bucket, uploadKey)).thenThrow(answered(503));

      await expectLater(imageUpload(request, bucket, uploadKey, onError: onError), throwsA(isA<AWSHttpException>()));
    });

    test('copies upload to workouts/<hash>/<imageId>.<ext>, records image, then deletes upload', () async {
      when(
        imageStorage.getObjectTagging(bucket, uploadKey),
      ).thenAnswer(
        (_) async => {
          'user-id': 'u1',
          'workout-id': 'w1',
          'image-id': 'img1',
        },
      );

      await imageUpload(request, bucket, uploadKey, onError: onError);

      verifyInOrder([
        imageStorage.copyObject(
          fromKey: uploadKey,
          toKey: argThat(matches(r'^workouts/[a-f0-9]{16}/img1\.jpg$'), named: 'toKey'),
        ),
        imageDb.recordImage(
          userId: 'u1',
          workoutId: 'w1',
          key: argThat(matches(r'^workouts/[a-f0-9]{16}/img1\.jpg$'), named: 'key'),
          imageUrl: anyNamed('imageUrl'),
        ),
        // last: until the row lands, a delivery again can do it all again
        imageStorage.deleteObject(key: uploadKey),
      ]);
      expect(errors, isEmpty);
    });

    test('uses .jpg as default extension when upload key has no extension', () async {
      when(
        imageStorage.getObjectTagging(bucket, 'uploads/abc123'),
      ).thenAnswer(
        (_) async => {
          'user-id': 'u1',
          'workout-id': 'w1',
          'image-id': 'img1',
        },
      );

      await imageUpload(request, bucket, 'uploads/abc123', onError: onError);

      verify(
        imageStorage.copyObject(
          fromKey: 'uploads/abc123',
          toKey: argThat(endsWith('.jpg'), named: 'toKey'),
        ),
      ).called(1);
    });

    test('skips when any required tag is missing', () async {
      when(
        imageStorage.getObjectTagging(bucket, uploadKey),
      ).thenAnswer(
        (_) async => {
          'user-id': 'u1',
          'workout-id': 'w1',
          // image-id missing
        },
      );

      await imageUpload(request, bucket, uploadKey, onError: onError);

      verifyNever(imageStorage.copyObject(fromKey: anyNamed('fromKey'), toKey: anyNamed('toKey')));
      verifyNever(
        imageDb.recordImage(
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          key: anyNamed('key'),
          imageUrl: anyNamed('imageUrl'),
        ),
      );
      expect(errors, isEmpty);
    });
  });

  group('imageUpload — avatar branch', () {
    const bucket = 'content-bucket';
    const uploadKey = 'uploads/avatar-u1';

    test('copies to avatars/<userId>, updates avatar URL, then deletes upload', () async {
      when(imageStorage.getObjectTagging(bucket, uploadKey)).thenAnswer(
        (_) async => {
          'kind': 'avatar',
          'user-id': 'u1',
        },
      );

      await imageUpload(request, bucket, uploadKey, onError: onError);

      verifyInOrder([
        imageStorage.copyObject(fromKey: uploadKey, toKey: 'avatars/u1'),
        profileService.updateAvatarUrl(
          userId: 'u1',
          avatarUrl: 'https://cdn.example/avatars/u1',
        ),
        imageStorage.deleteObject(key: uploadKey),
      ]);
      expect(errors, isEmpty);
    });

    test('skips when user-id is empty', () async {
      when(
        imageStorage.getObjectTagging(bucket, uploadKey),
      ).thenAnswer(
        (_) async => {
          'kind': 'avatar',
          'user-id': '',
        },
      );

      await imageUpload(request, bucket, uploadKey, onError: onError);

      verifyNever(imageStorage.copyObject(fromKey: anyNamed('fromKey'), toKey: anyNamed('toKey')));
      verifyNever(profileService.updateAvatarUrl(userId: anyNamed('userId'), avatarUrl: anyNamed('avatarUrl')));
    });
  });

  group('imageUpload — unknown tag shape', () {
    test('skips without copying, recording, or reporting an error', () async {
      when(imageStorage.getObjectTagging('b', 'k')).thenAnswer((_) async => {'kind': 'something-else'});

      await imageUpload(request, 'b', 'k', onError: onError);

      verifyNever(imageStorage.copyObject(fromKey: anyNamed('fromKey'), toKey: anyNamed('toKey')));
      verifyNever(imageStorage.deleteObject(key: anyNamed('key')));
      expect(errors, isEmpty);
    });
  });

  /// A copy whose row never lands is unreachable: the client only learns the
  /// key through the row, the destination prefix has no lifecycle rule, and the
  /// key carries a per-upload uuid so it cannot be rediscovered. The source is
  /// already deleted by then, so there is nothing to retry from either. One of
  /// these leaked into prod before this was handled.
  group('imageUpload — the record fails after the copy', () {
    const bucket = 'content-bucket';
    const uploadKey = 'uploads/abc123.jpg';

    void tagAsWorkoutImage() {
      when(imageStorage.getObjectTagging(bucket, uploadKey)).thenAnswer(
        (_) async => {
          'user-id': 'u1',
          'workout-id': 'w1',
          'image-id': 'i1',
          'kind': 'workout-image',
        },
      );
    }

    void recordFails(Object error) {
      tagAsWorkoutImage();
      when(
        imageDb.recordImage(
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          key: anyNamed('key'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenThrow(error);
    }

    final destKey = workoutImageKey(userId: 'u1', workoutId: 'w1', imageId: 'i1', ext: 'jpg');

    test("a moment's trouble leaves the copy and the upload, and goes up to be tried again", () async {
      recordFails(StateError('connection pool exhausted'));

      await expectLater(imageUpload(request, bucket, uploadKey, onError: onError), throwsA(isA<StateError>()));

      verify(imageStorage.copyObject(fromKey: uploadKey, toKey: destKey)).called(1);
      verifyNever(imageStorage.deleteObject(key: anyNamed('key')));
      expect(errors, isEmpty);
    });

    test('a failure for good removes the copy no row will point to, and reports it', () async {
      recordFails(const NotFound(type: 'Workout', id: 'w1'));

      await imageUpload(request, bucket, uploadKey, onError: onError);

      verify(imageStorage.deleteObject(key: destKey)).called(1);
      verifyNever(imageStorage.deleteObject(key: uploadKey));
      expect(errors.single, isA<NotFound>());
    });
  });
}
