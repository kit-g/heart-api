import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'wire.dart';

void main() {
  final at = DateTime.utc(2026, 11, 1, 9, 30);

  group('keys', () {
    final row = {
      'id': 'd1',
      'user_id': 'u1',
      'identity_key': 'i',
      'signing_key': 's',
      'fallback_key': 'f',
      'signature': 'sig',
      'vouched_by': 'd0',
      'created_at': at,
      'key_id': 'k1',
      'key': 'one-time',
    };

    test('CryptoDevices round-trips', () {
      expectRoundTrip(
        CryptoDevices([CryptoDevice.fromRow(row)]),
        CryptoDevices.fromJson,
      );
    });

    test(
      'CryptoDevices reads what a claim answers, from the rows the API reads',
      () {
        final read = CryptoDevices.fromJson(
          wire(
            CryptoDevices([
              CryptoDevice.fromRow(row),
              CryptoDevice.fromRow({
                ...row,
                'id': 'd2',
                'signature': null,
                'vouched_by': null,
                'key_id': null,
                'key': null,
              }),
            ]),
          ),
        );
        expect(read.devices.map((device) => device.id), ['d1', 'd2']);
        expect(read.devices.first.oneTimeKey, 'one-time');
        expect(read.devices.last.oneTimeKey, isNull);
        expect(read.devices.first.createdAt, at);
        expect(read.removed, isEmpty);
        expect(wire(read), isNot(contains('removed')));
      },
    );

    test(
      'a device says the day it was last seen, and the waiting ones come apart',
      () {
        final seen = CryptoDevice.fromRow({
          ...row,
          'seen_on': DateTime(2026, 11, 26),
        });
        final waits = CryptoDevice.fromRow({...row, 'id': 'd4'});
        final listed = CryptoDevices([seen], waiting: [waits]);
        expectRoundTrip(listed, CryptoDevices.fromJson);
        // ignore: avoid_dynamic_calls
        expect(
          (wire(listed)['devices'] as List).single['lastSeenOn'],
          '2026-11-26',
        );

        final read = CryptoDevices.fromJson(wire(listed));
        expect(read.devices.single.lastSeenOn, DateTime.utc(2026, 11, 26));
        expect(read.waiting.single.id, 'd4');
        expect(read.waiting.single.lastSeenOn, isNull);
      },
    );

    test('a device says what kind it is, and one this build does not know reads as none', () {
      final tablet = CryptoDevice.fromRow({...row, 'kind': 'android_tablet'});
      expect(tablet.kind, DeviceKind.androidTablet);
      expect(wire(tablet)['kind'], 'android_tablet');
      expect(
        CryptoDevice.fromJson(wire(tablet)).kind,
        DeviceKind.androidTablet,
      );

      expect(wire(CryptoDevice.fromRow(row)), isNot(contains('kind')));
      expect(
        CryptoDevice.fromJson(wire(CryptoDevice.fromRow(row))).kind,
        isNull,
      );

      final newer = CryptoDevices.fromJson({
        'devices': [
          {...wire(tablet), 'kind': 'watch'},
        ],
      });
      expect(
        (newer.devices.single.id, newer.devices.single.kind),
        ('d1', null),
      );

      expect(DeviceKind.values.map((kind) => kind.value), [
        'iphone',
        'ipad',
        'android_phone',
        'android_tablet',
      ]);
      expect(DeviceKind.fromString('ipad'), DeviceKind.ipad);
      expect(() => DeviceKind.fromString('iPad'), throwsArgumentError);
    });

    test('CryptoDevices carries the removed ones apart, saying when and by which device', () {
      final gone = CryptoDevice.fromRow({
        ...row,
        'id': 'd3',
        'removed_at': at,
        'removed_by': 'd1',
      });
      final listed = CryptoDevices(
        [CryptoDevice.fromRow(row)],
        removed: [gone],
      );
      expectRoundTrip(listed, CryptoDevices.fromJson);

      final read = CryptoDevices.fromJson(wire(listed));
      expect(read.devices.map((device) => device.id), ['d1']);
      expect(read.devices.single.removedAt, isNull);
      expect(read.removed.single.id, 'd3');
      expect(read.removed.single.removedAt, at);
      expect(read.removed.single.removedBy, 'd1');
    });

    final item = QueuedItem.fromRow({
      'id': 'q1',
      'recipient_device_id': 'd1',
      'sender_device_id': 'd2',
      'sender_user_id': 'u2',
      'kind': 'key',
      'content': 'sealed',
      'created_at': at,
    });

    test(
      'QueuedItems round-trips',
      () => expectRoundTrip(QueuedItems([item]), QueuedItems.fromJson),
    );

    test(
      'a key backup reads with its content, and without it as a write answers',
      () {
        final stored = KeyBackup.fromRow({
          'content': 'sealed',
          'revision': 'r1',
          'updated_at': at,
        });
        expectRoundTrip(stored, KeyBackup.fromJson);
        expect(wire(stored), {
          'content': 'sealed',
          'revision': 'r1',
          'updatedAt': '2026-11-01T09:30:00.000Z',
        });

        final written = KeyBackup.fromRow({'revision': 'r2', 'updated_at': at});
        expect(wire(written), {
          'revision': 'r2',
          'updatedAt': '2026-11-01T09:30:00.000Z',
        });
        expect(KeyBackup.fromJson(wire(written)).content, isNull);
        expect(KeyBackup.maxLength, 1024 * 1024);
      },
    );

    test('EnqueuedItems says which of several items were taken, and why the others were not', () {
      const answered = EnqueuedItems([
        EnqueuedItem('q1'),
        EnqueuedItem('q2', refused: EnqueuedItem.forbidden),
        EnqueuedItem('q3', refused: EnqueuedItem.queueFull),
      ]);
      expect(wire(answered), {
        'items': [
          {'id': 'q1', 'queued': true},
          {'id': 'q2', 'queued': false, 'code': 'forbidden'},
          {'id': 'q3', 'queued': false, 'code': 'queue_full'},
        ],
      });

      final read = EnqueuedItems.fromJson(wire(answered));
      expect(read.items.map((item) => (item.id, item.queued, item.refused)), [
        ('q1', true, null),
        ('q2', false, 'forbidden'),
        ('q3', false, 'queue_full'),
      ]);
      expect(read.refused.map((item) => item.id), ['q2', 'q3']);
      expect(
        EnqueuedItem.fromJson({
          'id': 'q4',
          'queued': false,
          'code': 'something_new',
        }).queued,
        isFalse,
        reason: 'a reason this build does not know is still a refusal',
      );
      expect(
        EnqueuedItem.fromJson({'id': 'q5', 'queued': false}).queued,
        isFalse,
        reason: 'queued is what the server said, with a code or without',
      );
    });

    test('a queued item names the account that sent it', () {
      expect(item.senderUserId, 'u2');
      expect(item.toMap()['senderUserId'], 'u2');
    });

    test(
      'QueuedItems reads the queue the API sends, a kind it does not know too',
      () {
        final read = QueuedItems.fromJson({
          'items': [
            {
              'id': 'q1',
              'recipientDeviceId': 'd1',
              'kind': 'something_new',
              'content': 'sealed',
              'createdAt': '2026-11-01T09:30:00.000Z',
            },
          ],
        });
        expect(read.items.single.kind, 'something_new');
        expect(read.items.single.senderDeviceId, isNull);
        expect(read.items.single.senderUserId, isNull);
        expect(read.items.single.createdAt, at);
      },
    );

    test(
      'OneTimeKeyCount round-trips',
      () => expectRoundTrip(const OneTimeKeyCount(12), OneTimeKeyCount.fromJson),
    );

    test(
      'OneTimeKeyCount reads the API body',
      () => expect(OneTimeKeyCount.fromJson({'count': 0}).count, 0),
    );
  });
}
