import 'package:heart/core/mcp_router.dart';
import 'package:heart/core/me_router.dart';
import 'package:heart/core/oauth_router.dart';
import 'package:heart/core/routing.dart';
import 'package:heart/core/response.dart';
import 'package:heart/db/db.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/globals/firebase.dart' as firebase;
import 'package:heart/middleware/apple.dart';
import 'package:heart/middleware/authentication.dart';
import 'package:heart/middleware/authenticator.dart';
import 'package:heart/middleware/aws.dart';
import 'package:heart/middleware/config.dart';
import 'package:heart/middleware/cors.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/middleware/logging.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/oauth/fetch.dart';
import 'package:heart/middleware/version.dart';
import 'package:heart/models/apple.dart';
import 'package:heart/models/lens.dart';
import 'package:heart/models/library.dart';
import 'package:heart/routes/index.dart';
import 'package:heart/routes/me_index.dart';
import 'package:heart/storage/s3.dart';
import 'package:relic/relic.dart' hide Logger;

/// Assembles the fully-wired Relic application — every middleware, the service
/// bindings, and the route table — from its injected dependencies, but does
/// *not* bind a socket. `bin/main.dart` constructs the real dependencies (a
/// Postgres-backed [Database], an S3 [Storage], an SQS publisher) and calls
/// `serve()` on the result; tests construct fakes and drive HTTP through the
/// same wiring, so route registration, middleware order, request parsing, and
/// response serialization are all exercised exactly as they run in production.
///
/// [Database] implements every db-backed service interface, so the single
/// [database] fans out to all the `*Db` middlewares — the same object main used
/// to pass around. Pass [auth] to override token verification (a test hook that
/// returns a fixed user); when null the real Firebase verifier is used.
RelicApp buildApp({
  required AppConfig config,
  required AwsConfig aws,
  required Database database,
  required Storage storage,
  required EventPublisher eventPublisher,
  required AppleIdentityService apple,
  firebase.Authenticator? auth,
  JsonFetch fetch = guardedJsonFetch,
  // the program library and the balance pairs are read from the content
  // bucket [storage] already reaches, unless given
  ProgramLibrary? library,
  BalancePairs? balance,
}) {
  bool shouldCheckVersion(Request request) {
    if (config.shouldCheckVersion) return isAppRoute(request);
    return false;
  }

  // Outermost but for the log line: a preflight carries no bearer token and no
  // app version, so both gates below would turn one away, and the refusals
  // they issue have to reach a browser wearing CORS headers to be read as
  // refusals at all. Methods come from the route table so the advertised set
  // cannot drift from the one that exists.
  final crossOrigin = cors(
    origins: config.allowedOrigins,
    methods: {...routes.keys, ...meRoutes.keys}.map((route) => route.$2).toSet(),
  );

  final app = RelicApp()
    ..use('/', requestLogging())
    ..use('/', crossOrigin)
    ..use('/', version(minimal: config.minimalAppVersion, shouldCheckVersion: shouldCheckVersion))
    ..use('/', configuration(override: config))
    ..use('/', authenticator(implementation: auth))
    ..use('/', authentication(shouldAuthenticate: isAppRoute))
    ..use('/', awsConfig(config: aws))
    ..use('/accounts', profilesDb(db: database))
    ..use('/accounts', appleIdentity(service: apple))
    ..use('/accounts', workoutsDb(db: database))
    ..use('/accounts', goalsDb(db: database))
    ..use('/accounts', skipsDb(db: database))
    ..use('/accounts', dayPlansDb(db: database))
    ..use('/accounts', connectionsDb(db: database))
    ..use('/accounts', templatesDb(db: database))
    ..use('/accounts', templateFoldersDb(db: database))
    ..use('/accounts', imageStorageDb(db: storage))
    ..use('/accounts', apiTokensDb(db: database))
    ..use('/accounts', oauthDb(db: database))
    ..use('/charts', chartsDb(db: database))
    ..use('/exercise-preferences', exercisePreferencesDb(db: database))
    ..use('/connections', connectionsDb(db: database))
    ..use('/push', pushDb(db: database))
    ..use('/keys', keysDb(db: database))
    ..use('/connections', threadsDb(db: database))
    ..use('/threads', threadsDb(db: database))
    ..use('/coach', rosterDb(db: database))
    ..use('/coach', programChangesDb(db: database))
    ..use('/coach', programsDb(db: database))
    ..use('/library-programs', coachLibraryDb(db: database))
    ..use('/library-programs', programChangesDb(db: database))
    ..use('/library-programs', events(publisher: eventPublisher))
    ..use('/programs', events(publisher: eventPublisher))
    ..use('/templates', events(publisher: eventPublisher))
    ..use('/accounts', events(publisher: eventPublisher))
    ..use('/programs', programChangesDb(db: database))
    ..use('/templates', programChangesDb(db: database))
    ..use('/workouts', programChangesDb(db: database))
    ..use('/accounts', programChangesDb(db: database))
    ..use('/accounts', coachLibraryDb(db: database))
    ..use('/accounts', programsDb(db: database))
    ..use('/library-programs', programsDb(db: database))
    ..use('/invitations', coachLibraryDb(db: database))
    ..use('/invitation-links', coachLibraryDb(db: database))
    ..use('/invitation-links', programsDb(db: database))
    ..use('/programs', coachLibraryDb(db: database))
    ..use('/threads', events(publisher: eventPublisher))
    ..use('/notes', notesDb(db: database))
    ..use('/reports', reportsDb(db: database))
    ..use('/keys', events(publisher: eventPublisher))
    ..use('/events', keysDb(db: database))
    ..use('/invitations', invitationsDb(db: database))
    ..use('/events', pushDb(db: database))
    ..use('/events', checkInsDb(db: database))
    ..use('/invitation-links', invitationsDb(db: database))
    ..use('/invitation-links', events(publisher: eventPublisher))
    ..use('/blocks', invitationsDb(db: database))
    ..use('/comments', commentsDb(db: database))
    ..use('/comments', connectionsDb(db: database))
    ..use('/comments', events(publisher: eventPublisher))
    ..use('/reactions', reactionsDb(db: database))
    ..use('/reactions', events(publisher: eventPublisher))
    ..use('/devices', devicesDb(db: database))
    ..use('/exercises', exercisesDb(db: database))
    ..use('/goals', goalsDb(db: database))
    ..use('/programs', programsDb(db: database))
    ..use('/skips', skipsDb(db: database))
    ..use('/day-plans', dayPlansDb(db: database))
    ..use('/sealed-entries', sealedEntriesDb(db: database))
    ..use('/check-in-schedules', checkInsDb(db: database))
    ..use('/check-ins', checkInsDb(db: database))
    ..use('/check-ins', events(publisher: eventPublisher))
    ..use('/connections', checkInsDb(db: database))
    ..use('/anomalies', anomaliesDb(db: database))
    ..use('/feedback', imageStorageDb(db: storage))
    ..use('/workouts', workoutsDb(db: database))
    ..use('/workouts', imageDb(db: database))
    ..use('/workouts', imageStorageDb(db: storage))
    ..use('/workouts', importStorage(storage: storage))
    ..use('/templates', templatesDb(db: database))
    ..use('/template-folders', templateFoldersDb(db: database))
    ..use('/events', imageStorageDb(db: storage))
    ..use('/events', imageDb(db: database))
    ..use('/events', profilesDb(db: database))
    ..use('/events', appleIdentity(service: apple))
    ..use('/events', exercisesDb(db: database))
    ..use('/events', events(publisher: eventPublisher))
    // The router's own 404, distinguishable from a handler's: a client calling
    // a path or verb this table does not carry gets `route_not_found`, so a
    // wrong endpoint can be told apart from a missing row without guessing.
    //
    // Wrapped by hand because `use` maps stored routes, and the fallback is
    // not one — it is the terminal handler the router falls through to, so
    // nothing registered above reaches it on its own, logging included.
    ..fallback = requestLogging()(crossOrigin(respondWith((_) => JsonResponse.noSuchRoute())));

  app
    ..addRoutes(routes)
    ..attach(
      tokenPrefix,
      buildMeRouter(
        database: database,
        storage: storage,
        library: library ?? storage,
        balance: balance ?? storage,
      ),
      consume: true,
    )
    ..attach(
      mcpPrefix,
      buildMcpRouter(database: database, library: library ?? storage, balance: balance ?? storage),
      consume: true,
    )
    ..attach(oauthPrefix, buildOAuthRouter(database: database, fetch: fetch), consume: true);

  return app;
}
