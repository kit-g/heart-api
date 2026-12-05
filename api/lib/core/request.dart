import 'dart:convert';

import 'package:relic/relic.dart';

import '../models/errors.dart';

extension Credentials on Request {
  /// The `Authorization` header, or null when there is none or it does not
  /// parse. Read with `tryGet`, as every header a client controls is here:
  /// relic's typed getters throw on a value that does not parse, and relic
  /// then answers a plain-text 400 of its own and logs the value, which for
  /// this header is a token.
  AuthorizationHeader? get credentials => headers.tryGet(Headers.authorization);

  /// Whether an `Authorization` was sent that is not a scheme and its
  /// credentials: a token without `Bearer`, most often.
  bool get credentialsUnreadable => headers['authorization'] != null && credentials == null;
}

extension JsonBody on Request {
  /// The JSON object body. A body naming a health-shaped field anywhere in it
  /// is a 400, even where no route would read the field: health data never
  /// reaches this backend (CLAUDE.md, *The device-only health rule*).
  Future<Map<String, dynamic>> json() async {
    final Map<String, dynamic> decoded = switch (saysJson) {
      true => jsonDecode(await readAsString()),
      // a client mistake, not a missing server feature: 415, not 501
      false => throw const UnsupportedMediaType(reason: 'expected an application/json request body'),
    };
    rejectHealthFields(decoded);
    return decoded;
  }

  /// Whether the request declares a JSON body. relic types a body from its
  /// `Content-Type` only when the body has content, so an empty one is asked
  /// of the header: JSON declared and nothing sent stays a 400
  /// `malformed_request`, not a 415.
  bool get saysJson => (body.bodyType?.mimeType ?? headers.tryGet(Headers.contentType)?.mimeType) == MimeType.json;

  /// Raw text body, whatever the declared content type — file uploads like a
  /// CSV export arrive as `text/csv`, `text/plain`, or `application/octet-stream`
  /// depending on the client, and the parser is the real gatekeeper anyway.
  Future<String> text() => readAsString();

  /// reproducible raw shape of the request
  Map<String, String> signature() {
    return {
      ...url.queryParameters,
      ...pathParameters.raw.map((k, v) => MapEntry(k.toString(), v)),
    };
  }
}

/// Applies the same device-only boundary to JSON keys and imported CSV headers.
void rejectHealthFields(Object? value) {
  if (_healthField(value) case final String field) {
    throw BadRequest(
      code: 'health_data',
      reason: '$field looks like health data, which stays on the device',
    );
  }
}

/// The path of the first health-shaped key in [value] (`exercises[0].heartRate`),
/// or null when there is none.
String? _healthField(Object? value, [String path = '']) {
  switch (value) {
    case Map map:
      for (final MapEntry(:key, value: child) in map.entries) {
        final at = path.isEmpty ? '$key' : '$path.$key';
        if (_isHealthShaped('$key')) return at;
        if (_healthField(child, at) case final String found) return found;
      }
    case List list:
      for (final (index, child) in list.indexed) {
        if (_healthField(child, '$path[$index]') case final String found) return found;
      }
  }
  return null;
}

/// Keys a health reading would travel under, compared case- and
/// separator-blind: `heartRate`, `heart_rate` and `Heart-Rate` are one name.
/// A fragment matches anywhere in a key; `steps` only as the whole key.
/// `database/tests/public/health_rule.sql` holds the same list for columns.
bool _isHealthShaped(String key) {
  final normalized = key.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  return normalized == 'steps' || _healthFragments.any(normalized.contains);
}

const _healthFragments = [
  'heartrate',
  'hrv',
  'sleep',
  'bodymass',
  'bodyweight',
  'bodyfat',
  'activeenergy',
  'restingenergy',
  'basalenergy',
  'stepcount',
  'oxygensaturation',
  'spo2',
  'vo2max',
  'respiratoryrate',
  'bloodpressure',
  'bloodglucose',
  // what a user says hurts or limits them: the "go easy on" list stays on the
  // device (heart-api#236), so no body carries it either
  'injur',
  'limitation',
  'goeasy',
  'painscore',
  'painlevel',
];

extension Locale on Request {
  /// Picks the best locale for a request, given a list of supported locales
  /// and a default fallback.
  ///
  /// Greedy match against the highest-quality acceptable language; relic's
  /// header parsing lowercases the whole BCP-47 tag (`en-CA` -> `en-ca`), so
  /// each tag is canonicalized to the spelling our config uses (`en_CA`:
  /// lowercase language, underscore, uppercase region) before comparison.
  ///
  /// Each requested tag is tried three ways before moving to the next: the
  /// exact tag, then its bare language, then any supported regional variant
  /// of that language. Devices commonly send only a regional tag (`es-MX`),
  /// and content is authored under base languages (`es`) with regional
  /// overlays only where copy diverges — without the truncation step every
  /// Spanish speaker outside the one listed region would fall through to
  /// [defaultLocale] (i.e. English).
  String locale(
    List<String> supportedLocales,
    String defaultLocale,
  ) {
    switch (headers.tryGet(Headers.acceptLanguage)?.languages) {
      case null:
        return defaultLocale;
      case List l when l.isEmpty:
        return defaultLocale;
      case List<LanguageQuality> l:
        final sorted = List.of(l)..sort((a, b) => (b.quality ?? 0).compareTo(a.quality ?? 0));
        for (final tag in sorted.map((l) => _canonical(l.language))) {
          if (supportedLocales.contains(tag)) return tag;
          final language = tag.split('_').first;
          if (supportedLocales.contains(language)) return language;
          for (final supported in supportedLocales) {
            if (supported.startsWith('${language}_')) return supported;
          }
        }
        return defaultLocale;
    }
  }

  static String _canonical(String tag) {
    final [language, ...rest] = tag.replaceAll('-', '_').split('_');
    return [language.toLowerCase(), ...rest.map((part) => part.toUpperCase())].join('_');
  }
}

extension RequestContext on Request {
  /// The caller's address as API Gateway saw it, from the request context the
  /// Lambda adapter passes along. A client can't set it, unlike
  /// `X-Forwarded-For`. Null off API Gateway (locally, in tests).
  String? get sourceAddress {
    final raw = headers['x-amzn-request-context']?.firstOrNull;
    if (raw == null) return null;
    try {
      return switch (jsonDecode(raw)) {
        {'identity': {'sourceIp': final String ip}} when ip.isNotEmpty => ip,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
}
