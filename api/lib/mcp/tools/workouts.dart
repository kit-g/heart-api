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
        'preview returns those sets, so to change what was done, pass exercises with the corrected sets. Without '
        'a template, pass exercises, with ids from search_exercises. Every set passed is a set done. start is '
        "when it began, with the user's UTC offset (2026-11-27T18:30:00-05:00), and minutes how long it took: "
        'ask the user for either you do not know rather than guess. Weights in kg, distances in km, durations in '
        'seconds. A session of a program is logged in the app, and so is a workout still going on. Nothing here '
        'changes or deletes a workout once it is logged, so a mistake is fixed in the app; a call that seemed to '
        'fail may have saved, so check list_workouts before trying again. The app shows the workout when it next '
        'syncs.',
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

/// A moment that says where it is: a date, a time, and `Z` or an offset.
final _moment = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$');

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
            'description': 'The sets done, each with what it was: weightKg and reps, or distanceKm, or seconds.',
            'minItems': 1,
            'maxItems': _maxLoggedSets,
            'items': {
              'type': 'object',
              'properties': {
                'type': {
                  'type': 'string',
                  'enum': [for (final type in SetType.values) type.value],
                },
                'weightKg': {'type': 'number', 'minimum': 0},
                'reps': {'type': 'integer', 'minimum': 0},
                'distanceKm': {'type': 'number', 'minimum': 0},
                'seconds': {'type': 'integer', 'minimum': 0},
                'rpe': {'type': 'number', 'minimum': 1, 'maximum': 10, 'description': 'In half steps.'},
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
  /// Reads and checks a `log_workout` call, everything a save checks: the
  /// arguments, the template (the user's, and no program's session), and every
  /// exercise against the user's library, since the save would leave out one it
  /// doesn't know without a word.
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
    final exercises = switch ((arguments['exercises'], template)) {
      (final List<dynamic> list, _) => list.toLoggedExercises(),
      (null, final Template template) => template.toLoggedExercises(),
      (null, null) => throw const ToolError('Pass exercises, or a templateId to log that template as written.'),
      _ => throw const ToolError('exercises must be a list of exercises, each with an exerciseId and its sets.'),
    };
    final name = switch (arguments['name']) {
      null => switch (template?.name) {
        final String name when name.isNotEmpty => name,
        _ => 'Workout',
      },
      final String name when name.trim().isNotEmpty && name.trim().runes.length <= 200 => name.trim(),
      _ => throw const ToolError('name must be text, at most 200 characters.'),
    };
    final body = WorkoutRequest(
      userId: userId,
      body: {
        'name': name,
        'start': start.toIso8601String(),
        'end': end.toIso8601String(),
        if (arguments.containsKey('note')) 'note': arguments['note'],
        'templateId': ?template?.id,
        'exercises': exercises,
      },
    );
    // the input layer's own checks (a note's length, a set's type and RPE),
    // run now so a preview refuses what the save would
    final params = body.toParams();

    final (library, coached) = await (exerciseService.getExercises(userId), coachedExercises()).wait;
    final known = <String, Map>{
      for (final row in (library['exercises'] as List? ?? const []).cast<Map>())
        if (row['id'] case final String id) id: row,
    };
    for (final (index, exercise) in exercises.indexed) {
      if (!known.containsKey(exercise['exercise'])) {
        throw ToolError('exercises[$index].exerciseId is not an exercise the user has. Use search_exercises for ids.');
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
              'id': exercise['exercise'],
              'name': ?known[exercise['exercise']]?['name'],
              'category': ?known[exercise['exercise']]?['category'],
              'quotedFrom': ?coached.from(exercise['exercise'] as String),
              'note': ?exercise['note'],
              'sets': [
                for (final set in (exercise['sets'] as List).cast<Map<String, dynamic>>())
                  {
                    'type': ?set['set_type'],
                    ...(
                      weight: set['weight'] as num?,
                      reps: set['reps'] as int?,
                      distance: set['distance'] as num?,
                      duration: set['duration'] as num?,
                    ).toMcp(),
                    'rpe': ?set['rpe'],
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

extension on Map<String, dynamic> {
  /// When the workout began and ended, from `start` and `minutes`: a moment
  /// that names its offset, and a whole number of minutes, neither reaching
  /// past now.
  (DateTime, DateTime) toSpan() {
    final start = switch (this['start']) {
      final String raw when _moment.hasMatch(raw) => DateTime.tryParse(raw)?.toUtc(),
      _ => null,
    };
    if (start == null) {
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

  /// One set of a `log_workout` call as the workout body's: done, with at
  /// least one thing that says what it was.
  Map<String, dynamic> _toLoggedSet(String at) {
    const offered = {'type', 'weightKg', 'reps', 'distanceKm', 'seconds', 'rpe'};
    if (keys.where((key) => !offered.contains(key)).firstOrNull case final String key) {
      throw ToolError('$at.$key is not something a set takes: ${offered.join(', ')}.');
    }
    Object? measure(String key, {bool whole = false}) {
      return switch (whole ? _whole(this[key], at: '$at.$key') : this[key]) {
        null => null,
        final int n when n >= 0 => n,
        final double n when !whole && n.isFinite && n >= 0 => n,
        _ => throw ToolError('$at.$key must be a ${whole ? 'whole ' : ''}number, zero or more.'),
      };
    }

    final set = {
      'weight': ?measure('weightKg'),
      'reps': ?measure('reps', whole: true),
      'distance': ?measure('distanceKm'),
      'duration': ?measure('seconds', whole: true),
    };
    if (set.isEmpty) throw ToolError('$at needs what was done: weightKg, reps, distanceKm or seconds.');
    return {
      ...set,
      'completed': true,
      if (this['type'] case final Object type) 'set_type': type,
      if (this['rpe'] case final Object rpe) 'rpe': rpe,
    };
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
  /// with what the template fills in, and its target beside it as the plan. A
  /// set the template leaves empty says nothing of what was done, so the
  /// caller is asked for the sets instead.
  List<Map<String, dynamic>> toLoggedExercises() {
    final exercises = [
      for (final (index, exercise) in indexed)
        {
          'exercise': exercise.exercise.id,
          'order': index,
          'superset': ?exercise.superset,
          'sets': [
            for (final (setIndex, set) in exercise.indexed)
              switch ((weight: set.weight, reps: set.reps, distance: set.distance, duration: set.duration)) {
                (weight: null, reps: null, distance: null, duration: null) => throw ToolError(
                  'The template fills nothing in for set ${setIndex + 1} of its exercise ${index + 1}, so it '
                  "can't be logged as written. Ask the user what they did and pass exercises with the sets.",
                ),
                final filled => {
                  'weight': ?filled.weight,
                  'reps': ?filled.reps,
                  'distance': ?filled.distance,
                  'duration': ?filled.duration,
                  'completed': true,
                  if (set.setType != .normal) 'set_type': set.setType.value,
                  if (set.target case final SetTarget target when !target.isEmpty) 'target': target.toMap(),
                },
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
