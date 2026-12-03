import 'dart:async';
import 'dart:convert';

import 'package:chong_quen/account.dart';
import 'package:chong_quen/service.dart';
import 'package:chong_quen/vehicle.dart';
import 'package:flutter/material.dart';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const config = Config('https://local.invalid', 'sb_publishable_x');

  test('API hộp dùng phiên người dùng và đúng hợp đồng RPC', () async {
    final calls = <String>[];
    final api = Api(
      config,
      MockClient((request) async {
        expect(request.headers['Authorization'], 'Bearer user-token');
        expect(request.headers['apikey'], config.key);
        expect(request.url.toString(), isNot(contains('user-token')));
        calls.add('${request.method} ${request.url.path}');
        switch (request.url.path) {
          case '/rest/v1/cq_vehicles':
            expect(request.url.queryParameters['select'], contains('last_fix'));
            expect(
              request.url.queryParameters['select'],
              isNot(contains('owner_id')),
            );
            return http.Response('[{"tag_id":"box"}]', 200);
          case '/rest/v1/cq_vehicle_events':
            expect(request.url.queryParameters['tag_id'], 'eq.box');
            expect(request.url.queryParameters['limit'], '50');
            expect(
              request.url.queryParameters['order'],
              startsWith('received_at.desc'),
            );
            return http.Response('[]', 200);
          case '/rest/v1/rpc/cqv_set_monitor':
            expect(jsonDecode(request.body), {
              'p_tag_id': 'box',
              'p_monitor_id': 'tag',
            });
          case '/rest/v1/rpc/cqv_settings':
            expect(jsonDecode(request.body), {
              'p_tag_id': 'box',
              'p_interval_min': 5,
              'p_schedules': <dynamic>[],
            });
          case '/rest/v1/rpc/cqv_request':
            expect(jsonDecode(request.body), {
              'p_tag_id': 'box',
              'p_action': 'start',
            });
            return http.Response('1', 200);
          default:
            fail('Yêu cầu lạ: ${request.url}');
        }
        return http.Response('true', 200);
      }),
    );
    expect((await api.vehicles('user-token')).single['tag_id'], 'box');
    expect(await api.vehicleEvents('user-token', 'box'), isEmpty);
    await api.setVehicleMonitor('user-token', 'box', 'tag');
    await api.vehicleSettings('user-token', 'box', 5, []);
    await api.vehicleRequest('user-token', 'box', 'start');
    expect(calls, hasLength(5));
  });

  test(
    'Không gửi lịch sai và không coi phản hồi RPC giả là thành công',
    () async {
      var requests = 0;
      final api = Api(
        config,
        MockClient((request) async {
          requests++;
          return http.Response('false', 200);
        }),
      );
      for (final schedules in [
        <RowData>[
          {'days_mask': 0, 'minute': 480},
        ],
        <RowData>[
          {'days_mask': 128, 'minute': 480},
        ],
        <RowData>[
          {'days_mask': 1, 'minute': 1440},
        ],
        <RowData>[
          {'days_mask': 1, 'minute': 1, 'extra': 2},
        ],
        List<RowData>.generate(9, (_) => {'days_mask': 1, 'minute': 0}),
      ]) {
        await expectLater(
          api.vehicleSettings('user-token', 'box', 5, schedules),
          throwsFormatException,
        );
      }
      expect(requests, 0);
      await expectLater(
        api.setVehicleMonitor('user-token', 'box', 'tag'),
        throwsFormatException,
      );
      await expectLater(
        api.vehicleRequest('user-token', 'box', 'start'),
        throwsFormatException,
      );
    },
  );

  test('ACK giám sát gửi ID thẻ thường và xác nhận applied', () async {
    final api = Api(
      config,
      MockClient((request) async {
        expect(request.url.path, '/functions/v1/cq-ownership');
        expect(jsonDecode(request.body), {
          'op': 'cqv_monitor_ack',
          'tag_id': 'ordinary-tag',
          'ack': 'a' * 136,
        });
        return http.Response('{"step":"applied","version":1}', 200);
      }),
    );
    await api.vehicleMonitorAck('user-token', 'ordinary-tag', 'a' * 136);
    await expectLater(
      api.vehicleMonitorAck('user-token', 'ordinary-tag', 'bad'),
      throwsFormatException,
    );
  });

  testWidgets('Chỉ vẽ điểm thật và đường của phiên được chọn', (tester) async {
    final events = [
      {
        'tag_id': 'box',
        'kind': 5,
        'boot': 1,
        'seq': 4,
        'ref': 11,
        'flags': 1,
        'lat': 11.0,
        'lng': 107.0,
        'wifi_accuracy_m': 54,
        'fix_at': '2026-01-01T00:01:00Z',
        'received_at': '2026-01-01T00:01:00Z',
      },
      {
        'tag_id': 'box',
        'kind': 2,
        'boot': 1,
        'seq': 3,
        'ref': 9,
        'flags': 1,
        'lat': 12.0,
        'lng': 108.0,
        'fix_at': '2026-01-01T00:00:00Z',
        'received_at': '2026-01-01T00:00:00Z',
      },
      {
        'tag_id': 'box',
        'kind': 2,
        'boot': 1,
        'seq': 2,
        'ref': 9,
        'flags': 1,
        'lat': 10.0,
        'lng': 106.0,
        'fix_at': '2026-01-01T00:00:00Z',
        'received_at': '2026-01-01T00:00:00Z',
      },
      {
        'tag_id': 'box',
        'kind': 2,
        'boot': 1,
        'seq': 1,
        'ref': 9,
        'flags': 0,
        'lat': 0,
        'lng': 0,
        'fix_at': null,
        'received_at': '2026-01-01T00:00:00Z',
      },
    ];
    final api = Api(
      config,
      MockClient((request) async {
        if (request.url.path == '/rest/v1/cq_vehicles') {
          return http.Response(
            jsonEncode([
              {
                'tag_id': 'box',
                'monitor_id': null,
                'monitor_ready': false,
                'revision': 1,
                'applied_revision': 1,
                'interval_min': 5,
                'schedules': [],
                'status': {'flags': 0, 'received_at': '2026-01-01T00:02:00Z'},
                'last_fix': events.first,
              },
            ]),
            200,
          );
        }
        if (request.url.path == '/rest/v1/cq_vehicle_events') {
          return http.Response(jsonEncode(events), 200);
        }
        return http.Response('[]', 200);
      }),
    );
    final account = Account(api, read: () async => null, write: (_) async {});
    addTearDown(account.dispose);
    await account.accept(
      Session(
        'access',
        'refresh',
        DateTime.now().add(const Duration(hours: 1)),
        'user',
        '',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VehiclePage(account: account, tags: const []),
        ),
      ),
    );
    for (
      var i = 0;
      i < 20 && find.text('Vị trí bất thường').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(MarkerLayer), findsOneWidget);
    expect(find.textContaining('Vị trí ước lượng'), findsWidgets);
    final circle = tester.widget<CircleLayer>(find.byType(CircleLayer));
    expect(circle.circles.single.point, const LatLng(11, 107));
    expect(circle.circles.single.radius, 54);
    expect(circle.circles.single.useRadiusInMeter, isTrue);
    expect(
      tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers.single.point,
      const LatLng(11, 107),
    );
    expect(find.byType(PolylineLayer), findsNothing);
    expect(find.textContaining('có thể đã cũ'), findsOneWidget);
    await tester.ensureVisible(find.text('Vị trí bất thường').first);
    await tester.tap(find.text('Vị trí bất thường').first);
    await tester.pump();
    expect(
      tester
          .widget<PolylineLayer>(find.byType(PolylineLayer))
          .polylines
          .single
          .points,
      [const LatLng(10, 106), const LatLng(12, 108)],
    );
  });

  testWidgets('Từ chối đến muộn xóa hộp khi lần tải mới hơn lỗi mạng', (
    tester,
  ) async {
    final denial = Completer<http.Response>();
    var reads = 0;
    final api = Api(
      config,
      MockClient((request) async {
        if (request.url.path == '/rest/v1/cq_vehicles') {
          reads++;
          if (reads == 1) {
            return http.Response(
              '[{"tag_id":"box","interval_min":5,"schedules":[]}]',
              200,
            );
          }
          if (reads == 2) return denial.future;
          throw http.ClientException('offline');
        }
        if (request.url.path == '/rest/v1/cq_vehicle_events') {
          return http.Response('[]', 200);
        }
        if (request.url.path == '/rest/v1/rpc/cqv_request') {
          return http.Response('1', 200);
        }
        fail('API lạ: ${request.url}');
      }),
    );
    final account = Account(api, read: () async => null, write: (_) async {});
    addTearDown(account.dispose);
    await account.accept(
      Session(
        'access',
        'refresh',
        DateTime.now().add(const Duration(hours: 1)),
        'user',
        '',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VehiclePage(account: account, tags: const []),
        ),
      ),
    );
    for (
      var i = 0;
      i < 20 && find.text('Định vị ngay').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Định vị ngay'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(reads, 2);
    await tester.ensureVisible(find.text('Định vị ngay'));
    await tester.tap(find.text('Định vị ngay'));
    for (var i = 0; i < 20 && reads < 3; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(reads, 3);
    expect(find.text('Định vị ngay'), findsOneWidget);
    denial.complete(http.Response('{"code":"42501"}', 403));
    await tester.pump();
    await tester.pump();
    expect(find.text('Định vị ngay'), findsNothing);
    expect(find.text('Không có quyền đọc hộp xe.'), findsOneWidget);
  });

  testWidgets('Không lưu lịch của tài khoản cũ sau khi đổi phiên', (
    tester,
  ) async {
    var writes = 0;
    final api = Api(
      config,
      MockClient((request) async {
        if (request.url.path == '/rest/v1/cq_vehicles') {
          return http.Response(
            '[{"tag_id":"box","interval_min":5,"schedules":[]}]',
            200,
          );
        }
        if (request.url.path == '/rest/v1/cq_vehicle_events') {
          return http.Response('[]', 200);
        }
        if (request.url.path == '/rest/v1/rpc/cqv_settings') {
          writes++;
          return http.Response('true', 200);
        }
        fail('API lạ: ${request.url}');
      }),
    );
    final account = Account(api, read: () async => null, write: (_) async {});
    addTearDown(account.dispose);
    await account.accept(
      Session(
        'old',
        'refresh',
        DateTime.now().add(const Duration(hours: 1)),
        'old-id',
        '',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VehiclePage(account: account, tags: const []),
        ),
      ),
    );
    for (var i = 0; i < 20 && find.text('Cài đặt').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.ensureVisible(find.text('Cài đặt'));
    await tester.tap(find.text('Cài đặt'));
    await tester.pumpAndSettle();
    expect(find.text('Cài đặt hộp xe'), findsOneWidget);
    await account.accept(
      Session(
        'new',
        'refresh',
        DateTime.now().add(const Duration(hours: 1)),
        'new-id',
        '',
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();
    expect(writes, 0);
  });

  testWidgets('Phản hồi cũ không hiện sau khi đổi tài khoản', (tester) async {
    final pending = Completer<http.Response>();
    final api = Api(
      config,
      MockClient((request) async {
        if (request.url.path == '/rest/v1/cq_vehicles') {
          if (request.headers['Authorization'] == 'Bearer old') {
            return pending.future;
          }
          return http.Response('[]', 200);
        }
        return http.Response('[]', 200);
      }),
    );
    final account = Account(api, read: () async => null, write: (_) async {});
    addTearDown(account.dispose);
    await account.accept(
      Session(
        'old',
        'refresh',
        DateTime.now().add(const Duration(hours: 1)),
        'old-id',
        '',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VehiclePage(account: account, tags: const []),
        ),
      ),
    );
    await tester.pump();
    await account.accept(
      Session(
        'new',
        'refresh',
        DateTime.now().add(const Duration(hours: 1)),
        'new-id',
        '',
      ),
    );
    await tester.pump();
    pending.complete(http.Response('[{"tag_id":"old-box"}]', 200));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Chưa có hộp xe.'), findsOneWidget);
    expect(find.text('Định vị ngay'), findsNothing);
  });

  testWidgets(
    'Không có fix không vẽ vị trí; yêu cầu không tự báo đang theo dõi',
    (tester) async {
      var requested = false;
      final api = Api(
        config,
        MockClient((request) async {
          if (request.url.path == '/rest/v1/cq_vehicles') {
            return http.Response(
              jsonEncode([
                {
                  'tag_id': 'box',
                  'monitor_id': 'tag',
                  'monitor_ready': false,
                  'revision': 2,
                  'applied_revision': 1,
                  'interval_min': 5,
                  'schedules': [],
                  'status': null,
                  'last_fix': null,
                  'request_id': requested ? 3 : 0,
                  'request_action': requested ? 'start' : null,
                  'request_expires_at': requested
                      ? '2099-01-01T00:00:00Z'
                      : null,
                },
              ]),
              200,
            );
          }
          if (request.url.path == '/rest/v1/cq_vehicle_events') {
            return http.Response('[]', 200);
          }
          if (request.url.path == '/rest/v1/rpc/cqv_request') {
            requested = true;
            return http.Response('3', 200);
          }
          return http.Response('[]', 200);
        }),
      );
      final account = Account(api, read: () async => null, write: (_) async {});
      addTearDown(account.dispose);
      await account.accept(
        Session(
          'access',
          'refresh',
          DateTime.now().add(const Duration(hours: 1)),
          'user',
          '',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VehiclePage(
              account: account,
              tags: const [
                {'id': 'tag', 'name': 'Ví'},
              ],
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 20 && find.text('Định vị ngay').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining('Chưa có tọa độ'), findsWidgets);
      expect(find.textContaining('Chờ thẻ giám sát xác nhận'), findsWidgets);
      expect(find.text('Định vị ngay'), findsOneWidget);
      await tester.ensureVisible(find.text('Định vị ngay'));
      await tester.tap(find.text('Định vị ngay'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(requested, isTrue);
      expect(find.textContaining('Chờ hộp nhận yêu cầu'), findsWidgets);
      expect(find.textContaining('Hộp xác nhận đang định vị'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
