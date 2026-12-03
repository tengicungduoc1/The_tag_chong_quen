import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'service.dart';
import 'tag_radio.dart';

const _lifetime = Duration(hours: 12);
const _maxStored = 1024 * 1024;
final _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
typedef LocalTagGrant = ({TagProfile profile, DateTime at});
typedef OfflineInventory = ({
  String owner,
  String name,
  String email,
  DateTime at,
  Inventory data,
  DateTime? observationsAt,
  List<RowData> history,
  DateTime? historyAt,
  Map<String, LocalTagGrant> grants,
});

String _binding(String refresh) =>
    sha256.convert(utf8.encode(refresh)).toString();
bool offlineGrantFresh(DateTime at, DateTime now) =>
    !now.isBefore(at) && now.difference(at) < _lifetime;

class OfflineInventoryStore {
  OfflineInventoryStore({required this.read, required this.write});

  final Future<String?> Function() read;
  final Future<void> Function(String?) write;
  Future<void> _pending = Future.value();

  Future<void> _replace(String? value) {
    final op = _pending.then((_) => write(value));
    _pending = op.then<void>((_) {}, onError: (Object _) {});
    return op;
  }

  Future<void> clear() => _replace(null);

  Future<void> save(
    Session session,
    Inventory data,
    Map<String, LocalTagGrant> grants,
    DateTime now, {
    DateTime? snapshotAt,
    DateTime? observationsAt,
    List<RowData> history = const [],
    DateTime? historyAt,
  }) async {
    if (session.refresh.isEmpty || !_uuid.hasMatch(session.id)) {
      throw const FormatException();
    }
    final saved = jsonEncode({
      'owner': session.id,
      'name': session.name,
      'email': session.email,
      'binding': _binding(session.refresh),
      'at': (snapshotAt ?? now).toUtc().toIso8601String(),
      'groups': data.groups,
      'tags': data.tags.where(isOrdinary).toList(),
      'observations_at': observationsAt?.toUtc().toIso8601String(),
      'observations': data.observations,
      'history_at': historyAt?.toUtc().toIso8601String(),
      'history': history,
      'grants': {
        for (final row in data.tags)
          if (grants[row['id']] case final grant?
              when _matches(row, grant.profile) &&
                  offlineGrantFresh(grant.at, now))
            row['id'] as String: {
              'at': grant.at.toUtc().toIso8601String(),
              'profile': grant.profile.offlineContext(),
            },
      },
    });
    if (saved.length > _maxStored) {
      await clear();
      throw const FormatException();
    }
    await _replace(saved);
  }

  Future<OfflineInventory?> load(String? refresh, DateTime now) async {
    if (refresh == null || refresh.isEmpty) return null;
    await _pending;
    final text = await read();
    if (text == null || text.length > _maxStored) return null;
    try {
      final row = jsonDecode(text);
      if (row is! RowData || row['binding'] != _binding(refresh)) return null;
      final owner = row['owner'], email = row['email'], name = row['name'];
      final at = _time(row['at']);
      if (owner is! String ||
          !_uuid.hasMatch(owner) ||
          email is! String ||
          name is! String ||
          at == null ||
          !offlineGrantFresh(at, now)) {
        return null;
      }
      DateTime? freshTime(String key, {DateTime? legacy}) {
        final time = row.containsKey(key) ? _time(row[key]) : legacy;
        return time != null && offlineGrantFresh(time, now) ? time : null;
      }

      // Before separate clocks, a full inventory refresh included observations.
      final observationsAt = freshTime('observations_at', legacy: at);
      final historyAt = freshTime('history_at');
      final data = (
        groups: _rows(row['groups']),
        tags: _rows(row['tags']).where(isOrdinary).toList(),
        observations: observationsAt == null
            ? const <RowData>[]
            : _rows(row['observations']),
      );
      final savedGrants = row['grants'];
      if (savedGrants is! RowData) return null;
      final grants = <String, LocalTagGrant>{};
      for (final tag in data.tags) {
        final id = tag['id'];
        final value = savedGrants[id];
        if (id is! String ||
            value is! RowData ||
            value['profile'] is! RowData) {
          continue;
        }
        final obtained = _time(value['at']);
        if (obtained == null || !offlineGrantFresh(obtained, now)) continue;
        final profile = TagProfile.parse(
          value['profile'] as RowData,
          offline: true,
        );
        if (_matches(tag, profile)) {
          grants[id] = (profile: profile, at: obtained);
        }
      }
      return (
        owner: owner,
        email: email,
        name: name,
        at: at,
        data: data,
        observationsAt: observationsAt,
        history: historyAt == null ? const <RowData>[] : _rows(row['history']),
        historyAt: historyAt,
        grants: grants,
      );
    } on FormatException {
      return null;
    }
  }

  static bool _matches(RowData row, TagProfile profile) =>
      isOrdinary(row) &&
      row['revoked_at'] == null &&
      row['ble_id'] == profile.id &&
      row['desired_version'] == profile.version;

  static DateTime? _time(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  static List<RowData> _rows(Object? list) {
    if (list is! List || list.any((value) => value is! RowData)) {
      throw const FormatException();
    }
    return list.cast<RowData>();
  }
}
