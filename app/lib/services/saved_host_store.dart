import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Normalizes a user-entered host, IP address, or URL into a canonical lookup key
/// (e.g. `http://192.168.1.50:48731/` -> `192.168.1.50`, `HTTPS://Home.DDNS.Net/` -> `home.ddns.net`).
String normalizeHostKey(String rawInput) {
  final trimmed = rawInput.trim();
  if (trimmed.isEmpty) return '';

  final withScheme = trimmed.contains('://') ? trimmed : 'http://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri != null && uri.host.isNotEmpty) {
    return uri.host.trim().toLowerCase();
  }

  // Fallback for bare strings without valid URI structure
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

/// Normalizes a stored baseUrl while preserving scheme if explicitly provided.
String normalizeStoredBaseUrl(String rawInput) {
  final trimmed = rawInput.trim().replaceAll(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  return 'http://$trimmed';
}

/// A single Key-Value saved connection record mapping a host/IP to its port, token, and optional label.
class SavedHostEntry {
  final String hostKey;
  final String baseUrl;
  final int port;
  final String token;
  final String label;
  final int lastUsedAtMs;

  const SavedHostEntry({
    required this.hostKey,
    required this.baseUrl,
    required this.port,
    required this.token,
    this.label = '',
    required this.lastUsedAtMs,
  });

  String get displayTitle => label.trim().isNotEmpty ? label.trim() : hostKey;

  String get maskedToken {
    final t = token.trim();
    if (t.isEmpty) return '';
    if (t.length <= 4) return '••••';
    return '••••${t.substring(t.length - 4)}';
  }

  SavedHostEntry copyWith({
    String? hostKey,
    String? baseUrl,
    int? port,
    String? token,
    String? label,
    int? lastUsedAtMs,
  }) {
    return SavedHostEntry(
      hostKey: hostKey ?? this.hostKey,
      baseUrl: baseUrl ?? this.baseUrl,
      port: port ?? this.port,
      token: token ?? this.token,
      label: label ?? this.label,
      lastUsedAtMs: lastUsedAtMs ?? this.lastUsedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'hostKey': hostKey,
        'baseUrl': baseUrl,
        'port': port,
        'token': token,
        'label': label,
        'lastUsedAtMs': lastUsedAtMs,
      };

  factory SavedHostEntry.fromJson(String fallbackKey, Map<String, dynamic> json) {
    final rawBase = (json['baseUrl'] as String?)?.trim() ?? '';
    final rawKey = (json['hostKey'] as String?)?.trim() ?? '';
    final key = normalizeHostKey(rawKey.isNotEmpty ? rawKey : (rawBase.isNotEmpty ? rawBase : fallbackKey));
    final port = (json['port'] as num?)?.toInt() ?? 48731;
    final token = (json['token'] as String?) ?? '';
    final label = (json['label'] as String?)?.trim() ?? '';
    final lastUsed = (json['lastUsedAtMs'] as num?)?.toInt() ?? 0;

    return SavedHostEntry(
      hostKey: key,
      baseUrl: rawBase.isNotEmpty ? rawBase : (key.isNotEmpty ? 'http://$key' : ''),
      port: port > 0 && port <= 65535 ? port : 48731,
      token: token,
      label: label,
      lastUsedAtMs: lastUsed,
    );
  }
}

/// Persistent local Key-Value store (`host/ip -> SavedHostEntry`) backed by SharedPreferences.
class SavedHostStore {
  static const String storageKey = 'cp_remote_saved_hosts_v1';

  final SharedPreferences? _injectedPrefs;

  const SavedHostStore({SharedPreferences? prefs}) : _injectedPrefs = prefs;

  Future<SharedPreferences> _getPrefs() async {
    return _injectedPrefs ?? SharedPreferences.getInstance();
  }

  Future<Map<String, SavedHostEntry>> loadMap() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String, SavedHostEntry>{};
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return <String, SavedHostEntry>{};
      }
      final result = <String, SavedHostEntry>{};
      decoded.forEach((k, value) {
        if (value is Map<String, dynamic>) {
          final entry = SavedHostEntry.fromJson(k, value);
          if (entry.hostKey.isNotEmpty) {
            result[entry.hostKey] = entry;
          }
        }
      });
      return result;
    } catch (_) {
      return <String, SavedHostEntry>{};
    }
  }

  Future<void> _saveMap(Map<String, SavedHostEntry> map) async {
    final prefs = await _getPrefs();
    final serialized = <String, dynamic>{};
    map.forEach((k, v) {
      serialized[k] = v.toJson();
    });
    await prefs.setString(storageKey, jsonEncode(serialized));
  }

  /// Returns all saved hosts sorted by most recently used first.
  Future<List<SavedHostEntry>> loadAllSorted() async {
    final map = await loadMap();
    final list = map.values.toList();
    list.sort((a, b) {
      final cmp = b.lastUsedAtMs.compareTo(a.lastUsedAtMs);
      if (cmp != 0) return cmp;
      return a.hostKey.compareTo(b.hostKey);
    });
    return list;
  }

  /// Looks up a saved host entry by raw IP, hostname, or full URL.
  Future<SavedHostEntry?> getByHost(String rawHostOrUrl) async {
    final key = normalizeHostKey(rawHostOrUrl);
    if (key.isEmpty) return null;
    final map = await loadMap();
    return map[key];
  }

  /// Inserts or updates a saved host record keyed by normalized IP/host.
  /// If [label] is null, preserves any existing label stored for that host.
  Future<SavedHostEntry> upsert({
    required String baseUrl,
    required int port,
    required String token,
    String? label,
    DateTime? now,
  }) async {
    final key = normalizeHostKey(baseUrl);
    if (key.isEmpty) {
      throw ArgumentError('Invalid host or URL: $baseUrl');
    }

    final map = await loadMap();
    final existing = map[key];
    final normalizedUrl = normalizeStoredBaseUrl(baseUrl);
    final safePort = (port > 0 && port <= 65535) ? port : 48731;
    final resolvedLabel = label != null ? label.trim() : (existing?.label ?? '');

    final entry = SavedHostEntry(
      hostKey: key,
      baseUrl: normalizedUrl,
      port: safePort,
      token: token.trim(),
      label: resolvedLabel,
      lastUsedAtMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
    );

    map[key] = entry;
    await _saveMap(map);
    return entry;
  }

  /// Deletes a saved host entry by raw IP, hostname, or URL. Returns true if removed.
  Future<bool> remove(String rawHostOrUrl) async {
    final key = normalizeHostKey(rawHostOrUrl);
    if (key.isEmpty) return false;
    final map = await loadMap();
    final removed = map.remove(key) != null;
    if (removed) {
      await _saveMap(map);
    }
    return removed;
  }

  Future<void> clearAll() async {
    final prefs = await _getPrefs();
    await prefs.remove(storageKey);
  }
}
