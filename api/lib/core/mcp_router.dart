import 'package:heart/core/routing.dart';
import 'package:heart/db/db.dart';
import 'package:heart/mcp/server.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/models/lens.dart';
import 'package:heart/models/library.dart';
import 'package:relic/relic.dart';

/// Where the API attaches the MCP server. Its own function serves the same
/// router at the root of a dedicated host.
const mcpPrefix = '/mcp';

/// The MCP server as a router of its own: one endpoint, JSON-RPC in and out,
/// authenticated per request by the endpoint itself (whether a request counts
/// against the rate limit depends on the JSON-RPC method in its body), and
/// only the services its tools read.
RelicRouter buildMcpRouter({
  required Database database,
  required ProgramLibrary library,
  required BalancePairs balance,
}) {
  return RelicRouter()
    ..use('/', apiTokensDb(db: database))
    ..use('/', profilesDb(db: database))
    ..use('/', workoutsDb(db: database))
    ..use('/', exercisesDb(db: database))
    ..use('/', templatesDb(db: database))
    ..use('/', templateFoldersDb(db: database))
    ..use('/', goalsDb(db: database))
    ..use('/', anomaliesDb(db: database))
    ..use('/', programsDb(db: database))
    ..use('/', rosterDb(db: database))
    ..use('/', programChangesDb(db: database))
    ..use('/', coachLibraryDb(db: database))
    ..use('/', programLibrary(library: library))
    ..use('/', balancePairs(pairs: balance))
    ..add(.post, '/', mcpEndpoint)
    ..add(.get, '/.well-known/oauth-protected-resource', mcpResourceMetadata)
    ..add(.get, '/', mcpMethodNotAllowed)
    ..add(.delete, '/', mcpMethodNotAllowed)
    ..refuseHead('/', allowed: {.get, .post, .delete})
    ..refuseHead('/.well-known/oauth-protected-resource', allowed: {.get});
}
