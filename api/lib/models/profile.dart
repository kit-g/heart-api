import 'package:heart_models/heart_models.dart';

import 'apple.dart';

abstract interface class ApiProfileService {
  Future<User> upsertProfile(User user);

  /// The stored profile, or null when [userId] has none.
  Future<User?> getProfile(String userId);

  Future<User> scheduleAccountDeletion({
    required String userId,
    String? scheduleArn,
    DateTime? scheduledAt,
    AppleGrant? appleGrant,
  });

  /// The Apple grant held for [userId]'s pending deletion, or null when there
  /// is none — a non-Apple account, an exchange that failed, or a profile that
  /// a retry already deleted.
  Future<AppleGrant?> getAppleGrant({required String userId});

  Future<User> undoAccountDeletion({required String userId});

  Future<User> updateAvatarUrl({required String userId, String? avatarUrl});

  Future<void> deleteAccount({required String userId});

  /// Deletes [userId]'s account if its deletion date still stands and has
  /// passed. False when it doesn't, or the account is already gone.
  Future<bool> deleteOverdueAccount({required String userId});

  /// The accounts whose deletion date passed more than [grace] ago and that
  /// are still here, longest overdue first, at most [limit].
  Future<List<String>> getOverdueDeletions({required Duration grace, required int limit});

  /// Per-collection row counts for everything [userId] owns — what a data
  /// export has to carry, so the app can check its local mirror against it.
  ///
  /// API-only, like [ApiExercisePreferenceService]: the app implements no
  /// server-side counting, so this has no place on a shared interface.
  Future<AccountSummary> getAccountSummary(String userId);
}
