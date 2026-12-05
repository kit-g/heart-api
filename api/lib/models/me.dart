import 'package:heart_models/heart_models.dart';

import 'anomalies.dart';
import 'changes.dart';

/// `GET /me`: who a token acts as, and how much history there is to read.
abstract interface class MeProfile implements Model {
  factory({required User user, required AccountSummary summary}) = _MeProfile.new;
}

class _MeProfile implements MeProfile {
  final User user;
  final AccountSummary summary;

  new({required this.user, required this.summary});

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': user.id,
      'username': ?user.displayName,
      'unitSystem': ?user.settings.unitSystem?.name,
      'counts': {
        'workouts': summary[.workouts].count,
        'templates': summary[.templates].count,
        'templateFolders': summary[.templateFolders].count,
        'goals': summary[.goals].count,
        'customExercises': summary[.customExercises].count,
        'programs': summary[.programs].count,
      },
    };
  }
}

/// A workout as the `/me` surface publishes it: the app's wire shape, minus
/// what only the app's own plumbing needs. Images keep their id and URL and
/// lose their storage key and the back-reference to the workout they sit in.
///
/// Published shapes are additive only, so this is the one place that decides
/// what `/me` shows of a workout.
abstract interface class MeWorkout implements Model {
  String get id;

  factory(Workout workout) = _MeWorkout.new;
}

class _MeWorkout implements MeWorkout {
  final Workout workout;

  new(this.workout);

  @override
  String get id => workout.id;

  /// Who entered a workout for its owner isn't part of `/me`, which coaching stays
  /// out of.
  @override
  Map<String, dynamic> toMap() {
    final map = workout.toMap()
      ..remove('loggedBy')
      ..remove('loggedByName');
    return {
      ...map,
      'images': [
        for (final image in workout.images?.values ?? const <WorkoutImage>[]) {'id': image.id, 'url': ?image.link},
      ],
    };
  }
}

/// `GET /me/workouts/changes`: one page of the change feed.
class MeWorkoutChanges implements Model {
  final WorkoutChanges changes;

  const new(this.changes);

  @override
  Map<String, dynamic> toMap() {
    return {
      'workouts': [for (final workout in changes.upserted) MeWorkout(workout).toMap()],
      'deleted': [
        for (final (:id, :deletedAt) in changes.deleted) {'id': id, 'deletedAt': deletedAt.toUtc().toIso8601String()},
      ],
      'cursor': ?changes.cursor?.toString(),
      'hasMore': changes.hasMore,
    };
  }
}

/// `GET /me/records`: personal records per exercise, the same records the app
/// shows.
///
/// [PersonalRecords.toPersonalRecords] computes them.
class MeRecords implements Model {
  final List<({ExerciseRecordSets exercise, Map<String, Object> records})> entries;
  final List<Anomaly> warnings;

  const new(this.entries, {this.warnings = const []});

  /// Folds each exercise's sets, leaving out exercises that never measured
  /// anything, ordered by name. [pending] are the anomalies nobody has looked
  /// at; those on the exercises folded come back as warnings.
  factory fold(List<ExerciseRecordSets> exercises, {List<Anomaly> pending = const []}) {
    final entries = [
      for (final exercise in exercises)
        if (exercise.sets.toPersonalRecords(exercise.category) case final records?)
          (exercise: exercise, records: records),
    ]..sort((a, b) => a.exercise.name.toLowerCase().compareTo(b.exercise.name.toLowerCase()));
    final folded = {for (final entry in entries) entry.exercise.exerciseId};
    return MeRecords(
      entries,
      warnings: [
        for (final anomaly in pending)
          if (folded.contains(anomaly.exerciseId)) anomaly,
      ],
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'records': [
        for (final (:exercise, :records) in entries)
          {
            'exercise': {'id': exercise.exerciseId, 'name': exercise.name, 'category': exercise.category.value},
            ...records,
            'lastTrained': ?exercise.sets.lastOrNull?.at,
          },
      ],
      if (warnings.isNotEmpty) 'warnings': warnings.toWarnings(),
    };
  }
}

/// One session in an exercise's history: its workout, when, the working sets
/// as they were done, and the values the progress chart plots for it.
///
/// [SessionMetrics.toSessionMetrics] computes those.
class MeExerciseSession implements Model {
  final ExerciseSession session;
  final Category category;

  const new(this.session, this.category);

  String get workoutId => session.workoutId;

  @override
  Map<String, dynamic> toMap() {
    return {
      'workoutId': session.workoutId,
      'at': session.at,
      'sets': [
        for (final set in session.sets)
          {
            'weight': ?set.weight,
            'reps': ?set.reps,
            'duration': ?set.duration,
            'distance': ?set.distance,
            if (set.multiplier != 1) 'multiplier': set.multiplier,
          },
      ],
      'metrics': session.sets.toSessionMetrics(category),
    };
  }
}

/// Library search results: the best matches first, then by name, archived
/// ones left out.
///
/// [SearchMatch] does the ranking.
class MeLibrarySearch implements Model {
  final List<({Exercise exercise, SearchMatch match})> results;

  const new(this.results);

  /// Matches [query] against [exercises] with [glossary], the locale's
  /// search vocabulary, keeping the best [limit].
  factory rank(Iterable<Exercise> exercises, String query, {required SearchGlossary glossary, required int limit}) {
    final results =
        [
          for (final exercise in exercises)
            if (!exercise.isArchived)
              if (exercise.match(query, glossary: glossary) case final match?) (exercise: exercise, match: match),
        ]..sort(
          (a, b) => switch (a.match.compareTo(b.match)) {
            0 => a.exercise.name.toLowerCase().compareTo(b.exercise.name.toLowerCase()),
            final order => order,
          },
        );
    return MeLibrarySearch(results.take(limit).toList());
  }

  /// [rank] over the library as the exercise service returns it:
  /// `{exercises, glossary}`, already in one locale.
  factory fromLibrary(Map<String, dynamic> library, String query, {required int limit}) {
    return MeLibrarySearch.rank(
      // a row this build can't read (a custom exercise with a target the
      // enum doesn't know) is left out, not a failed search
      readEach(library['exercises'] as List? ?? const [], Exercise.fromJson),
      query,
      glossary: switch (library['glossary']) {
        final Map terms => SearchGlossary.fromJson(terms),
        _ => SearchGlossary.empty(),
      },
      limit: limit,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'exercises': [
        for (final (:exercise, :match) in results)
          {
            'id': exercise.id,
            'name': exercise.name,
            'category': exercise.category.value,
            'target': exercise.target.value,
            if (exercise.aliases.isNotEmpty) 'aliases': [...exercise.aliases],
            if (exercise.isMine) 'own': true,
            if (exercise.implementCount != 1) 'implements': exercise.implementCount,
            if (exercise.oneSided) 'oneSided': true,
            'match': match.name,
          },
      ],
    };
  }
}

/// A program as `/me` shows it: the program, where the user stands in it
/// (computed, never stored), and, for one program, each exercise's current
/// base, the next session planned from them, and the research behind a copy
/// of a library program.
abstract interface class MeProgram implements Model {
  Program get program;

  ProgramPosition get position;

  factory(
    Program program,
    ProgramPosition position, {
    Map<String, ProgramBase>? bases,
    Map<String, int>? stages,
    PlannedSession? nextSession,
    Map<String, dynamic>? research,
  }) = _MeProgram.new;
}

class _MeProgram implements MeProgram {
  @override
  final Program program;
  @override
  final ProgramPosition position;
  final Map<String, ProgramBase>? bases;
  final Map<String, int>? stages;
  final PlannedSession? nextSession;
  final Map<String, dynamic>? research;

  new(this.program, this.position, {this.bases, this.stages, this.nextSession, this.research});

  @override
  Map<String, dynamic> toMap() {
    return {
      ...program.toMap(),
      'position': position.toMap(),
      if (bases case final Map<String, ProgramBase> bases)
        'bases': {
          for (final MapEntry(:key, :value) in bases.entries)
            key: {
              'value': value.value,
              'at': value.at.toUtc().toIso8601String(),
              // keyed by the slot when it has one, which names no exercise
              'exerciseId': value.exerciseId,
              'slot': ?value.slot,
            },
        },
      // the stage each stages rule is on, keyed as bases are; absent is the first
      if (stages case final Map<String, int> stages when stages.isNotEmpty) 'stages': stages,
      'nextSession': ?nextSession?.toMap(),
      'research': ?research,
    };
  }
}

/// `GET /me/programs`.
class MePrograms implements Model {
  final Iterable<MeProgram> programs;

  const new(this.programs);

  @override
  Map<String, dynamic> toMap() => {
    'programs': [for (final program in programs) program.toMap()],
  };
}
