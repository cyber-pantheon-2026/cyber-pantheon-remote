import 'dart:convert';
import 'dart:io';

/// Returns true if [ip] is an RFC1918 private LAN IPv4 address
/// (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`).
bool isPrivateLanIpv4(String ip) {
  final parts = ip.trim().split('.');
  if (parts.length != 4) return false;
  final octets = <int>[];
  for (final p in parts) {
    final v = int.tryParse(p);
    if (v == null || v < 0 || v > 255) return false;
    octets.add(v);
  }
  final a = octets[0];
  final b = octets[1];
  if (a == 10) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  return false;
}

/// Extracts the `/24` subnet prefix (first 3 octets, e.g. `192.168.1`) from a valid IPv4 address.
String? extractIpv4SubnetPrefix(String ip) {
  final parts = ip.trim().split('.');
  if (parts.length != 4) return null;
  for (final p in parts) {
    final v = int.tryParse(p);
    if (v == null || v < 0 || v > 255) return null;
  }
  return '${parts[0]}.${parts[1]}.${parts[2]}';
}

/// Generates all `/24` unicast host targets (`.1` through `.254`) for [localIp]'s subnet.
List<String> buildSlash24Targets(String localIp, {bool includeSelf = false}) {
  final prefix = extractIpv4SubnetPrefix(localIp);
  if (prefix == null) return const [];
  final self = localIp.trim();
  final targets = <String>[];
  for (var last = 1; last <= 254; last++) {
    final candidate = '$prefix.$last';
    if (!includeSelf && candidate == self) continue;
    targets.add(candidate);
  }
  return targets;
}

/// Compares two IPv4 strings numerically octet-by-octet.
int compareIpv4Strings(String a, String b) {
  final pa = a.split('.');
  final pb = b.split('.');
  if (pa.length != 4 || pb.length != 4) return a.compareTo(b);
  for (var i = 0; i < 4; i++) {
    final va = int.tryParse(pa[i]) ?? 0;
    final vb = int.tryParse(pb[i]) ?? 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

/// Heuristic priority for selecting the Wi-Fi / LAN interface over cellular or VPN tunnels.
int interfacePriorityScore(String name) {
  final lower = name.trim().toLowerCase();
  if (lower.startsWith('rmnet') ||
      lower.startsWith('ccmni') ||
      lower.startsWith('pdp_ip') ||
      lower.startsWith('tun') ||
      lower.startsWith('utun') ||
      lower.startsWith('wg') ||
      lower.startsWith('tailscale') ||
      lower.startsWith('docker') ||
      lower.startsWith('br-') ||
      lower.startsWith('veth') ||
      lower.startsWith('virbr')) {
    return -100;
  }
  if (lower.startsWith('wlan') || lower == 'en0' || lower.startsWith('wifi') || lower.startsWith('wi-fi')) {
    return 100;
  }
  if (lower.startsWith('eth') || lower.startsWith('en')) {
    return 50;
  }
  return 10;
}

/// Picks the best private LAN IPv4 candidate from a list of `(interfaceName, ip)` pairs.
DetectedSubnet? selectBestPrivateSubnet(List<InterfaceAddressCandidate> candidates) {
  final valid = candidates.where((c) => isPrivateLanIpv4(c.ip)).toList();
  if (valid.isEmpty) return null;

  valid.sort((a, b) {
    final scoreDiff = interfacePriorityScore(b.interfaceName)
        .compareTo(interfacePriorityScore(a.interfaceName));
    if (scoreDiff != 0) return scoreDiff;
    return compareIpv4Strings(a.ip, b.ip);
  });

  final best = valid.first;
  if (interfacePriorityScore(best.interfaceName) < 0) {
    return null;
  }
  final prefix = extractIpv4SubnetPrefix(best.ip);
  if (prefix == null) return null;
  return DetectedSubnet(
    localIp: best.ip,
    subnetPrefix: prefix,
    interfaceName: best.interfaceName,
  );
}

class InterfaceAddressCandidate {
  final String interfaceName;
  final String ip;

  const InterfaceAddressCandidate({
    required this.interfaceName,
    required this.ip,
  });
}

class DetectedSubnet {
  final String localIp;
  final String subnetPrefix;
  final String interfaceName;

  const DetectedSubnet({
    required this.localIp,
    required this.subnetPrefix,
    required this.interfaceName,
  });

  String get cidrLabel => '$subnetPrefix.0/24';
}

class LanHostResult {
  final String ip;
  final int port;
  final bool isRemoteServer;
  final bool isActiveHost;
  final String? serverVersion;
  final int? wsClients;
  final int latencyMs;

  const LanHostResult({
    required this.ip,
    required this.port,
    required this.isRemoteServer,
    this.isActiveHost = true,
    this.serverVersion,
    this.wsClients,
    this.latencyMs = 0,
  });
}

/// Orders Remote Servers first, then fastest latency, then numeric IPv4 order.
int compareLanHostResults(LanHostResult a, LanHostResult b) {
  if (a.isRemoteServer != b.isRemoteServer) {
    return a.isRemoteServer ? -1 : 1;
  }
  final latCmp = a.latencyMs.compareTo(b.latencyMs);
  if (latCmp != 0) return latCmp;
  return compareIpv4Strings(a.ip, b.ip);
}

class LanScanProgress {
  final int scanned;
  final int total;
  final String subnetPrefix;
  final String localIp;
  final List<LanHostResult> results;

  const LanScanProgress({
    required this.scanned,
    required this.total,
    required this.subnetPrefix,
    required this.localIp,
    required this.results,
  });

  double get fraction => total > 0 ? (scanned / total).clamp(0.0, 1.0) : 0.0;

  int get remoteServerCount => results.where((r) => r.isRemoteServer).length;
}

class LanScanCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class LanScanException implements Exception {
  final String code;
  final String message;

  const LanScanException(this.code, this.message);

  @override
  String toString() => message;
}

typedef InterfaceCandidatesProvider = Future<List<InterfaceAddressCandidate>> Function();
typedef HostProbeFn = Future<LanHostResult?> Function(
  String ip,
  int port,
  Duration timeout,
  bool includeOtherActiveHosts,
);

/// Checks if a [SocketException] indicates an active peer actively rejecting the TCP connection
/// (TCP RST / ECONNREFUSED), which proves the LAN host is online even when the target port is closed.
bool isConnectionRefusedError(Object err) {
  if (err is! SocketException) return false;
  final osCode = err.osError?.errorCode;
  // Linux: 111 (ECONNREFUSED), macOS/iOS: 61, Windows: 10061
  if (osCode == 111 || osCode == 61 || osCode == 10061) return true;
  final msg = '${err.message} ${err.osError?.message ?? ''}'.toLowerCase();
  return msg.contains('connection refused');
}

class LanScannerService {
  final InterfaceCandidatesProvider _interfaceProvider;
  final HostProbeFn _hostProbe;

  const LanScannerService({
    InterfaceCandidatesProvider? interfaceProvider,
    HostProbeFn? hostProbe,
  })  : _interfaceProvider = interfaceProvider ?? _defaultInterfaceCandidates,
        _hostProbe = hostProbe ?? _defaultHostProbe;

  static Future<List<InterfaceAddressCandidate>> _defaultInterfaceCandidates() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final result = <InterfaceAddressCandidate>[];
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (addr.type == InternetAddressType.IPv4) {
          result.add(
            InterfaceAddressCandidate(
              interfaceName: iface.name,
              ip: addr.address,
            ),
          );
        }
      }
    }
    return result;
  }

  static Future<LanHostResult?> _defaultHostProbe(
    String ip,
    int port,
    Duration timeout,
    bool includeOtherActiveHosts,
  ) async {
    final sw = Stopwatch()..start();
    try {
      final socket = await Socket.connect(ip, port, timeout: timeout);
      sw.stop();
      socket.destroy();

      // Target port is open — check whether it is a Cyber Pantheon Remote Server via /health
      final health = await _checkRemoteHealth(ip, port, const Duration(milliseconds: 650));
      if (health != null) {
        return LanHostResult(
          ip: ip,
          port: port,
          isRemoteServer: true,
          isActiveHost: true,
          serverVersion: health.version,
          wsClients: health.wsClients,
          latencyMs: sw.elapsedMilliseconds,
        );
      }

      if (includeOtherActiveHosts) {
        return LanHostResult(
          ip: ip,
          port: port,
          isRemoteServer: false,
          isActiveHost: true,
          latencyMs: sw.elapsedMilliseconds,
        );
      }
      return null;
    } on SocketException catch (err) {
      sw.stop();
      if (includeOtherActiveHosts && isConnectionRefusedError(err)) {
        return LanHostResult(
          ip: ip,
          port: port,
          isRemoteServer: false,
          isActiveHost: true,
          latencyMs: sw.elapsedMilliseconds,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<_RemoteHealthInfo?> _checkRemoteHealth(
    String ip,
    int port,
    Duration timeout,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(Uri.parse('http://$ip:$port/health')).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join().timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['ok'] != true) return null;
      final service = (decoded['service'] as String?) ?? '';
      if (service.isNotEmpty && service != 'cyber-pantheon-remote') {
        return null;
      }
      return _RemoteHealthInfo(
        version: decoded['version'] as String?,
        wsClients: (decoded['wsClients'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Detects the active local Wi-Fi / LAN `/24` subnet via `NetworkInterface.list()`.
  Future<DetectedSubnet?> detectLocalSubnet() async {
    try {
      final candidates = await _interfaceProvider();
      return selectBestPrivateSubnet(candidates);
    } catch (_) {
      return null;
    }
  }

  /// Scans the local `/24` subnet in concurrent batches without blocking the UI thread.
  Future<List<LanHostResult>> scanSubnet({
    required int port,
    String? overrideLocalIp,
    int batchSize = 28,
    Duration timeout = const Duration(milliseconds: 420),
    bool includeOtherActiveHosts = true,
    LanScanCancellationToken? cancelToken,
    void Function(LanScanProgress progress)? onProgress,
  }) async {
    final safePort = (port > 0 && port <= 65535) ? port : 48731;
    final safeBatch = batchSize.clamp(1, 64);

    DetectedSubnet? subnet;
    if (overrideLocalIp != null && overrideLocalIp.trim().isNotEmpty) {
      final prefix = extractIpv4SubnetPrefix(overrideLocalIp.trim());
      if (prefix != null) {
        subnet = DetectedSubnet(
          localIp: overrideLocalIp.trim(),
          subnetPrefix: prefix,
          interfaceName: 'manual',
        );
      }
    } else {
      subnet = await detectLocalSubnet();
    }

    if (subnet == null) {
      throw const LanScanException(
        'NO_WIFI_SUBNET',
        '未偵測到區域網路 (Wi-Fi) IPv4 網段，請確認手機已連上與電腦相同的 Wi-Fi。',
      );
    }

    final targets = buildSlash24Targets(subnet.localIp);
    final found = <LanHostResult>[];
    var scanned = 0;

    onProgress?.call(
      LanScanProgress(
        scanned: 0,
        total: targets.length,
        subnetPrefix: subnet.subnetPrefix,
        localIp: subnet.localIp,
        results: const [],
      ),
    );

    for (var i = 0; i < targets.length; i += safeBatch) {
      if (cancelToken?.isCancelled == true) break;
      final end = (i + safeBatch < targets.length) ? i + safeBatch : targets.length;
      final batch = targets.sublist(i, end);

      final batchResults = await Future.wait<LanHostResult?>(
        batch.map(
          (ip) => _hostProbe(ip, safePort, timeout, includeOtherActiveHosts),
        ),
      );

      for (final r in batchResults) {
        if (r != null) {
          found.add(r);
        }
      }
      scanned += batch.length;
      found.sort(compareLanHostResults);

      onProgress?.call(
        LanScanProgress(
          scanned: scanned,
          total: targets.length,
          subnetPrefix: subnet.subnetPrefix,
          localIp: subnet.localIp,
          results: List<LanHostResult>.unmodifiable(found),
        ),
      );
    }

    found.sort(compareLanHostResults);
    return List<LanHostResult>.unmodifiable(found);
  }
}

class _RemoteHealthInfo {
  final String? version;
  final int? wsClients;

  const _RemoteHealthInfo({this.version, this.wsClients});
}
