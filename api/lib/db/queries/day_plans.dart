part of '../db.dart';

/// Years of days ahead: a guard, never expected to bind.
const _maxDayPlans = 1000;

// Plans that changed and plans that were removed, as one stream in the order those
// changes finished. Like the workout feed, it reads only changes from transactions
// older than the oldest one still running, and a cursor from another cluster is
// stale. A reader starting from nothing has nothing to remove, so it is spared the
// removals.
const _dayPlanChanges = '''
WITH
_check AS (
  SELECT @sinceXid::text IS NOT NULL
         AND @sinceXid::text::xid8 >= pg_snapshot_xmax(pg_current_snapshot()) AS stale
),
_page AS (
  SELECT id, day, template_id, template, updated_at, removed_at, changed_xid
  FROM day_plans
  WHERE user_id = @userId
    AND changed_xid < pg_snapshot_xmin(pg_current_snapshot())
    AND (
      (@sinceXid::text IS NULL AND removed_at IS NULL)
      OR (changed_xid, id) > (@sinceXid::text::xid8, @sinceId::uuid)
    )
  ORDER BY changed_xid, id
  LIMIT @limit
)
SELECT
  c.stale,
  p.id, p.day, p.template_id, p.template, p.updated_at, p.removed_at, p.changed_xid::text AS xid
FROM _check c
LEFT JOIN _page p ON NOT c.stale
ORDER BY p.changed_xid, p.id
''';

// The later change stands, by the devices' clocks; one running ahead is held to the
// server's, or it would win over every change made for as long as it is ahead. A
// write that loses still stamps the row, so the feed hands the winner to the device
// that lost. An empty result is the cap.
const _saveDayPlan =
    '''
WITH
_new AS (
  SELECT
    @id::uuid AS id,
    @day::text::date AS day,
    @templateId::uuid AS template_id,
    @template::jsonb AS template,
    least(@at::timestamptz, now()) AS at
),
_saved AS (
  INSERT INTO day_plans AS p (id, user_id, day, template_id, template, updated_at)
  SELECT id, @userId, day, template_id, template, at
  FROM _new
  WHERE EXISTS (SELECT 1 FROM day_plans WHERE id = @id::uuid)
     OR (SELECT count(*) FROM day_plans WHERE user_id = @userId AND removed_at IS NULL) < $_maxDayPlans
  ON CONFLICT (id) DO UPDATE
  SET day         = CASE WHEN excluded.updated_at >= p.updated_at THEN excluded.day ELSE p.day END,
      template_id = CASE WHEN excluded.updated_at >= p.updated_at THEN excluded.template_id ELSE p.template_id END,
      template    = CASE WHEN excluded.updated_at >= p.updated_at THEN excluded.template ELSE p.template END,
      removed_at  = CASE WHEN excluded.updated_at >= p.updated_at THEN NULL ELSE p.removed_at END,
      updated_at  = greatest(excluded.updated_at, p.updated_at),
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

// One already removed stays as it was. A removal that loses to a later change stamps
// the row too, as a losing save does.
const _removeDayPlan = '''
WITH
_at AS (
  SELECT least(coalesce(@at::timestamptz, now()), now()) AS at
)
UPDATE day_plans p
SET template    = CASE WHEN a.at >= p.updated_at THEN NULL ELSE p.template END,
    removed_at  = CASE WHEN a.at >= p.updated_at THEN a.at END,
    updated_at  = greatest(a.at, p.updated_at),
    changed_xid = pg_current_xact_id()
FROM _at a
WHERE p.id = @id::uuid
  AND p.user_id = @userId
  AND p.removed_at IS NULL
''';
