import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cyber_pantheon_remote_app/main.dart';
import 'package:cyber_pantheon_remote_app/models/remote_models.dart';
import 'package:cyber_pantheon_remote_app/services/image_cache_service.dart';
import 'package:cyber_pantheon_remote_app/services/remote_api.dart';
import 'package:cyber_pantheon_remote_app/widgets/image_preview_widgets.dart';
import 'package:cyber_pantheon_remote_app/widgets/live_quota_card.dart';

// Valid minimal 1x1 transparent PNG
final Uint8List _samplePngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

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

  test('extractImageRefsFromText parses Markdown links, images, and bare paths uniquely', () {
    const sample =
        'Check [hero.png](file:///media/proj/hero.png#L1), ![render](/media/proj/render.webp), '
        'and uploaded /home/user/.user_uploaded/snap_01.jpg plus duplicate /media/proj/hero.png '
        'and non-image /etc/hosts.';
    final refs = extractImageRefsFromText(sample);
    expect(refs.map((e) => e.path).toList(), [
      '/media/proj/hero.png',
      '/media/proj/render.webp',
      '/home/user/.user_uploaded/snap_01.jpg',
    ]);
    expect(refs.first.name, 'hero.png');

    final msg = ConversationMessage.fromJson({
      'role': 'assistant',
      'text': 'See /media/proj/render.webp',
      'images': [
        {'path': '/media/proj/extra.gif', 'name': 'extra.gif'},
      ],
    });
    expect(msg.images.map((e) => e.path).toList(), [
      '/media/proj/extra.gif',
      '/media/proj/render.webp',
    ]);
  });

  test('ImageCacheService caches to memory + disk, prunes over budget, and clears cleanly', () async {
    final tmpDir = Directory.systemTemp.createTempSync('cp_img_cache_test_');
    try {
      var fetchCalls = 0;
      Future<MediaFetchResult> fakeFetch(String absPath, {String? ifNoneMatch}) async {
        fetchCalls++;
        if (ifNoneMatch == '"etag-1"') {
          return const MediaFetchResult(notModified: true, etag: '"etag-1"');
        }
        return MediaFetchResult(bytes: _samplePngBytes, etag: '"etag-1"');
      }

      final cache1 = ImageCacheService(
        overrideCacheDir: tmpDir,
        maxMemoryEntries: 4,
        maxDiskBytes: 120,
      );

      // 1. Cold fetch hits network
      final r1 = await cache1.loadImage('/media/a.png', fakeFetch);
      expect(r1.fromCache, isFalse);
      expect(fetchCalls, 1);

      // 2. Warm memory hit skips network
      final r2 = await cache1.loadImage('/media/a.png', fakeFetch);
      expect(r2.fromCache, isTrue);
      expect(fetchCalls, 1);

      // 3. New cache instance hits disk without network call
      final cache2 = ImageCacheService(
        overrideCacheDir: tmpDir,
        maxMemoryEntries: 4,
        maxDiskBytes: 120,
      );
      final r3 = await cache2.loadImage('/media/a.png', fakeFetch);
      expect(r3.fromCache, isTrue);
      expect(fetchCalls, 1);

      // 4. Force refresh uses If-None-Match -> 304 preserves cached bytes
      final r4 = await cache2.loadImage('/media/a.png', fakeFetch, forceRefresh: true);
      expect(r4.fromCache, isTrue);
      expect(fetchCalls, 2);

      // 5. Budget pruning triggers when adding a second file over 120-byte limit
      await cache2.loadImage('/media/b.png', (p, {ifNoneMatch}) async {
        return MediaFetchResult(bytes: _samplePngBytes, etag: '"etag-2"');
      });
      final statsAfterPrune = await cache2.getCacheStats();
      expect(statsAfterPrune.totalBytes, lessThanOrEqualTo(120));

      // 6. Clear cache wipes disk + memory
      await cache2.clearCache();
      final cleared = await cache2.getCacheStats();
      expect(cleared.fileCount, 0);
      expect(cleared.totalBytes, 0);
    } finally {
      tmpDir.deleteSync(recursive: true);
    }
  });

  testWidgets('InlineImageStrip opens fullscreen InteractiveViewer lightbox modal', (tester) async {
    final cache = ImageCacheService(enableDiskCache: false);
    const images = [
      ImageAttachmentRef(path: '/media/one.png', name: 'one.png'),
      ImageAttachmentRef(path: '/media/two.png', name: 'two.png'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: InlineImageStrip(
            images: images,
            cacheService: cache,
            fetcher: (p, {ifNoneMatch}) async => MediaFetchResult(
              bytes: _samplePngBytes,
              etag: '"e1"',
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('one.png'), findsOneWidget);
    expect(find.text('two.png'), findsOneWidget);

    // Tap first thumbnail -> opens fullscreen Lightbox Modal (second load hits memory cache)
    await tester.tap(find.text('one.png'));
    await tester.pumpAndSettle();

    expect(find.byType(ImageLightboxDialog), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('Cached'), findsWidgets);

    // Close modal via close icon
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(ImageLightboxDialog), findsNothing);
  });
}
