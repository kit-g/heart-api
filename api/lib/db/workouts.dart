part of 'db.dart';

mixin _Workouts on _DatabaseBase implements ApiWorkoutService {
  @override
  Future<void> hideWorkout({required String userId, required String workoutId, DateTime? at}) async {
    final rows = await _pool.execute(
      _hideWorkout.toSql(),
      parameters: {'userId': userId, 'workoutId': workoutId, 'at': at?.toUtc()},
    );
    if (rows.isEmpty) throw NotFound(type: 'Workout', id: workoutId);
  }

  @override
  Future<void> unhideWorkout({required String userId, required String workoutId}) async {
    final rows = await _pool.execute(_unhideWorkout.toSql(), parameters: {'userId': userId, 'workoutId': workoutId});
    if (rows.isEmpty) throw NotFound(type: 'Workout', id: workoutId);
  }

  @override
  Future<Page<HiddenWorkout>> getHiddenWorkouts({required String userId, String? cursor, int limit = 30}) async {
    final rows = await _pool.execute(
      _listHiddenWorkouts.toSql(),
      parameters: {'userId': userId, 'cursor': cursor, 'limit': limit + 1},
    );
    final hidden = rows.map((row) => HiddenWorkout.fromRow(row.toColumnMap())).toList();
    final hasMore = hidden.length > limit;
    return Page(items: hasMore ? hidden.sublist(0, limit) : hidden, hasMore: hasMore);
  }

  @override
  Future<Page<Workout>> getWorkouts({
    required String userId,
    required String targetUserId,
    required String Function(String) imageUrl,
    String? cursor,
    int limit = 30,
    bool assistant = false,
    String? locale,
  }) async {
    // Fetch one extra row so hasMore is authoritative without a second query.
    final rows = await _pool.execute(
      _listWorkouts.toSql(),
      parameters: {
        'requesterId': userId,
        'targetUserId': targetUserId,
        'cursor': cursor,
        'limit': limit + 1,
        'assistant': assistant,
        'locale': locale,
      },
    );
    if (rows.isNotEmpty && rows.first.toColumnMap()['forbidden'] == true) {
      throw const Forbidden(reason: 'You do not have permission to view these workouts.');
    }
    final workouts = rows.map((row) => Workout.fromRow(row.toColumnMap(), imageUrl: imageUrl)).toList();
    final hasMore = workouts.length > limit;
    return Page(items: hasMore ? workouts.sublist(0, limit) : workouts, hasMore: hasMore);
  }

  @override
  Future<WorkoutChanges> getWorkoutChanges({
    required String userId,
    ChangeCursor? since,
    int limit = 100,
    required String Function(String) imageUrl,
    String? locale,
  }) async {
    final rows = await _pool.execute(
      _workoutChanges.toSql(),
      parameters: {
        'userId': userId,
        'sinceXid': since?.xid,
        'sinceId': since?.id,
        'limit': limit + 1,
        'locale': locale,
      },
    );
    final columns = rows.map((row) => row.toColumnMap()).toList();
    if (columns.first['stale'] == true) {
      throw const BadRequest(
        code: 'stale_cursor',
        reason: 'this cursor is from before the database moved; start again without since',
      );
    }
    // the check's row stands alone when there's nothing to report
    final changes = [
      for (final row in columns)
        if (row['id'] != null) row,
    ];
    final hasMore = changes.length > limit;
    final page = hasMore ? changes.sublist(0, limit) : changes;

    final upserted = <Workout>[];
    final deleted = <({String id, DateTime deletedAt})>[];
    for (final change in page) {
      if (change['deleted'] == true) {
        deleted.add((id: change['id'].toString(), deletedAt: change['at'] as DateTime));
      } else {
        upserted.add(Workout.fromRow(change, imageUrl: imageUrl));
      }
    }
    return WorkoutChanges(
      upserted: upserted,
      deleted: deleted,
      cursor: switch (page.lastOrNull) {
        final Map<String, dynamic> last => ChangeCursor(xid: last['xid'] as String, id: last['id'].toString()),
        null => since,
      },
      hasMore: hasMore,
    );
  }

  @override
  Future<ExerciseHistory?> getExerciseHistory({
    required String userId,
    required String exerciseId,
    String? cursor,
    int limit = 20,
    DateTime? from,
    DateTime? to,
    String? locale,
  }) async {
    final rows = await _pool.execute(
      _exerciseHistory.toSql(),
      parameters: {
        'userId': userId,
        'exerciseId': exerciseId,
        'cursor': cursor,
        'limit': limit + 1,
        'from': from,
        'to': to,
        'locale': locale,
      },
    );
    if (rows.isEmpty) return null;

    final first = rows.first.toColumnMap();
    final sessions = <String, ExerciseSession>{};
    for (final row in rows) {
      final map = row.toColumnMap();
      if (map['workout_id'] case final Object workoutId) {
        final id = workoutId.toString();
        final at = (map['started_at'] as DateTime).toUtc().toIso8601String();
        sessions
            .putIfAbsent(id, () => (workoutId: id, at: at, sets: <RecordSet>[]))
            .sets
            .add(
              RecordSet(
                weight: (map['weight'] as num?)?.toDouble(),
                reps: (map['reps'] as num?)?.toInt(),
                duration: (map['duration'] as num?)?.toDouble(),
                distance: (map['distance'] as num?)?.toDouble(),
                workoutId: id,
                at: at,
                multiplier: (map['multiplier'] as num?)?.toInt() ?? 1,
              ),
            );
      }
    }
    final items = sessions.values.toList();
    final hasMore = items.length > limit;
    return (
      exerciseId: first['exercise_id'].toString(),
      name: first['name'] as String,
      category: Category.fromString(first['category'] as String),
      sessions: Page(items: hasMore ? items.sublist(0, limit) : items, hasMore: hasMore),
    );
  }

  @override
  Future<List<ExerciseRecordSets>> getRecordSets({
    required String userId,
    String? exerciseId,
    DateTime? from,
    DateTime? to,
    String? locale,
  }) async {
    final rows = await _pool.execute(
      _recordSets.toSql(),
      parameters: {'userId': userId, 'exerciseId': exerciseId, 'from': from, 'to': to, 'locale': locale},
    );
    final byExercise = <String, ExerciseRecordSets>{};
    for (final row in rows) {
      final map = row.toColumnMap();
      final id = map['exercise_id'].toString();
      final entry = byExercise.putIfAbsent(
        id,
        () => (
          exerciseId: id,
          name: map['name'] as String,
          category: Category.fromString(map['category'] as String),
          sets: <RecordSet>[],
        ),
      );
      entry.sets.add(
        RecordSet(
          weight: (map['weight'] as num?)?.toDouble(),
          reps: (map['reps'] as num?)?.toInt(),
          duration: (map['duration'] as num?)?.toDouble(),
          distance: (map['distance'] as num?)?.toDouble(),
          workoutId: map['workout_id'].toString(),
          at: (map['started_at'] as DateTime).toUtc().toIso8601String(),
          multiplier: (map['multiplier'] as num?)?.toInt() ?? 1,
        ),
      );
    }
    return byExercise.values.toList();
  }

  @override
  Future<List<WorkoutSpan>> getWorkoutSpans({required String userId, DateTime? from, DateTime? to}) async {
    final rows = await _pool.execute(
      _workoutSpans.toSql(),
      parameters: {'userId': userId, 'from': from, 'to': to},
    );
    return [
      for (final row in rows)
        if (row.toColumnMap() case {
          'workout_id': final Object id,
          'started_at': final DateTime start,
          'completed_at': final DateTime end,
          'pauses': final Object? pauses,
          'time_invalid': final bool timeInvalid,
        })
          (
            workoutId: id.toString(),
            start: start.toUtc(),
            duration: switch (end.difference(start) - pauses.toPaused()) {
              // the user called this duration invalid: the workout counts,
              // its time doesn't
              _ when timeInvalid => Duration.zero,
              // an end before the start is a clock the user set wrong, not
              // time spent
              final Duration ran when ran.isNegative => Duration.zero,
              final Duration ran => ran,
            },
          ),
    ];
  }

  @override
  Future<Workout> getWorkout({
    required String userId,
    required String workoutId,
    required String Function(String) imageUrl,
    String? locale,
  }) async {
    final rows = await _pool.execute(
      _getWorkout.toSql(),
      parameters: {'workoutId': workoutId, 'userId': userId, 'locale': locale},
    );
    if (rows.isEmpty) throw NotFound(type: 'Workout', id: workoutId);
    return Workout.fromRow(rows.first.toColumnMap(), imageUrl: imageUrl);
  }

  @override
  Future<Workout> getTargetWorkout({
    required String requesterId,
    required String targetUserId,
    required String workoutId,
    required String Function(String) imageUrl,
    bool assistant = false,
    String? locale,
  }) async {
    final rows = await _pool.execute(
      _getTargetWorkout.toSql(),
      parameters: {
        'requesterId': requesterId,
        'targetUserId': targetUserId,
        'workoutId': workoutId,
        'assistant': assistant,
        'locale': locale,
      },
    );
    if (rows.isNotEmpty && rows.first.toColumnMap()['forbidden'] == true) {
      throw const Forbidden(reason: 'You do not have permission to view this workout.');
    }
    if (rows.isEmpty) throw NotFound(type: 'Workout', id: workoutId);
    return Workout.fromRow(rows.first.toColumnMap(), imageUrl: imageUrl);
  }

  @override
  Future<(Workout, bool)> createWorkout({
    required String userId,
    required WorkoutRequest body,
    required String Function(String) imageUrl,
    String? loggedBy,
    String? locale,
  }) async {
    try {
      final rows = await _retryOnCreateRace(
        () => _pool.execute(
          _saveWorkout.toSql(),
          parameters: {'id': body.id, 'loggedBy': loggedBy, 'locale': locale, ...body.toParams()},
        ),
      );
      // only a coach's log is ever refused
      if (rows.isEmpty) {
        throw const Forbidden(
          code: 'not_loggable',
          reason: 'A coach logs only what they could see: since coaching began, outside a pause, and not deleted.',
        );
      }
      final row = rows.first.toColumnMap();
      return (Workout.fromRow(row, imageUrl: imageUrl), row['created'] as bool);
    } on ServerException catch (e) {
      _rethrowClientIdCollision(e);
    }
  }

  @override
  Future<Workout> updateWorkout({
    required String userId,
    required String workoutId,
    required WorkoutRequest body,
    required String Function(String) imageUrl,
    String? locale,
  }) async {
    try {
      final rows = await _pool.execute(
        _replaceWorkout.toSql(),
        parameters: {
          'workoutId': workoutId,
          'locale': locale,
          'replacesExercises': body.replacesExercises,
          'setsNote': body.setsNote,
          'setsPauses': body.setsPauses,
          'setsTemplate': body.setsTemplate,
          'setsProgram': body.setsProgram,
          ...body.toParams(),
        },
      );
      if (rows.isEmpty) throw NotFound(type: 'Workout', id: workoutId);
      return Workout.fromRow(rows.first.toColumnMap(), imageUrl: imageUrl);
    } on ServerException catch (e) {
      _rethrowClientIdCollision(e);
    }
  }

  @override
  Future<Workout> patchWorkout({
    required String userId,
    required String workoutId,
    required String Function(String) imageUrl,
    String? name,
    DateTime? start,
    DateTime? end,
    double? calories,
    ({String? value})? note,
    List<WorkoutPause>? pauses,
    String? locale,
  }) async {
    final rows = await _pool.execute(
      _patchWorkout.toSql(),
      parameters: {
        'workoutId': workoutId,
        'locale': locale,
        'userId': userId,
        'name': name,
        'startedAt': start,
        'completedAt': end,
        'calories': calories,
        'patchesNote': note != null,
        'note': note?.value,
        'patchesPauses': pauses != null,
        'pauses': jsonEncode([...?pauses?.map((pause) => pause.toMap())]),
      },
    );
    if (rows.isEmpty) throw NotFound(type: 'Workout', id: workoutId);
    return Workout.fromRow(rows.first.toColumnMap(), imageUrl: imageUrl);
  }

  @override
  Future<WorkoutImportReport> importWorkouts({
    required String userId,
    required WorkoutImport batch,
    List<String>? createCustom,
  }) async {
    try {
      final rows = await _pool.execute(
        _importWorkouts.toSql(),
        parameters: {
          ...batch.toParams(userId: userId),
          'createCustom': createCustom == null ? null : jsonEncode(createCustom),
        },
      );
      return WorkoutImportReport.fromRow(rows.first.toColumnMap(), batch: batch);
    } on ServerException catch (e) {
      _rethrowCapped(e);
    }
  }

  @override
  Future<WorkoutImportPreview> previewImport({required String userId, required WorkoutImport batch}) async {
    final rows = await _pool.execute(
      _previewImport.toSql(),
      parameters: batch.toParams(userId: userId),
    );
    return WorkoutImportPreview.fromRow(rows.first.toColumnMap(), batch: batch);
  }

  @override
  Future<void> deleteWorkout({required String userId, required String workoutId}) async {
    await _pool.execute(
      _deleteWorkout.toSql(),
      parameters: {'workoutId': workoutId, 'userId': userId},
    );
  }
}

extension on Object? {
  /// The time a workout's `pauses` column (`[{"start", "end"}]`) stood still.
  /// A pause with no end stopped nothing that can be measured.
  Duration toPaused() {
    return switch (this) {
      final List pauses => [
        for (final pause in pauses)
          if (pause case {'start': _, 'end': _?}) WorkoutPause.fromJson(pause),
      ].fold(Duration.zero, (sum, pause) => sum + pause.duration),
      _ => Duration.zero,
    };
  }
}
