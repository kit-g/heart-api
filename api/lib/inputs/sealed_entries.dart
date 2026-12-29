part of 'inputs.dart';

/// Base64 of either alphabet, after at most a short header of words each ended by a
/// dot: how a device says which key opens it.
final _sealedText = RegExp(r'^(?:[A-Za-z0-9_-]{1,64}\.){0,3}[A-Za-z0-9+/_-]+={0,2}$');

/// Nobody here can tell that a string is encrypted, only that one plainly isn't: a
/// bare number, words, JSON, or a length no device pads to. The refusal never
/// repeats what was sent.
String _sealed(Map<String, dynamic> json) {
  return switch (json['content']) {
    final String content when SealedEntry.lengths.contains(content.length) && _sealedText.hasMatch(content) => content,
    _ => throw const BadRequest(
      code: 'not_sealed',
      reason: 'content must be encrypted text, padded to one of the lengths it may have',
    ),
  };
}

/// `PUT /sealed-entries/:entryId` — `{content, updatedAt}`.
class SealedEntryIn {
  final SealedEntry entry;

  const new _(this.entry);

  static Future<SealedEntryIn> fromRequest(Request req, {required String id}) async {
    final json = await req.json();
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
    return SealedEntryRemoveIn._(
      _entryId(id),
      switch (Query.of(req).stringOrNull('at')) {
        null => null,
        final String at => DateTime.tryParse(at) ?? (throw const BadRequest(reason: 'at must be an ISO-8601 date')),
      },
    );
  }
}

String _entryId(String id) => isUuidV7(id) ? id : throw const BadRequest(reason: 'id must be a UUIDv7');
