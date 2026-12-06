import 'dart:convert';
import 'dart:io';

import 'package:heart/core/app.dart';
import 'package:heart/globals/firebase.dart';
import 'package:heart/middleware/aws.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_aws/heart_aws.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:relic/relic.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';
import '../mocks.mocks.dart';

/// End-to-end tests that drive real HTTP requests through the fully-wired app
/// [buildApp] returns. Nothing here is stubbed except the leaf services and the
/// token verifier — every request travels the production middleware chain (log
/// → version → config → auth → service bindings), the real router, and the real
/// [apiHandler] error mapping. This is the only layer that proves the pieces are
/// wired together: that routes sit at the paths/verbs they claim, that auth
/// guards them, and that handler results become the right HTTP status + body.
void main() {
  late MockDatabase db;
  late RelicApp app;
  late RelicServer server;
  late int port;

  /// Verifies [token], accepting only `'good'`; anything else is rejected the
  /// way Firebase would reject a bad credential.
  Future<User> verifyToken(String _, String token) async {
    if (token == 'good') return User(id: 'u1', displayName: 'Sam');
    throw AuthenticationError();
  }

  // This file starts and stops an app per test, so without the idle app each
  // close unsubscribes and each start subscribes again.
  setUpAll(AppHarness.keepReloadSubscribed);

  setUp(() async {
    db = MockDatabase();

    final config = MockAppConfig();
    when(config.minimalAppVersion).thenReturn('1.0.0');
    when(config.shouldCheckVersion).thenReturn(false);
    when(config.firebaseProjectId).thenReturn('proj');
    when(config.allowedOrigins).thenReturn(const {});
    when(config.supportedLocales).thenReturn(['en']);
    when(config.defaultLocale).thenReturn('en');

    app = buildApp(
      config: config,
      aws: AwsConfig(credentialsProvider: const AWSCredentialsProvider.defaultChain(), region: 'us-east-1'),
      database: db,
      storage: MockStorage(),
      eventPublisher: MockEventPublisher(),
      apple: MockAppleIdentityService(),
      auth: verifyToken,
    );

    server = await app.serve(port: 0);
    port = server.port;
  });

  tearDown(() => app.close());

  Future<({int status, String body})> send(
    String method,
    String path, {
    String? token,
    String? appVersion,
    String? contentType,
    String? authorization,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, Uri.parse('http://127.0.0.1:$port$path'));
      if (token != null) request.headers.set('authorization', 'Bearer $token');
      if (authorization != null) request.headers.set('authorization', authorization);
      if (appVersion != null) request.headers.set('x-app-version', appVersion);
      if (contentType != null) request.headers.set('content-type', contentType);
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return (status: response.statusCode, body: body);
    } finally {
      client.close();
    }
  }

  group('authentication', () {
    test('a public route is reachable without a token', () async {
      final res = await send('GET', '/version');
      expect(res.status, 200);
      expect(jsonDecode(res.body), containsPair('commit', anything));
    });

    test('a protected route returns 401 without a token', () async {
      expect((await send('GET', '/accounts/u1/goals')).status, 401);
    });

    test('an Authorization that is not a scheme and its credentials is the 401 of no token', () async {
      // heart-api#536: relic answered these itself, a plain-text 400.
      final none = await send('GET', '/accounts/u1/goals');
      for (final authorization in ['good', 'Token good', 'Bearer']) {
        final res = await send('GET', '/accounts/u1/goals', authorization: authorization);
        expect((res.status, res.body), (401, none.body), reason: authorization);
      }
    });

    test('a protected route returns 401 for a rejected token', () async {
      expect((await send('GET', '/accounts/u1/goals', token: 'bad')).status, 401);
    });

    test('a valid token reaches the handler and serializes the result', () async {
      when(
        db.getTargetUserGoals(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          archived: anyNamed('archived'),
        ),
      ).thenAnswer((_) async => const <Goal>[]);

      final res = await send('GET', '/accounts/u1/goals', token: 'good');
      expect(res.status, 200);
      expect(jsonDecode(res.body), containsPair('goals', isEmpty));
      // the authenticated user's id is threaded through as the requester, and the
      // absent query flag defaults to the live slice
      verify(db.getTargetUserGoals(requesterId: 'u1', targetUserId: 'u1', archived: false)).called(1);
    });

    test('the ?archived=true query flag reaches the service', () async {
      when(
        db.getTargetUserGoals(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          archived: anyNamed('archived'),
        ),
      ).thenAnswer((_) async => const <Goal>[]);

      final res = await send('GET', '/accounts/u1/goals?archived=true', token: 'good');
      expect(res.status, 200);
      verify(db.getTargetUserGoals(requesterId: 'u1', targetUserId: 'u1', archived: true)).called(1);
    });
  });

  group('routing + path parameters', () {
    test('an unknown path falls through to 404 (once authenticated)', () async {
      final res = await send('GET', '/does-not-exist', token: 'good');
      expect(res.status, 404);
      // `route_not_found`, not the `not_found` a handler returns for a missing
      // row: a caller asking for an endpoint that does not exist is always a
      // bug, and the two have to be separable for anything to act on that.
      expect(jsonDecode(res.body), containsPair('code', 'route_not_found'));
    });

    test('a known path with an unregistered verb is a 405, not a 404', () async {
      // Relic answers this itself, above the fallback — so unlike the 404 it
      // carries no body of ours and cannot be relabelled here.
      expect((await send('POST', '/version', token: 'good')).status, 405);
    });

    test('a HEAD on a GET-only path is the same 405, not the GET', () async {
      // relic 2.0 routes a HEAD to the GET of a path that registers none.
      // `addRoutes` registers every verb a path does not serve, HEAD among
      // them, so the answer installed builds have always had stays.
      expect((await send('HEAD', '/version')).status, 405);
    });

    test('a HEAD on the authorization endpoint never runs it', () async {
      // Its GET stores a consent request; a link scanner's HEAD must not.
      expect((await send('HEAD', '/oauth/authorize?client_id=c1')).status, 405);
    });

    test('JSON declared and nothing sent is a 400 malformed_request, not a 415', () async {
      // relic 2.0 leaves a body without content untyped, whatever its
      // Content-Type; `json()` asks the header, so the answer is 1.2's.
      final res = await send('POST', '/templates', token: 'good', contentType: 'application/json');
      expect(res.status, 400);
      expect(jsonDecode(res.body), containsPair('code', 'malformed_request'));
    });

    test('programs are wired: the list and a delete that keeps the templates', () async {
      when(db.getPrograms(any)).thenAnswer((_) async => [Program(id: 'p-1', name: 'Stretch')]);
      when(
        db.deleteProgram(
          userId: anyNamed('userId'),
          programId: anyNamed('programId'),
          keepTemplates: anyNamed('keepTemplates'),
        ),
      ).thenAnswer((_) async {});

      final list = await send('GET', '/programs', token: 'good');
      expect(list.status, 200);
      expect(jsonDecode(list.body), {
        'programs': [
          {'id': 'p-1', 'name': 'Stretch', 'rules': {}, 'archived': false, 'sessions': []},
        ],
      });

      when(
        db.getProgramActions(userId: anyNamed('userId'), programId: anyNamed('programId')),
      ).thenAnswer((_) async => [ProgramAction(kind: .pause, at: DateTime.utc(2026, 10, 14))]);
      final actions = await send('GET', '/programs/p-1/actions', token: 'good');
      expect(actions.status, 200);
      expect(jsonDecode(actions.body), {
        'actions': [
          {'kind': 'pause', 'at': '2026-10-14T00:00:00.000Z'},
        ],
      });

      final deleted = await send('DELETE', '/programs/p-1?keepTemplates=true', token: 'good');
      expect(deleted.status, 204);
      verify(db.deleteProgram(userId: 'u1', programId: 'p-1', keepTemplates: true)).called(1);
    });

    test('skips are wired', () async {
      when(
        db.getSkips(userId: anyNamed('userId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
      ).thenAnswer((_) async => const Page<TrainingSkip>(items: [], hasMore: false));

      final res = await send('GET', '/skips', token: 'good');
      expect(res.status, 200);
      expect(jsonDecode(res.body), containsPair('skips', isEmpty));
    });

    test('a :pathParameter is captured and passed to the service', () async {
      when(db.deleteGoal(any, any)).thenAnswer((_) async {});

      final res = await send('DELETE', '/goals/g-42', token: 'good');
      expect(res.status, 204); // NoContent -> 204, empty body
      expect(res.body, isEmpty);
      verify(db.deleteGoal('g-42', 'u1')).called(1);
    });
  });

  group('error mapping', () {
    test('an ApiException thrown by a service becomes its HTTP status', () async {
      when(db.deleteGoal(any, any)).thenThrow(const NotFound(type: 'goal', id: 'g-42'));

      final res = await send('DELETE', '/goals/g-42', token: 'good');
      expect(res.status, 404);
      expect(jsonDecode(res.body), containsPair('error', 'not found'));
    });
  });

  group('version gate', () {
    test('426 when the client version is below the minimum', () async {
      await app.close(); // replace the setUp app with one whose config enforces versions
      when(
        db.getTargetUserGoals(requesterId: anyNamed('requesterId'), targetUserId: anyNamed('targetUserId')),
      ).thenAnswer((_) async => const <Goal>[]);
      // The gate only fires on non-exempt routes when the config demands it.
      final config = MockAppConfig();
      when(config.minimalAppVersion).thenReturn('2.0.0');
      when(config.shouldCheckVersion).thenReturn(true);
      when(config.firebaseProjectId).thenReturn('proj');
      when(config.allowedOrigins).thenReturn(const {});
      app = buildApp(
        config: config,
        aws: AwsConfig(credentialsProvider: const AWSCredentialsProvider.defaultChain(), region: 'us-east-1'),
        database: db,
        storage: MockStorage(),
        eventPublisher: MockEventPublisher(),
        apple: MockAppleIdentityService(),
        auth: verifyToken,
      );
      server = await app.serve(port: 0);
      port = server.port;

      expect((await send('GET', '/accounts/u1/goals', token: 'good', appVersion: '1.0.0')).status, 426);
      expect((await send('GET', '/accounts/u1/goals', token: 'good', appVersion: '2.1.0')).status, 200);
      // The first requests of a cold launch leave before the app installs its headers; they are not an old build.
      expect((await send('GET', '/accounts/u1/goals', token: 'good')).status, 200);
    });
  });
}
