import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:relic_core/relic_core.dart';
import 'package:test/test.dart';

import '../helpers/request.dart';

const _meId = 'u1';
// fixed v7 uuids — the only reference shape the input accepts since the id cutover
const _bench = '0198c1a2-b3c4-7d5e-8f60-718293a4b501';
const _squat = '0198c1a2-b3c4-7d5e-8f60-718293a4b502';
const _rowA = '0198c1a2-b3c4-7d5e-8f60-718293a4b503';
const _rowB = '0198c1a2-b3c4-7d5e-8f60-718293a4b504';
const _pushDay = '0198c1a2-b3c4-7d5e-8f60-718293a4b505';

/// The input layer reads `req.userId`, which the auth middleware normally sets.
Request req({Map<String, dynamic> body = const {}, Map<String, String> query = const {}}) {
  return jsonRequest(body: body, query: query)..user = User(id: _meId);
}

void main() {
  group('TemplateCreateIn', () {
    test('parses a full body onto the SQL params', () async {
      final input = await TemplateCreateIn.fromRequest(
        req(
          body: {
            'name': 'Push day',
            'order': 2,
            'folderId': 'f-1',
            'exercises': [
              {
                'exercise': _bench,
                'order': 0,
                'sets': [
                  {'weight': 60, 'reps': 5},
                ],
              },
            ],
          },
        ),
      );

      expect(input.request.userId, _meId);
      expect(input.request.name, 'Push day');
      expect(input.request.order, 2);
      expect(input.request.folderId, 'f-1');
      expect(input.request.exercises.single.exerciseId, _bench);
      expect(input.request.exercises.single.sets.single.weight, 60);
    });

    test('accepts the full exercise object the app holds, not just a bare id', () async {
      final input = await TemplateCreateIn.fromRequest(
        req(
          body: {
            'exercises': [
              {
                'exercise': {'id': _squat, 'name': 'Squat', 'category': 'Barbell'},
              },
            ],
          },
        ),
      );

      expect(input.request.exercises.single.exerciseId, _squat);
    });

    test('falls back to array position when an exercise omits its order', () async {
      final input = await TemplateCreateIn.fromRequest(
        req(
          body: {
            'exercises': [
              {'exercise': _rowA},
              {'exercise': _rowB},
            ],
          },
        ),
      );

      expect(input.request.exercises.map((e) => e.order), [0, 1]);
    });

    test('an empty template is legal — the user is still building it', () async {
      final input = await TemplateCreateIn.fromRequest(req(body: {'name': 'Draft'}));

      expect(input.request.exercises, isEmpty);
      expect(input.request.order, 0);
    });

    test('a blank name is treated as unnamed rather than rejected', () async {
      final input = await TemplateCreateIn.fromRequest(req(body: {'name': '   '}));
      expect(input.request.name, isNull);
    });

    // The app's WorkoutExercise.toMap() writes `exercise` null-aware off its
    // first set, so an exercise the user emptied in the editor arrives with no
    // `exercise` key at all. Rejecting that would fail the whole save.
    test('drops an exercise the user emptied rather than failing the save', () async {
      final input = await TemplateCreateIn.fromRequest(
        req(
          body: {
            'exercises': [
              {'exercise': _bench, 'order': 0},
              {'id': 'we-2', 'start': '2026-08-02T10:00:00.000Z', 'sets': []},
            ],
          },
        ),
      );

      expect(input.request.exercises.map((e) => e.exerciseId), [_bench]);
    });

    // Previously an exercise with sets but no resolvable reference was silently
    // dropped too — the user saved five exercises and got four back.
    test('rejects an exercise that has sets but no resolvable id', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(
          req(
            body: {
              'exercises': [
                {
                  'order': 0,
                  'sets': [
                    {'reps': 5},
                  ],
                },
              ],
            },
          ),
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects an exercise whose nested object has no id', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(
          req(
            body: {
              'exercises': [
                {
                  'exercise': {'name': 'Squat'},
                },
              ],
            },
          ),
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects a malformed exercise id before the SQL ever casts it', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(
          req(
            body: {
              'exercises': [
                {'exercise': 'Bench Press'},
              ],
            },
          ),
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects a negative rep count', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(
          req(
            body: {
              'exercises': [
                {
                  'exercise': _bench,
                  'sets': [
                    {'reps': -1},
                  ],
                },
              ],
            },
          ),
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    // Assisted movements are logged against bodyweight, and the column has never
    // constrained the sign — the input layer must not start.
    test('accepts a negative weight', () async {
      final input = await TemplateCreateIn.fromRequest(
        req(
          body: {
            'exercises': [
              {
                'exercise': _rowA,
                'sets': [
                  {'weight': -20, 'reps': 8},
                ],
              },
            ],
          },
        ),
      );

      expect(input.request.exercises.single.sets.single.weight, -20);
    });

    // Exactly what the app posts: template.toMap() -> WorkoutExercise.toMap(),
    // which nests the whole exercise object and omits `order` entirely. The
    // template's own `id` is real here (heart-api#66 now validates it as
    // a v7) — Template.id is non-nullable and always the app's local mint, so
    // this is what the wire body actually carries, not a placeholder.
    test('accepts the payload shape the app actually sends', () async {
      final input = await TemplateCreateIn.fromRequest(
        req(
          body: {
            'id': _pushDay,
            'name': 'Push day',
            'order': 0,
            'exercises': [
              {
                'id': 'we-1',
                'exercise': {'id': _bench, 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'},
                'start': '2026-08-02T10:00:00.000Z',
                'sets': [
                  {'id': 's-1', 'completed': false, 'reps': 5, 'weight': 60},
                ],
              },
            ],
          },
        ),
      );

      expect(input.request.id, _pushDay);
      expect(input.request.exercises.single.exerciseId, _bench);
      expect(input.request.exercises.single.order, 0);
      expect(input.request.exercises.single.sets.single.reps, 5);
    });

    test('rejects a malformed top-level id', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(req(body: {'id': 't-1', 'name': 'Push day'})),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects exercises that are not an array of objects', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(req(body: {'exercises': 'Bench'})),
        throwsA(isA<BadRequest>()),
      );
      await expectLater(
        TemplateCreateIn.fromRequest(
          req(
            body: {
              'exercises': ['Bench'],
            },
          ),
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects a name over the max length', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(req(body: {'name': 'x' * 201})),
        throwsA(isA<BadRequest>()),
      );
    });
  });

  group('TemplateCreateIn — ids and set types', () {
    const exerciseRow = '0198c1a2-b3c4-7d5e-8f60-718293a4b510';
    const setRow = '0198c1a2-b3c4-7d5e-8f60-718293a4b511';

    Future<TemplateRequest> parse(List<Map<String, dynamic>> sets, {Object? id = exerciseRow}) async =>
        (await TemplateCreateIn.fromRequest(
          req(
            body: {
              'exercises': [
                {'id': id, 'exercise': _bench, 'order': 0, 'sets': sets},
              ],
            },
          ),
        )).request;

    test('v7 ids are kept; anything else is dropped so the insert mints one', () async {
      final kept = await parse([
        {'id': setRow, 'reps': 5},
      ]);
      expect(kept.exercises.single.id, exerciseRow);
      expect(kept.exercises.single.sets.single.id, setRow);

      final legacy = await parse([
        {'id': '1737460800000', 'reps': 5},
      ], id: 'we-1');
      expect(legacy.exercises.single.id, isNull);
      expect(legacy.exercises.single.sets.single.id, isNull);
    });

    test('set_type: absent is unsaid, null is normal, a word is that type', () async {
      final request = await parse([
        {'reps': 5},
        {'reps': 5, 'set_type': null},
        {'reps': 5, 'set_type': 'warmup'},
      ]);
      expect(request.exercises.single.sets.map((s) => s.setType), [null, SetType.normal, SetType.warmup]);
    });

    test('sides: absent is unsaid, null is both, a word is that side (heart-api#445)', () async {
      final request = await parse([
        {'reps': 5},
        {'reps': 5, 'sides': null},
        {'reps': 5, 'sides': 'both'},
        {'reps': 5, 'sides': 'left'},
        {'reps': 5, 'sides': 'right'},
      ]);
      expect(request.exercises.single.sets.map((s) => s.sides), [
        null,
        SetSides.both,
        SetSides.both,
        SetSides.left,
        SetSides.right,
      ]);
    });

    test('unknown sides are a 400 naming the set', () async {
      for (final bad in ['Left', 'alternating', 1, '']) {
        await expectLater(
          parse([
            {'reps': 5},
            {'reps': 5, 'sides': bad},
          ]),
          throwsA(
            isA<BadRequest>()
                .having((e) => e.code, 'code', 'invalid_sides')
                .having((e) => e.reason, 'reason', contains('exercises[0].sets[1]')),
          ),
          reason: '$bad',
        );
      }
    });

    test('an unknown set type is a 400 naming the set', () async {
      await expectLater(
        parse([
          {'reps': 5},
          {'reps': 5, 'set_type': 'w'},
        ]),
        throwsA(
          isA<BadRequest>()
              .having((e) => e.code, 'code', 'invalid_set_type')
              .having((e) => e.reason, 'reason', contains('exercises[0].sets[1]')),
        ),
      );
    });

    test('an id named twice in one body is a 400', () async {
      await expectLater(
        parse([
          {'id': setRow, 'reps': 5},
          {'id': setRow, 'reps': 6},
        ]),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'duplicate_id')),
      );
      await expectLater(
        parse([
          {'id': exerciseRow, 'reps': 5},
        ]),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'duplicate_id')),
      );
    });

    test('target: absent is unsaid, null and {} clear, a range is that range', () async {
      final request = await parse([
        {'reps': 5},
        {'reps': 5, 'target': null},
        {'reps': 5, 'target': <String, dynamic>{}},
        {
          'reps': 5,
          'target': {
            'reps': {'min': 6, 'max': 10},
            'weight': {'min': 60},
            'duration': {'min': 30, 'max': 30},
            'distance': {'min': 1.5, 'max': null},
          },
        },
      ]);
      final targets = request.exercises.single.sets.map((s) => s.target).toList();
      expect(targets[0], isNull);
      expect(targets[1]?.isEmpty, isTrue);
      expect(targets[2]?.isEmpty, isTrue);
      expect(targets[3]?.toMap(), {
        'reps': {'min': 6, 'max': 10},
        'weight': {'min': 60},
        'duration': {'min': 30, 'max': 30},
        'distance': {'min': 1.5},
      });
    });

    for (final (target, why) in [
      ('6-10', 'not an object'),
      (
        {
          'rpe': {'min': 8},
        },
        'an unknown measure',
      ),
      ({'reps': 8}, 'a bare number'),
      (
        {
          'reps': {'max': 10},
        },
        'no min',
      ),
      (
        {
          'reps': {'min': '6'},
        },
        'a string min',
      ),
      (
        {
          'reps': {'min': 6, 'max': '10'},
        },
        'a string max',
      ),
      (
        {
          'reps': {'min': -1},
        },
        'a negative min',
      ),
      (
        {
          'reps': {'min': 10, 'max': 6},
        },
        'max below min',
      ),
      (
        {
          'reps': {'min': 6.5},
        },
        'half a rep',
      ),
      (
        {
          'duration': {'min': 30, 'max': 30.5},
        },
        'a fraction of a second',
      ),
      (
        {
          'reps': {'min': 6, 'step': 1},
        },
        'a key besides min and max',
      ),
      ({'share': 0}, 'a share of nothing'),
      ({'rir': -1}, 'negative reps in reserve'),
      ({'supplemental': 'yes'}, 'a supplemental set that is not true or false'),
      ({'of': '0198c1a2-b3c4-7d5e-8f60-718293a4b501'}, 'whose base, without a share'),
      ({'share': 0.6, 'of': 'squat'}, 'whose base, not by id'),
      ({'share': 0.6, 'ofSlot': '0198c1a2-b3c4-7d5e-8f60-718293a4b501'}, 'an occurrence, without its lift'),
      ({'share': 0.6, 'of': '0198c1a2-b3c4-7d5e-8f60-718293a4b501', 'ofSlot': 'monday'}, 'an occurrence, not by id'),
      ({'rir': 11}, 'reps in reserve past 10'),
      ({'rir': 1.3}, 'a third of a rep in reserve'),
      (
        {
          'reps': {'min': 5, 'max': 10, 'amrap': 'yes'},
        },
        'an amrap that is not true or false',
      ),
      ({'share': 2.5}, 'a share past twice the base'),
      ({'share': '85%'}, 'a share that is not a number'),
    ]) {
      test('a target with $why is a 400 naming the set', () async {
        await expectLater(
          parse([
            {'reps': 5, 'target': target},
          ]),
          throwsA(
            isA<BadRequest>()
                .having((e) => e.code, 'code', 'invalid_target')
                .having((e) => e.reason, 'reason', contains('exercises[0].sets[0].target')),
          ),
        );
      });
    }

    test('reps in reserve and a capped AMRAP are read', () async {
      final request = await parse([
        {
          'reps': 5,
          'target': {
            'rir': 1.5,
            'reps': {'min': 5, 'max': 10, 'amrap': true},
          },
        },
      ]);
      final target = request.exercises.single.sets.single.target!;
      expect(target.rir, 1.5);
      expect(target[TargetMeasure.reps], const TargetRange(min: 5, max: 10, amrap: true));
    });

    test('a share can be of another exercise\'s base', () async {
      final request = await parse([
        {
          'reps': 5,
          'target': {'share': 0.6, 'of': _squat},
        },
      ]);
      expect(request.exercises.single.sets.single.target!.of, _squat);
    });

    test('a share can be of one occurrence of a lift (heart-api#257)', () async {
      const slot = '0198c1a2-b3c4-7d5e-8f60-718293a4b5f1';
      final request = await parse([
        {
          'reps': 5,
          'target': {'share': 0.9, 'of': _squat, 'ofSlot': slot},
        },
      ]);
      final target = request.exercises.single.sets.single.target!;
      expect((target.of, target.ofSlot), (_squat, slot));
    });

    test('a share of the base sits beside the measures', () async {
      final request = await parse([
        {
          'reps': 5,
          'target': {
            'share': 0.85,
            'reps': {'min': 5},
          },
        },
      ]);
      final target = request.exercises.single.sets.single.target!;
      expect(target.share, 0.85);
      expect(target[TargetMeasure.reps], const TargetRange(min: 5));
    });

    test('a fractional weight or distance is fine', () async {
      final request = await parse([
        {
          'reps': 5,
          'target': {
            'weight': {'min': 47.5, 'max': 52.5},
          },
        },
      ]);
      expect(request.exercises.single.sets.single.target?[.weight], const TargetRange(min: 47.5, max: 52.5));
    });
  });

  test('two exercises at one order are a 400: sets find their exercise by it', () async {
    await expectLater(
      TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [
              {'exercise': _bench, 'order': 1, 'sets': []},
              // no order: its index, 1
              {'exercise': _squat, 'sets': []},
            ],
          },
        ),
      ),
      throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'duplicate_order')),
    );
  });

  group('TemplateUpdateIn — three-valued filing', () {
    test('no folderId key leaves the filing alone', () async {
      final input = await TemplateUpdateIn.fromRequest(req(body: {'name': 'Renamed'}));

      expect(input.request.movesFolder, isFalse);
      expect(input.request.folderId, isNull);
    });

    test('an explicit null folderId unfiles', () async {
      final input = await TemplateUpdateIn.fromRequest(req(body: {'name': 'X', 'folderId': null}));

      expect(input.request.movesFolder, isTrue);
      expect(input.request.folderId, isNull);
    });

    test('a folderId files it there', () async {
      final input = await TemplateUpdateIn.fromRequest(req(body: {'name': 'X', 'folderId': 'f-2'}));

      expect(input.request.movesFolder, isTrue);
      expect(input.request.folderId, 'f-2');
    });

    test('rejects a non-string folderId', () async {
      await expectLater(
        TemplateUpdateIn.fromRequest(req(body: {'folderId': 42})),
        throwsA(isA<BadRequest>()),
      );
    });
  });

  group('rest on a template exercise (heart-api#230)', () {
    Map<String, dynamic> exercise(Map<String, dynamic> extra) => {
      'exercise': _bench,
      'sets': [
        {'reps': 5},
      ],
      ...extra,
    };

    test('absent keeps, null clears, seconds set', () async {
      final absent = await TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [exercise({})],
          },
        ),
      );
      expect(absent.request.exercises.single.setsRest, isFalse);
      final cleared = await TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [
              exercise({'rest': null}),
            ],
          },
        ),
      );
      expect(cleared.request.exercises.single.setsRest, isTrue);
      expect(cleared.request.exercises.single.rest, isNull);
      final set = await TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [
              exercise({'rest': 90}),
            ],
          },
        ),
      );
      expect(set.request.exercises.single.rest, 90);
    });

    test('a superset is a number from 1 to 50, three-valued', () async {
      final absent = await TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [exercise({})],
          },
        ),
      );
      expect(absent.request.exercises.single.setsSuperset, isFalse);
      final paired = await TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [
              exercise({'superset': 3}),
            ],
          },
        ),
      );
      expect(paired.request.exercises.single.superset, 3);
      for (final superset in [0, 51, 1.5, 'A']) {
        await expectLater(
          TemplateCreateIn.fromRequest(
            req(
              body: {
                'exercises': [
                  exercise({'superset': superset}),
                ],
              },
            ),
          ),
          throwsA(isA<BadRequest>()),
          reason: '$superset',
        );
      }
    });

    test('an open slot: a pattern key and a total of whole reps', () async {
      final open = await TemplateUpdateIn.fromRequest(
        req(
          body: {
            'exercises': [
              exercise({
                'pattern': 'vertical_pull',
                'totalReps': {'min': 50, 'max': 100},
              }),
            ],
          },
        ),
      );
      expect(open.request.exercises.single.pattern, 'vertical_pull');
      expect(open.request.exercises.single.totalReps, const TargetRange(min: 50, max: 100));
      for (final bad in [
        {'pattern': 'Vertical Pull'},
        {'totalReps': 50},
        {
          'totalReps': {'min': 100, 'max': 50},
        },
        {
          'totalReps': {'min': 5.5},
        },
      ]) {
        await expectLater(
          TemplateCreateIn.fromRequest(
            req(
              body: {
                'exercises': [exercise(bad)],
              },
            ),
          ),
          throwsA(isA<BadRequest>()),
          reason: '$bad',
        );
      }
    });

    test('rest is whole seconds up to 30 minutes', () async {
      for (final rest in [-1, 1801, 90.5, '90']) {
        await expectLater(
          TemplateCreateIn.fromRequest(
            req(
              body: {
                'exercises': [
                  exercise({'rest': rest}),
                ],
              },
            ),
          ),
          throwsA(isA<BadRequest>()),
          reason: '$rest',
        );
      }
    });
  });

  group('TemplateUpdateIn — a program and a note, three-valued like filing', () {
    const program = '0198c1a2-b3c4-7d5e-8f60-718293a4b510';

    test('absent keys leave them as stored, which is what 1.13 sends', () async {
      final input = await TemplateUpdateIn.fromRequest(req(body: {'name': 'A'}));
      expect(input.request.movesProgram, isFalse);
      expect(input.request.changesNote, isFalse);
    });

    test('null detaches and clears', () async {
      final input = await TemplateUpdateIn.fromRequest(req(body: {'name': 'A', 'programId': null, 'note': null}));
      expect(input.request.movesProgram, isTrue);
      expect(input.request.programId, isNull);
      expect(input.request.changesNote, isTrue);
      expect(input.request.note, isNull);
    });

    test('a value attaches and sets', () async {
      final input = await TemplateUpdateIn.fromRequest(
        req(body: {'name': 'A', 'programId': program, 'note': ' heavy day '}),
      );
      expect(input.request.programId, program);
      expect(input.request.note, 'heavy day');
    });

    test('rejects a program id that is not a uuid, and an overlong note', () async {
      await expectLater(
        TemplateCreateIn.fromRequest(req(body: {'programId': 'p1'})),
        throwsA(isA<BadRequest>()),
      );
      await expectLater(
        TemplateCreateIn.fromRequest(req(body: {'note': 'x' * 1001})),
        throwsA(isA<BadRequest>()),
      );
    });
  });

  group('TemplateListQuery', () {
    test('defaults to no filter and no cursor', () {
      final query = TemplateListQuery.fromRequest(req());

      expect(query.cursor, isNull);
      expect(query.folderId, isNull);
      expect(query.unfiledOnly, isFalse);
      expect(query.limit, 30);
    });

    test('folder=none asks for the unfiled ones', () {
      final query = TemplateListQuery.fromRequest(req(query: {'folder': 'none'}));

      expect(query.unfiledOnly, isTrue);
      expect(query.folderId, isNull);
    });

    test('folder=<id> narrows to that folder', () {
      final query = TemplateListQuery.fromRequest(req(query: {'folder': 'f-1'}));

      expect(query.folderId, 'f-1');
      expect(query.unfiledOnly, isFalse);
    });

    test('parses a composite cursor', () {
      final query = TemplateListQuery.fromRequest(req(query: {'cursor': '4:t-2'}));

      expect(query.cursor?.order, 4);
      expect(query.cursor?.id, 't-2');
    });

    test('rejects a cursor that is not a pair', () {
      expect(
        () => TemplateListQuery.fromRequest(req(query: {'cursor': 't-2'})),
        throwsA(isA<BadRequest>()),
      );
    });

    test('clamps the limit', () {
      expect(TemplateListQuery.fromRequest(req(query: {'limit': '999'})).limit, 100);
    });
  });
}
