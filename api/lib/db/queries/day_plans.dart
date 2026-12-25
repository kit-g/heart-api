part of '../db.dart';

/// Years of days ahead: a guard, never expected to bind.
const _maxDayPlans = 1000;

/// Rows a user may hold, removed ones included, before a removal of a plan the
/// server never saw stops being kept.
const _maxDayPlanRows = 10000;

/// What a page's workouts add up to at most, in bytes of JSON, well under what one
/// Lambda response can carry.
const _dayPlansBudget = 3 * 1024 * 1024;

/// Whose plan `p` is when a coach made it, as its owner calls them, and whether the
/// owner hid it: what only `@userId`, its owner, reads.
final _dayPlanOwnerColumns =
    '''
p.coach_id,
  (
    SELECT ${_calledBy(reader: '@userId', person: 'coach.id', username: 'coach.username')}
    FROM profiles coach
    WHERE coach.id = p.coach_id
  ) AS coach_name,
  p.coach_day,
  p.hidden_at''';

// Plans that changed and plans that were removed, as one stream in the order those
// changes finished. Like the workout feed, it reads only changes from transactions
// older than the oldest one still running, and a cursor from another cluster is
// stale. Removals are there from the beginning too: a device can hold a plan and
// have no cursor, when its feed was empty until now or its cursor went stale. No
// row starts past the budget, so one large plan still comes, and one more candidate
// than a page says whether there is more.
final _dayPlanChanges =
    '''
WITH
_check AS (
  SELECT @sinceXid::text IS NOT NULL
         AND @sinceXid::text::xid8 >= pg_snapshot_xmax(pg_current_snapshot()) AS stale
),
_candidates AS (
  SELECT
    id, day, template_id, updated_at, removed_at, changed_xid, coach_id, coach_day, hidden_at,
    CASE WHEN removed_at IS NULL THEN template END AS template,
    CASE WHEN removed_at IS NULL THEN octet_length(template::text) ELSE 0 END AS size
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
  p.id, p.day, p.template_id, p.template, p.updated_at, p.removed_at, p.changed_xid::text AS xid,
  $_dayPlanOwnerColumns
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
final _saveDayPlan =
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
     OR (SELECT count(*) FROM day_plans WHERE user_id = @userId AND removed_at IS NULL AND coach_day IS NULL) < $_maxDayPlans
  ON CONFLICT (id) DO UPDATE
  SET day         = CASE WHEN $_dayPlanSaveWins THEN excluded.day ELSE p.day END,
      template_id = CASE WHEN $_dayPlanSaveWins THEN excluded.template_id ELSE p.template_id END,
      template    = CASE WHEN $_dayPlanSaveWins THEN excluded.template ELSE p.template END,
      removed_at  = CASE WHEN $_dayPlanSaveWins THEN NULL ELSE p.removed_at END,
      workout_id  = CASE WHEN $_dayPlanSaveWins THEN NULL ELSE p.workout_id END,
      stood_at    = CASE WHEN $_dayPlanSaveWins THEN NULL ELSE p.stood_at END,
      coach_removed_at = CASE WHEN $_dayPlanSaveWins THEN NULL ELSE p.coach_removed_at END,
      updated_at  = CASE WHEN $_dayPlanSaveWins THEN excluded.updated_at ELSE p.updated_at END,
      ahead_at    = CASE WHEN $_dayPlanSaveWins THEN coalesce(excluded.ahead_at, p.ahead_at) ELSE p.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE p.user_id = excluded.user_id
  RETURNING
    id, day, template_id, template, updated_at, removed_at, coach_id, coach_day, hidden_at,
    xmax = 0 AS created
)
SELECT
  p.id, p.day, p.template_id, p.template, p.updated_at, p.removed_at, p.created, false AS taken,
  $_dayPlanOwnerColumns
FROM _saved p
UNION ALL
SELECT id, NULL, NULL, NULL, NULL, NULL, false, true, NULL, NULL, NULL, NULL
FROM day_plans
WHERE id = @id::uuid
  AND user_id <> @userId
''';

// A removal of a plan the server hasn't seen is kept too: its creation may still be
// on its way. A later removal of one already removed moves its time forward, so that
// a change made between the two stays lost whichever arrives first. Answers the plan
// when it stands all the same. A plan that became a workout keeps what it was, and
// so does one a coach made, for the coach to read. Which workout that was is kept even
// from a removal that came second.
final _removeDayPlan =
    '''
WITH
_removed AS (
  INSERT INTO day_plans AS p (id, user_id, updated_at, removed_at, workout_id, ahead_at)
  SELECT
    @id::uuid,
    @userId,
    least(coalesce(@at::timestamptz, now()), now()),
    least(coalesce(@at::timestamptz, now()), now()),
    @workoutId::uuid,
    CASE WHEN @at::timestamptz > now() THEN @at::timestamptz END
  WHERE EXISTS (SELECT 1 FROM day_plans WHERE id = @id::uuid)
     OR (SELECT count(*) FROM day_plans WHERE user_id = @userId) < $_maxDayPlanRows
  ON CONFLICT (id) DO UPDATE
  SET template    = CASE
        WHEN NOT $_dayPlanRemovalWins OR p.coach_day IS NOT NULL THEN p.template
        WHEN coalesce(excluded.workout_id, p.workout_id) IS NOT NULL THEN p.template
      END,
      workout_id  = CASE
        WHEN $_dayPlanRemovalWins THEN coalesce(excluded.workout_id, p.workout_id)
        WHEN p.removed_at IS NOT NULL THEN coalesce(p.workout_id, excluded.workout_id)
      END,
      stood_at    = CASE WHEN $_dayPlanRemovalWins AND p.removed_at IS NULL THEN p.updated_at ELSE p.stood_at END,
      removed_at  = CASE WHEN $_dayPlanRemovalWins THEN excluded.removed_at ELSE p.removed_at END,
      updated_at  = CASE WHEN $_dayPlanRemovalWins THEN excluded.updated_at ELSE p.updated_at END,
      ahead_at    = CASE WHEN $_dayPlanRemovalWins THEN coalesce(excluded.ahead_at, p.ahead_at) ELSE p.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE p.user_id = excluded.user_id
  RETURNING id, day, template_id, template, updated_at, removed_at, coach_id, coach_day, hidden_at
)
SELECT p.id, p.day, p.template_id, p.template, p.updated_at, $_dayPlanOwnerColumns
FROM _removed p
WHERE p.removed_at IS NULL
''';

/// Hiding what is already hidden keeps the first time, and showing what isn't
/// changes nothing. Either way the answer is the plan, so one that doesn't stand, or
/// isn't here yet, reads as missing.
const _hideDayPlan = '''
WITH
_changed AS (
  UPDATE day_plans
  SET hidden_at   = CASE WHEN @hidden::boolean THEN least(coalesce(@at::timestamptz, now()), now()) END,
      changed_xid = pg_current_xact_id()
  WHERE id = @id::uuid
    AND user_id = @userId
    AND removed_at IS NULL
    AND (hidden_at IS NOT NULL) <> @hidden::boolean
  RETURNING id
)
SELECT id
FROM day_plans
WHERE id = @id::uuid
  AND user_id = @userId
  AND removed_at IS NULL
''';

/// Standing plans one coach may have made for one client.
const _maxCoachDayPlans = 400;

// Of the plans a coach sends (`_sent`: id, n), which can be taken: one of theirs that
// stands, isn't hidden, and was made since this coaching began, or a new one there is
// room for. Plans the coach can't reach take none of that room.
const _coachDayPlansTaken =
    '''
_known AS (
  SELECT
    p.id,
    p.user_id = @userId AND p.coach_id IS NOT DISTINCT FROM @coachId AS theirs,
    p.removed_at IS NULL AND _readable_at((SELECT r FROM _rel), p.created_at, p.hidden_at) AS stands
  FROM day_plans p
  JOIN _sent s ON s.id = p.id
),
_new AS (
  SELECT s.id, row_number() OVER (ORDER BY s.n) AS place
  FROM _sent s
  WHERE NOT EXISTS (SELECT 1 FROM _known k WHERE k.id = s.id)
),
_taken AS (
  SELECT id FROM _known WHERE theirs AND stands
  UNION ALL
  SELECT id
  FROM _new
  WHERE place <= $_maxCoachDayPlans - (
    SELECT count(*)
    FROM day_plans
    WHERE user_id = @userId
      AND coach_id = @coachId
      AND removed_at IS NULL
      AND _readable_at((SELECT r FROM _rel), created_at, hidden_at)
  )
)''';

/// Why a sent plan `s`, known as `k` if at all, wasn't taken.
const _coachDayPlanRefusal = '''
CASE
  WHEN k.id IS NULL THEN 'plan_limit'
  WHEN k.theirs THEN 'plan_removed'
  ELSE 'id_taken'
END''';

// What of a coach's plans can't be taken, asked before anything is copied to the
// client for them, and which exercises could be.
const _screenCoachDayPlans =
    '''
WITH
_rel AS (
  SELECT _relation(@coachId, @userId) AS r
),
_sent AS (
  SELECT id, n FROM unnest(@planIds::uuid[]) WITH ORDINALITY t(id, n)
),
$_coachDayPlansTaken
SELECT s.id, $_coachDayPlanRefusal AS refused
FROM _sent s
LEFT JOIN _known k ON k.id = s.id
WHERE s.id NOT IN (SELECT id FROM _taken)
UNION ALL
SELECT id, NULL
FROM exercises
WHERE id = ANY (@exerciseIds::uuid[])
  AND (user_id IS NULL OR user_id IN (@coachId, @userId))
''';

/// What exercises are, as a template names one.
const _exercisesInBrief = '''
SELECT id, name, category, target
FROM exercises
WHERE id = ANY (@ids::uuid[])
  AND (user_id IS NULL OR user_id = @userId)
''';

// A coach's plans for a client, several at once. A plan is written only while the
// coach is a live one, and the client's own removal of it stands. The later change
// stands, as between two devices, and a coach's says where they put it. The answer
// is what stands, and why the others weren't taken. `raced` is a plan another
// request made while this one ran: asked again, it is there to be read.
const _saveCoachDayPlans =
    '''
WITH
_rel AS (
  SELECT _relation(@coachId, @userId) AS r
),
_sent AS (
  SELECT
    (x ->> 'id')::uuid AS id,
    (x ->> 'day')::date AS day,
    (x ->> 'templateId')::uuid AS template_id,
    x -> 'template' AS template,
    (x ->> 'updatedAt')::timestamptz AS at,
    n
  FROM jsonb_array_elements(@plans::jsonb) WITH ORDINALITY t(x, n)
),
$_coachDayPlansTaken,
_saved AS (
  INSERT INTO day_plans AS p (id, user_id, day, template_id, template, updated_at, ahead_at, coach_id, coach_day)
  SELECT
    s.id, @userId, s.day, s.template_id, s.template, least(s.at, now()),
    CASE WHEN s.at > now() THEN s.at END, @coachId, s.day
  FROM _sent s
  WHERE s.id IN (SELECT id FROM _taken)
    AND (SELECT (r).scope = 'coach' AND (r).active FROM _rel)
  ON CONFLICT (id) DO UPDATE
  SET day         = excluded.day,
      template_id = excluded.template_id,
      template    = excluded.template,
      updated_at  = excluded.updated_at,
      ahead_at    = coalesce(excluded.ahead_at, p.ahead_at),
      coach_day   = excluded.coach_day,
      changed_xid = pg_current_xact_id()
  WHERE p.user_id = excluded.user_id
    AND p.coach_id = excluded.coach_id
    AND p.removed_at IS NULL
    AND p.hidden_at IS NULL
    AND excluded.updated_at > p.updated_at
    AND (p.ahead_at IS NULL OR p.ahead_at IS DISTINCT FROM (SELECT s.at FROM _sent s WHERE s.id = excluded.id))
  RETURNING id, day, template_id, template, updated_at, coach_id, coach_day
),
_answers AS (
  SELECT id, day, template_id, template, updated_at, coach_id, coach_day, true AS changed, NULL AS refused
  FROM _saved
  UNION ALL
  SELECT p.id, p.day, p.template_id, p.template, p.updated_at, p.coach_id, p.coach_day, false, NULL
  FROM day_plans p
  JOIN _known k ON k.id = p.id
  WHERE k.theirs
    AND k.stands
    AND NOT EXISTS (SELECT 1 FROM _saved WHERE _saved.id = p.id)
  UNION ALL
  SELECT s.id, NULL, NULL, NULL, NULL, NULL, NULL, false,
    CASE WHEN s.id IN (SELECT id FROM _taken) THEN 'raced' ELSE $_coachDayPlanRefusal END
  FROM _sent s
  LEFT JOIN _known k ON k.id = s.id
  WHERE NOT EXISTS (SELECT 1 FROM _saved WHERE _saved.id = s.id)
    AND NOT coalesce(k.theirs AND k.stands, false)
)
SELECT
  a.*,
  (SELECT coalesce((r).scope = 'coach' AND (r).active, false) FROM _rel) AS allowed,
  (
    SELECT c.id
    FROM connections c
    WHERE c.status = 'active'
      AND (
        (c.initiator_id = @coachId AND c.target_id = @userId AND c.initiator_role = 'COACH')
        OR (c.initiator_id = @userId AND c.target_id = @coachId AND c.target_role = 'COACH')
      )
    ORDER BY c.accepted_at
    LIMIT 1
  ) AS connection_id
FROM _answers a
JOIN _sent s ON s.id = a.id
ORDER BY s.n
''';

// A coach takes back a plan of theirs. One already started or taken away only leaves
// their own view: whether it was is the client's to say, so the answer is the same.
// Answers the plan when the client changed it since and it stands all the same.
const _removeCoachDayPlan = '''
WITH
_rel AS (
  SELECT _relation(@coachId, @userId) AS r
),
_plan AS (
  SELECT id
  FROM day_plans
  WHERE id = @id::uuid
    AND user_id = @userId
    AND coach_id = @coachId
    AND (SELECT (r).active FROM _rel)
    AND _readable_at((SELECT r FROM _rel), created_at, hidden_at)
),
_at AS (
  SELECT least(coalesce(@at::timestamptz, now()), now()) AS at
),
_removed AS (
  UPDATE day_plans p
  SET coach_removed_at = coalesce(p.coach_removed_at, _at.at),
      stood_at    = CASE WHEN p.removed_at IS NULL THEN p.updated_at ELSE p.stood_at END,
      updated_at  = CASE WHEN p.removed_at IS NULL THEN _at.at ELSE p.updated_at END,
      ahead_at    = CASE WHEN p.removed_at IS NULL AND @at::timestamptz > now() THEN @at::timestamptz ELSE p.ahead_at END,
      changed_xid = CASE WHEN p.removed_at IS NULL THEN pg_current_xact_id() ELSE p.changed_xid END,
      removed_at  = coalesce(p.removed_at, _at.at)
  FROM _plan
  CROSS JOIN _at
  WHERE p.id = _plan.id
    AND (
      p.removed_at IS NOT NULL
      OR (_at.at >= p.updated_at AND (p.ahead_at IS NULL OR p.ahead_at IS DISTINCT FROM @at::timestamptz))
    )
  RETURNING p.id
)
SELECT p.id, p.day, p.template_id, p.template, p.updated_at, p.coach_id, p.coach_day
FROM day_plans p
JOIN _plan ON _plan.id = p.id
WHERE NOT EXISTS (SELECT 1 FROM _removed)
''';

// What a coach reads of a client's plans: the plans they made, since this coaching
// began and until they take one back, and the client's others as workouts are read,
// by when they were last written, which starting one isn't. Never a hidden one, and of
// the client's own removals nothing. A plan started as a workout the coach can't read
// reads as it stood before.
const _coachDayPlans =
    '''
WITH
_rel AS (
  SELECT _relation(@coachId, @userId) AS r
),
_visible AS (
  SELECT
    p.*,
    p.coach_id IS NOT DISTINCT FROM @coachId AS theirs,
    w.id AS read_workout_id
  FROM day_plans p
  LEFT JOIN workouts w
    ON w.id = p.workout_id
    AND w.user_id = p.user_id
    AND _readable_at((SELECT r FROM _rel), w.started_at, w.hidden_at)
  WHERE p.user_id = @userId
    AND p.template IS NOT NULL
    AND (SELECT (r).scope FROM _rel) = 'coach'
    AND (@cursor::uuid IS NULL OR p.id > @cursor::uuid)
    AND (@from::text IS NULL OR p.day >= @from::text::date)
    AND (@to::text IS NULL OR p.day <= @to::text::date)
),
_readable AS (
  SELECT
    id, day, template_id, template, theirs, read_workout_id AS workout_id,
    CASE WHEN workout_id IS NULL OR read_workout_id IS NOT NULL THEN updated_at ELSE coalesce(stood_at, updated_at) END AS updated_at,
    CASE WHEN workout_id IS NULL THEN removed_at END AS removed_at,
    CASE WHEN theirs THEN coach_id END AS coach_id,
    CASE WHEN theirs THEN coach_day END AS coach_day
  FROM _visible
  WHERE CASE
    WHEN theirs THEN coach_removed_at IS NULL AND _readable_at((SELECT r FROM _rel), created_at, hidden_at)
    ELSE _readable_at((SELECT r FROM _rel), coalesce(stood_at, updated_at), hidden_at)
      AND (removed_at IS NULL OR workout_id IS NOT NULL)
  END
  ORDER BY id
  LIMIT @limit::int + 1
),
_page AS (
  SELECT *
  FROM (
    SELECT
      r.*,
      sum(octet_length(template::text)) OVER (ORDER BY id ROWS UNBOUNDED PRECEDING)
        - octet_length(template::text) AS before,
      row_number() OVER (ORDER BY id) AS n
    FROM _readable r
  ) sized
  WHERE before < $_dayPlansBudget
    AND n <= @limit::int
)
SELECT
  coalesce((_rel.r).scope <> 'coach', true) AS forbidden,
  (SELECT count(*) FROM _readable) AS candidates,
  p.id, p.day, p.template_id, p.template, p.updated_at, p.removed_at, p.workout_id, p.coach_id, p.coach_day
FROM _rel
LEFT JOIN _page p ON true
ORDER BY p.id
''';
