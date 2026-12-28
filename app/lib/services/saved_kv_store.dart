import 'dart:convert';
import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';

/// Normalizes a user-entered IP address or URL to its canonical host string
/// (e.g. `http://192.168.50.20:48731/` -> `192.168.50.20`, `HTTPS://Home.DDNS.Net/` -> `home.ddns.net`).
String normalizeIpOrHost(String rawInput) {
  final trimmed = rawInput.trim();
  if (trimmed.isEmpty) return '';

  final withScheme = trimmed.contains('://') ? trimmed : 'http://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri != null && uri.host.isNotEmpty) {
    return uri.host.trim().toLowerCase();
  }

  final noScheme = trimmed.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
  final hostPart = noScheme.split('/').first.split('?').first.trim();
  if (hostPart.startsWith('[')) {
    final endBracket = hostPart.indexOf(']');
    if (endBracket > 1) {
      return hostPart.substring(1, endBracket).toLowerCase();
    }
  }
  final colonIdx = hostPart.lastIndexOf(':');
  if (colonIdx > 0 && hostPart.indexOf(':') == colonIdx) {
    return hostPart.substring(0, colonIdx).trim().toLowerCase();
  }
  return hostPart.toLowerCase();
}

/// Masks a secret token for safe display in lists (e.g. `••••7788`).
String maskTokenValue(String token) {
  final t = token.trim();
  if (t.isEmpty) return '';
  if (t.length <= 4) return '••••';
  return '••••${t.substring(t.length - 4)}';
}

class SavedKvEntry {
  final String key;
  final String value;

  const SavedKvEntry({
    required this.key,
    required this.value,
  });
}

class LastConnectionSnapshot {
  final String username;
  final String ipAddress;
  final int port;
  final String? ipKey;
  final String? tokenKey;
  final String clientId;

  /// Non-empty ONLY when the previously used token exists in `savedTokens`.
  /// If the last login used an unsaved raw token, this is intentionally empty (Placeholder Only).
  final String resolvedToken;

  const LastConnectionSnapshot({
    required this.username,
    required this.ipAddress,
    required this.port,
    this.ipKey,
    this.tokenKey,
    this.clientId = '',
    this.resolvedToken = '',
  });
}

class PendingSaveCredentials {
  final String ipValue;
  final String tokenValue;
  final bool ipAlreadySaved;
  final bool tokenAlreadySaved;
  final String? existingIpKey;
  final String? existingTokenKey;

  const PendingSaveCredentials({
    required this.ipValue,
    required this.tokenValue,
    required this.ipAlreadySaved,
    required this.tokenAlreadySaved,
    this.existingIpKey,
    this.existingTokenKey,
  });

  bool get needsSave => !ipAlreadySaved || !tokenAlreadySaved;

  String get suggestedKey {
    if (existingIpKey != null && existingIpKey!.isNotEmpty) {
      return existingIpKey!;
    }
    if (existingTokenKey != null && existingTokenKey!.isNotEmpty) {
      return existingTokenKey!;
    }
    return normalizeIpOrHost(ipValue);
  }
}

/// Two independent local Key-Value stores backed by SharedPreferences:
/// - `savedIps` (`key -> ipAddress`)
/// - `savedTokens` (`key -> token`)
/// plus last-connection memory that strictly avoids auto-filling unsaved raw tokens.
class SavedKvStore {
  static const String savedIpsStorageKey = 'cp_remote_saved_ips_v1';
  static const String savedTokensStorageKey = 'cp_remote_saved_tokens_v1';
  static const String lastUsernameStorageKey = 'cp_remote_username';
  static const String lastUrlStorageKey = 'cp_remote_url';
  static const String lastPortStorageKey = 'cp_remote_port';
  static const String lastIpKeyStorageKey = 'cp_remote_last_ip_key';
  static const String lastTokenKeyStorageKey = 'cp_remote_last_token_key';
  static const String lastTokenValueStorageKey = 'cp_remote_token';
  static const String clientIdStorageKey = 'cp_remote_client_id';

  final SharedPreferences? _injectedPrefs;

  const SavedKvStore({SharedPreferences? prefs}) : _injectedPrefs = prefs;

  Future<SharedPreferences> _getPrefs() async {
    return _injectedPrefs ?? SharedPreferences.getInstance();
  }

  /// Returns a persistent per-install client ID so same-device auto-reconnects
  /// (after app restart or phone sleep) cleanly reclaim their WebSocket session.
  Future<String> getOrCreateClientId() async {
    final prefs = await _getPrefs();
    final existing = (prefs.getString(clientIdStorageKey) ?? '').trim();
    if (existing.isNotEmpty) return existing;
    final rng = Random.secure();
    final bytes = List<int>.generate(8, (_) => rng.nextInt(256));
    final generated = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    await prefs.setString(clientIdStorageKey, generated);
    return generated;
  }

  Future<Map<String, String>> _loadStringMap(String storageKey) async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String, String>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return <String, String>{};
      }
      final result = <String, String>{};
      decoded.forEach((k, v) {
        final cleanKey = k.trim();
        final cleanVal = (v ?? '').toString().trim();
        if (cleanKey.isNotEmpty && cleanVal.isNotEmpty) {
          result[cleanKey] = cleanVal;
        }
      });
      return result;
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<void> _saveStringMap(String storageKey, Map<String, String> map) async {
    final prefs = await _getPrefs();
    await prefs.setString(storageKey, jsonEncode(map));
  }

  // ---------------------------------------------------------------------------
  // 1. savedIps (key -> ipAddress)
  // ---------------------------------------------------------------------------

  Future<Map<String, String>> loadSavedIps() => _loadStringMap(savedIpsStorageKey);

  Future<void> saveIp(String key, String ipAddress) async {
    final cleanKey = key.trim();
    final cleanVal = ipAddress.trim();
    if (cleanKey.isEmpty || cleanVal.isEmpty) {
      throw ArgumentError('Key and IP address must not be empty');
    }
    final map = await loadSavedIps();
    map[cleanKey] = cleanVal;
    await _saveStringMap(savedIpsStorageKey, map);
  }

  Future<bool> deleteIp(String key) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return false;
    final map = await loadSavedIps();
    final removed = map.remove(cleanKey) != null;
    if (removed) {
      await _saveStringMap(savedIpsStorageKey, map);
    }
    return removed;
  }

  /// Returns true if [ipAddress] is already stored in [ips] (by exact key or normalized value).
  static bool isIpSavedInMap(Map<String, String> ips, String ipAddress) {
    final target = normalizeIpOrHost(ipAddress);
    if (target.isEmpty) return false;
    for (final entry in ips.entries) {
      if (entry.key.trim().toLowerCase() == target ||
          normalizeIpOrHost(entry.value) == target) {
        return true;
      }
    }
    return false;
  }

  /// Finds the stored key for [ipAddress] in [ips], if present.
  static String? findIpKeyInMap(Map<String, String> ips, String ipAddress) {
    final target = normalizeIpOrHost(ipAddress);
    if (target.isEmpty) return null;
    for (final entry in ips.entries) {
      if (normalizeIpOrHost(entry.value) == target) {
        return entry.key;
      }
    }
    for (final entry in ips.entries) {
      if (entry.key.trim().toLowerCase() == target) {
        return entry.key;
      }
    }
    return null;
  }

  /// Toggles a LAN-discovered IP inside `savedIps`:
  /// - If not saved: saves with `key = ipAddress`, `value = ipAddress` and returns `true`.
  /// - If already saved: removes all matching entries from `savedIps` and returns `false`.
  Future<bool> toggleLanIp(String ipAddress) async {
    final cleanIp = ipAddress.trim();
    final target = normalizeIpOrHost(cleanIp);
    if (target.isEmpty) return false;

    final map = await loadSavedIps();
    if (isIpSavedInMap(map, cleanIp)) {
      final keysToRemove = map.entries
          .where(
            (e) =>
                e.key.trim().toLowerCase() == target ||
                normalizeIpOrHost(e.value) == target,
          )
          .map((e) => e.key)
          .toList();
      for (final k in keysToRemove) {
        map.remove(k);
      }
      await _saveStringMap(savedIpsStorageKey, map);
      return false;
    } else {
      map[cleanIp] = cleanIp;
      await _saveStringMap(savedIpsStorageKey, map);
      return true;
    }
  }

  // ---------------------------------------------------------------------------
  // 2. savedTokens (key -> token)
  // ---------------------------------------------------------------------------

  Future<Map<String, String>> loadSavedTokens() => _loadStringMap(savedTokensStorageKey);

  Future<void> saveToken(String key, String token) async {
    final cleanKey = key.trim();
    final cleanVal = token.trim();
    if (cleanKey.isEmpty || cleanVal.isEmpty) {
      throw ArgumentError('Key and Token must not be empty');
    }
    final map = await loadSavedTokens();
    map[cleanKey] = cleanVal;
    await _saveStringMap(savedTokensStorageKey, map);
  }

  Future<bool> deleteToken(String key) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return false;
    final map = await loadSavedTokens();
    final removed = map.remove(cleanKey) != null;
    if (removed) {
      await _saveStringMap(savedTokensStorageKey, map);
      // If the deleted token was remembered as the last saved token key, clear it
      final prefs = await _getPrefs();
      if (prefs.getString(lastTokenKeyStorageKey) == cleanKey) {
        await prefs.remove(lastTokenKeyStorageKey);
        await prefs.remove(lastTokenValueStorageKey);
      }
    }
    return removed;
  }

  static String? findTokenKeyByValue(Map<String, String> tokens, String token) {
    final clean = token.trim();
    if (clean.isEmpty) return null;
    for (final entry in tokens.entries) {
      if (entry.value.trim() == clean) {
        return entry.key;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 3. Key-based Auto-Matching (IP key -> savedTokens)
  // ---------------------------------------------------------------------------

  /// Resolves a matching token from [savedTokens] ONLY if a matching key exists:
  /// 1. Direct lookup by [ipKey] in [savedTokens]
  /// 2. Lookup via the key stored for [ipAddress] in [savedIps] -> [savedTokens]
  /// 3. Direct lookup by normalized [ipAddress] in [savedTokens]
  /// Returns `null` if no matching saved key exists.
  static SavedKvEntry? matchTokenForIp({
    String? ipKey,
    required String ipAddress,
    required Map<String, String> savedIps,
    required Map<String, String> savedTokens,
  }) {
    if (ipKey != null && ipKey.trim().isNotEmpty) {
      final direct = savedTokens[ipKey.trim()];
      if (direct != null && direct.isNotEmpty) {
        return SavedKvEntry(key: ipKey.trim(), value: direct);
      }
    }

    final mappedIpKey = findIpKeyInMap(savedIps, ipAddress);
    if (mappedIpKey != null) {
      final byMappedKey = savedTokens[mappedIpKey];
      if (byMappedKey != null && byMappedKey.isNotEmpty) {
        return SavedKvEntry(key: mappedIpKey, value: byMappedKey);
      }
    }

    final normalized = normalizeIpOrHost(ipAddress);
    if (normalized.isNotEmpty) {
      final byNorm = savedTokens[normalized];
      if (byNorm != null && byNorm.isNotEmpty) {
        return SavedKvEntry(key: normalized, value: byNorm);
      }
    }

    final rawTrim = ipAddress.trim();
    if (rawTrim.isNotEmpty) {
      final byRaw = savedTokens[rawTrim];
      if (byRaw != null && byRaw.isNotEmpty) {
        return SavedKvEntry(key: rawTrim, value: byRaw);
      }
    }

    return null;
  }

  Future<SavedKvEntry?> resolveTokenForIp({
    String? ipKey,
    required String ipAddress,
  }) async {
    final ips = await loadSavedIps();
    final tokens = await loadSavedTokens();
    return matchTokenForIp(
      ipKey: ipKey,
      ipAddress: ipAddress,
      savedIps: ips,
      savedTokens: tokens,
    );
  }

  // ---------------------------------------------------------------------------
  // 4. Last Connection Memory & Unsaved-Token Placeholder-Only Rule
  // ---------------------------------------------------------------------------

  /// Loads the last connected username, IP, port, and ONLY fills [resolvedToken]
  /// if its paired key currently exists inside `savedTokens`.
  Future<LastConnectionSnapshot> loadLastConnection() async {
    final prefs = await _getPrefs();
    final username = prefs.getString(lastUsernameStorageKey) ?? '';
    final ip = prefs.getString(lastUrlStorageKey) ?? '';
    final port = prefs.getInt(lastPortStorageKey) ?? 48731;
    final lastIpKey = prefs.getString(lastIpKeyStorageKey);
    final lastTokenKey = prefs.getString(lastTokenKeyStorageKey);

    final ips = await loadSavedIps();
    final tokens = await loadSavedTokens();

    String resolvedToken = '';
    String? resolvedTokenKey;

    if (lastTokenKey != null && tokens.containsKey(lastTokenKey)) {
      resolvedToken = tokens[lastTokenKey]!;
      resolvedTokenKey = lastTokenKey;
    } else if (ip.isNotEmpty) {
      final matched = matchTokenForIp(
        ipKey: lastIpKey,
        ipAddress: ip,
        savedIps: ips,
        savedTokens: tokens,
      );
      if (matched != null) {
        resolvedToken = matched.value;
        resolvedTokenKey = matched.key;
      }
    }

    final clientId = await getOrCreateClientId();
    return LastConnectionSnapshot(
      username: username,
      ipAddress: ip,
      port: port,
      ipKey: lastIpKey,
      tokenKey: resolvedTokenKey,
      clientId: clientId,
      resolvedToken: resolvedToken,
    );
  }

  /// Records a successful login and determines whether to prompt the user to save
  /// the IP and/or Token into the Key-Value stores.
  /// Crucially, if [token] is NOT in `savedTokens`, we clear any persisted raw token
  /// so the next launch shows Placeholder Only.
  Future<PendingSaveCredentials?> recordSuccessfulConnection({
    required String username,
    required String ipAddress,
    required int port,
    required String token,
    String? selectedIpKey,
    String? selectedTokenKey,
  }) async {
    final prefs = await _getPrefs();
    final cleanIp = ipAddress.trim();
    final cleanToken = token.trim();

    await prefs.setString(lastUsernameStorageKey, username.trim());
    await prefs.setString(lastUrlStorageKey, cleanIp);
    await prefs.setInt(lastPortStorageKey, port);

    final ips = await loadSavedIps();
    final tokens = await loadSavedTokens();

    final existingIpKey = (selectedIpKey != null &&
            ips.containsKey(selectedIpKey) &&
            normalizeIpOrHost(ips[selectedIpKey]!) == normalizeIpOrHost(cleanIp))
        ? selectedIpKey
        : findIpKeyInMap(ips, cleanIp);
    final ipSaved = existingIpKey != null;

    if (existingIpKey != null) {
      await prefs.setString(lastIpKeyStorageKey, existingIpKey);
    } else {
      await prefs.remove(lastIpKeyStorageKey);
    }

    final existingTokenKey = (selectedTokenKey != null &&
            tokens[selectedTokenKey] == cleanToken)
        ? selectedTokenKey
        : findTokenKeyByValue(tokens, cleanToken);
    final tokenSaved = existingTokenKey != null;

    if (existingTokenKey != null) {
      await prefs.setString(lastTokenKeyStorageKey, existingTokenKey);
      await prefs.setString(lastTokenValueStorageKey, cleanToken);
    } else {
      // Unsaved raw token: never auto-fill on next launch (Placeholder Only rule)
      await prefs.remove(lastTokenKeyStorageKey);
      await prefs.remove(lastTokenValueStorageKey);
    }

    if (!ipSaved || !tokenSaved) {
      return PendingSaveCredentials(
        ipValue: cleanIp,
        tokenValue: cleanToken,
        ipAlreadySaved: ipSaved,
        tokenAlreadySaved: tokenSaved,
        existingIpKey: existingIpKey,
        existingTokenKey: existingTokenKey,
      );
    }
    return null;
  }

  /// Persists the user-confirmed [pending] credentials under [keyName] into
  /// `savedIps` and/or `savedTokens` and updates the last paired key memory.
  Future<void> confirmSavePendingCredentials({
    required PendingSaveCredentials pending,
    required String keyName,
  }) async {
    final cleanKey = keyName.trim();
    if (cleanKey.isEmpty) {
      throw ArgumentError('Key name must not be empty');
    }

    final prefs = await _getPrefs();
    if (!pending.ipAlreadySaved) {
      await saveIp(cleanKey, pending.ipValue);
      await prefs.setString(lastIpKeyStorageKey, cleanKey);
    }
    if (!pending.tokenAlreadySaved) {
      await saveToken(cleanKey, pending.tokenValue);
      await prefs.setString(lastTokenKeyStorageKey, cleanKey);
      await prefs.setString(lastTokenValueStorageKey, pending.tokenValue);
    }
  }
}
