import 'package:heart/core/handler.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart/notifications/topics.dart';
import 'package:logging/logging.dart' as logging;
import 'package:relic/relic.dart';

final _logger = logging.Logger('Keys');

/// [own] tells only the caller's own devices: a device waiting for a place is
/// nothing the people they share keys with send to.
Future<void> _tellPeers(Request req, {bool own = false}) {
  return req.events.publish(
    queueUrl: req.config.eventsQueueUrl,
    message: {'type': 'devices.changed', 'userId': req.userId, if (own) 'own': true},
  );
}

/// A silent push: the recipient's app reads its queue. The item is stored by now and
/// is read on the app's next start anyway, so a push that can't go out doesn't turn
/// a delivered item into an error a sender would retry.
Future<void> _wake(Request req, {required String userId, required String deviceId}) async {
  try {
    await req.events.publish(
      queueUrl: req.config.eventsQueueUrl,
      message: {
        'type': 'push.requested',
        'userId': userId,
        'topic': PushTopic.queueWaiting.key,
        'actorId': req.userId,
        'data': {'deviceId': deviceId},
      },
    );
  } catch (error, stack) {
    _logger.warning('could not wake the device $deviceId', error, stack);
  }
}

/// A device in the path is one of the caller's, by an id it chose, so anything
/// that can't be such an id is no device.
String _deviceId(Request req) {
  return switch (req.rawPathParameters[#deviceId]) {
    final String id when isUuidV7(id) => id.toLowerCase(),
    final id => throw NotFound(type: 'Device', id: '$id'),
  };
}

Future<Model> publishDevice(Request req) async {
  final input = await DevicePublishIn.fromRequest(req);
  final (:device, :added, :waiting) = await req.keyService.publishDevice(
    userId: req.userId,
    id: input.id,
    identityKey: input.identityKey,
    signingKey: input.signingKey,
    fallbackKey: input.fallbackKey,
    signature: input.signature,
    vouchedBy: input.vouchedBy,
    kind: input.kind,
  );
  // a device publishing itself again, as it may on every start, changes nothing; one
  // waiting for a place is told so, and the account's devices are told it asked
  if (added) await _tellPeers(req, own: waiting);
  if (waiting) {
    throw const Conflict(
      code: 'device_waiting',
      reason: 'the account is full: this device waits for a place, and may remove one of its devices',
    );
  }
  return Created(device);
}

Future<CryptoDevice> vouchForDevice(Request req) async {
  final input = await DeviceVouchIn.fromRequest(req);
  final (:device, :changed) = await req.keyService.vouchForDevice(
    userId: req.userId,
    deviceId: _deviceId(req),
    vouchedBy: input.vouchedBy,
    signature: input.signature,
  );
  if (changed) await _tellPeers(req);
  return device;
}

Future<CryptoDevices> getDevices(Request req) async {
  final owner = req.url.queryParameters['userId'] ?? req.userId;
  return req.keyService.getDevices(readerId: req.userId, ownerId: owner);
}

Future<Model> removeDevice(Request req) async {
  final deviceId = _deviceId(req);
  final query = DeviceRemovalQuery.fromRequest(req);
  final (:placed) = await req.keyService.removeDevice(
    userId: req.userId,
    deviceId: deviceId,
    removedBy: query.removedBy,
    signedAt: query.signedAt,
    signature: query.signature,
  );
  await _tellPeers(req, own: !placed);
  throw const NoContent();
}

Future<Model> replaceFallbackKey(Request req) async {
  final input = await FallbackKeyIn.fromRequest(req);
  await req.keyService.replaceFallbackKey(
    userId: req.userId,
    deviceId: _deviceId(req),
    key: input.key,
  );
  throw const NoContent();
}

Future<OneTimeKeyCount> addOneTimeKeys(Request req) async {
  final input = await OneTimeKeysIn.fromRequest(req);
  final count = await req.keyService.addOneTimeKeys(
    userId: req.userId,
    deviceId: _deviceId(req),
    keys: input.keys,
  );
  return OneTimeKeyCount(count);
}

Future<OneTimeKeyCount> countOneTimeKeys(Request req) async {
  final count = await req.keyService.countOneTimeKeys(
    userId: req.userId,
    deviceId: _deviceId(req),
  );
  return OneTimeKeyCount(count);
}

Future<CryptoDevices> claimKeys(Request req) async {
  final owner = req.rawPathParameters[#ownerId]!;
  final input = await ClaimKeysIn.fromRequest(req);
  return CryptoDevices(
    await req.keyService.claimKeys(claimerId: req.userId, ownerId: owner, deviceIds: input.deviceIds),
  );
}

Future<Model> enqueue(Request req) async {
  final input = await EnqueueIn.fromRequest(req);
  final (delivered: _, :notify) = await req.keyService.enqueue(
    userId: req.userId,
    id: input.id,
    recipientDeviceId: input.recipientDeviceId,
    senderDeviceId: input.senderDeviceId,
    kind: input.kind,
    content: input.content,
  );
  if (notify != null) await _wake(req, userId: notify, deviceId: input.recipientDeviceId);
  throw const NoContent();
}

/// Each item is taken or refused on its own, so a device removed since the sender
/// read the list costs the others nothing. A device is woken once, however many of
/// the items are for it.
Future<EnqueuedItems> enqueueAll(Request req) async {
  final input = await EnqueueBatchIn.fromRequest(req);
  final outcomes = await req.keyService.enqueueAll(
    userId: req.userId,
    senderDeviceId: input.senderDeviceId,
    items: input.items,
  );
  final woken = <String>{};
  await [
    for (final (index, outcome) in outcomes.indexed)
      if (outcome.notify case final String userId when woken.add(input.items[index].recipientDeviceId))
        _wake(req, userId: userId, deviceId: input.items[index].recipientDeviceId),
  ].wait;
  return EnqueuedItems([
    for (final outcome in outcomes) EnqueuedItem(outcome.id, refused: outcome.refused),
  ]);
}

Future<QueuedItems> getQueue(Request req) async {
  final query = QueueQuery.fromRequest(req);
  return QueuedItems(await req.keyService.getQueue(userId: req.userId, deviceId: query.deviceId));
}

Future<Model> confirmQueued(Request req) async {
  final input = await QueueConfirmIn.fromRequest(req);
  await req.keyService.confirm(userId: req.userId, deviceId: input.deviceId, ids: input.ids);
  throw const NoContent();
}

/// The account's backup, to any device signed in to it: a new device has nothing but
/// the sign-in and the recovery key, which never comes here.
Future<KeyBackup> getKeyBackup(Request req) async {
  return switch (await req.keyService.getKeyBackup(userId: req.userId)) {
    final backup? => backup,
    null => throw NotFound(type: 'Key backup', id: req.userId),
  };
}

/// Another backup standing where this one expected its own.
Conflict _backupChanged(String standing) {
  return Conflict(
    code: 'backup_changed',
    reason: 'another backup stands in place of the one named: read it again',
    payload: {'revision': standing},
  );
}

Future<KeyBackup> saveKeyBackup(Request req) async {
  final input = await KeyBackupIn.fromRequest(req);
  final saved = await req.keyService.saveKeyBackup(
    userId: req.userId,
    content: input.content,
    revision: input.revision,
    replaces: input.replaces,
  );
  return switch (saved) {
    (stored: final backup?, standing: _) => backup,
    (stored: null, standing: final String standing) => throw _backupChanged(standing),
    _ => throw const Conflict(
      code: 'no_backup',
      reason: 'the account keeps no backup to replace: it was turned off',
    ),
  };
}

/// Gone already is as good as turned off, so only another backup standing refuses.
Future<Model> deleteKeyBackup(Request req) async {
  final query = KeyBackupQuery.fromRequest(req);
  final standing = await req.keyService.deleteKeyBackup(userId: req.userId, revision: query.revision);
  if (standing != null) throw _backupChanged(standing);
  throw const NoContent();
}
