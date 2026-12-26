class ServerConfig {
  final String baseUrl;
  final int port;
  final String token;

  const ServerConfig({
    required this.baseUrl,
    this.port = 48731,
    required this.token,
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
    return '$wsBase/ws?token=${Uri.encodeQueryComponent(token)}';
  }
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
    required this.state,
    this.stepCount,
    this.updatedAt,
    this.usage,
  });

  bool get isWorking => state == 'working';

  factory ConversationItem.fromJson(Map<String, dynamic> json) {
    final u = json['usage'];
    return ConversationItem(
      id: (json['id'] as String?) ?? '',
      shortId: (json['shortId'] as String?) ?? '',
      title: (json['title'] as String?) ?? 'Untitled',
      preview: (json['preview'] as String?) ?? '',
      workspace: (json['workspace'] as String?) ?? 'Default',
      state: (json['state'] as String?) ?? 'idle',
      stepCount: (json['stepCount'] as num?)?.toInt(),
      updatedAt: json['updatedAt'] as String?,
      usage: u is Map<String, dynamic> ? TokenUsage.fromJson(u) : null,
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
  final String activeModel;
  final List<ConversationItem> conversations;

  const RemoteStatus({
    required this.generatedAt,
    required this.hostName,
    required this.totalConversations,
    required this.runningCount,
    required this.idleCount,
    required this.totalTokens,
    required this.cacheReadTokens,
    required this.activeModel,
    required this.conversations,
  });

  factory RemoteStatus.fromJson(Map<String, dynamic> json) {
    final summary = (json['summary'] as Map<String, dynamic>?) ?? const {};
    final quota = (json['quota'] as Map<String, dynamic>?) ?? const {};
    final rawConvs = (json['conversations'] as List<dynamic>?) ?? const [];
    return RemoteStatus(
      generatedAt: (json['generatedAt'] as String?) ?? '',
      hostName: (json['hostName'] as String?) ?? 'Antigravity Host',
      totalConversations: (summary['totalConversations'] as num?)?.toInt() ?? 0,
      runningCount: (summary['runningCount'] as num?)?.toInt() ?? 0,
      idleCount: (summary['idleCount'] as num?)?.toInt() ?? 0,
      totalTokens: (summary['totalTokens'] as num?)?.toInt() ?? 0,
      cacheReadTokens: (summary['totalCacheReadTokens'] as num?)?.toInt() ?? 0,
      activeModel: (quota['activeModel'] as String?) ?? 'gemini-4-neon-high',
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
