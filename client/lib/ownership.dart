import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:http/http.dart' show ClientException;

import 'account.dart';
import 'service.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// CQ4 supplies its scan identifier to bind discovery to GATT; omit it for CQ3.
Future<String> linkTag3({
  required Account account,
  required bool Function() active,
  required Future<Uint8List?> Function(int, [Uint8List?]) exchange,
  required void Function(int) stage,
  String? advertisedBleId,
  bool vehicle = false,
}) async {
  final cq4 = advertisedBleId != null;
  if (vehicle && !cq4) throw const FormatException();
  final family = vehicle ? 'cqv' : 'cq3';
  final proofSize = cq4 ? 168 : 152;
  final session = account.session;
  final authGeneration = account.generation;
  void check() {
    if (session == null ||
        !active() ||
        account.generation != authGeneration ||
        account.session?.id != session.id) {
      throw const ServiceError(401);
    }
  }

  Future<T> guarded<T>(Future<T> Function() run) async {
    check();
    final value = await run();
    check();
    return value;
  }

  final hint = await guarded(() => exchange(0));
  if (hint == null || hint.length != 69 || hint[0] != 4) {
    throw const FormatException();
  }
  final key = hint.sublist(0, 65);
  final publicKey = _hex(key);
  final device = sha256.convert(key);
  final generationBytes = hint.sublist(65);
  final generation = ByteData.sublistView(generationBytes).getUint32(0);
  if (generation == 0 || generation > 0x7fffffff) throw const FormatException();
  if (cq4) {
    // Same derivation as the server. A scan result identifies a candidate, not
    // the key or reset generation finally read on the selected GATT link.
    final digest = sha256.convert([...device.bytes, ...generationBytes]);
    if (advertisedBleId !=
        'CQ-${_hex(digest.bytes.take(8).toList()).toUpperCase()}') {
      throw const FormatException();
    }
  }
  var token = await guarded(account.token);
  var refreshed = session!.needsRefresh;
  Future<RowData> call(String op, RowData body) async {
    try {
      return await guarded(() => account.api.ownership(token, op, body));
    } on ServiceError catch (e) {
      if (e.status != 401 || refreshed) rethrow;
      refreshed = true;
      token = await guarded(() => account.token(force: true));
      return guarded(() => account.api.ownership(token, op, body));
    }
  }

  final begin = await call('${family}_begin', {
    'public_key': publicKey,
    'generation': generation,
  });
  final payload = _decode(begin['challenge'], 88);
  final prefix =
      '43513301$device${_hex(generationBytes)}${session.id.replaceAll('-', '')}';
  if (begin['step'] != 'challenge' || !_hex(payload).startsWith(prefix)) {
    throw const FormatException();
  }
  stage(1);
  final proof = await guarded(() => exchange(1, payload));
  if (proof == null ||
      proof.length != proofSize ||
      !listEquals(payload, proof.sublist(0, 88)) ||
      (cq4 && proof.sublist(152).every((b) => b == 0))) {
    throw const FormatException();
  }
  stage(3);
  final fields = {'public_key': publicKey, 'proof': _hex(proof)};
  RowData linked;
  try {
    linked = await call('${family}_finish', fields);
  } on TimeoutException {
    linked = await call('${family}_finish', fields);
  } on ClientException {
    linked = await call('${family}_finish', fields);
  }
  final id = linked['tag_id'];
  if (linked['step'] != 'linked' ||
      id is! String ||
      id.length != 36 ||
      !RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$').hasMatch(id)) {
    throw const FormatException();
  }
  return id;
}

Uint8List _decode(Object? hex, [int bytes = 165]) {
  if (hex is! String ||
      hex.length != bytes * 2 ||
      !RegExp(r'^[0-9a-f]+$').hasMatch(hex)) {
    throw const FormatException();
  }
  return Uint8List.fromList([
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
}

// Transport checks only. The server and firmware verify signatures and durable writes.
Future<bool> linkTag({
  required Account account,
  required bool resume,
  required bool Function() active,
  required Future<Uint8List?> Function(int command, [Uint8List? envelope])
  exchange,
  required void Function(int stage) stage,
}) async {
  final owner = account.session?.id;
  final generation = account.generation;
  void check() {
    if (!active() ||
        owner == null ||
        owner != account.session?.id ||
        generation != account.generation) {
      throw const ServiceError(401);
    }
  }

  // Evaluate the closure after the guard, not before it.
  Future<T> step<T>(Future<T> Function() run) async {
    check();
    final result = await run();
    check();
    return result;
  }

  check();
  final session = account.session!;
  var refreshed = session.needsRefresh;
  var token = refreshed
      ? await step(() => account.token(force: true))
      : session.access;
  final hint = await step(() => exchange(0));
  if (hint == null || hint.length != 37 || hint[36] > 2) {
    throw const FormatException();
  }
  final device = hint.sublist(0, 32);
  final reset = ByteData.sublistView(hint).getUint32(32);
  if (reset == 0 || reset > 0x7fffffff) throw const FormatException();

  Future<RowData> request(String op, RowData fields) async {
    try {
      return await step(() => account.api.ownership(token, op, fields));
    } on ServiceError catch (e) {
      check();
      if (e.status != 401 || refreshed) rethrow;
      refreshed = true;
      token = await step(() => account.token(force: true));
      return step(() => account.api.ownership(token, op, fields));
    }
  }

  var result = await step(
    () => request('begin', {'device': _hex(device), 'generation': reset}),
  );
  final first = switch (result['step']) {
    'challenge' => 1,
    'ticket' => 3,
    'commit' => 5,
    _ => throw const FormatException(),
  };
  if (resume && first == 1) return false;
  Uint8List? binding;
  for (var kind = first; kind <= 5; kind += 2) {
    final envelope = _decode(result['envelope']);
    final payload = envelope.sublist(1, 101);
    if (envelope[0] != kind ||
        !listEquals(device, envelope.sublist(1, 33)) ||
        ByteData.sublistView(envelope).getUint32(33) != reset ||
        (binding != null && !listEquals(binding, payload))) {
      throw const FormatException();
    }
    binding = payload;
    stage(kind);
    final reply = await step(() => exchange(kind, envelope));
    if (reply == null ||
        reply.length != 165 ||
        reply[0] != kind + 1 ||
        !listEquals(binding, reply.sublist(1, 101))) {
      throw const FormatException();
    }
    if (kind == 1) stage(3);
    final (op, next) = switch (kind) {
      1 => ('proof', 'ticket'),
      3 => ('finish', 'commit'),
      _ => ('ack', 'linked'),
    };
    result = await step(() => request(op, {'envelope': _hex(reply)}));
    if (result['step'] != next ||
        (kind == 5 && result.containsKey('envelope'))) {
      throw const FormatException();
    }
  }
  return true;
}
