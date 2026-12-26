import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/remote_models.dart';
import '../services/remote_api.dart';
import 'connect_screen.dart';
import 'conversation_screen.dart';

class DashboardScreen extends StatefulWidget {
  final ServerConfig config;

  const DashboardScreen({super.key, required this.config});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late final RemoteApiClient _api;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSub;
  RemoteStatus? _status;
  String _selectedWorkspace = 'All';
  bool _loading = true;
  bool _wsConnected = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _api = RemoteApiClient(widget.config);
    _refresh();
    _connectWs();
  }

  @override
  void dispose() {
    _wsSub?.cancel();
    _channel?.sink.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = _status == null;
      _error = null;
    });
    try {
      final status = await _api.fetchStatus();
      if (!mounted) return;
      setState(() {
        _status = status;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  void _connectWs() {
    _wsSub?.cancel();
    _channel?.sink.close();
    try {
      final ch = _api.connectWebSocket();
      _channel = ch;
      _wsSub = ch.stream.listen(
        (event) {
          if (!mounted) return;
          try {
            final decoded = jsonDecode(event.toString()) as Map<String, dynamic>;
            if (decoded['type'] == 'status' && decoded['payload'] is Map<String, dynamic>) {
              setState(() {
                _wsConnected = true;
                _status = RemoteStatus.fromJson(
                  decoded['payload'] as Map<String, dynamic>,
                );
              });
            }
          } catch (_) {
            // Ignore malformed telemetry frames.
          }
        },
        onError: (_) {
          if (mounted) setState(() => _wsConnected = false);
        },
        onDone: () {
          if (mounted) setState(() => _wsConnected = false);
        },
      );
    } catch (_) {
      if (mounted) setState(() => _wsConnected = false);
    }
  }

  Future<void> _disconnect() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('cp_remote_token');
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => ConnectScreen(initialConfig: widget.config)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final workspaces = <String>{'All'};
    if (status != null) {
      for (final c in status.conversations) {
        workspaces.add(c.workspace);
      }
    }
    final filtered = status == null
        ? const <ConversationItem>[]
        : status.conversations
            .where((c) => _selectedWorkspace == 'All' || c.workspace == _selectedWorkspace)
            .toList();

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
                  color: _wsConnected ? const Color(0xFF4ADE80) : Colors.amber,
                ),
                const SizedBox(width: 6),
                Text(
                  status?.hostName ?? widget.config.resolvedHttpBase,
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.7),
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
            onPressed: _refresh,
          ),
          IconButton(
            tooltip: 'Connection Settings',
            icon: const Icon(Icons.settings_ethernet),
            onPressed: _disconnect,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.all(16),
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
                  if (status != null) _buildTelemetryCard(status),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: workspaces.map((ws) {
                        final selected = ws == _selectedWorkspace;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(ws),
                            selected: selected,
                            onSelected: (_) => setState(() => _selectedWorkspace = ws),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (filtered.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 36),
                      child: Center(
                        child: Text('No conversations found in this workspace.'),
                      ),
                    )
                  else
                    ...filtered.map(_buildConversationCard),
                ],
              ),
            ),
    );
  }

  Widget _buildTelemetryCard(RemoteStatus status) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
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
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ),
                Text(
                  '${status.runningCount} working / ${status.idleCount} idle',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF4FACFE)),
                ),
              ],
            ),
            const SizedBox(height: 12),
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
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.65)),
          ),
        ],
      ),
    );
  }

  Widget _buildConversationCard(ConversationItem item) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        leading: CircleAvatar(
          backgroundColor: item.isWorking
              ? const Color(0xFFFB7299).withValues(alpha: 0.2)
              : const Color(0xFF8B5CF6).withValues(alpha: 0.2),
          child: Icon(
            item.isWorking ? Icons.play_arrow_rounded : Icons.chat_bubble_outline,
            color: item.isWorking ? const Color(0xFFFB7299) : const Color(0xFF8B5CF6),
          ),
        ),
        title: Text(
          item.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (item.preview.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  item.preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Text(
              '${item.workspace} • ${item.usage != null ? formatTokens(item.usage!.totalTokens) : "0"} tokens',
              style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.55)),
            ),
          ],
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ConversationScreen(
                config: widget.config,
                conversation: item,
              ),
            ),
          );
        },
      ),
    );
  }
}
