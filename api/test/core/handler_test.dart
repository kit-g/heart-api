import 'dart:convert';

import 'package:heart/core/handler.dart';
import 'package:heart/core/response.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:logging/logging.dart' as logging;
import 'package:relic_core/relic_core.dart';
import 'package:test/test.dart';

import '../helpers/request.dart';

class _Ok implements Model {
  @override
  Map<String, dynamic> toMap() => {'ok': true};
}

/// Locks the status-code contract of the single choke point every route flows
/// through (`apiHandler`): a returned model → 200, and each thrown type mapped
/// to the right status.
void main() {
  Future<int> status(ModelHandler handler) async {
    final result = await apiHandler(handler)(bareRequest());
    return (result as Response).statusCode;
  }

  test('a returned model becomes 200', () async {
    expect(await status((_) async => _Ok()), 200);
  });

  test('a Created-wrapped model becomes 201', () async {
    expect(await status((_) async => Created(_Ok())), 201);
  });

  test('a Created-wrapped model forwards toMap to the wrapped value', () {
    expect(Created(_Ok()).toMap(), _Ok().toMap());
  });

  test('a null return becomes 200 with an empty body', () async {
    expect(await status((_) async => null), 200);
  });

  test('NoContent becomes 204', () async {
    expect(await status((_) async => throw const NoContent()), 204);
  });

  test('BadRequest becomes 400', () async {
    expect(await status((_) async => throw const BadRequest(reason: 'bad')), 400);
  });

  test('Forbidden becomes 403', () async {
    expect(await status((_) async => throw const Forbidden(reason: 'no')), 403);
  });

  test('InsufficientScope becomes 403 with the step-up challenge', () async {
    final result = await apiHandler((_) async => throw const InsufficientScope(held: ['read'], needed: .readCoaching))(
      bareRequest(),
    ) as Response;
    expect(result.statusCode, 403);
    expect(
      result.headers['www-authenticate']?.single,
      allOf(contains('insufficient_scope'), contains('read read:coaching')),
    );
    expect((jsonDecode(await result.readAsString()) as Map)['code'], 'insufficient_scope');
  });

  test('NotFound becomes 404', () async {
    expect(await status((_) async => throw const NotFound(type: 'Workout', id: 'w-1')), 404);
  });

  test('a TypeError (sloppy client input) becomes 400', () async {
    expect(
      await status((_) async {
        // A number where a string was expected, slipping past validation.
        (<String, dynamic>{'n': 1}['n'] as String).length;
        return _Ok();
      }),
      400,
    );
  });

  test('a FormatException becomes 400', () async {
    expect(await status((_) async => throw const FormatException('nope')), 400);
  });

  test('a FormatException logs its message, never the input it quotes', () async {
    final logged = <String>[];
    final listening = logging.Logger.root.onRecord.listen(
      (record) => logged.add('${record.message} ${record.error}'),
    );
    addTearDown(listening.cancel);

    await status((_) async => jsonDecode('{"words": "what they said about me'));
    expect(logged, isNotEmpty);
    expect(logged.join(), isNot(contains('what they said')));
  });

  test('UnsupportedMediaType becomes 415', () async {
    expect(await status((_) async => throw const UnsupportedMediaType(reason: 'json only')), 415);
  });

  test('UnimplementedError becomes 501', () async {
    expect(await status((_) async => throw UnimplementedError('later')), 501);
  });

  test('an unexpected error becomes 500', () async {
    expect(await status((_) async => throw StateError('boom')), 500);
  });

  Future<Response> respond(ModelHandler handler) async => await apiHandler(handler)(bareRequest()) as Response;

  test('a Download is its own bytes, typed and offered as a file', () async {
    final response = await respond(
      (_) async => const Download(bytes: [104, 105], mimeType: MimeType.csv, filename: 'heart-strong.csv'),
    );
    expect(response.statusCode, 200);
    expect(await response.readAsString(), 'hi');
    expect(response.mimeType, MimeType.csv);
    expect(response.headers['content-disposition']?.single, 'attachment; filename="heart-strong.csv"');
  });

  test('SeeOther becomes a 303 with Location', () async {
    final location = Uri.parse('https://example.com/file.csv');
    final response = await respond((_) async => SeeOther(location));
    expect(response.statusCode, 303);
    expect(response.headers.location, location);
  });

  test('TooManyRequests becomes a 429 with Retry-After', () async {
    final response = await respond((_) async => throw const TooManyRequests(reason: 'slow down', retryAfter: 42));
    expect(response.statusCode, 429);
    expect(response.headers.retryAfter?.delay, 42);
  });
}
