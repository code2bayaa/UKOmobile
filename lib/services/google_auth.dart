import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../core/env.dart';

/// Thrown when Google Sign-In fails due to configuration or platform errors.
/// User dismissal returns `null` from [GoogleAuth.signInForIdToken] instead.
class GoogleAuthException implements Exception {
  const GoogleAuthException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Google Sign-In helper using `google_sign_in` 7.x to obtain a verified ID token
/// for `/user/signin/google/android`.
class GoogleAuth {
  GoogleAuth._();

  static Future<void>? _initFuture;

  static Future<void> ensureInitialized() {
    final clientId = Env.googleClientId;
    if (clientId.isEmpty) {
      return Future<void>.error(const GoogleAuthException('Google sign-in is not configured'));
    }
    return _initFuture ??= GoogleSignIn.instance
        .initialize(
          clientId: kIsWeb ? clientId : null,
          serverClientId: kIsWeb ? null : clientId,
        )
        .catchError((Object e) {
      _initFuture = null;
      throw e;
    });
  }

  /// Opens Google account selection and returns the ID token (`credential`),
  /// or `null` if the user dismissed the picker.
  static Future<String?> signInForIdToken() async {
    await ensureInitialized();
    if (!GoogleSignIn.instance.supportsAuthenticate()) {
      throw const GoogleAuthException('Google sign-in is not supported on this device');
    }
    try {
      // Clear any previous cached Google session so account switching works cleanly.
      try {
        await GoogleSignIn.instance.signOut();
      } catch (_) {}
      final account = await GoogleSignIn.instance.authenticate();
      final token = account.authentication.idToken;
      if (token == null || token.isEmpty) {
        throw const GoogleAuthException('Could not get Google sign-in token. Try again.');
      }
      return token;
    } on GoogleSignInException catch (e) {
      debugPrint(
        'GoogleSignInException: code=${e.code.name}, description=${e.description}, details=${e.details}',
      );
      final desc = (e.description ?? '').trim();
      final isUserDismiss = desc.isEmpty ||
          RegExp(r'^(activity is cancell?ed by the user|user cancell?ed)\.?$', caseSensitive: false)
              .hasMatch(desc);
      if (e.code == GoogleSignInExceptionCode.canceled && isUserDismiss) {
        return null;
      }
      if (RegExp(r'reauh?t|re-?auth', caseSensitive: false).hasMatch(desc)) {
        throw const GoogleAuthException(
          'Google account re-authentication failed. Ensure this Android app (package + SHA-1) and test account are registered in Google Cloud Console, or re-sign in to your Google account on this phone.',
        );
      }
      throw GoogleAuthException(
        desc.isNotEmpty ? desc : 'Google sign-in failed (${e.code.name})',
      );
    } on PlatformException catch (e) {
      debugPrint('GoogleSignIn PlatformException: code=${e.code}, message=${e.message}');
      throw GoogleAuthException(e.message ?? 'Google sign-in failed (${e.code})');
    }
  }

  /// Best-effort Google sign-out when signing out of UKO.
  static Future<void> signOut() async {
    if (_initFuture == null) return;
    try {
      await _initFuture;
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }
}
