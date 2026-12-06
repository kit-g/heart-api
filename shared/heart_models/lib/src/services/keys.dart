import '../models/keys.dart';

abstract interface class KeyService {
  /// Publishes a device, idempotent on its id: one already there is answered as it
  /// is, and `added` says whether this call added it or gave it a place. [signature]
  /// and [vouchedBy] say another device of the owner's vouched for it, and [vouchedBy]
  /// has to be theirs. `waiting` says the account had no place for it. [kind] is kept
  /// from the publish that added the device, and one already there keeps what it said
  /// then.
  Future<({CryptoDevice device, bool added, bool waiting})> publishDevice({
    required String userId,
    required String id,
    required String identityKey,
    required String signingKey,
    required String fallbackKey,
    String? signature,
    String? vouchedBy,
    DeviceKind? kind,
  });

  /// Attaches a vouch to a device of the caller's that already published: [vouchedBy],
  /// another device of theirs in use, signed it. A device is vouched for once; the
  /// same vouch again changes nothing, and `changed` says whether this one did.
  Future<({CryptoDevice device, bool changed})> vouchForDevice({
    required String userId,
    required String deviceId,
    required String vouchedBy,
    required String signature,
  });

  /// [ownerId]'s devices in use and, when [readerId] is [ownerId], those waiting for a
  /// place, the ones removed lately, the day each was last seen and its kind. Throws unless
  /// [readerId] shares keys with them.
  Future<CryptoDevices> getDevices({
    required String readerId,
    required String ownerId,
  });

  /// Stops using a device of the caller's: nothing more is sent to it, and what it
  /// vouched for is vouched for by nobody. [removedBy], a device of the caller's in
  /// use, signed the removal ([signature]) at [signedAt], in seconds since the epoch.
  /// It removes itself, or a device added after it, at once, and one added before it
  /// once it has been in use for a day; until then this throws, saying when. `placed`
  /// says the device removed held a place, rather than waiting for one.
  Future<({bool placed})> removeDevice({
    required String userId,
    required String deviceId,
    required String removedBy,
    required int signedAt,
    required String signature,
  });

  Future<void> replaceFallbackKey({
    required String userId,
    required String deviceId,
    required String key,
  });

  /// Adds single-use keys to a device of the caller's, and answers how many it
  /// holds. Throws if it would hold more than the limit.
  Future<int> addOneTimeKeys({
    required String userId,
    required String deviceId,
    required Map<String, String> keys,
  });

  Future<int> countOneTimeKeys({
    required String userId,
    required String deviceId,
  });

  /// One single-use key from each of [ownerId]'s devices, or only from those of
  /// them [deviceIds] names, none handed out twice. A device with none left answers
  /// its fallback key. A named device that isn't theirs, or is removed, is left out.
  Future<List<CryptoDevice>> claimKeys({
    required String claimerId,
    required String ownerId,
    List<String>? deviceIds,
  });

  /// Sends a sealed item to one device. `delivered` is `false` if this id had
  /// already arrived. `notify` names the account to wake: the recipient's, when this
  /// item arrived and nothing else reached that device in the last minute.
  Future<({bool delivered, String? notify})> enqueue({
    required String userId,
    required String id,
    required String recipientDeviceId,
    required String senderDeviceId,
    required String kind,
    required String content,
  });

  /// Sends several sealed items from one device of the caller's, each to its own
  /// device, in the order given: at least one, each id once ([ArgumentError]
  /// otherwise). Each is taken or refused on its own, and the answer
  /// says which, in that order: `refused` is null for one that was taken or had
  /// already arrived, and `notify` is as [enqueue] answers it. Throws only for the
  /// sending device: one that isn't the caller's, or waits for a place.
  Future<List<({String id, String? refused, String? notify})>> enqueueAll({
    required String userId,
    required String senderDeviceId,
    required List<OutgoingItem> items,
  });

  /// What waits for a device of the caller's, oldest first.
  Future<List<QueuedItem>> getQueue({
    required String userId,
    required String deviceId,
    int limit = 100,
  });

  /// Drops what a device has safely received.
  Future<void> confirm({
    required String userId,
    required String deviceId,
    required List<String> ids,
  });

  /// The account's key backup, or null when it keeps none.
  Future<KeyBackup?> getKeyBackup({required String userId});

  /// Stores [content] as the account's key backup, named [revision], in place of the
  /// one whose revision is [replaces], or as its first when [replaces] is null, and
  /// answers it as `stored`, without its content. The same write again answers what
  /// it stored the first time. When that isn't how things stand, nothing is stored
  /// and `stored` is null: `standing` is the revision of the backup that is there,
  /// or null when the account keeps none.
  Future<({KeyBackup? stored, String? standing})> saveKeyBackup({
    required String userId,
    required String content,
    required String revision,
    String? replaces,
  });

  /// Removes the account's key backup if it is the one named [revision]. Answers the
  /// revision of another that stands in its place, which is left alone, or null when
  /// the account keeps none now.
  Future<String?> deleteKeyBackup({
    required String userId,
    required String revision,
  });

  /// Who to tell when [userId]'s devices change: everyone who shares keys with them.
  Future<List<String>> getKeyPeers({required String userId});
}
