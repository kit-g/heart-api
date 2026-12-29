import 'package:heart_models/heart_models.dart';

import 'changes.dart';

/// What people log about their bodies, sealed to their own devices
/// (heart-api#564). Nothing here opens an entry or knows what it holds.
abstract interface class SealedEntryService {
  /// [userId]'s entries changed since a cursor, and those removed; with none,
  /// from the beginning.
  Future<SealedEntryChanges> getSealedEntries({required String userId, ChangeCursor? since, int limit = 100});

  /// Stores [entry], unless a later change to it already stands. Returns the one
  /// that stands and whether it is new; null when a later removal does.
  Future<(SealedEntry?, bool created)> saveSealedEntry({required String userId, required SealedEntry entry});

  /// Takes the entry away as of [at], now without one, unless it was changed
  /// since: then it stands, and is returned.
  Future<SealedEntry?> removeSealedEntry({required String userId, required String entryId, DateTime? at});
}
