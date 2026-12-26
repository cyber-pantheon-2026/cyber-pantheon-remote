import 'package:flutter_test/flutter_test.dart';
import 'package:cyber_pantheon_remote_app/main.dart';
import 'package:cyber_pantheon_remote_app/models/remote_models.dart';

void main() {
  test('ServerConfig resolves LAN IP, DDNS, and username query cleanly', () {
    const lan = ServerConfig(
      baseUrl: 'http://192.168.0.133',
      port: 48731,
      token: 'secret-token',
      username: 'MasterPhone',
    );
    expect(lan.resolvedHttpBase, 'http://192.168.0.133:48731');
    expect(
      lan.resolvedWsUrl,
      'ws://192.168.0.133:48731/ws?token=secret-token&username=MasterPhone',
    );

    const ddns = ServerConfig(
      baseUrl: 'http://home.ddns.example:54321/',
      port: 48731,
      token: 'abc+123',
      username: 'Elly Phone',
    );
    expect(ddns.resolvedHttpBase, 'http://home.ddns.example:54321');
    expect(
      ddns.resolvedWsUrl,
      'ws://home.ddns.example:54321/ws?token=abc%2B123&username=Elly%20Phone',
    );
  });

  test('RemoteStatus.fromJson parses pinned, projectName, summary, and relative time', () {
    final status = RemoteStatus.fromJson({
      'generatedAt': '2026-12-26T00:00:00Z',
      'hostName': 'dev-box',
      'connectedClients': 2,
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
          'title': 'Orchestrator',
          'preview': 'Coordinating Wave 4',
          'workspace': 'VideoIdea',
          'projectName': 'cyber_pantheon',
          'pinned': true,
          'state': 'working',
          'updatedAt': '2026-12-26T00:00:00Z',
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
    expect(status.connectedClients, 2);
    expect(formatTokens(status.totalTokens), '1.25M');
    expect(status.conversations.length, 1);
    expect(status.conversations.first.pinned, isTrue);
    expect(status.conversations.first.projectName, 'cyber_pantheon');
    expect(
      formatRelativeTime(
        '2026-12-26T00:00:00Z',
        now: DateTime.utc(2026, 12, 26, 0, 13, 0),
      ),
      '13m',
    );
  });

  testWidgets('CyberPantheonRemoteApp renders cleanly', (tester) async {
    await tester.pumpWidget(const CyberPantheonRemoteApp());
    expect(find.byType(CyberPantheonRemoteApp), findsOneWidget);
  });
}
