part of 'inputs.dart';

/// Base64 of either alphabet, after an optional format version and up to two key ids,
/// each ended by a dot (`n1.<key id>.<sealed>`): how a device says which key opens it.
/// No other word fits there, so nothing readable can ride in front.
final _sealedText = RegExp(
  r'^(?:[a-z]\d{1,2}\.)?(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.){0,2}([A-Za-z0-9+/_-]+={0,2})$',
);

/// The fewest different byte values sealed text has. Encrypted bytes look random, so
/// even the shortest text allowed holds about 185 of the 256; words, numbers and JSON
/// stay under a hundred however they are encoded or padded.
const _leastVaried = 128;

/// Nobody here can tell that a string is encrypted, only that one plainly isn't. The
/// refusal never repeats what was sent.
String _sealed(Map<String, dynamic> json, {List<int> lengths = SealedEntry.lengths}) {
  return switch (json['content']) {
    final String content when lengths.contains(content.length) && _looksSealed(content) => content,
    _ => throw const BadRequest(
      code: 'not_sealed',
      reason: 'content must be encrypted text, padded to one of the lengths it may have',
    ),
  };
}

bool _looksSealed(String content) {
  if (_sealedText.firstMatch(content)?.group(1) case final String sealed) {
    try {
      return base64.decode(base64.normalize(sealed)).toSet().length >= _leastVaried;
    } on FormatException {
      return false;
    }
  }
  return false;
}

/// [json], when it says nothing beside [fields]. Anything else is refused and not
/// ignored: a readable value sent beside the sealed one would go unnoticed.
Map<String, dynamic> _besideSealed(Map<String, dynamic> json, Set<String> fields) {
  if (fields.containsAll(json.keys)) return json;
  throw BadRequest(code: 'not_sealed', reason: 'only ${fields.join(', ')} can be sent here, and the rest sealed');
}

/// Refuses a [field] sent beside sealed text that isn't what the server knows it to be:
/// a device that sends back what it read says the same.
void _asKnown(Map<String, dynamic> json, String field, String known) {
  if (json.containsKey(field) && json[field] != known) {
    throw BadRequest(code: 'not_sealed', reason: '$field is not the one this is for');
  }
}

/// `?at=`: when a device removed something, null without one.
DateTime? _removedAt(Request req) {
  return switch (Query.of(req).stringOrNull('at')) {
    null => null,
    final String at => DateTime.tryParse(at) ?? (throw const BadRequest(reason: 'at must be an ISO-8601 date')),
  };
}

/// `PUT /sealed-entries/:entryId` — `{content, updatedAt}`, and the `id` again if the
/// device sends the entry whole.
class SealedEntryIn {
  static const _fields = {'id', 'content', 'updatedAt'};

  final SealedEntry entry;

  const new _(this.entry);

  static Future<SealedEntryIn> fromRequest(Request req, {required String id}) async {
    final json = _besideSealed(await req.json(), _fields);
    _asKnown(json, 'id', id);
    return SealedEntryIn._(
      SealedEntry(id: _entryId(id), content: _sealed(json), updatedAt: json.timestamp('updatedAt')),
    );
  }
}

/// `DELETE /sealed-entries/:entryId?at=` — when the device removed it, now without
/// one.
class SealedEntryRemoveIn {
  final String id;
  final DateTime? at;

  const new _(this.id, this.at);

  static SealedEntryRemoveIn fromRequest(Request req, {required String id}) {
    return SealedEntryRemoveIn._(_entryId(id), _removedAt(req));
  }
}

String _entryId(String id) => isUuidV7(id) ? id : throw const BadRequest(reason: 'id must be a UUIDv7');
