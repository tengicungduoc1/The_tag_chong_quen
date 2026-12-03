import 'package:flutter/material.dart';

import 'account.dart';
import 'service.dart';

bool vehicleDenied(Object error) =>
    error is ServiceError && (error.status == 401 || error.status == 403);
String vehicleName(RowData row) =>
    row['name'] is String && (row['name'] as String).trim().isNotEmpty
    ? row['name'] as String
    : 'Hộp xe';
String boxState(RowData row) =>
    row['revision'] is int && row['revision'] == row['applied_revision']
    ? 'Hộp đã xác nhận cấu hình'
    : 'Hộp chưa xác nhận cấu hình';
String monitorState(RowData row) => row['monitor_ready'] == true
    ? 'Thẻ giám sát đã xác nhận'
    : 'Chờ thẻ giám sát xác nhận';

Future<bool> confirmVehicle(
  BuildContext context,
  String title,
  String message,
  String label,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Quay lại'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(label),
          ),
        ],
      ),
    ) ==
    true;

class MonitorPage extends StatefulWidget {
  const MonitorPage({
    super.key,
    required this.account,
    required this.tag,
    required this.eligible,
    required this.load,
    required this.assign,
    this.sync,
  });
  final Account account;
  final RowData tag;
  final bool Function() eligible;
  final Future<List<RowData>> Function() load;
  final Future<void> Function(String id, bool assign) assign;
  final Future<void> Function(bool clear)? sync;

  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  List<RowData>? rows;
  String? selected, problem;
  bool busy = false;
  late final generation = widget.account.generation;
  bool get active =>
      mounted &&
      widget.account.generation == generation &&
      widget.account.session != null;

  @override
  void initState() {
    super.initState();
    widget.account.addListener(_invalidate);
    _run();
  }

  void _invalidate() {
    if (!active) {
      setState(() {
        rows = null;
        selected = null;
        busy = false;
      });
    }
  }

  @override
  void dispose() {
    widget.account.removeListener(_invalidate);
    super.dispose();
  }

  Future<void> _run([Future<void> Function()? change]) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      problem = null;
    });
    Object? failure;
    try {
      if (change != null) await change();
    } catch (error) {
      failure = error;
    }
    if (!active) return;
    try {
      final data = await widget.load();
      if (!active) return;
      setState(() {
        rows = data;
        if (assigned case final row?) {
          selected = row['tag_id'] as String;
        } else if (!data.any(
          (row) => row['tag_id'] == selected && row['monitor_id'] == null,
        )) {
          selected = null;
        }
        problem = failure == null ? null : 'Chưa lưu được chỉ định. Kiểm tra trạng thái hộp trước khi thử lại.';
      });
    } catch (error) {
      if (!active) return;
      setState(() {
        if (vehicleDenied(error)) {
          rows = null;
          selected = null;
        }
        problem = vehicleDenied(error)
            ? 'Không có quyền đọc danh sách hộp xe.'
            : 'Không tải được danh sách hộp xe.';
      });
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  RowData? get assigned =>
      rows?.where((row) => row['monitor_id'] == widget.tag['id']).firstOrNull;

  @override
  Widget build(BuildContext context) {
    final linked = assigned, theme = Theme.of(context);
    final canAct = !busy && problem == null && rows != null;
    final sync = widget.sync;
    return Scaffold(
      appBar: AppBar(title: const Text('Giám sát hộp xe')),
      body: !active
          ? const Center(child: Text('Đăng nhập để quản lý thẻ.'))
          : SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Text(
                    widget.tag['name'] as String? ?? 'Thẻ thường',
                    style: theme.textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Mỗi thẻ CQ4 trong nhóm chỉ giám sát một hộp. Chỉ định và xác nhận Bluetooth là hai bước riêng.',
                  ),
                  if (busy)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Đang cập nhật giám sát',
                    ),
                  if (problem != null)
                    Text(
                      problem!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: busy ? null : _run,
                      child: const Text('Tải lại hộp xe'),
                    ),
                  ),
                  if (linked != null) ...[
                    Text(
                      vehicleName(linked),
                      style: theme.textTheme.titleLarge,
                    ),
                    Text(monitorState(linked)),
                    Text(boxState(linked)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (sync != null)
                          FilledButton.tonal(
                            onPressed: canAct
                                ? () => _run(() => sync(false))
                                : null,
                            child: const Text('Đồng bộ giám sát'),
                          ),
                        OutlinedButton(
                          onPressed: !canAct
                              ? null
                              : () async {
                                  if (await confirmVehicle(
                                        context,
                                        'Bỏ chỉ định giám sát?',
                                        'Hộp nhận thay đổi khi liên lạc lại. Dùng Android để xóa khóa cũ trên thẻ.',
                                        'Xác nhận bỏ',
                                      ) &&
                                      active &&
                                      assigned?['tag_id'] == linked['tag_id']) {
                                    await _run(
                                      () => widget.assign(
                                        linked['tag_id'] as String,
                                        false,
                                      ),
                                    );
                                  }
                                },
                          child: const Text('Bỏ chỉ định'),
                        ),
                      ],
                    ),
                  ] else if (rows case final boxes?) ...[
                    const Text('Chưa chỉ định hộp cho thẻ này.'),
                    if (!widget.eligible())
                      const Text(
                        'Chuyển thẻ vào một nhóm thật để được chỉ định.',
                      ),
                    if (boxes.isEmpty)
                      const Text('Chưa có hộp. Mở Thẻ đặc biệt để thêm.'),
                    for (final row in boxes)
                      ListTile(
                        title: Text(vehicleName(row)),
                        subtitle: row['monitor_id'] != null
                            ? const Text('Đã gán một thẻ khác')
                            : null,
                        leading: Icon(
                          row['tag_id'] == selected
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                        ),
                        selected: row['tag_id'] == selected,
                        onTap:
                            !canAct ||
                                !widget.eligible() ||
                                row['monitor_id'] != null
                            ? null
                            : () => setState(
                                () => selected = row['tag_id'] as String,
                              ),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        FilledButton(
                          onPressed:
                              !canAct || selected == null || !widget.eligible()
                              ? null
                              : () =>
                                    _run(() => widget.assign(selected!, true)),
                          child: const Text('Chỉ định'),
                        ),
                        if (sync != null)
                          OutlinedButton(
                            onPressed: canAct
                                ? () => _run(() => sync(true))
                                : null,
                            child: const Text('Xóa khóa cũ trên thẻ'),
                          ),
                      ],
                    ),
                  ],
                  if (sync == null)
                    const Text(
                      'Dùng Android ở gần thẻ để đồng bộ hoặc xóa khóa qua Bluetooth.',
                    ),
                ],
              ),
            ),
    );
  }
}
