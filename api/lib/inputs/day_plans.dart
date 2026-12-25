part of 'inputs.dart';

/// `PUT /day-plans/:planId` — `{day, template, templateId?, updatedAt}`.
///
/// The template is checked as `PUT /templates/:templateId` checks one, then kept
/// as the device wrote it, so what a newer build puts there reaches the user's
/// other devices.
class DayPlanIn {
  static final _date = RegExp(r'^2\d{3}-\d{2}-\d{2}$');

  /// What JSON can say and `jsonb` refuses: a NUL, or half a surrogate pair, which
  /// is the only half `jsonEncode` escapes. Not a backslash the text itself holds.
  static final _unstorable = RegExp(r'(?<!\\)(?:\\\\)*\\u(?:0000|d[89a-f])');

  /// A long session with every field filled in is a few dozen KB.
  static const _maxTemplate = 256 * 1024;

  final PlannedDay plan;

  const new _(this.plan);

  static Future<DayPlanIn> fromRequest(Request req, {required String id}) async {
    return DayPlanIn._(read(await req.json(), id: id, userId: req.userId));
  }

  /// [json] as the plan [id], whoever sends it.
  static PlannedDay read(Map<String, dynamic> json, {required String id, required String userId}) {
    return PlannedDay.raw(
      id: _planId(id),
      day: _day(json['day']),
      // a link, never a requirement: anything but a v7 id reads as none
      templateId: switch (json['templateId']) {
        final String id when isUuidV7(id) => id,
        _ => null,
      },
      updatedAt: json.timestamp('updatedAt'),
      content: switch (json['template']) {
        final Map template => _template(template.cast<String, dynamic>(), userId),
        _ => throw const BadRequest(reason: 'template must be an object'),
      },
    );
  }

  static DateTime _day(Object? value) {
    // a real date reads back as itself: parsing rolls 2026-02-30 over to March
    return switch (value) {
      final String text when _date.hasMatch(text) && PlannedDay.dateOf(DateTime.parse(text)) == text => DateTime.parse(
        text,
      ),
      _ => throw const BadRequest(reason: 'day must be a date, as 2026-12-31'),
    };
  }

  static Map<String, dynamic> _template(Map<String, dynamic> template, String userId) {
    TemplateUpdateIn.fromJson(template, userId: userId);
    // read as 0 when missing, as on a template's own route, but a device needs it
    final kept = {...template, 'order': template['order'] ?? 0};
    final encoded = jsonEncode(kept);
    if (_unstorable.hasMatch(encoded)) {
      throw const BadRequest(reason: 'template holds a character that cannot be stored');
    }
    if (utf8.encode(encoded).length > _maxTemplate) {
      throw const BadRequest(code: 'plan_too_large', reason: 'a planned workout is at most 256 KB');
    }
    return kept;
  }
}

/// `DELETE /day-plans/:planId?at=&workoutId=` — when the device removed it, now
/// without one, and the workout it was started as, if it was.
class DayPlanRemoveIn {
  final String id;
  final DateTime? at;
  final String? workoutId;

  const new _(this.id, this.at, this.workoutId);

  static DayPlanRemoveIn fromRequest(Request req, {required String id}) {
    final query = Query.of(req);
    return DayPlanRemoveIn._(
      _planId(id),
      switch (query.stringOrNull('at')) {
        null => null,
        final String at => DateTime.tryParse(at) ?? (throw const BadRequest(reason: 'at must be an ISO-8601 date')),
      },
      switch (query.stringOrNull('workoutId')) {
        null => null,
        final String id when isUuidV7(id) => id,
        _ => throw const BadRequest(reason: 'workoutId must be a UUIDv7'),
      },
    );
  }
}

String _planId(String id) => isUuidV7(id) ? id : throw const BadRequest(reason: 'id must be a UUIDv7');

/// `PUT /day-plans/:planId/hidden` — optionally `{at}`, when the device says it
/// happened.
class DayPlanHideIn {
  final String id;
  final DateTime? at;

  const new _(this.id, this.at);

  static Future<DayPlanHideIn> fromRequest(Request req, {required String id}) async {
    return DayPlanHideIn._(_planId(id), (await req.json()).dateOrNull('at'));
  }
}

/// `PUT /accounts/:targetUserId/day-plans` — `{plans: [{id, day, template,
/// templateId?, updatedAt}]}`, what a coach plans for a client, several at once.
class CoachDayPlansIn {
  static const _maxPlans = 50;

  /// How far ahead a day may be. A day is the client's, so today is off by one at
  /// most from the server's.
  static const _ahead = Duration(days: 366);

  final List<PlannedDay> plans;

  const new _(this.plans);

  static Future<CoachDayPlansIn> fromRequest(Request req) async {
    final sent = (await req.json()).objects('plans');
    if (sent.length > _maxPlans) throw const BadRequest(reason: 'at most $_maxPlans plans at once');
    final plans = [
      for (final plan in sent) DayPlanIn.read(plan, id: plan.string('id').toLowerCase(), userId: req.userId),
    ];
    if ({for (final plan in plans) plan.id}.length != plans.length) {
      throw const BadRequest(code: 'duplicate_id', reason: 'a plan appears more than once in the payload');
    }
    return CoachDayPlansIn._(plans);
  }

  /// Whether [plan] is for a day from today to a year ahead. One that isn't is
  /// refused alone: plans made offline can arrive after the first of them has passed.
  static bool isAhead(PlannedDay plan) {
    final now = DateTime.now().toUtc();
    final today = DateTime.utc(now.year, now.month, now.day);
    final day = DateTime.utc(plan.day.year, plan.day.month, plan.day.day);
    return !day.isBefore(today.subtract(const Duration(days: 1))) && !day.isAfter(today.add(_ahead));
  }
}

/// `GET /accounts/:targetUserId/day-plans?from=&to=&cursor=&limit=` — the days are
/// inclusive.
class ClientDayPlansQuery {
  final PageQuery page;
  final DateTime? from;
  final DateTime? to;

  const new _(this.page, this.from, this.to);

  static ClientDayPlansQuery fromRequest(Request req) {
    final query = Query.of(req);
    DateTime? day(String key) => switch (query.stringOrNull(key)) {
      null => null,
      final String day => DayPlanIn._day(day),
    };
    final page = PageQuery.read(query);
    if (page.cursor case final String cursor when !isUuidV7(cursor)) {
      throw BadRequest(reason: 'cursor is not a valid cursor: $cursor');
    }
    return ClientDayPlansQuery._(page, day('from'), day('to'));
  }
}
