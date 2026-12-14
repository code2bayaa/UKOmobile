import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'prefs.dart';

/// Earn / buy credits are offered in Africa, Oceania and South America, matching useCreditRegion()
/// in the web-app. Matched on ISO codes, since place names are localised.
const kCreditCountryCodes = <String>{
  // Africa (54)
  'DZ', 'AO', 'BJ', 'BW', 'BF', 'BI', 'CV', 'CM', 'CF', 'TD', 'KM', 'CG', 'CD', 'CI', 'DJ', 'EG', 'GQ', 'ER',
  'SZ', 'ET', 'GA', 'GM', 'GH', 'GN', 'GW', 'KE', 'LS', 'LR', 'LY', 'MG', 'MW', 'ML', 'MR', 'MU', 'MA', 'MZ',
  'NA', 'NE', 'NG', 'RW', 'ST', 'SN', 'SC', 'SL', 'SO', 'ZA', 'SS', 'SD', 'TZ', 'TG', 'TN', 'UG', 'ZM', 'ZW',
  // Oceania
  'AU', 'NZ', 'FJ', 'PG', 'SB', 'VU', 'NC', 'PF', 'WS', 'TO', 'KI', 'TV', 'NR', 'PW', 'FM', 'MH', 'CK', 'NU',
  // South America
  'AR', 'BO', 'BR', 'CL', 'CO', 'EC', 'FK', 'GF', 'GY', 'PY', 'PE', 'SR', 'UY', 'VE',
};

/// Returns the cached ISO country code or country name from "location", or '' if unavailable.
Future<String> viewerRegionCode() async {
  try {
    final stored = await Prefs.getItem(PrefKeys.location);
    if (stored == null || stored.isEmpty) return '';
    final location = jsonDecode(stored);
    final first = location is List && location.isNotEmpty && location[0] is Map ? location[0] as Map : null;
    final code = '${first?['isoCountryCode'] ?? first?['country'] ?? ''}'.trim();
    return code;
  } catch (_) {
    return '';
  }
}

/// True when the reverse-geocode runLocale() already cached in "location" is in a
/// [kCreditCountryCodes] country. Never prompts for GPS.
Future<bool> creditsAllowedHere() async {
  try {
    final stored = await Prefs.getItem(PrefKeys.location);
    if (stored == null || stored.isEmpty) return false;
    final location = jsonDecode(stored);
    final first = location is List && location.isNotEmpty && location[0] is Map ? location[0] as Map : null;
    final code = '${first?['isoCountryCode'] ?? ''}'.toUpperCase();
    return kCreditCountryCodes.contains(code);
  } catch (e) {
    debugPrint('$e credit region error');
    return false;
  }
}
