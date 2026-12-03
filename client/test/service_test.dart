import 'dart:convert';

import 'package:chong_quen/service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('Hồ sơ dùng tên và email Google, không dùng tên làm định danh', () {
    final session = Session.parse({
      'access_token': 'access',
      'refresh_token': 'refresh',
      'expires_in': 3600,
      'user': {
        'id': 'account-id',
        'email': 'khoi@example.com',
        'user_metadata': {'full_name': ' Minh Khôi '},
      },
    });
    expect(session.id, 'account-id');
    expect(session.email, 'khoi@example.com');
    expect(session.name, 'Minh Khôi');
  });

  test('Gỡ thẻ đăng ký bằng ID không gọi Edge nhận chủ', () async {
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        expect(r.method, 'POST');
        expect(r.url.path, '/rest/v1/rpc/cq_remove_registered_tag');
        expect(r.headers['Authorization'], 'Bearer user-session');
        expect(jsonDecode(r.body), {'p_tag_id': 'tag'});
        return http.Response('true', 200);
      }),
    );
    await api.removeTag('user-session', 'tag', protocol: null);
  });

  test('Schema cũ vẫn đọc được giao thức thẻ sau khi thử cột ID', () async {
    final reads = <(bool, bool)>[];
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        if (r.url.path != '/rest/v1/cq_tags') return http.Response('[]', 200);
        final fields = r.url.queryParameters['select']!.split(',');
        reads.add((
          fields.contains('ble_id'),
          fields.contains('registered_device_id'),
        ));
        if (fields.contains('registered_device_id')) {
          return http.Response('{"code":"42703"}', 400);
        }
        expect(fields, contains('claim_protocol'));
        return http.Response('[{"id":"tag","claim_protocol":3}]', 200);
      }),
    );
    expect((await api.load('user-session')).tags.single['claim_protocol'], 3);
    expect(reads, [(true, true), (false, true), (false, false)]);
  });

  test('Chỉnh sửa thẻ gửi một giao dịch, không tự xác nhận firmware', () async {
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        expect(r.method, 'POST');
        expect(r.url.path, '/rest/v1/rpc/cq_edit_tag');
        expect(r.headers['Authorization'], 'Bearer user-session');
        expect(jsonDecode(r.body), {
          'p_tag_id': 'tag',
          'p_name': 'Ví da',
          'p_group_id': 'group',
        });
        return http.Response('', 204);
      }),
    );
    await api.editTag('user-session', 'tag', ' Ví da ', 'group');
  });
  test('Lỗi thiếu RPC ngoại hình không lưu một phần qua RPC cũ', () async {
    final calls = <String>[];
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        calls.add(r.url.path);
        expect(r.method, 'POST');
        expect(jsonDecode(r.body), {
          'p_tag_id': 'tag',
          'p_name': 'Ví da',
          'p_group_id': 'group',
          'p_icon': 'key',
          'p_color': null,
        });
        return http.Response('{"code":"PGRST202"}', 404);
      }),
    );
    await expectLater(
      api.editTag('user-session', 'tag', ' Ví da ', 'group', (
        icon: 'key',
        color: null,
      )),
      throwsA(isA<ServiceError>().having((e) => e.code, 'code', 'PGRST202')),
    );
    expect(calls, ['/rest/v1/rpc/cq_edit_tag_appearance']);
  });

  test('Đọc được ngoại hình mà không làm mất trạng thái thẻ đã gỡ', () async {
    final reads = <String>[];
    var legacy = false;
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        if (r.url.path != '/rest/v1/cq_tags') return http.Response('[]', 200);
        final fields = r.url.queryParameters['select']!;
        reads.add(fields);
        if (legacy && fields.contains('color')) {
          return http.Response('{"code":"42703"}', 400);
        }
        expect(fields, contains('revoked_at'));
        return http.Response(
          legacy
              ? '[{"id":"tag","revoked_at":"2026-11-30T08:00:00Z"}]'
              : '[{"id":"tag","icon":"key","color":"blue","revoked_at":null}]',
          200,
        );
      }),
    );
    final current = await api.load('user-session');
    expect(
      reads.single.split(','),
      containsAll(['color', 'icon', 'revoked_at']),
    );
    expect(current.tags.single['icon'], 'key');
    legacy = true;
    reads.clear();
    final old = await api.load('user-session');
    expect(reads, hasLength(5));
    expect(reads.last.split(','), isNot(contains('color')));
    expect(old.tags.single['revoked_at'], isNotNull);
    expect(old.tags.single.containsKey('color'), isFalse);
  });

  test('Xóa nhóm chỉ gọi giao dịch chuyển thẻ; không xóa thẳng bảng', () async {
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        expect(r.method, 'POST');
        expect(r.url.path, '/rest/v1/rpc/cq_delete_group');
        expect(jsonDecode(r.body), {'p_group_id': 'group'});
        return http.Response('', 204);
      }),
    );
    await api.delete('session-test', 'group');
  });
  test('Bật chống quên chỉ gửi yêu cầu cấu hình nhóm', () async {
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_x'),
      MockClient((r) async {
        expect(r.method, 'PATCH');
        expect(r.url.path, '/rest/v1/cq_groups');
        expect(r.url.queryParameters['is_default'], 'eq.false');
        expect(jsonDecode(r.body), {'enabled': true});
        return http.Response('[{"id":"g"}]', 200);
      }),
    );
    await api.enable('session-test', 'g', true);
  });
  test('PKCE dùng đúng vector S256 của RFC 7636', () {
    expect(
      challenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
      'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
    );
    expect(secret(), isNot(secret()));
  });
  test('Không dùng HTTP, khóa bí mật hoặc URL chứa thông tin đăng nhập', () {
    for (final c in [
      Config('http://local.invalid', 'sb_publishable_x'),
      Config('https://local.invalid', 'sb_secret_x'),
      Config('https://someone@local.invalid', 'sb_publishable_x'),
    ]) {
      expect(c.valid, isFalse);
    }
  });
  test('Không chấp nhận phiên thiếu thời hạn hoặc danh tính', () {
    expect(
      () => Session.parse({
        'access_token': 'a',
        'refresh_token': 'r',
        'expires_in': 0,
        'user': {'id': 'u'},
      }),
      throwsA(isA<FormatException>()),
    );
  });
  test(
    'Dùng token người dùng cho cả ba bảng, không đưa token vào URL',
    () async {
      final paths = <String>[];
      final api = Api(
        Config('https://local.invalid', 'sb_publishable_x'),
        MockClient((r) async {
          expect(r.headers['Authorization'], 'Bearer test-session');
          expect(r.url.toString(), isNot(contains('test-session')));
          paths.add(r.url.path);
          return http.Response('[]', 200);
        }),
      );
      final data = await api.load('test-session');
      expect(data.tags, isEmpty);
      expect(
        paths,
        unorderedEquals([
          '/rest/v1/cq_groups',
          '/rest/v1/cq_tags',
          '/rest/v1/cq_observations',
        ]),
      );
    },
  );
  test(
    'Đổi tên không được coi là thành công nếu RLS không trả về hàng',
    () async {
      final api = Api(
        Config('https://local.invalid', 'sb_publishable_x'),
        MockClient((r) async {
          expect(r.method, 'PATCH');
          expect(jsonDecode(r.body)['name'], 'Cuối tuần');
          return http.Response('[]', 200);
        }),
      );
      await expectLater(
        api.rename('test-session', 'id', 'Cuối tuần'),
        throwsA(isA<ServiceError>()),
      );
    },
  );
}
