import 'dart:async';
import 'dart:convert';

import 'package:chong_quen/account.dart';
import 'package:chong_quen/nearby.dart';
import 'package:chong_quen/ownership.dart';
import 'package:crypto/crypto.dart';
import 'package:chong_quen/service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List envelope(int kind) => Uint8List.fromList([
  kind,
  ...List.filled(32, 0x7c),
  0,
  0,
  0,
  19,
  ...List.generate(64, (i) => i),
  ...List.filled(64, kind),
]);
String hex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
http.Response response(String step, [int? kind]) => http.Response(
  jsonEncode({'step': step, if (kind != null) 'envelope': hex(envelope(kind))}),
  200,
);
Session session([String owner = 'owner']) => Session(
  'session-$owner',
  'test-refresh',
  DateTime.now().add(const Duration(hours: 1)),
  owner,
  '',
);

void main() {
  const channel = MethodChannel('vn.chongquen/nearby');
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  late List<Object> steps;
  late bool disconnect;
  late bool wrongReceipt;
  late Account auth;
  late bool active;
  late int stage;
  late Future<Uint8List?> Function(int, [Uint8List?]) exchange;

  Future<void> prepare(
    Future<http.Response> Function(http.Request, String) server,
  ) async {
    steps = [];
    disconnect = false;
    wrongReceipt = false;
    active = true;
    stage = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/auth/v1/token') {
        steps.add('refresh');
        return server(request, 'refresh');
      }
      expect(request.method, 'POST');
      expect(request.url.path, '/functions/v1/cq-ownership');
      expect(request.url.hasQuery, isFalse);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final op = body['op'] as String;
      steps.add(op);
      if (op == 'begin') {
        expect(body, {
          'op': 'begin',
          'device': List.filled(32, '7c').join(),
          'generation': 19,
        });
      } else {
        expect(body, {
          'op': op,
          'envelope': hex(envelope({'proof': 2, 'finish': 4, 'ack': 6}[op]!)),
        });
      }
      return server(request, op);
    });
    auth = Account(
      Api(const Config('https://local.invalid', 'sb_publishable_test'), client),
      read: () async => null,
      write: (_) async {},
    );
    await auth.accept(session());
    exchange = (command, [payload]) async {
      steps.add(command);
      if (command == 0) {
        expect(payload, isNull);
        return Uint8List.fromList([...envelope(1).sublist(1, 37), 0]);
      }
      expect(payload, envelope(command));
      if (command == 5 && disconnect) {
        throw PlatformException(code: 'disconnected');
      }
      final result = envelope(command + 1);
      if (command == 3 && wrongReceipt) result[53] ^= 1;
      return result;
    };
  }

  Future<bool> legacyLink({bool resume = false}) => linkTag(
    account: auth,
    resume: resume,
    active: () => active,
    exchange: exchange,
    stage: (n) => stage = n,
  );

  testWidgets('CQ4 chọn đúng thẻ, thử lại với cùng bằng chứng nếu mất phản hồi', (
    t,
  ) async {
    const id = 'b1000000-0000-4000-8000-000000000001';
    const label = 'CQ-8EEEACCBDCB5C4FD';
    final key = Uint8List.fromList([4, ...List.filled(64, 9)]);
    final hint = Uint8List.fromList([...key, 0, 0, 0, 1]);
    final challenge = hex(
      Uint8List.fromList([
        67,
        81,
        51,
        1,
        ...sha256.convert(key).bytes,
        0,
        0,
        0,
        1,
        0xb1,
        0,
        0,
        0,
        0,
        0,
        0x40,
        0,
        0x80,
        0,
        0,
        0,
        0,
        0,
        0,
        1,
        ...List.filled(32, 3),
      ]),
    );
    var finishes = 0;
    var failBegin = true;
    var held = false;
    var releases = 0;
    final cq3 = Account(
      Api(
        const Config('https://local.invalid', 'sb_publishable_test'),
        MockClient((r) async {
          final body = jsonDecode(r.body) as Map;
          if (body['op'] == 'cq3_begin') {
            expect(held, isTrue);
            if (failBegin) return http.Response('{}', 503);
            expect(body, {
              'op': 'cq3_begin',
              'public_key': hex(key),
              'generation': 1,
            });
            return http.Response(
              jsonEncode({'step': 'challenge', 'challenge': challenge}),
              200,
            );
          }
          expect(body['op'], 'cq3_finish');
          expect(
            body['proof'],
            '$challenge${List.filled(64, '04').join()}${List.filled(16, '05').join()}',
          );
          if (++finishes == 1) throw http.ClientException('lost response');
          return http.Response(
            jsonEncode({'step': 'linked', 'tag_id': id}),
            200,
          );
        }),
      ),
      read: () async => null,
      write: (_) async {},
    );
    await cq3.accept(session(id));
    final commands = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'discover') {
        return [
          {'handle': 'scan', 'protocol': 4, 'ble_id': label, 'owned': false},
          {
            'handle': 'owned',
            'protocol': 4,
            'ble_id': 'CQ-0000000000000001',
            'owned': true,
          },
        ];
      }
      if (call.method == 'cancel') {
        held = false;
        releases++;
        return null;
      }
      expect(call.method, 'claim3Exchange');
      final args = call.arguments as Map;
      expect(args['handle'], 'scan');
      final command = args['command'] as int;
      commands.add(command);
      if (command == 0) {
        expect(held, isFalse);
        held = true;
        return hint;
      }
      expect(held, isTrue);
      held = false;
      final body = args['envelope'] as Uint8List;
      expect(hex(body), challenge);
      return Uint8List.fromList([
        ...body,
        ...List.filled(64, 4),
        ...List.filled(16, 5),
      ]);
    });
    String? result;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<String>(
                  MaterialPageRoute(builder: (_) => NearbyPage(account: cq3)),
                );
              },
              child: const Text('Mở'),
            );
          },
        ),
      ),
    );
    await t.tap(find.text('Mở'));
    await t.pumpAndSettle();
    await t.tap(find.text('Quét Bluetooth'));
    await t.pumpAndSettle();
    expect(find.text('CQ-0000000000000001'), findsNothing);
    final pair = find.widgetWithText(FilledButton, 'Bắt đầu liên kết');
    expect(t.widget<FilledButton>(pair).onPressed, isNull);
    await t.tap(find.text(label));
    await t.pumpAndSettle();
    await t.tap(pair);
    await t.pumpAndSettle();
    expect(held, isFalse);
    expect(releases, 1);
    failBegin = false;
    await t.tap(pair);
    await t.pumpAndSettle();
    expect(result, id);
    expect(commands, [0, 0, 1]);
    expect(finishes, 2);
  });

  test('CQ2 chỉ thành công sau khi máy chủ xác minh ACK', () async {
    final ackArrived = Completer<void>();
    final ack = Completer<http.Response>();
    await prepare((request, op) async {
      expect(request.headers['Authorization'], 'Bearer session-owner');
      if (op == 'ack') ackArrived.complete();
      return switch (op) {
        'begin' => response('challenge', 1),
        'proof' => response('ticket', 3),
        'finish' => response('commit', 5),
        'ack' => ack.future,
        _ => throw StateError('unexpected step'),
      };
    });
    bool? linked;
    final finish = legacyLink().then((result) => linked = result);
    await ackArrived.future;
    expect(steps, [0, 'begin', 1, 'proof', 3, 'finish', 5, 'ack']);
    expect(stage, 5);
    expect(linked, isNull);
    ack.complete(response('linked'));
    expect(await finish, isTrue);
  });

  test(
    'CQ2 mất BLE sau finish: lần sau dùng commit, không cấp thẻ mới',
    () async {
      var settled = false;
      await prepare((_, op) async {
        if (op == 'finish') settled = true;
        return switch (op) {
          'begin' => settled ? response('commit', 5) : response('ticket', 3),
          'finish' => response('commit', 5),
          'ack' => response('linked'),
          _ => throw StateError('unexpected step'),
        };
      });
      disconnect = true;
      await expectLater(
        legacyLink(resume: true),
        throwsA(isA<PlatformException>()),
      );
      expect(steps, [0, 'begin', 3, 'finish', 5]);
      disconnect = false;
      expect(await legacyLink(resume: true), isTrue);
      expect(steps.skip(5), [0, 'begin', 5, 'ack']);
    },
  );

  test('CQ2 đổi phiên cùng tài khoản không xử lý phản hồi cũ', () async {
    final issued = Completer<void>();
    final begin = Completer<http.Response>();
    await prepare((_, op) async {
      issued.complete();
      return begin.future;
    });
    final rejected = expectLater(legacyLink(), throwsA(isA<ServiceError>()));
    await issued.future;
    expect(steps, [0, 'begin']);
    await auth.accept(session());
    begin.complete(response('challenge', 1));
    await rejected;
    expect(steps, [0, 'begin']);
    expect(stage, 0);
  });

  test('CQ2 không gửi biên nhận sai dữ liệu sang máy chủ', () async {
    await prepare((_, _) async => response('ticket', 3));
    wrongReceipt = true;
    await expectLater(legacyLink(), throwsFormatException);
    expect(steps, [0, 'begin', 3]);
  });

  test(
    'Chỉ làm mới một lần; 401 ở bước sau không tiếp tục BLE hoặc đổi chủ',
    () async {
      var begins = 0;
      await prepare((request, op) async {
        if (op == 'refresh') {
          return http.Response(
            '{"access_token":"fresh","refresh_token":"rotated","expires_in":3600,"user":{"id":"owner"}}',
            200,
          );
        }
        if (op == 'begin' && ++begins == 2) {
          expect(request.headers['Authorization'], 'Bearer fresh');
          return response('challenge', 1);
        }
        return http.Response('{}', 401);
      });
      await expectLater(
        legacyLink(),
        throwsA(isA<ServiceError>().having((e) => e.status, 'status', 401)),
      );
      expect(steps, [0, 'begin', 'refresh', 'begin', 1, 'proof']);
    },
  );

  test(
    'Tiếp tục không kích hoạt phiên nhấn nút mới khi chưa có liên kết chờ',
    () async {
      await prepare((_, _) async => response('challenge', 1));
      expect(await legacyLink(resume: true), isFalse);
      expect(steps, [0, 'begin']);
      expect(stage, 0);
    },
  );

  test('CQ2 hủy khi proof đã gửi không chuyển ticket muộn sang BLE', () async {
    final issued = Completer<void>();
    final proof = Completer<http.Response>();
    await prepare((_, op) async {
      if (op == 'begin') return response('challenge', 1);
      expect(op, 'proof');
      issued.complete();
      return proof.future;
    });
    final rejected = expectLater(legacyLink(), throwsA(isA<ServiceError>()));
    await issued.future;
    expect(steps, [0, 'begin', 1, 'proof']);
    active = false;
    proof.complete(response('ticket', 3));
    await rejected;
    expect(steps, [0, 'begin', 1, 'proof']);
  });

  testWidgets('CQ4 đóng màn hình hủy GATT và bỏ phản hồi cũ', (t) async {
    const label = 'CQ-8EEEACCBDCB5C4FD';
    const owner = 'b1000000-0000-4000-8000-000000000001';
    final begin = Completer<http.Response>();
    var requested = false, cancelled = 0;
    final commands = <int>[];
    final account = Account(
      Api(
        const Config('https://local.invalid', 'sb_publishable_test'),
        MockClient((r) async {
          expect((jsonDecode(r.body) as Map)['op'], 'cq3_begin');
          requested = true;
          return begin.future;
        }),
      ),
      read: () async => null,
      write: (_) async {},
    );
    await account.accept(session(owner));
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'discover') {
        return [
          {'handle': 'scan', 'protocol': 4, 'ble_id': label, 'owned': false},
        ];
      }
      if (call.method == 'cancel') {
        cancelled++;
        return null;
      }
      expect(call.method, 'claim3Exchange');
      commands.add(call.arguments['command'] as int);
      return Uint8List.fromList([4, ...List.filled(64, 9), 0, 0, 0, 1]);
    });
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => Navigator.of(ctx).push<String>(
              MaterialPageRoute(builder: (_) => NearbyPage(account: account)),
            ),
            child: const Text('Mở'),
          ),
        ),
      ),
    );
    await t.tap(find.text('Mở'));
    await t.pumpAndSettle();
    await t.tap(find.text('Quét Bluetooth'));
    await t.pumpAndSettle();
    await t.tap(find.text(label));
    await t.pumpAndSettle();
    await t.tap(find.text('Bắt đầu liên kết'));
    await t.pumpAndSettle();
    expect(requested, isTrue);
    await t.pageBack();
    begin.complete(http.Response('{}', 503));
    await t.pumpAndSettle();
    expect(commands, [0]);
    expect(cancelled, 1);
    expect(find.text('Mở'), findsOneWidget);
  });

  for (final status in [400, 403, 404, 409, 429, 503]) {
    test('CQ2 HTTP $status dừng trước khi ghi thẻ', () async {
      await prepare((_, _) async => http.Response('{}', status));
      await expectLater(
        legacyLink(),
        throwsA(isA<ServiceError>().having((e) => e.status, 'status', status)),
      );
      expect(steps, [0, 'begin']);
    });
  }

  test('CQ2 refresh trả về tài khoản khác không gửi lại lệnh', () async {
    await prepare(
      (_, op) async => op == 'refresh'
          ? http.Response(
              '{"access_token":"fresh","refresh_token":"rotated","expires_in":3600,"user":{"id":"other"}}',
              200,
            )
          : http.Response('{}', 401),
    );
    await expectLater(legacyLink(), throwsA(isA<ServiceError>()));
    expect(steps, [0, 'begin', 'refresh']);
  });
}
