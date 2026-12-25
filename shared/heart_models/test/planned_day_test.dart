import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

const _id = '019def00-0000-7000-8000-000000000001';

Map<String, dynamic> _plan({Map<String, dynamic> more = const {}}) {
  return {
    'id': _id,
    'day': '2026-12-31',
    'templateId': '019def00-0000-7000-8000-000000000002',
    'template': {
      'id': '019def00-0000-7000-8000-000000000002',
      'name': 'Push',
      'order': 0,
      'exercises': <Object>[],
      ...more,
    },
    'updatedAt': '2026-12-24T18:00:00.000Z',
  };
}

void main() {
  group('PlannedDay (heart-api#546)', () {
    test('round-trips, and keeps what a newer build wrote in the template', () {
      final json = _plan(more: {'fromTheFuture': true});
      final plan = PlannedDay.fromJson(json);
      expect(plan.template.name, 'Push');
      expect(plan.toMap(), json);
    });

    test('a day is its date, whatever zone or hour it came with', () {
      for (final day in [DateTime(2026, 12, 31, 23, 59), DateTime.utc(2026, 12, 31, 23, 59)]) {
        final plan = PlannedDay(
          id: _id,
          day: day,
          updatedAt: DateTime.utc(2026, 12, 24),
          template: Template.empty(id: _id, order: 0),
        );
        expect(plan.toMap()['day'], '2026-12-31');
        expect(plan.day, DateTime(2026, 12, 31));
      }
      expect(PlannedDay.dateOf(DateTime(987, 1, 2)), '0987-01-02');
    });

    test('a page sets aside a plan it can\'t read and keeps every removal', () {
      final broken = {..._plan(), 'day': 'someday'};
      final page = PlannedDayChanges.fromJson({
        'plans': [_plan(), broken],
        'deleted': [
          {'id': 'a', 'deletedAt': '2026-12-24T18:00:00.000Z'},
          {'id': 'b', 'deletedAt': 'whenever'},
        ],
        'cursor': 'c',
        'hasMore': true,
      });
      expect(page.plans.single.id, _id);
      expect(page.unread, [broken]);
      expect([for (final gone in page.deleted) gone.id], ['a', 'b']);
      expect((page.cursor, page.hasMore), ('c', true));
      expect(page.toMap()['plans'], [_plan(), broken]);
    });

    test('a coach\'s plan says whose it is and where they put it (heart-api#565)', () {
      final json = {
        ..._plan(),
        'coachId': 'dana',
        'coachName': 'Dana',
        'coachDay': '2026-12-30',
        'hiddenAt': '2026-12-25T08:00:00.000Z',
        'workoutId': '019def00-0000-7000-8000-000000000003',
        'removedAt': '2026-12-26T08:00:00.000Z',
      };
      final plan = PlannedDay.fromJson(json);
      expect(plan.isFromCoach, isTrue);
      expect(plan.coachDay, DateTime(2026, 12, 30));
      expect(plan.toMap(), json);
      expect(PlannedDay.fromJson(_plan()).isFromCoach, isFalse);
    });

    test('what a coach sent comes back as it stands, or with why not', () {
      final json = {
        'plans': [_plan()],
        'refused': [
          {'id': 'b', 'reason': 'plan_removed'},
        ],
      };
      final saved = PlannedDaysSaved.fromJson(json);
      expect((saved.plans.single.id, saved.refused.single.reason), (_id, 'plan_removed'));
      expect(saved.toMap(), json);
      final page = {
        'plans': [_plan()],
        'cursor': _id,
      };
      expect(ClientPlannedDays.fromJson(page).toMap(), page);
    });

    test('an empty page has no cursor', () {
      final page = PlannedDayChanges.fromJson(const {'plans': <Object>[], 'deleted': <Object>[], 'hasMore': false});
      expect(page.toMap(), {'plans': <Object>[], 'deleted': <Object>[], 'hasMore': false});
    });
  });
}
