import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/env.dart';
import '../../core/http.dart';
import '../../core/theme.dart';
import '../../routes.dart';
import '../../services/prefs.dart';
import '../../widgets/common.dart';

/// Generates a 32-char hex per-payment socket key, matching web-app
/// `midlleware/mpesaRoom.js` `newSocketKey()`.
String newSocketKey() {
  final rng = Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Handle returned by [watchMpesaRoom] to wait for the M-PESA STK callback or
/// a timeout before polling `/payment/confirm/android`.
class MpesaRoomWatcher {
  MpesaRoomWatcher({
    required Future<void> Function(Duration duration) wait,
    required VoidCallback close,
  })  : _wait = wait,
        _close = close;

  final Future<void> Function(Duration duration) _wait;
  final VoidCallback _close;

  Future<void> wait(Duration duration) => _wait(duration);
  void close() => _close();
}

/// Joins the per-payment socket room `<MerchantRequestID>$<key>` on the UKO
/// sockets relay so the signed M-PESA callback wakes the confirmation poll early.
MpesaRoomWatcher watchMpesaRoom(String? socketsUrl, String? merchantRequestId, String key, [String? sig]) {
  Completer<void>? wake;
  var heard = false;
  io.Socket? socket;

  if (socketsUrl != null &&
      socketsUrl.isNotEmpty &&
      merchantRequestId != null &&
      merchantRequestId.isNotEmpty &&
      key.isNotEmpty) {
    socket = io.io(
      socketsUrl,
      io.OptionBuilder()
          .setTransports(['websocket', 'polling'])
          .disableAutoConnect()
          .enableForceNew()
          .build(),
    );
    socket.onConnect((_) => socket?.emit('user', {
          'merchant': merchantRequestId,
          'key': key,
          'sig': sig ?? '',
        }));
    socket.on('callback', (payload) {
      if (payload is Map) {
        final data = payload['data'];
        if (data is Map) {
          final tx = data['transaction'] ?? (data['data'] is Map ? (data['data'] as Map)['transaction'] : null);
          final cbId = data['MerchantRequestID'] ?? (tx is Map ? tx['id'] : null);
          if (cbId != null && '$cbId'.isNotEmpty && '$cbId' != merchantRequestId) {
            return;
          }
        }
      }
      heard = true;
      if (wake != null && !wake!.isCompleted) {
        wake!.complete();
      }
    });
    socket.on('paypal', (payload) {
      if (payload is Map) {
        final data = payload['data'];
        if (data is Map) {
          final res = data['resource'];
          final evId = data['order_id'] ?? data['orderID'] ?? (res is Map ? res['id'] : null);
          if (evId != null && '$evId'.isNotEmpty && '$evId' != merchantRequestId) {
            return;
          }
        }
      }
      heard = true;
      if (wake != null && !wake!.isCompleted) {
        wake!.complete();
      }
    });
    socket.connect();
  }

  return MpesaRoomWatcher(
    wait: (duration) async {
      if (heard) {
        heard = false;
        return;
      }
      final completer = Completer<void>();
      wake = completer;
      final timer = Timer(duration, () {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future;
      timer.cancel();
      heard = false;
      if (identical(wake, completer)) wake = null;
    },
    close: () {
      socket?.disconnect();
      socket?.dispose();
    },
  );
}

/// Native mobile subscription page using the web-app layout (`subscribe.jsx`)
/// with M-PESA STK push payment (replaces the old WebView link to the web app).
class BuyCreditsScreen extends StatefulWidget {
  const BuyCreditsScreen({
    super.key,
    this.postJson,
    this.watchRoom,
    this.maxConfirmAttempts = 30,
    this.pollInterval = const Duration(seconds: 5),
  });

  final Future<dynamic> Function(String url, Map<String, dynamic> body)? postJson;
  final MpesaRoomWatcher Function(String? socketsUrl, String? merchantRequestId, String key)? watchRoom;
  final int maxConfirmAttempts;
  final Duration pollInterval;

  @override
  State<BuyCreditsScreen> createState() => _BuyCreditsScreenState();
}

enum _PayMode { mpesa, airtel, paypal }

class _BuyCreditsScreenState extends State<BuyCreditsScreen> {
  static const _paypalReturnUrl = 'https://uko-app.co.ke/subscribe?paypal=success';
  static const _paypalCancelUrl = 'https://uko-app.co.ke/subscribe?paypal=cancel';

  final TextEditingController _creditsController = TextEditingController(text: '1000');
  final TextEditingController _usdController = TextEditingController(text: '1');
  final TextEditingController _airtelPhoneController = TextEditingController();

  _PayMode _mode = _PayMode.mpesa;
  int _credits = 1000;
  double _usd = 1.0;
  bool _loading = false;
  String? _payment;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _creditsController.dispose();
    _usdController.dispose();
    _airtelPhoneController.dispose();
    super.dispose();
  }

  Future<dynamic> _post(String url, Map<String, dynamic> body) {
    if (widget.postJson != null) return widget.postJson!(url, body);
    return Http.postJson(url, body);
  }

  MpesaRoomWatcher _openRoom(String? socketsUrl, String? merchantRequestId, String key, [String? sig]) {
    if (widget.watchRoom != null) return widget.watchRoom!(socketsUrl, merchantRequestId, key);
    return watchMpesaRoom(socketsUrl, merchantRequestId, key, sig);
  }

  void _handleCreditsChange(String raw) {
    var val = int.tryParse(raw.trim()) ?? 0;
    if (val < 1000) val = 1000;
    final nextUsd = double.parse((val / 1000).toStringAsFixed(2));
    final formattedUsd = (val / 1000).toStringAsFixed(2);
    setState(() {
      _credits = val;
      _usd = nextUsd;
    });
    if (_usdController.text != formattedUsd) {
      _usdController.text = formattedUsd;
    }
  }

  void _handleUsdChange(String raw) {
    var val = double.tryParse(raw.trim()) ?? 0;
    if (val < 1) val = 1;
    final nextCredits = (val * 1000).round();
    final formattedCredits = '$nextCredits';
    setState(() {
      _usd = val;
      _credits = nextCredits;
    });
    if (_creditsController.text != formattedCredits) {
      _creditsController.text = formattedCredits;
    }
  }

  void _normalizeFields() {
    if ((int.tryParse(_creditsController.text.trim()) ?? 0) < 1000) {
      _creditsController.text = '$_credits';
    }
    if ((double.tryParse(_usdController.text.trim()) ?? 0) < 1) {
      _usdController.text = _usd.toStringAsFixed(2);
    }
  }

  Future<void> _payWithMobilePush({
    required String mode,
    required String initUrl,
    Map<String, dynamic>? extra,
  }) async {
    if (_loading) return;
    _normalizeFields();
    setState(() => _loading = true);
    final label = mode == 'airtel' ? 'Airtel Money' : 'M-PESA';

    try {
      final socketKey = newSocketKey();
      final user = await Prefs.user ?? '';
      final res = await _post(initUrl, {
        'total': (_usd * 100).ceil(),
        'socket_key': socketKey,
        'user': user,
        if (extra != null) ...extra,
      });

      if (!mounted) return;
      final status = res is Map && res['status'] == true;
      final data = res is Map && res['data'] is Map ? Map<String, dynamic>.from(res['data'] as Map) : null;
      final message = res is Map && res['message'] != null ? '${res['message']}' : 'Could not initiate $label payment';
      final socketsUrl = res is Map && res['sockets_url'] is String ? res['sockets_url'] as String : null;
      final sig = res is Map && res['sig'] is String ? res['sig'] as String : null;

      if (!status || data == null || '${data['ResponseCode']}' != '0') {
        setState(() => _loading = false);
        showUkoAlert(context, 'Oops...', message);
        return;
      }

      setState(() => _payment = mode);

      final checkoutRequestId = '${data['CheckoutRequestID'] ?? ''}';
      final merchantRequestId = '${data['MerchantRequestID'] ?? ''}';
      Map<String, dynamic>? outcome;

      final room = _openRoom(socketsUrl, merchantRequestId, socketKey, sig);
      try {
        for (var attempt = 0; attempt < widget.maxConfirmAttempts && outcome == null && !_disposed; attempt++) {
          await room.wait(widget.pollInterval);
          if (_disposed || !mounted) break;
          try {
            final check = await _post(Api.confirmPayment, {
              'ref': checkoutRequestId,
              'socket_key': socketKey,
              'user': user,
            });
            if (check is Map) {
              final state = '${check['state'] ?? ''}';
              if (state == 'paid' || state == 'failed') {
                outcome = Map<String, dynamic>.from(check);
              }
            }
          } catch (e) {
            debugPrint('confirm payment error: $e');
          }
        }
      } finally {
        room.close();
      }

      if (!mounted) return;

      if (outcome == null || outcome['state'] != 'paid') {
        final errText = outcome != null && outcome['message'] != null
            ? '${outcome['message']}'
            : '$label has not confirmed the payment yet. If you paid, your credits will show once it does.';
        setState(() {
          _loading = false;
          _payment = null;
        });
        showUkoAlert(context, 'Oops...', errText, duration: const Duration(milliseconds: 3500));
        return;
      }

      showUkoAlert(context, 'confirmed', '${outcome['message'] ?? 'Payment confirmed'}');

      await _runPurchase(
        user: user,
        payment: mode,
        data: {
          'CheckoutRequestID': checkoutRequestId,
          'MerchantRequestID': merchantRequestId,
          'app': 'uko',
        },
      );
    } catch (e) {
      debugPrint('payWithMobilePush($mode) error: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _payment = null;
        });
      }
    }
  }

  Future<void> _payWithMPESA() =>
      _payWithMobilePush(mode: 'mpesa', initUrl: Api.initMpesa);

  Future<void> _payWithAirtel() {
    final phone = _airtelPhoneController.text.trim();
    return _payWithMobilePush(
      mode: 'airtel',
      initUrl: Api.initAirtel,
      extra: phone.isEmpty ? null : {'phone': phone},
    );
  }

  Future<void> _payWithPayPal() async {
    if (_loading) return;
    _normalizeFields();
    setState(() => _loading = true);
    try {
      final user = await Prefs.user ?? '';
      final socketKey = newSocketKey();
      final order = await _post(Api.initPaypalOrders, {
        'amount': _usd,
        'user': user,
        'socket_key': socketKey,
        'return_url': _paypalReturnUrl,
        'cancel_url': _paypalCancelUrl,
      });
      if (!mounted) return;

      final orderId = order is Map ? '${order['id'] ?? ''}' : '';
      if (orderId.isEmpty) {
        final err = order is Map ? '${order['message'] ?? order['error'] ?? 'Could not create PayPal order'}' : 'Could not create PayPal order';
        setState(() => _loading = false);
        showUkoAlert(context, 'Oops...', err);
        return;
      }

      final simulated = order is Map && order['simulated'] == true;
      final approveUrl = order is Map && order['approve_url'] is String ? order['approve_url'] as String : '';
      final socketsUrl = order is Map && order['sockets_url'] is String ? order['sockets_url'] as String : null;
      final respKey = order is Map && order['socket_key'] is String && (order['socket_key'] as String).isNotEmpty
          ? order['socket_key'] as String
          : socketKey;
      final sig = order is Map && order['sig'] is String ? order['sig'] as String : null;

      var approved = simulated || approveUrl.isEmpty;
      if (!approved) {
        setState(() => _loading = false);
        final room = _openRoom(socketsUrl, orderId, respKey, sig);
        var webhookSeen = false;
        room.wait(const Duration(minutes: 5)).then((_) => webhookSeen = true);
        approved = await _openPayPalCheckout(approveUrl) || webhookSeen;
        room.close();
        if (!mounted) return;
        if (!approved) {
          showUkoAlert(context, 'Cancelled', 'PayPal payment was not approved.');
          return;
        }
        setState(() => _loading = true);
      }

      final captured = await _post(Api.initPaypalCapture, {
        'orderID': orderId,
        'user': user,
      });
      if (!mounted) return;

      final credited = captured is Map && captured['credited'] is Map
          ? Map<String, dynamic>.from(captured['credited'] as Map)
          : null;
      final jsonResp = captured is Map && captured['jsonResponse'] is Map
          ? Map<String, dynamic>.from(captured['jsonResponse'] as Map)
          : null;
      final paid = credited?['state'] == 'paid' || jsonResp?['status'] == 'COMPLETED';
      if (!paid) {
        setState(() => _loading = false);
        showUkoAlert(context, 'Oops...', '${credited?['message'] ?? captured?['error'] ?? 'PayPal payment could not be captured'}');
        return;
      }

      showUkoAlert(context, 'confirmed', '${credited?['message'] ?? 'PayPal payment confirmed'}');
      await _runPurchase(
        user: user,
        payment: 'paypal',
        data: {'id': orderId, 'orderID': orderId, 'app': 'uko'},
      );
    } catch (e) {
      debugPrint('payWithPayPal error: $e');
      if (mounted) {
        setState(() => _loading = false);
        showUkoAlert(context, 'Oops...', 'PayPal checkout failed');
      }
    }
  }

  Future<bool> _openPayPalCheckout(String approveUrl) async {
    try {
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted);
      var settled = false;
      final result = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          controller.setNavigationDelegate(
            NavigationDelegate(
              onNavigationRequest: (req) {
                if (req.url.contains('paypal=success')) {
                  if (!settled) {
                    settled = true;
                    Navigator.of(ctx).pop(true);
                  }
                  return NavigationDecision.prevent;
                }
                if (req.url.contains('paypal=cancel')) {
                  if (!settled) {
                    settled = true;
                    Navigator.of(ctx).pop(false);
                  }
                  return NavigationDecision.prevent;
                }
                return NavigationDecision.navigate;
              },
            ),
          );
          controller.loadRequest(Uri.parse(approveUrl));
          return Dialog(
            backgroundColor: UkoColors.card,
            insetPadding: const EdgeInsets.all(16),
            child: SizedBox(
              width: 480,
              height: 540,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('PayPal Checkout', style: TextStyle(color: UkoColors.yellow, fontWeight: FontWeight.bold)),
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: const Text('Cancel', style: TextStyle(color: Colors.white)),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: WebViewWidget(controller: controller)),
                ],
              ),
            ),
          );
        },
      );
      return result == true;
    } catch (_) {
      final uri = Uri.tryParse(approveUrl);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      if (!mounted) return false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Confirm PayPal Approval'),
          content: const Text('Complete approval in your browser, then tap Confirm below.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Confirm Payment')),
          ],
        ),
      );
      return confirmed == true;
    }
  }

  Future<void> _runPurchase({
    required String user,
    required String payment,
    required Map<String, dynamic> data,
  }) async {
    final res = await _post(Api.payment, {
      'data': data,
      'payment': payment,
      'user': user,
    });
    if (!mounted) return;
    if (res is Map && res['status'] != true && res['message'] != null) {
      showUkoAlert(context, 'Oops...', '${res['message']}');
    }

    final creditBlock = await _post(Api.addUserCredits, {
      'data': data,
      'credit': _credits,
      'user': user,
    });
    if (!mounted) return;
    if (creditBlock is Map && creditBlock['status'] != true && creditBlock['message'] != null) {
      showUkoAlert(context, 'Oops...', '${creditBlock['message']}');
    }

    setState(() {
      _loading = false;
      _payment = null;
    });
    Nav.switchTab(context, Routes.home);
  }

  InputDecoration _inputDecoration() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(4),
      borderSide: const BorderSide(color: Color(0xFF444444)),
    );
    return InputDecoration(
      filled: true,
      fillColor: const Color(0xFF222222),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: const BorderSide(color: UkoColors.yellow),
      ),
    );
  }

  Widget _buildMpesaDialog() {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black54,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Container(
              width: MediaQuery.of(context).size.width * 0.8,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black45,
                    blurRadius: 16,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.only(bottom: 8),
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: Color(0xFFE5E7EB)),
                      ),
                    ),
                    child: Text(
                      _payment == 'airtel' ? 'AIRTEL MONEY PAYMENT' : 'MPESA PAYMENT',
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: Text(
                      'The payment prompt is sent to your phone.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.black87, fontSize: 14),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: Text(
                      'Enter PIN number',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.black87, fontSize: 14),
                    ),
                  ),
                  const Text(
                    'Then wait for confirmation',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.black87, fontSize: 14),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 448),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: UkoColors.card,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: UkoColors.border),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black38,
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Subscribe 30 days Credits',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: UkoColors.yellow,
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text.rich(
                      TextSpan(
                        text: '1 USD = ',
                        style: TextStyle(color: Colors.white, fontSize: 16),
                        children: [
                          TextSpan(
                            text: '1000 credits',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Credits',
                          style: TextStyle(color: Colors.white, fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        TextField(
                          key: const Key('credits-input'),
                          controller: _creditsController,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(color: Colors.white),
                          decoration: _inputDecoration(),
                          onChanged: _handleCreditsChange,
                          onEditingComplete: _normalizeFields,
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'USD',
                          style: TextStyle(color: Colors.white, fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        TextField(
                          key: const Key('usd-input'),
                          controller: _usdController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: const TextStyle(color: Colors.white),
                          decoration: _inputDecoration(),
                          onChanged: _handleUsdChange,
                          onEditingComplete: _normalizeFields,
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Payment Mode',
                          style: TextStyle(color: Colors.white, fontSize: 14),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                key: const Key('mode-mpesa'),
                                onPressed: () => setState(() => _mode = _PayMode.mpesa),
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: _mode == _PayMode.mpesa ? const Color(0xFF16A34A) : const Color(0xFF222222),
                                  foregroundColor: Colors.white,
                                  side: BorderSide(color: _mode == _PayMode.mpesa ? const Color(0xFF16A34A) : const Color(0xFF444444)),
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                ),
                                child: const Text('M-PESA', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton(
                                key: const Key('mode-airtel'),
                                onPressed: () => setState(() => _mode = _PayMode.airtel),
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: _mode == _PayMode.airtel ? const Color(0xFFDC2626) : const Color(0xFF222222),
                                  foregroundColor: Colors.white,
                                  side: BorderSide(color: _mode == _PayMode.airtel ? const Color(0xFFDC2626) : const Color(0xFF444444)),
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                ),
                                child: const Text('Airtel Money', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton(
                                key: const Key('mode-paypal'),
                                onPressed: () => setState(() => _mode = _PayMode.paypal),
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: _mode == _PayMode.paypal ? const Color(0xFF0070BA) : const Color(0xFF222222),
                                  foregroundColor: Colors.white,
                                  side: BorderSide(color: _mode == _PayMode.paypal ? const Color(0xFF0070BA) : const Color(0xFF444444)),
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                ),
                                child: const Text('PayPal', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              ),
                            ),
                          ],
                        ),
                        if (_mode == _PayMode.airtel) ...[
                          const SizedBox(height: 16),
                          const Text(
                            'Airtel Money Phone (optional if saved)',
                            style: TextStyle(color: Colors.white, fontSize: 14),
                          ),
                          const SizedBox(height: 4),
                          TextField(
                            key: const Key('airtel-phone-input'),
                            controller: _airtelPhoneController,
                            keyboardType: TextInputType.phone,
                            style: const TextStyle(color: Colors.white),
                            decoration: _inputDecoration().copyWith(hintText: '07xx xxx xxx', hintStyle: const TextStyle(color: Colors.white38)),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        key: ValueKey(_mode == _PayMode.mpesa ? 'pay-mpesa-button' : _mode == _PayMode.airtel ? 'pay-airtel-button' : 'pay-paypal-button'),
                        onPressed: _loading
                            ? null
                            : _mode == _PayMode.mpesa
                                ? _payWithMPESA
                                : _mode == _PayMode.airtel
                                    ? _payWithAirtel
                                    : _payWithPayPal,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _mode == _PayMode.airtel
                              ? const Color(0xFFDC2626)
                              : _mode == _PayMode.paypal
                                  ? const Color(0xFF0070BA)
                                  : const Color(0xFF16A34A),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: (_mode == _PayMode.airtel
                                  ? const Color(0xFFDC2626)
                                  : _mode == _PayMode.paypal
                                      ? const Color(0xFF0070BA)
                                      : const Color(0xFF16A34A))
                              .withValues(alpha: 0.6),
                          disabledForegroundColor: Colors.white70,
                          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        child: Text(
                          _mode == _PayMode.airtel
                              ? 'Pay via Airtel Money'
                              : _mode == _PayMode.paypal
                                  ? 'Pay via PayPal'
                                  : 'Pay via Mpesa',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_payment == 'mpesa' || _payment == 'airtel') _buildMpesaDialog(),
      ],
    );
  }
}
