import 'dart:async';

import 'package:chong_quen/history_queue.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const ownerA = '11111111-1111-4111-8111-111111111111';
const ownerB = '22222222-2222-4222-8222-222222222222';
const observer = '33333333-3333-4333-8333-33333333333a';
const observer2 = '44444444-4444-4444-8444-444444444444';
const origin = 'https://example.test';

String frame({
  String boot = '01000000',
  String seq = '02000000',
  String signature = 'aa',
}) => '4351523101020304$boot${seq}403020108877665531840084${signature * 64}';

HistoryReport report({String tagId = observer, String? bytes}) =>
    HistoryReport(tagId: tagId, report: bytes ?? frame());

class FakeStorage {
  final rows = <String, Map<String, HistoryReport>>{};
  final calls = <(String, Map<String, Object?>)>[];
  bool failWrite = false;
  int capacity = 3;

  Future<Object?> invoke(String method, Map<String, Object?> args) async {
    calls.add((method, Map.of(args)));
    final scope = args['scope'] as String;
    final rowsForScope = rows.putIfAbsent(scope, () => {});
    if (method == 'list') {
      return [
        for (final row in rowsForScope.values)
          {'tagId': row.tagId, 'report': row.report},
      ];
    }
    if (failWrite) throw PlatformException(code: 'storage');
    final row = HistoryReport(
      tagId: args['tagId'] as String,
      report: args['report'] as String,
    );
    final key = '${row.tagId}:${row.report.substring(16, 32)}';
    final old = rowsForScope[key];
    if (method == 'put') {
      if (old != null && old.report != row.report) {
        throw PlatformException(code: 'conflict');
      }
      if (old == null && rowsForScope.length == capacity) {
        throw PlatformException(code: 'full');
      }
      rowsForScope[key] = row;
      return true;
    }
    if (method == 'remove') {
      if (old?.report != row.report) return false;
      rowsForScope.remove(key);
      return true;
    }
    throw StateError(method);
  }
}

HistoryQueue queue(
  FakeStorage storage, {
  String account = ownerA,
  String backend = origin,
}) => HistoryQueue(
  backendOrigin: backend,
  accountId: account,
  isCurrent: () => true,
  storage: storage.invoke,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'waits for durable put before device ACK; sends raw boot and sequence',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      var acked = false;
      final q = HistoryQueue(
        backendOrigin: origin,
        accountId: ownerA,
        isCurrent: () => true,
        storage: (method, args) async {
          expect(method, 'put');
          started.complete();
          await release.future;
          return true;
        },
      );
      final op = q.storeAndAcknowledge(report(), (id) async {
        expect(id, orderedEquals([1, 0, 0, 0, 2, 0, 0, 0]));
        acked = true;
      });
      await started.future;
      expect(acked, isFalse);
      release.complete();
      await op;
      expect(acked, isTrue);
    },
  );

  test('write failure or false result never ACKs; retry persists', () async {
    final storage = FakeStorage()..failWrite = true;
    final q = queue(storage);
    var acks = 0;
    Future<void> ack(Uint8List _) async {
      acks++;
    }

    await expectLater(
      q.storeAndAcknowledge(report(), ack),
      throwsA(isA<PlatformException>()),
    );
    expect(acks, 0);
    expect(await q.pending(), isEmpty);
    storage.failWrite = false;
    await q.storeAndAcknowledge(report(), ack);
    expect(acks, 1);
    expect((await q.pending()).single.report, frame());
    final bad = HistoryQueue(
      backendOrigin: origin,
      accountId: ownerA,
      isCurrent: () => true,
      storage: (_, _) async => false,
    );
    await expectLater(bad.storeAndAcknowledge(report(), ack), throwsStateError);
    expect(acks, 1);
  });

  test('restart retains owner queue; same account and origin resume; others isolated', () async {
    final storage = FakeStorage();
    await queue(
      storage,
      backend: 'https://EXAMPLE.test:443/',
    ).storeAndAcknowledge(report(), (_) async {});
    expect((await queue(storage).pending()).single.report, frame());
    expect(await queue(storage, account: ownerB).pending(), isEmpty);
    expect(
      await queue(storage, backend: 'https://example.test:444').pending(),
      isEmpty,
    );
    expect(
      await queue(storage, backend: 'http://example.test').pending(),
      isEmpty,
    );
    expect((await queue(storage).pending()).single.tagId, observer);
    for (final (_, args) in storage.calls) {
      final scope = args['scope'];
      expect(scope, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(scope, isNot(contains(ownerA)));
      expect(scope, isNot(contains(origin)));
    }
  });

  test('duplicate is idempotent; same observer and cursor with changed bytes is refused', () async {
    final storage = FakeStorage();
    final q = queue(storage);
    var acks = 0;
    Future<void> ack(Uint8List _) async {
      acks++;
    }

    await q.storeAndAcknowledge(report(), ack);
    await q.storeAndAcknowledge(report(), ack);
    await expectLater(
      q.storeAndAcknowledge(report(bytes: frame(signature: 'ab')), ack),
      throwsA(isA<PlatformException>()),
    );
    expect(acks, 2);
    expect((await q.pending()).map((r) => r.report), [frame()]);
    await q.storeAndAcknowledge(report(tagId: observer2), ack);
    expect((await q.pending()).length, 2);
  });

  test(
    'full queue refuses without eviction or ACK; duplicate still allowed',
    () async {
      final storage = FakeStorage()..capacity = 1;
      final q = queue(storage);
      var acks = 0;
      Future<void> ack(Uint8List _) async {
        acks++;
      }

      await q.storeAndAcknowledge(report(), ack);
      await expectLater(
        q.storeAndAcknowledge(report(bytes: frame(seq: '03000000')), ack),
        throwsA(isA<PlatformException>()),
      );
      await q.storeAndAcknowledge(report(), ack);
      expect(acks, 2);
      expect((await q.pending()).single.report, frame());
    },
  );

  test('remove only exact uploaded report; failed removal is retriable after restart', () async {
    final storage = FakeStorage();
    final q = queue(storage);
    await q.storeAndAcknowledge(report(), (_) async {});
    expect(
      await q.removeUploaded(report(bytes: frame(signature: 'ab'))),
      isFalse,
    );
    storage.failWrite = true;
    await expectLater(
      q.removeUploaded(report()),
      throwsA(isA<PlatformException>()),
    );
    storage.failWrite = false;
    final restarted = queue(storage);
    expect((await restarted.pending()).single.report, frame());
    expect(await restarted.removeUploaded(report()), isTrue);
    expect(await queue(storage).pending(), isEmpty);
    expect(await restarted.removeUploaded(report()), isFalse);
  });

  test(
    'reject malformed report, UUID, boot, sequence, and origin before storage',
    () async {
      for (final invalid in [
        frame().toUpperCase(),
        frame().substring(2),
        '00515231${frame().substring(8)}',
        frame(boot: '00000000'),
        frame(seq: '00000000'),
      ]) {
        expect(() => report(bytes: invalid), throwsFormatException);
      }
      for (final invalid in [
        '',
        observer.toUpperCase(),
        'x$observer',
        '${observer}x',
      ]) {
        expect(() => report(tagId: invalid), throwsFormatException);
        expect(
          () => HistoryQueue(
            backendOrigin: origin,
            accountId: invalid,
            isCurrent: () => true,
          ),
          throwsFormatException,
        );
      }
      for (final invalid in [
        '',
        'file:///tmp',
        'https://user@example.test',
        'https://example.test/a',
        'https://example.test/?q=1',
        'https://example.test/#x',
      ]) {
        expect(
          () => HistoryQueue(
            backendOrigin: invalid,
            accountId: ownerA,
            isCurrent: () => true,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'validates every returned row; refuses injected extra storage metadata',
    () async {
      final q = HistoryQueue(
        backendOrigin: origin,
        accountId: ownerA,
        isCurrent: () => true,
        storage: (_, _) async => [
          {'tagId': observer, 'report': frame(), 'token': 'not allowed'},
        ],
      );
      await expectLater(q.pending(), throwsFormatException);
    },
  );

  test('default MethodChannel passes only scope and signed evidence', () async {
    const channel = MethodChannel('vn.chongquen/history_queue');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'put');
      expect((call.arguments as Map).keys.toSet(), {
        'scope',
        'tagId',
        'report',
      });
      expect(call.arguments['scope'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(call.arguments['tagId'], observer);
      expect(call.arguments['report'], frame());
      return true;
    });
    await HistoryQueue(
      backendOrigin: origin,
      accountId: ownerA,
      isCurrent: () => true,
    ).storeAndAcknowledge(report(), (_) async {});
  });

  test('session switch blocks old owner results and device ACK', () async {
    var current = true;
    final started = Completer<void>();
    final release = Completer<void>();
    var acked = false;
    final q = HistoryQueue(
      backendOrigin: origin,
      accountId: ownerA,
      isCurrent: () => current,
      storage: (method, args) async {
        started.complete();
        await release.future;
        return method == 'put'
            ? true
            : [
                {'tagId': observer, 'report': frame()},
              ];
      },
    );
    final op = q.storeAndAcknowledge(report(), (_) async {
      acked = true;
    });
    await started.future;
    current = false;
    release.complete();
    await expectLater(op, throwsStateError);
    expect(acked, isFalse);
    await expectLater(q.pending(), throwsStateError);

    current = true;
    final listed = Completer<void>();
    final allowList = Completer<void>();
    final listQueue = HistoryQueue(
      backendOrigin: origin,
      accountId: ownerA,
      isCurrent: () => current,
      storage: (_, _) async {
        listed.complete();
        await allowList.future;
        return [
          {'tagId': observer, 'report': frame()},
        ];
      },
    );
    final pending = listQueue.pending();
    await listed.future;
    current = false;
    allowList.complete();
    await expectLater(pending, throwsStateError);
  });
}
