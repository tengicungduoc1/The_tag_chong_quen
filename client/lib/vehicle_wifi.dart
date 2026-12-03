import 'dart:convert';

import 'package:flutter/material.dart';

import 'monitor.dart' show confirmVehicle, vehicleName;
import 'service.dart';

class VehicleWifiPage extends StatefulWidget {
  const VehicleWifiPage({super.key, required this.load, required this.save});

  final Future<List<RowData>> Function() load;
  final Future<void> Function(
    String id,
    String ssid,
    String password,
    bool Function() visible,
  )
  save;

  @override
  State<VehicleWifiPage> createState() => _VehicleWifiPageState();
}

class _VehicleWifiPageState extends State<VehicleWifiPage> {
  late Future<List<RowData>> boxes = widget.load();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Wi-Fi cho thẻ đặc biệt')),
    body: FutureBuilder(
      future: boxes,
      builder: (context, snapshot) {
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Chọn hộp ở gần. Chỉ cần nhập mật khẩu nếu muốn hộp dùng Wi-Fi nhà bạn để gửi dữ liệu.',
            ),
            const SizedBox(height: 12),
            if (snapshot.connectionState == ConnectionState.waiting)
              const LinearProgressIndicator(
                semanticsLabel: 'Đang tải danh sách hộp',
              )
            else if (snapshot.hasError) ...[
              const Text(
                'Không tải được danh sách hộp. Kiểm tra Internet và tài khoản.',
              ),
              TextButton(
                onPressed: () => setState(() => boxes = widget.load()),
                child: const Text('Thử lại'),
              ),
            ] else if (snapshot.data case final rows?) ...[
              if (rows.isEmpty)
                const Text('Chưa có thẻ đặc biệt trong tài khoản.'),
              for (final row in rows)
                ListTile(
                  leading: const Icon(Icons.wifi),
                  title: Text(vehicleName(row)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => _WifiForm(
                        name: vehicleName(row),
                        save: (ssid, password, visible) => widget.save(
                          row['tag_id'] as String,
                          ssid,
                          password,
                          visible,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ],
        );
      },
    ),
  );
}

class _WifiForm extends StatefulWidget {
  const _WifiForm({required this.name, required this.save});

  final String name;
  final Future<void> Function(String, String, bool Function()) save;

  @override
  State<_WifiForm> createState() => _WifiFormState();
}

class _WifiFormState extends State<_WifiForm> {
  final form = GlobalKey<FormState>();
  final ssid = TextEditingController(), password = TextEditingController();
  bool busy = false;

  Future<void> save({bool clear = false}) async {
    if (busy) return;
    if (clear) {
      if (!await confirmVehicle(
        context,
        'Xóa mạng đã lưu?',
        'Hộp sẽ dùng 4G khi gửi dữ liệu và vẫn có thể quét Wi-Fi để định vị.',
        'Xóa mạng',
      )) {
        return;
      }
    } else if (form.currentState?.validate() != true) {
      return;
    }
    if (!mounted || busy) return;
    final route = ModalRoute.of(context);
    final network = clear ? '' : ssid.text, secret = clear ? '' : password.text;
    FocusScope.of(context).unfocus();
    password.clear();
    setState(() => busy = true);
    try {
      await widget.save(
        network,
        secret,
        () => mounted && route?.isCurrent == true,
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    ssid.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: Text(widget.name)),
      body: Form(
        key: form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Mạng gửi dữ liệu',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text(
              'Dùng Bluetooth ở gần hộp để lưu một mạng 2,4 GHz WPA2/WPA3. Mật khẩu chỉ gửi tới hộp, không lưu trên máy chủ.',
            ),
            const SizedBox(height: 20),
            TextFormField(
              key: const ValueKey('vehicle-wifi-ssid'),
              controller: ssid,
              enabled: !busy,
              textInputAction: TextInputAction.next,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Tên mạng Wi-Fi (SSID)',
              ),
              validator: (v) =>
                  v == null ||
                      v.isEmpty ||
                      v.contains('\u0000') ||
                      utf8.encode(v).length > 32
                  ? 'Nhập tên mạng dài tối đa 32 byte UTF-8.'
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('vehicle-wifi-password'),
              controller: password,
              enabled: !busy,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Mật khẩu Wi-Fi'),
              validator: (v) =>
                  v == null ||
                      v.length < 8 ||
                      v.length > 63 ||
                      v.codeUnits.any((c) => c < 32 || c > 126)
                  ? 'Dùng mật khẩu 8–63 ký tự ASCII.'
                  : null,
            ),
            const SizedBox(height: 16),
            if (busy)
              const LinearProgressIndicator(
                semanticsLabel: 'Đang chờ hộp xác nhận',
              ),
            FilledButton(
              onPressed: busy ? null : save,
              child: const Text('Lưu Wi-Fi'),
            ),
            TextButton(
              onPressed: busy ? null : () => save(clear: true),
              child: const Text('Xóa mạng đã lưu'),
            ),
          ],
        ),
      ),
    ),
  );
}
