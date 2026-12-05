import 'dart:convert';

import 'package:heart/globals/config.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/tokens.dart';
import 'package:heart/models/tokens.dart';
import 'package:heart_models/heart_models.dart';
import 'package:logging/logging.dart';
import 'package:mockito/mockito.dart';
import 'package:relic/relic.dart' hide Logger;
import 'package:test/test.dart';

import '../helpers/request.dart';
import '../mocks.mocks.dart';

void main() {
  late MockApiTokenService service;
  late MockAppConfig config;
  final now = DateTime.utc(2026, 10, 4, 12);
  final secret = TokenSecret.mint();

  setUp(() {
    service = MockApiTokenService();
    config = MockAppConfig();
    when(config.freeApiLimits).thenReturn(ApiLimits.free);
    when(config.oauth).thenReturn(null);
  });

  TokenUse use({
    int minute = 1,
    int day = 1,
    DateTime? minuteStart,
    DateTime? dayStart,
    List<String> scopes = const ['read'],
  }) {
    return (
      userId: 'u1',
      resource: null,
      clientId: null,
      scopes: scopes,
      purpose: ApiTokenPurpose.aiAssistant,
      minuteStart: minuteStart ?? now,
      minuteCount: minute,
      dayStart: dayStart ?? now,
      dayCount: day,
    );
  }

  Request build({String? bearer, String? authorization, String? userAgent, String path = '/me/workouts'}) {
    final credentials = switch ((authorization, bearer)) {
      (final String authorization, _) => authorization,
      (null, final String bearer) => 'Bearer $bearer',
      (null, null) => null,
    };
    return bareRequest(
        method: Method.get,
        path: path,
        extraHeaders: {
          'authorization': ?credentials,
          'user-agent': ?userAgent,
        },
      )
      ..config = config
      ..apiTokenService = service;
  }

  Future<Response> run(Request request, {Handler? inner}) async {
    final handler = tokenAuthentication(clock: () => now)(
      inner ?? (req) async => Response.ok(body: Body.fromString(req.userId)),
    );
    return await handler(request) as Response;
  }

  test('a valid token reaches the handler as its account', () async {
    when(service.useToken(TokenSecret.hash(secret))).thenAnswer((_) async => use());

    final response = await run(build(bearer: secret));

    expect(response.statusCode, 200);
    expect(await response.readAsString(), 'u1');
  });

  test('a token that holds no read scope is a 403 asking for it, and never reaches the handler', () async {
    when(service.useToken(TokenSecret.hash(secret))).thenAnswer((_) async => use(scopes: const ['write:templates']));

    final response = await run(build(bearer: secret), inner: (_) async => throw StateError('reached the handler'));

    expect(response.statusCode, 403);
    expect((jsonDecode(await response.readAsString()) as Map)['code'], 'insufficient_scope');
    // To the byte: the hosts that re-authorize on this are parsers we don't
    // control, and a framework upgrade once rewrote it as `realm=heart`.
    expect(
      response.headers['www-authenticate']!.single,
      'Bearer realm="heart", error="insufficient_scope", scope="read write:templates", '
      'error_description="this needs the read scope"',
    );
  });

  test('missing, malformed and unknown tokens are the same 401 invalid_token', () async {
    when(service.useToken(any)).thenAnswer((_) async => null);

    for (final bearer in [null, 'not-a-token', 'a b', TokenSecret.mint()]) {
      final response = await run(build(bearer: bearer));
      expect(response.statusCode, 401);
      expect(response.headers['www-authenticate']!.single, 'Bearer realm="heart"');
      expect((jsonDecode(await response.readAsString()) as Map)['code'], 'invalid_token');
    }
    // A header that is not a scheme and its credentials is the same 401:
    // a token pasted without `Bearer`, another scheme, nothing after it.
    for (final authorization in [TokenSecret.mint(), 'Token abc', 'Bearer', 'Basic !!!', '']) {
      final response = await run(build(authorization: authorization));
      expect(response.statusCode, 401, reason: authorization);
      expect(response.headers['www-authenticate']!.single, 'Bearer realm="heart"');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['code'], 'invalid_token');
      expect(body['reason'], contains('Authorization: Bearer <token>'), reason: 'says how to send one');
    }
    // Only the well-formed one reaches the database.
    verify(service.useToken(any)).called(1);
  });

  test('a header that does not parse is counted in the log, without its value', () async {
    when(service.useToken(any)).thenAnswer((_) async => null);
    final lines = <String>[];
    Logger.root.level = Level.ALL;
    final sub = Logger.root.onRecord.listen((r) => lines.add('${r.message} ${r.error ?? ''}'));
    addTearDown(sub.cancel);

    await run(build(authorization: secret));

    expect(lines.where((line) => line.contains('Authorization header did not parse')), hasLength(1));
    expect(lines.join('\n'), isNot(contains(secret)));
  });

  test('a User-Agent that does not parse is no User-Agent, not a refusal', () async {
    // relic throws on an empty one, and the usage line reads it after the
    // handler has run: a write would be saved, then answered with a 400.
    when(service.useToken(TokenSecret.hash(secret))).thenAnswer((_) async => use());

    final response = await run(build(bearer: secret, userAgent: ''));

    expect(response.statusCode, 200);
  });

  test('over the minute window is a 429 until that window restarts', () async {
    when(service.useToken(any)).thenAnswer(
      (_) async => use(minute: 21, minuteStart: now.subtract(const Duration(seconds: 15))),
    );

    final response = await run(build(bearer: secret));

    expect(response.statusCode, 429);
    expect(response.headers.retryAfter?.delay, 45);
    final body = jsonDecode(await response.readAsString()) as Map;
    expect(body['code'], 'rate_limited');
    expect(body['retryAfter'], 45);
  });

  test('over the day window is a 429 until that window restarts', () async {
    when(service.useToken(any)).thenAnswer(
      (_) async => use(day: 201, dayStart: now.subtract(const Duration(hours: 23))),
    );

    final response = await run(build(bearer: secret));

    expect(response.statusCode, 429);
    expect(response.headers.retryAfter?.delay, 3600);
  });

  test('exactly at the limit still passes', () async {
    when(service.useToken(any)).thenAnswer((_) async => use(minute: 20, day: 200));
    expect((await run(build(bearer: secret))).statusCode, 200);
  });

  test('logs one usage line without the account id or the token', () async {
    when(service.useToken(any)).thenAnswer((_) async => use());
    final lines = <String>[];
    Logger.root.level = Level.ALL;
    final sub = Logger('ApiUsage').onRecord.listen((r) => lines.add(r.message));
    addTearDown(sub.cancel);

    await run(build(bearer: secret, userAgent: 'python-requests/2.32.3'));

    final line = jsonDecode(lines.single) as Map;
    expect(line, {
      'surface': 'me',
      'route': '/me/workouts',
      'status': 200,
      'credential': 'pat',
      'client': null,
      'purpose': 'aiAssistant',
      'uaFamily': 'python-requests',
      'account': isA<String>().having((a) => a.length, 'length', 16),
    });
    expect(lines.single, isNot(contains(secret)));
    expect(lines.single, isNot(contains('"u1"')));
  });

  test("a client's account id never reaches the usage line, only its place in the route", () async {
    when(service.useToken(any)).thenAnswer((_) async => use());
    final lines = <Map>[];
    Logger.root.level = Level.ALL;
    final sub = Logger('ApiUsage').onRecord.listen((r) => lines.add(jsonDecode(r.message) as Map));
    addTearDown(sub.cancel);

    await run(build(bearer: secret, path: '/me/coaching/clients/student-uid-1/workouts'));

    expect(lines.single['route'], '/me/coaching/clients/:clientId/workouts');
  });

  test('the usage line groups User-Agents by the tool behind them', () async {
    when(service.useToken(any, count: anyNamed('count'))).thenAnswer((_) async => use());
    final lines = <Map>[];
    Logger.root.level = Level.ALL;
    final sub = Logger('ApiUsage').onRecord.listen((r) => lines.add(jsonDecode(r.message) as Map));
    addTearDown(sub.cancel);

    const agents = {
      'curl/8.7.1': 'curl',
      'HomeAssistant/2026.10 aiohttp/3.10': 'home-assistant',
      'claude-code/2.1.0': 'claude-code',
      'Mozilla/5.0 (Macintosh)': 'browser',
      'my-sheet-sync/1.0': 'my-sheet-sync',
    };
    for (final agent in agents.keys) {
      await run(build(bearer: secret, userAgent: agent));
    }
    await run(build(bearer: secret));

    expect(lines.map((line) => line['uaFamily']), [...agents.values, null]);
  });
}
