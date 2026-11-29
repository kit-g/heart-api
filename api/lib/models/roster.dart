import 'package:heart/models/pagination.dart';
import 'package:heart/models/programs.dart';
import 'package:heart_models/heart_models.dart';

/// What a coach opens a client's page with: each part is the body its own read
/// answers, whole, so one parser reads it wherever it came from.
class ClientRecord implements Model {
  final Paginated<Workout> workouts;
  final ProgramsResponse programs;
  final Paginated<TrainingSkip> skips;

  const new({required this.workouts, required this.programs, required this.skips});

  @override
  Map<String, dynamic> toMap() => {
    'workouts': workouts.toMap(),
    'programs': programs.toMap(),
    'skips': skips.toMap(),
  };
}

/// Where a page of the coach's feed starts: after the item at [at] with [id].
typedef FeedCursor = ({DateTime at, String id});

/// A summary that needs working out again, with what that takes.
typedef DirtySummary = ({String connectionId, String coachId, String studentId, int generation, Program? program});

/// A coach's view across their clients. API-side, like [ProgramService].
abstract interface class RosterService {
  /// This coach's summaries marked as changed, all of them.
  Future<List<DirtySummary>> getDirtySummaries({required String coachId});

  /// Works out one summary again from what the coach can read, given where the
  /// program stands, which is a fold done in Dart. It stays dirty if something moved
  /// [generation] on since it was read.
  Future<void> refreshSummary({
    required String connectionId,
    required String coachId,
    required String studentId,
    required int generation,
    String? programId,
    String? programName,
    int? programWeek,
    int? programWeeks,
    required bool ending,
  });

  /// A page of clients, those who need a word first. [reason] keeps those it applies
  /// to. [former] lists former clients, with no more than who and when. With
  /// [assistant], so does a client who doesn't share with the coach's assistant.
  Future<Page<ClientSummary>> getRoster({
    required String coachId,
    String? reason,
    bool former = false,
    OrderedCursor? cursor,
    int limit = 50,
    bool assistant = false,
  });

  /// The coach has looked: reasons from now on count only what comes after. False
  /// when [connectionId] isn't one of this coach's clients.
  Future<bool> markReviewed({required String coachId, required String connectionId, DateTime? at});

  /// Finished workouts, skips and programs ending across their clients, newest first.
  /// With [assistant], across those who share with the coach's assistant.
  Future<Page<CoachFeedItem>> getCoachFeed({
    required String coachId,
    FeedCursor? cursor,
    int limit = 50,
    bool assistant = false,
  });

  /// Whether [userId] coaches: has had a client, or has a library to send from.
  Future<bool> coaches(String userId);

  /// What [coachId] calls [clientId]: a name the coach gave, or else the client's
  /// own. Null when neither has a word in it.
  Future<String?> clientName({required String coachId, required String clientId});
}
