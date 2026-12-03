// Same public test defines as checks/ordinary_app_test.dart. No real I/O.
import 'dart:async';
import 'dart:convert';

import 'package:chong_quen/login_android.dart' as platform;
import 'package:chong_quen/main.dart';
import 'package:chong_quen/service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _owner = 'b0000000-0000-4000-8000-000000000001';
const _defaultGroup = 'b0000000-0000-4000-8000-000000000002';
const _realGroup = 'b0000000-0000-4000-8000-000000000003';
const _tag = 'b0000000-0000-4000-8000-000000000004';
const _vehicle = 'b0000000-0000-4000-8000-000000000005';
const _ble = 'CQ-1234567890ABCDEF';
const _foreignBle = 'CQ-1234567890ABCDE0';
const _claimBle = 'CQ-8EEEACCBDCB5C4FD';
const _radio = MethodChannel('vn.chongquen/nearby');

String get _challenge =>
    '43513301'
    'fe0cfe17c65e5708ad068af823a29583a446c925517eefa678b8a95feab6915d'
    '00000001${_owner.replaceAll('-', '')}${'66' * 32}';

http.Response _json(Object? data, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _Fixture {
  final now = DateTime.now().toUtc();
  final calls = <http.Request>[];
  String? monitor;
  bool ready = false, denyEvents = false, noFix = true;
  bool ackValid = true;
  String? action;
  int requestId = 0;
  int interval = 5;
  List<Object?> schedules = [];
  Completer<http.Response>? waitingEvents;

  RowData event(int seq, int kind, int ref, {double? lat, int? age}) => {
    'tag_id': _vehicle,
    'boot': 7,
    'seq': seq,
    'kind': kind,
    'ref': ref,
    'flags': lat == null ? 2 : 1 | 2 | 4,
    'battery_mv': lat == null ? 0 : 3300,
    'lat': lat,
    'lng': lat == null ? null : 106.7,
    'fix_at': lat == null
        ? null
        : now.subtract(Duration(minutes: age ?? 2)).toIso8601String(),
    'received_at': now.subtract(Duration(seconds: 10 - seq)).toIso8601String(),
  };

  final vehicleTag = {
    'id': _vehicle,
    'name': 'Xe đạp',
    'kind': 'vehicle',
    'group_id': _defaultGroup,
    'ble_id': _foreignBle,
    'claim_protocol': 3,
    'revoked_at': null,
    'desired_version': 2,
    'applied_version': null,
  };

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (request.url.host == 'tiles.openfreemap.org') return _json({}, 503);
    expect(request.url.host, 'ordinary-check.invalid');
    calls.add(request);
    if (path == '/auth/v1/token') {
      expect(request.url.queryParameters['grant_type'], 'refresh_token');
      return _json({
        'access_token': 'test-access',
        'refresh_token': 'rotated',
        'expires_in': 3600,
        'user': {'id': _owner},
      });
    }
    expect(request.headers['authorization'], 'Bearer test-access');
    final query = request.url.queryParameters;
    final body = request.body.isEmpty ? null : jsonDecode(request.body);
    switch (path) {
      case '/rest/v1/cq_tags':
        if (query['kind'] == 'eq.vehicle') return _json([vehicleTag]);
        // Deliberately include unexpected vehicle row to exercise defense in depth.
        return _json([
          vehicleTag,
          {
            'id': _tag,
            'name': 'Ví da',
            'group_id': _realGroup,
            'kind': 'ordinary',
            'ble_id': _ble,
            'claim_protocol': 3,
            'desired_version': 1,
            'applied_version': 1,
            'revoked_at': null,
          },
        ]);
      case '/rest/v1/cq_groups':
        return _json([
          {
            'id': _defaultGroup,
            'name': 'Chưa phân nhóm',
            'is_default': true,
            'enabled': false,
          },
          {
            'id': _realGroup,
            'name': 'Đi học',
            'is_default': false,
            'enabled': false,
          },
        ]);
      case '/rest/v1/cq_observations':
        return _json([]);
      case '/rest/v1/cq_vehicles':
        return _json([
          {
            'tag_id': _vehicle,
            'monitor_id': monitor,
            'monitor_ready': ready,
            'tag': {'name': 'Xe đạp'},
            'request_ack_at': null,
            'revision': 2,
            'applied_revision': 1,
            'interval_min': interval,
            'schedules': schedules,
            'status': noFix ? event(9, 0, 0) : event(8, 2, 4, lat: 10.81),
            'last_fix': event(8, 2, 4, lat: 10.81),
            'request_id': requestId,
            'request_action': action,
            'request_expires_at': action == null
                ? null
                : now.add(const Duration(minutes: 14)).toIso8601String(),
          },
        ]);
      case '/rest/v1/cq_vehicle_events':
        expect(query['tag_id'], 'eq.$_vehicle');
        expect(query['limit'], '50');
        expect(query['order'], startsWith('received_at.desc'));
        if (denyEvents) return _json({'code': '42501'}, 403);
        if (waitingEvents case final wait?) {
          waitingEvents = null;
          return wait.future;
        }
        return _json([
          event(9, 0, 0),
          event(8, 2, 4, lat: 10.81),
          event(7, 2, 4),
          event(6, 2, 4, lat: 10.8, age: 3),
          event(5, 2, 1, lat: 11.0),
          event(4, 1, 4),
          event(1, 1, 1),
        ]);
      case '/rest/v1/rpc/cqv_request':
        expect(body, {'p_tag_id': _vehicle, 'p_action': body['p_action']});
        expect(body['p_action'], isIn(['start', 'cancel']));
        action = body['p_action'];
        requestId++;
        return _json(requestId);
      case '/rest/v1/rpc/cqv_settings':
        expect(body['p_tag_id'], _vehicle);
        interval = body['p_interval_min'] as int;
        schedules = body['p_schedules'] as List<Object?>;
        return _json(true);
      case '/rest/v1/rpc/cqv_set_monitor':
        expect(body, {
          'p_tag_id': _vehicle,
          'p_monitor_id': body['p_monitor_id'],
        });
        expect(body['p_monitor_id'], isIn([_tag, null]));
        monitor = body['p_monitor_id'] as String?;
        ready = false;
        return _json(true);
      case '/rest/v1/rpc/cqv_monitor_context':
        expect(body, {'p_tag_id': _tag});
        return _json({
          'ble_id': _ble,
          'token': '11' * 16,
          'config': '02000000${(monitor == null ? '00' : '22') * 16}',
          'version': 2,
        });
      case '/rest/v1/rpc/cqv_wifi_context':
        expect(body, {'p_tag_id': _vehicle});
        return _json({'ble_id': _foreignBle, 'token': 'ab' * 16});
      case '/functions/v1/cq-ownership':
        if (body['op'] == 'cqv_begin') {
          expect(body, {
            'op': 'cqv_begin',
            'public_key': '04${'09' * 64}',
            'generation': 1,
          });
          return _json({'step': 'challenge', 'challenge': _challenge});
        }
        if (body['op'] == 'cqv_finish') {
          expect(body, {
            'op': 'cqv_finish',
            'public_key': '04${'09' * 64}',
            'proof': '$_challenge${'44' * 80}',
          });
          return _json({'step': 'linked', 'tag_id': _vehicle});
        }
        expect(body, {
          'op': 'cqv_monitor_ack',
          'tag_id': _tag,
          'ack': '02000000${'33' * 64}',
        });
        if (!ackValid) return _json({'error': 'stale_config'}, 409);
        ready = true;
        return _json({'step': 'applied', 'version': 2});
      case '/auth/v1/logout':
        return http.Response('', 204);
      default:
        fail('Unexpected app route: $path');
    }
  });

  Future<void> run(
    WidgetTester t,
    Future<void> Function() check, {
    bool signedIn = true,
  }) async {
    const config = Config.environment();
    expect(config.url, 'https://ordinary-check.invalid');
    // ignore: invalid_use_of_visible_for_testing_member
    FlutterSecureStorage.setMockInitialValues({});
    if (signedIn) await platform.saveRefresh(config, 'test-refresh');
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await http.runWithClient(() async {
      await t.pumpWidget(const MyApp());
      await t.pumpAndSettle();
      await check();
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
    }, () => client);
  }
}

Future<void> _tap(WidgetTester t, Finder finder, {bool scroll = false}) async {
  if (scroll) {
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
  }
  expect(finder.hitTestable(), findsOneWidget);
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<void> _tab(WidgetTester t, String label) => _tap(
  t,
  find.descendant(of: find.byType(NavigationBar), matching: find.text(label)),
);

void main() {
  final android = TargetPlatformVariant({TargetPlatform.android});

  testWidgets('Chỉ gửi mật khẩu cục bộ cho hộp được chọn và chờ ACK', (
    t,
  ) async {
    final f = _Fixture();
    final messenger = t.binding.defaultBinaryMessenger;
    var provisioned = 0;
    messenger.setMockMethodCallHandler(_radio, (call) async {
      if (call.method == 'discover') {
        expect(call.arguments, [_foreignBle]);
        return [
          {
            'handle': 'ordinary',
            'ble_id': _ble,
            'kind': 'ordinary',
            'owned': true,
            'protocol': 4,
          },
          {
            'handle': 'box',
            'ble_id': _foreignBle,
            'kind': 'vehicle',
            'owned': true,
            'protocol': 4,
          },
        ];
      }
      expect(call.method, 'vehicleWifi');
      expect(call.arguments, {
        'handle': 'box',
        'capability': Uint8List.fromList(List.filled(16, 0xab)),
        'ssid': 'Lab-24',
        'password': 'offline-fixture-only',
      });
      return ++provisioned == 2 ? true : false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_radio, null));
    await f.run(t, () async {
      await _tab(t, 'Tài khoản');
      await _tap(t, find.text('Wi-Fi cho thẻ đặc biệt'));
      await _tap(t, find.text('Xe đạp'));
      Future<void> enter() async {
        await t.enterText(
          find.byKey(const ValueKey('vehicle-wifi-ssid')),
          'Lab-24',
        );
        await t.enterText(
          find.byKey(const ValueKey('vehicle-wifi-password')),
          'offline-fixture-only',
        );
      }

      await enter();
      await _tap(t, find.text('Lưu Wi-Fi'), scroll: true);
      expect(find.text('Hộp đã lưu Wi-Fi.'), findsNothing);
      await enter();
      await _tap(t, find.text('Lưu Wi-Fi'), scroll: true);
      expect(find.text('Hộp đã lưu Wi-Fi.'), findsOneWidget);
      expect(provisioned, 2);
      expect(
        f.calls.where((r) => r.body.contains('offline-fixture-only')),
        isEmpty,
      );
    });
  }, variant: android);

  testWidgets('Hai luồng thêm cách ly loại thẻ; hộp xác nhận nút qua cqv', (
    t,
  ) async {
    final f = _Fixture();
    final messenger = t.binding.defaultBinaryMessenger;
    final proof = Completer<Uint8List>();
    List<int> bytes(String hex) => [
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
    messenger.setMockMethodCallHandler(_radio, (call) async {
      if (call.method == 'discover') {
        return [
          {
            'handle': 'box',
            'ble_id': _claimBle,
            'protocol': 4,
            'owned': false,
            'kind': 'vehicle',
          },
          {
            'handle': 'tag',
            'ble_id': _ble,
            'protocol': 4,
            'owned': false,
            'kind': 'ordinary',
          },
        ];
      }
      expect(call.method, 'claim3Exchange');
      expect(call.arguments['handle'], 'box');
      expect(call.arguments['kind'], 'vehicle');
      if (call.arguments['command'] == 0) {
        return Uint8List.fromList([4, ...List.filled(64, 9), 0, 0, 0, 1]);
      }
      expect(call.arguments['command'], 1);
      expect(call.arguments['envelope'], bytes(_challenge));
      return proof.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_radio, null));
    await f.run(t, () async {
      await _tab(t, 'Thẻ thường');
      await _tap(t, find.text('Thêm thẻ'));
      await _tap(t, find.text('Quét Bluetooth'));
      expect(find.text(_ble), findsOneWidget);
      expect(find.text(_claimBle), findsNothing);
      await _tap(t, find.byType(BackButton));
      await _tab(t, 'Thẻ đặc biệt');
      await _tap(t, find.text('Thêm hộp xe'), scroll: true);
      await _tap(t, find.text('Quét Bluetooth'));
      expect(find.text(_ble), findsNothing);
      await _tap(t, find.text(_claimBle));
      await _tap(t, find.text('Bắt đầu liên kết'));
      expect(find.textContaining('nhấn và thả nút'), findsOneWidget);
      proof.complete(
        Uint8List.fromList([...bytes(_challenge), ...List.filled(80, 0x44)]),
      );
      await t.pumpAndSettle();
      expect(find.text('Xe đạp'), findsOneWidget);
    });
  }, variant: android);

  testWidgets('Kho loại hộp; bản đồ giữ fix thật và đường của phiên đã chọn', (
    t,
  ) async {
    final f = _Fixture();
    await f.run(t, () async {
      await _tab(t, 'Thẻ thường');
      expect(find.text('Ví da'), findsOneWidget);
      expect(find.text('Xe đạp'), findsNothing);
      await _tab(t, 'Thẻ đặc biệt');
      expect(find.text('Xe đạp'), findsOneWidget);
      expect(find.textContaining('Vị trí cũ'), findsOneWidget);
      expect(find.textContaining('Chưa có số đo pin'), findsOneWidget);
      expect(
        t
            .widget<MarkerLayer>(find.byType(MarkerLayer))
            .markers
            .single
            .point
            .latitude,
        10.81,
      );
      expect(find.byType(PolylineLayer), findsNothing);
      await _tap(t, find.text('Bất thường bắt đầu').first, scroll: true);
      final route = t.widget<PolylineLayer>(find.byType(PolylineLayer));
      expect(route.polylines.single.points.map((p) => p.latitude), [
        10.8,
        10.81,
      ]);
      expect(t.takeException(), isNull);
    });
  }, variant: android);

  testWidgets('Yêu cầu hộp chờ, thay thế có xác nhận và hủy riêng định vị', (
    t,
  ) async {
    final f = _Fixture();
    await f.run(t, () async {
      await _tab(t, 'Thẻ đặc biệt');
      await _tap(t, find.text('Định vị ngay'), scroll: true);
      expect(f.action, 'start');
      expect(find.textContaining('Chờ hộp nhận yêu cầu'), findsOneWidget);
      expect(find.textContaining('Hộp xác nhận đang định vị'), findsNothing);
      await _tap(t, find.text('Định vị ngay'), scroll: true);
      expect(f.requestId, 1);
      await _tap(t, find.text('Thay yêu cầu'));
      expect(f.requestId, 2);
      await _tap(t, find.text('Hủy định vị'), scroll: true);
      await _tap(t, find.text('Xác nhận hủy'));
      expect(f.action, 'cancel');
      expect(find.textContaining('Chờ hộp xác nhận hủy'), findsOneWidget);
    });
  }, variant: android);

  testWidgets('Thẻ thường chờ ACK máy chủ; áp đúng 0x15 và xóa khóa', (
    t,
  ) async {
    final f = _Fixture();
    var exchanges = 0, wrongVersion = true;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_radio, (call) async {
      switch (call.method) {
        case 'discover':
          expect(call.arguments, [_ble]);
          return [
            {
              'handle': 'vehicle-handle',
              'ble_id': _foreignBle,
              'protocol': 4,
              'owned': true,
              'kind': 'vehicle',
            },
            {
              'handle': 'normal-handle',
              'ble_id': _ble,
              'protocol': 4,
              'owned': true,
              'kind': 'ordinary',
            },
          ];
        case 'tagExchange':
          exchanges++;
          expect(call.arguments['command'], 0x15);
          expect(call.arguments['handle'], 'normal-handle');
          expect(call.arguments['payload'], <int>[
            ...List.filled(16, 0x11),
            2,
            0,
            0,
            0,
            ...List.filled(16, f.monitor == null ? 0 : 0x22),
          ]);
          return Uint8List.fromList([
            wrongVersion ? 1 : 2,
            0,
            0,
            0,
            ...List.filled(64, 0x33),
          ]);
        default:
          fail('Unexpected radio method ${call.method}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_radio, null));
    await f.run(t, () async {
      await _tab(t, 'Thẻ thường');
      await _tap(t, find.text('Ví da'));
      await _tap(t, find.text('Giám sát hộp xe'), scroll: true);
      await _tap(t, find.text('Xe đạp'));
      await _tap(t, find.text('Chỉ định'));
      expect(find.textContaining('Chờ thẻ giám sát xác nhận'), findsOneWidget);
      expect(exchanges, 0);
      final sync = find.text('Đồng bộ giám sát');
      await _tap(t, sync, scroll: true);
      expect(exchanges, 1);
      expect(
        f.calls.where((r) => r.url.path == '/functions/v1/cq-ownership'),
        isEmpty,
      );
      wrongVersion = false;
      f.ackValid = false;
      await _tap(t, sync, scroll: true);
      expect(find.textContaining('Chờ thẻ giám sát xác nhận'), findsOneWidget);
      f.ackValid = true;
      await _tap(t, sync, scroll: true);
      expect(find.textContaining('Thẻ giám sát đã xác nhận'), findsOneWidget);
      expect(find.textContaining('Hộp chưa xác nhận cấu hình'), findsOneWidget);
      await _tap(t, find.text('Bỏ chỉ định'));
      await _tap(t, find.text('Xác nhận bỏ'));
      expect(f.monitor, isNull);
      await _tap(t, find.text('Xóa khóa cũ trên thẻ'), scroll: true);
      expect(exchanges, 4);
    });
  }, variant: android);

  testWidgets('Đăng xuất không hiển thị dữ liệu hộp từ phản hồi đến muộn', (
    t,
  ) async {
    const signOut = BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.google_sign_in_android.GoogleSignInApi.clearCredentialState',
      StandardMessageCodec(),
    );
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler(signOut, (_) async => [null]);
    addTearDown(() => messenger.setMockDecodedMessageHandler(signOut, null));
    final f = _Fixture();
    final waiting = Completer<http.Response>();
    f.waitingEvents = waiting;
    await f.run(t, () async {
      await _tab(t, 'Thẻ đặc biệt');
      expect(find.text('Xe đạp'), findsOneWidget);
      expect(f.waitingEvents, isNull);
      await _tab(t, 'Tài khoản');
      expect(find.text('Đăng xuất').hitTestable(), findsOneWidget);
      await t.tap(find.text('Đăng xuất'));
      await t.pump(const Duration(milliseconds: 250));
      expect(f.calls.any((r) => r.url.path == '/auth/v1/logout'), isTrue);
      waiting.complete(_json([f.event(8, 2, 4, lat: 10.81)]));
      await t.pumpAndSettle();
      final calls = f.calls.length;
      await _tab(t, 'Thẻ đặc biệt');
      expect(find.text('Xe đạp'), findsNothing);
      expect(find.byType(MarkerLayer), findsNothing);
      expect(find.text('Định vị ngay'), findsNothing);
      expect(f.calls.length, calls);
    });
  }, variant: android);
}
