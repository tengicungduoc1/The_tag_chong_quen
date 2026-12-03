import 'dart:async';

import 'package:chong_quen/nearby.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ch = MethodChannel('vn.chongquen/nearby');
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(ch, null));
  testWidgets('Discovery and public inspection do not claim the device', (
    t,
  ) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      return c.method == 'discover'
          ? [
              {'handle': 'scan-one', 'name': 'Thẻ thường', 'protocol': 1},
            ]
          : 'CQ1:ordinary:unclaimed';
    });
    await t.pumpWidget(const MaterialApp(home: NearbyPage()));
    await t.tap(find.text('Quét Bluetooth'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Đọc thông tin thẻ 1'));
    await t.pumpAndSettle();
    expect(find.text('Bắt đầu liên kết'), findsNothing);
    expect(find.text('Tiếp tục liên kết'), findsNothing);
    expect(calls.map((c) => c.method), ['discover', 'inspect']);
    expect(calls.last.arguments, {'handle': 'scan-one'});
    expect(find.text('Thẻ chưa liên kết'), findsOneWidget);
    expect(find.text('Đã liên kết'), findsNothing);
  });
  testWidgets(
    'Button confirmation waits for firmware and never claims ownership',
    (t) async {
      final reply = Completer<String>();
      messenger.setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'discover':
            return [
              {'handle': 'h', 'name': 'Thẻ thường', 'protocol': 1},
            ];
          case 'inspect':
            return 'CQ1:ordinary:unclaimed';
          case 'confirm':
            expect(call.arguments, {'handle': 'h'});
            return reply.future;
          default:
            fail('Unexpected method: ${call.method}');
        }
      });
      await t.pumpWidget(const MaterialApp(home: NearbyPage()));
      await t.tap(find.text('Quét Bluetooth'));
      await t.pumpAndSettle();
      await t.tap(find.text('Thẻ thường 1'));
      await t.pump();
      expect(find.textContaining('Khi đèn sáng liên tục'), findsOneWidget);
      expect(find.text('Đã xác nhận nút trên thẻ'), findsNothing);
      reply.complete('CQ1:pressed');
      await t.pumpAndSettle();
      expect(find.text('Đã xác nhận nút trên thẻ'), findsOneWidget);
      expect(find.text('Đã liên kết'), findsNothing);
      expect(
        find.textContaining('không phải kết nối hay bằng chứng sở hữu'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'Cancel ignores even a late pressed reply and leaves scan available',
    (t) async {
      final reply = Completer<String>();
      var cancelled = false;
      messenger.setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'discover':
            return [
              {'handle': 'h', 'name': 'Thẻ thường', 'protocol': 1},
            ];
          case 'inspect':
            return 'CQ1:ordinary:unclaimed';
          case 'confirm':
            return reply.future;
          case 'cancel':
            cancelled = true;
            return null;
          default:
            fail('Unexpected method: ${call.method}');
        }
      });
      await t.pumpWidget(const MaterialApp(home: NearbyPage()));
      await t.tap(find.text('Quét Bluetooth'));
      await t.pumpAndSettle();
      await t.tap(find.text('Thẻ thường 1'));
      await t.pump();
      await t.tap(find.text('Hủy xác nhận'));
      await t.pumpAndSettle();
      expect(cancelled, isTrue);
      reply.complete('CQ1:pressed');
      await t.pumpAndSettle();
      expect(find.text('Đã xác nhận nút trên thẻ'), findsNothing);
      expect(find.text('Quét Bluetooth'), findsOneWidget);
    },
  );
  testWidgets(
    'Expired button window allows another attempt without claiming the tag',
    (t) async {
      messenger.setMockMethodCallHandler(ch, (call) async {
        if (call.method == 'discover') {
          return [
            {'handle': 'h', 'protocol': 1},
          ];
        }
        throw PlatformException(code: 'timeout');
      });
      await t.pumpWidget(const MaterialApp(home: NearbyPage()));
      await t.tap(find.text('Quét Bluetooth'));
      await t.pumpAndSettle();
      await t.tap(find.text('Thẻ thường 1'));
      await t.pumpAndSettle();
      expect(find.textContaining('Hết thời gian xác nhận'), findsOneWidget);
      expect(find.text('Đã xác nhận nút trên thẻ'), findsNothing);
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, 'Thẻ thường 1')).onTap,
        isNotNull,
      );
    },
  );
  testWidgets('Leaving the scan page closes an in-progress confirmation', (
    t,
  ) async {
    final reply = Completer<String>();
    var cancels = 0;
    messenger.setMockMethodCallHandler(ch, (call) async {
      switch (call.method) {
        case 'discover':
          return [
            {'handle': 'h', 'protocol': 1},
          ];
        case 'confirm':
          return reply.future;
        case 'cancel':
          cancels++;
          return null;
        default:
          fail('Unexpected method: ${call.method}');
      }
    });
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push<void>(MaterialPageRoute(builder: (_) => const NearbyPage())),
            child: const Text('Mở'),
          ),
        ),
      ),
    );
    await t.tap(find.text('Mở'));
    await t.pumpAndSettle();
    await t.tap(find.text('Quét Bluetooth'));
    await t.pumpAndSettle();
    await t.tap(find.text('Thẻ thường 1'));
    await t.pump();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(cancels, 1);
    reply.complete('CQ1:pressed');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Mở'), findsOneWidget);
  });
  testWidgets('Expired scan handle requires a fresh scan', (t) async {
    messenger.setMockMethodCallHandler(ch, (call) async {
      if (call.method == 'discover') {
        return [
          {'handle': 't', 'name': 'Thẻ thường', 'protocol': 1},
        ];
      }
      throw PlatformException(code: 'invalid');
    });
    await t.pumpWidget(const MaterialApp(home: NearbyPage()));
    await t.tap(find.text('Quét Bluetooth'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Đọc thông tin thẻ 1'));
    await t.pumpAndSettle();
    expect(find.text('Thẻ thường 1'), findsNothing);
    expect(find.textContaining('quét lại', findRichText: true), findsOneWidget);
  });
  testWidgets(
    'Denied Bluetooth permission allows retry without showing previous tags',
    (t) async {
      messenger.setMockMethodCallHandler(
        ch,
        (_) async => throw PlatformException(code: 'permission'),
      );
      await t.pumpWidget(const MaterialApp(home: NearbyPage()));
      await t.tap(find.text('Quét Bluetooth'));
      await t.pumpAndSettle();
      expect(find.textContaining('quyền Bluetooth'), findsOneWidget);
      expect(find.text('Quét Bluetooth'), findsOneWidget);
      expect(find.text('Thẻ thường 1'), findsNothing);
    },
  );
}
