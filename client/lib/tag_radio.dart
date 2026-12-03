import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'service.dart';

final _id = RegExp(r'^CQ-[0-9A-F]{16}$');
final _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
final _hexPattern = RegExp(r'^[0-9a-f]+$');

Uint8List _bytes(Object? value, int count) {
  if (value is! String ||
      value.length != count * 2 ||
      !_hexPattern.hasMatch(value)) {
    throw const FormatException();
  }
  return Uint8List.fromList([
    for (var i = 0; i < value.length; i += 2)
      int.parse(value.substring(i, i + 2), radix: 16),
  ]);
}

String _hex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class TagProfile {
  const TagProfile._(
    this.id,
    this.version,
    this._token,
    this._config,
    this.members,
    this.mask,
  );
  final String id;
  final int version, mask;
  final Uint8List _token;
  final Uint8List? _config;
  final Map<String, int> members;

  factory TagProfile.parse(RowData row, {bool offline = false}) {
    final id = row['ble_id'],
        version = row['desired_version'],
        list = row['members'];
    final token = _bytes(row['token'], 16);
    final config = offline ? null : _bytes(row['config'], 24);
    final view = config == null ? null : ByteData.sublistView(config);
    final mask = view?.getUint16(20, Endian.little) ?? row['mask'];
    if (id is! String ||
        !_id.hasMatch(id) ||
        version is! int ||
        version < 1 ||
        version > 0xffffffff ||
        mask is! int ||
        mask < 0 ||
        mask > 0xffff ||
        token.every((b) => b == 0) ||
        (config != null &&
            (view!.getUint32(0, Endian.little) != version ||
                config[22] > 15 ||
                config[23] > 2 ||
                (mask != 0 && mask & (1 << config[22]) == 0))) ||
        list is! List ||
        list.length > 16) {
      throw const FormatException();
    }
    final members = <String, int>{};
    var seen = 0;
    for (final item in list) {
      if (item is! Map) throw const FormatException();
      final tag = item['id'], n = item['slot'];
      if (tag is! String ||
          !_uuid.hasMatch(tag) ||
          n is! int ||
          n < 0 ||
          n > 15 ||
          seen & (1 << n) != 0 ||
          members.containsKey(tag)) {
        throw const FormatException();
      }
      members[tag] = n;
      seen |= 1 << n;
    }
    if (mask != 0 && seen != mask) throw const FormatException();
    return TagProfile._(
      id,
      version,
      token,
      config,
      Map.unmodifiable(members),
      mask,
    );
  }

  RowData offlineContext() => {
    'ble_id': id,
    'desired_version': version,
    'mask': mask,
    'token': _hex(
      _config == null
          ? _token
          : Uint8List.fromList(
              Hmac(
                sha256,
                _token,
              ).convert('cq4-nearby-v1'.codeUnits).bytes.take(16).toList(),
            ),
    ),
    'members': [
      for (final entry in members.entries)
        {'id': entry.key, 'slot': entry.value},
    ],
  };
}

enum SeenByTag { seen, missing, checking }

class GroupReading {
  const GroupReading(
    this.source,
    this.at,
    this.members,
    this.flags, {
    this.version,
  });
  final String source;
  final DateTime at;
  final Map<String, SeenByTag> members;
  final int flags;
  final int? version;
  bool get armed => flags & 1 != 0;
  bool get sensorOk => flags & 2 != 0;
  bool get alert => flags & 4 != 0;
  bool get muted => flags & 8 != 0;
  bool get fresh => flags & 16 != 0;
}

class TagRadio {
  static const _channel = MethodChannel('vn.chongquen/nearby');

  static Future<Map<String, String>> discover(
    Iterable<String> ids, {
    bool vehicle = false,
  }) async {
    final targets = ids.toSet();
    if (targets.isEmpty) return const {};
    if (targets.any((id) => !_id.hasMatch(id))) {
      throw const FormatException();
    }
    final rows = await _channel.invokeListMethod<Object?>(
      'discover',
      // ponytail: keep the full scan for account-wide actions spanning several groups.
      targets.length > 16 ? null : targets.toList(),
    );
    final found = <String, String>{};
    final duplicates = <String>{};
    for (final row in rows ?? const []) {
      if (row is! Map ||
          row['protocol'] != 4 ||
          row['owned'] != true ||
          (vehicle
              ? row['kind'] != 'vehicle'
              : row['kind'] != null && row['kind'] != 'ordinary')) {
        continue;
      }
      final id = row['ble_id'], handle = row['handle'];
      if (id is! String ||
          !targets.contains(id) ||
          handle is! String ||
          handle.isEmpty) {
        continue;
      }
      final previous = found[id];
      if (previous != null && previous != handle) duplicates.add(id);
      found[id] = handle;
    }
    for (final id in duplicates) {
      found.remove(id);
    }
    return found;
  }

  static Future<void> vehicleWifi(
    String handle,
    Object? token,
    String ssid,
    String password,
  ) async {
    final capability = _bytes(token, 16);
    try {
      if (handle.isEmpty || capability.every((byte) => byte == 0)) {
        throw const FormatException();
      }
      final saved = await _channel.invokeMethod<bool>('vehicleWifi', {
        'handle': handle,
        'capability': capability,
        'ssid': ssid,
        'password': password,
      });
      if (saved != true) throw PlatformException(code: 'unconfirmed');
    } finally {
      capability.fillRange(0, capability.length, 0);
    }
  }

  static Future<Uint8List> _exchange(
    String handle,
    int command,
    Uint8List payload,
    int size,
  ) async {
    final bytes = await _channel.invokeMethod<Uint8List>('tagExchange', {
      'handle': handle,
      'command': command,
      'payload': payload,
    });
    if (bytes == null || bytes.length != size) throw const FormatException();
    return bytes;
  }

  static Future<String> apply(String handle, TagProfile profile) async {
    final config = profile._config;
    if (config == null) throw const FormatException();
    final payload = Uint8List(40)
      ..setRange(0, 16, profile._token)
      ..setRange(16, 40, config);
    final reply = await _exchange(handle, 0x10, payload, 68);
    if (ByteData.sublistView(reply).getUint32(0, Endian.little) !=
        profile.version) {
      throw const FormatException();
    }
    return _hex(reply);
  }

  static Future<({String ack, int version})> applyMonitor(
    String handle,
    String bleId,
    RowData profile, {
    required bool clear,
  }) async {
    final cap = _bytes(profile['token'], 16);
    final config = _bytes(profile['config'], 20);
    final version = ByteData.sublistView(config).getUint32(0, Endian.little);
    if (!_id.hasMatch(bleId) ||
        profile['ble_id'] != bleId ||
        profile['version'] is! int ||
        profile['version'] != version ||
        version == 0 ||
        cap.every((b) => b == 0) ||
        clear != config.skip(4).every((b) => b == 0)) {
      throw const FormatException();
    }
    final reply = await _exchange(
      handle,
      0x15,
      Uint8List(36)
        ..setRange(0, 16, cap)
        ..setRange(16, 36, config),
      68,
    );
    if (ByteData.sublistView(reply).getUint32(0, Endian.little) != version) {
      throw const FormatException();
    }
    return (ack: _hex(reply), version: version);
  }

  static Future<GroupReading?> read(
    String handle,
    String observer,
    TagProfile profile, {
    bool direct = false,
  }) async {
    final reply = await _exchange(handle, 0x11, profile._token, 9);
    final view = ByteData.sublistView(reply);
    final version = view.getUint32(0, Endian.little), flags = reply[8];
    if (flags & ~31 != 0) throw const FormatException();
    final at = DateTime.now();
    // Never interpret slots from a previously installed configuration.
    if (version != profile.version) {
      return direct
          ? GroupReading(observer, at, const {}, flags & 2, version: version)
          : null;
    }
    final heard = view.getUint16(4, Endian.little),
        missing = view.getUint16(6, Endian.little);
    if ((heard | missing) & ~profile.mask != 0) {
      throw const FormatException();
    }
    return GroupReading(
      observer,
      at,
      {
        for (final entry in profile.members.entries)
          if (entry.key != observer)
            entry.key: flags & 17 != 17
                ? SeenByTag.checking
                : missing & (1 << entry.value) != 0
                ? SeenByTag.missing
                : heard & (1 << entry.value) != 0
                ? SeenByTag.seen
                : SeenByTag.checking,
      },
      flags,
      version: version,
    );
  }

  static Future<void> ring(String handle, TagProfile profile) async {
    final reply = await _exchange(handle, 0x12, profile._token, 1);
    if (reply[0] != 1) throw const FormatException();
  }

  static Future<({String? report, bool overflow})> readHistory(
    String handle,
    TagProfile profile,
  ) async {
    final frame = await _exchange(handle, 0x13, profile._token, 93);
    final flags = frame[0];
    if (flags & ~3 != 0) throw const FormatException();
    final body = Uint8List.sublistView(frame, 1);
    final overflow = flags & 2 != 0;
    if (flags & 1 == 0) {
      if (body.any((byte) => byte != 0)) throw const FormatException();
      return (report: null, overflow: overflow);
    }
    final view = ByteData.sublistView(body);
    final generation = view.getUint32(4, Endian.big);
    final members = view.getUint16(24, Endian.little);
    final missing = view.getUint16(26, Endian.little);
    if (view.getUint32(0, Endian.big) != 0x43515231 ||
        generation == 0 ||
        generation > 0x7fffffff ||
        view.getUint32(8, Endian.little) == 0 ||
        view.getUint32(12, Endian.little) == 0 ||
        view.getUint32(16, Endian.little) == 0 ||
        members & (members - 1) == 0 ||
        missing & ~members != 0 ||
        missing == members) {
      throw const FormatException();
    }
    return (report: _hex(body), overflow: overflow);
  }

  static Future<void> acknowledgeHistory(
    String handle,
    TagProfile profile,
    int boot,
    int sequence,
  ) async {
    if (boot < 1 ||
        boot > 0xffffffff ||
        sequence < 1 ||
        sequence > 0xffffffff) {
      throw const FormatException();
    }
    final payload = Uint8List(24)..setRange(0, 16, profile._token);
    ByteData.sublistView(payload)
      ..setUint32(16, boot, Endian.little)
      ..setUint32(20, sequence, Endian.little);
    final reply = await _exchange(handle, 0x14, payload, 1);
    if (reply[0] != 1) throw const FormatException();
  }

  static Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } on PlatformException {
      // Native deadline closes any unfinished operation.
    } on MissingPluginException {
      // Web and non-Android platforms have no link to close.
    }
  }
}
