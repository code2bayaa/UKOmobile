import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// One Google rewarded ad through AdMob (movies PRD #15, earn screen). The server decides the reward, not this:
/// [customData] and [userId] ride on the ad as server-side verification options, so Google's own callback to
/// the user service (earn/admob.js) names the impression /earn/start opened. [RewardedAdResult.earned] only
/// tells the screen whether to ask the server yet.
class RewardedAdResult {
  const RewardedAdResult({required this.earned, this.error, this.unavailable = false});
  final bool earned;
  final String? error;
  final bool unavailable;
}

class RewardedAdLoadResult {
  const RewardedAdLoadResult({this.ad, this.error});
  final RewardedAd? ad;
  final String? error;
}

class RewardedAds {
  RewardedAds._();

  static Future<InitializationStatus>? _init;

  static Future<RewardedAdLoadResult> load(String unit) async {
    try {
      await (_init ??= MobileAds.instance.initialize());
    } catch (e) {
      _init = null;
      return RewardedAdLoadResult(error: 'Google ads could not start: $e');
    }
    final loaded = Completer<RewardedAd?>();
    String? loadError;
    try {
      await RewardedAd.load(
        adUnitId: unit,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (ad) {
            if (!loaded.isCompleted) loaded.complete(ad);
          },
          onAdFailedToLoad: (error) {
            loadError = error.message;
            if (!loaded.isCompleted) loaded.complete(null);
          },
        ),
      );
    } catch (e) {
      loadError = '$e';
      if (!loaded.isCompleted) loaded.complete(null);
    }
    final ad = await loaded.future;
    if (ad == null) {
      return RewardedAdLoadResult(error: 'No Google ad right now${loadError != null ? ' ($loadError)' : ''}');
    }
    return RewardedAdLoadResult(ad: ad);
  }

  static Future<RewardedAdResult> showLoaded(
    RewardedAd ad, {
    required String customData,
    required String userId,
  }) async {
    var earned = false;
    var failedToShow = false;
    final closed = Completer<String?>();
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        if (!closed.isCompleted) closed.complete(null);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        ad.dispose();
        failedToShow = true;
        if (!closed.isCompleted) closed.complete(error.message);
      },
    );
    try {
      await ad.setServerSideOptions(ServerSideVerificationOptions(userId: userId, customData: customData));
      await ad.show(onUserEarnedReward: (_, reward) {
        earned = true;
        debugPrint('admob reward ${reward.amount} ${reward.type}');
      });
    } catch (e) {
      ad.dispose();
      failedToShow = true;
      if (!closed.isCompleted) closed.complete('Google ad failed to show: $e');
    }
    final error = await closed.future;
    return RewardedAdResult(earned: earned, error: error, unavailable: failedToShow);
  }

  static Future<RewardedAdResult> show({
    required String unit,
    required String customData,
    required String userId,
  }) async {
    final loaded = await load(unit);
    final ad = loaded.ad;
    if (ad == null) {
      return RewardedAdResult(earned: false, error: loaded.error ?? 'No Google ad right now', unavailable: true);
    }
    return showLoaded(ad, customData: customData, userId: userId);
  }
}
