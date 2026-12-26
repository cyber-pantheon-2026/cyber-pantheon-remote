import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/remote_models.dart';

class RemoteApiClient {
  final ServerConfig config;

  const RemoteApiClient(this.config);

  Map<String, String> get _authHeaders => {
        'Authorization': 'Bearer ${config.token}',
        'Content-Type': 'application/json',
      };

  Future<bool> checkHealth() async {
    final uri = Uri.parse('${config.resolvedHttpBase}/health');
    final resp = await http.get(uri).timeout(const Duration(seconds: 6));
    if (resp.statusCode != 200) return false;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['ok'] == true;
  }

  Future<RemoteStatus> fetchStatus() async {
    final uri = Uri.parse('${config.resolvedHttpBase}/api/status');
    final resp = await http
        .get(uri, headers: _authHeaders)
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode == 401) {
      throw Exception('Unauthorized: invalid access token');
    }
    if (resp.statusCode != 200) {
      throw Exception('Server returned HTTP ${resp.statusCode}');
    }
    return RemoteStatus.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<List<ConversationMessage>> fetchMessages(String conversationId,
      {int limit = 25}) async {
    final uri = Uri.parse(
      '${config.resolvedHttpBase}/api/conversations/${Uri.encodeComponent(conversationId)}?limit=$limit',
    );
    final resp = await http
        .get(uri, headers: _authHeaders)
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) {
      throw Exception('Failed to load conversation (HTTP ${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final raw = (data['messages'] as List<dynamic>?) ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ConversationMessage.fromJson)
        .toList();
  }

  Future<Map<String, dynamic>> sendCommand(
      String conversationId, String prompt) async {
    final uri = Uri.parse(
      '${config.resolvedHttpBase}/api/conversations/${Uri.encodeComponent(conversationId)}/send',
    );
    final resp = await http
        .post(
          uri,
          headers: _authHeaders,
          body: jsonEncode({'prompt': prompt}),
        )
        .timeout(const Duration(seconds: 12));
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  WebSocketChannel connectWebSocket() {
    return WebSocketChannel.connect(Uri.parse(config.resolvedWsUrl));
  }
}
