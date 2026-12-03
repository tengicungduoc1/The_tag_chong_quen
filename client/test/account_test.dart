import 'dart:convert';

import 'package:chong_quen/account.dart';
import 'package:chong_quen/service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'Đăng xuất làm mới token hết hạn trước khi thu hồi và vẫn xóa phiên',
    () async {
      String? saved = 'old';
      final auth = Account(
        Api(
          const Config('https://local.invalid', 'sb_publishable_x'),
          MockClient((r) async {
            if (r.url.path.endsWith('/token')) {
              return http.Response(
                jsonEncode({
                  'access_token': 'fresh',
                  'refresh_token': 'rotated',
                  'user': {'id': 'uid'},
                  'expires_in': 3600,
                }),
                200,
              );
            }
            expect(r.url.path, '/auth/v1/logout');
            expect(r.headers['Authorization'], 'Bearer fresh');
            expect(r.url.queryParameters, {'scope': 'local'});
            return http.Response('', 204);
          }),
        ),
        read: () async => saved,
        write: (s) async {
          saved = s;
        },
      );
      await auth.accept(
        Session('expired', 'old', DateTime.utc(2000), 'uid', ''),
      );
      await auth.signOut();
      expect(auth.session, isNull);
      expect(saved, isNull);
    },
  );
  test('Khôi phục bằng refresh token, chỉ ghi token đã xoay và không tin dữ liệu cục bộ', () async {
    String? saved = 'old';
    final requests = <String>[];
    final api = Api(
      const Config('https://local.invalid', 'sb_publishable_test'),
      MockClient((req) async {
        requests.add(req.url.path);
        expect(req.url.queryParameters['grant_type'], 'refresh_token');
        expect(jsonDecode(req.body)['refresh_token'], 'old');
        return http.Response(
          jsonEncode({
            'access_token': 'test-access',
            'refresh_token': 'rotated',
            'expires_in': 300,
            'user': {'id': 'account'},
          }),
          200,
        );
      }),
    );
    final auth = Account(
      api,
      read: () async => saved,
      write: (v) async {
        saved = v;
      },
    );
    await auth.restore();
    expect(auth.session?.id, 'account');
    expect(saved, 'rotated');
    expect(await auth.token(), 'test-access');
    expect(requests.length, 1);
  });
  test(
    'Phiên bị thu hồi xóa dữ liệu cục bộ, mạng lỗi vẫn giữ khả năng thử lại',
    () async {
      for (final status in [400, 503]) {
        String? saved = 'old';
        final auth = Account(
          Api(
            const Config('https://local.invalid', 'sb_publishable_test'),
            MockClient(
              (_) async => http.Response(
                '{"error_code":"refresh_token_not_found"}',
                status,
              ),
            ),
          ),
          read: () async => saved,
          write: (v) async {
            saved = v;
          },
        );
        if (status == 400) {
          await auth.restore();
          expect(saved, isNull);
        } else {
          await expectLater(auth.restore(), throwsA(isA<ServiceError>()));
          expect(saved, 'old');
        }
        expect(auth.session, isNull);
      }
    },
  );
}
