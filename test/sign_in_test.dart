import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uko_mobile/core/entry.dart';
import 'package:uko_mobile/core/env.dart';
import 'package:uko_mobile/routes.dart';
import 'package:uko_mobile/screens/auth/sign_in.dart';
import 'package:uko_mobile/services/prefs.dart';
import 'package:uko_mobile/widgets/common.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.removeItem(PrefKeys.user);
    await Prefs.removeItem(PrefKeys.token);
  });

  Widget wrap(Widget child, {Map<String, WidgetBuilder>? routes}) {
    return MaterialApp(
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      home: child,
      routes: {
        Routes.home: (_) => const Scaffold(body: Text('HOME_SCREEN')),
        ...?routes,
      },
    );
  }

  testWidgets('renders Google Sign-In alongside existing Account Number Sign-In', (tester) async {
    await tester.pumpWidget(wrap(SignInScreen(postJson: (_, __) async => null)));

    expect(find.text('Sign in with Google'), findsOneWidget);
    expect(find.text('or'), findsOneWidget);
    expect(find.text('Account Number'), findsAtLeastNWidgets(1));
    expect(find.text('Sign In'), findsOneWidget);
  });

  testWidgets('Google Sign-In sends credential to Api.googleSignin and stores user + token', (tester) async {
    String? calledUrl;
    Object? calledBody;

    await tester.pumpWidget(wrap(
      SignInScreen(
        googleTokenProvider: () async => 'google-id-token-123',
        postJson: (url, body) async {
          if (body is Map && body.containsKey('email') && !body.containsKey('credential')) {
            return {'status': false};
          }
          calledUrl = url;
          calledBody = body;
          return {
            'status': true,
            'message': 'User is logged in',
            'user': 'viewer@example.com',
            'token': 'app-jwt-token',
          };
        },
      ),
    ));

    await tester.tap(find.text('Sign in with Google'));
    await tester.pumpAndSettle();

    expect(calledUrl, Api.googleSignin);
    expect(calledBody, {'credential': 'google-id-token-123', 'platform': 'android'});
    expect(await Prefs.user, 'viewer@example.com');
    expect(await Prefs.token, 'app-jwt-token');
    expect(find.text('HOME_SCREEN'), findsOneWidget);
  });

  testWidgets('Google Sign-In cancel shows cancellation notice without calling API', (tester) async {
    var apiCalled = false;

    await tester.pumpWidget(wrap(
      SignInScreen(
        googleTokenProvider: () async => null,
        postJson: (url, body) async {
          if (body is Map && !body.containsKey('email')) apiCalled = true;
          return {'status': false};
        },
      ),
    ));

    await tester.tap(find.text('Sign in with Google'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(apiCalled, isFalse);
    expect(await Prefs.user, isNull);
    expect(find.textContaining('cancelled', findRichText: true), findsOneWidget);
    expect(find.text('Sign in with Google'), findsOneWidget);
  });

  testWidgets('Google Sign-In failure shows server error without storing session', (tester) async {
    await tester.pumpWidget(wrap(
      SignInScreen(
        googleTokenProvider: () async => 'google-id-token-123',
        postJson: (_, __) async => {'status': false, 'message': 'Invalid credentials'},
      ),
    ));

    await tester.tap(find.text('Sign in with Google'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(await Prefs.user, isNull);
    expect(find.textContaining('Invalid credentials', findRichText: true), findsOneWidget);
  });

  testWidgets('Account Number Sign-In still works alongside Google Sign-In', (tester) async {
    String? calledUrl;
    Object? calledBody;

    await tester.pumpWidget(wrap(
      SignInScreen(
        postJson: (url, body) async {
          if (body is Map && body.containsKey('email') && !body.containsKey('credential')) {
            return {'status': false};
          }
          calledUrl = url;
          calledBody = body;
          return {
            'status': true,
            'message': 'signed in',
            'user': 'acct@example.com',
            'token': 'acct-jwt-token',
          };
        },
      ),
    ));

    await tester.enterText(find.byType(TextField), '1234567890123456');
    await tester.tap(find.text('Sign In'));
    await tester.pumpAndSettle();

    expect(calledUrl, Api.signin);
    expect(calledBody, {'account': '1234567890123456'});
    expect(await Prefs.user, 'acct@example.com');
    expect(await Prefs.token, 'acct-jwt-token');
    expect(find.text('HOME_SCREEN'), findsOneWidget);
  });

  test('isAuthEntryUrl classifies /user/signin/google/android as an auth route', () {
    expect(isAuthEntryUrl(Uri.parse('http://localhost:4502/user/signin/google/android')), isTrue);
  });
}
