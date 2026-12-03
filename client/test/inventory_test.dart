import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:chong_quen/inventory.dart';
import 'package:chong_quen/main.dart' show HistoryView;
import 'package:chong_quen/service.dart' show TagAppearance;
import 'package:chong_quen/tag_radio.dart';

void main() {
  const groups = [
    {'id': 'g', 'name': 'Đi làm', 'enabled': true, 'is_default': false},
  ];
  const tags = [
    {'id': 'v', 'group_id': 'g', 'name': 'Ví da'},
    {'id': 'b', 'group_id': 'g', 'name': 'Ba lô'},
  ];
  const cq4Tags = [
    {
      'id': 'v',
      'group_id': 'g',
      'name': 'Ví da',
      'ble_id': 'CQ-0000000000000001',
      'desired_version': 3,
      'applied_version': 2,
    },
    {
      'id': 'b',
      'group_id': 'g',
      'name': 'Ba lô',
      'ble_id': 'CQ-0000000000000002',
      'desired_version': 3,
      'applied_version': 3,
    },
  ];
  const reports = [
    {
      'tag_id': 'v',
      'observer_id': 'b',
      'state': 'missing',
      'observed_at': '2026-11-29T14:37:00',
    },
    {
      'tag_id': 'v',
      'observer_id': 'b',
      'state': 'seen',
      'observed_at': '2026-11-29T14:32:00',
    },
  ];
  Widget screen({
    double width = 1000,
    List<Map<String, dynamic>> obs = reports,
    Future<void> Function(String)? create,
    List<Map<String, dynamic>> devices = tags,
    Future<void> Function(String, bool)? enable,
    Future<void> Function(String)? remove,
    Future<void> Function(String)? readGroup,
    void Function(String? group)? addTag,
    Future<void> Function(String?)? sync,
    Future<void> Function(String)? readTag,
    Future<void> Function(String)? syncTag,
    Future<void> Function(String)? ring,
    Future<void> Function(String, int)? setPower,
    bool tagsOnly = false,
    bool offline = false,
    Future<void> Function(String, String, String, TagAppearance?)? edit,
    List<Map<String, dynamic>> groupRows = groups,
    String? refreshError,
    Map<String, GroupReading> readings = const {},
    Map<String, GroupReading> tagReadings = const {},
  }) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          child: InventoryView(
            tagsOnly: tagsOnly,
            onAddTag: addTag,
            groups: groupRows,
            tags: devices,
            onEditTag: edit,
            onEnableGroup: enable,
            onRemoveTag: remove,
            onReadGroup: readGroup,
            onSync: sync,
            onReadTag: readTag,
            onSyncTag: syncTag,
            onRing: ring,
            onSetPower: setPower,
            observations: obs,
            refreshError: refreshError,
            readings: readings,
            tagReadings: tagReadings,
            offline: offline,
            onReload: () async {},
            onCreateGroup: create ?? (_) async {},
            onRenameGroup: (_, _) async {},
            onDeleteGroup: (_) async {},
          ),
        ),
      ),
    ),
  );
  testWidgets(
    'A group change stays pending until each tag confirms its desired version',
    (t) async {
      String? request;
      final devices = [
        <String, dynamic>{
          ...tags.first,
          'desired_version': 3,
          'applied_version': 2,
        },
      ];
      await t.pumpWidget(
        screen(
          width: 390,
          devices: devices,
          enable: (id, value) async {
            request = '$id:$value';
          },
        ),
      );
      expect(find.text('Chờ đồng bộ với thẻ'), findsOneWidget);
      await t.tap(find.byTooltip('Tùy chọn nhóm Đi làm'));
      await t.pumpAndSettle();
      await t.tap(find.text('Yêu cầu tắt chống quên'));
      await t.pumpAndSettle();
      expect(request, 'g:false');
      expect(find.text('Chờ đồng bộ với thẻ'), findsOneWidget);
      await t.pumpWidget(
        screen(
          width: 390,
          devices: [
            {...devices.first, 'applied_version': 3},
          ],
        ),
      );
      expect(find.text('Chờ đồng bộ với thẻ'), findsNothing);
    },
  );
  testWidgets('Chi tiết nhóm hiển thị tiến độ từ xác nhận từng thẻ', (t) async {
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [
          {...tags.first, 'desired_version': 3, 'applied_version': 3},
          {...tags.last, 'desired_version': 5, 'applied_version': 4},
        ],
      ),
    );
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    expect(find.text('1/2 thẻ đã áp dụng cấu hình'), findsOneWidget);
    final progress = t.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, .5);
  });

  testWidgets('Mở nhóm đã đồng bộ tự đọc đúng một lần', (t) async {
    final requests = <String>[];
    final devices = [
      {
        ...tags.first,
        'ble_id': 'CQ-0000000000000001',
        'desired_version': 3,
        'applied_version': 3,
      },
      {
        ...tags.last,
        'ble_id': 'CQ-0000000000000002',
        'desired_version': 3,
        'applied_version': 3,
      },
    ];
    Widget app() => screen(
      width: 390,
      devices: devices,
      readGroup: (id) async => requests.add(id),
    );
    await t.pumpWidget(app());
    expect(requests, isEmpty);
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    expect(requests, ['g']);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    expect(requests, ['g']);
  });

  testWidgets('Lỗi làm mới không che danh sách đã tải', (t) async {
    await t.pumpWidget(screen(width: 390, refreshError: 'Mất kết nối.'));
    expect(find.text('Đang hiển thị dữ liệu đã tải'), findsOneWidget);
    expect(find.text('Mất kết nối.'), findsOneWidget);
    expect(find.text('Chưa thấy Ví da'), findsOneWidget);
  });

  testWidgets('Danh sách nhóm ưu tiên lần đọc BLE mới và ghi rõ thẻ nguồn', (
    t,
  ) async {
    final current = GroupReading('b', DateTime(2026, 11, 29, 14, 42), {
      'v': SeenByTag.seen,
    }, 17);
    await t.pumpWidget(screen(width: 390, readings: {'g': current}));
    expect(find.text('Chưa thấy Ví da'), findsNothing);
    expect(
      find.textContaining(RegExp(r'^Ba lô thấy .*14:42$')),
      findsOneWidget,
    );
  });

  testWidgets('Web chỉ hướng dẫn thêm thẻ trên Android, không quét giả', (
    t,
  ) async {
    await t.pumpWidget(
      screen(width: 390, devices: [], obs: [], tagsOnly: true),
    );
    expect(
      find.text('Mở ứng dụng Android để thêm thẻ qua Bluetooth.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Thêm thẻ'), findsNothing);
  }, variant: TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets(
    'Chi tiết trên web chỉ dẫn Android, không mở tác vụ BLE',
    (t) async {
      await t.pumpWidget(
        screen(
          width: 390,
          devices: cq4Tags,
          obs: [],
          tagsOnly: true,
          addTag: (_) => fail('Không quét BLE'),
          sync: (_) async => fail('Không đồng bộ BLE'),
          readTag: (_) async => fail('Không đọc BLE'),
          syncTag: (_) async => fail('Không đồng bộ BLE'),
          ring: (_) async => fail('Không phát âm BLE'),
          setPower: (_, _) async {},
        ),
      );
      expect(find.text('Thêm thẻ'), findsNothing);
      expect(find.text('Đồng bộ thẻ'), findsNothing);
      await t.tap(find.text('Ví da'));
      await t.pumpAndSettle();
      expect(find.textContaining('Android'), findsOneWidget);
      expect(find.text('Đọc trạng thái thẻ'), findsNothing);
      expect(find.text('Đồng bộ thẻ này'), findsNothing);
      expect(find.text('Phát âm tìm thẻ'), findsNothing);
      expect(
        t
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Công suất Bluetooth'),
            )
            .onPressed,
        isNotNull,
      );
    },
    variant: TargetPlatformVariant({
      kIsWeb ? TargetPlatform.android : TargetPlatform.windows,
    }),
  );

  testWidgets('Tác vụ Bluetooth ở chi tiết chỉ gửi ID thẻ đã chọn', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final actions = <(String, String)>[];
    Widget app(List<Map<String, dynamic>> devices) => screen(
      obs: [],
      devices: devices,
      tagsOnly: true,
      readTag: (id) async => actions.add(('read', id)),
      syncTag: (id) async => actions.add(('sync', id)),
      ring: (id) async => actions.add(('ring', id)),
    );
    await t.pumpWidget(app(cq4Tags));
    await t.tap(find.text('Ví da'));
    await t.pumpAndSettle();
    expect(actions, isEmpty);
    final read = find.text('Đọc trạng thái thẻ');
    final sync = find.text('Đồng bộ thẻ này');
    final ring = find.text('Phát âm tìm thẻ');
    for (final action in [read, sync, ring]) {
      expect(action.hitTestable(), findsOneWidget);
      await t.tap(action);
      await t.pumpAndSettle();
    }
    expect(actions, [('read', 'v'), ('sync', 'v'), ('ring', 'v')]);
    expect(find.textContaining('Đã đọc trực tiếp'), findsNothing);
    expect(find.text('Cấu hình thẻ: Chờ đồng bộ'), findsOneWidget);
    await t.pumpWidget(
      app([
        {...cq4Tags.first, 'applied_version': 3},
        cq4Tags.last,
      ]),
    );
    await t.pumpAndSettle();
    expect(sync, findsNothing);
    expect(find.text('Cấu hình thẻ: Đã áp dụng'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pumpWidget(
      app([
        {...tags.first, 'desired_version': 3, 'applied_version': 2},
        cq4Tags.last,
      ]),
    );
    await t.tap(find.text('Ví da'));
    await t.pumpAndSettle();
    expect(sync, findsNothing);
    expect(read, findsNothing);
    expect(ring, findsNothing);
  });

  testWidgets('Chỉ thẻ nguồn hiện giờ đọc trực tiếp và lỗi cảm biến', (
    t,
  ) async {
    final snapshot = GroupReading('v', DateTime(2026, 11, 29, 14, 42), {
      'b': SeenByTag.checking,
    }, 0);
    Widget app(Map<String, GroupReading> tagReadings) => screen(
      width: 390,
      devices: cq4Tags,
      tagsOnly: true,
      tagReadings: tagReadings,
    );
    await t.pumpWidget(app({}));
    await t.tap(find.text('Chưa thấy Ví da'));
    await t.pumpAndSettle();
    final time = find.textContaining(
      'Đã đọc trực tiếp qua Bluetooth lúc 14:42',
    );
    final sensor = find.text('Thẻ báo không đọc được cảm biến chuyển động.');
    expect(time, findsNothing);
    await t.pumpWidget(app({'v': snapshot, 'b': snapshot}));
    await t.pumpAndSettle();
    expect(time, findsOneWidget);
    expect(sensor, findsOneWidget);
    expect(find.text('Pin: Chưa có dữ liệu'), findsOneWidget);
    expect(find.textContaining('Ba lô thấy Ví da lúc'), findsOneWidget);
    expect(find.text('Đang kết nối'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.text('Ba lô'));
    await t.pumpAndSettle();
    expect(time, findsNothing);
    expect(sensor, findsNothing);
  });

  testWidgets('Ngoại tuyến vẫn đọc và phát âm, không gửi thay đổi', (t) async {
    final actions = <(String, String)>[];
    Widget app({bool writesProvided = true}) => screen(
      width: 390,
      obs: [],
      devices: cq4Tags,
      tagsOnly: true,
      offline: true,
      groupRows: [
        ...groups,
        {'id': 'default', 'name': 'Chưa phân nhóm', 'is_default': true},
      ],
      readTag: (id) async => actions.add(('read', id)),
      ring: (id) async => actions.add(('ring', id)),
      addTag: writesProvided ? (_) => fail('Không thêm thẻ ngoại tuyến') : null,
      sync: writesProvided
          ? (_) async => fail('Không đồng bộ ngoại tuyến')
          : null,
      syncTag: writesProvided
          ? (_) async => fail('Không đồng bộ thẻ ngoại tuyến')
          : null,
      edit: (_, _, _, _) async => fail('Không sửa thẻ ngoại tuyến'),
      remove: (_) async => fail('Không gỡ thẻ ngoại tuyến'),
      setPower: (_, _) async => fail('Không đổi công suất ngoại tuyến'),
    );
    await t.pumpWidget(app());
    ButtonStyleButton button(String label) => t.widget<ButtonStyleButton>(
      find
          .ancestor(
            of: find.text(label),
            matching: find.bySubtype<ButtonStyleButton>(),
          )
          .first,
    );
    expect(button('Thêm thẻ').onPressed, isNull);
    expect(button('Đồng bộ thẻ').onPressed, isNull);
    await t.pumpWidget(app(writesProvided: false));
    expect(find.textContaining('mở ứng dụng Android'), findsNothing);
    await t.pumpWidget(app());
    await t.tap(find.text('Ví da'));
    await t.pumpAndSettle();
    expect(find.textContaining('Dữ liệu tài khoản đã lưu'), findsOneWidget);
    for (final label in [
      'Đồng bộ thẻ này',
      'Chỉnh sửa thẻ',
      'Công suất Bluetooth',
      'Tách khỏi nhóm',
      'Gỡ thẻ',
    ]) {
      expect(button(label).onPressed, isNull, reason: label);
    }
    await t.tap(find.text('Đọc trạng thái thẻ').hitTestable());
    await t.pumpAndSettle();
    await t.tap(find.text('Phát âm tìm thẻ').hitTestable());
    await t.pumpAndSettle();
    expect(actions, [('read', 'v'), ('ring', 'v')]);
    expect(find.textContaining('Đã đọc trực tiếp'), findsNothing);
    expect(find.text('Cấu hình thẻ: Chờ đồng bộ'), findsOneWidget);

    await t.pageBack();
    await t.pumpAndSettle();
    await t.pumpWidget(
      screen(
        width: 390,
        devices: cq4Tags,
        offline: true,
        enable: (_, _) async => fail('Không sửa nhóm ngoại tuyến'),
      ),
    );
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    expect(
      t.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
    expect(find.textContaining('Dùng Android ở gần'), findsNothing);
  });

  testWidgets('Kho trống có thể tạo nhóm, không dẫn sang đăng ký thẻ', (
    t,
  ) async {
    final created = <String>[];
    await t.pumpWidget(
      screen(
        width: 375,
        devices: [],
        groupRows: [],
        create: (n) async => created.add(n),
      ),
    );
    expect(find.textContaining('Supabase'), findsNothing);
    expect(find.textContaining('Thêm thẻ'), findsNothing);
    await t.tap(find.widgetWithText(FilledButton, 'Tạo nhóm').hitTestable());
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), 'Đi học');
    await t.pump();
    await t.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Tạo nhóm'),
      ),
    );
    await t.pumpAndSettle();
    expect(created, ['Đi học']);
  });

  testWidgets(
    'Thẻ cũ vẫn xuất hiện nhưng không hiện ID đăng ký trong chi tiết',
    (t) async {
      await t.pumpWidget(
        screen(
          width: 375,
          obs: [],
          devices: [
            {...tags.first, 'registered_device_id': 'CQ-0011223344556677'},
          ],
        ),
      );
      await t.tap(find.text('Ví da'));
      await t.pumpAndSettle();
      expect(find.text('Chi tiết thẻ'), findsOneWidget);
      expect(find.textContaining('CQ-0011223344556677'), findsNothing);
    },
  );

  testWidgets('Tên mặc định bằng ID cũ không lộ ra kho hoặc lịch sử', (
    t,
  ) async {
    const oldId = 'CQ-0011223344556677';
    final oldTags = [
      {...tags.first, 'name': oldId, 'registered_device_id': oldId},
      tags.last,
    ];
    await t.pumpWidget(screen(width: 375, devices: oldTags));
    expect(find.textContaining(oldId), findsNothing);
    expect(find.text('Chưa thấy Thẻ chưa đặt tên'), findsOneWidget);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryView(
            data: (groups: groups, tags: oldTags, observations: reports),
          ),
        ),
      ),
    );
    expect(find.textContaining(oldId), findsNothing);
    expect(find.text('Chưa thấy Thẻ chưa đặt tên'), findsOneWidget);
  });

  testWidgets('Web rộng mở nhóm và thành viên trong cùng khung', (t) async {
    t.view.physicalSize = const Size(1160, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(screen());
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    expect(find.text('Nhóm của bạn'), findsOneWidget);
    expect(find.text('2 thẻ trong nhóm'), findsOneWidget);
    await t.tap(find.widgetWithText(ListTile, 'Ví da'));
    await t.pumpAndSettle();
    expect(find.text('Nhóm của bạn'), findsOneWidget);
    expect(find.text('Nhóm chưa thấy món này'), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'Đi làm'));
    await t.pumpAndSettle();
    expect(find.text('2 thẻ trong nhóm'), findsOneWidget);
  });

  testWidgets(
    'Thẻ thường có luồng thêm và chi tiết riêng, không phải danh sách nhóm',
    (t) async {
      final additions = <String?>[];
      await t.pumpWidget(
        screen(width: 390, addTag: additions.add, tagsOnly: true),
      );
      expect(find.byTooltip('Xem nhóm Đi làm'), findsNothing);
      expect(find.byTooltip('Tạo nhóm'), findsNothing);
      expect(find.text('Pin: Chưa có dữ liệu'), findsWidgets);
      await t.tap(find.widgetWithText(FilledButton, 'Thêm thẻ'));
      await t.pumpAndSettle();
      expect(additions, [null]);
      await t.tap(find.text('Chưa thấy Ví da'));
      await t.pumpAndSettle();
      expect(find.text('Chi tiết thẻ'), findsOneWidget);
    },
  );

  testWidgets('Thêm thẻ mới trong nhóm ghi nhớ đúng nhóm đích', (t) async {
    final additions = <String?>[];
    await t.pumpWidget(screen(width: 390, addTag: additions.add));
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    final add = find.text('Thêm thẻ mới vào nhóm');
    if (add.hitTestable().evaluate().isEmpty) {
      await t.scrollUntilVisible(add, 220);
    }
    await t.tap(add);
    expect(additions, ['g']);
  });

  testWidgets('Thêm thẻ có sẵn vào nhóm qua thao tác chuyển nhóm thật', (
    t,
  ) async {
    final saves = <(String, String, String)>[];
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [
          tags.first,
          {...tags.last, 'group_id': 'other'},
        ],
        groupRows: [
          ...groups,
          {'id': 'other', 'name': 'Đi học'},
        ],
        edit: (id, name, group, _) async => saves.add((id, name, group)),
      ),
    );
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    final move = find.text('Chuyển thẻ có sẵn vào nhóm');
    await t.ensureVisible(move);
    await t.tap(move);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ListTile, 'Ba lô'));
    await t.pumpAndSettle();
    expect(saves, isEmpty);
    await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
    await t.pumpAndSettle();
    expect(saves, [('b', 'Ba lô', 'g')]);
  });

  testWidgets(
    'Tách thẻ khỏi nhóm đưa về Chưa phân nhóm, không gỡ khỏi tài khoản',
    (t) async {
      final saves = <(String, String, String)>[];
      await t.pumpWidget(
        screen(
          width: 390,
          groupRows: [
            ...groups,
            {'id': 'default', 'name': 'Chưa phân nhóm', 'is_default': true},
          ],
          edit: (id, name, group, _) async => saves.add((id, name, group)),
          remove: (_) async => fail('Tách nhóm không phải gỡ thẻ'),
        ),
      );
      await t.tap(find.text('Chưa thấy Ví da'));
      await t.pumpAndSettle();
      final detach = find.text('Tách khỏi nhóm');
      await t.scrollUntilVisible(detach, 160);
      await t.tap(detach);
      await t.pumpAndSettle();
      expect(saves, isEmpty);
      await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
      await t.pumpAndSettle();
      expect(saves, [('v', 'Ví da', 'default')]);
    },
  );

  testWidgets('Nhóm một thẻ không thể chống quên và chi tiết báo chờ', (
    t,
  ) async {
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [
          {...tags.first, 'desired_version': 3, 'applied_version': 2},
        ],
      ),
    );
    expect(find.text('Cần ít nhất 2 thẻ để chống quên.'), findsOneWidget);
    await t.tap(find.text('Chưa thấy Ví da'));
    await t.pumpAndSettle();
    expect(find.text('Cấu hình thẻ: Chờ đồng bộ'), findsOneWidget);
  });

  testWidgets('Chi tiết nhóm đang tắt báo chưa đủ thành viên để chống quên', (
    t,
  ) async {
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [tags.first],
        groupRows: [
          {...groups.first, 'enabled': false},
        ],
        enable: (_, _) async => fail('Không bật chống quên cho nhóm một thẻ'),
        addTag: (_) {},
      ),
    );
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    expect(find.text('Chưa đủ thành viên để chống quên'), findsOneWidget);
    expect(
      t.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
    final add = find.text('Thêm thẻ mới vào nhóm');
    expect(add.hitTestable(), findsOneWidget);
    expect(
      t.getTopLeft(add).dy,
      lessThan(t.getTopLeft(find.text('Thành viên')).dy),
    );
  });

  testWidgets('Mở nhóm xem từng thẻ và trạng thái đồng bộ thực', (t) async {
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [
          {...tags.first, 'desired_version': 3, 'applied_version': 2},
          {...tags.last, 'desired_version': 3, 'applied_version': 3},
          {
            'id': 'removed',
            'name': 'Thẻ đã gỡ',
            'group_id': 'g',
            'revoked_at': '2026-11-29T15:00:00Z',
          },
        ],
      ),
    );
    await t.tap(find.byTooltip('Xem nhóm Đi làm'));
    await t.pumpAndSettle();
    expect(find.text('Chi tiết nhóm'), findsOneWidget);
    expect(find.text('2 thẻ trong nhóm'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Ví da'), findsOneWidget);
    expect(find.text('Chờ đồng bộ'), findsOneWidget);
    expect(find.text('Đã áp dụng cấu hình'), findsOneWidget);
    expect(find.text('Thẻ đã gỡ'), findsNothing);
    expect(find.text('Đang ở gần'), findsNothing);
    await t.tap(find.widgetWithText(ListTile, 'Ví da'));
    await t.pumpAndSettle();
    expect(find.text('Chi tiết thẻ'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Chi tiết nhóm'), findsOneWidget);
  });

  testWidgets('Thẻ đã gỡ không còn hoạt động nhưng giữ tên trong lịch sử', (
    t,
  ) async {
    final devices = [
      {
        ...tags.first,
        'revoked_at': '2026-11-29T15:00:00Z',
        'desired_version': 2,
      },
      tags.last,
    ];
    await t.pumpWidget(screen(devices: devices));
    expect(find.textContaining('Ví da'), findsNothing);
    expect(find.text('Chờ đồng bộ với thẻ'), findsNothing);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryView(
            data: (groups: groups, tags: devices, observations: reports),
          ),
        ),
      ),
    );
    expect(find.text('Chưa thấy Ví da'), findsOneWidget);
  });
  testWidgets(
    'Archived tag stays out of inventory but still names a report source',
    (t) async {
      await t.pumpWidget(
        screen(
          width: 390,
          devices: [
            tags.first,
            {...tags.last, 'revoked_at': '2026-11-29T15:30:00Z'},
          ],
        ),
      );
      expect(find.widgetWithText(ListTile, 'Ba lô'), findsNothing);
      expect(find.textContaining('Ba lô ghi nhận'), findsOneWidget);
    },
  );
  testWidgets('Biểu tượng đã lưu thắng gợi ý từ tên thẻ', (t) async {
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [
          {...tags.first, 'icon': 'key', 'color': 'blue'},
        ],
      ),
    );
    final tile = find.widgetWithText(ListTile, 'Chưa thấy Ví da');
    final icon = find.descendant(
      of: tile,
      matching: find.byIcon(Icons.key_outlined),
    );
    expect(icon, findsOneWidget);
    final color = t.widget<Icon>(icon).color!;
    expect(color.b, greaterThan(color.r));
  });

  testWidgets('Chỉnh tên, nhóm và ngoại hình bằng một lần lưu', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final saves = <(String, String, String, TagAppearance?)>[];
    await t.pumpWidget(
      screen(
        width: 390,
        devices: [
          {...tags.first, 'icon': null, 'color': null},
        ],
        groupRows: [
          ...groups,
          {'id': 'new', 'name': 'Cuối tuần'},
        ],
        edit: (id, name, group, appearance) async =>
            saves.add((id, name, group, appearance)),
      ),
    );
    await t.tap(find.text('Chưa thấy Ví da'));
    await t.pumpAndSettle();
    final editButton = find.widgetWithText(FilledButton, 'Chỉnh sửa thẻ');
    await t.scrollUntilVisible(editButton, 160);
    await t.ensureVisible(editButton);
    await t.pumpAndSettle();
    await t.tap(editButton);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.widgetWithText(AppBar, 'Chỉnh sửa thẻ'), findsOneWidget);
    await t.enterText(find.byType(TextFormField), ' Ví mới ');
    final fields = find.byType(DropdownButtonFormField<String>);
    await t.tap(fields.first);
    await t.pumpAndSettle();
    await t.tap(find.text('Cuối tuần').last);
    await t.pumpAndSettle();
    expect(fields, findsNWidgets(3));
    await t.ensureVisible(fields.at(1));
    await t.tap(fields.at(1));
    await t.pumpAndSettle();
    await t.tap(find.text('Chìa khóa').last);
    await t.pumpAndSettle();
    await t.ensureVisible(fields.at(2));
    await t.tap(fields.at(2));
    await t.pumpAndSettle();
    await t.tap(find.text('Xanh dương').last);
    await t.pumpAndSettle();
    await t.ensureVisible(find.widgetWithText(FilledButton, 'Lưu'));
    await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
    await t.pumpAndSettle();
    expect(saves, [('v', 'Ví mới', 'new', (icon: 'key', color: 'blue'))]);
  });
  testWidgets(
    'Thiết lập giữ dữ liệu nhập khi lưu lỗi, chọn sẵn nhóm mở từ kho',
    (t) async {
      t.view.physicalSize = const Size(375, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final attempts = <(String, String, String)>[];
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: const TextScaler.linear(1.4),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openTagEditor(
                  context,
                  {...tags.first, 'group_id': 'default'},
                  [
                    ...groups,
                    {
                      'id': 'default',
                      'name': 'Chưa phân nhóm',
                      'is_default': true,
                    },
                  ],
                  (id, name, group, _) async {
                    attempts.add((id, name, group));
                    if (attempts.length == 1) throw StateError('offline');
                  },
                  linked: true,
                  suggestedGroup: 'g',
                ),
                child: const Text('Mở thiết lập'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Mở thiết lập'));
      await t.pumpAndSettle();
      expect(find.text('Đã liên kết'), findsOneWidget);
      await t.enterText(find.byType(TextFormField), 'Ví mới');
      final save = find.widgetWithText(FilledButton, 'Lưu');
      await t.scrollUntilVisible(
        save,
        150,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.tap(save);
      await t.pumpAndSettle();
      expect(find.textContaining('Không lưu được'), findsOneWidget);
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pumpAndSettle();
      expect(attempts, [('v', 'Ví mới', 'g'), ('v', 'Ví mới', 'g')]);
      expect(find.text('Mở thiết lập'), findsOneWidget);
    },
  );

  testWidgets('Schema cũ vẫn lưu tên và nhóm, không gửi ngoại hình', (t) async {
    final saves = <(String, String, String, TagAppearance?)>[];
    await t.pumpWidget(
      screen(
        width: 390,
        edit: (id, name, group, appearance) async =>
            saves.add((id, name, group, appearance)),
      ),
    );
    await t.tap(find.text('Chưa thấy Ví da'));
    await t.pumpAndSettle();
    final editButton = find.widgetWithText(FilledButton, 'Chỉnh sửa thẻ');
    await t.scrollUntilVisible(editButton, 160);
    await t.ensureVisible(editButton);
    await t.pumpAndSettle();
    await t.tap(editButton);
    await t.pumpAndSettle();
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    expect(find.textContaining('Cần cập nhật cơ sở dữ liệu'), findsOneWidget);
    await t.enterText(find.byType(TextFormField), 'Ví mới');
    await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
    await t.pumpAndSettle();
    expect(saves, [('v', 'Ví mới', 'g', null)]);
  });

  testWidgets('Gỡ thẻ chỉ gửi yêu cầu sau khi xác nhận', (t) async {
    final removed = <String>[];
    await t.pumpWidget(
      screen(width: 390, remove: (id) async => removed.add(id)),
    );
    await t.tap(find.text('Chưa thấy Ví da'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Gỡ thẻ'), 200);
    await t.tap(find.text('Gỡ thẻ'));
    await t.pumpAndSettle();
    await t.tap(find.text('Giữ thẻ'));
    await t.pumpAndSettle();
    expect(removed, isEmpty);
    await t.tap(find.text('Gỡ thẻ'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Gỡ khỏi tài khoản'));
    await t.pumpAndSettle();
    expect(removed, ['v']);
  });
  testWidgets('Last confirmed sighting is not the time of a later absence', (
    t,
  ) async {
    await t.pumpWidget(screen(width: 390));
    expect(find.text('Chưa thấy Ví da'), findsOneWidget);
    expect(find.textContaining('14:32'), findsWidgets);
    await t.tap(find.text('Chưa thấy Ví da'));
    await t.pumpAndSettle();
    expect(find.textContaining('Ba lô thấy Ví da lúc'), findsOneWidget);
    expect(find.textContaining('14:37'), findsWidgets);
    expect(find.text('Đang ở gần'), findsNothing);
    expect(find.text('Phát âm tìm thẻ'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Chưa thấy Ví da'), findsOneWidget);
  });
  testWidgets(
    'Newer positive observation replaces absence; invalid dates are ignored',
    (t) async {
      await t.pumpWidget(
        screen(
          obs: [
            ...reports,
            {
              'tag_id': 'v',
              'observer_id': 'b',
              'state': 'seen',
              'observed_at': '2026-11-29T14:50:00',
            },
            {
              'tag_id': 'v',
              'observer_id': 'b',
              'state': 'missing',
              'observed_at': 'invalid',
            },
          ],
        ),
      );
      expect(find.text('Chưa thấy Ví da'), findsNothing);
      expect(find.textContaining('14:50'), findsWidgets);
      expect(find.text('Chưa có ghi nhận'), findsWidgets);
    },
  );
  testWidgets('A previous-day sighting includes a date in the list', (t) async {
    await t.pumpWidget(
      screen(
        width: 390,
        obs: [
          {
            'tag_id': 'v',
            'observer_id': 'b',
            'state': 'seen',
            'observed_at': '2021-02-03T07:41:00',
          },
        ],
      ),
    );
    expect(find.textContaining('03/02/2021'), findsOneWidget);
  });
  testWidgets(
    'An open detail page reflects a later reunion without reopening it',
    (t) async {
      await t.pumpWidget(screen(width: 390));
      await t.tap(find.text('Chưa thấy Ví da'));
      await t.pumpAndSettle();
      expect(find.text('Nhóm chưa thấy món này'), findsOneWidget);
      await t.pumpWidget(
        screen(
          width: 390,
          obs: [
            ...reports,
            {
              'tag_id': 'v',
              'observer_id': 'b',
              'state': 'seen',
              'observed_at': '2026-11-29T15:01:00',
            },
          ],
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Nhóm chưa thấy món này'), findsNothing);
      expect(find.textContaining('15:01'), findsOneWidget);
    },
  );
  testWidgets(
    'Last sighting names both objects in one accessible evidence panel',
    (t) async {
      await t.pumpWidget(screen(width: 390));
      await t.tap(find.text('Chưa thấy Ví da'));
      await t.pumpAndSettle();
      expect(
        find.bySemanticsLabel(
          RegExp('Lần cuối thấy cùng nhau: Ba lô và Ví da'),
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'History does not compete with the latest sighting until opened',
    (t) async {
      await t.pumpWidget(screen(width: 390));
      await t.tap(find.text('Chưa thấy Ví da'));
      await t.pumpAndSettle();
      expect(find.text('Ba lô không thấy thẻ'), findsNothing);
      await t.ensureVisible(find.text('Lịch sử ghi nhận'));
      await t.tap(find.text('Lịch sử ghi nhận'));
      await t.pumpAndSettle();
      expect(find.text('Ba lô không thấy thẻ'), findsOneWidget);
    },
  );
  testWidgets(
    'Create group submits a trimmed name, without pretending a tag was paired',
    (t) async {
      String? name;
      await t.pumpWidget(
        screen(
          create: (value) async {
            name = value;
          },
        ),
      );
      await t.tap(find.widgetWithText(FilledButton, 'Tạo nhóm').hitTestable());
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '  Cuối tuần  ');
      await t.pump();
      final submit = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Tạo nhóm'),
      );
      expect(t.widget<FilledButton>(submit).onPressed, isNotNull);
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(name, 'Cuối tuần');
    },
  );
}
