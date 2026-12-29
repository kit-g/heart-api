import 'package:heart/core/handler.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:relic/relic.dart';

/// `GET /sealed-entries?since=&limit=`: the user's entries that changed since a
/// cursor, and those removed; without one, from the beginning.
Future<SealedEntryChanges> getMySealedEntries(Request req) {
  // entries are small and many, and a new phone reads years of them
  final query = ChangesQuery.fromRequest(req, max: 1000);
  return req.sealedEntryService.getSealedEntries(userId: req.userId, since: query.since, limit: query.limit);
}

/// Answers the entry that stands, which is not the one sent when another device
/// has changed it since.
Future<Model> saveSealedEntry(Request req) async {
  final input = await SealedEntryIn.fromRequest(req, id: req.rawPathParameters[#entryId]!);
  final (entry, isNew) = await req.sealedEntryService.saveSealedEntry(userId: req.userId, entry: input.entry);
  return switch (entry) {
    null => throw const Conflict(code: 'entry_removed', reason: 'this entry was removed after this change was made'),
    final entry when isNew => Created(entry),
    final entry => entry,
  };
}

/// `204`, or the entry when it stands all the same, changed after this removal.
Future<Model> removeSealedEntry(Request req) async {
  final input = SealedEntryRemoveIn.fromRequest(req, id: req.rawPathParameters[#entryId]!);
  final stands = await req.sealedEntryService.removeSealedEntry(userId: req.userId, entryId: input.id, at: input.at);
  return stands ?? (throw const NoContent());
}
