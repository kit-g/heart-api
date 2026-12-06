import 'dart:convert';
import 'dart:io';

import 'package:heart/core/app.dart';
import 'package:heart/core/mcp_app.dart';
import 'package:heart/globals/firebase.dart';
import 'package:heart/middleware/aws.dart';
import 'package:heart_aws/heart_aws.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:relic/relic.dart';

import '../mocks.mocks.dart';

/// Boots the real [buildApp] wiring on an ephemeral loopback port and drives
/// genuine HTTP requests through it, with the leaf services and token verifier
/// replaced by mocks. This is the shared rig for the route-level integration
/// tests: a handler is exercised across the full production chain (version →
/// config → auth → service bindings → router → `apiHandler` error mapping)
/// rather than called in isolation.
///
/// [apple] is the Sign in with Apple client; it is a mock like the rest, so
/// no test reaches Apple and an un-stubbed call returns null the way a failed
/// exchange does.
///
/// A single [MockDatabase] backs every db service (the real [Database]
/// implements them all), [MockStorage] backs S3, and [config] is exposed so a
/// test can stub the request-time knobs a given handler reads (allowed mime
/// types, locales, `cdnAssetUrl`, …). The default token is `'good'`; anything
/// else is rejected the way Firebase would reject a bad credential.
class AppHarness {
  final MockDatabase db;
  final MockStorage storage;
  final MockEventPublisher events;
  final MockAppleIdentityService apple;
  final MockAppConfig config;
  final RelicApp _app;
  final RelicServer _server;

  new _(this.db, this.storage, this.events, this.apple, this.config, this._app, this._server);

  static const goodToken = 'good';

  /// relic registers every served app with the VM's isolate-reload stream when a
  /// VM service is on (CI runs the suite under coverage, which turns it on) and
  /// drops the registration on close. Its broadcast stream subscribes to the VM
  /// service when its listener count goes from zero to one and unsubscribes on
  /// the way back, so a start right after a stop races the previous cancel and
  /// the VM answers `(103) Stream already subscribed`, reported against whatever
  /// test just finished. One idle app per isolate, never closed, keeps the count
  /// above zero: no harness start ever re-subscribes.
  static final _keepAlive = RelicApp().serve(port: 0);

  /// The same guard for a test that serves an app of its own, not a harness:
  /// call it in `setUpAll`. Each test file is an isolate with a subscription
  /// of its own, so a file that never starts a harness has no idle app. It
  /// covers the last close too: with the idle app, no isolate ever
  /// unsubscribes, so none ends with relic's unawaited cancel in flight.
  ///
  /// The idle app is never closed. `dart test` ends the isolate itself; a
  /// file run directly (`dart test/core/app_test.dart`) will not exit.
  static Future<void> keepReloadSubscribed() => _keepAlive;

  /// A valid, correctly-signed Firebase token whose `sign_in_provider` is
  /// `anonymous` — exercises the 403 path without touching the network.
  static const anonymousToken = 'anonymous';

  /// [allowedOrigins] is read once, when `buildApp` wires the CORS middleware
  /// — the same way the minimum app version is — so it has to be passed in
  /// here rather than stubbed on [config] after the fact.
  ///
  /// [surface] `mcp` boots the MCP host's app ([buildMcpApp]) instead, locked
  /// to [originSecret] when one is given.
  static Future<AppHarness> start({
    User? user,
    Set<String> allowedOrigins = const {},
    String surface = 'api',
    String? originSecret,
  }) async {
    final db = MockDatabase();
    final storage = MockStorage();
    final events = MockEventPublisher();
    final apple = MockAppleIdentityService();
    final config = MockAppConfig();
    when(config.minimalAppVersion).thenReturn('1.0.0');
    when(config.shouldCheckVersion).thenReturn(false);
    when(config.firebaseProjectId).thenReturn('proj');
    when(config.allowedOrigins).thenReturn(allowedOrigins);
    when(config.oauth).thenReturn(null);
    when(config.supportedLocales).thenReturn(['en']);
    when(config.defaultLocale).thenReturn('en');

    final authenticated = user ?? User(id: 'u1', displayName: 'Sam');
    Future<User> verify(String _, String token) async {
      if (token == goodToken) return authenticated;
      if (token == anonymousToken) throw AnonymousAccountError();
      throw AuthenticationError();
    }

    final app = switch (surface) {
      'mcp' => buildMcpApp(
        config: config,
        database: db,
        library: storage,
        balance: storage,
        originSecret: originSecret,
      ),
      _ => buildApp(
        config: config,
        aws: AwsConfig(credentialsProvider: const AWSCredentialsProvider.defaultChain(), region: 'us-east-1'),
        database: db,
        storage: storage,
        eventPublisher: events,
        apple: apple,
        auth: verify,
      ),
    };
    await _keepAlive;
    final server = await app.serve(port: 0);
    return AppHarness._(db, storage, events, apple, config, app, server);
  }

  Future<void> stop() => _app.close();

  /// Sends [method] [path] and returns the status, raw body, and response
  /// headers. Attaches a `Bearer` token by default (pass `token: null` to hit
  /// a route anonymously) and JSON-encodes [body] when present.
  ///
  /// [extraHeaders] sets raw request headers — `origin` and the
  /// `access-control-request-*` pair, for anything exercising the CORS chain.
  /// [headers] comes back lower-cased with each value joined, since that is
  /// how a browser reads one.
  Future<({int status, String body, Map<String, String> headers})> send(
    String method,
    String path, {
    String? token = goodToken,
    Object? body,
    String? appVersion,
    Map<String, String> extraHeaders = const {},
  }) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, Uri.parse('http://127.0.0.1:${_server.port}$path'));
      if (token != null) request.headers.set('authorization', 'Bearer $token');
      if (appVersion != null) request.headers.set('x-app-version', appVersion);
      for (final MapEntry(key: name, value: value) in extraHeaders.entries) {
        request.headers.set(name, value);
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      final received = <String, String>{};
      response.headers.forEach((name, values) => received[name.toLowerCase()] = values.join(', '));
      return (status: response.statusCode, body: text, headers: received);
    } finally {
      client.close();
    }
  }
}
