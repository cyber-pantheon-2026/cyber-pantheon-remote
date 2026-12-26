import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/remote_models.dart';

class RemoteApiException implements Exception {
  final String code;
  final String message;
  final int? statusCode;

  const RemoteApiException(this.code, this.message, {this.statusCode});

  @override
  String toString() => message;
}

class RemoteApiClient {
  final ServerConfig config;

  const RemoteApiClient(this.config);

  Map<String, String> _headers({
    bool checkUnique = false,
    bool refreshQuota = false,
  }) =>
      {
        'Authorization': 'Bearer ${config.token}',
        'X-Remote-Username': config.username.trim(),
        'Content-Type': 'application/json',
        if (checkUnique) 'X-Remote-Check-Unique': '1',
        if (refreshQuota) 'X-Remote-Refresh-Quota': '1',
      };

  Future<bool> checkHealth() async {
    final uri = Uri.parse('${config.resolvedHttpBase}/health');
    final resp = await http.get(uri).timeout(const Duration(seconds: 6));
    if (resp.statusCode != 200) return false;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['ok'] == true;
  }

  Future<RemoteStatus> fetchStatus({
    bool checkUnique = false,
    bool refreshQuota = false,
  }) async {
    final query = refreshQuota ? '?refreshQuota=1' : '';
    final uri = Uri.parse('${config.resolvedHttpBase}/api/status$query');
    final resp = await http
        .get(
          uri,
          headers: _headers(
            checkUnique: checkUnique,
            refreshQuota: refreshQuota,
          ),
        )
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode == 401) {
      throw const RemoteApiException(
        'UNAUTHORIZED',
        'Access Token 錯誤 (Unauthorized)',
        statusCode: 401,
      );
    }
    if (resp.statusCode == 400) {
      throw const RemoteApiException(
        'USERNAME_REQUIRED',
        '請輸入 Username 才能連線',
        statusCode: 400,
      );
    }
    if (resp.statusCode == 409) {
      throw const RemoteApiException(
        'USERNAME_IN_USE',
        '該 Username 已在線，請更換名稱',
        statusCode: 409,
      );
    }
    if (resp.statusCode != 200) {
      throw RemoteApiException(
        'HTTP_${resp.statusCode}',
        'Server returned HTTP ${resp.statusCode}',
        statusCode: resp.statusCode,
      );
    }
    return RemoteStatus.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<List<ConversationMessage>> fetchMessages(
    String conversationId, {
    int limit = 40,
  }) async {
    final uri = Uri.parse(
      '${config.resolvedHttpBase}/api/conversations/${Uri.encodeComponent(conversationId)}?limit=$limit',
    );
    final resp = await http
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) {
      throw RemoteApiException(
        'HTTP_${resp.statusCode}',
        'Failed to load conversation (HTTP ${resp.statusCode})',
        statusCode: resp.statusCode,
      );
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final raw = (data['messages'] as List<dynamic>?) ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ConversationMessage.fromJson)
        .toList();
  }

  Future<Map<String, dynamic>> sendCommand(
    String conversationId,
    String prompt,
  ) async {
    final uri = Uri.parse(
      '${config.resolvedHttpBase}/api/conversations/${Uri.encodeComponent(conversationId)}/send',
    );
    final resp = await http
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode({'prompt': prompt}),
        )
        .timeout(const Duration(seconds: 12));
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> uploadFiles(
    String conversationId,
    List<PendingAttachment> files, {
    String? prompt,
  }) async {
    final uri = Uri.parse(
      '${config.resolvedHttpBase}/api/conversations/${Uri.encodeComponent(conversationId)}/upload',
    );
    final encodedFiles = files
        .map((f) => {
              'filename': f.filename,
              'mimeType': f.mimeType,
              'contentBase64': base64Encode(f.bytes),
            })
        .toList();
    final resp = await http
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode({
            'files': encodedFiles,
            'prompt': prompt ?? '',
            'dispatch': true,
          }),
        )
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode == 413) {
      throw const RemoteApiException(
        'FILE_TOO_LARGE',
        '檔案超過 15 MB 上限，請壓縮後再上傳',
        statusCode: 413,
      );
    }
    if (resp.statusCode != 200) {
      throw RemoteApiException(
        'UPLOAD_FAILED',
        'Upload failed (HTTP ${resp.statusCode})',
        statusCode: resp.statusCode,
      );
    }
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  WebSocketChannel connectWebSocket() {
    return WebSocketChannel.connect(Uri.parse(config.resolvedWsUrl));
  }
}
