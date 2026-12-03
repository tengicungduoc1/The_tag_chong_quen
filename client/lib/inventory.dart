import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import 'service.dart' show TagAppearance;
import 'tag_radio.dart';

typedef _Row = Map<String, dynamic>;

const _cachedInventory = 'Ngoại tuyến · Dữ liệu tài khoản đã lưu';
// ponytail: CQ4 chưa đo pin; chỉ hiện % khi có số đo hợp lệ từ thẻ.
const _unknownBattery = 'Pin: Chưa có dữ liệu';

DateTime? _time(_Row row) =>
    DateTime.tryParse('${row['observed_at']}')?.toLocal();
String _stamp(DateTime time) =>
    '${time.day.toString().padLeft(2, '0')}/${time.month.toString().padLeft(2, '0')}/${time.year} lúc ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
String _clock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
String _name(_Row row) => inventoryName(row);

String inventoryName(Map<String, dynamic> row) {
  final name = row['name'];
  return name is String && name != row['registered_device_id']
      ? name
      : 'Thẻ chưa đặt tên';
}

const _icons = {
  'tag': (Icons.sell_outlined, 'Thẻ'),
  'wallet': (Icons.account_balance_wallet_outlined, 'Ví'),
  'key': (Icons.key_outlined, 'Chìa khóa'),
  'bag': (Icons.backpack_outlined, 'Ba lô'),
};
const _colors = {
  'blue': (Colors.blue, 'Xanh dương'),
  'green': (Colors.green, 'Xanh lá'),
  'purple': (Colors.purple, 'Tím'),
  'orange': (Colors.orange, 'Cam'),
};

Widget _tagIcon(BuildContext context, _Row tag, {Color? fallback}) {
  final theme = Theme.of(context);
  final swatch = _colors[tag['color']]?.$1;
  return Icon(
    _glyph(tag),
    color:
        (theme.brightness == Brightness.dark
            ? swatch?.shade200
            : swatch?.shade900) ??
        fallback ??
        theme.colorScheme.onSurfaceVariant,
  );
}

IconData _glyph(_Row row) {
  final explicit = _icons[row['icon']]?.$1;
  if (explicit != null) return explicit;
  final type = _name(row).toLowerCase();
  if (type.contains('wallet') || type.contains('ví')) {
    return Icons.account_balance_wallet_outlined;
  }
  if (type.contains('key') || type.contains('chìa')) return Icons.key_outlined;
  if (type.contains('bag') || type.contains('ba lô') || type.contains('balo')) {
    return Icons.backpack_outlined;
  }
  return Icons.sell_outlined;
}

class InventoryView extends StatefulWidget {
  const InventoryView({
    super.key,
    required this.groups,
    required this.tags,
    required this.observations,
    required this.onReload,
    required this.onCreateGroup,
    required this.onRenameGroup,
    required this.onDeleteGroup,
    this.onEnableGroup,
    this.onRemoveTag,
    this.onEditTag,
    this.refreshError,
    this.groupError,
    this.tagError,
    this.evidenceError,
    this.groupsLoaded = true,
    this.tagsLoaded = true,
    this.refreshing = false,
    this.allowGroupWrites = true,
    this.allowTagWrites = true,
    this.onAddTag,
    this.onFindNearby,
    this.onSync,
    this.onReadGroup,
    this.onReadTag,
    this.onSyncTag,
    this.onReceiveHistory,
    this.onRing,
    this.onSetPower,
    this.onMonitor,
    this.readings = const {},
    this.tagReadings = const {},
    this.syncStages = const {},
    this.offline = false,
    this.radioBusy = false,
    this.tagsOnly = false,
  });
  final String? refreshError, groupError, tagError, evidenceError;
  final bool groupsLoaded,
      tagsLoaded,
      refreshing,
      allowGroupWrites,
      allowTagWrites;
  final Future<void> Function(String id, bool enabled)? onEnableGroup;
  final Future<void> Function(String id)? onRemoveTag;
  final Future<void> Function(
    String id,
    String name,
    String group,
    TagAppearance? appearance,
  )?
  onEditTag;
  final void Function(String? groupId)? onAddTag;
  final VoidCallback? onFindNearby;
  final Future<void> Function(String? groupId)? onSync;
  final Future<void> Function(String groupId)? onReadGroup;
  final Future<void> Function(String id)? onReadTag, onSyncTag;
  final Future<void> Function(String id)? onReceiveHistory;
  final Future<void> Function(String id)? onRing;
  final Future<void> Function(String id, int level)? onSetPower;
  final Future<void> Function(String id)? onMonitor;
  final Map<String, GroupReading> readings, tagReadings;
  final Map<String, String> syncStages;
  final bool radioBusy, tagsOnly, offline;
  final List<Map<String, dynamic>> groups, tags, observations;
  final Future<void> Function() onReload;
  final Future<void> Function(String name) onCreateGroup;
  final Future<void> Function(String id, String name) onRenameGroup;
  final Future<void> Function(String id) onDeleteGroup;
  @override
  State<InventoryView> createState() => _InventoryState();
}

class _InventoryState extends State<InventoryView> {
  String? selected, selectedGroup;
  bool saving = false;
  bool get _canEditGroups =>
      !saving && !widget.offline && widget.allowGroupWrites;
  bool get _canWrite => _canEditGroups && widget.allowTagWrites;
  bool get _canUseBluetooth =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final reportsByTag = <Object?, List<_Row>>{};
  final tagsById = <Object?, _Row>{};
  late List<_Row> activeTags;
  @override
  void initState() {
    super.initState();
    _index();
  }

  @override
  void didUpdateWidget(InventoryView old) {
    super.didUpdateWidget(old);
    _index();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _detailChanges.value++;
    });
  }

  void _index() {
    tagsById.clear();
    for (final t in widget.tags) {
      tagsById[t['id']] = t;
    }
    reportsByTag.clear();
    final sorted =
        widget.observations
            .where(
              (r) =>
                  _time(r) != null &&
                  const {'seen', 'missing'}.contains(r['state']),
            )
            .toList()
          ..sort((a, b) => _time(b)!.compareTo(_time(a)!));
    for (final r in sorted) {
      (reportsByTag[r['tag_id']] ??= []).add(r);
    }
    activeTags = widget.tags.where((t) => t['revoked_at'] == null).toList();
    if (!activeTags.any((t) => t['id'] == selected)) selected = null;
    if (!widget.groups.any((g) => g['id'] == selectedGroup)) {
      selectedGroup = null;
    }
  }

  List<_Row> _for(_Row t) => reportsByTag[t['id']] ?? const [];
  GroupReading? _readFor(_Row tag) {
    final reading = widget.readings[tag['group_id']];
    final report = _for(tag).firstOrNull;
    if (reading == null ||
        !reading.fresh ||
        (report != null && reading.at.isBefore(_time(report)!))) {
      return null;
    }
    final state = reading.members[tag['id']];
    return state == SeenByTag.seen || state == SeenByTag.missing
        ? reading
        : null;
  }

  bool _missing(_Row t) => switch (_readFor(t)?.members[t['id']]) {
    SeenByTag.seen => false,
    SeenByTag.missing => true,
    _ => _for(t).firstOrNull?['state'] == 'missing',
  };
  String _source(_Row report) {
    final observer = tagsById[report['observer_id']];
    return observer == null ? 'Một thẻ trong nhóm' : _name(observer);
  }

  bool _pending(_Row t) =>
      t['desired_version'] != null &&
      t['desired_version'] != t['applied_version'];

  List<_Row> _priorityTags(Iterable<_Row> tags) => tags.toList()
    ..sort((a, b) {
      final missing = (_missing(b) ? 1 : 0).compareTo(_missing(a) ? 1 : 0);
      return missing != 0 ? missing : _name(a).compareTo(_name(b));
    });

  Future<void> _mutate(Future<void> Function() fn) async {
    if (saving) return;
    setState(() => saving = true);
    _detailChanges.value++;
    try {
      await fn();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Không lưu được thay đổi. Kiểm tra kết nối rồi thử lại.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => saving = false);
        _detailChanges.value++;
      }
    }
  }

  Future<void> _edit([_Row? group]) async {
    if (!_canEditGroups) return;
    var name = group == null ? '' : _name(group);
    final title = group == null ? 'Tạo nhóm' : 'Đổi tên nhóm';
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(title),
          content: TextFormField(
            initialValue: name,
            autofocus: true,
            maxLength: 64,
            decoration: const InputDecoration(labelText: 'Tên nhóm'),
            onChanged: (v) => update(() => name = v),
            onFieldSubmitted: (v) {
              if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: name.trim().isEmpty
                  ? null
                  : () => Navigator.pop(ctx, name.trim()),
              child: Text(group == null ? 'Tạo nhóm' : 'Lưu'),
            ),
          ],
        ),
      ),
    );
    if (value != null && mounted && _canEditGroups) {
      await _mutate(
        () => group == null
            ? widget.onCreateGroup(value)
            : widget.onRenameGroup('${group['id']}', value),
      );
    }
  }

  Future<void> _remove(_Row g) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Xóa nhóm ${_name(g)}?'),
        content: const Text('Các thẻ sẽ trở về Chưa phân nhóm. Không xóa thẻ.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Giữ nhóm'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Xóa nhóm'),
          ),
        ],
      ),
    );
    if (yes == true && mounted && _canWrite) {
      await _mutate(() => widget.onDeleteGroup('${g['id']}'));
    }
  }

  Future<void> _removeTag(BuildContext context, _Row t) async {
    final remove = widget.onRemoveTag;
    if (remove == null || !_canWrite) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Gỡ ${_name(t)}?'),
        content: const Text(
          'Lịch sử vẫn được giữ. Nếu thẻ không ở gần, thẻ chưa nhận được thay đổi.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Giữ thẻ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Gỡ khỏi tài khoản'),
          ),
        ],
      ),
    );
    if (yes == true && mounted && context.mounted && _canWrite) {
      await _mutate(() => remove('${t['id']}'));
    }
  }

  Future<void> _editTag(BuildContext context, _Row tag, {String? group}) async {
    final edit = widget.onEditTag;
    if (edit == null || !_canWrite) return;
    await openTagEditor(context, tag, widget.groups, (
      id,
      name,
      group,
      appearance,
    ) async {
      if (!mounted || !_canWrite) throw StateError('Không thể lưu thay đổi');
      await edit(id, name, group, appearance);
    }, suggestedGroup: group);
  }

  _Row? _groupFor(_Row t) =>
      widget.groups.where((g) => g['id'] == t['group_id']).firstOrNull;

  String _readingLabel(GroupReading reading, String id) {
    final source = tagsById[reading.source];
    final name = source == null ? 'Thẻ trong nhóm' : _name(source);
    final when = DateUtils.isSameDay(reading.at, DateTime.now())
        ? 'lúc ${_clock(reading.at)}'
        : _stamp(reading.at);
    return switch (reading.members[id]) {
      SeenByTag.seen => '$name thấy $when',
      SeenByTag.missing => '$name báo thiếu $when',
      SeenByTag.checking => '$name chưa xác nhận $when',
      null when reading.source == id => 'Thẻ gửi trạng thái $when',
      null => 'Chưa đọc trạng thái thẻ',
    };
  }

  Future<void> _power(BuildContext ctx, _Row tag) async {
    final change = widget.onSetPower;
    if (change == null || !_canWrite) return;
    final level = await showDialog<int>(
      context: ctx,
      builder: (context) => SimpleDialog(
        title: const Text('Công suất Bluetooth'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('Mức phát tương đối, không phải bán kính theo mét.'),
          ),
          for (var i = 0; i < 3; i++)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, i),
              child: Text(
                '${const ['Thấp', 'Vừa', 'Cao'][i]}${tag['tx_power'] == i ? ' (hiện tại)' : ''}',
              ),
            ),
        ],
      ),
    );
    if (level != null && mounted && _canWrite) {
      await _mutate(() => change('${tag['id']}', level));
    }
  }

  Widget _detail(BuildContext context, _Row t, {bool wide = false}) {
    final items = _for(t),
        seen = items.where((r) => r['state'] == 'seen').firstOrNull;
    final g = _groupFor(t);
    final id = t['id'] as String;
    final reading = _readFor(t);
    final cq4 = t['ble_id'] is String;
    final canUseRadio = _canUseBluetooth && cq4;
    final snapshot = widget.tagReadings[id];
    final defaultGroup =
        widget.groups.where((g) => g['is_default'] == true).firstOrNull?['id']
            as String?;
    return _Detail(
      name: _name(t),
      icon: _tagIcon(context, t),
      group: g == null
          ? widget.groupsLoaded
                ? 'Chưa phân nhóm'
                : 'Chưa tải được tên nhóm'
          : _name(g),
      onGroup: wide && g != null ? () => _openGroup(g, wide: true) : null,
      configuration: t['desired_version'] == null
          ? null
          : t['desired_version'] == t['applied_version']
          ? 'Cấu hình thẻ: Đã áp dụng'
          : t['registered_device_id'] != null && t['applied_version'] == null
          ? 'Chưa xác nhận cấu hình trên thẻ'
          : 'Cấu hình thẻ: Chờ đồng bộ',
      reports: items,
      seen: seen,
      source: _source,
      reading: reading == null ? null : _readingLabel(reading, id),
      directReading: snapshot?.source == id ? snapshot : null,
      syncStage: widget.syncStages[id],
      offline: widget.offline,
      androidHint: !_canUseBluetooth && cq4,
      actions: [
        if (canUseRadio) ...[
          if (widget.onReadTag case final read?)
            FilledButton.tonalIcon(
              onPressed: widget.radioBusy ? null : () => read(id),
              icon: const Icon(Icons.bluetooth_searching),
              label: const Text('Đọc trạng thái thẻ'),
            ),
          if (widget.onRing case final ring?)
            FilledButton.icon(
              onPressed: widget.radioBusy ? null : () => ring(id),
              icon: const Icon(Icons.volume_up_outlined),
              label: const Text('Phát âm tìm thẻ'),
            ),
          if (widget.onSyncTag case final sync? when _pending(t))
            TextButton.icon(
              onPressed: !_canWrite || widget.radioBusy ? null : () => sync(id),
              icon: const Icon(Icons.sync),
              label: const Text('Đồng bộ thẻ này'),
            ),
          if (widget.onReceiveHistory case final receive?)
            TextButton.icon(
              onPressed: widget.radioBusy ? null : () => receive(id),
              icon: const Icon(Icons.history),
              label: const Text('Nhận lịch sử từ thẻ'),
            ),
        ],
      ],
      settings: [
        if (widget.onEditTag != null)
          FilledButton.tonalIcon(
            onPressed: _canWrite ? () => _editTag(context, t) : null,
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Chỉnh sửa thẻ'),
          ),
        if (cq4 && widget.onMonitor != null)
          TextButton.icon(
            onPressed: _canWrite && !widget.radioBusy
                ? () => _mutate(() => widget.onMonitor!(t['id'] as String))
                : null,
            icon: const Icon(Icons.shield_outlined),
            label: const Text('Giám sát hộp xe'),
          ),
        if (cq4 && widget.onSetPower != null)
          TextButton.icon(
            onPressed: _canWrite ? () => _power(context, t) : null,
            icon: const Icon(Icons.settings_input_antenna_outlined),
            label: Text(switch (t['tx_power']) {
              0 => 'Công suất: Thấp',
              1 => 'Công suất: Vừa',
              2 => 'Công suất: Cao',
              _ => 'Công suất Bluetooth',
            }),
          ),
        if (widget.onEditTag != null &&
            defaultGroup != null &&
            g != null &&
            g['is_default'] != true)
          TextButton(
            onPressed: _canWrite
                ? () => _editTag(context, t, group: defaultGroup)
                : null,
            child: const Text('Tách khỏi nhóm'),
          ),
        if (widget.onRemoveTag != null)
          TextButton(
            onPressed: _canWrite ? () => _removeTag(context, t) : null,
            child: const Text('Gỡ thẻ'),
          ),
      ],
    );
  }

  Future<void> _openTag(String id, {required bool wide}) async {
    setState(() {
      selected = id;
      selectedGroup = null;
    });
    if (wide) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Chi tiết thẻ')),
          body: ListenableBuilder(
            listenable: _detailChanges,
            builder: (ctx, _) {
              final tag = activeTags.where((t) => t['id'] == id).firstOrNull;
              return tag == null
                  ? const Center(child: Text('Thẻ không còn trong danh sách.'))
                  : _detail(ctx, tag);
            },
          ),
        ),
      ),
    );
  }

  void _openGroup(_Row group, {required bool wide}) {
    final id = group['id'] as String;
    final read = widget.onReadGroup;
    if (_canUseBluetooth &&
        !widget.radioBusy &&
        read != null &&
        group['is_default'] != true &&
        group['enabled'] == true &&
        activeTags
                .where(
                  (tag) =>
                      tag['group_id'] == id &&
                      tag['ble_id'] != null &&
                      tag['desired_version'] != null &&
                      tag['desired_version'] == tag['applied_version'],
                )
                .length >=
            2) {
      read(id);
    }
    if (wide) {
      setState(() => selectedGroup = id);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Chi tiết nhóm')),
          body: SafeArea(
            child: ListenableBuilder(
              listenable: _detailChanges,
              builder: (_, _) => _groupDetail(id, wide: false),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _moveIntoGroup(String id) async {
    if (!_canWrite || widget.onEditTag == null) return;
    final candidates = activeTags.where((t) => t['group_id'] != id).toList()
      ..sort((a, b) => _name(a).compareTo(_name(b)));
    final tag = await showModalBottomSheet<_Row>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(
              'Chọn thẻ để chuyển nhóm',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            for (final t in candidates)
              ListTile(
                leading: _tagIcon(ctx, t),
                title: Text(_name(t)),
                subtitle: Text(
                  _groupFor(t)?['name'] as String? ?? 'Chưa phân nhóm',
                ),
                onTap: () => Navigator.pop(ctx, t),
              ),
          ],
        ),
      ),
    );
    if (tag != null && mounted) {
      await _editTag(context, tag, group: id);
    }
  }

  Widget _groupDetail(String id, {required bool wide}) {
    final group = widget.groups.where((g) => g['id'] == id).firstOrNull;
    if (group == null) {
      return const Center(child: Text('Nhóm không còn trong danh sách.'));
    }
    final members = activeTags.where((t) => t['group_id'] == id).toList()
      ..sort((a, b) => _name(a).compareTo(_name(b)));
    final theme = Theme.of(context);
    final isDefault = group['is_default'] == true,
        enabled = group['enabled'] == true;
    final enoughMembers = widget.tagsLoaded && members.length >= 2;
    final change = widget.onEnableGroup;
    final reading = widget.readings[id], read = widget.onReadGroup;
    final applied = members.where((tag) {
      final desired = tag['desired_version'];
      return desired is int && desired > 0 && tag['applied_version'] == desired;
    }).length;
    final latest = members
        .map((t) => _for(t).firstOrNull)
        .nonNulls
        .fold<_Row?>(
          null,
          (a, b) => a == null || _time(b)!.isAfter(_time(a)!) ? b : a,
        );
    return ListView(
      key: ValueKey('group-$id'),
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      children: [
        Text(_name(group), style: theme.textTheme.headlineMedium),
        const SizedBox(height: 8),
        Text(
          widget.tagsLoaded
              ? '${members.length} thẻ trong nhóm'
              : 'Chưa tải được thành viên',
        ),
        ..._dataNotices(),
        const SizedBox(height: 16),
        if (isDefault)
          const Text('Nhóm mặc định không chống quên.')
        else ...[
          if (widget.tagsLoaded && !enoughMembers)
            const Text('Chưa đủ thành viên để chống quên'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Thiết lập chống quên'),
            subtitle: const Text('Thay đổi cần đồng bộ với các thẻ.'),
            value: enabled,
            onChanged:
                change == null || !_canWrite || (!enabled && !enoughMembers)
                ? null
                : (v) => _mutate(() => change(id, v)),
          ),
        ],
        if (isDefault || members.length < 16)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (widget.onAddTag case final add?
                  when !isDefault && _canUseBluetooth)
                TextButton.icon(
                  onPressed: !_canWrite || widget.radioBusy
                      ? null
                      : () => add(id),
                  icon: const Icon(Icons.add),
                  label: const Text('Thêm thẻ mới vào nhóm'),
                ),
              if (widget.onEditTag != null &&
                  activeTags.any((t) => t['group_id'] != id))
                TextButton.icon(
                  onPressed: _canWrite ? () => _moveIntoGroup(id) : null,
                  icon: const Icon(Icons.swap_horiz),
                  label: const Text('Chuyển thẻ có sẵn vào nhóm'),
                ),
            ],
          ),
        if (!isDefault && members.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Đồng bộ cấu hình', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: applied / members.length,
            semanticsLabel: 'Tiến độ đồng bộ cấu hình',
          ),
          const SizedBox(height: 6),
          Text('$applied/${members.length} thẻ đã áp dụng cấu hình'),
          if (widget.onSync case final sync? when _canUseBluetooth) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: !_canWrite || widget.radioBusy
                    ? null
                    : () => sync(id),
                icon: const Icon(Icons.sync),
                label: const Text('Đồng bộ thẻ ở gần'),
              ),
            ),
          ] else if (members.any((t) => t['ble_id'] is String && _pending(t)))
            if (!_canUseBluetooth)
              const Text('Dùng Android ở gần để gửi thay đổi đến thẻ.')
            else if (widget.offline)
              const Text('Kết nối mạng để đồng bộ cấu hình.'),
        ],
        const SizedBox(height: 16),
        Text('Ghi nhận gần nhất', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          reading != null
              ? '${reading.alert
                    ? 'Thẻ báo thiếu đồ'
                    : reading.muted
                    ? 'Đã im tiếng cho lần này'
                    : !reading.armed
                    ? 'Chưa thấy đủ nhóm ổn định'
                    : 'Đã đọc từ thẻ trong nhóm'} — ${_stamp(reading.at)}.'
              : latest == null
              ? 'Chưa có ghi nhận từ các thẻ trong nhóm.'
              : '${_source(latest)} báo lúc ${_stamp(_time(latest)!)}. Đây không phải trạng thái trực tiếp.',
        ),
        if (reading != null && !reading.sensorOk)
          const Text('Thẻ báo không đọc được cảm biến chuyển động.'),
        if (_canUseBluetooth && !isDefault && enoughMembers && read != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: widget.radioBusy ? null : () => read(id),
              icon: const Icon(Icons.bluetooth_searching),
              label: const Text('Đọc trạng thái nhóm'),
            ),
          ),
        const SizedBox(height: 24),
        Text('Thành viên', style: theme.textTheme.titleMedium),
        if (widget.tagsLoaded && members.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Chưa có thẻ trong nhóm.'),
          ),
        for (final tag in members)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _tagIcon(context, tag),
            title: Text(_name(tag)),
            subtitle: switch (widget.syncStages[tag['id']]) {
              final stage? => Semantics(liveRegion: true, child: Text(stage)),
              null => Text(
                reading != null
                    ? _readingLabel(reading, '${tag['id']}')
                    : tag['desired_version'] == null
                    ? 'Chưa có xác nhận cấu hình'
                    : tag['desired_version'] == tag['applied_version']
                    ? 'Đã áp dụng cấu hình'
                    : 'Chờ đồng bộ',
              ),
            },
            trailing: _manageTag(tag),
            onTap: () => _openTag('${tag['id']}', wide: wide),
          ),
        if (!isDefault) ...[
          const SizedBox(height: 20),
          Text('Quản lý nhóm', style: theme.textTheme.titleMedium),
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: _canEditGroups ? () => _edit(group) : null,
                icon: const Icon(Icons.edit_outlined),
                label: const Text('Đổi tên nhóm'),
              ),
              TextButton(
                onPressed: _canWrite ? () => _remove(group) : null,
                child: const Text('Xóa nhóm'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Color _warning(ThemeData theme) => theme.brightness == Brightness.dark
      ? const Color(0xFFFFB493)
      : const Color(0xFF943C13);

  Widget _manageTag(_Row tag) => widget.onEditTag == null
      ? const Icon(Icons.chevron_right, size: 20)
      : IconButton(
          tooltip: 'Quản lý ${_name(tag)}',
          onPressed: _canWrite ? () => _editTag(context, tag) : null,
          icon: const Icon(Icons.settings_outlined),
        );

  Widget _tagTile(_Row tag, {required bool wide, bool full = false}) {
    final theme = Theme.of(context), cs = theme.colorScheme;
    final last = _for(tag).firstOrNull;
    final seen = _for(tag).where((r) => r['state'] == 'seen').firstOrNull;
    final missing = _missing(tag), reading = _readFor(tag);
    final seenAt = seen == null ? null : _time(seen)!;
    final source = reading != null
        ? _readingLabel(reading, '${tag['id']}')
        : seenAt != null
        ? '${missing ? 'Lần cuối thấy: ' : ''}${_source(seen!)} ghi nhận ${DateUtils.isSameDay(seenAt, DateTime.now()) ? 'lúc ${_clock(seenAt)}' : _stamp(seenAt)}'
        : last == null
        ? 'Chưa có ghi nhận'
        : 'Chưa có lần thấy trước đó';
    final group = _groupFor(tag);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      minVerticalPadding: 8,
      selected: wide && selectedGroup == null && selected == tag['id'],
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      selectedTileColor: cs.secondaryContainer,
      leading: CircleAvatar(
        radius: 22,
        backgroundColor: cs.surfaceContainerHighest,
        child: _tagIcon(
          context,
          tag,
          fallback: missing ? _warning(theme) : null,
        ),
      ),
      title: Text(
        missing ? 'Chưa thấy ${_name(tag)}' : _name(tag),
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: missing ? _warning(theme) : cs.onSurface,
        ),
      ),
      subtitle: full
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  group != null
                      ? group['is_default'] == true
                            ? 'Chưa phân nhóm'
                            : _name(group)
                      : widget.groupsLoaded
                      ? 'Chưa phân nhóm'
                      : 'Chưa tải được tên nhóm',
                ),
                Text(source),
                Text(
                  _unknownBattery,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
                if (widget.syncStages[tag['id']] case final stage?)
                  Semantics(liveRegion: true, child: Text(stage))
                else if (_pending(tag))
                  const Text('Chờ đồng bộ cấu hình'),
              ],
            )
          : Text(source),
      trailing: full
          ? _manageTag(tag)
          : const Icon(Icons.chevron_right, size: 20),
      onTap: () => _openTag('${tag['id']}', wide: wide),
    );
  }

  Widget _listHeading(String title, String subtitle) {
    final theme = Theme.of(context), cs = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(subtitle, style: TextStyle(color: cs.onSurfaceVariant)),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Làm mới',
          onPressed: saving || widget.refreshing
              ? null
              : () => _mutate(widget.onReload),
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }

  Widget _tagsList(bool wide) {
    final theme = Theme.of(context);
    final add = _canUseBluetooth ? widget.onAddTag : null;
    final sync = _canUseBluetooth ? widget.onSync : null;
    final tags = _priorityTags(activeTags);
    return ListView(
      padding: EdgeInsets.fromLTRB(wide ? 28 : 20, 24, wide ? 28 : 20, 48),
      children: [
        _listHeading(
          'Thẻ thường',
          widget.tagsLoaded
              ? '${tags.length} thẻ trong tài khoản'
              : 'Kho thẻ của tài khoản',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (add != null)
              FilledButton.icon(
                onPressed: !_canWrite || widget.radioBusy
                    ? null
                    : () => add(null),
                icon: const Icon(Icons.add),
                label: const Text('Thêm thẻ'),
              ),
            if (_canUseBluetooth && !_canWrite && widget.onFindNearby != null)
              OutlinedButton.icon(
                onPressed: widget.radioBusy ? null : widget.onFindNearby,
                icon: const Icon(Icons.bluetooth_searching),
                label: const Text('Tìm thẻ ở gần'),
              ),
            if (sync != null &&
                tags.any((tag) => tag['ble_id'] != null && _pending(tag)))
              TextButton.icon(
                onPressed: !_canWrite || widget.radioBusy
                    ? null
                    : () => sync(null),
                icon: const Icon(Icons.sync),
                label: const Text('Đồng bộ thẻ'),
              ),
          ],
        ),
        ..._dataNotices(forTags: true),
        if (!_canUseBluetooth) ...[
          const SizedBox(height: 12),
          const Text('Mở ứng dụng Android để thêm thẻ qua Bluetooth.'),
        ],
        if (widget.tagsLoaded && widget.tagError == null && tags.isEmpty) ...[
          const SizedBox(height: 24),
          Text('Chưa có thẻ thường', style: theme.textTheme.titleLarge),
          if (add != null && _canWrite) ...[
            const SizedBox(height: 8),
            const Text('Đưa thẻ đang nháy đèn lại gần, rồi chọn Thêm thẻ.'),
          ],
        ],
        if (tags.isNotEmpty) ...[
          const SizedBox(height: 16),
          for (final tag in tags) ...[
            _tagTile(tag, wide: wide, full: true),
            if (tag != tags.last) const Divider(height: 1),
          ],
        ],
      ],
    );
  }

  Widget _refreshNotice(Color warning) => Semantics(
    liveRegion: true,
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(Icons.cloud_off_outlined, color: warning),
      title: Text(
        widget.offline ? _cachedInventory : 'Đang hiển thị dữ liệu đã tải',
      ),
      subtitle: widget.refreshError == null ? null : Text(widget.refreshError!),
    ),
  );

  Iterable<Widget> _dataNotices({bool forTags = false}) sync* {
    final theme = Theme.of(context), cs = theme.colorScheme;
    if (widget.refreshing) {
      yield const Padding(
        padding: EdgeInsets.only(top: 12),
        child: LinearProgressIndicator(semanticsLabel: 'Đang tải kho'),
      );
    }
    if (widget.offline || widget.refreshError != null) {
      yield _refreshNotice(_warning(theme));
    }
    final main = forTags ? widget.tagError : widget.groupError;
    final other = forTags ? widget.groupError : widget.tagError;
    final detail =
        main ?? other ?? (widget.offline ? null : widget.evidenceError);
    if (detail == null) return;
    yield Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 8, 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 20, color: _warning(theme)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(detail, style: TextStyle(color: cs.onSurface)),
                      if ((forTags ? widget.tagsLoaded : widget.groupsLoaded) &&
                          main != null &&
                          !widget.offline)
                        Text(
                          'Đang xem bản đã tải trước đó.',
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      TextButton(
                        onPressed: saving || widget.refreshing
                            ? null
                            : () => _mutate(widget.onReload),
                        child: const Text('Thử lại'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _list(bool wide) {
    final theme = Theme.of(context), cs = theme.colorScheme;
    final warning = _warning(theme);
    final groupCount = widget.groups
        .where((g) => g['is_default'] != true)
        .length;
    final missingCount = activeTags.where(_missing).length;
    final groups = [...widget.groups];
    int rank(_Row g) => g['is_default'] == true
        ? 2
        : activeTags.any((t) => t['group_id'] == g['id'] && _missing(t))
        ? 0
        : 1;
    groups.sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : _name(a).compareTo(_name(b));
    });
    return ListView(
      padding: EdgeInsets.fromLTRB(wide ? 28 : 20, 24, wide ? 28 : 20, 48),
      children: [
        _listHeading(
          'Nhóm của bạn',
          !widget.groupsLoaded
              ? 'Gom những món đồ thường mang cùng nhau.'
              : widget.tagsLoaded
              ? '${activeTags.length} thẻ · $groupCount nhóm'
              : '$groupCount nhóm',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.icon(
              onPressed: _canEditGroups ? _edit : null,
              icon: const Icon(Icons.create_new_folder_outlined),
              label: const Text('Tạo nhóm'),
            ),
            if (widget.onAddTag case final add? when _canUseBluetooth)
              OutlinedButton.icon(
                onPressed: !_canWrite || widget.radioBusy
                    ? null
                    : () => add(null),
                icon: const Icon(Icons.add),
                label: const Text('Thêm thẻ'),
              ),
          ],
        ),
        ..._dataNotices(),
        if (missingCount > 0) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(Icons.notifications_none, size: 20, color: warning),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '$missingCount thẻ chưa thấy theo ghi nhận cuối',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: warning,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        if (widget.groupsLoaded &&
            widget.groupError == null &&
            groupCount == 0) ...[
          Text('Chưa có nhóm chống quên', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text(
            'Tạo nhóm, rồi thêm hoặc chuyển những thẻ dùng cùng nhau vào nhóm.',
          ),
          const SizedBox(height: 24),
        ],
        for (final g in groups.where(
          (g) =>
              g['is_default'] != true ||
              activeTags.any((t) => t['group_id'] == g['id']),
        )) ...[
          Material(
            color: cs.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: cs.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Tooltip(
                          message: 'Xem nhóm ${_name(g)}',
                          excludeFromSemantics: true,
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            selected: wide && selectedGroup == g['id'],
                            leading: CircleAvatar(
                              backgroundColor: cs.secondaryContainer,
                              foregroundColor: cs.onSecondaryContainer,
                              child: Icon(
                                g['is_default'] == true
                                    ? Icons.inventory_2_outlined
                                    : Icons.folder_outlined,
                              ),
                            ),
                            title: Text(
                              g['is_default'] == true
                                  ? 'Chưa phân nhóm'
                                  : _name(g),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: widget.tagsLoaded
                                ? Text(
                                    '${activeTags.where((tag) => tag['group_id'] == g['id']).length} thẻ',
                                  )
                                : null,
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _openGroup(g, wide: wide),
                          ),
                        ),
                      ),
                      if (g['is_default'] != true)
                        PopupMenuButton<String>(
                          tooltip: 'Tùy chọn nhóm ${_name(g)}',
                          enabled: _canEditGroups,
                          onSelected: (v) {
                            if (!_canEditGroups ||
                                (v != 'rename' && !_canWrite)) {
                              return;
                            }
                            if (v == 'enable') {
                              final change = widget.onEnableGroup;
                              if (change != null) {
                                _mutate(
                                  () => change(
                                    '${g['id']}',
                                    g['enabled'] != true,
                                  ),
                                );
                              }
                            } else if (v == 'rename') {
                              _edit(g);
                            } else {
                              _remove(g);
                            }
                          },
                          itemBuilder: (_) => [
                            if (_canWrite &&
                                widget.onEnableGroup != null &&
                                (g['enabled'] == true ||
                                    activeTags
                                            .where(
                                              (t) => t['group_id'] == g['id'],
                                            )
                                            .length >=
                                        2))
                              PopupMenuItem(
                                value: 'enable',
                                child: Text(
                                  g['enabled'] == true
                                      ? 'Yêu cầu tắt chống quên'
                                      : 'Yêu cầu bật chống quên',
                                ),
                              ),
                            const PopupMenuItem(
                              value: 'rename',
                              child: Text('Đổi tên'),
                            ),
                            if (_canWrite)
                              const PopupMenuItem(
                                value: 'delete',
                                child: Text('Xóa nhóm'),
                              ),
                          ],
                        ),
                    ],
                  ),
                  if (g['is_default'] == true) const Text('Không chống quên'),
                  if (g['is_default'] != true)
                    Text(
                      'Thiết lập: ${g['enabled'] == true ? 'Bật' : 'Tắt'} chống quên',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (widget.tagsLoaded &&
                      g['is_default'] != true &&
                      activeTags.where((t) => t['group_id'] == g['id']).length <
                          2)
                    const Text('Cần ít nhất 2 thẻ để chống quên.'),
                  if (activeTags.any(
                    (t) => t['group_id'] == g['id'] && _pending(t),
                  ))
                    const Text('Chờ đồng bộ với thẻ'),
                  if (widget.tagsLoaded &&
                      !activeTags.any((t) => t['group_id'] == g['id']))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Chưa có thẻ trong nhóm.',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    ),
                  for (final t in _priorityTags(
                    activeTags.where((t) => t['group_id'] == g['id']),
                  ).take(3))
                    _tagTile(t, wide: wide),
                  if (activeTags.where((t) => t['group_id'] == g['id']).length >
                      3)
                    TextButton(
                      onPressed: () => _openGroup(g, wide: wide),
                      child: const Text('Xem tất cả thành viên'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
      ],
    );
  }

  final _detailChanges = ValueNotifier<int>(0);
  @override
  void dispose() {
    _detailChanges.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, c) {
        final list = widget.tagsOnly ? _tagsList : _list;
        if (c.maxWidth < 740) return list(false);
        final chosen = activeTags.where((t) => t['id'] == selected).firstOrNull;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: (c.maxWidth * .38).clamp(320, 460).toDouble(),
              child: list(true),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: selectedGroup != null
                  ? _groupDetail(selectedGroup!, wide: true)
                  : chosen == null
                  ? Center(
                      child: Text(
                        (widget.tagsOnly
                                    ? widget.tagError
                                    : widget.groupError) !=
                                null
                            ? 'Chi tiết sẽ hiện khi tải được danh sách.'
                            : widget.tagsOnly
                            ? 'Chọn một thẻ để xem chi tiết.'
                            : 'Chọn một nhóm để xem thành viên và trạng thái.',
                      ),
                    )
                  : _detail(ctx, chosen, wide: true),
            ),
          ],
        );
      },
    );
  }
}

Future<void> openTagEditor(
  BuildContext context,
  Map<String, dynamic> tag,
  List<Map<String, dynamic>> groupRows,
  Future<void> Function(String, String, String, TagAppearance?) edit, {
  bool linked = false,
  String? suggestedGroup,
}) {
  final groups = groupRows.where((g) => g['id'] is String).toList();
  final current = groups.where((g) => g['id'] == tag['group_id']).firstOrNull;
  var group =
      (!linked || current?['is_default'] == true) &&
          groups.any((g) => g['id'] == suggestedGroup)
      ? suggestedGroup
      : current?['id'] as String?;
  var name = _name(tag);
  final hasAppearance = tag.containsKey('icon') && tag.containsKey('color');
  var icon = _icons.containsKey(tag['icon']) ? tag['icon'] as String : '';
  var color = _colors.containsKey(tag['color']) ? tag['color'] as String : '';
  var saving = false, failed = false;
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => StatefulBuilder(
        builder: (ctx, update) {
          final theme = Theme.of(ctx), cs = theme.colorScheme;
          final route = ModalRoute.of(ctx);
          Future<void> save() async {
            if (saving || group == null || name.trim().isEmpty) return;
            FocusScope.of(ctx).unfocus();
            update(() {
              saving = true;
              failed = false;
            });
            try {
              await edit(
                '${tag['id']}',
                name.trim(),
                group!,
                hasAppearance
                    ? (
                        icon: icon.isEmpty ? null : icon,
                        color: color.isEmpty ? null : color,
                      )
                    : null,
              );
              if (ctx.mounted && route?.isCurrent == true) Navigator.pop(ctx);
            } catch (_) {
              if (ctx.mounted && route?.isActive == true) {
                update(() {
                  saving = false;
                  failed = true;
                });
              }
            }
          }

          return PopScope<void>(
            canPop: !saving,
            child: Scaffold(
              appBar: AppBar(
                title: Text(linked ? 'Thiết lập thẻ' : 'Chỉnh sửa thẻ'),
                automaticallyImplyLeading: !saving,
              ),
              body: SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                      children: [
                        if (linked) ...[
                          Text(
                            'Đã liên kết',
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: cs.primary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Đặt tên và chọn nhóm',
                            style: theme.textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Thẻ đã vào kho. Bạn có thể hoàn tất bây giờ hoặc chỉnh sửa sau.',
                          ),
                          const SizedBox(height: 24),
                        ],
                        TextFormField(
                          initialValue: name,
                          enabled: !saving,
                          maxLength: 64,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(
                            labelText: 'Tên thẻ',
                          ),
                          onChanged: (v) => update(() => name = v),
                        ),
                        DropdownButtonFormField<String>(
                          initialValue: group,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Nhóm'),
                          items: [
                            for (final g in groups)
                              DropdownMenuItem(
                                value: g['id'] as String,
                                child: Text(
                                  _name(g),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: saving
                              ? null
                              : (v) => update(() => group = v),
                        ),
                        const SizedBox(height: 12),
                        if (hasAppearance) ...[
                          DropdownButtonFormField<String>(
                            initialValue: icon,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Biểu tượng',
                            ),
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text('Tự động'),
                              ),
                              for (final entry in _icons.entries)
                                DropdownMenuItem(
                                  value: entry.key,
                                  child: Text(entry.value.$2),
                                ),
                            ],
                            onChanged: saving
                                ? null
                                : (v) => update(() => icon = v ?? ''),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            initialValue: color,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Màu'),
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text('Mặc định'),
                              ),
                              for (final entry in _colors.entries)
                                DropdownMenuItem(
                                  value: entry.key,
                                  child: Text(entry.value.$2),
                                ),
                            ],
                            onChanged: saving
                                ? null
                                : (v) => update(() => color = v ?? ''),
                          ),
                          const SizedBox(height: 12),
                        ] else
                          const Text(
                            'Cần cập nhật cơ sở dữ liệu để đổi màu và biểu tượng.',
                          ),
                        const Text('Đổi nhóm cần đồng bộ lại với thẻ.'),
                        if (failed) ...[
                          const SizedBox(height: 12),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              'Không lưu được. Kiểm tra kết nối và nhóm đã chọn rồi thử lại.',
                              style: TextStyle(color: cs.error),
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton(
                          onPressed:
                              saving || group == null || name.trim().isEmpty
                              ? null
                              : save,
                          child: Text(saving ? 'Đang lưu…' : 'Lưu'),
                        ),
                        if (linked)
                          TextButton(
                            onPressed: saving ? null : () => Navigator.pop(ctx),
                            child: const Text('Để sau'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _Detail extends StatelessWidget {
  const _Detail({
    required this.name,
    required this.icon,
    required this.group,
    required this.configuration,
    required this.reports,
    required this.seen,
    required this.source,
    this.onGroup,
    this.reading,
    this.directReading,
    this.syncStage,
    required this.offline,
    required this.androidHint,
    required this.actions,
    required this.settings,
  });
  final VoidCallback? onGroup;
  final String name, group;
  final String? reading, syncStage;
  final GroupReading? directReading;
  final bool offline, androidHint;
  final List<Widget> actions, settings;
  final Widget icon;
  final String? configuration;
  final List<_Row> reports;
  final _Row? seen;
  final String Function(_Row) source;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), cs = theme.colorScheme;
    final last = reports.firstOrNull, missing = last?['state'] == 'missing';
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
      children: [
        if (onGroup != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onGroup,
              icon: const Icon(Icons.arrow_back, size: 18),
              label: Text(group),
            ),
          )
        else
          Text(
            group,
            style: theme.textTheme.labelLarge?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 5),
        Row(
          children: [
            icon,
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (configuration != null) ...[
          const SizedBox(height: 8),
          Text(configuration!),
        ],
        const SizedBox(height: 4),
        Text(_unknownBattery, style: TextStyle(color: cs.onSurfaceVariant)),
        if (offline) const Text(_cachedInventory),
        if (directReading case final snapshot?) ...[
          const SizedBox(height: 12),
          Text(
            'Đã đọc trực tiếp qua Bluetooth lúc ${_clock(snapshot.at.toLocal())} · ${_stamp(snapshot.at.toLocal()).split(' lúc ').first}',
          ),
          if (!snapshot.sensorOk)
            const Text('Thẻ báo không đọc được cảm biến chuyển động.'),
        ],
        const SizedBox(height: 22),
        Card.filled(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  reading != null
                      ? Icons.bluetooth_searching
                      : missing
                      ? Icons.info_outline
                      : Icons.history,
                  color: reading == null && missing ? cs.error : cs.primary,
                ),
                const SizedBox(height: 8),
                Text(
                  reading != null
                      ? 'Quan sát qua thẻ trong nhóm'
                      : last == null
                      ? 'Chưa có ghi nhận'
                      : missing
                      ? 'Nhóm chưa thấy món này'
                      : 'Lần gần nhất nhóm thấy món này',
                  style: theme.textTheme.titleMedium,
                ),
                if (reading != null) ...[
                  const SizedBox(height: 4),
                  Text(reading!),
                ] else if (last != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${source(last)} báo lúc ${_clock(_time(last)!)} · ${_stamp(_time(last)!).split(' lúc ').first}',
                  ),
                ],
              ],
            ),
          ),
        ),
        if (reading == null && seen != null && missing) ...[
          const SizedBox(height: 20),
          Semantics(
            container: true,
            excludeSemantics: true,
            label:
                'Lần cuối thấy cùng nhau: ${source(seen!)} và $name, ${_stamp(_time(seen!)!)}',
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: cs.primary, width: 3)),
              ),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Lần cuối thấy cùng nhau',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${source(seen!)} thấy $name lúc ${_clock(_time(seen!)!)}',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(_stamp(_time(seen!)!).split(' lúc ').first),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (androidHint) ...[
          const SizedBox(height: 16),
          const Text(
            'Mở ứng dụng Android ở gần thẻ để đọc Bluetooth, phát âm hoặc đồng bộ.',
          ),
        ],
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 4, children: actions),
        ],
        if (syncStage case final stage?)
          Semantics(liveRegion: true, child: Text(stage)),
        if (settings.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Quản lý thẻ', style: theme.textTheme.titleMedium),
          Wrap(spacing: 8, runSpacing: 4, children: settings),
        ],
        if (reports.isNotEmpty) ...[
          const SizedBox(height: 24),
          const Divider(),
          ExpansionTile(
            key: ValueKey(name),
            tilePadding: EdgeInsets.zero,
            title: const Text('Lịch sử ghi nhận'),
            children: [
              for (final r in reports.take(10))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    r['state'] == 'missing'
                        ? '${source(r)} không thấy thẻ'
                        : '${source(r)} thấy thẻ',
                  ),
                  subtitle: Text(_stamp(_time(r)!)),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
