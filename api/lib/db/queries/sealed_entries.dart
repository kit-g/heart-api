part of '../db.dart';

/// Ten years of more than ten a day: a guard, never expected to bind.
const _maxSealedEntries = 50000;

/// Rows a user may hold, removed ones included, before a removal of an entry the
/// server never saw stops being kept.
const _maxSealedEntryRows = 100000;

/// What a page's content adds up to at most, in bytes, well under what one Lambda
/// response can carry.
const _sealedEntriesBudget = 3 * 1024 * 1024;

// The planned days' feed (_dayPlanChanges), over entries: only changes from
// transactions older than the oldest one still running, a cursor from another
// cluster is stale, and removals are there from the beginning, since a device can
// hold an entry and have no cursor. One more candidate than a page says whether
// there is more.
const _sealedEntryChanges = '''
WITH
_check AS (
  SELECT @sinceXid::text IS NOT NULL
         AND @sinceXid::text::xid8 >= pg_snapshot_xmax(pg_current_snapshot()) AS stale
),
_candidates AS (
  SELECT id, content, updated_at, removed_at, changed_xid, coalesce(octet_length(content), 0) AS size
  FROM sealed_entries
  WHERE user_id = @userId
    AND changed_xid < pg_snapshot_xmin(pg_current_snapshot())
    AND (@sinceXid::text IS NULL OR (changed_xid, id) > (@sinceXid::text::xid8, @sinceId::uuid))
  ORDER BY changed_xid, id
  LIMIT @limit::int + 1
),
_page AS (
  SELECT *
  FROM (
    SELECT
      c.*,
      sum(size) OVER (ORDER BY changed_xid, id ROWS UNBOUNDED PRECEDING) - size AS before,
      row_number() OVER (ORDER BY changed_xid, id) AS n
    FROM _candidates c
  ) r
  WHERE before < @budget::int
    AND n <= @limit::int
)
SELECT
  c.stale,
  (SELECT count(*) FROM _candidates) AS candidates,
  p.id, p.content, p.updated_at, p.removed_at, p.changed_xid::text AS xid
FROM _check c
LEFT JOIN _page p ON NOT c.stale
ORDER BY p.changed_xid, p.id
''';

// A change sent again from a clock running ahead would be given a later time on
// every try, and win over what others changed since: it is known by the time the
// device gave. Only that one is: with no word of which device it came from, an older
// change arriving late looks the same as a new one from a clock less far ahead.
const _unseenEntryChange = '(e.ahead_at IS NULL OR e.ahead_at IS DISTINCT FROM @at::timestamptz)';

const _entrySaveWins = '(excluded.updated_at > e.updated_at AND $_unseenEntryChange)';

const _entryRemovalWins = '(excluded.updated_at >= e.updated_at AND $_unseenEntryChange)';

// The later change stands, by the devices' clocks; one running ahead is held to the
// server's. At the same time a removal stands over a change, and the change already
// there over another. A write that loses still stamps the row, so the feed hands the
// winner to the device that lost. An empty result is the cap: a removed entry
// coming back is held to it too, and a change that loses to a removal isn't, since it
// adds nothing.
const _saveSealedEntry =
    '''
WITH
_saved AS (
  INSERT INTO sealed_entries AS e (id, user_id, content, updated_at, ahead_at)
  SELECT
    @id::uuid,
    @userId,
    @content::text,
    least(@at::timestamptz, now()),
    CASE WHEN @at::timestamptz > now() THEN @at::timestamptz END
  WHERE EXISTS (
    SELECT 1
    FROM sealed_entries e
    WHERE id = @id::uuid
      AND (removed_at IS NULL OR updated_at >= least(@at::timestamptz, now()) OR NOT $_unseenEntryChange)
  )
     OR (SELECT count(*) FROM sealed_entries WHERE user_id = @userId AND removed_at IS NULL) < $_maxSealedEntries
  ON CONFLICT (id) DO UPDATE
  SET content     = CASE WHEN $_entrySaveWins THEN excluded.content ELSE e.content END,
      removed_at  = CASE WHEN $_entrySaveWins THEN NULL ELSE e.removed_at END,
      updated_at  = CASE WHEN $_entrySaveWins THEN excluded.updated_at ELSE e.updated_at END,
      ahead_at    = CASE WHEN $_entrySaveWins THEN coalesce(excluded.ahead_at, e.ahead_at) ELSE e.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE e.user_id = excluded.user_id
  RETURNING id, content, updated_at, removed_at, xmax = 0 AS created
)
SELECT id, content, updated_at, removed_at, created, false AS taken
FROM _saved
UNION ALL
SELECT id, NULL, NULL, NULL, false, true
FROM sealed_entries
WHERE id = @id::uuid
  AND user_id <> @userId
''';

// A removal of an entry the server hasn't seen is kept too: its creation may still be
// on its way. A later removal of one already removed moves its time forward, so that a
// change made between the two stays lost whichever arrives first. Answers the entry
// when it stands all the same.
const _removeSealedEntry =
    '''
WITH
_removed AS (
  INSERT INTO sealed_entries AS e (id, user_id, updated_at, removed_at, ahead_at)
  SELECT
    @id::uuid,
    @userId,
    least(coalesce(@at::timestamptz, now()), now()),
    least(coalesce(@at::timestamptz, now()), now()),
    CASE WHEN @at::timestamptz > now() THEN @at::timestamptz END
  WHERE EXISTS (SELECT 1 FROM sealed_entries WHERE id = @id::uuid)
     OR (SELECT count(*) FROM sealed_entries WHERE user_id = @userId) < $_maxSealedEntryRows
  ON CONFLICT (id) DO UPDATE
  SET content     = CASE WHEN $_entryRemovalWins THEN NULL ELSE e.content END,
      removed_at  = CASE WHEN $_entryRemovalWins THEN excluded.removed_at ELSE e.removed_at END,
      updated_at  = CASE WHEN $_entryRemovalWins THEN excluded.updated_at ELSE e.updated_at END,
      ahead_at    = CASE WHEN $_entryRemovalWins THEN coalesce(excluded.ahead_at, e.ahead_at) ELSE e.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE e.user_id = excluded.user_id
  RETURNING id, content, updated_at, removed_at
)
SELECT id, content, updated_at
FROM _removed
WHERE removed_at IS NULL
''';
