// Run with the three public test defines documented in client/README.md.
import 'dart:async';
import 'dart:convert';

import 'package:chong_quen/inventory.dart';
import 'package:chong_quen/login_android.dart' as platform;
import 'package:chong_quen/main.dart';
import 'package:chong_quen/offline_inventory.dart';
import 'package:chong_quen/service.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('Kho giữ thao tác khi Data API hỏng và phục hồi từng danh sách', (
    t,
  ) async {
    const config = Config.environment();
    expect(config.url, 'https://ordinary-check.invalid');
    // ignore: invalid_use_of_visible_for_testing_member
    FlutterSecureStorage.setMockInitialValues({});
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    const owner = 'b0000000-0000-4000-8000-000000000001';
    const fallback = 'b0000000-0000-4000-8000-000000000002';
    const created = 'b0000000-0000-4000-8000-000000000003';
    const tag = 'b0000000-0000-4000-8000-000000000004';
    var phase = 0, groupSaved = false;
    var name = 'Ví da';
    Completer<http.Response>? nextGroupRead;
    final writes = <String>[];
    http.Response json(Object? body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    http.Response outage() => json({'code': 'PGRST002'}, 503);
    final api = MockClient((request) async {
      expect(request.url.host, 'ordinary-check.invalid');
      final path = request.url.path;
      if (path == '/auth/v1/token') {
        return json({
          'access_token': 'test-access',
          'refresh_token': 'rotated',
          'expires_in': 3600,
          'user': {'id': owner},
        });
      }
      expect(
        request.headers.entries
            .singleWhere((e) => e.key.toLowerCase() == 'authorization')
            .value,
        'Bearer test-access',
      );
      switch (path) {
        case '/rest/v1/cq_groups':
          if (request.method == 'POST') {
            expect(phase, 1);
            expect(jsonDecode(request.body), {
              'name': 'Đi học',
              'enabled': false,
            });
            groupSaved = true;
            writes.add('groups');
            return json([
              {'id': created},
            ], 201);
          }
          if (nextGroupRead case final held?) {
            nextGroupRead = null;
            return held.future;
          }
          if (phase == 0 || phase == 3) return outage();
          return json([
            {
              'id': fallback,
              'name': 'Chưa phân nhóm',
              'enabled': false,
              'is_default': true,
            },
            if (groupSaved)
              {
                'id': created,
                'name': 'Đi học',
                'enabled': false,
                'is_default': false,
              },
          ]);
        case '/rest/v1/cq_tags':
          return phase != 2
              ? outage()
              : json([
                  {
                    'id': tag,
                    'name': name,
                    'group_id': fallback,
                    'ble_id': 'CQ-1234567890ABCDEF',
                    'desired_version': 1,
                    'applied_version': 1,
                    'tx_power': 1,
                    'revoked_at': null,
                  },
                ]);
        case '/rest/v1/cq_observations':
          return outage();
        case '/rest/v1/rpc/cq_edit_tag':
          expect(request.method, 'POST');
          expect(jsonDecode(request.body), {
            'p_tag_id': tag,
            'p_name': 'Ví đi học',
            'p_group_id': fallback,
          });
          name = 'Ví đi học';
          writes.add('tags');
          return http.Response('', 204);
        default:
          fail('Unexpected app route: $path');
      }
    });
    const queue = MethodChannel('vn.chongquen/history_queue');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(queue, (_) async => []);
    addTearDown(() => messenger.setMockMethodCallHandler(queue, null));
    Future<void> tap(Finder finder) async {
      expect(finder.hitTestable(), findsOneWidget);
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    Future<void> tab(String label) => tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      ),
    );

    await platform.saveRefresh(config, 'test-refresh');
    await http.runWithClient(() async {
      await t.pumpWidget(const MyApp());
      await t.pumpAndSettle();
      final create = find.widgetWithText(FilledButton, 'Tạo nhóm');
      expect(create.hitTestable(), findsOneWidget);
      expect(t.widget<FilledButton>(create).onPressed, isNull);
      expect(find.textContaining('PGRST002'), findsOneWidget);
      expect(find.text('Chưa có nhóm chống quên'), findsNothing);

      await tab('Thẻ thường');
      final add = find.widgetWithText(FilledButton, 'Thêm thẻ');
      expect(add.hitTestable(), findsOneWidget);
      expect(t.widget<FilledButton>(add).onPressed, isNull);
      expect(find.text('Tìm thẻ ở gần').hitTestable(), findsOneWidget);
      expect(find.text('Chưa có thẻ thường'), findsNothing);
      expect(writes, isEmpty);

      phase = 1;
      await tab('Nhóm');
      await tap(find.byTooltip('Làm mới'));
      await tap(create);
      await t.enterText(find.byType(TextFormField), ' Đi học ');
      await t.pump();
      await tap(
        find.descendant(of: find.byType(AlertDialog), matching: create),
      );
      expect(writes, ['groups']);
      expect(find.text('Đi học'), findsOneWidget);
      expect(
        find.textContaining('Không tải được danh sách thẻ'),
        findsOneWidget,
      );

      phase = 2;
      await tab('Thẻ thường');
      await tap(find.byTooltip('Làm mới'));
      expect(t.widget<FilledButton>(add).onPressed, isNotNull);
      await tap(find.byTooltip('Quản lý Ví da'));
      await t.enterText(find.byType(TextFormField), 'Ví đi học');
      await t.pump();
      await tap(find.widgetWithText(FilledButton, 'Lưu'));
      expect(writes, ['groups', 'tags']);
      expect(find.text('Ví đi học'), findsOneWidget);

      // Refreshes can overlap (e.g. sync and a group save). Older denials matter too.
      await tab('Nhóm');
      final old = Completer<http.Response>();
      nextGroupRead = old;
      await t.tap(find.byTooltip('Làm mới'));
      for (var i = 0; i < 10 && nextGroupRead != null; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(nextGroupRead, isNull);
      phase = 3;
      unawaited(t.widget<InventoryView>(find.byType(InventoryView)).onReload());
      await t.pumpAndSettle();
      expect(find.text('Đi học'), findsOneWidget);
      old.complete(json({'code': '42501'}, 403));
      await t.pumpAndSettle();
      expect(find.text('Đi học'), findsNothing);
      expect(find.textContaining('không có quyền đọc'), findsOneWidget);
      expect(await platform.readOffline(config), isNull);
      await tap(find.byTooltip('Làm mới'));
      expect(find.textContaining('không có quyền đọc'), findsOneWidget);
      expect(t.widget<FilledButton>(create).onPressed, isNull);

      phase = 2;
      await tap(find.byTooltip('Làm mới'));
      expect(find.text('Đi học'), findsOneWidget);
      expect(t.widget<FilledButton>(create).onPressed, isNotNull);

      // A new group/tag snapshot cannot extend the expiry of an old report list.
      final now = DateTime.now();
      final oldAt = now
          .subtract(const Duration(hours: 11))
          .toUtc()
          .toIso8601String();
      final disk = jsonDecode((await platform.readOffline(config))!) as RowData;
      final report = {'id': 'previous-report'};
      await platform.saveOffline(
        config,
        jsonEncode({
          ...disk,
          'at': oldAt,
          'observations_at': oldAt,
          'history_at': oldAt,
          'observations': [report],
          'history': [report],
        }),
      );
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(const MyApp());
      await t.pumpAndSettle();
      final store = OfflineInventoryStore(
        read: () => platform.readOffline(config),
        write: (value) => platform.saveOffline(config, value),
      );
      final recent = await store.load(
        'rotated',
        now.add(const Duration(minutes: 30)),
      );
      expect(recent!.data.observations, [report]);
      expect(recent.history, [report]);
      final expired = await store.load(
        'rotated',
        now.add(const Duration(hours: 2)),
      );
      expect(expired!.data.groups, isNotEmpty);
      expect(expired.data.observations, isEmpty);
      expect(expired.history, isEmpty);
      expect(t.takeException(), isNull);
    }, () => api);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'Màn thật đọc và đồng bộ đúng một thẻ; mở lại ngoại tuyến chỉ đọc/bíp',
    (t) async {
      const config = Config.environment();
      expect(config.url, 'https://ordinary-check.invalid');
      // ignore: invalid_use_of_visible_for_testing_member
      FlutterSecureStorage.setMockInitialValues({});
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      expect(platform.supportsLogin, isTrue);
      const owner = 'a0000000-0000-4000-8000-000000000001';
      const group = 'a0000000-0000-4000-8000-000000000002';
      const tag = 'a0000000-0000-4000-8000-000000000003';
      const peer = 'a0000000-0000-4000-8000-000000000004';
      const tagBle = 'CQ-1234567890ABCDEF', peerBle = 'CQ-FEDCBA0987654321';
      const token = '11111111111111111111111111111111';
      final evidence =
          '4351523100000001010000000200000002000000e803000003000200${'00' * 64}';
      RowData? saved;
      var delivered = false, transferred = false;
      var online = true, applied = 1, denyGroupRead = false;
      Completer<void>? holdScan, holdAck;
      Completer<http.Response>? nextPeerContext;
      var denyPeerContext = false, seePeer = true;
      var targetIds = [tagBle];
      final obtainedAt = DateTime.now();
      var now = obtainedAt;
      final cloud = <String>[], radio = <int>[];
      RowData contextFor(String id) => {
        'ble_id': id,
        'token': token,
        'desired_version': 2,
        'config': '020000000000000000000000000000000000000000000001',
        'members': [],
      };
      http.Response json(Object? value) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
      final api = MockClient((request) async {
        expect(request.url.host, 'ordinary-check.invalid');
        final path = request.url.path;
        cloud.add(path);
        if (!online) {
          expect(path, '/auth/v1/token');
          return http.Response('', 503);
        }
        if (path == '/auth/v1/token') {
          expect(request.url.queryParameters['grant_type'], 'refresh_token');
          return json({
            'access_token': 'test-access',
            'refresh_token': 'test-rotated',
            'expires_in': 3600,
            'user': {'id': owner},
          });
        }
        expect(
          request.headers.entries
              .singleWhere((e) => e.key.toLowerCase() == 'authorization')
              .value,
          'Bearer test-access',
        );
        if (denyGroupRead) {
          return http.Response('', path == '/rest/v1/cq_groups' ? 403 : 503);
        }
        switch (path) {
          case '/rest/v1/cq_groups':
            return json([
              {
                'id': group,
                'name': 'Chưa phân nhóm',
                'enabled': false,
                'is_default': true,
              },
            ]);
          case '/rest/v1/cq_tags':
            return json([
              {
                'id': tag,
                'name': 'Ví đi học',
                'group_id': group,
                'ble_id': tagBle,
                'tx_power': 1,
                'desired_version': 2,
                'applied_version': applied,
              },
              {
                'id': peer,
                'name': 'Balo',
                'group_id': group,
                'ble_id': peerBle,
                'tx_power': 1,
                'desired_version': 2,
                'applied_version': 1,
              },
            ]);
          case '/rest/v1/cq_observations':
            return json([]);
          case '/rest/v1/cq4_history':
            return json(
              delivered
                  ? [
                      {
                        'observer_id': tag,
                        'boot': 1,
                        'seq': 2,
                        'uptime_ms': 1000,
                        'membership_mask': 3,
                        'missing_mask': 2,
                        'members': [
                          {'id': tag, 'slot': 0},
                          {'id': peer, 'slot': 1},
                        ],
                        'received_at': '2026-12-01T00:00:00Z',
                      },
                    ]
                  : [],
            );
          case '/rest/v1/rpc/cq4_context':
            final id = (jsonDecode(request.body) as Map)['p_tag_id'];
            expect(id, isIn([tag, peer]));
            if (id == peer) {
              final waiting = nextPeerContext;
              nextPeerContext = null;
              if (waiting != null) return waiting.future;
              if (denyPeerContext) return http.Response('', 403);
            }
            return json(contextFor(id == tag ? tagBle : peerBle));
          case '/functions/v1/cq-ownership':
            final payload = jsonDecode(request.body) as Map;
            expect(payload['tag_id'], tag);
            if (payload['op'] == 'cq4_history') {
              expect(payload['report'], evidence);
              expect(saved?['report'], evidence);
              delivered = true;
              return json({
                'step': 'recorded',
                'received_at': '2026-12-01T00:00:00Z',
              });
            }
            expect(payload['op'], 'cq4_ack');
            expect(payload['ack'], '02000000${'00' * 64}');
            await holdAck?.future;
            applied = 2;
            return json({'step': 'applied', 'version': 2});
          default:
            fail('Unexpected application request: $path');
        }
      });
      const channel = MethodChannel('vn.chongquen/nearby');
      const queue = MethodChannel('vn.chongquen/history_queue');
      const googleLogout = BasicMessageChannel<Object?>(
        'dev.flutter.pigeon.google_sign_in_android.GoogleSignInApi.clearCredentialState',
        StandardMessageCodec(),
      );
      final messenger = t.binding.defaultBinaryMessenger;
      var googleLoggedOut = false;
      messenger.setMockDecodedMessageHandler(googleLogout, (message) async {
        expect(message, isNull);
        googleLoggedOut = true;
        return [null];
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(googleLogout, null),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      addTearDown(() => messenger.setMockMethodCallHandler(queue, null));
      messenger.setMockMethodCallHandler(queue, (call) async {
        switch (call.method) {
          case 'list':
            return [if (saved != null) saved!];
          case 'put':
            expect(call.arguments['tagId'], tag);
            expect(call.arguments['report'], evidence);
            saved = {'tagId': tag, 'report': evidence};
            return true;
          case 'remove':
            expect(delivered, isTrue);
            expect(call.arguments['report'], evidence);
            saved = null;
            return true;
          default:
            fail('Unexpected storage method');
        }
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'discover') {
          expect(call.arguments, targetIds);
          await holdScan?.future;
          return [
            {
              'ble_id': tagBle,
              'handle': 'chosen',
              'protocol': 4,
              'owned': true,
            },
            if (seePeer)
              {
                'ble_id': peerBle,
                'handle': 'other',
                'protocol': 4,
                'owned': true,
              },
          ];
        }
        expect(call.method, 'tagExchange');
        expect(call.arguments['handle'], 'chosen');
        final command = call.arguments['command'] as int;
        final bytes = call.arguments['payload'] as Uint8List;
        radio.add(command);
        if (!online) {
          expect(bytes.take(16), [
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
          ]);
          expect(command, isIn([0x11, 0x12, 0x13, 0x14]));
        }
        if (command == 0x14) {
          expect(saved?['report'], evidence);
          expect(bytes.skip(16), [1, 0, 0, 0, 2, 0, 0, 0]);
          transferred = true;
          return Uint8List.fromList([1]);
        }
        if (command == 0x13) {
          final frame = Uint8List(93)..[0] = transferred ? 2 : 3;
          if (!transferred) {
            for (var i = 0; i < 92; i++) {
              frame[i + 1] = int.parse(
                evidence.substring(2 * i, 2 * i + 2),
                radix: 16,
              );
            }
          }
          return frame;
        }
        return switch (command) {
          0x10 => Uint8List(68)..[0] = 2,
          0x11 => Uint8List.fromList([applied, 0, 0, 0, 0, 0, 0, 0, 2]),
          0x12 => Uint8List.fromList([1]),
          _ => throw StateError('Unexpected BLE command'),
        };
      });

      Future<void> tap(Finder target) async {
        if (target.evaluate().isEmpty) {
          await t.scrollUntilVisible(
            target,
            150,
            scrollable: find.byType(Scrollable).first,
          );
        }
        expect(target, findsOneWidget, reason: 'Requests: $cloud');
        if (target.hitTestable().evaluate().isEmpty) {
          await t.ensureVisible(target);
        }
        expect(target.hitTestable(), findsOneWidget);
        await t.tap(target);
        await t.pumpAndSettle();
      }

      Future<void> openTag() async {
        await tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('Thẻ thường'),
          ),
        );
        expect(
          find.byType(InventoryView),
          findsOneWidget,
          reason: t
              .widgetList<Text>(find.byType(Text))
              .map((w) => w.data)
              .nonNulls
              .join(' | '),
        );
        await tap(find.widgetWithText(ListTile, 'Ví đi học'));
      }

      await platform.saveRefresh(config, 'test-cold-start');
      await http.runWithClient(() async {
        await t.pumpWidget(MyApp(now: () => now));
        await t.pumpAndSettle();
        await openTag();
        holdScan = Completer<void>();
        await t.tap(find.text('Đọc trạng thái thẻ').hitTestable());
        await t.pump();
        expect(
          cloud,
          contains('/rest/v1/rpc/cq4_context'),
          reason: 'Lấy quyền phải bắt đầu khi Android vẫn đang quét',
        );
        expect(radio, isEmpty);
        holdScan!.complete();
        holdScan = null;
        await t.pumpAndSettle();
        expect(radio, [0x11]);
        final sync = find.text('Đồng bộ thẻ này');
        await t.ensureVisible(sync);
        holdAck = Completer<void>();
        expect(sync.hitTestable(), findsOneWidget);
        await t.tap(sync.hitTestable());
        await t.pumpAndSettle();
        expect(radio, [0x11, 0x10]);
        expect(find.text('Đang chờ máy chủ xác nhận…'), findsOneWidget);
        expect(applied, 1, reason: 'Không báo đã áp dụng trước ACK máy chủ');
        holdAck!.complete();
        holdAck = null;
        await t.pumpAndSettle();
        expect(applied, 2);
        expect(find.text('Đồng bộ thẻ này'), findsNothing);

        final cachedInventory =
            jsonDecode((await platform.readOffline(config))!) as RowData;
        now = obtainedAt.add(const Duration(minutes: 1));
        await platform.saveOffline(
          config,
          jsonEncode({...cachedInventory, 'at': now.toUtc().toIso8601String()}),
        );
        await t.pumpWidget(const SizedBox());
        online = false;
        cloud.clear();
        await t.pumpWidget(MyApp(now: () => now));
        await t.pumpAndSettle();
        await openTag();
        expect(find.text('Đồng bộ thẻ này'), findsNothing);
        await tap(find.text('Đọc trạng thái thẻ'));
        await tap(find.text('Phát âm tìm thẻ'));
        expect(radio, [0x11, 0x10, 0x11, 0x12]);
        await t.pump(const Duration(seconds: 5));
        await tap(find.text('Nhận lịch sử từ thẻ'));
        expect(radio, [0x11, 0x10, 0x11, 0x12, 0x13, 0x14, 0x13]);
        expect(transferred, isTrue);
        expect(saved, isNotNull);
        expect(find.textContaining('lịch sử có thể thiếu'), findsOneWidget);
        expect(cloud, ['/auth/v1/token']);
        expect(t.takeException(), isNull);

        final ringButton = find.text('Phát âm tìm thẻ');
        await t.ensureVisible(ringButton);
        now = obtainedAt.add(const Duration(hours: 12, seconds: -1));
        final scan = holdScan = Completer<void>();
        final beforeExpiry = radio.length;
        await t.tap(ringButton.hitTestable());
        await t.pumpAndSettle();
        expect(radio, hasLength(beforeExpiry));
        now = obtainedAt.add(const Duration(hours: 12));
        scan.complete();
        holdScan = null;
        await t.pumpAndSettle();
        expect(
          radio,
          hasLength(beforeExpiry),
          reason: 'Quyền hết hạn khi đang quét không được gửi lệnh bíp',
        );
        expect(
          find.textContaining('Chưa có quyền ngoại tuyến'),
          findsOneWidget,
        );

        await tap(find.byType(BackButton));
        await tap(find.byTooltip('Lịch sử ghi nhận'));
        expect(find.textContaining('Chờ gửi'), findsOneWidget);
        expect(find.textContaining('Máy chủ nhận'), findsNothing);
        await tap(find.byType(BackButton));
        await t.pump(const Duration(seconds: 5));
        await tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('Tài khoản'),
          ),
        );
        await tap(find.text('Đăng xuất'));
        expect(googleLoggedOut, isTrue);
        expect(await platform.readRefresh(config), isNull);
        expect(await platform.readOffline(config), isNull);
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(const MyApp());
        await t.pumpAndSettle();
        await tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('Thẻ thường'),
          ),
        );
        expect(find.text('Ví đi học'), findsNothing);
        expect(find.text('Đọc trạng thái thẻ'), findsNothing);
        expect(find.text('Tìm thẻ ở gần'), findsOneWidget);
        expect(cloud, ['/auth/v1/token']);

        online = true;
        await platform.saveRefresh(config, 'test-reauth');
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(const MyApp());
        await t.pumpAndSettle();
        await tap(find.byTooltip('Lịch sử ghi nhận'));
        expect(saved, isNull);
        expect(delivered, isTrue);
        expect(find.textContaining('Máy chủ nhận'), findsOneWidget);
        expect(find.textContaining('Chưa thấy: Balo'), findsOneWidget);

        await tap(find.byType(BackButton));
        await openTag();
        await tap(find.text('Đọc trạng thái thẻ'));
        expect(radio.last, 0x11);
        await tap(find.byType(BackButton));
        final ring = t
            .widget<InventoryView>(find.byType(InventoryView))
            .onRing!;
        final before = radio.length;
        final contextReads = cloud
            .where((p) => p.endsWith('/cq4_context'))
            .length;
        await ring(tag);
        await t.pumpAndSettle();
        expect(radio.skip(before), [0x12]);
        expect(
          cloud.where((p) => p.endsWith('/cq4_context')),
          hasLength(contextReads + 1),
        );

        // A context started for a missing tag must not restore a newer revoked grant.
        final oldContext = Completer<http.Response>();
        nextPeerContext = oldContext;
        seePeer = false;
        targetIds = [peerBle];
        await tap(find.text('Đồng bộ thẻ'));
        expect(nextPeerContext, isNull);
        seePeer = true;
        denyPeerContext = true;
        await ring(peer);
        await t.pumpAndSettle();
        expect(radio.skip(before), [0x12]);
        oldContext.complete(json(contextFor(peerBle)));
        await t.pumpAndSettle();
        final vault = OfflineInventoryStore(
          read: () => platform.readOffline(config),
          write: (value) => platform.saveOffline(config, value),
        );
        final cached = await vault.load('test-rotated', DateTime.now());
        expect(
          cached!.grants.keys,
          isNot(contains(peer)),
          reason: 'Kết quả cũ không ghi lại quyền đã bị từ chối vào bộ nhớ',
        );
        targetIds = [tagBle];
        denyGroupRead = true;
        await tap(find.byTooltip('Làm mới'));
        expect(await platform.readOffline(config), isNull);
        // An action acquired before the refusal must not use the old grant.
        await ring(tag);
        await t.pumpAndSettle();
        expect(radio.skip(before), [0x12]);
      }, () => api);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
