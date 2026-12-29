import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

const _checkIn = {
  'id': '019def00-0000-7000-8000-000000000001',
  'connectionId': '019def00-0000-7000-8000-000000000002',
  'clientId': 'client',
  'dueOn': '2027-01-04',
  'content': 'e1.key.sealed',
  'sentAt': '2027-01-04T18:00:00.000Z',
  'updatedAt': '2027-01-04T19:00:00.000Z',
};

const _schedule = {
  'connectionId': '019def00-0000-7000-8000-000000000002',
  'every': 'two_weeks',
  'startsOn': '2027-01-04',
  'content': 'e1.key.sealed',
  'updatedAt': '2026-12-29T18:00:00.000Z',
  'due': [
    {'dueOn': '2027-01-18'},
    {
      'dueOn': '2027-01-04',
      'checkInId': '019def00-0000-7000-8000-000000000001',
      'sentAt': '2027-01-04T18:00:00.000Z',
    },
  ],
};

List<String> _dates(CheckInCadence every, String startsOn, String from, String to) {
  return [
    for (final day in every.dueDates(
      startsOn: DateTime.parse(startsOn),
      from: DateTime.parse(from),
      to: DateTime.parse(to),
    ))
      day.toIso8601String().substring(0, 10),
  ];
}

void main() {
  group('CheckInCadence.dueDates (heart-api#564)', () {
    test('weeks count from the first date, wherever the window opens', () {
      expect(_dates(.week, '2027-01-04', '2026-01-01', '2027-01-20'), ['2027-01-04', '2027-01-11', '2027-01-18']);
      expect(_dates(.twoWeeks, '2027-01-04', '2027-01-05', '2027-02-01'), ['2027-01-18', '2027-02-01']);
      expect(_dates(.twoWeeks, '2027-01-04', '2027-01-18', '2027-01-18'), ['2027-01-18']);
    });

    test('a change of the clocks moves no date', () {
      expect(_dates(.week, '2027-03-07', '2027-03-01', '2027-03-28'), [
        '2027-03-07',
        '2027-03-14',
        '2027-03-21',
        '2027-03-28',
      ]);
    });

    test('twice a month is the 1st and the 15th, from the first of them on', () {
      expect(_dates(.halfMonth, '2026-12-10', '2026-12-01', '2027-01-31'), ['2026-12-15', '2027-01-01', '2027-01-15']);
    });

    test('a month too short for the day ends on its last, and the next goes back to it', () {
      expect(_dates(.month, '2027-01-31', '2027-01-01', '2027-04-30'), [
        '2027-01-31',
        '2027-02-28',
        '2027-03-31',
        '2027-04-30',
      ]);
      expect(_dates(.month, '2027-10-30', '2028-02-01', '2028-02-29'), ['2028-02-29']);
    });

    test('nothing before the first date, or in a window that ends before it opens', () {
      expect(_dates(.week, '2027-01-04', '2026-01-01', '2027-01-03'), isEmpty);
      expect(_dates(.month, '2027-01-04', '2027-06-01', '2027-05-01'), isEmpty);
    });

    test('a window far from the first date is reached', () {
      expect(_dates(.week, '2000-01-03', '2027-01-01', '2027-01-10'), ['2027-01-04']);
    });
  });

  group('CheckInSchedule', () {
    test('round-trips, content untouched', () {
      expect(CheckInSchedule.fromJson(_schedule).toMap(), _schedule);
      final clients = {..._schedule, 'reminders': true};
      expect(CheckInSchedule.fromJson(clients).toMap(), clients);
    });

    test('one with a cadence this build doesn\'t know is set aside', () {
      final newer = {..._schedule, 'every': 'full_moon'};
      final read = CheckInSchedules.fromJson({
        'schedules': [_schedule, newer],
      });
      expect(read.schedules.single.every, CheckInCadence.twoWeeks);
      expect(read.unread, [newer]);
      expect(read.toMap()['schedules'], [_schedule, newer]);
    });
  });

  group('CheckIn', () {
    test('round-trips, with a due date and without', () {
      expect(CheckIn.fromJson(_checkIn).toMap(), _checkIn);
      final unasked = {..._checkIn}..remove('dueOn');
      expect(CheckIn.fromJson(unasked).toMap(), unasked);
    });

    test('a page sets aside a check-in it can\'t read and keeps every removal', () {
      final broken = {..._checkIn, 'updatedAt': 'someday'};
      final page = CheckInChanges.fromJson({
        'checkIns': [_checkIn, broken],
        'deleted': [
          {'id': 'a', 'deletedAt': '2026-12-29T18:00:00.000Z'},
          {'id': 'b', 'deletedAt': 'whenever'},
        ],
        'cursor': 'c',
        'hasMore': true,
      });
      expect(page.checkIns.single.toMap(), _checkIn);
      expect(page.unread, [broken]);
      expect([for (final gone in page.deleted) gone.id], ['a', 'b']);
      expect((page.cursor, page.hasMore), ('c', true));
    });
  });
}
