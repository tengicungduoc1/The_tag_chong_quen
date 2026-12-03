import 'package:chong_quen/tag_radio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vn.chongquen/nearby');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Kho trên 16 thẻ vẫn quét được và lọc đúng thẻ cần tìm', () async {
    const known = 'CQ-1234567890ABCDEF', stranger = 'CQ-FFFFFFFFFFFFFFFF';
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'discover');
      expect(call.arguments, isNull);
      return [
        {'ble_id': known, 'handle': 'chosen', 'owned': true, 'protocol': 4},
        {'ble_id': stranger, 'handle': 'other', 'owned': true, 'protocol': 4},
      ];
    });
    expect(
      await TagRadio.discover([
        known,
        for (var i = 0; i < 16; i++)
          'CQ-${i.toRadixString(16).toUpperCase().padLeft(16, '0')}',
      ]),
      {known: 'chosen'},
    );
  });

  test('Lịch sử phân biệt tràn bộ nhớ với bản ghi và ACK đúng boot/seq', () async {
    final profile = TagProfile.parse({
      'ble_id': 'CQ-1234567890ABCDEF',
      'token': '11111111111111111111111111111111',
      'config': '020000000000000000000000000000000000000000000001',
      'desired_version': 2,
      'members': [],
    });
    final out = Uint8List(93)..[0] = 2;
    var ack = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'tagExchange');
      expect(call.arguments['handle'], 'h');
      final payload = call.arguments['payload'] as Uint8List;
      expect(payload.take(16), List.filled(16, 0x11));
      if (call.arguments['command'] == 0x13) {
        expect(payload.length, 16);
        return out;
      }
      expect(call.arguments['command'], 0x14);
      expect(payload.skip(16), [
        0x78,
        0x56,
        0x34,
        0x12,
        0x00,
        0x01,
        0x00,
        0x00,
      ]);
      return Uint8List.fromList([++ack == 1 ? 0 : 1]);
    });
    expect(await TagRadio.readHistory('h', profile), (
      report: null,
      overflow: true,
    ));
    out[0] = 3;
    await expectLater(
      TagRadio.readHistory('h', profile),
      throwsFormatException,
    );
    out.setRange(1, 5, 'CQR1'.codeUnits);
    out[8] = 1; // Generation, big endian.
    out[9] = 1; // Boot, little endian.
    out[13] = 1; // Sequence, little endian.
    out[17] = 1;
    out[25] = 3; // Two configured member slots.
    out[27] = 2;
    expect(await TagRadio.readHistory('h', profile), (
      report:
          '43515231000000010100000001000000010000000000000003000200${'00' * 64}',
      overflow: true,
    ));
    await expectLater(
      TagRadio.acknowledgeHistory('h', profile, 0x12345678, 256),
      throwsFormatException,
    );
    await TagRadio.acknowledgeHistory('h', profile, 0x12345678, 256);
    expect(ack, 2);
  });

  test('Đọc đúng thẻ khi cấu hình cũ, không diễn giải slot nhóm cũ', () async {
    final profile = TagProfile.parse({
      'ble_id': 'CQ-1234567890ABCDEF',
      'token': '11111111111111111111111111111111',
      'config': '020000000000000000000000000000000000000000000001',
      'desired_version': 2,
      'members': [],
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'tagExchange');
      expect(call.arguments['handle'], 'selected');
      expect(call.arguments['command'], 0x11);
      return Uint8List.fromList([1, 0, 0, 0, 4, 0, 8, 0, 31]);
    });
    expect(await TagRadio.read('selected', 'tag', profile), isNull);
    final reading = (await TagRadio.read(
      'selected',
      'tag',
      profile,
      direct: true,
    ))!;
    expect(reading.source, 'tag');
    expect(reading.version, 1);
    expect(reading.sensorOk, isTrue);
    expect(reading.members, isEmpty);
    expect(
      reading.armed || reading.alert || reading.muted || reading.fresh,
      isFalse,
    );
  });

  test('Không gửi biên nhận sai phiên bản lên server', () async {
    final profile = TagProfile.parse({
      'ble_id': 'CQ-1234567890ABCDEF',
      'token': '11111111111111111111111111111111',
      'config': '020000000000000000000000000000000000000000000001',
      'desired_version': 2,
      'members': [],
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'tagExchange');
      expect(call.arguments['handle'], 'h');
      expect(call.arguments['command'], 16);
      final packet = call.arguments['payload'] as Uint8List;
      expect(packet.length, 40);
      expect(packet[0], 0x11);
      expect(packet[16], 2);
      return Uint8List(68)..[0] = 1;
    });
    await expectLater(TagRadio.apply('h', profile), throwsFormatException);
  });

  test('BLE trùng ID không chọn nhầm một thẻ để gửi quyền', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'discover');
      return [
        {
          'handle': '1',
          'ble_id': 'CQ-1234567890ABCDEF',
          'owned': true,
          'protocol': 4,
        },
        {
          'handle': '2',
          'ble_id': 'CQ-1234567890ABCDEF',
          'owned': true,
          'protocol': 4,
        },
        {
          'handle': '3',
          'ble_id': 'CQ-FEDCBA0987654321',
          'owned': true,
          'protocol': 4,
        },
        {
          'handle': '4',
          'ble_id': 'CQ-AABBCCDDEEFF1122',
          'owned': false,
          'protocol': 4,
        },
      ];
    });
    expect(
      await TagRadio.discover(['CQ-1234567890ABCDEF', 'CQ-FEDCBA0987654321']),
      {'CQ-FEDCBA0987654321': '3'},
    );
  });
}
