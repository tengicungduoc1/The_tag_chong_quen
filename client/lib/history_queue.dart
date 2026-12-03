import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

final _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
final _hex = RegExp(r'^[0-9a-f]{184}$');
const _channel = MethodChannel('vn.chongquen/history_queue');

typedef HistoryStorage = Future<Object?> Function(
  String method,
  Map<String, Object?> arguments,
);
typedef HistoryAcknowledge = Future<void> Function(Uint8List cursor);

bool _validUuid(String value) => value.length == 36 && _uuid.hasMatch(value);

/// Signed 92-byte CQR1 report. Signature verification belongs to the server.
class HistoryReport {
  factory HistoryReport({required String tagId, required String report}) {
    if (!_validUuid(tagId) ||
        report.length != 184 ||
        !_hex.hasMatch(report) ||
        !report.startsWith('43515231') ||
        report.substring(16, 24) == '00000000' ||
        report.substring(24, 32) == '00000000') {
      throw const FormatException('Invalid CQR1 history report');
    }
    return HistoryReport._(tagId, report);
  }

  const HistoryReport._(this.tagId, this.report);
  final String tagId;
  final String report;

  /// Exact 8-byte boot LE || sequence LE expected by the device.
  Uint8List get cursor => Uint8List.fromList([
    for (var i = 16; i < 32; i += 2)
      int.parse(report.substring(i, i + 2), radix: 16),
  ]);
}

/// Bind to a session generation. Invalidate [isCurrent] on logout/origin change,
/// including while an asynchronous operation is in flight.
class HistoryQueue {
  HistoryQueue({
    required String backendOrigin,
    required String accountId,
    required this._isCurrent,
    HistoryStorage? storage,
  }) : _scope = _ownerScope(backendOrigin, accountId),
       _storage = storage ?? _invoke;

  final String _scope;
  final bool Function() _isCurrent;
  final HistoryStorage _storage;

  void _checkCurrent() {
    if (!_isCurrent()) throw StateError('History owner is no longer current');
  }

  static Future<Object?> _invoke(
    String method,
    Map<String, Object?> arguments,
  ) => _channel.invokeMethod<Object?>(method, arguments);

  static String _ownerScope(String origin, String accountId) {
    final uri = Uri.tryParse(origin);
    if (!_validUuid(accountId) ||
        origin != origin.trim() ||
        uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw const FormatException('Invalid backend origin or account');
    }
    return sha256
        .convert(
          utf8.encode(jsonEncode(['cq.history.v1', uri.origin, accountId])),
        )
        .toString();
  }

  Map<String, Object?> _arguments(HistoryReport row) => {
    'scope': _scope,
    'tagId': row.tagId,
    'report': row.report,
  };

  /// Never acknowledge a device until native durable storage confirms success.
  /// On ACK failure the stored report remains available for retry/upload.
  Future<void> storeAndAcknowledge(
    HistoryReport row,
    HistoryAcknowledge acknowledge,
  ) async {
    _checkCurrent();
    if (await _storage('put', _arguments(row)) != true) {
      throw StateError('History was not durably stored');
    }
    _checkCurrent();
    await acknowledge(row.cursor);
  }

  Future<List<HistoryReport>> pending() async {
    _checkCurrent();
    final value = await _storage('list', {'scope': _scope});
    _checkCurrent();
    if (value is! List) throw const FormatException('Invalid history storage');
    final result = <HistoryReport>[];
    final keys = <String>{};
    for (final row in value) {
      if (row is! Map ||
          row.length != 2 ||
          row['tagId'] is! String ||
          row['report'] is! String) {
        throw const FormatException('Invalid history storage');
      }
      final report = HistoryReport(tagId: row['tagId'], report: row['report']);
      if (!keys.add('${report.tagId}:${report.report.substring(16, 32)}')) {
        throw const FormatException('Duplicate history storage key');
      }
      result.add(report);
    }
    return List.unmodifiable(result);
  }

  /// Call only after the server confirms upload of these exact signed bytes.
  Future<bool> removeUploaded(HistoryReport row) async {
    _checkCurrent();
    final value = await _storage('remove', _arguments(row));
    _checkCurrent();
    if (value is! bool) throw StateError('History removal was not confirmed');
    return value;
  }
}
