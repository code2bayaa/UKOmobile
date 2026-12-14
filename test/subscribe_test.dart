import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:uko_mobile/routes.dart';
import 'package:uko_mobile/screens/credits/buy.dart';
import 'package:uko_mobile/widgets/common.dart';

Widget _wrap(Widget child) => MaterialApp(
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      routes: {
        '/': (_) => Scaffold(body: child),
        Routes.home: (_) => const Scaffold(body: Text('HOME SCREEN')),
      },
    );

MpesaRoomWatcher _immediateRoom(String? socketsUrl, String? merchantRequestId, String key) {
  return MpesaRoomWatcher(
    wait: (_) async {},
    close: () {},
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'user': 'viewer@uko-app.co.ke'}));

  test('newSocketKey generates a 32-character hex key', () {
    final key = newSocketKey();
    expect(key, matches(RegExp(r'^[0-9a-f]{32}$')));
  });

  testWidgets('renders web-app subscription layout with Credits, USD, and Pay via Mpesa button', (tester) async {
    await tester.pumpWidget(_wrap(const BuyCreditsScreen()));

    expect(find.text('Subscribe 30 days Credits'), findsOneWidget);
    expect(find.text('1 USD = 1000 credits', findRichText: true), findsOneWidget);
    expect(find.text('Credits'), findsOneWidget);
    expect(find.text('USD'), findsOneWidget);
    expect(find.text('Pay via Mpesa'), findsOneWidget);

    final creditsField = tester.widget<TextField>(find.byKey(const Key('credits-input')));
    final usdField = tester.widget<TextField>(find.byKey(const Key('usd-input')));
    expect(creditsField.controller?.text, '1000');
    expect(usdField.controller?.text, '1');
  });

  testWidgets('synchronizes Credits and USD inputs and enforces minimum 1000 credits / 1 USD', (tester) async {
    await tester.pumpWidget(_wrap(const BuyCreditsScreen()));

    final creditsInput = find.byKey(const Key('credits-input'));
    final usdInput = find.byKey(const Key('usd-input'));

    await tester.enterText(creditsInput, '2500');
    await tester.pump();
    expect(tester.widget<TextField>(usdInput).controller?.text, '2.50');

    await tester.enterText(usdInput, '3.5');
    await tester.pump();
    expect(tester.widget<TextField>(creditsInput).controller?.text, '3500');

    // Minimum floor: < 1000 credits -> 1.00 USD
    await tester.enterText(creditsInput, '500');
    await tester.pump();
    expect(tester.widget<TextField>(usdInput).controller?.text, '1.00');

    // Minimum floor: < 1 USD -> 1000 credits
    await tester.enterText(usdInput, '0.25');
    await tester.pump();
    expect(tester.widget<TextField>(creditsInput).controller?.text, '1000');
  });

  testWidgets('initiates M-PESA STK push, shows waiting dialog, confirms payment, records purchase, and navigates home',
      (tester) async {
    final calls = <Map<String, dynamic>>[];
    final confirmGate = Completer<void>();
    var confirmCount = 0;

    await tester.pumpWidget(_wrap(BuyCreditsScreen(
      watchRoom: _immediateRoom,
      pollInterval: Duration.zero,
      postJson: (url, body) async {
        calls.add({'url': url, 'body': Map<String, dynamic>.from(body)});
        if (url.endsWith('/payment/mpesa/android')) {
          return {
            'status': true,
            'message': 'Mpesa process commenced',
            'sockets_url': 'https://socket.uko-app.co.ke',
            'data': {
              'ResponseCode': '0',
              'MerchantRequestID': 'mr-123',
              'CheckoutRequestID': 'cr-456',
            },
          };
        }
        if (url.endsWith('/payment/confirm/android')) {
          confirmCount++;
          if (confirmCount == 1) {
            await confirmGate.future;
            return {'status': false, 'state': 'pending', 'message': 'Waiting for the payment to be confirmed'};
          }
          return {'status': true, 'state': 'paid', 'credits': 2000, 'message': '2000 credits added'};
        }
        if (url.endsWith('/payment/insert/android')) {
          return {'status': true};
        }
        if (url.endsWith('/credits/credit/android')) {
          return {'status': true, 'state': 'paid', 'credits': 2000};
        }
        return {'status': false};
      },
    )));

    // Set 2000 credits ($2 -> total 200 KSh)
    await tester.enterText(find.byKey(const Key('credits-input')), '2000');
    await tester.pump();

    await tester.tap(find.byKey(const Key('pay-mpesa-button')));
    await tester.pump();

    // Verify waiting dialog is visible while waiting for confirmation
    expect(find.text('MPESA PAYMENT'), findsOneWidget);
    expect(find.text('The payment prompt is sent to your phone.'), findsOneWidget);
    expect(find.text('Enter PIN number'), findsOneWidget);
    expect(find.text('Then wait for confirmation'), findsOneWidget);

    // Release confirmation poll
    confirmGate.complete();
    await tester.pumpAndSettle();

    // Verify sequence of backend calls
    expect(calls.length, 5);
    expect(calls[0]['url'], endsWith('/payment/mpesa/android'));
    expect(calls[0]['body']['total'], 200);
    expect(calls[0]['body']['user'], 'viewer@uko-app.co.ke');
    expect(calls[0]['body']['socket_key'], matches(RegExp(r'^[0-9a-f]{32}$')));

    expect(calls[1]['url'], endsWith('/payment/confirm/android'));
    expect(calls[1]['body'], {'ref': 'cr-456', 'user': 'viewer@uko-app.co.ke'});

    expect(calls[2]['url'], endsWith('/payment/confirm/android'));

    expect(calls[3]['url'], endsWith('/payment/insert/android'));
    expect(calls[3]['body'], {
      'data': {'CheckoutRequestID': 'cr-456', 'MerchantRequestID': 'mr-123', 'app': 'uko'},
      'payment': 'mpesa',
      'user': 'viewer@uko-app.co.ke',
    });

    expect(calls[4]['url'], endsWith('/credits/credit/android'));
    expect(calls[4]['body'], {
      'data': {'CheckoutRequestID': 'cr-456', 'MerchantRequestID': 'mr-123', 'app': 'uko'},
      'credit': 2000,
      'user': 'viewer@uko-app.co.ke',
    });

    // Navigates to home after purchase completes
    expect(find.text('HOME SCREEN'), findsOneWidget);
  });

  testWidgets('shows error alert and does not open waiting dialog when STK push fails', (tester) async {
    await tester.pumpWidget(_wrap(BuyCreditsScreen(
      watchRoom: _immediateRoom,
      pollInterval: Duration.zero,
      postJson: (url, body) async => {
        'status': false,
        'message': 'include an mpesa able telephone in your account',
      },
    )));

    await tester.tap(find.byKey(const Key('pay-mpesa-button')));
    await tester.pumpAndSettle();

    expect(find.text('MPESA PAYMENT'), findsNothing);
    expect(
      find.textContaining('include an mpesa able telephone in your account', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('closes waiting dialog and shows failure alert when M-PESA confirmation fails', (tester) async {
    await tester.pumpWidget(_wrap(BuyCreditsScreen(
      watchRoom: _immediateRoom,
      pollInterval: Duration.zero,
      postJson: (url, body) async {
        if (url.endsWith('/payment/mpesa/android')) {
          return {
            'status': true,
            'data': {
              'ResponseCode': '0',
              'MerchantRequestID': 'mr-1',
              'CheckoutRequestID': 'cr-1',
            },
          };
        }
        return {
          'status': false,
          'state': 'failed',
          'message': 'Request cancelled by user',
        };
      },
    )));

    await tester.tap(find.byKey(const Key('pay-mpesa-button')));
    await tester.pumpAndSettle();

    expect(find.text('MPESA PAYMENT'), findsNothing);
    expect(find.textContaining('Request cancelled by user', findRichText: true), findsOneWidget);
  });
}
