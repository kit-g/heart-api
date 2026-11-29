part of 'inputs.dart';

/// Cursor-based pagination query for list endpoints: `?cursor=<opaque>&limit=N`.
///
/// The cursor is opaque to clients — it's whatever the previous page's response
/// returned, absent once the list is exhausted. [limit] is validated and
/// clamped so a client can't request an unbounded page.
class PageQuery {
  final String? cursor;
  final int limit;

  const new _({required this.cursor, required this.limit});

  static PageQuery fromRequest(Request req, {int defaultLimit = 30, int maxLimit = 100}) {
    return read(Query.of(req), defaultLimit: defaultLimit, maxLimit: maxLimit);
  }

  /// The first page, at the size the request names. For a read that answers the
  /// start of more than one list: a cursor would belong to only one of them, so one
  /// is refused, and a caller paging this way isn't handed the first page for ever.
  static PageQuery first(Request req, {int defaultLimit = 30, int maxLimit = 100}) {
    final page = fromRequest(req, defaultLimit: defaultLimit, maxLimit: maxLimit);
    if (page.cursor != null) {
      throw const BadRequest(
        code: 'no_cursor',
        reason: 'this read answers each list from its start: page a list through its own read',
      );
    }
    return page;
  }

  static PageQuery read(Query q, {int defaultLimit = 30, int maxLimit = 100}) {
    return PageQuery._(
      cursor: q.stringOrNull('cursor', description: 'The `cursor` of the last page.'),
      limit: q.integer('limit', defaultValue: defaultLimit, min: 1, max: maxLimit),
    );
  }
}
