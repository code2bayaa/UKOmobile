import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:uko_mobile/screens/credits/earn_ads.dart';
import 'package:uko_mobile/services/prefs.dart';
import 'package:uko_mobile/services/rewarded_ad.dart';

Map<String, dynamic> _feed({
  List<Map<String, dynamic>> ukoshop = const [],
  String? admobUnit,
  String? shopError,
}) =>
    {
      'code': 200,
      'status': true,
      'ukoshop': ukoshop,
      'admob': {'unit': admobUnit},
      if (shopError != null) 'shop_error': shopError,
      'progress': {
        'counted': 0,
        'per_reward': 5,
        'credits_today': 0,
        'credits_per_ad': {'ukoshop': 10, 'ukoshop_quiz': 15},
      },
    };

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('shows feedback form when UKOshop and Google ads are absent', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => _feed(),
    )));
    await tester.pumpAndSettle();

    expect(find.text('Give back, earn credits'), findsOneWidget);
    expect(find.text('Submit Feedback for Credits'), findsOneWidget);
  });

  testWidgets('shows feedback form when UKOshop returns shop_error and Google ads are absent', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => _feed(shopError: 'UKOshop ads are unavailable right now'),
    )));
    await tester.pumpAndSettle();

    expect(find.text('UKOshop ads are unavailable right now'), findsNothing);
    expect(find.text('Give back, earn credits'), findsOneWidget);
  });

  testWidgets('shows feedback form when UKOshop is empty and Google ad fails to load', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => _feed(admobUnit: 'test-unit'),
      loadGoogleAd: (_) async => null,
    )));
    await tester.pumpAndSettle();

    expect(find.text('Watch a Google ad'), findsNothing);
    expect(find.text('Give back, earn credits'), findsOneWidget);
  });

  testWidgets('shows Google ad button when UKOshop is empty and Google ad loads', (tester) async {
    var disposed = false;
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => _feed(admobUnit: 'test-unit'),
      loadGoogleAd: (_) async => GoogleAdHandle(
        show: ({required customData, required userId}) async => const RewardedAdResult(earned: true),
        dispose: () => disposed = true,
      ),
    )));
    await tester.pumpAndSettle();

    expect(find.text('Watch a Google ad'), findsOneWidget);
    expect(find.text('Give back, earn credits'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(disposed, isTrue);
  });

  testWidgets('shows UKOshop button first when UKOshop ads are loaded', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => _feed(
        ukoshop: [
          {'id': 1, 'title': 'Shoes', 'description': 'Nice shoes'}
        ],
        admobUnit: 'test-unit',
      ),
      loadGoogleAd: (_) async => null,
    )));
    await tester.pumpAndSettle();

    expect(find.text('Watch UKOshop ads'), findsOneWidget);
    expect(find.text('Give back, earn credits'), findsNothing);
  });

  testWidgets('falls back to feedback form when Google ad fails to show', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async {
        if (body == null) return _feed(admobUnit: 'test-unit');
        return {
          'code': 200,
          'status': true,
          'impression_id': 9,
          'admob': {'unit': 'test-unit', 'custom_data': '9.abc', 'user_id': '1'},
        };
      },
      loadGoogleAd: (_) async => GoogleAdHandle(
        show: ({required customData, required userId}) async =>
            const RewardedAdResult(earned: false, error: 'Ad failed to show', unavailable: true),
        dispose: () {},
      ),
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Watch a Google ad'));
    await tester.pumpAndSettle();

    expect(find.text('Give back, earn credits'), findsOneWidget);
  });

  testWidgets('falls back to feedback form when /feed fails', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => {'code': 500, 'status': false, 'message': 'Could not load ads'},
    )));
    await tester.pumpAndSettle();

    expect(find.text('Could not load ads'), findsOneWidget);
    expect(find.text('Give back, earn credits'), findsOneWidget);
    expect(find.text('Submit Feedback for Credits'), findsOneWidget);
  });

  testWidgets('falls back to feedback form when UKOshop start fails and Google ad fails to load', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async {
        if (path == '/feed') {
          return _feed(
            ukoshop: [
              {'id': 1, 'title': 'Shoes', 'description': 'Nice shoes'},
              {'id': 2, 'title': 'Hat', 'description': 'Nice hat'},
            ],
            admobUnit: 'test-unit',
          );
        }
        return {'code': 500, 'status': false, 'message': 'UKOshop unavailable'};
      },
      loadGoogleAd: (_) async => null,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Watch UKOshop ads'));
    await tester.pumpAndSettle();

    expect(find.text('Watch UKOshop ads'), findsNothing);
    expect(find.text('Watch a Google ad'), findsNothing);
    expect(find.text('Give back, earn credits'), findsOneWidget);
  });

  testWidgets('falls back to Google ad when UKOshop start fails and Google ad loads', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async {
        if (path == '/feed') {
          return _feed(
            ukoshop: [
              {'id': 1, 'title': 'Shoes', 'description': 'Nice shoes'},
            ],
            admobUnit: 'test-unit',
          );
        }
        return {'code': 500, 'status': false, 'message': 'UKOshop unavailable'};
      },
      loadGoogleAd: (_) async => GoogleAdHandle(
        show: ({required customData, required userId}) async => const RewardedAdResult(earned: true),
        dispose: () {},
      ),
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Watch UKOshop ads'));
    await tester.pumpAndSettle();

    expect(find.text('Watch a Google ad'), findsOneWidget);
    expect(find.text('Give back, earn credits'), findsNothing);
  });

  testWidgets('falls back to feedback form when Google ad complete fails', (tester) async {
    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async {
        if (path == '/feed') return _feed(admobUnit: 'test-unit');
        if (path == '/start') {
          return {
            'code': 200,
            'status': true,
            'impression_id': 9,
            'admob': {'unit': 'test-unit', 'custom_data': '9.abc', 'user_id': '1'},
          };
        }
        return {'code': 500, 'status': false, 'message': 'Verification failed'};
      },
      loadGoogleAd: (_) async => GoogleAdHandle(
        show: ({required customData, required userId}) async => const RewardedAdResult(earned: true),
        dispose: () {},
      ),
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Watch a Google ad'));
    await tester.pumpAndSettle();

    expect(find.text('Give back, earn credits'), findsOneWidget);
  });

  testWidgets('submitting feedback form sends payload and shows credit snackbar', (tester) async {
    await tester.runAsync(() => Prefs.setItem(PrefKeys.user, 'viewer@example.com'));
    Map<String, dynamic>? posted;

    await tester.pumpWidget(_wrap(EarnAdsScreen(
      apiCall: (path, [body]) async => _feed(),
      submitFeedback: (body) async {
        posted = body;
        return {
          'status': true,
          'credit': {'granted': true},
        };
      },
    )));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Jane');
    await tester.enterText(fields.at(1), 'jane@example.com');
    await tester.enterText(fields.at(2), 'No ads');
    await tester.enterText(fields.at(3), 'App feedback');

    await tester.ensureVisible(find.text('Submit Feedback for Credits'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Submit Feedback for Credits'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(posted, {
      'name': 'Jane',
      'email': 'jane@example.com',
      'subject': 'No ads',
      'message': 'App feedback',
      'session': 'viewer@example.com',
    });
    expect(find.text('Thank you for your feedback! Free credits have been rewarded to your account 😃'), findsOneWidget);

    // Advance past the 3s reset timer so no pending timers remain.
    await tester.pump(const Duration(seconds: 4));
  });
}
