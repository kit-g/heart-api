part of 'inputs.dart';

const _maxPublicKey = 128;

/// `POST /keys/devices`. `kind` is optional, and one of a few words: a build from
/// before it says none, and nothing finer than the kind may arrive.
class DevicePublishIn {
  final String id;
  final String identityKey;
  final String signingKey;
  final String fallbackKey;
  final String? signature;
  final String? vouchedBy;
  final DeviceKind? kind;

  const new _({
    required this.id,
    required this.identityKey,
    required this.signingKey,
    required this.fallbackKey,
    this.signature,
    this.vouchedBy,
    this.kind,
  });

  static Future<DevicePublishIn> fromRequest(Request req) async {
    final json = await req.json();
    final id = json.string('id');
    if (!isUuidV7(id)) throw const BadRequest(reason: 'id must be a UUIDv7');
    // a vouch is a device and its signature, or nothing: either one alone would
    // show a device as vouched for when nobody signed
    final (signature, vouchedBy) = switch ((json.stringOrNull('signature', maxLength: 256), json['vouchedBy'])) {
      (null, null) => (null, null),
      (final String signature, final String device) when isUuidV7(device) => (signature, device),
      _ => throw const BadRequest(reason: 'a vouch is a signature and the id of the device that made it'),
    };
    return DevicePublishIn._(
      id: id,
      identityKey: json.string('identityKey', maxLength: _maxPublicKey),
      signingKey: json.string('signingKey', maxLength: _maxPublicKey),
      fallbackKey: json.string('fallbackKey', maxLength: _maxPublicKey),
      signature: signature,
      vouchedBy: vouchedBy,
      kind: switch (json['kind']) {
        null => null,
        final String kind => switch (DeviceKind.tryParse(kind)) {
          final kind? => kind,
          null => throw _unknownKind,
        },
        _ => throw _unknownKind,
      },
    );
  }

  static final _unknownKind = BadRequest(
    code: 'unknown_device_kind',
    reason: 'kind must be one of ${DeviceKind.values.map((kind) => kind.value).join(', ')}',
  );
}

/// `PUT /keys/devices/:deviceId/fallback` — `{key}`.
class FallbackKeyIn {
  final String key;

  const new _(this.key);

  static Future<FallbackKeyIn> fromRequest(Request req) async {
    return FallbackKeyIn._((await req.json()).string('key', maxLength: _maxPublicKey));
  }
}

/// `PUT /keys/devices/:deviceId/vouch` — `{vouchedBy, signature}`, both required.
class DeviceVouchIn {
  final String vouchedBy;
  final String signature;

  const new _({required this.vouchedBy, required this.signature});

  static Future<DeviceVouchIn> fromRequest(Request req) async {
    final json = await req.json();
    final vouchedBy = json.string('vouchedBy');
    if (!isUuidV7(vouchedBy)) throw const BadRequest(reason: 'vouchedBy must be a device id');
    return DeviceVouchIn._(vouchedBy: vouchedBy, signature: json.string('signature', maxLength: 256));
  }
}

/// `DELETE /keys/devices/:deviceId?removedBy=&signedAt=&signature=` — the device
/// asking, when it signed, in seconds since the epoch, and its signature over the
/// removal, all three required. A `+` a client left unescaped arrives as a space,
/// which base64 never holds, so it reads as the `+` it was.
class DeviceRemovalQuery {
  /// The year 5138, in seconds: anything later is milliseconds sent as seconds.
  static const _maxSignedAt = 100000000000;

  final String removedBy;
  final int signedAt;
  final String signature;

  const new _({required this.removedBy, required this.signedAt, required this.signature});

  factory fromRequest(Request req) {
    final query = req.url.queryParameters;
    return switch ((query['removedBy'], int.tryParse(query['signedAt'] ?? ''), query['signature'])) {
      (final String by, final int at, final String signature)
          when isUuidV7(by) && at >= 0 && at < _maxSignedAt && signature.isNotEmpty && signature.length <= 256 =>
        DeviceRemovalQuery._(removedBy: by.toLowerCase(), signedAt: at, signature: signature.replaceAll(' ', '+')),
      _ => throw const BadRequest(
        reason: 'a removal is signed by removedBy, a device id, at signedAt, in seconds, with its signature',
      ),
    };
  }
}

/// `POST /keys/devices/:deviceId/one-time-keys` — `{keys: [{id, key}]}`, no more at
/// once than a device can hold. A list, not a map of id to key: a random id would
/// be a field name, which the health guard reads (`docs/2026-11-01.coaching.md`).
class OneTimeKeysIn {
  final Map<String, String> keys;

  const new _(this.keys);

  static Future<OneTimeKeysIn> fromRequest(Request req) async {
    const invalid = BadRequest(reason: 'keys must be a list of {id, key}, at most 50, each id once');
    final json = await req.json();
    final list = switch (json['keys']) {
      final List list when list.isNotEmpty && list.length <= 50 => list,
      _ => throw invalid,
    };
    final keys = <String, String>{};
    for (final entry in list) {
      switch (entry) {
        case {'id': final String id, 'key': final String public}
            when id.isNotEmpty &&
                id.length <= 64 &&
                public.isNotEmpty &&
                public.length <= _maxPublicKey &&
                !keys.containsKey(id):
          keys[id] = public;
        default:
          throw invalid;
      }
    }
    return OneTimeKeysIn._(keys);
  }
}

/// `POST /keys/claims/:ownerId` — `{deviceIds?}`: keys only from those devices of
/// the owner's. No `deviceIds`, or no body at all, which the route never read
/// before, takes one from each. An empty body is read by its text, whatever its
/// content type says, since a server can't tell a length of 0 from an unknown one.
class ClaimKeysIn {
  final List<String>? deviceIds;

  const new _(this.deviceIds);

  static Future<ClaimKeysIn> fromRequest(Request req) async {
    final text = await req.readAsString();
    if (text.trim().isEmpty) return const ClaimKeysIn._(null);
    if (req.body.bodyType?.mimeType != .json) {
      throw const UnsupportedMediaType(reason: 'expected an application/json request body');
    }
    final json = switch (jsonDecode(text)) {
      final Map json => json,
      _ => throw const BadRequest(reason: 'expected a JSON object'),
    };
    rejectHealthFields(json);
    return switch (json['deviceIds']) {
      null => const ClaimKeysIn._(null),
      final List ids when ids.isNotEmpty && ids.length <= 10 && ids.every((id) => id is String && isUuidV7(id)) =>
        ClaimKeysIn._({for (final id in ids.cast<String>()) id.toLowerCase()}.toList()),
      _ => throw const BadRequest(reason: 'deviceIds must list one to ten device ids'),
    };
  }
}

/// `POST /keys/queue` — one sealed item for one device.
class EnqueueIn {
  final String id;
  final String recipientDeviceId;
  final String senderDeviceId;
  final String kind;
  final String content;

  const new _({
    required this.id,
    required this.recipientDeviceId,
    required this.senderDeviceId,
    required this.kind,
    required this.content,
  });

  static Future<EnqueueIn> fromRequest(Request req) async {
    final json = await req.json();
    String device(String field) {
      final id = json.string(field);
      if (!isUuidV7(id)) throw BadRequest(reason: '$field must be a device id');
      return id;
    }

    final id = json.string('id');
    if (!isUuidV7(id)) throw const BadRequest(reason: 'id must be a UUIDv7');
    final kind = json.string('kind');
    if (!_snakeWord.hasMatch(kind)) throw const BadRequest(reason: 'kind must be a snake_case word');
    // A string and nothing else, so nothing readable can ride in structure.
    final content = switch (json['content']) {
      final String content when content.isNotEmpty && content.length <= 1024 && _storable(content) => content,
      _ => throw const BadRequest(reason: 'content must be text of at most 1 KB'),
    };
    // In lower case, as the server lists them: the wake names the device, and the
    // app compares that with its own id.
    return EnqueueIn._(
      id: id.toLowerCase(),
      recipientDeviceId: device('recipientDeviceId').toLowerCase(),
      senderDeviceId: device('senderDeviceId').toLowerCase(),
      kind: kind,
      content: content,
    );
  }
}

/// `POST /keys/queue/batch` — `{senderDeviceId, items: [{id, recipientDeviceId, kind,
/// content}]}`: each item as `POST /keys/queue` takes one, from one device.
class EnqueueBatchIn {
  /// More than a share needs: two accounts hold twenty devices between them.
  static const maxItems = 50;

  final String senderDeviceId;
  final List<OutgoingItem> items;

  const new _({required this.senderDeviceId, required this.items});

  static Future<EnqueueBatchIn> fromRequest(Request req) async {
    const invalid = BadRequest(
      reason: 'items must be a list of one to $maxItems of {id, recipientDeviceId, kind, content}, each id once',
    );
    final json = await req.json();
    final senderDeviceId = json.string('senderDeviceId');
    if (!isUuidV7(senderDeviceId)) throw const BadRequest(reason: 'senderDeviceId must be a device id');
    final list = switch (json['items']) {
      final List list when list.isNotEmpty && list.length <= maxItems => list,
      _ => throw invalid,
    };
    final items = <String, OutgoingItem>{};
    for (final entry in list) {
      switch (entry) {
        // content is a string and nothing else, so nothing readable can ride in structure
        case {
              'id': final String id,
              'recipientDeviceId': final String to,
              'kind': final String kind,
              'content': final String content,
            }
            when isUuidV7(id) &&
                isUuidV7(to) &&
                _snakeWord.hasMatch(kind) &&
                content.isNotEmpty &&
                content.length <= 1024 &&
                _storable(content) &&
                !items.containsKey(id.toLowerCase()):
          items[id.toLowerCase()] = (
            id: id.toLowerCase(),
            recipientDeviceId: to.toLowerCase(),
            kind: kind,
            content: content,
          );
        default:
          throw invalid;
      }
    }
    return EnqueueBatchIn._(senderDeviceId: senderDeviceId.toLowerCase(), items: items.values.toList());
  }
}

/// `PUT /keys/backup` — `{content, revision, replaces?}`: the sealed backup, the id
/// the device gives this version, and the revision of the one it replaces, absent
/// for the account's first.
class KeyBackupIn {
  final String content;
  final String revision;
  final String? replaces;

  const new _({required this.content, required this.revision, this.replaces});

  static Future<KeyBackupIn> fromRequest(Request req) async {
    final json = await req.json();
    // A string and nothing else, so nothing readable can ride in structure. Counted
    // as the database counts it, and without the NUL it can't store.
    final content = switch (json['content']) {
      final String content
          when content.isNotEmpty && content.runes.length <= KeyBackup.maxLength && _storable(content) =>
        content,
      final String content when content.runes.length > KeyBackup.maxLength => throw const BadRequest(
        code: 'backup_too_large',
        reason: 'a key backup is at most ${KeyBackup.maxLength} characters',
      ),
      _ => throw const BadRequest(reason: 'content must be text'),
    };
    final revision = switch (json['revision']) {
      final String revision when isUuidV7(revision) => revision.toLowerCase(),
      _ => throw const BadRequest(reason: 'revision must be a UUIDv7 the device makes for this version'),
    };
    return KeyBackupIn._(
      content: content,
      revision: revision,
      replaces: switch (json['replaces']) {
        null => null,
        final String replaced when isUuidV7(replaced) && replaced.toLowerCase() != revision => replaced.toLowerCase(),
        _ => throw const BadRequest(reason: 'replaces must be the revision of the backup this one replaces'),
      },
    );
  }
}

/// `DELETE /keys/backup` — `?revision=`, the backup being turned off.
class KeyBackupQuery {
  final String revision;

  const new _(this.revision);

  factory fromRequest(Request req) {
    return switch (req.url.queryParameters['revision']) {
      final String revision when isUuidV7(revision) => KeyBackupQuery._(revision.toLowerCase()),
      _ => throw const BadRequest(reason: 'revision must be the revision of the backup to turn off'),
    };
  }
}

/// `GET /keys/queue` — `?deviceId=`, a device of the caller's.
class QueueQuery {
  final String deviceId;

  const new _(this.deviceId);

  factory fromRequest(Request req) {
    return switch (req.url.queryParameters['deviceId']) {
      final String id when isUuidV7(id) => QueueQuery._(id),
      _ => throw const BadRequest(reason: 'deviceId must be a device id'),
    };
  }
}

/// `POST /keys/queue/confirmations` — `{deviceId, ids}`.
class QueueConfirmIn {
  final String deviceId;
  final List<String> ids;

  const new _({required this.deviceId, required this.ids});

  static Future<QueueConfirmIn> fromRequest(Request req) async {
    final json = await req.json();
    final deviceId = json.string('deviceId');
    if (!isUuidV7(deviceId)) throw const BadRequest(reason: 'deviceId must be a device id');
    return switch (json['ids']) {
      final List ids when ids.length <= 500 && ids.every((id) => id is String && isUuidV7(id)) => QueueConfirmIn._(
        deviceId: deviceId,
        ids: ids.cast<String>(),
      ),
      _ => throw const BadRequest(reason: 'ids must be a list of at most 500 item ids'),
    };
  }
}
