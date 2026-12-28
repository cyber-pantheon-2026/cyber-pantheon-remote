import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/remote_models.dart';
import '../services/image_cache_service.dart';
import '../services/remote_api.dart';
import '../services/saved_kv_store.dart';
import '../widgets/connection_modals.dart';
import '../widgets/live_quota_card.dart';
import 'connect_screen.dart';
import 'conversation_screen.dart';

class DashboardScreen extends StatefulWidget {
  final ServerConfig config;
  final PendingSaveCredentials? pendingSavePrompt;
  final SavedKvStore? kvStore;

  const DashboardScreen({
    super.key,
    required this.config,
    this.pendingSavePrompt,
    this.kvStore,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

enum _WsConnState { connecting, connected, reconnecting, offline }

class _DashboardScreenState extends State<DashboardScreen>
    with WidgetsBindingObserver {
  late final RemoteApiClient _api;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _quotaTimer;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  final StreamController<Map<String, dynamic>> _wsEventsController =
      StreamController<Map<String, dynamic>>.broadcast();

  RemoteStatus? _status;
  bool _loading = true;
  bool _quotaRefreshing = false;
  _WsConnState _wsState = _WsConnState.connecting;
  int _reconnectAttempts = 0;
  DateTime? _lastWsActivity;
  bool _navigatedOut = false;
  bool _promptShown = false;
  String? _error;

  bool get _wsConnected => _wsState == _WsConnState.connected;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _api = RemoteApiClient(widget.config);
    _refresh(refreshQuota: true);
    _connectWs();
    _quotaTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (mounted && !_navigatedOut) {
        _refresh(refreshQuota: true, silent: true);
      }
    });
    _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted || _navigatedOut) return;
      _sendWsPing();
    });
    if (widget.pendingSavePrompt != null && widget.pendingSavePrompt!.needsSave) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowSavePrompt();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_navigatedOut) {
      // Phone woke from sleep/background: immediately re-handshake WS (re-register username) & refresh
      _reconnectAttempts = 0;
      _reconnectTimer?.cancel();
      _connectWs(forceReconnect: true);
      _refresh(refreshQuota: true, silent: true);
    }
  }

  void _sendWsPing() {
    if (_channel == null || !_wsConnected) {
      if (_wsState == _WsConnState.offline) {
        _scheduleReconnect();
      }
      return;
    }
    final last = _lastWsActivity;
    if (last != null && DateTime.now().difference(last).inSeconds > 45) {
      _connectWs(forceReconnect: true);
      return;
    }
    try {
      _channel!.sink.add(
        jsonEncode({'type': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch}),
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (!mounted || _navigatedOut) return;
    if (_reconnectTimer?.isActive == true) return;
    final delaySec = (1 << _reconnectAttempts.clamp(0, 3)).clamp(1, 8);
    _reconnectAttempts = (_reconnectAttempts + 1).clamp(0, 6);
    if (mounted) {
      setState(() => _wsState = _WsConnState.reconnecting);
    }
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (!mounted || _navigatedOut) return;
      _connectWs(forceReconnect: true);
    });
  }

  Future<void> _maybeShowSavePrompt() async {
    if (_promptShown || !mounted || _navigatedOut) return;
    final pending = widget.pendingSavePrompt;
    if (pending == null || !pending.needsSave) return;
    _promptShown = true;

    final savedKey = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SaveCredentialsPromptDialog(
        pending: pending,
        store: widget.kvStore ?? const SavedKvStore(),
      ),
    );

    if (savedKey != null && savedKey.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('已加入保存行列（Key：$savedKey）'),
        ),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _quotaTimer?.cancel();
    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    _wsSub?.cancel();
    _channel?.sink.close();
    _wsEventsController.close();
    super.dispose();
  }

  Future<void> _returnToConnect({String? notice, bool clearToken = false}) async {
    if (_navigatedOut || !mounted) return;
    _navigatedOut = true;
    await _wsSub?.cancel();
    await _channel?.sink.close();
    if (clearToken) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(SavedKvStore.lastTokenValueStorageKey);
      await prefs.remove(SavedKvStore.lastTokenKeyStorageKey);
    }
    if (!mounted) return;
    final nextConfig = clearToken
        ? ServerConfig(
            baseUrl: widget.config.baseUrl,
            port: widget.config.port,
            token: '',
            username: widget.config.username,
          )
        : widget.config;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => ConnectScreen(
          initialConfig: nextConfig,
          noticeBanner: notice,
        ),
      ),
      (_) => false,
    );
  }

  Future<void> _refresh({bool refreshQuota = false, bool silent = false}) async {
    setState(() {
      if (!silent) {
        _loading = _status == null;
        _error = null;
      }
      if (refreshQuota) _quotaRefreshing = true;
    });
    try {
      final status = await _api.fetchStatus(refreshQuota: refreshQuota);
      if (!mounted) return;
      setState(() {
        _status = status;
        _loading = false;
        _quotaRefreshing = false;
      });
    } on RemoteApiException catch (err) {
      if (!mounted) return;
      if (err.code == 'UNAUTHORIZED' || err.code == 'USERNAME_IN_USE') {
        await _returnToConnect(notice: err.message);
        return;
      }
      setState(() {
        if (!silent) _error = err.message;
        _loading = false;
        _quotaRefreshing = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        if (!silent) _error = err.toString().replaceFirst('Exception: ', '');
        _loading = false;
        _quotaRefreshing = false;
      });
    }
  }

  void _connectWs({bool forceReconnect = false}) {
    if (_navigatedOut || !mounted) return;
    if (!forceReconnect && _wsConnected) return;

    _reconnectTimer?.cancel();
    _wsSub?.cancel();
    final prev = _channel;
    _channel = null;
    if (prev != null) {
      try {
        prev.sink.close();
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _wsState = _reconnectAttempts > 0 || forceReconnect
            ? _WsConnState.reconnecting
            : _WsConnState.connecting;
      });
    }

    try {
      final ch = _api.connectWebSocket();
      _channel = ch;
      _wsSub = ch.stream.listen(
        (event) {
          if (!mounted || _channel != ch) return;
          _lastWsActivity = DateTime.now();
          try {
            final decoded = jsonDecode(event.toString()) as Map<String, dynamic>;
            final type = decoded['type'];
            if (type == 'pong') {
              if (!_wsConnected) {
                setState(() => _wsState = _WsConnState.connected);
              }
              return;
            }
            if (type == 'remote_reply' || type == 'command_sent') {
              _wsEventsController.add(decoded);
            }
            final rawStatus = decoded['data'] ?? decoded['payload'];
            if (type == 'status' && rawStatus is Map<String, dynamic>) {
              _reconnectAttempts = 0;
              setState(() {
                _wsState = _WsConnState.connected;
                _status = RemoteStatus.fromJson(rawStatus);
              });
            }
          } catch (_) {
            // Ignore malformed telemetry frames.
          }
        },
        onError: (_) {
          if (!mounted || _channel != ch) return;
          setState(() => _wsState = _WsConnState.reconnecting);
          _scheduleReconnect();
        },
        onDone: () {
          if (!mounted || _channel != ch) return;
          final code = ch.closeCode;
          final reason = ch.closeReason ?? '';

          if (code == 4000 || reason == 'SESSION_REPLACED') {
            return;
          }
          if (code == 4010 || reason == 'KICKED_BY_HOST') {
            setState(() => _wsState = _WsConnState.offline);
            _returnToConnect(notice: '您已被電腦端管理員踢出連線');
          } else if (code == 4009 || reason == 'USERNAME_IN_USE') {
            setState(() => _wsState = _WsConnState.offline);
            _returnToConnect(notice: '該 Username 已在線，請更換名稱');
          } else if (code == 4001) {
            setState(() => _wsState = _WsConnState.offline);
            _returnToConnect(notice: 'Access Token 已重設，請重新掃碼連線', clearToken: true);
          } else {
            setState(() => _wsState = _WsConnState.reconnecting);
            _scheduleReconnect();
          }
        },
      );
    } catch (_) {
      if (mounted) {
        setState(() => _wsState = _WsConnState.reconnecting);
        _scheduleReconnect();
      }
    }
  }

  void _openConversation(ConversationItem item) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ConversationScreen(
          config: widget.config,
          conversation: item,
          allConversations: _status?.conversations ?? const [],
          wsEvents: _wsEventsController.stream,
        ),
      ),
    );
  }

  Future<void> _showClearCacheSheet() async {
    final stats = await ImageCacheService.instance.getCacheStats();
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1429),
        title: const Text('清除圖片快取'),
        content: Text(
          '目前手機本機快取共 ${stats.fileCount} 張圖片（${formatBytes(stats.totalBytes)}）。\n確定要清除嗎？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清除快取'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ImageCacheService.instance.clearCache();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已清除圖片快取（釋放 ${formatBytes(stats.totalBytes)}）'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final allConvs = status?.conversations ?? const <ConversationItem>[];
    final pinnedConvs = allConvs.where((c) => c.pinned).toList();
    final unpinnedConvs = allConvs.where((c) => !c.pinned).toList();

    // Group unpinned conversations by projectName (matching desktop Antigravity sidebar)
    final Map<String, List<ConversationItem>> projectsMap = {};
    for (final c in unpinnedConvs) {
      final key = c.projectName.isNotEmpty ? c.projectName : c.workspace;
      projectsMap.putIfAbsent(key, () => []).add(c);
    }
    final projectNames = projectsMap.keys.toList();

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Cyber Pantheon Remote', style: TextStyle(fontSize: 16)),
            Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 8,
                  color: _wsState == _WsConnState.connected
                      ? const Color(0xFF4ADE80)
                      : (_wsState == _WsConnState.offline
                          ? Colors.redAccent
                          : Colors.amber),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '${_wsState == _WsConnState.reconnecting ? '重連中… · ' : (_wsState == _WsConnState.connecting ? '連線中… · ' : '')}'
                    '${widget.config.username} @ ${status?.hostName ?? widget.config.resolvedHttpBase}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              if (!_wsConnected) _connectWs(forceReconnect: true);
              _refresh(refreshQuota: true);
            },
          ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) {
              if (value == 'clear_cache') {
                _showClearCacheSheet();
              } else if (value == 'disconnect') {
                _returnToConnect(clearToken: true);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'clear_cache',
                child: Row(
                  children: [
                    Icon(Icons.cleaning_services_outlined, size: 18),
                    SizedBox(width: 10),
                    Text('清除圖片快取'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'disconnect',
                child: Row(
                  children: [
                    Icon(Icons.logout_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('Disconnect & Settings'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => _refresh(refreshQuota: true),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  14,
                  14,
                  14,
                  MediaQuery.paddingOf(context).bottom + 40,
                ),
                children: [
                  if (_error != null)
                    Card(
                      color: Colors.redAccent.withValues(alpha: 0.15),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _error!,
                          style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                        ),
                      ),
                    ),
                  if (status != null) ...[
                    LiveQuotaCard(
                      quota: status.liveQuota,
                      refreshing: _quotaRefreshing,
                      onRefresh: () => _refresh(refreshQuota: true, silent: true),
                    ),
                    const SizedBox(height: 10),
                    _buildTelemetryCard(status),
                  ],
                  const SizedBox(height: 14),
                  if (pinnedConvs.isNotEmpty) ...[
                    _buildSectionHeader(
                      icon: Icons.push_pin_rounded,
                      label: 'Pinned',
                      count: pinnedConvs.length,
                      color: const Color(0xFFFB7299),
                    ),
                    const SizedBox(height: 6),
                    ...pinnedConvs.map((c) => _buildConversationTile(c, isPinned: true)),
                    const SizedBox(height: 14),
                  ],
                  _buildSectionHeader(
                    icon: Icons.folder_copy_outlined,
                    label: 'Projects',
                    count: projectNames.length,
                    color: const Color(0xFF4FACFE),
                  ),
                  const SizedBox(height: 6),
                  if (projectNames.isEmpty && pinnedConvs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 36),
                      child: Center(
                        child: Text('No conversations found on this Antigravity host.'),
                      ),
                    )
                  else
                    ...projectNames.map((proj) {
                      final items = projectsMap[proj]!;
                      final runningInProj = items.where((c) => c.isWorking).length;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        clipBehavior: Clip.antiAlias,
                        child: ExpansionTile(
                          initiallyExpanded: true,
                          shape: const Border(),
                          collapsedShape: const Border(),
                          leading: const Icon(
                            Icons.folder_rounded,
                            color: Color(0xFF8B5CF6),
                            size: 20,
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  proj,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              if (runningInProj > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFFB7299).withValues(alpha: 0.2),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '$runningInProj active',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: Color(0xFFFB7299),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          children: items
                              .map((c) => _buildConversationTile(c, inFolder: true))
                              .toList(),
                        ),
                      );
                    }),
                ],
              ),
            ),
    );
  }

  Widget _buildSectionHeader({
    required IconData icon,
    required String label,
    required int count,
    required Color color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: Colors.white.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '($count)',
            style: TextStyle(
              fontSize: 11,
              color: Colors.white.withValues(alpha: 0.45),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTelemetryCard(RemoteStatus status) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.bolt, color: Color(0xFFFBBF24), size: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Model: ${status.activeModel}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ),
                Text(
                  '${status.runningCount} working · ${status.idleCount} idle',
                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF4FACFE)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _metricTile('Conversations', '${status.totalConversations}'),
                _metricTile('Total Tokens', formatTokens(status.totalTokens)),
                _metricTile('Cache Read', formatTokens(status.cacheReadTokens)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricTile(String label, String value) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.65)),
          ),
        ],
      ),
    );
  }

  Widget _buildConversationTile(
    ConversationItem item, {
    bool isPinned = false,
    bool inFolder = false,
  }) {
    final relTime = formatRelativeTime(item.updatedAt);
    final tile = ListTile(
      dense: inFolder,
      contentPadding: EdgeInsets.symmetric(
        horizontal: inFolder ? 16 : 14,
        vertical: inFolder ? 2 : 6,
      ),
      leading: Stack(
        alignment: Alignment.center,
        children: [
          CircleAvatar(
            radius: inFolder ? 15 : 18,
            backgroundColor: item.isWorking
                ? const Color(0xFFFB7299).withValues(alpha: 0.22)
                : const Color(0xFF8B5CF6).withValues(alpha: 0.2),
            child: Icon(
              isPinned
                  ? Icons.push_pin_rounded
                  : (item.isWorking
                      ? Icons.play_arrow_rounded
                      : Icons.chat_bubble_outline),
              size: inFolder ? 16 : 18,
              color: item.isWorking
                  ? const Color(0xFFFB7299)
                  : const Color(0xFF8B5CF6),
            ),
          ),
          if (item.isWorking)
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: const Color(0xFF4ADE80),
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF1C1429), width: 1.5),
                ),
              ),
            ),
        ],
      ),
      title: Text(
        item.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
      subtitle: Text(
        item.preview.isNotEmpty
            ? item.preview
            : '${item.projectName} • ${item.usage != null ? formatTokens(item.usage!.totalTokens) : "0"} tokens',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          color: Colors.white.withValues(alpha: 0.65),
        ),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (item.isWorking)
            const Text(
              'LIVE',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: Color(0xFF4ADE80),
              ),
            )
          else if (relTime.isNotEmpty)
            Text(
              relTime,
              style: TextStyle(
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
          const SizedBox(height: 2),
          Icon(
            Icons.chevron_right,
            size: 16,
            color: Colors.white.withValues(alpha: 0.4),
          ),
        ],
      ),
      onTap: () => _openConversation(item),
    );

    if (inFolder) {
      return Column(
        children: [
          const Divider(height: 1, color: Color(0xFF2B1E3F)),
          tile,
        ],
      );
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: tile,
    );
  }
}
