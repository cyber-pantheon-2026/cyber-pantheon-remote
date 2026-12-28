import 'dart:typed_data';

class ServerConfig {
  final String baseUrl;
  final int port;
  final String token;
  final String username;
  final String clientId;

  const ServerConfig({
    required this.baseUrl,
    this.port = 48731,
    required this.token,
    required this.username,
    this.clientId = '',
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
    final cidParam = clientId.trim().isNotEmpty
        ? '&clientId=${Uri.encodeQueryComponent(clientId.trim())}'
        : '';
    return '$wsBase/ws?token=${Uri.encodeQueryComponent(token)}'
        '&username=${Uri.encodeQueryComponent(username.trim())}$cidParam';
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

class ImageAttachmentRef {
  final String path;
  final String name;

  const ImageAttachmentRef({
    required this.path,
    required this.name,
  });

  factory ImageAttachmentRef.fromJson(Map<String, dynamic> json) {
    final p = (json['path'] as String?)?.trim() ?? '';
    final rawName = (json['name'] as String?)?.trim();
    return ImageAttachmentRef(
      path: p,
      name: (rawName != null && rawName.isNotEmpty) ? rawName : _basenameOf(p),
    );
  }
}

const Set<String> _supportedImageExts = {'.png', '.jpg', '.jpeg', '.webp', '.gif'};

String _basenameOf(String absPath) {
  final normalized = absPath.replaceAll('\\', '/');
  final idx = normalized.lastIndexOf('/');
  return idx >= 0 && idx + 1 < normalized.length
      ? normalized.substring(idx + 1)
      : normalized;
}

/// Normalizes a candidate image path (supports file:// URLs, #L fragments, percent-encoding).
/// Returns null if it is not a supported absolute image path.
String? normalizeImagePathCandidate(String raw) {
  var cleaned = raw.trim();
  if (cleaned.isEmpty) return null;
  cleaned = cleaned.replaceFirst(RegExp(r'^[<"`\x27]+'), '');
  cleaned = cleaned.replaceFirst(RegExp(r'[>"`\x27.,;:!?)\]}]+$'), '');
  if (cleaned.startsWith('file://')) {
    final uri = Uri.tryParse(cleaned);
    if (uri != null && uri.path.isNotEmpty) {
      cleaned = Uri.decodeFull(uri.path);
    } else {
      cleaned = cleaned.replaceFirst(RegExp(r'^file://'), '');
    }
  }
  cleaned = cleaned.replaceFirst(RegExp(r'[?#].*$'), '');
  try {
    cleaned = Uri.decodeFull(cleaned);
  } catch (_) {
    // Keep raw path if percent decoding fails.
  }
  if (!cleaned.startsWith('/')) return null;
  final dotIdx = cleaned.lastIndexOf('.');
  if (dotIdx < 0) return null;
  final ext = cleaned.substring(dotIdx).toLowerCase();
  if (!_supportedImageExts.contains(ext)) return null;
  return cleaned;
}

/// Extracts unique image references from message text supporting:
/// 1. Markdown links: `[foo.png](file:///abs/path/to/foo.png)`
/// 2. Markdown images: `![alt](/abs/path/to/foo.png)`
/// 3. Bare absolute paths: `/home/.../media_123.jpg` or `file:///media/.../foo.webp`
List<ImageAttachmentRef> extractImageRefsFromText(String text) {
  if (text.trim().isEmpty) return const [];
  final seen = <String>{};
  final refs = <ImageAttachmentRef>[];

  void addCandidate(String rawPath, [String label = '']) {
    final absPath = normalizeImagePathCandidate(rawPath);
    if (absPath == null || !seen.add(absPath)) return;
    final cleanLabel = label.trim();
    refs.add(
      ImageAttachmentRef(
        path: absPath,
        name: cleanLabel.isNotEmpty ? cleanLabel : _basenameOf(absPath),
      ),
    );
  }

  final mdRegex = RegExp(r'!?\[([^\]]*)\]\(([^)\s]+)\)');
  for (final match in mdRegex.allMatches(text)) {
    addCandidate(match.group(2) ?? '', match.group(1) ?? '');
  }

  final pathRegex = RegExp(
    r'(?:file:///[^\s"`\x27<>()\[\]]+|/[^\s"`\x27<>()\[\]]+\.(?:png|jpe?g|webp|gif)(?:[?#][^\s"`\x27<>()\[\]]*)?)',
    caseSensitive: false,
  );
  for (final match in pathRegex.allMatches(text)) {
    addCandidate(match.group(0) ?? '');
  }

  return refs;
}

class ConversationMessage {
  final String role;
  final String text;
  final String? timestamp;
  final List<ImageAttachmentRef> images;

  const ConversationMessage({
    required this.role,
    required this.text,
    this.timestamp,
    this.images = const [],
  });

  factory ConversationMessage.fromJson(Map<String, dynamic> json) {
    final text = (json['text'] as String?) ?? '';
    final merged = <ImageAttachmentRef>[];
    final seen = <String>{};

    final rawImages = json['images'];
    if (rawImages is List) {
      for (final item in rawImages) {
        if (item is Map<String, dynamic>) {
          final parsed = ImageAttachmentRef.fromJson(item);
          final normalized = normalizeImagePathCandidate(parsed.path);
          if (normalized != null && seen.add(normalized)) {
            merged.add(ImageAttachmentRef(path: normalized, name: parsed.name));
          }
        }
      }
    }

    for (final ref in extractImageRefsFromText(text)) {
      if (seen.add(ref.path)) {
        merged.add(ref);
      }
    }

    final rawTs = (json['timestamp'] as String?)?.trim();
    final metaTs = extractMetadataTimestamp(text);

    return ConversationMessage(
      role: (json['role'] as String?) ?? 'event',
      text: text,
      timestamp: (rawTs != null && rawTs.isNotEmpty) ? rawTs : metaTs,
      images: merged,
    );
  }
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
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

/// Returns true for user-authored messages across both Antigravity IDE transcripts
/// (`USER_INPUT`) and standard chat roles (`user`).
bool isUserMessageRole(String role) {
  final r = role.trim().toLowerCase();
  return r == 'user' || r == 'user_input';
}

/// Returns true for noisy internal/system cards (`GENERIC`, `SYSTEM_MESSAGE`, `CHECKPOINT`, etc.)
/// that should be hidden by default in the chat transcript view.
bool isSystemNoiseMessage(ConversationMessage msg) {
  final upper = msg.role.trim().toUpperCase();
  if (upper == 'GENERIC' ||
      upper == 'SYSTEM_MESSAGE' ||
      upper == 'CHECKPOINT' ||
      upper == 'TOOL_RESULT' ||
      upper == 'TOOL_CALL') {
    return true;
  }
  if (upper == 'EVENT') {
    final trimmed = msg.text.trim();
    if (trimmed.startsWith('Created At:') ||
        trimmed.startsWith('Showing binary file') ||
        trimmed.startsWith('The following is a <SYSTEM_MESSAGE>')) {
      return true;
    }
  }
  return false;
}

/// Human-friendly badge label for a chat bubble header.
String displayRoleLabel(ConversationMessage msg) {
  final upper = msg.role.trim().toUpperCase();
  if (upper == 'USER' || upper == 'USER_INPUT') return 'YOU';
  if (upper == 'ASSISTANT' || upper == 'PLANNER_RESPONSE' || upper == 'MODEL') {
    return 'ASSISTANT';
  }
  if (upper == 'GENERIC') return 'GENERIC (SYSTEM)';
  return upper;
}

/// Extracts an ISO timestamp embedded inside `<ADDITIONAL_METADATA>`
/// (`The current local time is: 2026-12-28T15:59:56+08:00.`), if present.
String? extractMetadataTimestamp(String rawText) {
  if (rawText.isEmpty) return null;
  final m = RegExp(
    r'The current local time is:\s*(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)',
    caseSensitive: false,
  ).firstMatch(rawText);
  return m?.group(1);
}

/// Formats a chat message timestamp into a clean, compact muted label:
/// - Same day: `15:59`
/// - Different day: `12/28 15:59`
String formatChatMessageTime(
  String? iso, {
  DateTime? now,
  bool useLocalTime = true,
}) {
  if (iso == null || iso.trim().isEmpty) return '';
  final parsed = DateTime.tryParse(iso.trim());
  if (parsed == null) return '';

  final target = useLocalTime ? parsed.toLocal() : parsed.toUtc();
  final ref = now != null
      ? (useLocalTime ? now.toLocal() : now.toUtc())
      : (useLocalTime ? DateTime.now() : DateTime.now().toUtc());

  final hhmm = '${_twoDigits(target.hour)}:${_twoDigits(target.minute)}';
  final sameDay = target.year == ref.year &&
      target.month == ref.month &&
      target.day == ref.day;
  if (sameDay) return hhmm;
  final mmdd = '${_twoDigits(target.month)}/${_twoDigits(target.day)}';
  return '$mmdd $hhmm';
}

/// Strips internal XML wrappers (`<USER_REQUEST>`, `<ADDITIONAL_METADATA>...</ADDITIONAL_METADATA>`)
/// and injected image-upload / local-time boilerplate from user messages while keeping
/// image thumbnails intact in `msg.images` and leaving assistant explanations untouched.
String cleanDisplayMessageText(ConversationMessage msg) {
  if (!isUserMessageRole(msg.role)) {
    return msg.text.trim();
  }
  var text = msg.text;

  // 1. Remove full or truncated <ADDITIONAL_METADATA> blocks
  text = text.replaceAll(
    RegExp(r'<ADDITIONAL_METADATA>[\s\S]*?</ADDITIONAL_METADATA>', caseSensitive: false),
    '',
  );
  text = text.replaceAll(
    RegExp(r'<ADDITIONAL_METADATA>[\s\S]*$', caseSensitive: false),
    '',
  );

  // 2. Remove <USER_REQUEST> / </USER_REQUEST> wrapper tags anywhere
  text = text.replaceAll(RegExp(r'</?USER_REQUEST>', caseSensitive: false), '');

  // 3. Defensively remove system-injected metadata lines if tags were stripped
  text = text.replaceAll(
    RegExp(r'^\s*The current local time is:[^\n]*\n?', multiLine: true, caseSensitive: false),
    '',
  );
  text = text.replaceAll(
    RegExp(
      r'The user has uploaded \d+ image\(s\):[\s\S]*?(?:You can embed this image[^\n]*\.?|$)',
      caseSensitive: false,
    ),
    '',
  );
  text = text.replaceAll(
    RegExp(r'You can embed this image in an artifact[^\n]*\.?', caseSensitive: false),
    '',
  );
  text = text.replaceAll(
    RegExp(r'^\s*The user has mentioned some items[^\n]*\n?', multiLine: true, caseSensitive: false),
    '',
  );

  // 4. Clean excessive blank lines
  return text.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

/// Converts bare `http://` and `https://` URLs (including those immediately following
/// CJK punctuation like `：` or `（` where GFM autolink does not trigger) into explicit
/// Markdown links `[url](url)`, while preserving fenced code blocks, inline code,
/// and existing Markdown links/autolinks.
String autoLinkBareUrlsForMarkdown(String markdown) {
  if (!markdown.contains('http://') && !markdown.contains('https://')) {
    return markdown;
  }
  final tokenRegex = RegExp(
    r'```[\s\S]*?```'
    r'|`[^`\n]+`'
    r'|!?\[[^\]]*\]\([^)\s]+\)'
    r'|<https?:\/\/[^\s<>]+>'
    r'|(https?:\/\/[^\s<>()\[\]"`\x27\u3000-\u303F\uFF00-\uFFEF]+)',
  );

  return markdown.replaceAllMapped(tokenRegex, (m) {
    final bareUrl = m.group(1);
    if (bareUrl == null) {
      // Matched code block, inline code, or already-formatted link -> keep untouched
      return m.group(0)!;
    }
    var url = bareUrl;
    var trailing = '';
    while (url.isNotEmpty && '.,;:!?'.contains(url[url.length - 1])) {
      trailing = url[url.length - 1] + trailing;
      url = url.substring(0, url.length - 1);
    }
    if (url.isEmpty) return bareUrl;
    return '[$url]($url)$trailing';
  });
}

/// Produces a compact plain-text 1-2 line preview when a message card is folded.
String summarizeForFold(String text, {int maxChars = 140}) {
  var plain = text
      .replaceAll(RegExp(r'```[\s\S]*?```'), ' [code] ')
      .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]+\)'), (m) => m.group(1) ?? '')
      .replaceAll(RegExp(r'[#*_`>]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (plain.length > maxChars) {
    plain = '${plain.substring(0, maxChars - 1)}…';
  }
  return plain.isEmpty ? '(空訊息)' : plain;
}
