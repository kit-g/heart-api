import 'package:heart/core/handler.dart';
import 'package:heart/core/request.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/models/errors.dart';
import 'package:heart/models/exercises.dart';
import 'package:heart_models/heart_models.dart';
import 'package:relic/relic.dart';

/// [owned] overrides the `?owned=` query, for a surface that only ever lists
/// the caller's own exercises.
Future<ExerciseResponse> getExercises(Request request, {bool? owned}) async {
  final locale = request.locale(request.config.supportedLocales, request.config.defaultLocale);
  owned ??= request.queryParameters.raw['owned'] == 'true';
  final response = await request.exerciseService.getExercises(
    request.userId,
    locale: locale,
    owned: owned,
  );
  return ExerciseResponse(exerciseLibrary: response);
}

Future<Model> createExercise(Request request) async {
  final input = await ExerciseCreateIn.fromRequest(request);
  final row = await request.exerciseService.createExercise(
    userId: request.userId,
    id: input.id,
    name: input.name,
    category: input.category,
    target: input.target,
    instructions: input.instructions,
    pattern: input.pattern,
    implements: input.implements,
    oneSided: input.oneSided,
  );
  // `created` rides along in the row map (heart-api#66) purely to pick
  // the status code — it is never part of the wire body.
  final created = row.remove('created') as bool;
  final model = ExerciseModel(row);
  if (created) return Created(model);
  return model;
}

Future<ExerciseModel> updateExercise(Request request) async {
  final exerciseId = request.pathParameters.raw[#exerciseId]!;
  // an id that couldn't be one names nothing, rather than failing the cast in SQL
  if (!_uuid.hasMatch(exerciseId)) throw NotFound(type: 'Exercise', id: exerciseId);
  final input = await ExerciseUpdateIn.fromRequest(request);

  final row = await request.exerciseService.updateExercise(
    userId: request.userId,
    exerciseId: exerciseId,
    name: input.name,
    category: input.category,
    target: input.target,
    instructions: input.instructions,
    archived: input.archived,
    pattern: input.pattern,
    implements: input.implements,
    oneSided: input.oneSided,
  );
  return ExerciseModel(row);
}

/// One action, one transaction: afterwards the user's history, routines,
/// preferences and goals read as if the target had been used all along, and a
/// custom source is gone. The same route with `?dryRun=true` is the preview.
Future<ExerciseMoveReport> moveExerciseHistory(Request request) async {
  final input = await ExerciseMoveIn.fromRequest(request, sourceId: request.pathParameters.raw[#exerciseId]!);
  return request.exerciseService.moveExerciseHistory(
    userId: request.userId,
    sourceId: input.sourceId,
    targetId: input.targetId,
    dryRun: input.dryRun,
    locale: request.contentLocale,
  );
}

final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
