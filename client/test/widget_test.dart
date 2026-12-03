import 'package:chong_quen/inventory.dart';
import 'package:chong_quen/main.dart';
import 'package:chong_quen/welcome.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Nút Google ở màn rộng gọi một lần và nhường chỗ cho tiến trình',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1024, 550);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      var called = 0;
      Widget app({bool busy = false}) => MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: busy ? ThemeMode.dark : ThemeMode.light,
        home: WelcomeScreen(
          onGoogle: () => called++,
          progress: busy ? 'Đang kết nối với Google' : null,
        ),
      );
      await t.pumpWidget(app());
      final action = find.widgetWithText(
        OutlinedButton,
        'Đăng nhập bằng Google',
      );
      expect(action.hitTestable(), findsOneWidget);
      await t.tap(action);
      expect(called, 1);
      await t.pumpWidget(app(busy: true));
      await t.pump(const Duration(milliseconds: 250));
      expect(action, findsNothing);
      expect(find.text('Đang kết nối với Google'), findsOneWidget);
      expect(find.text('Tìm thẻ ở gần'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Android đọc được thông tin công khai trước khi cấu hình tài khoản',
    (t) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await t.pumpWidget(const MyApp());
        await t.pumpAndSettle();
        final navigation = find.byType(NavigationBar);
        final ordinary = find.descendant(
          of: navigation,
          matching: find.text('Thẻ thường'),
        );
        expect(ordinary.hitTestable(), findsOneWidget);
        await t.tap(ordinary);
        await t.pumpAndSettle();
        expect(find.text('Thêm thẻ'), findsNothing);
        await t.tap(find.text('Tìm thẻ ở gần'));
        await t.pumpAndSettle();
        expect(find.text('Quét Bluetooth'), findsOneWidget);
        expect(find.byType(InventoryView), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
  testWidgets('Thiếu cấu hình không mở kho đồ hay đăng nhập giả', (t) async {
    await t.pumpWidget(const MyApp());
    await t.pumpAndSettle();
    final navigation = find.byType(NavigationBar);
    final account = find.descendant(
      of: navigation,
      matching: find.text('Tài khoản'),
    );
    expect(find.text('Tạo nhóm'), findsNothing);
    expect(account.hitTestable(), findsOneWidget);
    await t.tap(account);
    await t.pumpAndSettle();
    expect(find.textContaining('Chưa thiết lập đăng nhập'), findsOneWidget);
    expect(find.byType(InventoryView), findsNothing);
    expect(find.text('Đăng nhập bằng Google'), findsNothing);
    expect(navigation, findsOneWidget);
  });

  testWidgets('Bốn mục luôn hiện và bấm được ở 375 dp với chữ 200%', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(375, 667);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await t.pumpWidget(const MyApp());
      await t.pumpAndSettle();
      final navigation = find.byType(NavigationBar);
      for (final label in ['Nhóm', 'Thẻ thường', 'Thẻ đặc biệt', 'Tài khoản']) {
        expect(
          find
              .descendant(of: navigation, matching: find.text(label))
              .hitTestable(),
          findsOneWidget,
        );
      }
      await t.tap(
        find.descendant(of: navigation, matching: find.text('Thẻ thường')),
      );
      await t.pumpAndSettle();
      expect(t.widget<NavigationBar>(navigation).selectedIndex, 1);
      final nearby = find.text('Tìm thẻ ở gần');
      expect(nearby, findsOneWidget);
      expect(
        nearby.hitTestable(),
        findsOneWidget,
        reason: 'Nút quét ở ${t.getRect(nearby)}',
      );
      await t.tap(nearby);
      await t.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Tìm thẻ ở gần'), findsOneWidget);
      final scan = find.text('Quét Bluetooth');
      if (scan.hitTestable().evaluate().isEmpty) {
        await t.scrollUntilVisible(scan, 160);
      }
      expect(scan.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Màn rộng giữ bốn mục và không mở kho khi chưa đăng nhập', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1240, 820);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(const MyApp());
    for (final label in ['Nhóm', 'Thẻ thường', 'Thẻ đặc biệt', 'Tài khoản']) {
      expect(
        find.widgetWithText(ListTile, label).hitTestable(),
        findsOneWidget,
      );
    }
    await t.tap(find.widgetWithText(ListTile, 'Thẻ thường'));
    await t.pumpAndSettle();
    expect(find.byType(InventoryView), findsNothing);
    expect(find.text('Tìm thẻ ở gần'), findsNothing);
    await t.tap(find.widgetWithText(ListTile, 'Tài khoản'));
    await t.pumpAndSettle();
    expect(find.textContaining('Chưa thiết lập đăng nhập'), findsOneWidget);
  }, variant: TargetPlatformVariant({TargetPlatform.windows}));
}
