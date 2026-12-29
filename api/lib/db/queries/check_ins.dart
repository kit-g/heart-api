part of '../db.dart';

/// Standing check-ins on one connection: nineteen years of one a week.
const _maxCheckIns = 1000;

/// What a page's content adds up to at most, in bytes, well under what one Lambda
/// response can carry.
const _checkInsBudget = 3 * 1024 * 1024;

/// Whether `@at`, now without one, is a change row [row] hasn't seen from a clock
/// running ahead: sent again, it would be given a later time on every try
/// ([_unseenEntryChange]).
String _unseenBy(String row) => '($row.ahead_at IS NULL OR $row.ahead_at IS DISTINCT FROM @at::timestamptz)';

/// `@at` as a row keeps it: the device's time, held to the server's.
const _heldAt = 'least(coalesce(@at::timestamptz, now()), now())';

/// `@at` when it came from a clock running ahead.
const _aheadAt = 'CASE WHEN @at::timestamptz > now() THEN @at::timestamptz END';

/// The connection `@connectionId`, when `@userId` is on it with a coach's or a
/// student's role: who the other is, and whether anything can be written on it. One a
/// block stands on is as an ended one, from either side.
const _checkInConnection = '''
_connection AS (
  SELECT
    c.id,
    c.accepted_at,
    CASE WHEN c.initiator_id = @userId THEN c.initiator_role ELSE c.target_role END AS role,
    CASE WHEN c.initiator_id = @userId THEN c.target_id ELSE c.initiator_id END AS other_id,
    c.status = 'active' AND NOT _blocked_between(c.initiator_id, c.target_id) AS active,
    c.status IN ('active', 'paused') AND NOT _blocked_between(c.initiator_id, c.target_id) AS live
  FROM connections c
  WHERE c.id = @connectionId::uuid
    AND @userId IN (c.initiator_id, c.target_id)
)''';

/// What [latestDue] needs beside the schedule `s` itself, on its connection `c`.
const _checkInDates = '''
(
    SELECT coalesce(
      jsonb_agg(jsonb_build_object('dueOn', a.due_on, 'checkInId', a.id, 'sentAt', a.sent_at)),
      '[]'
    )
    FROM (
      SELECT DISTINCT ON (i.due_on) i.due_on, i.id, i.sent_at
      FROM check_ins i
      WHERE i.connection_id = s.connection_id
        AND i.removed_at IS NULL
        AND i.due_on <= (now() AT TIME ZONE 'UTC' + INTERVAL '14 hours')::date
        AND i.received_at >= c.accepted_at
      ORDER BY i.due_on DESC, i.sent_at, i.id
      LIMIT 6
    ) a
  ) AS answered,
  (
    SELECT coalesce(jsonb_agg(jsonb_build_object('from', m.at, 'to', m.next_at)), '[]')
    FROM (
      SELECT e.status, e.at, lead(e.at) OVER (ORDER BY e.at, e.id) AS next_at
      FROM connection_events e
      WHERE e.connection_id = s.connection_id
    ) m
    WHERE m.status = 'paused'
  ) AS pauses''';

// Every standing schedule of the coaching the caller is in now: one set before the
// connection was last accepted went with the coaching that ended. The dates themselves
// are counted in Dart, by the rule the app counts them by; what it needs is here: what
// arrived for the latest ones, the first where there are two, and when the connection
// was paused. One answered ahead of its date waits for it. `@connectionId` narrows it to
// one. Only the client is told whether they are reminded.
const _checkInSchedules =
    '''
SELECT
  s.connection_id, s.every, s.starts_on, s.content, s.updated_at, s.asked_since,
  $_checkInDates,
  CASE
    WHEN 'STUDENT' = CASE WHEN c.initiator_id = @userId THEN c.initiator_role ELSE c.target_role END
      THEN coalesce(s.reminders AND s.reminders_at >= c.accepted_at, false)
  END AS reminders
FROM connections c
JOIN check_in_schedules s ON s.connection_id = c.id
WHERE @userId IN (c.initiator_id, c.target_id)
  AND (@connectionId::uuid IS NULL OR c.id = @connectionId::uuid)
  AND c.status IN ('active', 'paused')
  AND NOT _blocked_between(c.initiator_id, c.target_id)
  AND s.removed_at IS NULL
  AND s.received_at >= c.accepted_at
ORDER BY s.connection_id
''';

/// Whether what a coach sent takes the place of the schedule `s`: it is later, or `s`
/// is left from a coaching that ended.
final _scheduleSaveWins =
    '''
(
  s.received_at < (SELECT accepted_at FROM _connection)
  OR (excluded.updated_at > s.updated_at AND ${_unseenBy('s')})
)''';

/// Whether it also moves the dates, or starts the schedule again: what came due before
/// then wasn't asked for by this one.
final _scheduleDatesMove =
    '''
(
  $_scheduleSaveWins
  AND (
    s.removed_at IS NOT NULL
    OR s.received_at < (SELECT accepted_at FROM _connection)
    OR (s.every, s.starts_on) IS DISTINCT FROM (excluded.every, excluded.starts_on)
  )
)''';

// Two of a coach's devices are settled as two of anyone's are: the later change
// stands. A change made before the connection was last accepted asks for nothing from
// before that. No row is a connection that isn't the caller's, and one without a schedule
// is a caller who can't set one.
final _saveCheckInSchedule =
    '''
WITH
$_checkInConnection,
_saved AS (
  INSERT INTO check_in_schedules AS s (connection_id, every, starts_on, content, asked_since, updated_at, ahead_at)
  SELECT id, @every, @startsOn::text::date, @content::text, greatest($_heldAt, accepted_at), $_heldAt, $_aheadAt
  FROM _connection
  WHERE active
    AND role = 'COACH'
  ON CONFLICT (connection_id) DO UPDATE
  SET every       = CASE WHEN $_scheduleSaveWins THEN excluded.every ELSE s.every END,
      starts_on   = CASE WHEN $_scheduleSaveWins THEN excluded.starts_on ELSE s.starts_on END,
      content     = CASE WHEN $_scheduleSaveWins THEN excluded.content ELSE s.content END,
      asked_since = CASE WHEN $_scheduleDatesMove THEN excluded.asked_since ELSE s.asked_since END,
      removed_at  = CASE WHEN $_scheduleSaveWins THEN NULL ELSE s.removed_at END,
      updated_at  = CASE WHEN $_scheduleSaveWins THEN excluded.updated_at ELSE s.updated_at END,
      ahead_at    = CASE WHEN $_scheduleSaveWins THEN coalesce(excluded.ahead_at, s.ahead_at) ELSE s.ahead_at END,
      received_at = CASE WHEN $_scheduleSaveWins THEN now() ELSE s.received_at END
  RETURNING connection_id, every, starts_on, content, updated_at, removed_at, xmax = 0 AS created
)
SELECT s.connection_id IS NULL AS forbidden, s.*
FROM _connection
LEFT JOIN _saved s ON true
''';

// Stopping one while the coaching is paused is allowed, since it asks nothing of
// anyone, and so is stopping one there isn't. Answers the schedule when it stands all
// the same, changed after this.
final _removeCheckInSchedule =
    '''
WITH
$_checkInConnection,
_removed AS (
  UPDATE check_in_schedules s
  SET content    = NULL,
      removed_at = $_heldAt,
      updated_at = $_heldAt,
      ahead_at   = coalesce($_aheadAt, s.ahead_at)
  FROM _connection c
  WHERE s.connection_id = c.id
    AND c.role = 'COACH'
    AND $_heldAt >= s.updated_at
    AND ${_unseenBy('s')}
  RETURNING s.connection_id
)
SELECT c.role <> 'COACH' AS forbidden, s.connection_id, s.every, s.starts_on, s.content, s.updated_at
FROM _connection c
LEFT JOIN check_in_schedules s
  ON s.connection_id = c.id
  AND c.live
  AND c.role = 'COACH'
  AND s.removed_at IS NULL
  AND s.received_at >= c.accepted_at
  AND NOT EXISTS (SELECT 1 FROM _removed)
''';

/// Whether what a client sent takes the place of the check-in `e`: it is later, or `e`
/// went to a coaching that ended and is now sent, unchanged or not, to the one after.
final _checkInSaveWins =
    '''
(
  (excluded.updated_at > e.updated_at AND ${_unseenBy('e')})
  OR (
    e.removed_at IS NULL
    AND e.received_at < (SELECT accepted_at FROM _connection)
    AND excluded.updated_at >= e.updated_at
  )
)''';

// As an entry is saved (_saveSealedEntry), on a connection the caller can send on. A
// correction keeps when it was first sent, so a check-in sent on time stays so; one
// sent again after being taken back was sent then. It has arrived when the coach didn't
// have it: `o` is the row as it was before this.
final _saveCheckIn =
    '''
WITH
$_checkInConnection,
_saved AS (
  INSERT INTO check_ins AS e (id, connection_id, client_id, due_on, content, sent_at, updated_at, ahead_at)
  SELECT @id::uuid, id, @userId, @dueOn::text::date, @content::text, $_heldAt, $_heldAt, $_aheadAt
  FROM _connection
  WHERE active
    AND role = 'STUDENT'
    AND (
      EXISTS (
        SELECT 1
        FROM check_ins e
        WHERE e.id = @id::uuid
          AND (e.removed_at IS NULL OR e.updated_at >= $_heldAt OR NOT ${_unseenBy('e')})
      )
      OR (
        SELECT count(*)
        FROM check_ins
        WHERE connection_id = @connectionId::uuid
          AND removed_at IS NULL
      ) < $_maxCheckIns
    )
  ON CONFLICT (id) DO UPDATE
  SET due_on      = CASE WHEN $_checkInSaveWins THEN excluded.due_on ELSE e.due_on END,
      content     = CASE WHEN $_checkInSaveWins THEN excluded.content ELSE e.content END,
      sent_at     = CASE WHEN $_checkInSaveWins AND e.removed_at IS NOT NULL THEN excluded.sent_at ELSE e.sent_at END,
      removed_at  = CASE WHEN $_checkInSaveWins THEN NULL ELSE e.removed_at END,
      updated_at  = CASE WHEN $_checkInSaveWins THEN excluded.updated_at ELSE e.updated_at END,
      ahead_at    = CASE WHEN $_checkInSaveWins THEN coalesce(excluded.ahead_at, e.ahead_at) ELSE e.ahead_at END,
      received_at = CASE WHEN $_checkInSaveWins THEN now() ELSE e.received_at END,
      changed_xid = pg_current_xact_id()
  WHERE e.client_id = excluded.client_id
    AND e.connection_id = excluded.connection_id
  RETURNING id, connection_id, client_id, due_on, content, sent_at, updated_at, removed_at, received_at, xmax = 0 AS created
)
SELECT
  NOT (c.active AND c.role = 'STUDENT') AS forbidden,
  c.other_id AS coach_id,
  EXISTS (
    SELECT 1
    FROM check_ins
    WHERE id = @id::uuid
      AND (client_id <> @userId OR connection_id <> @connectionId::uuid)
  ) AS taken,
  s.received_at >= c.accepted_at
    AND (s.created OR o.removed_at IS NOT NULL OR o.received_at < c.accepted_at) AS arrived,
  s.*
FROM _connection c
LEFT JOIN _saved s ON true
LEFT JOIN check_ins o ON o.id = s.id
''';

final _checkInRemovalWins = '($_heldAt >= e.updated_at AND ${_unseenBy('e')})';

// Whoever sent it, whatever became of the connection since. A removal that loses
// stamps the row, so the feed hands the winner to the device that lost. Answers the
// check-in when it stands all the same.
final _removeCheckIn =
    '''
WITH
_removed AS (
  UPDATE check_ins e
  SET due_on      = CASE WHEN $_checkInRemovalWins THEN NULL ELSE e.due_on END,
      content     = CASE WHEN $_checkInRemovalWins THEN NULL ELSE e.content END,
      removed_at  = CASE WHEN $_checkInRemovalWins THEN $_heldAt ELSE e.removed_at END,
      updated_at  = CASE WHEN $_checkInRemovalWins THEN $_heldAt ELSE e.updated_at END,
      ahead_at    = CASE WHEN $_checkInRemovalWins THEN coalesce($_aheadAt, e.ahead_at) ELSE e.ahead_at END,
      changed_xid = pg_current_xact_id()
  WHERE e.id = @id::uuid
    AND e.client_id = @userId
  RETURNING id, connection_id, client_id, due_on, content, sent_at, updated_at, removed_at
)
SELECT *
FROM _removed
WHERE removed_at IS NULL
''';

// The entries' feed (_sealedEntryChanges), over one connection. A client reads what
// they sent for as long as it exists. A coach reads what arrived since the connection
// was last accepted, while it is live: what was sent to an earlier coaching ended with
// it. That one was taken back is told whenever it was sent: a device that was offline
// through the ending still holds it. The first row says what the caller can't do, or
// that the cursor is stale.
const _checkInChanges =
    '''
WITH
$_checkInConnection,
_check AS (
  SELECT @sinceXid::text IS NOT NULL
         AND @sinceXid::text::xid8 >= pg_snapshot_xmax(pg_current_snapshot()) AS stale
),
_candidates AS (
  SELECT e.*, coalesce(octet_length(e.content), 0) AS size
  FROM _connection c
  JOIN check_ins e ON e.connection_id = c.id
  WHERE (
    e.client_id = @userId
    OR (c.live AND c.role = 'COACH' AND (e.received_at >= c.accepted_at OR e.removed_at IS NOT NULL))
  )
    AND e.changed_xid < pg_snapshot_xmin(pg_current_snapshot())
    AND (@sinceXid::text IS NULL OR (e.changed_xid, e.id) > (@sinceXid::text::xid8, @sinceId::uuid))
  ORDER BY e.changed_xid, e.id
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
  NOT (
    c.role = 'STUDENT'
    OR (c.role = 'COACH' AND c.live)
    OR EXISTS (SELECT 1 FROM check_ins WHERE connection_id = c.id AND client_id = @userId)
  ) AS forbidden,
  k.stale,
  (SELECT count(*) FROM _candidates) AS candidates,
  p.id, p.connection_id, p.client_id, p.due_on, p.content, p.sent_at, p.updated_at, p.removed_at,
  p.changed_xid::text AS xid
FROM _connection c
CROSS JOIN _check k
LEFT JOIN _page p ON NOT k.stale
ORDER BY p.changed_xid, p.id
''';

// The client's to say, on a schedule that stands: a later one on the same coaching keeps
// it, and a coaching started again doesn't. Of two devices the later word stands, and one
// said during an earlier coaching says nothing of this one.
const _setCheckInReminders =
    '''
WITH
$_checkInConnection,
_set AS (
  UPDATE check_in_schedules s
  SET reminders    = @on::boolean,
      reminders_at = $_heldAt
  FROM _connection c
  WHERE s.connection_id = c.id
    AND c.live
    AND c.role = 'STUDENT'
    AND (s.reminders_at IS NULL OR s.reminders_at < c.accepted_at OR $_heldAt >= s.reminders_at)
  RETURNING s.connection_id
)
SELECT
  c.role <> 'STUDENT' AS forbidden,
  (SELECT count(*) FROM _set) AS changed
FROM _connection c
''';

// Every schedule whose client wants reminding, may still be today, and whose clock says
// so. The device they last used that said its offset decides, as for a digest; someone
// whose devices never did isn't reminded, since it could be the middle of their night.
const _remindableCheckIns =
    '''
SELECT
  s.connection_id, s.every, s.starts_on, s.asked_since,
  p.client_id, p.coach_id, z.local::date AS today, z.utc_offset_minutes,
  $_checkInDates
FROM check_in_schedules s
JOIN connections c ON c.id = s.connection_id
CROSS JOIN LATERAL (
  SELECT
    CASE WHEN c.initiator_role = 'STUDENT' THEN c.initiator_id ELSE c.target_id END AS client_id,
    CASE WHEN c.initiator_role = 'STUDENT' THEN c.target_id ELSE c.initiator_id END AS coach_id
) p
CROSS JOIN LATERAL (
  SELECT t.utc_offset_minutes, now() AT TIME ZONE 'UTC' + make_interval(mins => t.utc_offset_minutes) AS local
  FROM device_tokens t
  WHERE t.profile_id = p.client_id
    AND t.utc_offset_minutes IS NOT NULL
  ORDER BY t.last_seen_at DESC
  LIMIT 1
) z
WHERE s.reminders
  AND s.reminders_at >= c.accepted_at
  AND s.received_at >= c.accepted_at
  AND s.removed_at IS NULL
  AND c.status = 'active'
  AND NOT _blocked_between(c.initiator_id, c.target_id)
  AND extract(hour FROM z.local) >= @fromHour::int
  AND extract(hour FROM z.local) < @toHour::int
  AND (s.reminded_on IS NULL OR s.reminded_on < z.local::date)
''';

// Marked before anything is sent, so two runs at once send one between them, and a send
// that fails waits for the next day there is something to say. What the dates were
// counted from can have changed since it was read, so what would make a reminder wrong is
// asked again: the client said no, the coaching paused or ended, or it was sent.
const _claimCheckInReminders = '''
UPDATE check_in_schedules s
SET reminded_on = d.day
FROM unnest(@connectionIds::uuid[], @days::text[]::date[], @dueOn::text[]::date[]) d(connection_id, day, due_on)
JOIN connections c ON c.id = d.connection_id
WHERE s.connection_id = d.connection_id
  AND s.reminders
  AND s.reminders_at >= c.accepted_at
  AND s.received_at >= c.accepted_at
  AND s.removed_at IS NULL
  AND c.status = 'active'
  AND NOT _blocked_between(c.initiator_id, c.target_id)
  AND NOT EXISTS (
    SELECT 1
    FROM check_ins i
    WHERE i.connection_id = d.connection_id
      AND i.due_on = d.due_on
      AND i.removed_at IS NULL
      AND i.received_at >= c.accepted_at
  )
  AND (s.reminded_on IS NULL OR s.reminded_on < d.day)
RETURNING s.connection_id
''';
