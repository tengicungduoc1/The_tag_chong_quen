import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'account.dart';
import 'map_view.dart';
import 'service.dart';
import 'monitor.dart';

class VehiclePage extends StatefulWidget {
  const VehiclePage({
    super.key,
    required this.account,
    required this.tags,
    this.android = false,
    this.add,
  });

  final Account account;
  final List<RowData> tags;
  final bool android;
  final Future<void> Function()? add;

  @override
  State<VehiclePage> createState() => _VehiclePageState();
}

class _VehiclePageState extends State<VehiclePage> {
  List<RowData>? boxes;
  List<RowData>? events;
  String? selected, error, eventError;
  RowData? event;
  bool busy = false, loading = false;
  int readVersion = 0, eventVersion = 0;
  int confirmedRead = 0, confirmedEvents = 0;
  Timer? refreshTimer;

  @override
  void initState() {
    super.initState();
    widget.account.addListener(_accountChanged);
    _reload();
    // ponytail: 30-second polling; use realtime when wake-safe push exists.
    refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (!busy &&
          !loading &&
          widget.account.session != null &&
          ModalRoute.of(context)?.isCurrent != false &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
        _reload();
      }
    });
  }

  @override
  void didUpdateWidget(covariant VehiclePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      oldWidget.account.removeListener(_accountChanged);
      widget.account.addListener(_accountChanged);
      _accountChanged();
    }
  }

  @override
  void dispose() {
    refreshTimer?.cancel();
    widget.account.removeListener(_accountChanged);
    super.dispose();
  }

  void _accountChanged() {
    readVersion++;
    eventVersion++;
    setState(() {
      boxes = null;
      events = null;
      selected = null;
      event = null;
      error = null;
      eventError = null;
      busy = loading = false;
    });
    if (widget.account.session != null) _reload();
  }

  bool _current(Account account, int generation) =>
      mounted &&
      identical(widget.account, account) &&
      account.generation == generation &&
      account.session != null;

  Future<T> _authorized<T>(
    Account account,
    int generation,
    Future<T> Function(String) operation,
  ) async {
    if (!_current(account, generation)) throw const ServiceError(401);
    final token = await account.token();
    if (!_current(account, generation)) throw const ServiceError(401);
    try {
      final value = await operation(token);
      if (!_current(account, generation)) throw const ServiceError(401);
      return value;
    } on ServiceError catch (e) {
      if (e.status != 401 || !_current(account, generation)) rethrow;
      final refreshed = await account.token(force: true);
      if (!_current(account, generation)) throw const ServiceError(401);
      final value = await operation(refreshed);
      if (!_current(account, generation)) throw const ServiceError(401);
      return value;
    }
  }

  Future<void> _reload() async {
    final account = widget.account,
        generation = account.generation,
        version = ++readVersion;
    if (!_current(account, generation)) return;
    setState(() => loading = true);
    try {
      final rows = await _authorized(account, generation, account.api.vehicles);
      if (!_current(account, generation) || version != readVersion) return;
      confirmedRead = version;
      setState(() {
        boxes = rows;
        error = null;
        if (!rows.any((row) => row['tag_id'] == selected)) {
          selected = rows.isEmpty ? null : rows.first['tag_id'] as String?;
          event = null;
          events = null;
          eventError = null;
          confirmedEvents = ++eventVersion;
        }
      });
      if (selected != null) await _loadEvents(selected!);
    } catch (e) {
      if (!_current(account, generation)) return;
      final denied = e is ServiceError && (e.status == 401 || e.status == 403);
      if (denied ? version < confirmedRead : version != readVersion) return;
      if (denied) {
        readVersion++;
        eventVersion++;
      }
      setState(() {
        if (denied) {
          boxes = null;
          loading = false;
          selected = null;
          events = null;
          event = null;
        }
        error = denied
            ? 'Không có quyền đọc hộp xe.'
            : 'Không tải được hộp xe; dữ liệu đã nhận có thể đã cũ.';
      });
    } finally {
      if (_current(account, generation) && version == readVersion) {
        setState(() => loading = false);
      }
    }
  }

  Future<void> _loadEvents(String id) async {
    final account = widget.account,
        generation = account.generation,
        version = ++eventVersion;
    try {
      final rows = await _authorized(
        account,
        generation,
        (token) => account.api.vehicleEvents(token, id),
      );
      if (!_current(account, generation) ||
          version != eventVersion ||
          selected != id) {
        return;
      }
      confirmedEvents = version;
      setState(() {
        events = rows;
        if (event case final previous?) {
          event = rows
              .where(
                (r) =>
                    r['boot'] == previous['boot'] &&
                    r['seq'] == previous['seq'],
              )
              .firstOrNull;
        }
        eventError = null;
      });
    } catch (e) {
      if (!_current(account, generation) || selected != id) return;
      final denied = e is ServiceError && (e.status == 401 || e.status == 403);
      if (denied ? version < confirmedEvents : version != eventVersion) return;
      if (denied) eventVersion++;
      setState(() {
        if (denied) {
          events = null;
          event = null;
        }
        eventError = denied
            ? 'Không có quyền đọc lịch sử hộp.'
            : 'Không tải được lịch sử hộp; bản đã nhận có thể đã cũ.';
      });
    }
  }

  bool _selectionCurrent(Account account, int generation, String? id) =>
      _current(account, generation) && selected == id;

  Future<void> _run(Future<void> Function(Account, int, String) work) async {
    if (!canWrite || selected == null) return;
    readVersion++;
    final account = widget.account,
        generation = account.generation,
        id = selected!;
    setState(() {
      busy = true;
      loading = false;
    });
    try {
      await work(account, generation, id);
      if (!_current(account, generation)) return;
      await _reload();
    } catch (e) {
      if (_current(account, generation)) {
        setState(() {
          if (vehicleDenied(e)) {
            boxes = events = null;
            selected = null;
            event = null;
            confirmedEvents = ++eventVersion;
          }
          error = vehicleDenied(e)
              ? 'Không có quyền thao tác hộp.'
              : 'Chưa xác nhận được thao tác. Tải lại trước khi thử tiếp.';
        });
      }
    } finally {
      if (_current(account, generation)) setState(() => busy = false);
    }
  }

  RowData? get box {
    for (final row in boxes ?? <RowData>[]) {
      if (row['tag_id'] == selected) return row;
    }
    return null;
  }

  String _name(String? id, List<RowData> rows, String fallback) {
    for (final row in rows) {
      if (row['id'] == id &&
          row['name'] is String &&
          (row['name'] as String).trim().isNotEmpty) {
        return row['name'] as String;
      }
    }
    return fallback;
  }

  String _tagName(String? id) => _name(id, widget.tags, 'Thẻ giám sát');

  String _time(Object? value) {
    final parsed = value is String ? DateTime.tryParse(value) : null;
    if (parsed == null) return 'chưa rõ thời gian';
    final t = parsed.toUtc().add(const Duration(hours: 7));
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(t.day)}/${two(t.month)}/${t.year} ${two(t.hour)}:${two(t.minute)} (VN)';
  }

  LatLng? _point(Object? value) {
    if (value is! Map ||
        value['flags'] is! int ||
        (value['flags'] as int) & 1 == 0 ||
        value['tag_id'] != selected ||
        _date(value['fix_at']) == null) {
      return null;
    }
    final lat = value['lat'], lng = value['lng'];
    final radius = value['wifi_accuracy_m'];
    if (lat is! num ||
        lng is! num ||
        !lat.isFinite ||
        !lng.isFinite ||
        lat.abs() > 90 ||
        lng.abs() > 180 ||
        (radius != null && (radius is! int || radius < 1 || radius > 150))) {
      return null;
    }
    return LatLng(lat.toDouble(), lng.toDouble());
  }

  int? _accuracy(RowData? row) =>
      _point(row) == null ? null : row?['wifi_accuracy_m'] as int?;

  String _source(RowData? row) {
    final radius = _accuracy(row);
    return radius == null
        ? 'GNSS'
        : 'Vị trí ước lượng qua Wi-Fi · bán kính $radius m';
  }

  (int, int, int)? _tripKey(RowData event) {
    final kind = event['kind'], boot = event['boot'], ref = event['ref'];
    if (kind is! int || boot is! int || ref is! int || ref <= 0) return null;
    if (kind >= 1 && kind <= 3) return (1, boot, ref);
    if (kind >= 4 && kind <= 6) return (4, boot, ref);
    return null;
  }

  DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;
  RowData? get status =>
      box?['status'] is RowData ? box!['status'] as RowData : null;
  RowData? get lastFix =>
      box?['last_fix'] is RowData ? box!['last_fix'] as RowData : null;
  int? get flags => status?['flags'] is int ? status!['flags'] as int : null;
  DateTime? get ack => _date(box?['request_ack_at']);
  DateTime? get expires => _date(box?['request_expires_at']);
  bool get pending =>
      box?['request_action'] != null &&
      ack == null &&
      (expires?.isAfter(DateTime.now()) ?? false);
  bool get lateAck => ack != null && expires != null && ack!.isAfter(expires!);
  bool get canWrite => !busy && error == null && box != null;
  bool get fresh => error == null && _recent(status?['received_at'], 10);
  bool get activeFix =>
      fresh &&
      (flags ?? 0) & 64 != 0 &&
      !(ack != null &&
          box?['request_action'] == 'start' &&
          (lateAck || !_recent(box?['request_ack_at'], 15)));
  bool get stale =>
      !fresh || _point(status) == null || !_recent(lastFix?['fix_at'], 10);

  bool _recent(Object? value, int minutes) {
    final time = _date(value);
    if (time == null) return false;
    final age = DateTime.now().difference(time);
    return !age.isNegative && age < Duration(minutes: minutes);
  }

  List<LatLng> _track() {
    final picked = event;
    final trip = picked == null ? null : _tripKey(picked);
    if (trip == null) return [];
    final rows =
        (events ?? const <RowData>[])
            .where((r) => _tripKey(r) == trip && _point(r) != null)
            .toList()
          ..sort((a, b) {
            final time = _date(a['fix_at'])!.compareTo(_date(b['fix_at'])!);
            return time != 0
                ? time
                : (a['seq'] as int).compareTo(b['seq'] as int);
          });
    return [for (final row in rows) _point(row)!];
  }

  Future<void> _locate({bool cancel = false}) async {
    final account = widget.account,
        generation = account.generation,
        id = selected,
        request = box?['request_id'];
    if (cancel || pending || activeFix) {
      if (!await confirmVehicle(
        context,
        cancel ? 'Hủy định vị chủ động?' : 'Thay yêu cầu định vị?',
        cancel
            ? 'Hộp nhận lệnh khi liên lạc lại. Phiên bất thường không bị hủy.'
            : 'Yêu cầu mới thay yêu cầu định vị trước đó.',
        cancel ? 'Xác nhận hủy' : 'Thay yêu cầu',
      )) {
        return;
      }
    }
    if (!_selectionCurrent(account, generation, id) ||
        request != box?['request_id']) {
      return;
    }
    await _run(
      (a, g, id) => _authorized(
        a,
        g,
        (t) => a.api.vehicleRequest(t, id, cancel ? 'cancel' : 'start'),
      ),
    );
  }

  Future<void> _rename() async {
    final current = box,
        account = widget.account,
        generation = account.generation,
        id = selected;
    if (current == null) return;
    var name = vehicleName(current);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Đổi tên hộp xe'),
          content: TextFormField(
            initialValue: name,
            maxLength: 64,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Tên hộp'),
            onChanged: (text) => update(() => name = text),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Quay lại'),
            ),
            FilledButton(
              onPressed: name.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, name.trim()),
              child: const Text('Lưu'),
            ),
          ],
        ),
      ),
    );
    if (value == null || !_selectionCurrent(account, generation, id)) return;
    await _run(
      (a, g, id) => _authorized(a, g, (t) => a.api.renameVehicle(t, id, value)),
    );
  }

  Future<void> _remove() async {
    final current = box,
        account = widget.account,
        generation = account.generation,
        id = selected;
    if (current == null ||
        !await confirmVehicle(
          context,
          'Gỡ ${vehicleName(current)}?',
          'Hộp và lịch sử không còn hiển thị trong tài khoản. Thao tác này không đặt lại hộp.',
          'Xác nhận gỡ',
        )) {
      return;
    }
    if (!_selectionCurrent(account, generation, id)) return;
    await _run(
      (a, g, id) =>
          _authorized(a, g, (t) => a.api.removeTag(t, id, protocol: 4)),
    );
  }

  String _eventTimes(RowData row) {
    final receive = _date(row['received_at']),
        fix = _date(row['fix_at']),
        latest = _date(status?['received_at']);
    final boot = row['boot'],
        seq = row['seq'],
        nowBoot = status?['boot'],
        nowSeq = status?['seq'];
    final older =
        boot is int &&
        seq is int &&
        nowBoot is int &&
        nowSeq is int &&
        (boot < nowBoot || boot == nowBoot && seq < nowSeq);
    final late =
        receive != null &&
        (fix != null && receive.difference(fix) > const Duration(minutes: 10) ||
            older && latest != null && receive.isAfter(latest));
    final location = _point(row) == null
        ? 'Không có vị trí'
        : '${_source(row)} · ${_time(row['fix_at'])}';
    return '${late ? 'Nhận muộn · ' : ''}Máy chủ nhận: ${_time(row['received_at'])}\n$location';
  }

  Future<void> _settings() async {
    final row = box;
    if (row == null) return;
    final account = widget.account,
        generation = account.generation,
        selectedId = selected;
    var interval = row['interval_min'] is int ? row['interval_min'] as int : 5;
    final schedules = <RowData>[
      if (row['schedules'] is List)
        for (final item in (row['schedules'] as List).take(8))
          if (item is Map &&
              item['days_mask'] is int &&
              item['minute'] is int &&
              (item['minute'] as int) >= 0 &&
              (item['minute'] as int) < 1440)
            {'days_mask': item['days_mask'], 'minute': item['minute']},
    ];
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Cài đặt hộp xe'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: interval.clamp(1, 59),
                  decoration: const InputDecoration(
                    labelText: 'Chu kỳ bất thường (phút)',
                  ),
                  items: [
                    for (var i = 1; i <= 59; i++)
                      DropdownMenuItem(value: i, child: Text('$i phút')),
                  ],
                  onChanged: (value) {
                    if (value != null) update(() => interval = value);
                  },
                ),
                const SizedBox(height: 12),
                const Text(
                  'Lịch kiểm tra · giờ Việt Nam (UTC+7), tối đa 8 mốc',
                ),
                for (var i = 0; i < schedules.length; i++) ...[
                  Wrap(
                    spacing: 2,
                    children: [
                      for (var day = 0; day < 7; day++)
                        FilterChip(
                          label: Text(
                            const [
                              'T2',
                              'T3',
                              'T4',
                              'T5',
                              'T6',
                              'T7',
                              'CN',
                            ][day],
                          ),
                          selected:
                              (schedules[i]['days_mask'] as int) & (1 << day) !=
                              0,
                          onSelected: (_) => update(
                            () => schedules[i]['days_mask'] =
                                (schedules[i]['days_mask'] as int) ^ (1 << day),
                          ),
                        ),
                    ],
                  ),
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: () async {
                          final minute = schedules[i]['minute'] as int;
                          final time = await showTimePicker(
                            context: context,
                            initialTime: TimeOfDay(
                              hour: minute ~/ 60,
                              minute: minute % 60,
                            ),
                            builder: (context, child) => MediaQuery(
                              data: MediaQuery.of(context)
                                  .copyWith(alwaysUse24HourFormat: true),
                              child: child!,
                            ),
                          );
                          if (time != null) {
                            update(
                              () => schedules[i]['minute'] =
                                  time.hour * 60 + time.minute,
                            );
                          }
                        },
                        icon: const Icon(Icons.schedule),
                        label: Text(
                          '${(schedules[i]['minute'] ~/ 60).toString().padLeft(2, '0')}:${(schedules[i]['minute'] % 60).toString().padLeft(2, '0')}',
                        ),
                      ),
                      IconButton(
                        tooltip: 'Xóa mốc',
                        onPressed: () => update(() => schedules.removeAt(i)),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ),
                ],
                if (schedules.length < 8)
                  TextButton.icon(
                    onPressed: () => update(
                      () => schedules.add({'days_mask': 1, 'minute': 480}),
                    ),
                    icon: const Icon(Icons.add),
                    label: const Text('Thêm mốc'),
                  ),
                if (schedules.any((s) => s['days_mask'] == 0))
                  const Text('Mỗi mốc phải chọn ít nhất một ngày.'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy'),
            ),
            TextButton(
              onPressed: schedules.any((s) => s['days_mask'] == 0)
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Lưu'),
            ),
          ],
        ),
      ),
    );
    if (save != true || !_selectionCurrent(account, generation, selectedId)) {
      return;
    }
    await _run((account, generation, id) async {
      await _authorized(
        account,
        generation,
        (token) => account.api.vehicleSettings(token, id, interval, schedules),
      );
    });
  }

  String _kind(Object? kind) => switch (kind) {
    0 => 'Liên lạc',
    1 => 'Bất thường bắt đầu',
    2 => 'Vị trí bất thường',
    3 => 'Kết thúc bất thường',
    4 => 'Bắt đầu định vị',
    5 => 'Vị trí định vị',
    6 => 'Kết thúc định vị',
    7 => 'Kiểm tra theo lịch',
    8 => 'Bỏ lỡ lịch',
    _ => 'Sự kiện',
  };

  Widget _detail(BuildContext context) {
    final current = box, theme = Theme.of(context), f = flags;
    final mv = status?['battery_mv'],
        monitor = current?['monitor_id'] as String?;
    final action = current?['request_action'];
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(24),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Thẻ đặc biệt', style: theme.textTheme.headlineSmall),
            Wrap(
              spacing: 8,
              children: [
                if (widget.add case final add?)
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            await add();
                            if (mounted) await _reload();
                          },
                    icon: const Icon(Icons.add),
                    label: const Text('Thêm hộp xe'),
                  ),
                TextButton(
                  onPressed: busy || loading ? null : _reload,
                  child: const Text('Tải lại hộp xe'),
                ),
              ],
            ),
            if (loading && boxes == null)
              const LinearProgressIndicator(semanticsLabel: 'Đang tải hộp xe'),
            if (error != null)
              Text(error!, style: TextStyle(color: theme.colorScheme.error)),
            if (boxes?.isEmpty == true) const Text('Chưa có hộp xe.'),
            if (!widget.android && boxes?.isEmpty == true)
              const Text('Dùng Android ở gần để thêm hộp xe.'),
            if (current != null) ...[
              if (boxes!.length == 1)
                Text(vehicleName(current), style: theme.textTheme.titleLarge)
              else
                DropdownButtonFormField<String>(
                  key: ValueKey(selected),
                  initialValue: selected,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Hộp đang chọn'),
                  items: [
                    for (final row in boxes!)
                      DropdownMenuItem(
                        value: row['tag_id'] as String,
                        child: Text(
                          vehicleName(row),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (id) {
                          if (id == null || id == selected) return;
                          setState(() {
                            selected = id;
                            event = null;
                            events = null;
                            eventError = null;
                            confirmedEvents = ++eventVersion;
                          });
                          _loadEvents(id);
                        },
                ),
              const SizedBox(height: 8),
              Text(
                _point(lastFix) == null
                    ? 'Chưa có tọa độ thiết bị'
                    : '${stale ? 'Vị trí cũ' : 'Vị trí cuối'}: ${_time(lastFix?['fix_at'])}',
              ),
              if (_point(lastFix) != null) Text(_source(lastFix)),
              Text(
                status == null
                    ? 'Chưa có báo cáo từ hộp'
                    : 'Máy chủ nhận gần nhất: ${_time(status?['received_at'])}${fresh ? '' : ' · trạng thái có thể đã cũ'}',
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton(
                    onPressed: canWrite ? _locate : null,
                    child: const Text('Định vị ngay'),
                  ),
                  if ((pending && action == 'start') || activeFix)
                    OutlinedButton(
                      onPressed: canWrite ? () => _locate(cancel: true) : null,
                      child: const Text('Hủy định vị'),
                    ),
                ],
              ),
              if (pending)
                Text(
                  '${action == 'cancel' ? 'Chờ hộp xác nhận hủy' : 'Chờ hộp nhận yêu cầu'} · hết hạn ${_time(box?['request_expires_at'])}',
                )
              else if (ack != null)
                Text(
                  '${lateAck
                      ? 'Xác nhận đến muộn'
                      : action == 'cancel'
                      ? 'Hộp đã xác nhận hủy'
                      : 'Hộp đã nhận yêu cầu'}: ${_time(box?['request_ack_at'])}',
                )
              else if (action != null && expires != null)
                const Text('Yêu cầu đã hết hạn; hộp chưa xác nhận.'),
              if (activeFix)
                const Text('Hộp xác nhận đang định vị trong báo cáo gần nhất')
              else if ((f ?? 0) & 64 != 0)
                const Text(
                  'Báo cáo từng ghi nhận định vị; chưa rõ trạng thái hiện tại.',
                ),
              if ((f ?? 0) & 32 != 0)
                Text(
                  fresh
                      ? 'Hộp báo phiên bất thường trong báo cáo gần nhất'
                      : 'Báo cáo cũ có phiên bất thường',
                ),
              const Text(
                'Hộp chỉ nhận lệnh khi liên lạc lại. Không hủy phiên bất thường.',
              ),
              const Divider(),
              Text(switch (f) {
                null => 'GNSS: Chưa có dữ liệu',
                _ when _accuracy(status) != null =>
                  'Báo cáo cuối dùng vị trí Wi-Fi, không phải GNSS',
                final x when x & 128 != 0 => 'GNSS: Không hỗ trợ',
                _ =>
                  _point(status) == null
                      ? 'GNSS: Báo cáo cuối không có fix'
                      : 'GNSS: Có fix trong báo cáo cuối',
              }),
              Text(switch (f) {
                null => 'IMU: Chưa có dữ liệu',
                final x when x & 2 == 0 => 'IMU: Không có mẫu hợp lệ',
                final x when x & 4 != 0 => 'IMU: Báo chuyển động',
                _ => 'IMU: Không báo chuyển động',
              }),
              Text(
                mv is int && mv > 0
                    ? 'Điện áp modem: $mv mV${mv < 3400 ? ' · Điện áp thấp' : ''}'
                    : 'Chưa có số đo pin',
              ),
              Text(
                monitor == null
                    ? 'Không gán thẻ giám sát'
                    : '${_tagName(monitor)} · ${monitorState(current)}',
              ),
              if (monitor != null)
                Text(switch (f) {
                  null => 'Giám sát: Chưa có báo cáo',
                  final x when x & 16 == 0 => 'Giám sát: Chưa có kết luận',
                  final x when x & 8 != 0 => 'Giám sát: Đã thấy thẻ',
                  _ => 'Giám sát: Không thấy thẻ',
                }),
              Text(boxState(current)),
              const Text(
                'Chỉ định và đồng bộ từ chi tiết thẻ trong Thẻ thường.',
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: canWrite ? _settings : null,
                    child: const Text('Cài đặt'),
                  ),
                  TextButton(
                    onPressed: canWrite ? _rename : null,
                    child: const Text('Đổi tên'),
                  ),
                  TextButton(
                    onPressed: canWrite ? _remove : null,
                    child: const Text('Gỡ hộp xe'),
                  ),
                ],
              ),
              const Divider(),
              Text(
                'Lịch sử hộp xe · 50 bản ghi mới nhất',
                style: theme.textTheme.titleMedium,
              ),
              const Text(
                'Cảnh báo chỉ hiển thị trong ứng dụng; không có thông báo nền.',
              ),
              if (eventError != null)
                Text(eventError!)
              else if (events == null)
                const Text('Đang tải lịch sử…')
              else if (events!.isEmpty)
                const Text('Chưa có sự kiện.'),
              if (event != null) ...[
                if (_track().length < 2 && _point(event) == null)
                  const Text('Bản ghi này chưa có vị trí.'),
                TextButton(
                  onPressed: () => setState(() => event = null),
                  child: const Text('Về vị trí cuối'),
                ),
              ],
              for (final row in events ?? const <RowData>[])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_kind(row['kind'])),
                  subtitle: Text(_eventTimes(row)),
                  selected: identical(event, row),
                  onTap: () => setState(() => event = row),
                ),
            ],
            const SizedBox(height: 8),
            const Text(
              'Bản đồ chi tiết dùng OpenFreeMap. Dịch vụ bản đồ nhận địa chỉ mạng và vùng đang xem.',
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.account.session == null
      ? const MapView()
      : MapView(
          marker: _point(lastFix),
          accuracyM: _accuracy(lastFix),
          track: _track(),
          stale: stale,
          eventMarker: _point(event),
          eventAccuracyM: _accuracy(event),
          focus: (selected, event?['boot'], event?['seq']),
          detail: _detail(context),
        );
}
