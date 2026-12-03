import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

typedef RowData = Map<String, dynamic>;
bool isOrdinary(RowData row) =>
    row['kind'] == null || row['kind'] == 'ordinary';
typedef TagAppearance = ({String? icon, String? color});
typedef Inventory = ({
  List<RowData> groups,
  List<RowData> tags,
  List<RowData> observations,
});
const Inventory emptyInventory = (groups: [], tags: [], observations: []);

enum InventoryPart {
  groups('nhóm'),
  tags('thẻ'),
  observations('ghi nhận');

  const InventoryPart(this.label);
  final String label;
}

String inventoryFailure(InventoryPart part, Object error) {
  final name = 'Không tải được danh sách ${part.label}.';
  if (error is ServiceError) {
    return switch (error.status) {
      401 => '$name Phiên đăng nhập cần xác thực lại.',
      403 => '$name Tài khoản không có quyền đọc mục này.',
      503
          when const {
            'PGRST000',
            'PGRST001',
            'PGRST002',
          }.contains(error.code) =>
        '$name Máy chủ dữ liệu chưa kết nối được cơ sở dữ liệu (${error.code}).',
      404 when const {'42P01', 'PGRST205'}.contains(error.code) =>
        '$name Máy chủ chưa có bảng dữ liệu tương ứng (${error.code}).',
      429 => '$name Chờ một lát rồi tải lại.',
      >= 500 => '$name Dịch vụ dữ liệu tạm gián đoạn.',
      _ => '$name Máy chủ từ chối yêu cầu (${error.status}).',
    };
  }
  if (error is TimeoutException || error is http.ClientException) {
    return '$name Kiểm tra mạng rồi tải lại.';
  }
  return '$name Phản hồi dữ liệu không hợp lệ.';
}

String _url64(List<int> v) => base64Url.encode(v).replaceAll('=', '');
String secret() {
  final rng = Random.secure();
  return _url64(List.generate(48, (_) => rng.nextInt(256)));
}

String challenge(String verifier) =>
    _url64(sha256.convert(ascii.encode(verifier)).bytes);

class Config {
  const Config(this.url, this.key);
  const Config.environment()
    : url = const String.fromEnvironment('SUPABASE_URL'),
      key = const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
  final String url, key;
  bool get valid {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        (uri.path.isEmpty || uri.path == '/') &&
        RegExp(r'^sb_publishable_[a-zA-Z0-9_-]+$').hasMatch(key);
  }
}

class Session {
  const Session(
    this.access,
    this.refresh,
    this.until,
    this.id,
    this.email, {
    this.name = '',
  });
  final String access, refresh, id, email, name;
  final DateTime until;
  static Session parse(RowData data) {
    final access = data['access_token'],
        refresh = data['refresh_token'],
        seconds = data['expires_in'],
        user = data['user'];
    if (access is! String ||
        access.isEmpty ||
        refresh is! String ||
        refresh.isEmpty ||
        seconds is! int ||
        seconds <= 0 ||
        user is! Map ||
        user['id'] is! String ||
        (user['id'] as String).isEmpty) {
      throw const FormatException('Phiên đăng nhập không hợp lệ.');
    }
    final metadata = user['user_metadata'];
    final name = metadata is Map
        ? [metadata['full_name'], metadata['name']]
              .whereType<String>()
              .map((value) => value.trim())
              .firstWhere((value) => value.isNotEmpty, orElse: () => '')
        : '';
    return Session(
      access,
      refresh,
      DateTime.now().toUtc().add(Duration(seconds: seconds)),
      user['id'],
      user['email'] is String ? user['email'] as String : '',
      name: name,
    );
  }

  bool get needsRefresh =>
      !until.isAfter(DateTime.now().toUtc().add(const Duration(seconds: 60)));
}

class ServiceError implements Exception {
  const ServiceError(
    this.status, [
    this.code = '',
    this.missingTagKind = false,
    this.missingWifiAccuracy = false,
  ]);
  final int status;
  final String code;
  final bool missingTagKind;
  final bool missingWifiAccuracy;
  @override
  String toString() => 'Không thực hiện được yêu cầu ($status).';
  bool get invalidRefresh =>
      status == 401 ||
      status == 403 ||
      (status == 400 &&
          const {
            'refresh_token_not_found',
            'refresh_token_already_used',
            'session_not_found',
            'invalid_grant',
            'bad_jwt',
          }.contains(code));
}

String googleSignInMessage(Object error) {
  if (error is TimeoutException || error is http.ClientException) {
    return 'Không kết nối được dịch vụ tài khoản. Kiểm tra mạng rồi thử lại.';
  }
  if (error is ServiceError) {
    if (const {
      'google_configuration',
      'provider_disabled',
      'oauth_provider_disabled',
    }.contains(error.code)) {
      return 'Đăng nhập Google chưa được thiết lập đúng cho bản này.';
    }
    if (error.code == 'signup_disabled') {
      return 'Dịch vụ chưa cho phép tạo tài khoản mới. Hãy liên hệ người quản lý.';
    }
    if (error.code == 'google_interrupted' ||
        error.status == 400 ||
        error.status == 401) {
      return 'Chưa xác nhận được tài khoản Google. Chọn lại tài khoản để thử tiếp.';
    }
    if (error.status == 429) {
      return 'Có quá nhiều lượt đăng nhập. Chờ một lúc rồi thử lại.';
    }
    if (error.status >= 500) {
      return 'Dịch vụ tài khoản tạm thời gián đoạn. Hãy thử lại sau.';
    }
  }
  return 'Chưa đăng nhập được bằng Google. Hãy thử lại hoặc chọn tài khoản khác.';
}

class Api {
  Api(this.config, this.client);
  final Config config;
  final http.Client client;
  Uri uri(String path, [Map<String, String>? query]) =>
      Uri.parse(config.url).replace(path: path, queryParameters: query);
  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, String>? query,
    String? token,
    RowData? body,
    bool rows = false,
  }) async {
    if (!config.valid) throw const ServiceError(0);
    final request = http.Request(method, uri(path, query))
      ..followRedirects = false
      ..headers.addAll({
        'apikey': config.key,
        'Accept': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
        if (rows) 'Prefer': 'return=representation',
      });
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final response = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      String code = '';
      var missingTagKind = false;
      var missingWifiAccuracy = false;
      try {
        final error = jsonDecode(utf8.decode(response.bodyBytes));
        if (error is Map) {
          code = (error['error_code'] ?? error['code'] ?? error['error'] ?? '')
              .toString();
          missingTagKind =
              code == '42703' &&
              error['message'] == 'column cq_tags.kind does not exist';
          missingWifiAccuracy =
              code == '42703' &&
              error['message'] ==
                  'column cq_vehicle_events.wifi_accuracy_m does not exist';
        }
      } on FormatException {
        /* Không hiện nội dung trả về. */
      }
      throw ServiceError(
        response.statusCode,
        code,
        missingTagKind,
        missingWifiAccuracy,
      );
    }
    return response.bodyBytes.isEmpty
        ? null
        : jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<Session> exchange(String grant, RowData credentials) async =>
      Session.parse(
        await _send(
          'POST',
          '/auth/v1/token',
          query: {'grant_type': grant},
          body: credentials,
        ),
      );
  Future<void> logout(String access) async {
    await _send(
      'POST',
      '/auth/v1/logout',
      query: {'scope': 'local'},
      token: access,
    );
  }

  Future<List<RowData>> _table(
    String name,
    String columns,
    String order,
    String token, {
    int? limit,
    String prefix = 'cq_',
    Map<String, String> filters = const {},
  }) async {
    final result = <RowData>[];
    while (true) {
      final page = (await _send(
        'GET',
        '/rest/v1/$prefix$name',
        token: token,
        query: {
          ...filters,
          'select': columns,
          'order': order,
          'limit': '${limit ?? 200}',
          'offset': '${result.length}',
        },
      ) as List).cast<RowData>();
      result.addAll(page);
      if (page.isEmpty || limit != null || page.length < 200) return result;
    }
  }

  Future<RowData> ownership(String token, String op, RowData fields) async {
    final response = await _send(
      'POST',
      '/functions/v1/cq-ownership',
      token: token,
      body: {...fields, 'op': op},
    );
    if (response is! RowData) throw const FormatException();
    return response;
  }

  Future<RowData> tagContext(String token, String id) async {
    final value = await _send(
      'POST',
      '/rest/v1/rpc/cq4_context',
      token: token,
      body: {'p_tag_id': id},
    );
    if (value is! RowData) throw const FormatException();
    return value;
  }

  Future<void> setTagPower(String token, String id, int level) async {
    if (level < 0 || level > 2) throw const FormatException();
    await _send(
      'POST',
      '/rest/v1/rpc/cq4_set_power',
      token: token,
      body: {'p_tag_id': id, 'p_level': level},
    );
  }

  Future<void> editTag(
    String token,
    String id,
    String name,
    String group, [
    TagAppearance? appearance,
  ]) async {
    await _send(
      'POST',
      appearance == null
          ? '/rest/v1/rpc/cq_edit_tag'
          : '/rest/v1/rpc/cq_edit_tag_appearance',
      token: token,
      body: {
        'p_tag_id': id,
        'p_name': name.trim(),
        'p_group_id': group,
        if (appearance != null) ...{
          'p_icon': appearance.icon,
          'p_color': appearance.color,
        },
      },
    );
  }

  Future<void> removeTag(String token, String id, {int? protocol = 2}) async {
    if (protocol == null) {
      final removed = await _send(
        'POST',
        '/rest/v1/rpc/cq_remove_registered_tag',
        token: token,
        body: {'p_tag_id': id},
      );
      if (removed != true) throw const ServiceError(409);
      return;
    }
    final response = await ownership(
      token,
      protocol == 3 || protocol == 4 ? 'cq3_remove' : 'remove',
      {'tag_id': id},
    );
    if (response['step'] != 'removed') throw const FormatException();
  }

  Future<List<RowData>> _tags(String token) async {
    const fields = 'id,name,group_id,desired_version,applied_version';
    // Keep archive filtering intact when only the appearance migration is absent.
    var hasKind = true;
    for (final columns in [
      '$fields,revoked_at,icon,color,claim_protocol,registered_device_id,ble_id,tx_power',
      '$fields,revoked_at,icon,color,claim_protocol,registered_device_id',
      '$fields,revoked_at,icon,color,claim_protocol',
      '$fields,revoked_at,icon,color',
      '$fields,revoked_at',
      fields,
    ]) {
      Future<List<RowData>> read() async => (await _table(
        'tags',
        hasKind ? 'kind,$columns' : columns,
        'id',
        token,
        filters: hasKind ? const {'kind': 'eq.ordinary'} : const {},
      )).where(isOrdinary).toList();
      try {
        try {
          return await read();
        } on ServiceError catch (e) {
          if (!hasKind || !e.missingTagKind) rethrow;
          hasKind = false; // Legacy schema cannot contain vehicles.
          return await read();
        }
      } on ServiceError catch (e) {
        if (columns == fields || e.status != 400 || e.code != '42703') rethrow;
      }
    }
    throw const FormatException();
  }

  Future<List<RowData>> vehicles(String token) async {
    final rows = await _table(
      'vehicles',
      'tag_id,monitor_id,monitor_ready,revision,applied_revision,interval_min,schedules,status,last_fix,request_id,request_action,request_expires_at,request_ack_at,tag:cq_tags!cq_vehicles_tag_id_fkey(name)',
      'tag_id',
      token,
    );
    return [
      for (final row in rows)
        if (row['tag_id'] is String)
          {...row, 'name': row['tag'] is Map ? row['tag']['name'] : null},
    ];
  }

  Future<List<RowData>> vehicleEvents(String token, String id) async {
    const columns =
        'tag_id,boot,seq,kind,flags,battery_mv,lat,lng,fix_at,ref,received_at';
    Future<List<RowData>> read(String select) async => (await _table(
      'vehicle_events',
      select,
      'received_at.desc,boot.desc,seq.desc',
      token,
      filters: {'tag_id': 'eq.$id'},
      limit: 50,
    )).where((row) => row['tag_id'] == id).take(50).toList();
    try {
      return await read('$columns,wifi_accuracy_m');
    } on ServiceError catch (e) {
      if (e.status != 400 || !e.missingWifiAccuracy) rethrow;
      return read(columns); // Compatible with the previous vehicle migration.
    }
  }

  Future<void> renameVehicle(String token, String id, String name) async {
    if (await _vehicleRpc(token, 'cqv_rename', id, {'p_name': name.trim()}) !=
        true) {
      throw const FormatException();
    }
  }

  Future<dynamic> _vehicleRpc(
    String token,
    String op,
    String id, [
    RowData fields = const {},
  ]) => _send(
    'POST',
    '/rest/v1/rpc/$op',
    token: token,
    body: {'p_tag_id': id, ...fields},
  );

  Future<RowData> vehicleWifiContext(String token, String id) async {
    final value = await _vehicleRpc(token, 'cqv_wifi_context', id);
    if (value is! RowData) throw const FormatException();
    return value;
  }

  Future<void> setVehicleMonitor(
    String token,
    String id,
    String? monitor,
  ) async {
    if (await _vehicleRpc(token, 'cqv_set_monitor', id, {
          'p_monitor_id': monitor,
        }) !=
        true) {
      throw const FormatException();
    }
  }

  Future<void> vehicleSettings(
    String token,
    String id,
    int interval,
    List<RowData> schedules,
  ) async {
    if (interval < 1 ||
        interval > 59 ||
        schedules.length > 8 ||
        schedules.any((s) {
          final days = s['days_mask'], minute = s['minute'];
          return s.length != 2 ||
              days is! int ||
              days < 1 ||
              days > 127 ||
              minute is! int ||
              minute < 0 ||
              minute > 1439;
        })) {
      throw const FormatException();
    }
    if (await _vehicleRpc(token, 'cqv_settings', id, {
          'p_interval_min': interval,
          'p_schedules': schedules,
        }) !=
        true) {
      throw const FormatException();
    }
  }

  Future<void> vehicleRequest(String token, String id, String action) async {
    if (action != 'start' && action != 'cancel') throw const FormatException();
    final receipt = await _vehicleRpc(token, 'cqv_request', id, {
      'p_action': action,
    });
    if (receipt is! int || receipt < 1 || receipt > 0xffffffff) {
      throw const FormatException();
    }
  }

  Future<RowData> monitorContext(String token, String id) async {
    final data = await _vehicleRpc(token, 'cqv_monitor_context', id);
    if (data is! RowData) throw const FormatException();
    return data;
  }

  Future<void> vehicleMonitorAck(
    String token,
    String id,
    String ack, {
    int? version,
  }) async {
    if (ack.length != 136 || !RegExp(r'^[0-9a-f]{136}$').hasMatch(ack)) {
      throw const FormatException();
    }
    final data = await ownership(token, 'cqv_monitor_ack', {
      'tag_id': id,
      'ack': ack,
    });
    if (data['step'] != 'applied' ||
        (version != null && data['version'] != version)) {
      throw const FormatException();
    }
  }

  Future<List<RowData>> loadPart(String token, InventoryPart part) =>
      switch (part) {
        InventoryPart.groups => _table(
          'groups',
          'id,name,enabled,is_default',
          'id',
          token,
        ),
        InventoryPart.tags => _tags(token),
        InventoryPart.observations => _table(
          'observations',
          'tag_id,observer_id,observed_at,state',
          'observed_at.desc,tag_id,observer_id',
          token,
          limit: 500,
        ),
      };

  Future<Inventory> load(String token) async {
    final rows = await Future.wait([
      for (final part in InventoryPart.values) loadPart(token, part),
    ]);
    return (groups: rows[0], tags: rows[1], observations: rows[2]);
  }

  Future<List<RowData>> history(String token) => _table(
    'history',
    'observer_id,boot,seq,uptime_ms,membership_mask,missing_mask,members,received_at',
    'received_at.desc,observer_id,boot,seq',
    token,
    limit: 100,
    prefix: 'cq4_',
  );

  Future<void> _group(
    String method,
    String token,
    String? id,
    RowData? body,
  ) async {
    final value = await _send(
      method,
      '/rest/v1/cq_groups',
      query: {
        'select': 'id',
        if (id != null) 'id': 'eq.$id',
        if (id != null) 'is_default': 'eq.false',
      },
      token: token,
      body: body,
      rows: true,
    );
    if (value is! List ||
        value.length != 1 ||
        (id != null && value.single['id'] != id)) {
      throw const ServiceError(409);
    }
  }

  Future<void> create(String token, String name) =>
      _group('POST', token, null, {'name': name.trim(), 'enabled': false});
  Future<void> rename(String token, String id, String name) =>
      _group('PATCH', token, id, {'name': name.trim()});
  Future<void> enable(String token, String id, bool value) =>
      _group('PATCH', token, id, {'enabled': value});
  Future<void> delete(String token, String id) async {
    await _send(
      'POST',
      '/rest/v1/rpc/cq_delete_group',
      token: token,
      body: {'p_group_id': id},
    );
  }
}
