import 'dart:convert';

import 'package:relic_core/relic_core.dart';
// relic 2.0 keeps the constructor of a Request for its adapters. Its public
// route to one in a test is a fake adapter run through a server
// (docs.dartrelic.dev/reference/testing); handlers here are called directly,
// so this file reaches for the constructor, and is the one place that does.
// What an adapter does to a request on the way in (typing the body from its
// Content-Type) is tested over HTTP, in app_test.
// ignore: implementation_imports, invalid_use_of_internal_member
import 'package:relic_core/src/context/result.dart' show RequestInternal;

/// Builds a request with a JSON body, ready to feed into route handlers that
/// call `req.json()`.
///
/// [extraHeaders] lets you set raw header values (e.g. `accept-language`) for
/// route logic that reads them.
Request jsonRequest({
  Method method = Method.post,
  String path = '/',
  Map<String, dynamic> body = const {},
  Map<String, String> query = const {},
  Map<String, String> extraHeaders = const {},
}) {
  return _request(
    method,
    _uri(path, query),
    body: Body.fromString(jsonEncode(body), mimeType: MimeType.json),
    headers: _headers(extraHeaders),
  );
}

/// Builds a request with a raw text body (e.g. a CSV upload), for handlers
/// that read via `req.text()`.
Request textRequest({
  Method method = Method.post,
  String path = '/',
  String body = '',
  MimeType mimeType = MimeType.csv,
  Map<String, String> query = const {},
  Map<String, String> extraHeaders = const {},
}) {
  return _request(
    method,
    _uri(path, query),
    body: Body.fromString(body, mimeType: mimeType),
    headers: _headers(extraHeaders),
  );
}

/// Builds a request with no body. Suitable for handlers that don't call
/// `req.json()` (e.g. event handlers given userId directly, GET routes that
/// read only query params).
Request bareRequest({
  Method method = Method.post,
  String path = '/',
  Map<String, String> query = const {},
  Map<String, String> extraHeaders = const {},
}) {
  return _request(method, _uri(path, query), headers: _headers(extraHeaders));
}

/// A request that came in on no adapter: relic takes the exchange it arrived
/// on where a test has none to give.
Request _request(Method method, Uri url, {Body? body, Headers? headers}) {
  // ignore: invalid_use_of_internal_member
  return RequestInternal.create(method, url, null, body: body, headers: headers);
}

Uri _uri(String path, Map<String, String> query) {
  return Uri.parse('http://localhost$path').replace(
    queryParameters: query.isEmpty ? null : query,
  );
}

Headers? _headers(Map<String, String> extra) {
  if (extra.isEmpty) return null;
  return Headers.build((mh) {
    for (final MapEntry(key: name, value: value) in extra.entries) {
      mh[name] = [value];
    }
  });
}
