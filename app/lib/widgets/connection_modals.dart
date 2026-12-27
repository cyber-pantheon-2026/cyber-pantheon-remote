import 'package:flutter/material.dart';
import '../services/lan_scanner_service.dart';
import '../services/saved_kv_store.dart';

/// Result returned when the user selects an IP entry from [IpPickerModal].
class IpPickerResult {
  final String ipAddress;
  final String? ipKey;
  final int? detectedPort;

  const IpPickerResult({
    required this.ipAddress,
    this.ipKey,
    this.detectedPort,
  });
}

/// Second-layer modal dialog to add a custom `(Key, Value)` entry into
/// `savedIps` or `savedTokens`.
Future<SavedKvEntry?> showAddKvEntryDialog(
  BuildContext context, {
  required String title,
  required String keyLabel,
  required String keyHint,
  required String valueLabel,
  required String valueHint,
  bool obscureValue = false,
}) async {
  return showDialog<SavedKvEntry>(
    context: context,
    builder: (ctx) => _AddKvEntryDialog(
      title: title,
      keyLabel: keyLabel,
      keyHint: keyHint,
      valueLabel: valueLabel,
      valueHint: valueHint,
      obscureValue: obscureValue,
    ),
  );
}

class _AddKvEntryDialog extends StatefulWidget {
  final String title;
  final String keyLabel;
  final String keyHint;
  final String valueLabel;
  final String valueHint;
  final bool obscureValue;

  const _AddKvEntryDialog({
    required this.title,
    required this.keyLabel,
    required this.keyHint,
    required this.valueLabel,
    required this.valueHint,
    required this.obscureValue,
  });

  @override
  State<_AddKvEntryDialog> createState() => _AddKvEntryDialogState();
}

class _AddKvEntryDialogState extends State<_AddKvEntryDialog> {
  final _keyCtrl = TextEditingController();
  final _valueCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _keyCtrl.dispose();
    _valueCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final k = _keyCtrl.text.trim();
    final v = _valueCtrl.text.trim();
    if (k.isEmpty || v.isEmpty) {
      setState(() => _error = '請完整填寫 Key 與 Value。');
      return;
    }
    Navigator.of(context).pop(SavedKvEntry(key: k, value: v));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1C1429),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFF34254D)),
      ),
      title: Text(
        widget.title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('add_kv_key_field'),
            controller: _keyCtrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: widget.keyLabel,
              hintText: widget.keyHint,
              border: const OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('add_kv_value_field'),
            controller: _valueCtrl,
            obscureText: widget.obscureValue,
            decoration: InputDecoration(
              labelText: widget.valueLabel,
              hintText: widget.valueHint,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(color: Colors.redAccent, fontSize: 12),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('add_kv_confirm_button'),
          onPressed: _submit,
          child: const Text('確認新增'),
        ),
      ],
    );
  }
}

/// Modal Popup #1 (opened from the icon button beside Server IP):
/// - Tab 1: Saved IPs (`savedIps`: key -> ipAddress) with `+ 新增`, Select icon, red Trash Delete icon.
/// - Tab 2: LAN Scan (manual trigger button + progress + results with Select icon & green Save/Unsave Toggle icon).
class IpPickerModal extends StatefulWidget {
  final SavedKvStore store;
  final LanScannerService lanScanner;
  final int targetPort;
  final int initialTabIndex;
  final List<LanHostResult>? initialScanResults;

  const IpPickerModal({
    super.key,
    required this.store,
    required this.lanScanner,
    required this.targetPort,
    this.initialTabIndex = 0,
    this.initialScanResults,
  });

  @override
  State<IpPickerModal> createState() => _IpPickerModalState();
}

class _IpPickerModalState extends State<IpPickerModal> {
  Map<String, String> _savedIps = const {};
  bool _loadingSaved = true;

  bool _scanning = false;
  bool _hasScanned = false;
  String? _scanError;
  LanScanProgress? _scanProgress;
  List<LanHostResult> _scanResults = const [];
  LanScanCancellationToken? _cancelToken;

  @override
  void initState() {
    super.initState();
    if (widget.initialScanResults != null) {
      _scanResults = widget.initialScanResults!;
      _hasScanned = true;
    }
    _reloadSavedIps();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _reloadSavedIps() async {
    final ips = await widget.store.loadSavedIps();
    if (!mounted) return;
    setState(() {
      _savedIps = ips;
      _loadingSaved = false;
    });
  }

  Future<void> _handleAddSavedIp() async {
    final added = await showAddKvEntryDialog(
      context,
      title: '新增已保存 IP',
      keyLabel: 'Key（名稱）',
      keyHint: 'e.g. Home PC / Office',
      valueLabel: 'Value（IP Address / Host）',
      valueHint: 'e.g. 192.168.x.x or host.ddns.net',
    );
    if (added == null || !mounted) return;
    await widget.store.saveIp(added.key, added.value);
    await _reloadSavedIps();
  }

  Future<void> _handleDeleteSavedIp(String key) async {
    await widget.store.deleteIp(key);
    await _reloadSavedIps();
  }

  Future<void> _startOrStopScan() async {
    if (_scanning) {
      _cancelToken?.cancel();
      setState(() => _scanning = false);
      return;
    }

    final token = LanScanCancellationToken();
    _cancelToken = token;

    setState(() {
      _scanning = true;
      _hasScanned = true;
      _scanError = null;
      _scanProgress = null;
      _scanResults = const [];
    });

    try {
      final results = await widget.lanScanner.scanSubnet(
        port: widget.targetPort,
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
      setState(() {
        _scanResults = results;
        _scanning = false;
      });
    } on LanScanException catch (err) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _scanError = err.message;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _scanError = '區網掃描失敗：${err.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  Future<void> _toggleSaveLanIp(String ip) async {
    await widget.store.toggleLanIp(ip);
    await _reloadSavedIps();
  }

  Widget _buildSavedTab() {
    final entries = _savedIps.entries.toList()
      ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '已保存項目 (${entries.length})',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ),
              FilledButton.tonalIcon(
                key: const Key('add_saved_ip_button'),
                onPressed: _handleAddSavedIp,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('新增'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loadingSaved
              ? const Center(child: CircularProgressIndicator())
              : entries.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '尚未保存任何 IP。\n點擊右上角「+ 新增」或切換到「LAN 掃描」保存裝置！',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.white.withValues(alpha: 0.6),
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                      itemCount: entries.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final entry = entries[i];
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF140E22),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF34254D)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.dns_outlined, size: 18, color: Color(0xFF4FACFE)),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      entry.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      entry.value,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: Colors.white.withValues(alpha: 0.68),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                key: Key('select_saved_ip_${entry.key}'),
                                tooltip: '選擇此 IP',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.check_circle_outline,
                                  color: Color(0xFF4FACFE),
                                  size: 20,
                                ),
                                onPressed: () => Navigator.of(context).pop(
                                  IpPickerResult(
                                    ipAddress: entry.value,
                                    ipKey: entry.key,
                                  ),
                                ),
                              ),
                              IconButton(
                                key: Key('delete_saved_ip_${entry.key}'),
                                tooltip: '刪除',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                  size: 20,
                                ),
                                onPressed: () => _handleDeleteSavedIp(entry.key),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildLanScanTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const Key('modal_start_lan_scan_button'),
                  onPressed: _startOrStopScan,
                  icon: Icon(
                    _scanning ? Icons.stop_circle_outlined : Icons.radar,
                    size: 18,
                  ),
                  label: Text(_scanning ? '停止掃描' : '開始掃描區網 (Port ${widget.targetPort})'),
                ),
              ),
            ],
          ),
        ),
        if (_scanning)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _scanProgress != null
                      ? '掃描 ${_scanProgress!.subnetPrefix}.0/24 (${_scanProgress!.scanned}/${_scanProgress!.total}) · Remote Server: ${_scanProgress!.remoteServerCount}'
                      : '正在偵測 Wi-Fi 網段…',
                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF4FACFE)),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _scanProgress?.fraction,
                    minHeight: 5,
                    backgroundColor: Colors.white.withValues(alpha: 0.1),
                  ),
                ),
              ],
            ),
          ),
        if (_scanError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amberAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.45)),
              ),
              child: Row(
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
            ),
          ),
        Expanded(
          child: !_hasScanned
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '點擊上方按鈕手動掃描目前 Wi-Fi 區網內的裝置與 Cyber Pantheon Remote Server。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.white.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                )
              : (!_scanning && _scanError == null && _scanResults.isEmpty)
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '未在區網找到活躍主機，請確認手機與電腦連在同一個 Wi-Fi。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                      itemCount: _scanResults.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final host = _scanResults[i];
                        final isSaved = SavedKvStore.isIpSavedInMap(_savedIps, host.ip);
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: host.isRemoteServer
                                ? const Color(0xFF4ADE80).withValues(alpha: 0.10)
                                : const Color(0xFF140E22),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: host.isRemoteServer
                                  ? const Color(0xFF4ADE80).withValues(alpha: 0.5)
                                  : const Color(0xFF34254D),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                host.isRemoteServer
                                    ? Icons.check_circle
                                    : Icons.devices_other,
                                size: 18,
                                color: host.isRemoteServer
                                    ? const Color(0xFF4ADE80)
                                    : const Color(0xFF4FACFE),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      host.isRemoteServer
                                          ? '${host.ip}:${host.port}'
                                          : host.ip,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      host.isRemoteServer
                                          ? 'Remote Server 已就緒${host.serverVersion != null ? ' · v${host.serverVersion}' : ''} · ${host.latencyMs}ms'
                                          : '區網活躍裝置 · ${host.latencyMs}ms',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: host.isRemoteServer
                                            ? const Color(0xFF86EFAC)
                                            : Colors.white.withValues(alpha: 0.65),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                key: Key('select_lan_ip_${host.ip}'),
                                tooltip: '選擇此 IP',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.check_circle_outline,
                                  color: Color(0xFF4FACFE),
                                  size: 20,
                                ),
                                onPressed: () => Navigator.of(context).pop(
                                  IpPickerResult(
                                    ipAddress: host.ip,
                                    detectedPort: host.isRemoteServer ? host.port : null,
                                  ),
                                ),
                              ),
                              IconButton(
                                key: Key('toggle_save_lan_ip_${host.ip}'),
                                tooltip: isSaved ? '取消保存' : '保存此 IP',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  isSaved
                                      ? Icons.bookmark_added
                                      : Icons.bookmark_add_outlined,
                                  color: isSaved
                                      ? const Color(0xFF4ADE80)
                                      : Colors.white.withValues(alpha: 0.6),
                                  size: 20,
                                ),
                                onPressed: () => _toggleSaveLanIp(host.ip),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF1C1429),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFF34254D)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 540),
        child: DefaultTabController(
          length: 2,
          initialIndex: widget.initialTabIndex,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                child: Row(
                  children: [
                    const Icon(Icons.dns_outlined, color: Color(0xFF4FACFE), size: 20),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Server IP 管理',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              const TabBar(
                indicatorColor: Color(0xFF8B5CF6),
                labelColor: Colors.white,
                unselectedLabelColor: Colors.white60,
                tabs: [
                  Tab(key: Key('ip_modal_tab_saved'), text: '已保存 (Saved)'),
                  Tab(key: Key('ip_modal_tab_lan'), text: 'LAN 掃描'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _buildSavedTab(),
                    _buildLanScanTab(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Modal Popup #2 (opened from the icon button beside Bearer Access Token):
/// Matches the Saved tab layout of [IpPickerModal] with `+ 新增`, Select icon, and red Trash Delete icon.
class TokenPickerModal extends StatefulWidget {
  final SavedKvStore store;

  const TokenPickerModal({
    super.key,
    required this.store,
  });

  @override
  State<TokenPickerModal> createState() => _TokenPickerModalState();
}

class _TokenPickerModalState extends State<TokenPickerModal> {
  Map<String, String> _savedTokens = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final tokens = await widget.store.loadSavedTokens();
    if (!mounted) return;
    setState(() {
      _savedTokens = tokens;
      _loading = false;
    });
  }

  Future<void> _handleAddToken() async {
    final added = await showAddKvEntryDialog(
      context,
      title: '新增已保存 Token',
      keyLabel: 'Key（名稱，與 IP 同名即可自動配對）',
      keyHint: 'e.g. Home PC / 192.168.1.50',
      valueLabel: 'Value（Bearer Token）',
      valueHint: 'Paste access token...',
      obscureValue: false,
    );
    if (added == null || !mounted) return;
    await widget.store.saveToken(added.key, added.value);
    await _reload();
  }

  Future<void> _handleDeleteToken(String key) async {
    await widget.store.deleteToken(key);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _savedTokens.entries.toList()
      ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));

    return Dialog(
      backgroundColor: const Color(0xFF1C1429),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFF34254D)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 480),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  const Icon(Icons.vpn_key_outlined, color: Color(0xFFFB7299), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '已保存 Token',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0xFF34254D)),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '已保存金鑰 (${entries.length})',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('add_saved_token_button'),
                    onPressed: _handleAddToken,
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('新增'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : entries.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              '尚未保存任何 Token。\n點擊右上角「+ 新增」，使用與 IP 相同的 Key 名稱即可自動配對帶入！',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.white.withValues(alpha: 0.6),
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                          itemCount: entries.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (ctx, i) {
                            final entry = entries[i];
                            return Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: const Color(0xFF140E22),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFF34254D)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.key_rounded, size: 18, color: Color(0xFFFBBF24)),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          entry.key,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          maskTokenValue(entry.value),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: Colors.white.withValues(alpha: 0.68),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    key: Key('select_saved_token_${entry.key}'),
                                    tooltip: '選擇此 Token',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.check_circle_outline,
                                      color: Color(0xFF4FACFE),
                                      size: 20,
                                    ),
                                    onPressed: () => Navigator.of(context).pop(
                                      SavedKvEntry(key: entry.key, value: entry.value),
                                    ),
                                  ),
                                  IconButton(
                                    key: Key('delete_saved_token_${entry.key}'),
                                    tooltip: '刪除',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      color: Colors.redAccent,
                                      size: 20,
                                    ),
                                    onPressed: () => _handleDeleteToken(entry.key),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Post-login modal popup asking whether to save unsaved IP and/or Token into the KV stores.
class SaveCredentialsPromptDialog extends StatefulWidget {
  final PendingSaveCredentials pending;
  final SavedKvStore store;
  final bool startInKeyInputStep;

  const SaveCredentialsPromptDialog({
    super.key,
    required this.pending,
    required this.store,
    this.startInKeyInputStep = false,
  });

  @override
  State<SaveCredentialsPromptDialog> createState() =>
      _SaveCredentialsPromptDialogState();
}

class _SaveCredentialsPromptDialogState
    extends State<SaveCredentialsPromptDialog> {
  late bool _enteringKey;
  late final TextEditingController _keyCtrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _enteringKey = widget.startInKeyInputStep;
    _keyCtrl = TextEditingController(text: widget.pending.suggestedKey);
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    super.dispose();
  }

  String _describeMissingItems() {
    final missingIp = !widget.pending.ipAlreadySaved;
    final missingTok = !widget.pending.tokenAlreadySaved;
    if (missingIp && missingTok) {
      return '本次連線使用的 Server IP（${widget.pending.ipValue}）與 Access Token 尚未保存。';
    }
    if (missingTok) {
      return '本次連線使用的 Access Token 尚未保存（若不保存，下次開啟將維持空白提示）。';
    }
    return '本次連線使用的 Server IP（${widget.pending.ipValue}）尚未保存。';
  }

  Future<void> _confirmSave() async {
    final keyName = _keyCtrl.text.trim();
    if (keyName.isEmpty) {
      setState(() => _error = '請輸入要保存的 Key 名稱。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.store.confirmSavePendingCredentials(
        pending: widget.pending,
        keyName: keyName,
      );
      if (!mounted) return;
      Navigator.of(context).pop(keyName);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = err.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1C1429),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFF34254D)),
      ),
      title: Row(
        children: [
          const Icon(Icons.bookmark_add_rounded, color: Color(0xFF4FACFE), size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _enteringKey ? '設定保存 Key 名稱' : '是否加入保存行列？',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _describeMissingItems(),
              style: TextStyle(
                fontSize: 13,
                color: Colors.white.withValues(alpha: 0.82),
              ),
            ),
            if (_enteringKey) ...[
              const SizedBox(height: 14),
              TextField(
                key: const Key('save_prompt_key_field'),
                controller: _keyCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Key 名稱（IP 與 Token 共用自動配對）',
                  hintText: 'e.g. Home Workstation',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _confirmSave(),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: _enteringKey
          ? [
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() => _enteringKey = false),
                child: const Text('返回'),
              ),
              FilledButton(
                key: const Key('save_prompt_confirm_button'),
                onPressed: _saving ? null : _confirmSave,
                child: Text(_saving ? '儲存中…' : 'Confirm'),
              ),
            ]
          : [
              TextButton(
                key: const Key('save_prompt_skip_button'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('暫不保存'),
              ),
              FilledButton(
                key: const Key('save_prompt_proceed_button'),
                onPressed: () => setState(() => _enteringKey = true),
                child: const Text('確定保存'),
              ),
            ],
    );
  }
}
