import 'dart:async';

import 'package:chong_quen/nearby.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vn.chongquen/nearby');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets(
    'Public CQ4 scan displays advertised state without access or claims',
    (tester) async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method != 'discover') fail('Unexpected ${call.method}');
        return [
          {
            'handle': 'opaque-1',
            'protocol': 4,
            'ble_id': 'CQ-0000000000000001',
            'owned': false,
          },
          {
            'handle': 'opaque-2',
            'protocol': 4,
            'ble_id': 'CQ-0000000000000002',
            'owned': true,
          },
        ];
      });
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const MaterialApp(home: NearbyPage()));
      expect(find.text('Tìm thẻ ở gần'), findsOneWidget);
      await tester.tap(find.text('Quét Bluetooth'));
      await tester.pumpAndSettle();
      expect(find.text('Quảng bá: chưa liên kết'), findsOneWidget);
      expect(find.text('Quảng bá: đã liên kết'), findsOneWidget);
      expect(
        find.textContaining('không phải kết nối hay bằng chứng sở hữu'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Không thể truy cập thẻ của tài khoản khác'),
        findsOneWidget,
      );
      expect(find.text('CQ-0000000000000001'), findsNothing);
      expect(find.text('opaque-1'), findsNothing);
      expect(find.text('Bắt đầu liên kết'), findsNothing);
      expect(find.byTooltip('Đọc thông tin thẻ 1'), findsNothing);
      final tile = find.widgetWithText(ListTile, 'Thẻ CQ4 1');
      expect(tester.widget<ListTile>(tile).onTap, isNull);
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Thẻ CQ4 2'))
            .onTap,
        isNull,
      );
      await tester.tap(find.text('Thẻ CQ4 1'));
      await tester.tap(find.text('Thẻ CQ4 2'));
      await tester.pumpAndSettle();
      expect(calls, ['discover']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Service-only candidates never open CQ1 characteristics', (
    tester,
  ) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method != 'discover') fail('Unexpected ${call.method}');
      return [
        {'handle': 'partial-cq4', 'protocol': 2, 'name': 'Thẻ thường'},
        {'handle': 'other', 'protocol': 3, 'name': 'Thẻ thường'},
      ];
    });
    await tester.pumpWidget(const MaterialApp(home: NearbyPage()));
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pumpAndSettle();
    expect(find.text('Chưa xác định phiên bản quảng bá'), findsNWidgets(2));
    expect(find.byTooltip('Đọc thông tin thẻ 1'), findsNothing);
    final first = find.widgetWithText(ListTile, 'Thẻ ở gần 1');
    expect(tester.widget<ListTile>(first).onTap, isNull);
    await tester.tap(find.text('Thẻ ở gần 1'));
    await tester.pumpAndSettle();
    expect(calls, ['discover']);
  });

  testWidgets('Scan is visible at 200 percent text size on a narrow phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'discover') fail('Unexpected ${call.method}');
      return <Object>[];
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(360, 640),
            textScaler: TextScaler.linear(2),
          ),
          child: NearbyPage(),
        ),
      ),
    );
    expect(tester.getBottomLeft(find.text('Quét Bluetooth')).dy, lessThan(640));
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.textContaining('Không tìm thấy thẻ'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Rescan clears old CQ4 results and uses fresh advertisements', (
    tester,
  ) async {
    final next = Completer<List<Map<String, Object>>>();
    var scans = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'discover') fail('Unexpected ${call.method}');
      scans++;
      if (scans == 1) {
        return [
          {
            'handle': 'old',
            'protocol': 4,
            'ble_id': 'CQ-0000000000000001',
            'owned': true,
          },
        ];
      }
      return next.future;
    });
    await tester.pumpWidget(const MaterialApp(home: NearbyPage()));
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pumpAndSettle();
    expect(find.text('Quảng bá: đã liên kết'), findsOneWidget);
    expect(find.textContaining('Không tìm thấy thẻ'), findsNothing);
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pump();
    expect(find.text('Quảng bá: đã liên kết'), findsNothing);
    next.complete([
      {
        'handle': 'new',
        'protocol': 4,
        'ble_id': 'CQ-0000000000000002',
        'owned': false,
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Quảng bá: chưa liên kết'), findsOneWidget);
    expect(find.text('Quảng bá: đã liên kết'), findsNothing);
    expect(scans, 2);
  });

  testWidgets('Permission failure clears results and permits empty rescan', (
    tester,
  ) async {
    var scans = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'discover') fail('Unexpected ${call.method}');
      scans++;
      if (scans == 1) {
        return [
          {
            'handle': 'old',
            'protocol': 4,
            'ble_id': 'CQ-0000000000000001',
            'owned': false,
          },
        ];
      }
      if (scans == 2) throw PlatformException(code: 'permission');
      return <Object>[];
    });
    await tester.pumpWidget(const MaterialApp(home: NearbyPage()));
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pumpAndSettle();
    expect(find.text('Quảng bá: chưa liên kết'), findsOneWidget);
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pumpAndSettle();
    expect(find.textContaining('quyền Bluetooth'), findsOneWidget);
    expect(find.text('Quảng bá: chưa liên kết'), findsNothing);
    await tester.tap(find.text('Quét Bluetooth'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Không tìm thấy thẻ'), findsOneWidget);
    expect(scans, 3);
  });
}
