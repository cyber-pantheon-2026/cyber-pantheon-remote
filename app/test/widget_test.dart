import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cyber_pantheon_remote_app/main.dart';
import 'package:cyber_pantheon_remote_app/models/remote_models.dart';
import 'package:cyber_pantheon_remote_app/screens/connect_screen.dart';
import 'package:cyber_pantheon_remote_app/screens/conversation_screen.dart';
import 'package:cyber_pantheon_remote_app/services/image_cache_service.dart';
import 'package:cyber_pantheon_remote_app/services/lan_scanner_service.dart';
import 'package:cyber_pantheon_remote_app/services/remote_api.dart';
import 'package:cyber_pantheon_remote_app/services/saved_kv_store.dart';
import 'package:cyber_pantheon_remote_app/widgets/connection_modals.dart';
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
      baseUrl: 'http://192.168.1.50',
      port: 48731,
      token: 'secret-token',
      username: 'MasterPhone',
    );
    expect(lan.resolvedHttpBase, 'http://192.168.1.50:48731');
    expect(
      lan.resolvedWsUrl,
      'ws://192.168.1.50:48731/ws?token=secret-token&username=MasterPhone',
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

  test('SavedKvStore manages independent savedIps & savedTokens, LAN toggle, key matching, and unsaved token rule', () async {
    SharedPreferences.setMockInitialValues({});
    const store = SavedKvStore();

    expect(normalizeIpOrHost('http://192.168.50.20:48731/'), '192.168.50.20');
    expect(normalizeIpOrHost('HTTPS://Home.DDNS.Net/path'), 'home.ddns.net');
    expect(maskTokenValue('secret-token-7788'), '••••7788');

    // Independent savedIps & savedTokens CRUD
    await store.saveIp('Home PC', '192.168.50.20');
    await store.saveToken('Home PC', 'tok-home-7788');
    await store.saveToken('Other Key', 'tok-other-1234');

    // Key-based auto-matching finds token ONLY when key exists in savedTokens
    final matched = await store.resolveTokenForIp(
      ipKey: 'Home PC',
      ipAddress: '192.168.50.20',
    );
    expect(matched, isNotNull);
    expect(matched!.key, 'Home PC');
    expect(matched.value, 'tok-home-7788');

    final unmatched = await store.resolveTokenForIp(
      ipAddress: '192.168.50.99',
    );
    expect(unmatched, isNull);

    // LAN Toggle: first call saves key=ip, value=ip; second call deletes it
    final savedNow = await store.toggleLanIp('192.168.50.42');
    expect(savedNow, isTrue);
    var ips = await store.loadSavedIps();
    expect(ips['192.168.50.42'], '192.168.50.42');

    final unsavedNow = await store.toggleLanIp('192.168.50.42');
    expect(unsavedNow, isFalse);
    ips = await store.loadSavedIps();
    expect(ips.containsKey('192.168.50.42'), isFalse);

    // Unsaved raw token during login must NOT auto-fill on next launch (Placeholder Only)
    final pending = await store.recordSuccessfulConnection(
      username: 'MasterPhone',
      ipAddress: '192.168.50.99',
      port: 48731,
      token: 'raw-unsaved-token-0000',
    );
    expect(pending, isNotNull);
    expect(pending!.ipAlreadySaved, isFalse);
    expect(pending.tokenAlreadySaved, isFalse);

    final lastBeforeSave = await store.loadLastConnection();
    expect(lastBeforeSave.ipAddress, '192.168.50.99');
    expect(lastBeforeSave.resolvedToken, isEmpty);

    // Confirming post-login save stores both under the same Key and enables future auto-fill
    await store.confirmSavePendingCredentials(
      pending: pending,
      keyName: 'LabBox',
    );
    final lastAfterSave = await store.loadLastConnection();
    expect(lastAfterSave.resolvedToken, 'raw-unsaved-token-0000');
    expect((await store.loadSavedIps())['LabBox'], '192.168.50.99');
    expect((await store.loadSavedTokens())['LabBox'], 'raw-unsaved-token-0000');
  });

  test('LanScannerService subnet calculation, Wi-Fi selection, sorting, and batch scanning', () async {
    expect(isPrivateLanIpv4('192.168.1.10'), isTrue);
    expect(isPrivateLanIpv4('10.20.30.40'), isTrue);
    expect(isPrivateLanIpv4('172.16.0.1'), isTrue);
    expect(isPrivateLanIpv4('172.31.255.254'), isTrue);
    expect(isPrivateLanIpv4('172.32.0.1'), isFalse);
    expect(isPrivateLanIpv4('127.0.0.1'), isFalse);
    expect(isPrivateLanIpv4('169.254.1.5'), isFalse);
    expect(isPrivateLanIpv4('8.8.8.8'), isFalse);

    expect(extractIpv4SubnetPrefix('192.168.50.102'), '192.168.50');
    final targets = buildSlash24Targets('192.168.50.102');
    expect(targets.length, 253);
    expect(targets.first, '192.168.50.1');
    expect(targets.last, '192.168.50.254');
    expect(targets.contains('192.168.50.102'), isFalse);

    // Wi-Fi interface preferred over cellular/VPN tunnels
    final picked = selectBestPrivateSubnet(const [
      InterfaceAddressCandidate(interfaceName: 'rmnet0', ip: '10.12.0.5'),
      InterfaceAddressCandidate(interfaceName: 'utun0', ip: '10.99.0.2'),
      InterfaceAddressCandidate(interfaceName: 'wlan0', ip: '192.168.50.102'),
    ]);
    expect(picked, isNotNull);
    expect(picked!.subnetPrefix, '192.168.50');
    expect(picked.interfaceName, 'wlan0');

    // No Wi-Fi / only cellular returns null
    expect(
      selectBestPrivateSubnet(const [
        InterfaceAddressCandidate(interfaceName: 'rmnet0', ip: '10.12.0.5'),
      ]),
      isNull,
    );

    final scanner = LanScannerService(
      interfaceProvider: () async => const [
        InterfaceAddressCandidate(interfaceName: 'wlan0', ip: '192.168.50.102'),
      ],
      hostProbe: (ip, port, timeout, includeOther) async {
        if (ip == '192.168.50.1') {
          return LanHostResult(
            ip: ip,
            port: port,
            isRemoteServer: false,
            latencyMs: 3,
          );
        }
        if (ip == '192.168.50.20') {
          return LanHostResult(
            ip: ip,
            port: port,
            isRemoteServer: true,
            serverVersion: '1.4.0',
            wsClients: 1,
            latencyMs: 18,
          );
        }
        return null;
      },
    );

    LanScanProgress? lastProgress;
    final results = await scanner.scanSubnet(
      port: 48731,
      batchSize: 32,
      onProgress: (p) => lastProgress = p,
    );

    expect(lastProgress, isNotNull);
    expect(lastProgress!.scanned, 253);
    expect(lastProgress!.total, 253);
    expect(results.length, 2);
    // Remote Server must always be pinned before non-server hosts regardless of latency
    expect(results.first.ip, '192.168.50.20');
    expect(results.first.isRemoteServer, isTrue);
    expect(results.last.ip, '192.168.50.1');

    // No Wi-Fi subnet throws descriptive LanScanException
    final offlineScanner = LanScannerService(
      interfaceProvider: () async => const [],
    );
    await expectLater(
      () => offlineScanner.scanSubnet(port: 48731),
      throwsA(
        isA<LanScanException>().having((e) => e.code, 'code', 'NO_WIFI_SUBNET'),
      ),
    );
  });

  testWidgets('ConnectScreen v1.5.0 slim layout, IP & Token modals, second-layer add, LAN green toggle, and key matching', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const store = SavedKvStore();
    await store.saveToken('Home PC', 'saved-secret-token-7788');

    final mockScanner = LanScannerService(
      interfaceProvider: () async => const [
        InterfaceAddressCandidate(interfaceName: 'wlan0', ip: '192.168.50.102'),
      ],
      hostProbe: (ip, port, timeout, includeOther) async {
        if (ip == '192.168.50.42') {
          return LanHostResult(
            ip: ip,
            port: port,
            isRemoteServer: true,
            serverVersion: '1.5.0',
            latencyMs: 9,
          );
        }
        return null;
      },
    );

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ConnectScreen(
          kvStore: store,
          lanScanner: mockScanner,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Slim ConnectScreen: empty IP & Token, pure icon buttons (no inline Saved Hosts or Scan text button)
    final initialFields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(initialFields[1].controller?.text, isEmpty);
    expect(initialFields[3].controller?.text, isEmpty);
    expect(find.byKey(const Key('open_ip_modal_button')), findsOneWidget);
    expect(find.byKey(const Key('open_token_modal_button')), findsOneWidget);
    expect(find.text('掃描區網'), findsNothing);

    // 1. Open Modal #1 (IP Picker) -> Tab 1 Saved -> + Add second-layer modal
    await tester.tap(find.byKey(const Key('open_ip_modal_button')));
    await tester.pumpAndSettle();
    expect(find.text('Server IP 管理'), findsOneWidget);

    await tester.tap(find.byKey(const Key('add_saved_ip_button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('add_kv_key_field')), 'Home PC');
    await tester.enterText(find.byKey(const Key('add_kv_value_field')), '192.168.50.20');
    await tester.tap(find.byKey(const Key('add_kv_confirm_button')));
    await tester.pumpAndSettle();

    expect(find.text('Home PC'), findsOneWidget);
    expect(find.text('192.168.50.20'), findsOneWidget);

    // 2. Switch to Tab 2 LAN Scan -> manual scan -> Green Save Toggle + Unsave Toggle
    await tester.tap(find.byKey(const Key('ip_modal_tab_lan')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('modal_start_lan_scan_button')));
    await tester.pumpAndSettle();

    expect(find.text('192.168.50.42:48731'), findsOneWidget);
    expect(find.textContaining('Remote Server 已就緒'), findsOneWidget);

    final toggleBtn = find.byKey(const Key('toggle_save_lan_ip_192.168.50.42'));
    await tester.tap(toggleBtn);
    await tester.pumpAndSettle();
    expect((await store.loadSavedIps())['192.168.50.42'], '192.168.50.42');
    final greenIcon = tester.widget<Icon>(
      find.descendant(of: toggleBtn, matching: find.byType(Icon)),
    );
    expect(greenIcon.color, const Color(0xFF4ADE80));

    // Tap Save Toggle again -> removes from savedIps
    await tester.tap(toggleBtn);
    await tester.pumpAndSettle();
    expect((await store.loadSavedIps()).containsKey('192.168.50.42'), isFalse);

    // 3. Switch back to Tab 1 Saved -> Select 'Home PC' -> auto-fills IP + matching Token from savedTokens!
    await tester.tap(find.byKey(const Key('ip_modal_tab_saved')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('select_saved_ip_Home PC')));
    await tester.pumpAndSettle();

    final fieldsAfterIp = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fieldsAfterIp[1].controller?.text, '192.168.50.20');
    expect(fieldsAfterIp[3].controller?.text, 'saved-secret-token-7788');

    // 4. Open Modal #2 (Token Picker) -> + Add second-layer modal -> Select -> Delete
    await tester.tap(find.byKey(const Key('open_token_modal_button')));
    await tester.pumpAndSettle();
    expect(find.text('已保存 Token'), findsOneWidget);

    await tester.tap(find.byKey(const Key('add_saved_token_button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('add_kv_key_field')), 'Backup');
    await tester.enterText(find.byKey(const Key('add_kv_value_field')), 'backup-token-9999');
    await tester.tap(find.byKey(const Key('add_kv_confirm_button')));
    await tester.pumpAndSettle();

    expect(find.text('Backup'), findsOneWidget);
    expect(find.text('••••9999'), findsOneWidget);

    await tester.tap(find.byKey(const Key('select_saved_token_Backup')));
    await tester.pumpAndSettle();
    final fieldsAfterTok = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fieldsAfterTok[3].controller?.text, 'backup-token-9999');

    // Re-open Token modal and delete 'Backup' with red trash icon
    await tester.tap(find.byKey(const Key('open_token_modal_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('delete_saved_token_Backup')));
    await tester.pumpAndSettle();
    expect(find.text('Backup'), findsNothing);
    expect((await store.loadSavedTokens()).containsKey('Backup'), isFalse);
  });

  testWidgets('SaveCredentialsPromptDialog asks to save and writes Key to both KV stores on Confirm', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const store = SavedKvStore();
    const pending = PendingSaveCredentials(
      ipValue: '192.168.50.77',
      tokenValue: 'fresh-token-4455',
      ipAlreadySaved: false,
      tokenAlreadySaved: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SaveCredentialsPromptDialog(
            pending: pending,
            store: store,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('是否加入保存行列？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('save_prompt_proceed_button')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('save_prompt_key_field')), 'StudioBox');
    await tester.tap(find.byKey(const Key('save_prompt_confirm_button')));
    await tester.pumpAndSettle();

    expect((await store.loadSavedIps())['StudioBox'], '192.168.50.77');
    expect((await store.loadSavedTokens())['StudioBox'], 'fresh-token-4455');
  });

  test('System noise filter, role labels, clean text, fold summary, and clientId WS URL', () {
    const genericMsg = ConversationMessage(
      role: 'GENERIC',
      text: 'Created At: 2026-12-28 Showing binary file of type image/png',
    );
    const sysMsg = ConversationMessage(
      role: 'SYSTEM_MESSAGE',
      text: 'The following is a <SYSTEM_MESSAGE>',
    );
    const userMsg = ConversationMessage(
      role: 'USER_INPUT',
      text: '<USER_REQUEST>\nHello Cyber Pantheon!\n</USER_REQUEST>',
    );
    const aiMsg = ConversationMessage(
      role: 'PLANNER_RESPONSE',
      text: 'Visit [Docs](https://cyber-pantheon-2026.github.io) or https://example.com/demo',
    );

    expect(isSystemNoiseMessage(genericMsg), isTrue);
    expect(isSystemNoiseMessage(sysMsg), isTrue);
    expect(isSystemNoiseMessage(userMsg), isFalse);
    expect(isSystemNoiseMessage(aiMsg), isFalse);

    expect(displayRoleLabel(userMsg), 'YOU');
    expect(displayRoleLabel(aiMsg), 'ASSISTANT');
    expect(cleanDisplayMessageText(userMsg), 'Hello Cyber Pantheon!');
    expect(summarizeForFold('# Title\n\n**Hello** [World](https://a.b)'), 'Title Hello World');
    expect(
      autoLinkBareUrlsForMarkdown('線上開玩：https://cyber-pantheon-2026.github.io/gemini-academy/ 與 `https://code.skip`'),
      '線上開玩：[https://cyber-pantheon-2026.github.io/gemini-academy/](https://cyber-pantheon-2026.github.io/gemini-academy/) 與 `https://code.skip`',
    );

    const withCid = ServerConfig(
      baseUrl: 'http://192.168.1.50',
      port: 48731,
      token: 'tok',
      username: 'Phone',
      clientId: 'dev-1234',
    );
    expect(
      withCid.resolvedWsUrl,
      'ws://192.168.1.50:48731/ws?token=tok&username=Phone&clientId=dev-1234',
    );
  });

  testWidgets('ConversationScreen hides GENERIC by default, supports Fold In/Out, reverse bottom scroll, and clickable links', (tester) async {
    final openedUrls = <Uri>[];
    final openedImages = <ImageAttachmentRef>[];

    const conv = ConversationItem(
      id: 'conv-chat-1',
      shortId: 'conv-cha',
      title: 'Orchestrator',
      preview: 'Testing v1.6.0 chat UX',
      workspace: 'VideoIdea',
      projectName: 'cyber_pantheon',
      state: 'idle',
    );

    final messages = [
      const ConversationMessage(
        role: 'USER_INPUT',
        text: '<USER_REQUEST>\nPlease deploy v2.4 and share links\n</USER_REQUEST>',
        timestamp: '2026-12-28T05:00:00Z',
      ),
      const ConversationMessage(
        role: 'GENERIC',
        text: 'Created At: 2026-12-28T05:01:00Z Showing binary file of type image/png',
        timestamp: '2026-12-28T05:01:00Z',
      ),
      const ConversationMessage(
        role: 'PLANNER_RESPONSE',
        text: 'Deployed! Open [Live App](https://cyber-pantheon-2026.github.io/gemini-academy/) '
            'or inspect [preview.png](file:///media/proj/preview.png) and bare URL https://example.org/docs',
        timestamp: '2026-12-28T05:02:00Z',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ConversationScreen(
          config: const ServerConfig(
            baseUrl: 'http://127.0.0.1',
            port: 48731,
            token: 'tok',
            username: 'MasterPhone',
          ),
          conversation: conv,
          initialMessages: messages,
          externalUrlLauncher: (uri) async {
            openedUrls.add(uri);
            return true;
          },
          localImageOpener: (ctx, ref) async {
            openedImages.add(ref);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Reverse ListView anchored at bottom (offset 0.0)
    final listView = tester.widget<ListView>(find.byKey(const Key('chat_message_listview')));
    expect(listView.reverse, isTrue);

    // 2. GENERIC card is hidden by default
    expect(find.textContaining('Showing binary file'), findsNothing);
    expect(find.text('YOU'), findsOneWidget);
    expect(find.text('ASSISTANT'), findsOneWidget);

    // 3. Fold In / Out by tapping message header (chronoIdx 1 is the ASSISTANT message in visibleMessages)
    await tester.tap(find.byKey(const Key('msg_fold_header_1')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);

    // Tap header again to Fold Out (expand)
    await tester.tap(find.byKey(const Key('msg_fold_header_1')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.expand_more_rounded), findsNothing);

    // 4. Toggle "Show System / GENERIC" from top-right menu reveals GENERIC card
    await tester.tap(find.byKey(const Key('chat_options_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat_toggle_system_item')));
    await tester.pumpAndSettle();
    expect(find.text('GENERIC (SYSTEM)'), findsOneWidget);
    expect(find.textContaining('Showing binary file'), findsOneWidget);

    // 5. Verify Markdown onTapLink routes external URLs & local image links properly
    final mdBodies = tester.widgetList<MarkdownBody>(find.byType(MarkdownBody)).toList();
    expect(mdBodies, isNotEmpty);
    final aiMd = mdBodies.firstWhere((m) => m.data.contains('gemini-academy'));
    expect(aiMd.onTapLink, isNotNull);
    aiMd.onTapLink!('Live App', 'https://cyber-pantheon-2026.github.io/gemini-academy/', '');
    await tester.pumpAndSettle();
    expect(openedUrls.length, 1);
    expect(openedUrls.first.toString(), 'https://cyber-pantheon-2026.github.io/gemini-academy/');

    aiMd.onTapLink!('preview.png', 'file:///media/proj/preview.png', '');
    await tester.pumpAndSettle();
    expect(openedImages.length, 1);
    expect(openedImages.first.path, '/media/proj/preview.png');
  });

  test('Purges <USER_REQUEST>, <ADDITIONAL_METADATA>, and image upload boilerplate while formatting muted chat times', () {
    const rawWithMeta = '<USER_REQUEST>\n'
        '請幫我簡化時間跟圖片訊息，現在那個好醜\n'
        '</USER_REQUEST>\n'
        '<ADDITIONAL_METADATA>\n'
        'The current local time is: 2026-12-28T15:59:56+08:00.\n\n'
        'The user has uploaded 1 image(s):\n'
        '- /home/zhuelly/.gemini/antigravity/brain/conv1/.user_uploaded/snap.jpg\n'
        'You can embed this image in an artifact if you need the USER to review it.\n'
        '</ADDITIONAL_METADATA>';

    final parsed = ConversationMessage.fromJson({
      'role': 'USER_INPUT',
      'text': rawWithMeta,
    });

    // Image attachment must remain intact for InlineImageStrip
    expect(parsed.images.length, 1);
    expect(parsed.images.first.path, '/home/zhuelly/.gemini/antigravity/brain/conv1/.user_uploaded/snap.jpg');

    // Timestamp extracted automatically from metadata when JSON timestamp is missing
    expect(parsed.timestamp, '2026-12-28T15:59:56+08:00');

    // Cleaned display text must contain ONLY pure user text
    final cleaned = cleanDisplayMessageText(parsed);
    expect(cleaned, '請幫我簡化時間跟圖片訊息，現在那個好醜');
    expect(cleaned.contains('ADDITIONAL_METADATA'), isFalse);
    expect(cleaned.contains('USER_REQUEST'), isFalse);
    expect(cleaned.contains('uploaded 1 image'), isFalse);

    // Assistant messages referencing <ADDITIONAL_METADATA> in prose/code must NEVER be truncated
    const assistantMention = ConversationMessage(
      role: 'PLANNER_RESPONSE',
      text: 'Removed `<USER_REQUEST>` and `<ADDITIONAL_METADATA>` safely!',
    );
    expect(
      cleanDisplayMessageText(assistantMention),
      'Removed `<USER_REQUEST>` and `<ADDITIONAL_METADATA>` safely!',
    );

    // Muted chat time formatting (same day -> HH:mm, cross-day -> MM/DD HH:mm)
    final sameDayNow = DateTime.utc(2026, 12, 28, 16, 10);
    expect(
      formatChatMessageTime('2026-12-28T07:59:56Z', now: sameDayNow, useLocalTime: false),
      '07:59',
    );
    final nextDayNow = DateTime.utc(2026, 12, 29, 9, 0);
    expect(
      formatChatMessageTime('2026-12-28T07:59:56Z', now: nextDayNow, useLocalTime: false),
      '12/28 07:59',
    );
  });
}
