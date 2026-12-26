import 'dart:typed_data';

class ServerConfig {
  final String baseUrl;
  final int port;
  final String token;
  final String username;

  const ServerConfig({
    required this.baseUrl,
    this.port = 48731,
    required this.token,
    required this.username,
  });

  /// Builds normalized HTTP(S) base URL. If [baseUrl] already includes an explicit port
  /// or uses https:// (e.g. reverse-proxied DDNS), keeps it cleanly without duplicating :48731.
  String get resolvedHttpBase {
    final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed.contains('://') ? trimmed : 'http://$trimmed');
    if (uri == null) return 'http://127.0.0.1:$port';
    if (uri.hasPort || uri.scheme == 'https') {
      return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    }
    return '${uri.scheme}://${uri.host}:$port';
  }

  String get resolvedWsUrl {
    final httpBase = resolvedHttpBase;
    final wsBase = httpBase.startsWith('https://')
        ? httpBase.replaceFirst('https://', 'wss://')
        : httpBase.replaceFirst('http://', 'ws://');
    return '$wsBase/ws?token=${Uri.encodeQueryComponent(token)}'
        '&username=${Uri.encodeQueryComponent(username.trim())}';
  }
}

class PendingAttachment {
  final String filename;
  final Uint8List bytes;
  final String mimeType;
  final bool isImage;

  const PendingAttachment({
    required this.filename,
    required this.bytes,
    required this.mimeType,
    required this.isImage,
  });
}

class TokenUsage {
  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int totalTokens;
  final int turns;
  final String? model;

  const TokenUsage({
    required this.inputTokens,
    required this.outputTokens,
    required this.cacheReadTokens,
    required this.totalTokens,
    required this.turns,
    this.model,
  });

  factory TokenUsage.fromJson(Map<String, dynamic> json) {
    return TokenUsage(
      inputTokens: (json['inputTokens'] as num?)?.toInt() ?? 0,
      outputTokens: (json['outputTokens'] as num?)?.toInt() ?? 0,
      cacheReadTokens: (json['cacheReadTokens'] as num?)?.toInt() ?? 0,
      totalTokens: (json['totalTokens'] as num?)?.toInt() ?? 0,
      turns: (json['turns'] as num?)?.toInt() ?? 0,
      model: json['model'] as String?,
    );
  }
}

class ConversationItem {
  final String id;
  final String shortId;
  final String title;
  final String preview;
  final String workspace;
  final String projectId;
  final String projectName;
  final bool pinned;
  final String state; // 'working' | 'idle'
  final int? stepCount;
  final String? updatedAt;
  final TokenUsage? usage;

  const ConversationItem({
    required this.id,
    required this.shortId,
    required this.title,
    required this.preview,
    required this.workspace,
    this.projectId = '',
    String? projectName,
    this.pinned = false,
    required this.state,
    this.stepCount,
    this.updatedAt,
    this.usage,
  }) : projectName = projectName ?? workspace;

  bool get isWorking => state == 'working';

  factory ConversationItem.fromJson(Map<String, dynamic> json) {
    final u = json['usage'];
    final ws = (json['workspace'] as String?) ?? 'Default';
    final rawProj = (json['projectName'] as String?)?.trim();
    return ConversationItem(
      id: (json['id'] as String?) ?? '',
      shortId: (json['shortId'] as String?) ?? '',
      title: (json['title'] as String?) ?? 'Untitled',
      preview: (json['preview'] as String?) ?? '',
      workspace: ws,
      projectId: (json['projectId'] as String?) ?? '',
      projectName: (rawProj != null && rawProj.isNotEmpty) ? rawProj : ws,
      pinned: json['pinned'] == true || json['pinned'] == 1,
      state: (json['state'] as String?) ?? 'idle',
      stepCount: (json['stepCount'] as num?)?.toInt(),
      updatedAt: json['updatedAt'] as String?,
      usage: u is Map<String, dynamic> ? TokenUsage.fromJson(u) : null,
    );
  }
}

class QuotaWindow {
  final double remainingFraction;
  final int remainingPercent;
  final String? resetTime;

  const QuotaWindow({
    required this.remainingFraction,
    required this.remainingPercent,
    this.resetTime,
  });

  factory QuotaWindow.fromJson(Map<String, dynamic> json) {
    final rawFrac = (json['remainingFraction'] as num?)?.toDouble() ??
        (json['remaining_fraction'] as num?)?.toDouble();
    final rawPct = (json['remainingPercent'] as num?)?.toInt();
    final frac = (rawFrac ?? ((rawPct ?? 0) / 100.0)).clamp(0.0, 1.0);
    final pct = rawPct != null ? rawPct.clamp(0, 100) : (frac * 100).round();
    final rawReset = (json['resetTime'] ?? json['reset_time']) as String?;
    return QuotaWindow(
      remainingFraction: frac,
      remainingPercent: pct,
      resetTime: (rawReset != null && rawReset.trim().isNotEmpty)
          ? rawReset.trim()
          : null,
    );
  }
}

class QuotaGroup {
  final String label;
  final QuotaWindow? fiveHour;
  final QuotaWindow? weekly;

  const QuotaGroup({
    required this.label,
    this.fiveHour,
    this.weekly,
  });

  factory QuotaGroup.fromJson(Map<String, dynamic> json, {required String fallbackLabel}) {
    final raw5h = json['fiveHour'];
    final rawWk = json['weekly'];
    return QuotaGroup(
      label: (json['label'] as String?)?.trim().isNotEmpty == true
          ? (json['label'] as String).trim()
          : fallbackLabel,
      fiveHour: raw5h is Map<String, dynamic> ? QuotaWindow.fromJson(raw5h) : null,
      weekly: rawWk is Map<String, dynamic> ? QuotaWindow.fromJson(rawWk) : null,
    );
  }
}

class LiveQuotaInfo {
  final bool available;
  final String source;
  final String? reason;
  final String? fetchedAt;
  final QuotaGroup? gemini;
  final QuotaGroup? other;

  const LiveQuotaInfo({
    required this.available,
    this.source = 'agy_cli',
    this.reason,
    this.fetchedAt,
    this.gemini,
    this.other,
  });

  factory LiveQuotaInfo.fromJson(Map<String, dynamic> json) {
    final rawGem = json['gemini'];
    final rawOther = json['other'];
    return LiveQuotaInfo(
      available: json['available'] == true,
      source: (json['source'] as String?) ?? 'agy_cli',
      reason: json['reason'] as String?,
      fetchedAt: json['fetchedAt'] as String?,
      gemini: rawGem is Map<String, dynamic>
          ? QuotaGroup.fromJson(rawGem, fallbackLabel: 'GEMINI')
          : null,
      other: rawOther is Map<String, dynamic>
          ? QuotaGroup.fromJson(rawOther, fallbackLabel: 'OTHER')
          : null,
    );
  }
}

class RemoteStatus {
  final String generatedAt;
  final String hostName;
  final int totalConversations;
  final int runningCount;
  final int idleCount;
  final int totalTokens;
  final int cacheReadTokens;
  final int connectedClients;
  final String activeModel;
  final LiveQuotaInfo? liveQuota;
  final List<ConversationItem> conversations;

  const RemoteStatus({
    required this.generatedAt,
    required this.hostName,
    required this.totalConversations,
    required this.runningCount,
    required this.idleCount,
    required this.totalTokens,
    required this.cacheReadTokens,
    this.connectedClients = 0,
    required this.activeModel,
    this.liveQuota,
    required this.conversations,
  });

  factory RemoteStatus.fromJson(Map<String, dynamic> json) {
    final summary = (json['summary'] as Map<String, dynamic>?) ?? const {};
    final quota = (json['quota'] as Map<String, dynamic>?) ?? const {};
    final rawLive = quota['live'];
    final rawConvs = (json['conversations'] as List<dynamic>?) ?? const [];
    return RemoteStatus(
      generatedAt: (json['generatedAt'] as String?) ?? '',
      hostName: (json['hostName'] as String?) ?? 'Antigravity Host',
      totalConversations: (summary['totalConversations'] as num?)?.toInt() ?? 0,
      runningCount: (summary['runningCount'] as num?)?.toInt() ?? 0,
      idleCount: (summary['idleCount'] as num?)?.toInt() ?? 0,
      totalTokens: (summary['totalTokens'] as num?)?.toInt() ?? 0,
      cacheReadTokens: (summary['totalCacheReadTokens'] as num?)?.toInt() ?? 0,
      connectedClients: (json['connectedClients'] as num?)?.toInt() ?? 0,
      activeModel: (quota['activeModel'] as String?) ?? 'gemini-4-neon-high',
      liveQuota: rawLive is Map<String, dynamic>
          ? LiveQuotaInfo.fromJson(rawLive)
          : null,
      conversations: rawConvs
          .whereType<Map<String, dynamic>>()
          .map(ConversationItem.fromJson)
          .toList(),
    );
  }
}

class ConversationMessage {
  final String role;
  final String text;
  final String? timestamp;

  const ConversationMessage({
    required this.role,
    required this.text,
    this.timestamp,
  });

  factory ConversationMessage.fromJson(Map<String, dynamic> json) {
    return ConversationMessage(
      role: (json['role'] as String?) ?? 'event',
      text: (json['text'] as String?) ?? '',
      timestamp: json['timestamp'] as String?,
    );
  }
}

String formatTokens(int n) {
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(2)}M';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
  return '$n';
}

String formatRelativeTime(String? iso, {DateTime? now}) {
  if (iso == null || iso.trim().isEmpty) return '';
  final parsed = DateTime.tryParse(iso.trim());
  if (parsed == null) return '';
  final diff = (now ?? DateTime.now().toUtc()).difference(parsed.toUtc());
  if (diff.isNegative || diff.inSeconds < 60) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 30) return '${diff.inDays}d';
  return '${(diff.inDays / 30).floor()}mo';
}

String _twoDigits(int v) => v.toString().padLeft(2, '0');

/// Formats a quota reset ISO timestamp into a compact countdown + clock string:
/// - null/empty -> "Not started"
/// - >= 1 day   -> "6d 3h (01/01, 19:57)"
/// - < 1 day    -> "4h 44m (21:26)"
String formatQuotaReset(
  String? iso, {
  DateTime? now,
  bool useLocalTime = true,
}) {
  if (iso == null || iso.trim().isEmpty) return 'Not started';
  final parsed = DateTime.tryParse(iso.trim());
  if (parsed == null) return 'Not started';

  final target = useLocalTime ? parsed.toLocal() : parsed.toUtc();
  final ref = now != null
      ? (useLocalTime ? now.toLocal() : now.toUtc())
      : (useLocalTime ? DateTime.now() : DateTime.now().toUtc());

  final diff = target.difference(ref);
  if (diff.isNegative || diff.inSeconds <= 0) return 'Refreshing...';

  final hhmm = '${_twoDigits(target.hour)}:${_twoDigits(target.minute)}';
  if (diff.inDays >= 1) {
    final days = diff.inDays;
    final hours = diff.inHours % 24;
    final mmdd = '${_twoDigits(target.month)}/${_twoDigits(target.day)}';
    return '${days}d ${hours}h ($mmdd, $hhmm)';
  }
  final hours = diff.inHours;
  final mins = diff.inMinutes % 60;
  if (hours > 0) {
    return '${hours}h ${mins}m ($hhmm)';
  }
  return '${mins}m ($hhmm)';
}
