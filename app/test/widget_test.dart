import 'package:flutter_test/flutter_test.dart';
import 'package:cyber_pantheon_remote_app/main.dart';
import 'package:cyber_pantheon_remote_app/models/remote_models.dart';

void main() {
  test('ServerConfig resolves LAN IP and DDNS / Router Port-Forwarded URLs cleanly', () {
    const lan = ServerConfig(
      baseUrl: 'http://192.168.0.133',
      port: 48731,
      token: 'secret-token',
    );
    expect(lan.resolvedHttpBase, 'http://192.168.0.133:48731');
    expect(lan.resolvedWsUrl, 'ws://192.168.0.133:48731/ws?token=secret-token');

    const ddns = ServerConfig(
      baseUrl: 'http://home.ddns.example:54321/',
      port: 48731,
      token: 'abc+123',
    );
    expect(ddns.resolvedHttpBase, 'http://home.ddns.example:54321');
    expect(
      ddns.resolvedWsUrl,
      'ws://home.ddns.example:54321/ws?token=abc%2B123',
    );
  });

  test('RemoteStatus.fromJson parses summary, quota, and conversations', () {
    final status = RemoteStatus.fromJson({
      'generatedAt': '2026-12-26T00:00:00Z',
      'hostName': 'dev-box',
      'summary': {
        'totalConversations': 2,
        'runningCount': 1,
        'idleCount': 1,
        'totalTokens': 1250000,
        'totalCacheReadTokens': 420000,
      },
      'quota': {'activeModel': 'gemini-4-neon-high'},
      'conversations': [
        {
          'id': 'conv-1',
          'shortId': 'conv-1',
          'title': 'Wave 4 Remote Control',
          'preview': 'Building Flutter app',
          'workspace': 'VideoIdea',
          'state': 'working',
          'usage': {
            'inputTokens': 1000,
            'outputTokens': 500,
            'cacheReadTokens': 200,
            'totalTokens': 1500,
            'turns': 3,
          },
        },
      ],
    });

    expect(status.hostName, 'dev-box');
    expect(status.runningCount, 1);
    expect(formatTokens(status.totalTokens), '1.25M');
    expect(status.conversations.length, 1);
    expect(status.conversations.first.isWorking, isTrue);
  });

  testWidgets('CyberPantheonRemoteApp renders cleanly', (tester) async {
    await tester.pumpWidget(const CyberPantheonRemoteApp());
    expect(find.byType(CyberPantheonRemoteApp), findsOneWidget);
  });
}
