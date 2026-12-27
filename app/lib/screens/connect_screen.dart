import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/remote_models.dart';
import '../services/image_cache_service.dart';
import '../services/lan_scanner_service.dart';
import '../services/remote_api.dart';
import '../services/saved_host_store.dart';
import 'dashboard_screen.dart';

class ConnectScreen extends StatefulWidget {
  final ServerConfig? initialConfig;
  final String? noticeBanner;
  final SavedHostStore? hostStore;
  final LanScannerService? lanScanner;

  const ConnectScreen({
    super.key,
    this.initialConfig,
    this.noticeBanner,
    this.hostStore,
    this.lanScanner,
  });

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final TextEditingController _usernameController;
  late final TextEditingController _urlController;
  late final TextEditingController _portController;
  late final TextEditingController _tokenController;
  late final SavedHostStore _hostStore;
  late final LanScannerService _lanScanner;

  bool _obscureToken = true;
  bool _connecting = false;
  String? _error;
  ImageCacheStats _cacheStats = const ImageCacheStats(fileCount: 0, totalBytes: 0);

  // Saved Hosts (IP/Host -> Token KV store)
  List<SavedHostEntry> _savedHosts = const [];
  Map<String, SavedHostEntry> _savedHostsMap = const {};

  // LAN Scanner state
  bool _scanningLan = false;
  bool _hasScannedLan = false;
  bool _showOtherLanHosts = false;
  String? _scanError;
  LanScanProgress? _scanProgress;
  List<LanHostResult> _scanResults = const [];
  LanScanCancellationToken? _scanCancelToken;

  @override
  void initState() {
    super.initState();
    _hostStore = widget.hostStore ?? const SavedHostStore();
    _lanScanner = widget.lanScanner ?? const LanScannerService();

    _usernameController = TextEditingController(
      text: widget.initialConfig?.username ?? '',
    );
    _urlController = TextEditingController(
      text: widget.initialConfig?.baseUrl ?? '',
    );
    _portController = TextEditingController(
      text: '${widget.initialConfig?.port ?? 48731}',
    );
    _tokenController = TextEditingController(
      text: widget.initialConfig?.token ?? '',
    );
    _error = widget.noticeBanner;

    _loadSavedDefaults();
    _loadSavedHosts();
    _refreshCacheStats();
  }

  Future<void> _refreshCacheStats() async {
    final stats = await ImageCacheService.instance.getCacheStats();
    if (!mounted) return;
    setState(() => _cacheStats = stats);
  }

  Future<void> _clearImageCache() async {
    final prevBytes = _cacheStats.totalBytes;
    await ImageCacheService.instance.clearCache();
    await _refreshCacheStats();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已清除圖片快取（釋放 ${formatBytes(prevBytes)}）'),
      ),
    );
  }

  Future<void> _loadSavedHosts() async {
    final sorted = await _hostStore.loadAllSorted();
    final map = <String, SavedHostEntry>{
      for (final entry in sorted) entry.hostKey: entry,
    };
    if (!mounted) return;
    setState(() {
      _savedHosts = sorted;
      _savedHostsMap = map;
    });
  }

  Future<void> _loadSavedDefaults() async {
    if (widget.initialConfig != null) return;
    final prefs = await SharedPreferences.getInstance();
    final savedUser = prefs.getString('cp_remote_username') ?? '';
    final savedUrl = prefs.getString('cp_remote_url') ?? '';
    final savedPort = prefs.getInt('cp_remote_port');
    final savedToken = prefs.getString('cp_remote_token') ?? '';

    // Seamless one-time migration from legacy single-host keys into the KV SavedHostStore
    if (savedUrl.trim().isNotEmpty && savedToken.trim().isNotEmpty) {
      final existing = await _hostStore.getByHost(savedUrl);
      if (existing == null) {
        try {
          await _hostStore.upsert(
            baseUrl: savedUrl,
            port: savedPort ?? 48731,
            token: savedToken,
          );
          await _loadSavedHosts();
        } catch (_) {
          // Ignore invalid legacy host strings
        }
      }
    }

    if (!mounted) return;
    setState(() {
      if (savedUser.isNotEmpty && _usernameController.text.isEmpty) {
        _usernameController.text = savedUser;
      }
      if (savedUrl.isNotEmpty && _urlController.text.isEmpty) {
        _urlController.text = savedUrl;
      }
      if (savedPort != null) {
        _portController.text = '$savedPort';
      }
      if (savedToken.isNotEmpty && _tokenController.text.isEmpty) {
        _tokenController.text = savedToken;
      }
    });
  }

  @override
  void dispose() {
    _scanCancelToken?.cancel();
    _usernameController.dispose();
    _urlController.dispose();
    _portController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  bool get _canConnect =>
      !_connecting &&
      _usernameController.text.trim().isNotEmpty &&
      _urlController.text.trim().isNotEmpty &&
      _tokenController.text.trim().isNotEmpty;

  bool get _canSaveCurrentHost =>
      !_connecting &&
      normalizeHostKey(_urlController.text).isNotEmpty &&
      _tokenController.text.trim().isNotEmpty;

  int get _currentTargetPort {
    final parsed = int.tryParse(_portController.text.trim());
    if (parsed != null && parsed > 0 && parsed <= 65535) return parsed;
    return 48731;
  }

  void _selectSavedHost(SavedHostEntry entry) {
    setState(() {
      _urlController.text = entry.baseUrl;
      _portController.text = '${entry.port}';
      _tokenController.text = entry.token;
      _error = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('已帶入 ${entry.displayTitle} (${entry.hostKey}:${entry.port}) 與 Token'),
      ),
    );
  }

  Future<void> _saveCurrentHostDialog({SavedHostEntry? editing}) async {
    final rawUrl = editing?.baseUrl ?? _urlController.text.trim();
    final port = editing?.port ?? _currentTargetPort;
    final token = editing?.token ?? _tokenController.text.trim();
    final key = normalizeHostKey(rawUrl);

    if (key.isEmpty || token.isEmpty) {
      setState(() => _error = '請先填寫 Server IP/URL 與 Access Token 再儲存。');
      return;
    }

    final existing = editing ?? _savedHostsMap[key];
    final labelCtrl = TextEditingController(text: existing?.label ?? '');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1429),
        title: Text(editing != null ? '編輯主機名稱' : '儲存主機連線'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$key:$port',
              style: const TextStyle(
                color: Color(0xFF4FACFE),
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: labelCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '主機備註名稱（選填）',
                hintText: 'e.g. Home PC / Office Mac',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('儲存'),
          ),
        ],
      ),
    );

    final label = labelCtrl.text.trim();
    labelCtrl.dispose();

    if (confirmed != true || !mounted) return;
    await _hostStore.upsert(
      baseUrl: rawUrl,
      port: port,
      token: token,
      label: label,
    );
    await _loadSavedHosts();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('已儲存主機 $key 對應 Token'),
      ),
    );
  }

  Future<void> _deleteSavedHost(SavedHostEntry entry) async {
    await _hostStore.remove(entry.hostKey);
    await _loadSavedHosts();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('已刪除儲存主機 ${entry.displayTitle}'),
      ),
    );
  }

  Future<void> _startOrStopLanScan() async {
    if (_scanningLan) {
      _scanCancelToken?.cancel();
      setState(() => _scanningLan = false);
      return;
    }

    final token = LanScanCancellationToken();
    _scanCancelToken = token;
    final port = _currentTargetPort;

    setState(() {
      _scanningLan = true;
      _hasScannedLan = true;
      _scanError = null;
      _scanProgress = null;
      _scanResults = const [];
    });

    try {
      final results = await _lanScanner.scanSubnet(
        port: port,
        cancelToken: token,
        onProgress: (progress) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            _scanProgress = progress;
            _scanResults = progress.results;
          });
        },
      );
      if (!mounted) return;
      final hasRemote = results.any((r) => r.isRemoteServer);
      setState(() {
        _scanResults = results;
        _scanningLan = false;
        if (!hasRemote && results.isNotEmpty) {
          _showOtherLanHosts = true;
        }
      });
    } on LanScanException catch (err) {
      if (!mounted) return;
      setState(() {
        _scanningLan = false;
        _scanError = err.message;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _scanningLan = false;
        _scanError = '區網掃描失敗：${err.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  void _selectScannedHost(LanHostResult host) {
    final saved = _savedHostsMap[normalizeHostKey(host.ip)];
    setState(() {
      if (saved != null) {
        _urlController.text = saved.baseUrl;
        _portController.text = '${host.isRemoteServer ? host.port : saved.port}';
        _tokenController.text = saved.token;
      } else {
        _urlController.text = 'http://${host.ip}';
        if (host.isRemoteServer) {
          _portController.text = '${host.port}';
        }
      }
      _error = null;
    });

    final msg = saved != null
        ? '已填入 ${host.ip} 並自動帶入已儲存的 Token！'
        : (host.isRemoteServer
            ? '已填入 Remote Server ${host.ip}:${host.port}，請輸入 Token 或掃描 QR Code'
            : '已填入區網裝置 ${host.ip}');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(msg),
      ),
    );
  }

  void _applyQrPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final url = (decoded['url'] ?? decoded['baseUrl'] ?? decoded['host'])?.toString();
        final port = decoded['port']?.toString();
        final token = decoded['token']?.toString();
        setState(() {
          if (url != null && url.isNotEmpty) _urlController.text = url;
          if (port != null && port.isNotEmpty) _portController.text = port;
          if (token != null && token.isNotEmpty) _tokenController.text = token;
          _error = null;
        });
        return;
      }
    } catch (_) {
      // Fall through to URI parsing.
    }

    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.host.isNotEmpty) {
      final token = uri.queryParameters['token'] ?? '';
      final scheme = uri.scheme == 'https' ? 'https' : 'http';
      setState(() {
        _urlController.text = '$scheme://${uri.host}';
        if (uri.hasPort) {
          _portController.text = '${uri.port}';
        } else if (scheme == 'https') {
          _portController.text = '443';
        }
        if (token.isNotEmpty) _tokenController.text = token;
        _error = null;
      });
    }
  }

  Future<void> _openQrScanner() async {
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        var handled = false;
        return Dialog(
          backgroundColor: const Color(0xFF1C1429),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: SizedBox(
            width: 340,
            height: 400,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.qr_code_scanner, color: Color(0xFF4FACFE)),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Scan Antigravity QR Code',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
                    child: MobileScanner(
                      onDetect: (capture) {
                        if (handled) return;
                        for (final barcode in capture.barcodes) {
                          final value = barcode.rawValue;
                          if (value != null && value.isNotEmpty) {
                            handled = true;
                            Navigator.of(ctx).pop(value);
                            break;
                          }
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (result != null && mounted) {
      _applyQrPayload(result);
    }
  }

  Future<void> _connect() async {
    final username = _usernameController.text.trim();
    final baseUrl = _urlController.text.trim();
    final port = _currentTargetPort;
    final token = _tokenController.text.trim();

    if (username.isEmpty) {
      setState(() => _error = '請輸入必填的 Username 才能連線。');
      return;
    }
    if (baseUrl.isEmpty || token.isEmpty) {
      setState(() => _error = '請填寫 Server IP/URL 與 Access Token。');
      return;
    }

    setState(() {
      _connecting = true;
      _error = null;
    });

    final config = ServerConfig(
      baseUrl: baseUrl,
      port: port,
      token: token,
      username: username,
    );
    final api = RemoteApiClient(config);

    try {
      final healthy = await api.checkHealth();
      if (!healthy) {
        throw Exception('Health check failed at ${config.resolvedHttpBase}/health');
      }
      // Verify token + unique username before opening dashboard WS
      await api.fetchStatus(checkUnique: true);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cp_remote_username', username);
      await prefs.setString('cp_remote_url', baseUrl);
      await prefs.setInt('cp_remote_port', port);
      await prefs.setString('cp_remote_token', token);

      // Persist IP/Host -> Token pair in local Key-Value Saved Hosts store
      await _hostStore.upsert(
        baseUrl: baseUrl,
        port: port,
        token: token,
      );

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => DashboardScreen(config: config)),
      );
    } on RemoteApiException catch (err) {
      if (!mounted) return;
      setState(() => _error = err.message);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _connecting = false);
      }
    }
  }

  Widget _buildSavedHostsSection() {
    if (_savedHosts.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF140E22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF34254D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.bookmarks_outlined, size: 16, color: Color(0xFF4FACFE)),
              const SizedBox(width: 6),
              Text(
                '已儲存主機 Saved Hosts (${_savedHosts.length})',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFE2E8F0),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ..._savedHosts.map((entry) {
            final isSelected = normalizeHostKey(_urlController.text) == entry.hostKey;
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF8B5CF6).withValues(alpha: 0.2)
                    : const Color(0xFF1C1429),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isSelected
                      ? const Color(0xFF8B5CF6)
                      : const Color(0xFF2D2044),
                ),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _connecting ? null : () => _selectSavedHost(entry),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.computer, size: 18, color: Color(0xFF4FACFE)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${entry.hostKey}:${entry.port} · 🔑 ${entry.maskedToken}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withValues(alpha: 0.65),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '編輯名稱',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        onPressed: _connecting
                            ? null
                            : () => _saveCurrentHostDialog(editing: entry),
                      ),
                      IconButton(
                        tooltip: '刪除',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 16,
                          color: Colors.redAccent,
                        ),
                        onPressed: _connecting ? null : () => _deleteSavedHost(entry),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildLanScanPanel() {
    if (!_scanningLan && !_hasScannedLan && _scanError == null) {
      return const SizedBox.shrink();
    }

    final remoteServers = _scanResults.where((r) => r.isRemoteServer).toList();
    final otherHosts = _scanResults.where((r) => !r.isRemoteServer).toList();

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF140E22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF34254D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_scanningLan) ...[
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _scanProgress != null
                        ? '掃描區網 ${_scanProgress!.subnetPrefix}.0/24 (${_scanProgress!.scanned}/${_scanProgress!.total}) · Remote Server: ${_scanProgress!.remoteServerCount}'
                        : '正在偵測 Wi-Fi 網段…',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF4FACFE)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: _scanProgress?.fraction,
                minHeight: 5,
                backgroundColor: Colors.white.withValues(alpha: 0.1),
              ),
            ),
          ],
          if (_scanError != null) ...[
            Row(
              children: [
                const Icon(Icons.wifi_off, color: Colors.amberAccent, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _scanError!,
                    style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
          if (!_scanningLan && _scanError == null && _scanResults.isEmpty && _hasScannedLan)
            Text(
              '未在區網找到 Port $_currentTargetPort 的主機，請確認電腦端 Antigravity Remote Server 已啟動並在同一 Wi-Fi。',
              style: TextStyle(
                fontSize: 12,
                color: Colors.white.withValues(alpha: 0.7),
              ),
            ),
          if (remoteServers.isNotEmpty) ...[
            if (_scanningLan) const SizedBox(height: 10),
            const Text(
              'Cyber Pantheon Remote Server（點擊直接填入）',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Color(0xFF4ADE80),
              ),
            ),
            const SizedBox(height: 6),
            ...remoteServers.map((host) {
              final hasSavedToken = _savedHostsMap.containsKey(normalizeHostKey(host.ip));
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF4ADE80).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFF4ADE80).withValues(alpha: 0.5),
                  ),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _selectScannedHost(host),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.check_circle, size: 18, color: Color(0xFF4ADE80)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${host.ip}:${host.port}',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                'Remote Server 已就緒${host.serverVersion != null ? ' · v${host.serverVersion}' : ''} · ${host.latencyMs}ms',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.white.withValues(alpha: 0.75),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (hasSavedToken)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFBBF24).withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: const Color(0xFFFBBF24).withValues(alpha: 0.6),
                              ),
                            ),
                            child: const Text(
                              '🔑 已存 Token',
                              style: TextStyle(
                                fontSize: 10,
                                color: Color(0xFFFBBF24),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
          if (otherHosts.isNotEmpty) ...[
            const SizedBox(height: 6),
            InkWell(
              onTap: () => setState(() => _showOtherLanHosts = !_showOtherLanHosts),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      _showOtherLanHosts ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: Colors.white70,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '其他區網活躍裝置 (${otherHosts.length})',
                      style: const TextStyle(fontSize: 11, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
            if (_showOtherLanHosts) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: otherHosts.map((host) {
                  final hasSavedToken = _savedHostsMap.containsKey(normalizeHostKey(host.ip));
                  return ActionChip(
                    avatar: Icon(
                      hasSavedToken ? Icons.vpn_key : Icons.devices_other,
                      size: 14,
                      color: hasSavedToken ? const Color(0xFFFBBF24) : const Color(0xFF4FACFE),
                    ),
                    label: Text(
                      host.ip,
                      style: const TextStyle(fontSize: 11),
                    ),
                    onPressed: () => _selectScannedHost(host),
                  );
                }).toList(),
              ),
            ],
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: true,
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              MediaQuery.paddingOf(context).bottom + 36,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(
                    Icons.terminal_rounded,
                    size: 52,
                    color: Color(0xFF4FACFE),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Cyber Pantheon Remote',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Connect directly to your Antigravity IDE extension via LAN IP or Router Port Forwarding / DDNS',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _connecting ? null : _openQrScanner,
                            icon: const Icon(Icons.qr_code_scanner),
                            label: const Text('Scan Sidebar QR Code'),
                          ),
                          const SizedBox(height: 16),
                          _buildSavedHostsSection(),
                          TextField(
                            controller: _usernameController,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Username (必填 · 唯一識別名稱)',
                              hintText: 'e.g. MasterPhone',
                              prefixIcon: Icon(Icons.person_outline),
                              border: OutlineInputBorder(),
                            ),
                            textInputAction: TextInputAction.next,
                          ),
                          const SizedBox(height: 14),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _urlController,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    labelText: 'Server IP / URL',
                                    hintText: '192.168.x.x or host:port',
                                    prefixIcon: Icon(Icons.dns_outlined),
                                    border: OutlineInputBorder(),
                                  ),
                                  keyboardType: TextInputType.url,
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                height: 56,
                                child: OutlinedButton.icon(
                                  key: const Key('scan_lan_button'),
                                  onPressed: _connecting ? null : _startOrStopLanScan,
                                  icon: Icon(
                                    _scanningLan ? Icons.stop_circle_outlined : Icons.radar,
                                    size: 18,
                                  ),
                                  label: Text(_scanningLan ? '停止' : '掃描區網'),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          _buildLanScanPanel(),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _portController,
                            decoration: const InputDecoration(
                              labelText: 'Port (default 48731 / Router forwarded port)',
                              hintText: '48731',
                              prefixIcon: Icon(Icons.numbers),
                              border: OutlineInputBorder(),
                            ),
                            keyboardType: TextInputType.number,
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _tokenController,
                            onChanged: (_) => setState(() {}),
                            obscureText: _obscureToken,
                            decoration: InputDecoration(
                              labelText: 'Bearer Access Token',
                              prefixIcon: const Icon(Icons.vpn_key_outlined),
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _obscureToken ? Icons.visibility : Icons.visibility_off,
                                ),
                                onPressed: () =>
                                    setState(() => _obscureToken = !_obscureToken),
                              ),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.redAccent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: Colors.redAccent.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.error_outline, color: Colors.redAccent, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _error!,
                                      style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              OutlinedButton.icon(
                                key: const Key('save_host_button'),
                                onPressed: _canSaveCurrentHost
                                    ? () => _saveCurrentHostDialog()
                                    : null,
                                icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                                label: const Text('儲存'),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: _canConnect ? _connect : null,
                                  icon: _connecting
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.link),
                                  label: Text(_connecting ? 'Connecting...' : 'Connect'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: TextButton.icon(
                      onPressed: _clearImageCache,
                      icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                      label: Text(
                        '清除圖片快取 (${formatBytes(_cacheStats.totalBytes)})',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
