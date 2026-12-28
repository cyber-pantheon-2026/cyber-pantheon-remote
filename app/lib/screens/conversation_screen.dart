import 'dart:async';
import 'dart:ui' show FontFeature;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';
import '../models/remote_models.dart';
import '../services/remote_api.dart';
import '../widgets/image_preview_widgets.dart';

typedef ExternalUrlLauncher = Future<bool> Function(Uri uri);
typedef LocalImageLightboxOpener = Future<void> Function(
  BuildContext context,
  ImageAttachmentRef image,
);

class ConversationScreen extends StatefulWidget {
  final ServerConfig config;
  final ConversationItem conversation;
  final List<ConversationItem> allConversations;
  final Stream<Map<String, dynamic>>? wsEvents;
  final List<ConversationMessage>? initialMessages;
  final ExternalUrlLauncher? externalUrlLauncher;
  final LocalImageLightboxOpener? localImageOpener;

  const ConversationScreen({
    super.key,
    required this.config,
    required this.conversation,
    this.allConversations = const [],
    this.wsEvents,
    this.initialMessages,
    this.externalUrlLauncher,
    this.localImageOpener,
  });

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen>
    with WidgetsBindingObserver {
  late final RemoteApiClient _api;
  final TextEditingController _promptController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();
  StreamSubscription<Map<String, dynamic>>? _wsEventSub;

  List<ConversationMessage> _messages = const [];
  final List<PendingAttachment> _attachments = [];
  final Set<String> _foldedMessageKeys = <String>{};
  bool _showSystemMessages = false;
  bool _loading = true;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _api = RemoteApiClient(widget.config);

    if (widget.initialMessages != null) {
      _messages = List<ConversationMessage>.from(widget.initialMessages!);
      _loading = false;
    } else {
      _loadMessages();
    }

    _wsEventSub = widget.wsEvents?.listen((evt) {
      if (!mounted) return;
      final cid = (evt['conversationId'] ?? '').toString();
      if (cid.isEmpty || cid == widget.conversation.id) {
        _loadMessages(silent: true);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        widget.initialMessages == null) {
      _loadMessages(silent: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wsEventSub?.cancel();
    _promptController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  List<ConversationMessage> get _visibleMessages {
    if (_showSystemMessages) return _messages;
    return _messages.where((m) => !isSystemNoiseMessage(m)).toList();
  }

  int get _hiddenSystemCount =>
      _messages.where((m) => isSystemNoiseMessage(m)).length;

  String _messageStableKey(ConversationMessage msg, int chronologicalIndex) {
    final ts = msg.timestamp ?? '';
    final head = msg.text.length > 24 ? msg.text.substring(0, 24) : msg.text;
    return '$chronologicalIndex|${msg.role}|$ts|$head';
  }

  /// With `reverse: true`, scroll offset `0.0` is ALWAYS pinned to the exact bottom
  /// (the newest message), even while images or Markdown load asynchronously above!
  void _scrollToBottom({bool immediate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (immediate) {
        _scrollController.jumpTo(0.0);
      } else {
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _loadMessages({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = _messages.isEmpty;
        _error = null;
      });
    }
    try {
      final msgs = await _api.fetchMessages(widget.conversation.id, limit: 80);
      if (!mounted) return;
      setState(() {
        _messages = msgs;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        if (!silent) {
          _error = err.toString().replaceFirst('Exception: ', '');
        }
        _loading = false;
      });
    }
  }

  Future<void> _pickImage() async {
    try {
      final picked = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 90,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (bytes.length > 15 * 1024 * 1024) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('圖片超過 15 MB 上限')),
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _attachments.add(
          PendingAttachment(
            filename: picked.name,
            bytes: bytes,
            mimeType: 'image/${picked.name.toLowerCase().endsWith('.png') ? 'png' : 'jpeg'}',
            isImage: true,
          ),
        );
      });
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('無法選取圖片: $err')),
      );
    }
  }

  Future<void> _pickFile() async {
    try {
      final file = await FilePicker.pickFile();
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return;
      if (bytes.length > 15 * 1024 * 1024) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('檔案超過 15 MB 上限')),
        );
        return;
      }
      final lower = file.name.toLowerCase();
      final isImg = lower.endsWith('.png') ||
          lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          lower.endsWith('.webp') ||
          lower.endsWith('.gif');
      if (!mounted) return;
      setState(() {
        _attachments.add(
          PendingAttachment(
            filename: file.name,
            bytes: bytes,
            mimeType: isImg ? 'image/png' : 'application/octet-stream',
            isImage: isImg,
          ),
        );
      });
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('無法選取檔案: $err')),
      );
    }
  }

  Future<void> _sendPrompt() async {
    final prompt = _promptController.text.trim();
    if ((prompt.isEmpty && _attachments.isEmpty) || _sending) return;

    setState(() {
      _sending = true;
      _error = null;
    });

    try {
      Map<String, dynamic> res;
      if (_attachments.isNotEmpty) {
        res = await _api.uploadFiles(
          widget.conversation.id,
          List<PendingAttachment>.from(_attachments),
          prompt: prompt,
        );
      } else {
        res = await _api.sendCommand(widget.conversation.id, prompt);
      }
      if (!mounted) return;
      final ok = res['ok'] == true || res['delivered'] == true;
      if (ok) {
        _promptController.clear();
        setState(() => _attachments.clear());
      }
      final serverMsg = (res['message'] ?? '').toString().trim();
      final errCode = (res['error'] ?? '').toString().trim();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? (res['pending'] == true
                    ? '已送出至 Antigravity CLI 執行中…'
                    : '已送出至 Antigravity (${widget.conversation.shortId})')
                : '傳送失敗：${serverMsg.isNotEmpty ? serverMsg : errCode}',
          ),
        ),
      );
      if (ok) {
        await _loadMessages(silent: true);
        _scrollToBottom();
      }
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _handleLinkTap(String text, String? href, String title) async {
    if (href == null || href.trim().isEmpty) return;
    final cleanHref = href.trim();

    if (cleanHref.startsWith('conversation://')) {
      final targetId = cleanHref.replaceFirst('conversation://', '').trim();
      final matched = widget.allConversations.cast<ConversationItem?>().firstWhere(
            (c) => c != null && (c.id == targetId || c.id.startsWith(targetId)),
            orElse: () => null,
          );
      final nextConv = matched ??
          ConversationItem(
            id: targetId,
            shortId: targetId.length >= 8 ? targetId.substring(0, 8) : targetId,
            title: text.isNotEmpty ? text : targetId,
            preview: '',
            workspace: widget.conversation.workspace,
            projectName: widget.conversation.projectName,
            state: 'idle',
          );
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ConversationScreen(
            config: widget.config,
            conversation: nextConv,
            allConversations: widget.allConversations,
            wsEvents: widget.wsEvents,
          ),
        ),
      );
      return;
    }

    // Local image links (file:///...png|jpg|webp|gif or /abs/path/...png) open fullscreen Lightbox
    final imgPath = normalizeImagePathCandidate(cleanHref);
    if (imgPath != null) {
      if (!mounted) return;
      final label = text.trim().isNotEmpty ? text.trim() : imgPath.split('/').last;
      final ref = ImageAttachmentRef(path: imgPath, name: label);
      if (widget.localImageOpener != null) {
        await widget.localImageOpener!(context, ref);
      } else {
        await showImageLightboxModal(
          context,
          images: [ref],
          fetcher: _api.fetchMediaBytes,
        );
      }
      return;
    }

    final uri = Uri.tryParse(cleanHref);
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https' || uri.scheme == 'mailto')) {
      final launched = widget.externalUrlLauncher != null
          ? await widget.externalUrlLauncher!(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('無法開啟外部連結：$cleanHref')),
        );
      }
    }
  }

  void _foldAllVisible() {
    final visible = _visibleMessages;
    setState(() {
      for (var i = 0; i < visible.length; i++) {
        _foldedMessageKeys.add(_messageStableKey(visible[i], i));
      }
    });
  }

  void _expandAllVisible() {
    setState(() => _foldedMessageKeys.clear());
  }

  @override
  Widget build(BuildContext context) {
    final visibleMessages = _visibleMessages;
    final hiddenCount = _hiddenSystemCount;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.conversation.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15),
            ),
            Text(
              '${widget.conversation.projectName} • ${widget.conversation.state}',
              style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.65)),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('chat_jump_bottom_button'),
            tooltip: '跳至最新訊息',
            icon: const Icon(Icons.arrow_downward_rounded),
            onPressed: () => _scrollToBottom(),
          ),
          IconButton(
            tooltip: '重新載入對話',
            icon: const Icon(Icons.refresh),
            onPressed: () => _loadMessages(),
          ),
          PopupMenuButton<String>(
            key: const Key('chat_options_menu'),
            tooltip: '顯示設定',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) {
              if (value == 'toggle_system') {
                setState(() => _showSystemMessages = !_showSystemMessages);
              } else if (value == 'fold_all') {
                _foldAllVisible();
              } else if (value == 'expand_all') {
                _expandAllVisible();
              }
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem<String>(
                key: const Key('chat_toggle_system_item'),
                value: 'toggle_system',
                checked: _showSystemMessages,
                child: Text(
                  hiddenCount > 0
                      ? '顯示系統 / GENERIC 訊息 ($hiddenCount)'
                      : '顯示系統 / GENERIC 訊息',
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem<String>(
                value: 'fold_all',
                child: Row(
                  children: [
                    Icon(Icons.unfold_less_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('全部折疊'),
                  ],
                ),
              ),
              const PopupMenuItem<String>(
                value: 'expand_all',
                child: Row(
                  children: [
                    Icon(Icons.unfold_more_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('全部展開'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            Container(
              width: double.infinity,
              color: Colors.redAccent.withValues(alpha: 0.16),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                _error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: () => _loadMessages(),
                    child: visibleMessages.isEmpty
                        ? ListView(
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                            children: [
                              const SizedBox(height: 80),
                              Center(
                                child: Text(
                                  hiddenCount > 0
                                      ? '目前僅有 $hiddenCount 則系統 / GENERIC 訊息（已隱藏）。\n可從右上選單開啟顯示。'
                                      : 'No recent transcript messages.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.7),
                                  ),
                                ),
                              ),
                            ],
                          )
                        // Standard chat architecture (`reverse: true`):
                        // scroll offset 0.0 is permanently anchored to the bottom of the latest message.
                        : ListView.builder(
                            key: const Key('chat_message_listview'),
                            controller: _scrollController,
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
                            itemCount: visibleMessages.length,
                            itemBuilder: (_, reversedIdx) {
                              final chronoIdx = visibleMessages.length - 1 - reversedIdx;
                              final msg = visibleMessages[chronoIdx];
                              final msgKey = _messageStableKey(msg, chronoIdx);
                              return _buildBubble(msg, msgKey, chronoIdx);
                            },
                          ),
                  ),
          ),
          if (_attachments.isNotEmpty) _buildAttachmentPreviewBar(),
          Container(
            decoration: const BoxDecoration(
              color: Color(0xFF171024),
              border: Border(top: BorderSide(color: Color(0xFF34254D))),
            ),
            child: SafeArea(
              top: false,
              bottom: true,
              minimum: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 10, 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: 'Attach image',
                      icon: const Icon(Icons.image_outlined, color: Color(0xFF4FACFE)),
                      onPressed: _sending ? null : _pickImage,
                    ),
                    IconButton(
                      tooltip: 'Attach file',
                      icon: const Icon(Icons.attach_file_rounded, color: Color(0xFF8B5CF6)),
                      onPressed: _sending ? null : _pickFile,
                    ),
                    Expanded(
                      child: TextField(
                        controller: _promptController,
                        minLines: 1,
                        maxLines: 4,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _sendPrompt(),
                        decoration: const InputDecoration(
                          hintText: 'Send instruction or attach image/file...',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _sending ? null : _sendPrompt,
                      child: _sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachmentPreviewBar() {
    return Container(
      height: 76,
      width: double.infinity,
      color: const Color(0xFF1A1228),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _attachments.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, idx) {
          final att = _attachments[idx];
          return Stack(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF281D3D),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF4A356B)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (att.isImage)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(
                          att.bytes,
                          width: 42,
                          height: 42,
                          fit: BoxFit.cover,
                        ),
                      )
                    else
                      const Icon(Icons.insert_drive_file_outlined, color: Color(0xFF4FACFE)),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 130),
                      child: Text(
                        att.filename,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                    const SizedBox(width: 14),
                  ],
                ),
              ),
              Positioned(
                top: 2,
                right: 2,
                child: GestureDetector(
                  onTap: () => setState(() => _attachments.removeAt(idx)),
                  child: const CircleAvatar(
                    radius: 9,
                    backgroundColor: Colors.black54,
                    child: Icon(Icons.close, size: 12, color: Colors.white),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBubble(ConversationMessage msg, String msgKey, int chronoIdx) {
    final isUser = isUserMessageRole(msg.role);
    final isSystem = isSystemNoiseMessage(msg);
    final isFolded = _foldedMessageKeys.contains(msgKey);
    final cleanedText = cleanDisplayMessageText(msg);
    final resolvedTs = (msg.timestamp != null && msg.timestamp!.trim().isNotEmpty)
        ? msg.timestamp
        : extractMetadataTimestamp(msg.text);
    final timeLabel = formatChatMessageTime(resolvedTs);

    final mdStyle = MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: const TextStyle(fontSize: 13.5, height: 1.45, color: Color(0xFFF4EAD8)),
      h1: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
      h2: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
      h3: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Color(0xFF7DD3FC)),
      code: const TextStyle(
        fontFamily: 'monospace',
        fontSize: 12,
        color: Color(0xFFFBBF24),
        backgroundColor: Color(0xFF281D3D),
      ),
      codeblockDecoration: BoxDecoration(
        color: const Color(0xFF110B1C),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF34254D)),
      ),
      codeblockPadding: const EdgeInsets.all(10),
      blockquoteDecoration: const BoxDecoration(
        color: Color(0xFF241A36),
        border: Border(left: BorderSide(color: Color(0xFF8B5CF6), width: 3)),
      ),
      a: const TextStyle(
        color: Color(0xFF4FACFE),
        decoration: TextDecoration.underline,
        decorationColor: Color(0xFF4FACFE),
      ),
    );

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        constraints: const BoxConstraints(maxWidth: 560),
        decoration: BoxDecoration(
          color: isUser
              ? const Color(0xFF8B5CF6).withValues(alpha: 0.25)
              : (isSystem ? const Color(0xFF161022) : const Color(0xFF1C1429)),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isUser
                ? const Color(0xFF8B5CF6)
                : (isSystem ? const Color(0xFF2B2040) : const Color(0xFF34254D)),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Clickable header bar for Fold In / Fold Out
            InkWell(
              key: Key('msg_fold_header_$chronoIdx'),
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(11),
                bottom: isFolded ? const Radius.circular(11) : Radius.zero,
              ),
              onTap: () {
                setState(() {
                  if (isFolded) {
                    _foldedMessageKeys.remove(msgKey);
                  } else {
                    _foldedMessageKeys.add(msgKey);
                  }
                });
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 8, 7),
                child: Row(
                  children: [
                    Text(
                      displayRoleLabel(msg),
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.4,
                        color: isUser
                            ? const Color(0xFFFB7299)
                            : (isSystem ? Colors.white54 : const Color(0xFF4FACFE)),
                      ),
                    ),
                    if (isFolded && msg.images.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: const Color(0xFF4FACFE).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${msg.images.length} 圖',
                          style: const TextStyle(
                            fontSize: 9.5,
                            color: Color(0xFF7DD3FC),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (timeLabel.isNotEmpty) ...[
                      Text(
                        timeLabel,
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.white.withValues(alpha: 0.45),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Icon(
                      isFolded ? Icons.expand_more_rounded : Icons.expand_less_rounded,
                      size: 18,
                      color: Colors.white.withValues(alpha: 0.65),
                    ),
                  ],
                ),
              ),
            ),
            if (isFolded)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Text(
                  summarizeForFold(cleanedText),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.65),
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (cleanedText.isNotEmpty)
                      MarkdownBody(
                        data: autoLinkBareUrlsForMarkdown(cleanedText),
                        selectable: true,
                        extensionSet: md.ExtensionSet.gitHubWeb,
                        styleSheet: mdStyle,
                        onTapLink: _handleLinkTap,
                      ),
                    if (msg.images.isNotEmpty)
                      InlineImageStrip(
                        images: msg.images,
                        fetcher: _api.fetchMediaBytes,
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
