import 'package:heart/globals/config.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/events/failures.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/storage/keys.dart';
import 'package:heart_aws/heart_aws.dart';
import 'package:logging/logging.dart' as logging;
import 'package:postgres/postgres.dart' show ServerException;
import 'package:relic/relic.dart';

final _logger = logging.Logger('uploads');

Future<void> imageUpload(
  Request request,
  String bucket,
  String uploadKey, {
  required Future<void> Function(Object error, [StackTrace? st]) onError,
}) async {
  final storage = request.imageStorageService;

  /// Copies the upload to [destinationKey], runs [record], and only then
  /// deletes the upload: until the row lands, a delivery of this record again
  /// can do it all again, to the same key, since the key is the upload's own.
  ///
  /// A failure worth another try leaves everything as it was and goes up, so
  /// the record is delivered again. One that can't change removes the copy,
  /// which no row would ever point to, reports through [onError] and leaves
  /// the upload to expire. A row already there for the key is this upload
  /// recorded by a delivery that ran at the same time: done.
  Future<void> copyAndRecord(String destinationKey, Future<void> Function() record) async {
    await storage.copyObject(fromKey: uploadKey, toKey: destinationKey);
    try {
      await record();
    } catch (e, st) {
      switch (e) {
        case ServerException(code: '23505', constraintName: 'workout_images_key_key'):
          _logger.info('$destinationKey is already recorded; a delivery at the same time did it');
        case _ when !e.permanent:
          rethrow;
        default:
          await storage.deleteObject(key: destinationKey);
          _logger.severe('recording $destinationKey failed for good; the copy was removed', e, st);
          await onError(e, st);
          return;
      }
    }
    await storage.deleteObject(key: uploadKey);
  }

  final Map<String, String> tags;
  try {
    tags = await storage.getObjectTagging(bucket, uploadKey);
  } on AWSHttpException catch (e) {
    // the upload is gone: an earlier delivery recorded it and deleted it
    if (e.status == 404) {
      _logger.info('upload $uploadKey is gone; an earlier delivery handled it');
      return;
    }
    rethrow;
  }

  try {
    switch (tags) {
      // workout image
      case {
            'user-id': String userId,
            'workout-id': String workoutId,
            'image-id': String imageId,
          }
          when [userId, workoutId, imageId].every((attr) => attr.isNotEmpty):
        final ext = uploadKey.contains('.') ? uploadKey.split('.').last : 'jpg';
        final destKey = workoutImageKey(userId: userId, workoutId: workoutId, imageId: imageId, ext: ext);
        await copyAndRecord(
          destKey,
          () => request.imageDbService.recordImage(
            userId: userId,
            workoutId: workoutId,
            key: destKey,
            imageUrl: request.config.cdnAssetUrl,
          ),
        );

      // avatar
      case {
            'kind': 'avatar',
            'user-id': String userId,
          }
          when userId.isNotEmpty:
        // The key is derived from the user id alone, so a copy whose row
        // failed is one object the next upload overwrites, not a new orphan.
        await copyAndRecord(
          'avatars/$userId',
          () => request.profileService.updateAvatarUrl(
            userId: userId,
            avatarUrl: request.config.cdnAssetUrl('avatars/$userId'),
          ),
        );

      // Neither shape: the upload carried tags this handler does not know, so
      // nothing was copied and nothing recorded. Silence here is how an upload
      // that lands in `uploads/` and is expired a day later by lifecycle looks
      // exactly like one that worked.
      default:
        _logger.warning('upload $uploadKey in $bucket matched no handler; tags: $tags');
    }
  } on AWSHttpException catch (e, st) {
    // a moment's trouble goes up, to be tried again; anything else is reported
    if (e.transient) rethrow;
    await onError(e, st);
  }
}
