import 'package:flutter/foundation.dart';

import 'service.dart';

class Account extends ChangeNotifier {
  Account(this.api, {required this.read, required this.write});
  final Api api;
  final Future<String?> Function() read;
  final Future<void> Function(String?) write;
  Session? _session;
  Session? get session => _session;
  Future<Session?>? _pending;
  Future<void> _writes = Future.value();
  int _generation = 0;
  int get generation => _generation;

  Future<void> _save(String? value) {
    final next = _writes.then((_) => write(value));
    _writes = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  void _invalidate() {
    _generation++;
    _session = null;
    _pending = null;
    notifyListeners();
  }

  Future<void> accept(Session s) async {
    _invalidate();
    await _storeSession(s, _generation);
  }

  Future<void> _storeSession(Session s, int generation) async {
    await _save(s.refresh);
    if (generation != _generation) return;
    final wasSignedOut = _session == null;
    _session = s;
    if (wasSignedOut) notifyListeners();
  }

  Future<void> restore() async {
    final generation = _generation;
    final refresh = await read();
    if (generation == _generation && refresh != null) await _rotate(refresh);
  }

  Future<Session?> _rotate(String refresh) {
    if (_pending case final pending?) return pending;
    final generation = _generation;
    return _pending = _exchange(refresh, generation).whenComplete(() {
      if (generation == _generation) _pending = null;
    });
  }

  Future<Session?> _exchange(String refresh, int generation) async {
    final owner = _session?.id;
    try {
      final value = await api.exchange('refresh_token', {
        'refresh_token': refresh,
      });
      if (owner != null && owner != value.id) throw const ServiceError(401);
      if (generation == _generation) await _storeSession(value, generation);
      return value;
    } on ServiceError catch (e) {
      if (!e.invalidRefresh) rethrow;
      if (generation == _generation) {
        _invalidate();
        await _save(null);
      }
      return null;
    }
  }

  Future<String> token({bool force = false}) async {
    final generation = _generation;
    var s = _session;
    if (s == null) throw const ServiceError(401);
    if (s.needsRefresh || force) s = await _rotate(s.refresh);
    if (s == null || generation != _generation) throw const ServiceError(401);
    return s.access;
  }

  Future<void> signOut() async {
    var s = _session;
    final pending = _pending;
    _invalidate();
    await _save(null);
    final rotated = await pending;
    if (s == null) return;
    if (rotated != null) s = rotated;
    if (s.needsRefresh) {
      final owner = s.id;
      s = await api.exchange('refresh_token', {'refresh_token': s.refresh});
      if (s.id != owner) throw const ServiceError(401);
    }
    await api.logout(s.access);
  }
}
