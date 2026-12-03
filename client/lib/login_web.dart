import 'dart:convert';

import 'package:web/web.dart' as web;

import 'service.dart';

bool get supportsLogin => web.window.isSecureContext;
Future<String?> readOffline(Config c) async => null;
Future<void> saveOffline(Config c, String? value) async {}
String _key(Config c, String type) => 'cq.$type.${Uri.parse(c.url).host}';
Future<String?> readRefresh(Config c) async =>
    web.window.sessionStorage.getItem(_key(c, 'refresh'));
Future<void> saveRefresh(Config c, String? token) async {
  final key = _key(c, 'refresh');
  if (token == null) {
    web.window.sessionStorage.removeItem(key);
  } else {
    web.window.sessionStorage.setItem(key, token);
  }
}

Uri get _here => Uri.parse(web.window.location.href);
Uri get _returnUrl => Uri.parse('${_here.origin}${_here.path}');
Future<Session?> login(Api a) async {
  if (!supportsLogin) throw const ServiceError(0);
  final verifier = secret(), redirect = _returnUrl.toString();
  web.window.sessionStorage.setItem(
    _key(a.config, 'pkce'),
    jsonEncode({
      'v': verifier,
      'redirect': redirect,
      'time': DateTime.now().millisecondsSinceEpoch,
    }),
  );
  web.window.location.assign(
    a.uri('/auth/v1/authorize', {
      'provider': 'google',
      'redirect_to': redirect,
      'code_challenge_method': 's256',
      'code_challenge': challenge(verifier),
    }).toString(),
  );
  return null;
}

Future<Session?> callback(Api a) async {
  final params = _here.queryParameters;
  if (!params.containsKey('code') &&
      !params.containsKey('error') &&
      !_here.fragment.startsWith('error=')) {
    return null;
  }
  final redirect = _returnUrl.toString();
  web.window.history.replaceState(null, '', redirect);
  final key = _key(a.config, 'pkce'),
      saved = web.window.sessionStorage.getItem(key);
  web.window.sessionStorage.removeItem(key);
  if (saved == null || params['code'] == null || params['code']!.isEmpty) {
    throw const ServiceError(401);
  }
  final tx = jsonDecode(saved);
  final now = DateTime.now().millisecondsSinceEpoch;
  if (tx is! Map ||
      tx['redirect'] != redirect ||
      tx['v'] is! String ||
      tx['time'] is! int ||
      now < tx['time'] ||
      now - tx['time'] > 600000) {
    throw const ServiceError(401);
  }
  return a.exchange('pkce', {
    'auth_code': params['code'],
    'code_verifier': tx['v'],
  });
}

Future<void> endPlatformLogin() async {}
