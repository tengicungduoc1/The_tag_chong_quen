import 'dart:convert';

import 'package:chong_quen/offline_inventory.dart';
import 'package:chong_quen/service.dart';
import 'package:chong_quen/tag_radio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vn.chongquen/nearby');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'Mở lại Android dùng quyền đã lưu để đọc và bíp, không áp cấu hình',
    () async {
      const owner = '3a636a7d-775b-445c-ae60-eb7f6129da11';
      const tag = '4a636a7d-775b-445c-ae60-eb7f6129da11';
      const group = '5a636a7d-775b-445c-ae60-eb7f6129da11';
      const peer = '6a636a7d-775b-445c-ae60-eb7f6129da11';
      const id = 'CQ-1234567890ABCDEF';
      const cap = '11111111111111111111111111111111';
      const key = '22222222222222222222222222222222';
      final at = DateTime.utc(2026, 12, 1, 8);
      final session = Session(
        'access-not-for-storage',
        'refresh-A',
        at,
        owner,
        'a@example.test',
        name: 'A',
      );
      final Inventory inventory = (
        groups: [
          <String, dynamic>{
            'id': group,
            'name': 'Đi học',
            'enabled': true,
            'is_default': false,
          },
        ],
        tags: [
          <String, dynamic>{
            'id': tag,
            'ble_id': id,
            'desired_version': 2,
            'applied_version': 2,
            'name': 'Ví',
            'group_id': group,
          },
          <String, dynamic>{'id': peer, 'name': 'Balo', 'group_id': group},
        ],
        observations: <RowData>[],
      );
      final profile = TagProfile.parse({
        'ble_id': id,
        'token': cap,
        'desired_version': 2,
        'config': '02000000${key}03000001',
        'members': [
          {'id': tag, 'slot': 0},
          {'id': peer, 'slot': 1},
        ],
      });
      String? disk;
      OfflineInventoryStore app() => OfflineInventoryStore(
        read: () async => disk,
        write: (value) async {
          disk = value;
        },
      );
      await app().save(session, inventory, {
        tag: (profile: profile, at: at),
      }, at);
      final stored = jsonDecode(disk!) as Map;
      expect(stored['owner'], owner);
      for (final secret in [key, cap, 'refresh-A', 'access-not-for-storage']) {
        expect(disk, isNot(contains(secret)));
      }
      final reinstalled = app();
      final now = at.add(const Duration(minutes: 15));
      expect(await reinstalled.load('refresh-B', now), isNull);
      expect(await reinstalled.load(null, now), isNull);
      expect(
        await reinstalled.load('refresh-A', at.add(const Duration(days: 1))),
        isNull,
      );
      final copy = await reinstalled.load('refresh-A', now);
      expect(copy, isNotNull);
      expect(copy!.owner, owner);
      expect(copy.data.tags.first['name'], 'Ví');
      final operations = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'tagExchange');
        expect(call.arguments['handle'], 'selected');
        expect(
          call.arguments['payload'],
          Uint8List.fromList([
            0x8b,
            0x13,
            0xbf,
            0x1a,
            0x32,
            0x9a,
            0x79,
            0x79,
            0x84,
            0x85,
            0x5f,
            0xdf,
            0x81,
            0xa8,
            0x2f,
            0xa6,
          ]),
        );
        final command = call.arguments['command'] as int;
        operations.add(command);
        return command == 0x12
            ? Uint8List.fromList([1])
            : Uint8List.fromList([2, 0, 0, 0, 3, 0, 0, 0, 19]);
      });
      final local = copy.grants[tag]!.profile;
      expect(
        (await TagRadio.read('selected', tag, local))!.members[peer],
        SeenByTag.seen,
      );
      await TagRadio.ring('selected', local);
      await expectLater(
        TagRadio.apply('selected', local),
        throwsFormatException,
      );
      expect(operations, [0x11, 0x12]);
      final nextDay = at.add(const Duration(days: 1));
      await reinstalled.save(session, inventory, copy.grants, nextDay);
      expect((await app().load('refresh-A', nextDay))!.grants, isEmpty);
      await reinstalled.clear();
      expect(await app().load('refresh-A', now), isNull);
    },
  );
}
