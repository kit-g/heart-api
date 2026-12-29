import 'package:heart/models/check_ins.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

void main() {
  // Mondays, as of a Wednesday noon
  final startsOn = DateTime(2026, 11, 2);
  final now = DateTime.utc(2026, 12, 30, 12);
  final before = DateTime.utc(2026, 10, 30);

  List<DueCheckIn> latest({
    CheckInCadence every = .week,
    DateTime? askedSince,
    List<({DateTime from, DateTime? to})> pauses = const [],
    List<DueCheckIn> answered = const [],
    DateTime? at,
  }) {
    return latestDue(
      every: every,
      startsOn: startsOn,
      askedSince: askedSince ?? before,
      pauses: pauses,
      answered: answered,
      now: at ?? now,
    );
  }

  List<String> days(List<DueCheckIn> due) => [for (final each in due) PlannedDay.dateOf(each.dueOn).substring(5)];

  test('the latest six dates, newest first, with what arrived for each', () {
    final sentAt = DateTime.utc(2026, 12, 21, 20);
    final due = latest(answered: [(dueOn: DateTime(2026, 12, 21), checkInId: 'a', sentAt: sentAt)]);
    expect(days(due), ['12-28', '12-21', '12-14', '12-07', '11-30', '11-23']);
    expect([for (final each in due) each.checkInId], [null, 'a', null, null, null, null]);
    expect(due[1].sentAt, sentAt);
  });

  test('a month apart is six too, once there have been six', () {
    expect(days(latest(every: .month, at: DateTime.utc(2027, 7, 2, 12))), [
      '07-02',
      '06-02',
      '05-02',
      '04-02',
      '03-02',
      '02-02',
    ]);
  });

  test('a date is here once it has begun anywhere', () {
    expect(days(latest(at: DateTime.utc(2027, 1, 3, 9, 59))).first, '12-28');
    expect(days(latest(at: DateTime.utc(2027, 1, 3, 10))).first, '01-04');
  });

  test('one over everywhere before it was asked for isn\'t missed', () {
    expect(days(latest(askedSince: DateTime.utc(2026, 12, 22, 11, 59))), ['12-28', '12-21']);
    expect(days(latest(askedSince: DateTime.utc(2026, 12, 22, 12))), ['12-28']);
  });

  test('one that fell in a pause isn\'t missed, whether the pause has ended or not', () {
    final closed = (from: DateTime.utc(2026, 12, 13), to: DateTime.utc(2026, 12, 21, 13));
    final open = (from: DateTime.utc(2026, 12, 28, 11), to: null);
    expect(days(latest(pauses: [closed, open])).take(2), ['12-07', '11-30']);
    final late = (from: DateTime.utc(2026, 12, 28, 13), to: null);
    expect(days(latest(pauses: [late])).first, '12-28', reason: 'it was asked for most of the day');
  });

  test('one answered early waits for its date', () {
    final answered = [
      (dueOn: DateTime(2027, 1, 4), checkInId: 'a', sentAt: now),
      for (var year = 2900; year < 2906; year++) (dueOn: DateTime(year), checkInId: '$year', sentAt: now),
    ];
    expect(days(latest(answered: answered)).first, '12-28');
    expect(latest(answered: answered, at: DateTime.utc(2027, 1, 4)).first.checkInId, 'a');
  });

  test('one that was answered is there all the same, off the dates too', () {
    final answered = [
      for (final day in [14, 9]) (dueOn: DateTime(2026, 12, day), checkInId: '$day', sentAt: now),
    ];
    final due = latest(
      askedSince: DateTime.utc(2026, 12, 25),
      pauses: [(from: DateTime.utc(2026, 12, 13), to: DateTime.utc(2026, 12, 15))],
      answered: answered,
    );
    expect([for (final each in due) (each.dueOn.day, each.checkInId)], [(28, null), (14, '14'), (9, '9')]);
  });

  group('a client is reminded', () {
    const tokyo = Duration(hours: 9);

    DateTime? on(int day, {List<DueCheckIn> answered = const [], DateTime? askedSince, Duration zone = Duration.zero}) {
      final asked = askedSince ?? before;
      return toRemindOf(
        latest(at: DateTime.utc(2027, 1, 6, 12), answered: answered, askedSince: asked),
        today: DateTime.utc(2027, 1, day),
        askedSince: asked,
        utcOffset: zone,
      );
    }

    test('on the day and two days after, unless they sent it', () {
      expect([for (var day = 3; day <= 8; day++) on(day)?.day], [null, 4, null, 4, null, null]);
      final sent = [(dueOn: DateTime(2027, 1, 4), checkInId: 'a', sentAt: now)];
      expect([on(4, answered: sent), on(6, answered: sent)], [null, null]);
    });

    test('of no day that had ended for them when the coach asked', () {
      // Monday ends in Tokyo at 15:00 UTC
      expect(on(6, askedSince: DateTime.utc(2027, 1, 4, 14, 59), zone: tokyo)?.day, 4);
      expect(on(6, askedSince: DateTime.utc(2027, 1, 4, 15), zone: tokyo), isNull);
      expect(on(6, askedSince: DateTime.utc(2027, 1, 4, 15))?.day, 4, reason: 'in London it is still Monday');
    });
  });
}
