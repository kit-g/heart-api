part of '../db.dart';

/// Years of days ahead: a guard, never expected to bind.
const _maxDayPlans = 1000;

/// Rows a user may hold, removed ones included, before a removal of a plan the
/// server never saw stops being kept.
const _maxDayPlanRows = 10000;

/// What a page's workouts add up to at most, in bytes of JSON, well under what one
/// Lambda response can carry.
const _dayPlansBudget = 3 * 1024 * 1024;

// Plans that changed and plans that were removed, as one stream in the order those
// changes finished. Like the workout feed, it reads only changes from transactions
// older than the oldest one still running, and a cursor from another cluster is
// stale. Removals are there from the beginning too: a device can hold a plan and
// have no cursor, when its feed was empty until now or its cursor went stale. No
// row starts past the budget, so one large plan still comes, and one more candidate
// than a page says whether there is more.
const _dayPlanChanges = '''
WITH
_check AS (
  SELECT @sinceXid::text IS NOT NULL
         AND @sinceXid::text::xid8 >= pg_snapshot_xmax(pg_current_snapshot()) AS stale
),
_candidates AS (
  SELECT
    id, day, template_id, template, updated_at, removed_at, changed_xid,
    coalesce(octet_length(template::text), 0) AS size
  FROM day_plans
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
  p.id, p.day, p.template_id, p.template, p.updated_at, p.removed_at, p.changed_xid::text AS xid
FROM _check c
LEFT JOIN _page p ON NOT c.stale
ORDER BY p.changed_xid, p.id
''';

// A change sent again from a clock running ahead would be given a later time on
// every try, and win over what others changed since: it is known by the time the
// device gave.
const _unseenDayPlanChange = '(p.ahead_at IS NULL OR p.ahead_at IS DISTINCT FROM @at::timestamptz)';

const _dayPlanSaveWins = '(excluded.updated_at > p.updated_at AND $_unseenDayPlanChange)';

const _dayPlanRemovalWins = '(excluded.updated_at >= p.updated_at AND $_unseenDayPlanChange)';

// The later change stands, by the devices' clocks; one running ahead is held to the
// server's, or it would win over every change made for as long as it is ahead. At
// the same time a removal stands over a change, and the change already there over
// another. A write that loses still stamps the row, so the feed hands the winner to
// the device that lost. An empty result is the cap.
const _saveDayPlan =
    '''
WITH
_saved AS (
  INSERT INTO day_plans AS p (id, user_id, day, template_id, template, updated_at, ahead_at)
  SELECT
    @id::uuid,
    @userId,
    @day::text::date,
    @templateId::uuid,
    @template::jsonb,
    least(@at::timestamptz, now()),
    CASE WHEN @at::timestamptz > now() THEN @at::timestamptz END
  WHERE EXISTS (SELECT 1 FROM day_plans WHERE id = @id::uuid)
     OR (SELECT count(*) FROM day_plans WHERE user_id = @userId AND removed_at IS NULL) < $_maxDayPlans
  ON CONFLICT (id) DO UPDATE
  SET day         = CASE WHEN $_dayPlanSaveWins THEN excluded.day ELSE p.day END,
      template_id = CASE WHEN $_dayPlanSaveWins THEN excluded.template_id ELSE p.template_id END,
      template    = CASE WHEN $_dayPlanSaveWins THEN excluded.template ELSE p.template END,
      removed_at  = CASE WHEN $_dayPlanSaveWins THEN NULL ELSE p.removed_at END,
      updated_at  = CASE WHEN $_dayPlanSaveWins THEN excluded.updated_at ELSE p.updated_at END,
      ahead_at    = CASE WHEN $_dayPlanSaveWins THEN coalesce(excluded.ahead_at, p.ahead_at) ELSE p.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE p.user_id = excluded.user_id
  RETURNING id, day, template_id, template, updated_at, removed_at, xmax = 0 AS created
)
SELECT id, day, template_id, template, updated_at, removed_at, created, false AS taken FROM _saved
UNION ALL
SELECT id, NULL, NULL, NULL, NULL, NULL, false, true
FROM day_plans
WHERE id = @id::uuid
  AND user_id <> @userId
''';

// A removal of a plan the server hasn't seen is kept too: its creation may still be
// on its way. A later removal of one already removed moves its time forward, so that
// a change made between the two stays lost whichever arrives first. Answers the plan
// when it stands all the same.
const _removeDayPlan =
    '''
WITH
_removed AS (
  INSERT INTO day_plans AS p (id, user_id, updated_at, removed_at, ahead_at)
  SELECT
    @id::uuid,
    @userId,
    least(coalesce(@at::timestamptz, now()), now()),
    least(coalesce(@at::timestamptz, now()), now()),
    CASE WHEN @at::timestamptz > now() THEN @at::timestamptz END
  WHERE EXISTS (SELECT 1 FROM day_plans WHERE id = @id::uuid)
     OR (SELECT count(*) FROM day_plans WHERE user_id = @userId) < $_maxDayPlanRows
  ON CONFLICT (id) DO UPDATE
  SET template    = CASE WHEN $_dayPlanRemovalWins THEN NULL ELSE p.template END,
      removed_at  = CASE WHEN $_dayPlanRemovalWins THEN excluded.removed_at ELSE p.removed_at END,
      updated_at  = CASE WHEN $_dayPlanRemovalWins THEN excluded.updated_at ELSE p.updated_at END,
      ahead_at    = CASE WHEN $_dayPlanRemovalWins THEN coalesce(excluded.ahead_at, p.ahead_at) ELSE p.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE p.user_id = excluded.user_id
  RETURNING id, day, template_id, template, updated_at, removed_at
)
SELECT id, day, template_id, template, updated_at
FROM _removed
WHERE removed_at IS NULL
''';
