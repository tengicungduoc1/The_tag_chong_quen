import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in_android/google_sign_in_android.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

import 'service.dart';

const _serverId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
bool get supportsLogin =>
    defaultTargetPlatform == TargetPlatform.android &&
    _serverId.endsWith('.apps.googleusercontent.com');
const _storage = FlutterSecureStorage();
String _key(Config c) => 'cq.refresh.${Uri.parse(c.url).host}';
Future<String?> readRefresh(Config c) => _storage.read(key: _key(c));
Future<void> saveRefresh(Config c, String? token) => token == null
    ? _storage.delete(key: _key(c))
    : _storage.write(key: _key(c), value: token);
String _nearbyKey(Config c) => 'cq.nearby.v1.${Uri.parse(c.url).origin}';
Future<String?> readOffline(Config c) => _storage.read(key: _nearbyKey(c));
Future<void> saveOffline(Config c, String? value) => value == null
    ? _storage.delete(key: _nearbyKey(c))
    : _storage.write(key: _nearbyKey(c), value: value);
Future<Session?> callback(Api a) async => null;
Future<Session?> login(Api a) async {
  if (!supportsLogin) throw const ServiceError(0);
  final nonce = secret();
  final google = GoogleSignInAndroid();
  try {
    await google.init(
      InitParameters(
        serverClientId: _serverId,
        nonce: sha256.convert(utf8.encode(nonce)).toString(),
      ),
    );
    final result = await google.authenticate(const AuthenticateParameters());
    final token = result.authenticationTokens.idToken;
    if (token == null || token.isEmpty) throw const ServiceError(401);
    return await a.exchange('id_token', {
      'provider': 'google',
      'id_token': token,
      'nonce': nonce,
    });
  } on GoogleSignInException catch (error) {
    if (error.code == GoogleSignInExceptionCode.canceled) return null;
    throw ServiceError(0, switch (error.code) {
      GoogleSignInExceptionCode.clientConfigurationError ||
      GoogleSignInExceptionCode.providerConfigurationError =>
        'google_configuration',
      GoogleSignInExceptionCode.interrupted => 'google_interrupted',
      _ => 'google_unavailable',
    });
  }
}

Future<void> endPlatformLogin() async {
  if (supportsLogin) await GoogleSignInAndroid().signOut(const SignOutParams());
}
