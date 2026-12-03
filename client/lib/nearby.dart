import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' show ClientException;

import 'account.dart';
import 'ownership.dart';
import 'service.dart';

class NearbyPage extends StatefulWidget {
  const NearbyPage({
    super.key,
    this.account,
    this.onLinked,
    this.vehicle = false,
  });
  final Account? account;
  final VoidCallback? onLinked;
  final bool vehicle;

  @override
  State<NearbyPage> createState() => _NearbyState();
}

typedef _Tag = ({
  String handle,
  String? id,
  bool owned,
  bool cq4,
  bool legacy,
  bool vehicle,
});

class _NearbyState extends State<NearbyPage> {
  static const channel = MethodChannel('vn.chongquen/nearby');
  static final bleId = RegExp(r'^CQ-[0-9A-F]{16}$');
  static const press =
      'Khi đèn sáng liên tục, nhấn và thả nút một lần trong 25 giây.';
  static const recovery = 'Khôi phục liên kết bị gián đoạn';
  static const uncertain =
      'Chưa rõ kết quả liên kết. Quét lại; nếu thẻ đã gán, chọn Khôi phục liên kết bị gián đoạn bằng cùng tài khoản.';
  List<_Tag> tags = [];
  _Tag? selected;
  String? message;
  bool busy = false;
  bool recovering = false;
  int? inspected;
  bool confirming = false;
  bool scanned = false;
  int? stage;
  int operation = 0;

  @override
  void initState() {
    super.initState();
    widget.account?.addListener(_accountChanged);
  }

  @override
  void didUpdateWidget(NearbyPage old) {
    super.didUpdateWidget(old);
    if (old.account != widget.account) {
      old.account?.removeListener(_accountChanged);
      widget.account?.addListener(_accountChanged);
      _accountChanged();
    }
  }

  void _clearScan() {
    tags = [];
    selected = null;
    inspected = null;
    scanned = false;
  }

  void _accountChanged() {
    final op = ++operation;
    setState(() {
      _clearScan();
      confirming = recovering = false;
      stage = null;
      message = null;
    });
    if (busy) unawaited(_stop(op));
  }

  Future<void> _stop(int op) async {
    await _cancelNative();
    if (mounted && operation == op) setState(() => busy = false);
  }

  Future<void> _cancelNative() async {
    try {
      await channel.invokeMethod<void>('cancel');
    } on PlatformException {
      // The native deadline still closes the link.
    } on MissingPluginException {
      // There is no link on this platform.
    }
  }

  Future<void> _cancel() async {
    final op = ++operation;
    setState(() {
      message = switch (stage) {
        1 || 3 => uncertain,
        0 => 'Đã dừng liên kết.',
        _ when confirming => 'Đã hủy xác nhận.',
        _ => 'Đã dừng đọc hoặc quét thẻ.',
      };
      if (stage == 1 || stage == 3) _clearScan();
      confirming = false;
      stage = null;
    });
    await _stop(op);
  }

  void _close() {
    ++operation;
    if (busy) unawaited(_cancelNative());
    busy = false;
  }

  @override
  void dispose() {
    widget.account?.removeListener(_accountChanged);
    _close();
    super.dispose();
  }

  Future<void> _claim() async {
    final account = widget.account;
    final tag = selected;
    final id = tag?.id;
    if (busy ||
        id == null ||
        tag == null ||
        account == null ||
        account.session == null) {
      return;
    }
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    final op = ++operation;
    final generation = account.generation;
    bool active() =>
        mounted &&
        route?.isActive != false &&
        op == operation &&
        account == widget.account &&
        generation == account.generation;
    setState(() {
      busy = true;
      message = null;
      stage = 0;
    });
    const retry =
        'Kết nối bị gián đoạn. Kiểm tra mạng, đưa thẻ lại gần rồi thử lại.';
    try {
      final tagUuid = await linkTag3(
        account: account,
        advertisedBleId: id,
        vehicle: tag.vehicle,
        active: active,
        exchange: (command, [envelope]) =>
            channel.invokeMethod<Uint8List>('claim3Exchange', {
              'handle': tag.handle,
              'command': command,
              'envelope': ?envelope,
              if (tag.vehicle) 'kind': 'vehicle',
            }),
        stage: (kind) => setState(() => stage = kind),
      );
      if (!active()) return;
      setState(() {
        busy = recovering = false;
        stage = null;
        _clearScan();
        message = 'Đã liên kết';
      });
      if (route?.isCurrent == true && navigator.canPop()) {
        navigator.pop<String>(tagUuid);
      } else {
        widget.onLinked?.call();
      }
    } on ServiceError catch (e) {
      if (!active()) return;
      message = switch (e.status) {
        400 when e.code == 'invalid_request' => 'Máy chủ chưa hỗ trợ phiên bản của thẻ. Cần cập nhật dịch vụ Chống Quên.',
        400 => 'Yêu cầu liên kết không hợp lệ hoặc đã hết hạn. Hãy thử lại.',
        401 => 'Phiên đăng nhập không hợp lệ. Hãy đăng nhập lại.',
        403 || 409 => 'Không thể xác minh thẻ cho tài khoản này. Nếu thẻ đã gán, hãy dùng tài khoản đã liên kết thẻ.',
        404 => 'Không tìm thấy dịch vụ liên kết. Kiểm tra cấu hình Supabase.',
        429 => 'Có quá nhiều yêu cầu. Vui lòng chờ rồi thử lại.',
        _ => stage == 3 ? uncertain : retry,
      };
    } on FormatException {
      if (active()) {
        message = stage == 3
            ? uncertain
            : 'Phản hồi liên kết không hợp lệ. Hãy quét lại và thử lại.';
      }
    } on MissingPluginException {
      if (active()) {
        message = 'Bản ứng dụng này chưa hỗ trợ liên kết qua Bluetooth.';
      }
    } on PlatformException catch (e) {
      if (!active()) return;
      if (_scanInvalid(e.code)) _clearScan();
      message = switch (e.code) {
        'permission' => 'Cần cấp quyền Bluetooth để liên kết thẻ.',
        'disabled' => 'Bluetooth đang tắt. Bật Bluetooth rồi quét lại.',
        'expired' when stage == 1 =>
          'Hết thời gian nhấn nút. Quét lại để thử liên kết.',
        'timeout' || 'disconnected' when stage == 1 => uncertain,
        'timeout' || 'disconnected' => retry,
        'invalid' => 'Không đọc được giao thức liên kết. Hãy quét lại.',
        'rejected' =>
          'Thẻ từ chối yêu cầu. Kiểm tra thẻ và tài khoản đã liên kết.',
        _ => 'Không thể kết nối thẻ qua Bluetooth. Hãy thử lại.',
      };
    } on Exception catch (e) {
      if (e is! TimeoutException && e is! ClientException) rethrow;
      if (active()) message = stage == 3 ? uncertain : retry;
    } finally {
      if (active() && busy) await _cancelNative();
      if (active() && busy) {
        setState(() {
          // Ownership may have changed before we could read or forward the proof.
          if (stage == 1 || stage == 3) _clearScan();
          busy = false;
          stage = null;
        });
      }
    }
  }

  List<_Tag> _discovered(List<Object?>? rows) {
    final accountMode = widget.account != null;
    final found = <String, _Tag>{};
    final ambiguous = <String>{};
    for (final row in rows ?? const []) {
      if (row is! Map) continue;
      final handle = row['handle'];
      if (handle is! String || handle.isEmpty) continue;
      if (!accountMode && row['protocol'] != 4) {
        // ponytail: only explicit CQ1 is safe to inspect; native 2/3 are ambiguous.
        found[handle] = (
          handle: handle,
          id: null,
          owned: false,
          cq4: false,
          legacy: row['protocol'] == 1,
          vehicle: false,
        );
        continue;
      }
      final id = row['ble_id'], owned = row['owned'];
      final kind = row['kind'];
      final vehicle = kind == 'vehicle';
      if (row['protocol'] != 4 ||
          (kind != null && kind != 'ordinary' && !vehicle) ||
          (accountMode && vehicle != widget.vehicle) ||
          id is! String ||
          id.length != 19 ||
          !bleId.hasMatch(id) ||
          owned is! bool) {
        continue;
      }
      final tag = (
        handle: handle,
        id: id,
        owned: owned,
        cq4: true,
        legacy: false,
        vehicle: vehicle,
      );
      final previous = found[id];
      if (previous != null && previous != tag) ambiguous.add(id);
      found[id] = tag;
    }
    return [
      for (final entry in found.entries)
        if (!ambiguous.contains(entry.key)) entry.value,
    ];
  }

  bool _scanInvalid(String code) =>
      const {'invalid', 'permission', 'disabled', 'unavailable'}.contains(code);

  Future<void> _run([int? index, bool confirm = false]) async {
    if (busy ||
        (widget.account != null && widget.account?.session == null) ||
        (index != null &&
            (widget.account != null ||
                index < 0 ||
                index >= tags.length ||
                !tags[index].legacy))) {
      return;
    }
    final op = ++operation;
    bool active() => mounted && op == operation;
    setState(() {
      busy = true;
      message = null;
      inspected = null;
      confirming = confirm;
      if (index == null) _clearScan();
    });
    try {
      if (index == null) {
        final rows = await channel.invokeListMethod<Object?>('discover');
        if (!active()) return;
        tags = _discovered(rows);
        scanned = true;
        if (widget.account == null
            ? tags.isEmpty
            : !tags.any((tag) => tag.owned == recovering)) {
          message = widget.account == null
              ? 'Không tìm thấy thẻ trong lần quét này. Kiểm tra nguồn thẻ, đưa điện thoại lại gần rồi quét lại.'
              : recovering
              ? 'Không tìm thấy thẻ đã gán ở gần.'
              : 'Không tìm thấy thẻ chưa liên kết. Đưa điện thoại lại gần thẻ đang nháy đèn rồi quét lại.';
        }
      } else {
        final info = await channel.invokeMethod<String>(
          confirm ? 'confirm' : 'inspect',
          {'handle': tags[index].handle},
        );
        if (!active()) return;
        if (confirm && info == 'CQ1:pressed') {
          message = 'Đã xác nhận nút trên thẻ';
          inspected = index;
        } else if (!confirm && info == 'CQ1:ordinary:unclaimed') {
          inspected = index;
          message = 'Thẻ chưa liên kết';
        } else {
          message = 'Thẻ không hỗ trợ phiên bản này.';
        }
      }
    } on PlatformException catch (e) {
      if (!active()) return;
      if (_scanInvalid(e.code)) _clearScan();
      message = switch (e.code) {
        'permission' => 'Cần cấp quyền Bluetooth để tìm thẻ. Kiểm tra quyền trong cài đặt ứng dụng.',
        'disabled' => 'Bluetooth đang tắt. Bật Bluetooth rồi quét lại.',
        'unavailable' => 'Thiết bị này không có Bluetooth phù hợp.',
        'busy' => 'Bluetooth đang bận. Hãy thử lại.',
        'timeout' when confirm => 'Hết thời gian xác nhận. Chọn lại thẻ, đợi đèn sáng liên tục rồi nhấn và thả nút.',
        'timeout' ||
        'disconnected' => 'Không thể hoàn tất quét Bluetooth. Hãy thử lại.',
        _ =>
          index == null
              ? 'Không thể quét Bluetooth. Hãy thử lại.'
              : 'Không thể đọc thẻ. Hãy quét lại.',
      };
    } on MissingPluginException {
      if (active()) message = 'Bản ứng dụng này chưa có kết nối Bluetooth.';
    } finally {
      if (active()) {
        setState(() {
          busy = confirming = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final visible = tags.where((tag) => tag.owned == recovering);
    final canChoose = account?.session != null && !busy && visible.isNotEmpty;
    final status = busy
        ? switch (stage) {
            1 => press,
            3 => 'Chờ hoàn tất liên kết',
            0 => 'Đang kiểm tra thẻ và tài khoản…',
            _ when confirming => press,
            _ => 'Đang tìm hoặc đọc thẻ…',
          }
        : message;
    return PopScope<Object?>(
      onPopInvokedWithResult: (didPop, _) {
        // The route stays mounted during its exit animation.
        if (didPop) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            account == null
                ? 'Tìm thẻ ở gần'
                : widget.vehicle
                ? 'Thêm hộp xe'
                : 'Thêm thẻ',
          ),
        ),
        bottomNavigationBar: canChoose
            ? SafeArea(
                minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: selected == null ? null : _claim,
                  child: Text(
                    recovering ? 'Thử liên kết lại' : 'Bắt đầu liên kết',
                  ),
                ),
              )
            : null,
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (account == null && !busy) ...[
                FilledButton.icon(
                  onPressed: _run,
                  icon: const Icon(Icons.bluetooth_searching),
                  label: const Text('Quét Bluetooth'),
                ),
                const SizedBox(height: 16),
              ],
              if (account == null && status != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Semantics(liveRegion: true, child: Text(status)),
                ),
              if (account == null)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Quảng bá không phải kết nối hay bằng chứng sở hữu. Không thể truy cập thẻ của tài khoản khác. Đăng nhập để liên kết và điều khiển thẻ của bạn.',
                  ),
                ),
              if (stage != null && selected?.id != null)
                Text('Thẻ đang liên kết: ${selected!.id}')
              else if (account != null && !busy)
                Text(
                  account.session == null
                      ? 'Đăng nhập Google để liên kết thẻ.'
                      : recovering
                      ? 'Chỉ chọn thẻ bạn đã thử liên kết bằng tài khoản này. Không chọn thẻ của người khác.'
                      : 'Đưa điện thoại lại gần thẻ đang nháy đèn. Quét Bluetooth rồi chọn thẻ muốn thêm.',
                ),
              if (account != null && status != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Semantics(liveRegion: true, child: Text(status)),
                ),
              if (busy)
                TextButton(
                  onPressed: _cancel,
                  child: Text(
                    stage != null
                        ? 'Dừng liên kết'
                        : confirming
                        ? 'Hủy xác nhận'
                        : 'Dừng quét',
                  ),
                )
              else if (account == null || account.session != null) ...[
                if (canChoose) ...[
                  const SizedBox(height: 16),
                  for (final tag in visible)
                    ListTile(
                      leading: Icon(
                        tag.vehicle
                            ? Icons.directions_car_outlined
                            : Icons.sell_outlined,
                      ),
                      title: Text(tag.vehicle ? 'Hộp xe' : 'Thẻ thường'),
                      subtitle: Text(tag.id!),
                      trailing: Icon(
                        selected == tag
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                      ),
                      selected: selected == tag,
                      onTap: () => setState(() {
                        selected = tag;
                        message = null;
                      }),
                    ),
                  TextButton(onPressed: _run, child: const Text('Quét lại')),
                ] else if (account != null) ...[
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _run,
                    icon: const Icon(Icons.bluetooth_searching),
                    label: const Text('Quét Bluetooth'),
                  ),
                ],
                if (account != null)
                  TextButton(
                    onPressed: () => setState(() {
                      recovering = !recovering;
                      selected = null;
                      message = null;
                    }),
                    child: Text(
                      recovering ? 'Quay lại thêm thẻ mới' : recovery,
                    ),
                  ),
                if (account == null && scanned && tags.isNotEmpty)
                  Text('Lần quét gần nhất: tìm thấy ${tags.length} thẻ'),
                if (account == null)
                  for (var i = 0; i < tags.length; i++)
                    if (tags[i].cq4)
                      ListTile(
                        leading: const Icon(Icons.bluetooth),
                        title: Text(
                          '${tags[i].vehicle ? 'Hộp xe' : 'Thẻ CQ4'} ${i + 1}',
                        ),
                        subtitle: Text(
                          tags[i].owned
                              ? 'Quảng bá: đã liên kết'
                              : 'Quảng bá: chưa liên kết',
                        ),
                      )
                    else if (tags[i].legacy)
                      ListTile(
                        leading: const Icon(Icons.sell_outlined),
                        title: Text('Thẻ thường ${i + 1}'),
                        subtitle: Text(
                          inspected == i
                              ? (message == 'Đã xác nhận nút trên thẻ'
                                    ? 'Đã xác nhận nút, chưa liên kết'
                                    : 'Đã đọc thông tin công khai')
                              : 'Chạm để xác nhận bằng nút',
                        ),
                        onTap: () => _run(i, true),
                        trailing: IconButton(
                          tooltip: 'Đọc thông tin thẻ ${i + 1}',
                          icon: const Icon(Icons.info_outline),
                          onPressed: () => _run(i),
                        ),
                      )
                    else
                      // A service-only result may be CQ4 with missed manufacturer data.
                      ListTile(
                        leading: const Icon(Icons.bluetooth),
                        title: Text('Thẻ ở gần ${i + 1}'),
                        subtitle: const Text(
                          'Chưa xác định phiên bản quảng bá',
                        ),
                      ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
