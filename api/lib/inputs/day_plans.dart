part of 'inputs.dart';

/// `PUT /day-plans/:planId` — `{day, template, templateId?, updatedAt}`.
///
/// The template is checked as `PUT /templates/:templateId` checks one, then kept
/// as the device wrote it, so what a newer build puts there reaches the user's
/// other devices.
class DayPlanIn {
  static final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// A long session with every field filled in is a few dozen KB.
  static const _maxTemplate = 256 * 1024;

  final PlannedDay plan;

  const new _(this.plan);

  static Future<DayPlanIn> fromRequest(Request req, {required String id}) async {
    final json = await req.json();
    return DayPlanIn._(
      PlannedDay.raw(
        id: _planId(id),
        day: _day(json['day']),
        // a link, never a requirement: anything but a v7 id reads as none
        templateId: switch (json['templateId']) {
          final String id when isUuidV7(id) => id,
          _ => null,
        },
        updatedAt: json.timestamp('updatedAt'),
        content: switch (json['template']) {
          final Map template => _template(template.cast<String, dynamic>(), req.userId),
          _ => throw const BadRequest(reason: 'template must be an object'),
        },
      ),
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
    if (utf8.encode(jsonEncode(template)).length > _maxTemplate) {
      throw const BadRequest(code: 'plan_too_large', reason: 'a planned workout is at most 256 KB');
    }
    return template;
  }
}

/// `DELETE /day-plans/:planId?at=` — when the device removed it; now without one.
class DayPlanRemoveIn {
  final String id;
  final DateTime? at;

  const new _(this.id, this.at);

  static DayPlanRemoveIn fromRequest(Request req, {required String id}) {
    return DayPlanRemoveIn._(
      _planId(id),
      switch (Query.of(req).stringOrNull('at')) {
        null => null,
        final String at => DateTime.tryParse(at) ?? (throw const BadRequest(reason: 'at must be an ISO-8601 date')),
      },
    );
  }
}

String _planId(String id) => isUuidV7(id) ? id : throw const BadRequest(reason: 'id must be a UUIDv7');
