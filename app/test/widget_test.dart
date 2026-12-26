import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cyber_pantheon_remote_app/main.dart';
import 'package:cyber_pantheon_remote_app/models/remote_models.dart';
import 'package:cyber_pantheon_remote_app/widgets/live_quota_card.dart';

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
      'ws://home.ddns.example:54321/ws?token=abc%2B123&username=Elly+Phone',
    );
  });

  test('RemoteStatus.fromJson parses pinned, projectName, summary, live quota, and reset formatting', () {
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
      'quota': {
        'activeModel': 'gemini-4-neon-high',
        'live': {
          'available': true,
          'source': 'agy_cli',
          'fetchedAt': '2026-12-26T16:42:00Z',
          'gemini': {
            'label': 'GEMINI',
            'fiveHour': {
              'remainingFraction': 0.93,
              'remainingPercent': 93,
              'resetTime': '2026-12-26T21:26:00Z',
            },
            'weekly': {
              'remainingFraction': 0.84,
              'remainingPercent': 84,
              'resetTime': '2027-01-01T19:57:00Z',
            },
          },
          'other': {
            'label': 'OTHER',
            'fiveHour': {
              'remainingFraction': 1.0,
              'remainingPercent': 100,
              'resetTime': null,
            },
            'weekly': {
              'remainingFraction': 1.0,
              'remainingPercent': 100,
              'resetTime': null,
            },
          },
        },
      },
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
    expect(status.liveQuota, isNotNull);
    expect(status.liveQuota!.available, isTrue);
    expect(status.liveQuota!.gemini?.fiveHour?.remainingPercent, 93);
    expect(status.liveQuota!.gemini?.weekly?.remainingPercent, 84);
    expect(status.liveQuota!.other?.fiveHour?.remainingPercent, 100);
    expect(status.liveQuota!.other?.fiveHour?.resetTime, isNull);

    final refNow = DateTime.utc(2026, 12, 26, 16, 42);
    expect(
      formatQuotaReset('2026-12-26T21:26:00Z', now: refNow, useLocalTime: false),
      '4h 44m (21:26)',
    );
    expect(
      formatQuotaReset('2027-01-01T19:57:00Z', now: refNow, useLocalTime: false),
      '6d 3h (01/01, 19:57)',
    );
    expect(formatQuotaReset(null, now: refNow, useLocalTime: false), 'Not started');
    expect(
      formatRelativeTime(
        '2026-12-26T00:00:00Z',
        now: DateTime.utc(2026, 12, 26, 0, 13, 0),
      ),
      '13m',
    );
  });

  testWidgets('LiveQuotaCard renders dual-column Gemini/Other 5h & Weekly quotas', (tester) async {
    final now = DateTime.utc(2026, 12, 26, 16, 42);
    const quota = LiveQuotaInfo(
      available: true,
      fetchedAt: '2026-12-26T16:42:00Z',
      gemini: QuotaGroup(
        label: 'GEMINI',
        fiveHour: QuotaWindow(
          remainingFraction: 0.93,
          remainingPercent: 93,
          resetTime: '2026-12-26T21:26:00Z',
        ),
        weekly: QuotaWindow(
          remainingFraction: 0.84,
          remainingPercent: 84,
          resetTime: '2027-01-01T19:57:00Z',
        ),
      ),
      other: QuotaGroup(
        label: 'OTHER',
        fiveHour: QuotaWindow(remainingFraction: 1.0, remainingPercent: 100),
        weekly: QuotaWindow(remainingFraction: 1.0, remainingPercent: 100),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: LiveQuotaCard(
            quota: quota,
            now: now,
            useLocalTime: false,
          ),
        ),
      ),
    );

    expect(find.text('LIVE QUOTA'), findsOneWidget);
    expect(find.text('GEMINI'), findsOneWidget);
    expect(find.text('OTHER'), findsOneWidget);
    expect(find.text('93%'), findsOneWidget);
    expect(find.text('84%'), findsOneWidget);
    expect(find.text('100%'), findsNWidgets(2));
    expect(find.text('4h 44m (21:26)'), findsOneWidget);
    expect(find.text('6d 3h (01/01, 19:57)'), findsOneWidget);
    expect(find.text('Not started'), findsNWidgets(2));
    expect(find.byType(LinearProgressIndicator), findsNWidgets(4));

    expect(LiveQuotaCard.progressColorFor(93), const Color(0xFF4ADE80));
    expect(LiveQuotaCard.progressColorFor(35), const Color(0xFFFBBF24));
    expect(LiveQuotaCard.progressColorFor(12), const Color(0xFFFB7185));
  });

  testWidgets('LiveQuotaCard degrades gracefully when quota is unavailable', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(
          body: LiveQuotaCard(
            quota: LiveQuotaInfo(
              available: false,
              reason: 'agy CLI offline',
            ),
          ),
        ),
      ),
    );

    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.textContaining('agy CLI offline'), findsOneWidget);
  });

  testWidgets('CyberPantheonRemoteApp renders cleanly', (tester) async {
    await tester.pumpWidget(const CyberPantheonRemoteApp());
    expect(find.byType(CyberPantheonRemoteApp), findsOneWidget);
  });
}
