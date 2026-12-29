import 'package:heart_models/heart_models.dart';

import 'changes.dart';

/// What a coach asks a client for on a schedule, and what the client sends
/// (heart-api#564). Nothing here opens either, or knows what they hold.
abstract interface class CheckInService {
  /// Every schedule that stands on a live connection of [userId]'s, set or given, with
  /// what became of its latest dates.
  Future<CheckInSchedules> getCheckInSchedules(String userId);

  /// Stores [schedule] as [coachId]'s, unless a later change to it already stands.
  /// Returns the one that stands and whether it is new; null when a later stop does.
  Future<(CheckInSchedule?, bool created)> saveCheckInSchedule({
    required String coachId,
    required CheckInSchedule schedule,
  });

  /// Stops the schedule as of [at], now without one, unless it was changed since: then
  /// it stands, and is returned.
  Future<CheckInSchedule?> removeCheckInSchedule({
    required String coachId,
    required String connectionId,
    DateTime? at,
  });

  /// Stores [checkIn], unless a later change to it already stands. [checkIn] is the one
  /// that stands, null when a later removal does, and [coachId] who it is for. [arrived]
  /// is one the coach didn't have: new, or sent again after it was taken back or after
  /// their coaching started again.
  Future<({CheckIn? checkIn, bool created, bool arrived, String coachId})> saveCheckIn(CheckIn checkIn);

  /// Takes a check-in of [clientId]'s back as of [at], now without one, unless it was
  /// changed since: then it stands, and is returned.
  Future<CheckIn?> removeCheckIn({required String clientId, required String checkInId, DateTime? at});

  /// Whether [clientId] is reminded of what their coach asks on a connection, as of [at],
  /// now without one, unless a later word stands. Returns the schedule as they read it.
  Future<CheckInSchedule> setCheckInReminders({
    required String clientId,
    required String connectionId,
    required bool on,
    DateTime? at,
  });

  /// Everyone to remind now: clients who want it, whose own clock is between [fromHour]
  /// and [toHour], with a date to be reminded of today ([toRemindOf]).
  Future<List<CheckInReminder>> dueCheckInReminders({required int fromHour, required int toHour});

  /// Those of [due] that are the caller's to send: each is given out once, however many
  /// ask at a time, and not when it has stopped being due.
  Future<List<CheckInReminder>> claimCheckInReminders(List<CheckInReminder> due);

  /// What [userId] sent on a connection, or was sent as its coach, changed since a
  /// cursor, and what was taken back; with none, from the beginning.
  Future<CheckInChanges> getCheckIns({
    required String userId,
    required String connectionId,
    ChangeCursor? since,
    int limit = 100,
  });
}

/// A client to remind of [dueOn] on their [today].
typedef CheckInReminder = ({
  String clientId,
  String coachId,
  String connectionId,
  DateTime dueOn,
  DateTime today,
});

/// How many due dates a schedule answers for.
const _dueShown = 6;

/// Far enough back to find [_dueShown] dates a month apart, and one more.
const _dueWindow = Duration(days: 220);

/// The latest due dates of a schedule, newest first, at most [_dueShown].
///
/// A date has come once it has begun anywhere on earth, since the client's zone isn't
/// known. One that has nothing sent for it is left out when it was over everywhere
/// before the coach asked for it ([askedSince]), or when a pause stood at its noon. One
/// that was answered is there whatever the schedule was then, once it has come.
List<DueCheckIn> latestDue({
  required CheckInCadence every,
  required DateTime startsOn,
  required DateTime askedSince,
  required List<({DateTime from, DateTime? to})> pauses,
  required List<DueCheckIn> answered,
  required DateTime now,
}) {
  DateTime day(DateTime date) => DateTime.utc(date.year, date.month, date.day);
  bool counts(DateTime due) {
    // the last zone to leave a day is twelve hours behind
    final over = day(due).add(const Duration(hours: 36));
    final noon = day(due).add(const Duration(hours: 12));
    return over.isAfter(askedSince) &&
        !pauses.any((pause) => !pause.from.isAfter(noon) && (pause.to?.isAfter(noon) ?? true));
  }

  // and the first to reach one fourteen ahead
  final latest = now.toUtc().add(const Duration(hours: 14));
  final sent = {
    for (final each in answered)
      if (!day(each.dueOn).isAfter(latest)) day(each.dueOn): each,
  };
  final dates = {
    ...sent.keys,
    for (final due in every.dueDates(startsOn: startsOn, from: latest.subtract(_dueWindow), to: latest))
      if (counts(due)) day(due),
  }.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final date in dates.take(_dueShown))
      sent[date] ?? (dueOn: DateTime(date.year, date.month, date.day), checkInId: null, sentAt: null),
  ];
}

/// The date of [due] to remind a client of when it is [today] with them, if any: one due
/// today, or two days ago, with nothing sent for it. So there are two reminders of one at
/// most. One that had ended for them, by [utcOffset], when the coach asked ([askedSince])
/// is still in [due], which goes by no zone.
DateTime? toRemindOf(
  List<DueCheckIn> due, {
  required DateTime today,
  required DateTime askedSince,
  required Duration utcOffset,
}) {
  final days = [
    for (final ago in const [0, 2]) DateTime(today.year, today.month, today.day - ago),
  ];
  for (final (:dueOn, :checkInId, sentAt: _) in due) {
    final ended = DateTime.utc(dueOn.year, dueOn.month, dueOn.day + 1).subtract(utcOffset);
    if (checkInId == null && days.contains(dueOn) && ended.isAfter(askedSince)) return dueOn;
  }
  return null;
}
