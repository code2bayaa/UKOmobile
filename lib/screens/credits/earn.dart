import 'package:flutter/material.dart';

import 'earn_ads.dart';

/// Earn credits screen (movies PRD #15):
/// Checks if there are ads from UKOshop and Google ads.
/// UKOshop ads come first, then Google ads.
/// If no ads are present, the feedback form is shown to reward credits based on feedback.
class EarnCreditsScreen extends StatelessWidget {
  const EarnCreditsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const EarnAdsScreen();
  }
}
