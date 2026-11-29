import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/models/errors.dart';
import 'package:heart/models/pagination.dart';
import 'package:heart/models/roster.dart';
import 'package:heart/routes/program_changes.dart' show getCopies;
import 'package:heart/routes/skips.dart' show getTargetUserSkipsFor;
import 'package:heart/routes/workouts.dart' show getTargetUserWorkoutsFor;
import 'package:heart_models/heart_models.dart';
import 'package:logging/logging.dart' as logging;
import 'package:relic/relic.dart';

final _logger = logging.Logger('Roster');

/// Works out what changed since the coach last looked, from what they can read,
/// so a coach pays only for that. Position is a fold in Dart, which is why this isn't
/// a query. A program counts as ending in its last week, and not once it's finished.
Future<void> refreshRoster(Request req) async {
  final dirty = await req.rosterService.getDirtySummaries(coachId: req.userId);
  for (final summary in dirty) {
    try {
      await _refreshSummary(req, summary);
    } catch (error, stack) {
      // one client's data shouldn't take the coach's whole roster with it: this one
      // stays dirty and shows what it last showed
      _logger.warning('could not work out a summary for ${summary.connectionId}', error, stack);
    }
  }
}

Future<void> _refreshSummary(Request req, DirtySummary summary) async {
  final program = summary.program;
  final position = switch (program) {
    null => null,
    final Program copy => await _positionOf(req, summary, copy),
  };
  final weeks = program?.weeks;
  await req.rosterService.refreshSummary(
    connectionId: summary.connectionId,
    coachId: summary.coachId,
    studentId: summary.studentId,
    generation: summary.generation,
    programId: program?.id,
    programName: program?.name,
    programWeek: position?.week,
    programWeeks: weeks,
    ending: weeks != null && position != null && !position.finished && position.week >= weeks,
  );
}

Future<ProgramPosition> _positionOf(Request req, DirtySummary summary, Program copy) async {
  final (marks, actions) = await (
    req.programChangeService.getVisibleMarks(
      readerId: summary.coachId,
      ownerId: summary.studentId,
      programId: copy.id!,
    ),
    req.programService.getProgramActions(userId: summary.studentId, programId: copy.id!),
  ).wait;
  return ProgramPosition.of(copy, marks: marks, actions: actions, now: DateTime.timestamp());
}

/// The first page of the current roster works out what changed; later pages read
/// what it left, so a client's rank can't move between pages, and former clients
/// show nothing a refresh would change.
Future<Paginated<ClientSummary>> getRoster(Request req) async {
  final query = RosterQuery.fromRequest(req);
  if (query.cursor == null && !query.former) await refreshRoster(req);
  final page = await req.rosterService.getRoster(
    coachId: req.userId,
    reason: query.reason,
    former: query.former,
    cursor: query.cursor,
    limit: query.limit,
  );
  return Paginated<ClientSummary>.from(
    page,
    itemsKey: 'clients',
    cursorOf: (client) => OrderedCursor(
      order: !query.former && client.reasons.isEmpty ? 1 : 0,
      id: client.connectionId,
    ).toString(),
  );
}

Future<Model> markClientReviewed(Request req) async {
  final input = await ClientReviewedIn.fromRequest(req);
  final reviewed = await req.rosterService.markReviewed(
    coachId: req.userId,
    connectionId: input.connectionId,
    at: input.at,
  );
  if (!reviewed) throw NotFound(type: 'Client', id: input.connectionId);
  throw const NoContent();
}

Future<Paginated<CoachFeedItem>> getCoachFeed(Request req) async {
  final query = CoachFeedQuery.fromRequest(req);
  if (query.cursor == null) await refreshRoster(req);
  final page = await req.rosterService.getCoachFeed(coachId: req.userId, cursor: query.cursor, limit: query.limit);
  return Paginated<CoachFeedItem>.from(page, itemsKey: 'items', cursorOf: (item) => item.cursor!);
}

/// A client's recent workouts, the programs their coach sent them and their skips,
/// in one read instead of three. Each part is its own route's handler, so it is read
/// under that route's rules and can't drift from it; the three are read at once. A
/// part the caller may not read refuses the whole, so this answers a coach alone.
Future<ClientRecord> getClientRecord(Request req) async {
  final student = req.rawPathParameters[#targetUserId]!;
  // the first page of each list: a cursor would belong to only one of them
  final page = PageQuery.first(req);
  final workouts = getTargetUserWorkoutsFor(req, student, page: page);
  final programs = getCopies(req);
  final skips = getTargetUserSkipsFor(req, student, page: page);
  await Future.wait([workouts, programs, skips]);
  return ClientRecord(workouts: await workouts, programs: await programs, skips: await skips);
}
