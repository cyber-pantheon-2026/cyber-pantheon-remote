import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../models/remote_models.dart';
import '../services/image_cache_service.dart';
import '../services/lan_scanner_service.dart';
import '../services/remote_api.dart';
import '../services/saved_kv_store.dart';
import '../widgets/connection_modals.dart';
import 'dashboard_screen.dart';

class ConnectScreen extends StatefulWidget {
  final ServerConfig? initialConfig;
  final String? noticeBanner;
  final SavedKvStore? kvStore;
  final LanScannerService? lanScanner;

  const ConnectScreen({
    super.key,
    this.initialConfig,
    this.noticeBanner,
    this.kvStore,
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
  late final SavedKvStore _kvStore;
  late final LanScannerService _lanScanner;

  String? _selectedIpKey;
  String? _selectedTokenKey;
  bool _obscureToken = true;
  bool _connecting = false;
  String? _error;
  ImageCacheStats _cacheStats = const ImageCacheStats(fileCount: 0, totalBytes: 0);

  @override
  void initState() {
    super.initState();
    _kvStore = widget.kvStore ?? const SavedKvStore();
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

  Future<void> _loadSavedDefaults() async {
    if (widget.initialConfig != null) return;
    final last = await _kvStore.loadLastConnection();
    if (!mounted) return;
    setState(() {
      if (last.username.isNotEmpty && _usernameController.text.isEmpty) {
        _usernameController.text = last.username;
      }
      if (last.ipAddress.isNotEmpty && _urlController.text.isEmpty) {
        _urlController.text = last.ipAddress;
        _selectedIpKey = last.ipKey;
      }
      _portController.text = '${last.port}';
      // Only auto-fill Token when it exists inside savedTokens; otherwise leave Placeholder Only!
      if (last.resolvedToken.isNotEmpty && _tokenController.text.isEmpty) {
        _tokenController.text = last.resolvedToken;
        _selectedTokenKey = last.tokenKey;
      }
    });
  }

  @override
  void dispose() {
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

  int get _currentTargetPort {
    final parsed = int.tryParse(_portController.text.trim());
    if (parsed != null && parsed > 0 && parsed <= 65535) return parsed;
    return 48731;
  }

  Future<void> _openIpModal() async {
    final picked = await showDialog<IpPickerResult>(
      context: context,
      builder: (ctx) => IpPickerModal(
        store: _kvStore,
        lanScanner: _lanScanner,
        targetPort: _currentTargetPort,
      ),
    );
    if (picked == null || !mounted) return;

    final matchedToken = await _kvStore.resolveTokenForIp(
      ipKey: picked.ipKey,
      ipAddress: picked.ipAddress,
    );
    if (!mounted) return;

    setState(() {
      _urlController.text = picked.ipAddress;
      _selectedIpKey = picked.ipKey;
      if (picked.detectedPort != null) {
        _portController.text = '${picked.detectedPort}';
      }
      if (matchedToken != null) {
        _tokenController.text = matchedToken.value;
        _selectedTokenKey = matchedToken.key;
      } else if (_selectedTokenKey != null) {
        // Clear token from a different previously selected key; keep manual input untouched
        _tokenController.clear();
        _selectedTokenKey = null;
      }
      _error = null;
    });
  }

  Future<void> _openTokenModal() async {
    final picked = await showDialog<SavedKvEntry>(
      context: context,
      builder: (ctx) => TokenPickerModal(store: _kvStore),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _tokenController.text = picked.value;
      _selectedTokenKey = picked.key;
      _error = null;
    });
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
          if (url != null && url.isNotEmpty) {
            _urlController.text = url;
            _selectedIpKey = null;
          }
          if (port != null && port.isNotEmpty) _portController.text = port;
          if (token != null && token.isNotEmpty) {
            _tokenController.text = token;
            _selectedTokenKey = null;
          }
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
        _selectedIpKey = null;
        if (uri.hasPort) {
          _portController.text = '${uri.port}';
        } else if (scheme == 'https') {
          _portController.text = '443';
        }
        if (token.isNotEmpty) {
          _tokenController.text = token;
          _selectedTokenKey = null;
        }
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

    final clientId = await _kvStore.getOrCreateClientId();
    final config = ServerConfig(
      baseUrl: baseUrl,
      port: port,
      token: token,
      username: username,
      clientId: clientId,
    );
    final api = RemoteApiClient(config);

    try {
      final healthy = await api.checkHealth();
      if (!healthy) {
        throw Exception('Health check failed at ${config.resolvedHttpBase}/health');
      }
      // Verify token + unique username before opening dashboard WS
      await api.fetchStatus(checkUnique: true);

      final pendingSave = await _kvStore.recordSuccessfulConnection(
        username: username,
        ipAddress: baseUrl,
        port: port,
        token: token,
        selectedIpKey: _selectedIpKey,
        selectedTokenKey: _selectedTokenKey,
      );

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DashboardScreen(
            config: config,
            pendingSavePrompt: pendingSave,
            kvStore: _kvStore,
          ),
        ),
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
                                  onChanged: (_) => setState(() => _selectedIpKey = null),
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
                                width: 52,
                                height: 56,
                                child: OutlinedButton(
                                  key: const Key('open_ip_modal_button'),
                                  onPressed: _connecting ? null : _openIpModal,
                                  style: OutlinedButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  child: const Tooltip(
                                    message: '已保存 IP / LAN 掃描',
                                    child: Icon(Icons.radar, size: 22),
                                  ),
                                ),
                              ),
                            ],
                          ),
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
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _tokenController,
                                  onChanged: (_) => setState(() => _selectedTokenKey = null),
                                  obscureText: _obscureToken,
                                  decoration: InputDecoration(
                                    labelText: 'Bearer Access Token',
                                    hintText: 'Enter or select saved token',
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
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 52,
                                height: 56,
                                child: OutlinedButton(
                                  key: const Key('open_token_modal_button'),
                                  onPressed: _connecting ? null : _openTokenModal,
                                  style: OutlinedButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  child: const Tooltip(
                                    message: '已保存 Token',
                                    child: Icon(Icons.bookmarks_outlined, size: 21),
                                  ),
                                ),
                              ),
                            ],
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
                          FilledButton.icon(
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
