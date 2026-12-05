part of '../tools.dart';

// The workout write (heart-api#515), behind `write:workouts`: a finished
// workout, saved through the service `POST /workouts` saves through, in the
// body that route reads. It only adds: nothing here edits or deletes one.

final List<McpTool> _workoutWrites = [
  McpTool(
    name: 'log_workout',
    title: 'Log a workout',
    description:
        'Records a workout the user has already done, on the day and at the time they did it: a past date is '
        'the usual case. Call it with preview true first: that checks everything and returns the workout as it '
        'would be saved, saving nothing. Show it to the user, and once they agree call again without preview. '
        'Pass templateId (from list_templates) to log a session of a template: with exercises left out, the '
        'workout is the template as written, every set with the weight and reps the template fills in; the '
        "preview returns those sets, so to change what was done, pass exercises (exerciseId is the preview's "
        'exercise id) with the corrected sets. A template that leaves a set unfilled is not logged as written: '
        'ask the user what they did. Without a template, pass exercises, with ids from search_exercises. Every '
        "set passed is a set done, with what its exercise's category measures: weight and reps for a loaded "
        'lift, reps alone for a bodyweight one, distance and time for cardio. start is when it began, with the '
        "user's UTC offset (2026-11-27T18:30:00-05:00), and minutes how long it took: ask the user for either "
        'you do not know rather than guess. Weights in kg, distances in km, durations in seconds. A session of '
        "a program is logged in the app, and so is a workout still going on, or one older than the user's "
        'twenty most recent. Nothing here changes or deletes a workout once it is logged, so a mistake is fixed '
        'in the app; a call that seemed to fail may have saved, so check list_workouts before trying again. The '
        'app shows the workout when it next syncs.',
    inputSchema: _logSchema,
    widget: workoutLogWidget,
    scope: .writeWorkouts,
    idempotent: false,
    run: (request, arguments) => _writing(arguments, () async {
      final log = await request.readLog(arguments);
      if (arguments['preview'] == true) return {'status': 'preview', 'workout': log.preview};

      final perDay = request.config.freeApiLimits.workoutsPerDay;
      if (await request.apiTokenService.claimWorkoutLog(request.userId, perDay: perDay) case final began?) {
        final next = began.add(const Duration(days: 1)).toUtc().toIso8601String();
        throw ToolError(
          'An assistant logs at most $perDay workouts a day, and that many are logged; the next can be logged '
          'after $next. Nothing was saved (workout_log_limit).',
        );
      }
      final (saved, _) = await request.workoutsService.createWorkout(
        userId: request.userId,
        body: log.body,
        imageUrl: request.config.cdnAssetUrl,
      );
      return {'status': 'logged', 'workout': saved.toMcpDetail(names: const {}, coached: log.coached)};
    }),
  ),
];

/// A workout an assistant may log: at most this many exercises, each with at
/// most this many sets. Far past any session, and short of a body worth
/// refusing for its size alone.
const _maxLoggedExercises = 50;
const _maxLoggedSets = 50;

/// The longest a logged workout runs.
const _maxLoggedMinutes = 24 * 60;

/// The most a logged set's measures may be, each in the body's key: past
/// anything done, and inside what the columns hold.
const _maxLogged = {'weight': 10000, 'reps': 10000, 'distance': 10000, 'duration': _maxLoggedMinutes * 60};

/// How many of the user's newest workouts their app reads again when it is
/// opened. One logged for a day before those would be saved and never shown.
const _appReads = 20;

/// The earliest day a workout is logged for: before it is a typo, not a
/// session.
final _earliest = DateTime.utc(2000);

/// A moment that says where it is: a date, a time, and `Z` or an offset.
final _moment = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(?:Z|[+-](\d{2}):(\d{2}))$',
);

/// A set's measures in the body's keys, as the tool names them.
const _measureNames = {'weight': 'weightKg', 'reps': 'reps', 'distance': 'distanceKm', 'duration': 'seconds'};

final _logSchema = <String, dynamic>{
  'type': 'object',
  'properties': {
    'name': {'type': 'string', 'maxLength': 200, 'description': "Left out, the template's name."},
    'start': {
      'type': 'string',
      'description': "When it began, with the user's UTC offset: 2026-11-27T18:30:00-05:00. Not in the future.",
    },
    'minutes': {'type': 'integer', 'minimum': 1, 'maximum': _maxLoggedMinutes, 'description': 'How long it took.'},
    'templateId': {'type': 'string', 'description': 'The template it was a session of, from list_templates.'},
    'note': {'type': 'string', 'maxLength': Workout.maxNoteLength},
    'exercises': {
      'type': 'array',
      'description': "In the order they were done. Left out with a templateId, the template's own.",
      'minItems': 1,
      'maxItems': _maxLoggedExercises,
      'items': {
        'type': 'object',
        'properties': {
          'exerciseId': {'type': 'string', 'description': 'An id from search_exercises, or from the preview.'},
          'note': {'type': 'string', 'maxLength': maxExerciseNoteLength},
          'superset': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 50,
            'description': 'Exercises with the same number were done as one superset.',
          },
          'sets': {
            'type': 'array',
            'description': "The sets done, each with what its exercise's category measures.",
            'minItems': 1,
            'maxItems': _maxLoggedSets,
            'items': {
              'type': 'object',
              'properties': {
                'type': {
                  'type': 'string',
                  'enum': [for (final type in SetType.values) type.value],
                },
                'weightKg': {'type': 'number', 'minimum': 0, 'maximum': _maxLogged['weight']},
                'reps': {'type': 'integer', 'minimum': 0, 'maximum': _maxLogged['reps']},
                'distanceKm': {'type': 'number', 'minimum': 0, 'maximum': _maxLogged['distance']},
                'seconds': {'type': 'integer', 'minimum': 0, 'maximum': _maxLogged['duration']},
                'rpe': {'type': 'number', 'minimum': 1, 'maximum': 10, 'description': 'In half steps.'},
                'sides': {
                  'type': 'string',
                  'enum': [for (final sides in SetSides.values) sides.value],
                  'description':
                      'On an exercise done one side at a time: left or right when only that side was done. Leave '
                      'out for both.',
                },
                'target': {
                  'type': 'object',
                  'description':
                      'What the set aimed for, as a preview returns it: the plan, kept beside what was done.',
                },
              },
              'additionalProperties': false,
            },
          },
        },
        'required': ['exerciseId', 'sets'],
        'additionalProperties': false,
      },
    },
    'preview': {
      'type': 'boolean',
      'description': 'Check and show the workout without saving it. Do this first.',
    },
  },
  'required': ['start', 'minutes'],
  'additionalProperties': false,
};

/// A `log_workout` call, checked: the [body] `POST /workouts` would read, the
/// workout as the tools would show it once saved ([preview]), and whose words
/// the exercises' names are ([coached]).
typedef _Log = ({WorkoutRequest body, Map<String, dynamic> preview, _Coached coached});

extension on Request {
  /// Reads and checks a `log_workout` call, everything a save checks and what
  /// it doesn't: the arguments, the template (the user's, and no program's
  /// session), every exercise against the user's library, since the save
  /// would leave out one it doesn't know without a word, every set against
  /// what its exercise measures, and the day against what the app reads back.
  Future<_Log> readLog(Map<String, dynamic> arguments) async {
    if (arguments['preview'] case final Object preview when preview is! bool) {
      throw const ToolError('preview must be true or false.');
    }
    final (start, end) = arguments.toSpan();
    final template = switch (arguments['templateId']) {
      null => null,
      final String id when isUuidV7(id) => await _loggable(id),
      _ => throw const ToolError('templateId must be an id from list_templates.'),
    };
    final written = switch ((arguments['exercises'], template)) {
      (final List<dynamic> list, _) => list.toLoggedExercises(),
      (null, final Template template) => template.toLoggedExercises(),
      (null, null) => throw const ToolError('Pass exercises, or a templateId to log that template as written.'),
      _ => throw const ToolError('exercises must be a list of exercises, each with an exerciseId and its sets.'),
    };
    final name = switch ((arguments['name'], template)) {
      (final String name, _) when name.trim().isNotEmpty && name.trim().runes.length <= 200 => name.trim(),
      (final Object _, _) => throw const ToolError('name must be text, at most 200 characters.'),
      // an assigned template's name is its author's words, and a workout's
      // name reads as the user's own from then on
      (null, Template(assignedBy: Profile _)) => throw const ToolError(
        "This template came from another account, so its name is not taken as the workout's: pass a name.",
      ),
      (null, Template(name: final String name)) when name.isNotEmpty => name,
      (null, _) => 'Workout',
    };
    final body = WorkoutRequest(
      userId: userId,
      body: {
        // minted at the start, as an import's is, so the workout sorts where
        // its day puts it wherever ids are the order
        'id': uuidV7(at: start),
        'name': name,
        'start': start.toIso8601String(),
        'end': end.toIso8601String(),
        if (arguments.containsKey('note')) 'note': arguments['note'],
        'templateId': ?template?.id,
        // an exercise's start is read off its id, which is minted from this
        'exercises': [
          for (final exercise in written) {...exercise, 'start': start.toIso8601String()},
        ],
      },
    );
    // the input layer's own checks (a note's length, a set's type and RPE),
    // run now so a preview refuses what the save would, and shows what it keeps
    final params = body.toParams();
    final exercises = (jsonDecode(params['exercises'] as String) as List).cast<Map<String, dynamic>>();

    final (library, coached, newest) = await (
      exerciseService.getExercises(userId),
      coachedExercises(),
      workoutsService.getWorkouts(
        userId: userId,
        targetUserId: userId,
        limit: _appReads,
        imageUrl: config.cdnAssetUrl,
      ),
    ).wait;
    if (newest.hasMore && body.id!.compareTo(newest.items.last.id) < 0) {
      throw const ToolError(
        "That day is before the user's $_appReads most recent workouts, which is as far back as their app "
        'reads a workout it did not log itself. Log it in the Heart app (workout_too_old).',
      );
    }

    final known = <String, Map>{
      for (final row in (library['exercises'] as List? ?? const []).cast<Map>())
        if (row['id'] case final String id) id: row,
    };
    for (final (index, exercise) in exercises.indexed) {
      final row = known[exercise['exercise_id']];
      if (row == null) {
        throw ToolError('exercises[$index].exerciseId is not an exercise the user has. Use search_exercises for ids.');
      }
      final category = Category.values.where((category) => category.value == row['category']).firstOrNull;
      for (final (setIndex, set) in (exercise['sets'] as List).cast<Map<String, dynamic>>().indexed) {
        final wrong = category?.refuses(set);
        if (wrong == null) continue;
        final listed = [
          for (final each in exercises) '${each['exercise_id']} (${(each['sets'] as List).length} sets)',
        ];
        throw ToolError(switch (arguments['exercises']) {
          null =>
            "The template can't be logged as written: set ${setIndex + 1} of its exercise ${index + 1} $wrong. Ask "
                'the user what they did and pass exercises with the sets. Its exercises, in order: '
                '${listed.join(', ')}.',
          _ => 'exercises[$index].sets[$setIndex] $wrong.',
        });
      }
    }

    return (
      body: body,
      coached: coached,
      preview: {
        'start': start.toIso8601String(),
        'name': name,
        'note': ?params['note'],
        'end': end.toIso8601String(),
        'exercises': [
          for (final exercise in exercises)
            {
              'id': exercise['exercise_id'],
              'name': ?known[exercise['exercise_id']]?['name'],
              'category': ?known[exercise['exercise_id']]?['category'],
              'quotedFrom': ?coached.from(exercise['exercise_id'] as String),
              'note': ?exercise['note'],
              'sets': [
                for (final set in (exercise['sets'] as List).cast<Map<String, dynamic>>())
                  {
                    'type': ?(set['set_type'] == SetType.normal.value ? null : set['set_type']),
                    ...(
                      weight: set['weight'] as num?,
                      reps: set['reps'] as int?,
                      distance: set['distance'] as num?,
                      duration: set['duration'] as num?,
                    ).toMcp(),
                    'rpe': ?set['rpe'],
                    'sides': ?(set['sides'] == SetSides.both.value ? null : set['sides']),
                    'target': ?(set['target'] as Object?).toMcpUnits(),
                  },
              ],
            },
        ],
      },
    );
  }

  /// The template a workout is logged as a session of: the user's own, and not
  /// a program's session, whose program would be left where it stood.
  Future<Template> _loggable(String id) async {
    final Template template;
    try {
      template = await templatesService.getTemplate(userId: userId, templateId: id);
    } on NotFound {
      throw ToolError('No template $id. Use list_templates for valid ids.');
    }
    // a program moves on from a session on the user's own device, which holds
    // what it moves by; logged here, the program would not know of it
    if (template.programId != null) {
      throw const ToolError(
        'This template is a session of a program; log it in the Heart app, where the program moves on with it.',
      );
    }
    return template;
  }
}

extension on Category {
  /// What is wrong with a done [set] of this category, in the tool's names, or
  /// null when it has what the category measures and nothing else: the rule
  /// the app completes a set by, and the measures its model keeps.
  String? refuses(Map<String, dynamic> set) {
    final (needs, takes) = switch (this) {
      .barbell || .dumbbell || .machine || .assistedBodyWeight => (const {'weight', 'reps'}, const <String>{}),
      .weightedBodyWeight => (const {'reps'}, const {'weight'}),
      .repsOnly => (const {'reps'}, const <String>{}),
      .cardio => (const {'duration', 'distance'}, const <String>{}),
      .duration => (const {'duration'}, const <String>{}),
      .weightedDistance => (const {'weight', 'distance'}, const <String>{}),
      .weightedDuration => (const {'weight', 'duration'}, const <String>{}),
    };
    String named(Iterable<String> keys) => keys.map((key) => _measureNames[key]).join(' and ');
    final missing = needs.where((key) => set[key] == null);
    if (missing.isNotEmpty) return 'is of a $value exercise, which needs ${named(needs)}; it has no ${named(missing)}';
    final extra = _measureNames.keys.where((key) => set[key] != null && !needs.contains(key) && !takes.contains(key));
    if (extra.isNotEmpty) {
      return 'is of a $value exercise, which takes ${named({...needs, ...takes})}, not ${named(extra)}';
    }
    return null;
  }
}

extension on Map<String, dynamic> {
  /// When the workout began and ended, from `start` and `minutes`: a real
  /// moment that names its offset, and a whole number of minutes, neither
  /// reaching past now.
  (DateTime, DateTime) toSpan() {
    final start = switch (this['start']) {
      final String raw => raw.toMoment(),
      _ => null,
    };
    if (start == null || start.isBefore(_earliest)) {
      throw const ToolError('start must be a moment with its UTC offset, such as 2026-11-27T18:30:00-05:00.');
    }
    final minutes = switch (_whole(this['minutes'], at: 'minutes')) {
      final int n when n >= 1 && n <= _maxLoggedMinutes => n,
      _ => throw const ToolError('minutes must be a whole number from 1 to $_maxLoggedMinutes.'),
    };
    final end = start.add(Duration(minutes: minutes));
    // a minute of grace for a clock that runs ahead
    if (end.isAfter(DateTime.timestamp().add(const Duration(minutes: 1)))) {
      throw const ToolError(
        'start and minutes put the workout in the future. log_workout records one that is already done.',
      );
    }
    return (start, end);
  }

  /// One exercise of a `log_workout` call as the workout body's.
  Map<String, dynamic> _toLoggedExercise(int index) {
    final at = 'exercises[$index]';
    const offered = {'exerciseId', 'note', 'superset', 'sets'};
    if (keys.where((key) => !offered.contains(key)).firstOrNull case final String key) {
      throw ToolError('$at.$key is not something an exercise takes: ${offered.join(', ')}.');
    }
    final sets = switch (this['sets']) {
      final List<dynamic> sets when sets.isNotEmpty && sets.length <= _maxLoggedSets => sets,
      _ => throw ToolError('$at.sets must be a list of the sets done, 1 to $_maxLoggedSets of them.'),
    };
    return {
      'exercise': switch (this['exerciseId']) {
        final String id when isUuidV7(id) => id,
        _ => throw ToolError('$at.exerciseId must be an id from search_exercises.'),
      },
      'order': index,
      if (containsKey('note')) 'note': this['note'],
      if (containsKey('superset')) 'superset': this['superset'],
      'sets': [
        for (final (setIndex, set) in sets.indexed)
          switch (set) {
            final Map<String, dynamic> set => set._toLoggedSet('$at.sets[$setIndex]'),
            _ => throw ToolError('$at.sets[$setIndex] must be an object.'),
          },
      ],
    };
  }

  /// One set of a `log_workout` call as the workout body's: done, its measures
  /// numbers within what a set can be. Whether they are the ones its exercise
  /// measures is checked once the exercise is known.
  Map<String, dynamic> _toLoggedSet(String at) {
    const offered = {'type', 'weightKg', 'reps', 'distanceKm', 'seconds', 'rpe', 'sides', 'target'};
    if (keys.where((key) => !offered.contains(key)).firstOrNull case final String key) {
      throw ToolError('$at.$key is not something a set takes: ${offered.join(', ')}.');
    }
    Object? measure(String key, {bool whole = false}) {
      final name = _measureNames[key]!;
      final most = _maxLogged[key]!;
      return switch (whole ? _whole(this[name], at: '$at.$name') : this[name]) {
        null => null,
        final int n when n >= 0 && n <= most => n,
        final double n when !whole && n >= 0 && n <= most => n,
        _ => throw ToolError('$at.$name must be a ${whole ? 'whole ' : ''}number from 0 to $most.'),
      };
    }

    return {
      'weight': ?measure('weight'),
      'reps': ?measure('reps', whole: true),
      'distance': ?measure('distance'),
      'duration': ?measure('duration', whole: true),
      'completed': true,
      if (this['type'] case final Object type) 'set_type': type,
      if (this['rpe'] case final Object rpe) 'rpe': rpe,
      if (containsKey('sides')) 'sides': this['sides'],
      // the plan a preview showed beside the set, passed back with it
      if (this['target'] case final Object target)
        'target': switch (target) {
          final Map<String, dynamic> target => target._toTargetBody('$at.target'),
          _ => throw ToolError('$at.target must be an object.'),
        },
    };
  }
}

extension on String {
  /// The moment this names, when it is one: a date and a time that exist, and
  /// `Z` or an offset. `DateTime.parse` alone rolls 30 February over into
  /// March, which would log a workout on a day nobody named.
  DateTime? toMoment() {
    final match = _moment.firstMatch(this);
    if (match == null) return null;
    int part(int group) => int.parse(match[group] ?? '0');
    final (year, month, day) = (part(1), part(2), part(3));
    final date = DateTime.utc(year, month, day);
    final real = date.year == year && date.month == month && date.day == day;
    if (!real || part(4) > 23 || part(5) > 59 || part(6) > 59 || part(7) > 14 || part(8) > 59) return null;
    return DateTime.tryParse(this)?.toUtc();
  }
}

extension on List<dynamic> {
  /// A `log_workout` call's exercises as the workout body's, in the order
  /// passed.
  List<Map<String, dynamic>> toLoggedExercises() {
    if (isEmpty || length > _maxLoggedExercises) {
      throw const ToolError('exercises must hold 1 to $_maxLoggedExercises exercises.');
    }
    return [
      for (final (index, exercise) in indexed)
        switch (exercise) {
          final Map<String, dynamic> exercise => exercise._toLoggedExercise(index),
          _ => throw ToolError('exercises[$index] must be an object with an exerciseId and its sets.'),
        },
    ];
  }
}

extension on Template {
  /// The template as a workout body's exercises, done as written: every set
  /// with what the template fills in, and its target beside it as the plan.
  /// Whether that is enough to be a set done is checked with the rest.
  List<Map<String, dynamic>> toLoggedExercises() {
    final exercises = [
      for (final (index, exercise) in indexed)
        {
          'exercise': exercise.exercise.id,
          'order': index,
          'superset': ?exercise.superset,
          'sets': [
            for (final set in exercise)
              {
                'weight': ?set.weight,
                'reps': ?set.reps,
                'distance': ?set.distance,
                'duration': ?set.duration,
                'completed': true,
                if (set.setType != .normal) 'set_type': set.setType.value,
                if (set.sides != .both) 'sides': set.sides.value,
                if (set.target case final SetTarget target when !target.isEmpty) 'target': target.toMap(),
              },
          ],
        },
    ];
    if (exercises.isEmpty || exercises.any((exercise) => (exercise['sets'] as List).isEmpty)) {
      throw const ToolError(
        "The template has an exercise with no sets, or none at all, so it can't be logged as written. Ask the "
        'user what they did and pass exercises with the sets.',
      );
    }
    return exercises;
  }
}
