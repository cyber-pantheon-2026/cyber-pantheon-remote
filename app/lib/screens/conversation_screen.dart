import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/remote_models.dart';
import '../services/remote_api.dart';
import '../widgets/image_preview_widgets.dart';

class ConversationScreen extends StatefulWidget {
  final ServerConfig config;
  final ConversationItem conversation;
  final List<ConversationItem> allConversations;

  const ConversationScreen({
    super.key,
    required this.config,
    required this.conversation,
    this.allConversations = const [],
  });

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> {
  late final RemoteApiClient _api;
  final TextEditingController _promptController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();

  List<ConversationMessage> _messages = const [];
  final List<PendingAttachment> _attachments = [];
  bool _loading = true;
  bool _sending = false;
  bool _initialScrolled = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _api = RemoteApiClient(widget.config);
    _loadMessages(jumpToBottom: true);
  }

  @override
  void dispose() {
    _promptController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool get _isNearBottom {
    if (!_scrollController.hasClients) return true;
    final pos = _scrollController.position;
    return (pos.maxScrollExtent - pos.pixels) <= 140;
  }

  void _scrollToBottom({bool immediate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (immediate) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _loadMessages({bool jumpToBottom = false}) async {
    final wasNearBottom = _isNearBottom;
    setState(() {
      _loading = _messages.isEmpty;
      _error = null;
    });
    try {
      final msgs = await _api.fetchMessages(widget.conversation.id, limit: 50);
      if (!mounted) return;
      setState(() {
        _messages = msgs;
        _loading = false;
      });
      if (jumpToBottom || !_initialScrolled) {
        _initialScrolled = true;
        _scrollToBottom(immediate: true);
      } else if (wasNearBottom) {
        _scrollToBottom();
      }
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.toString().replaceFirst('Exception: ', '');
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
      _promptController.clear();
      setState(() => _attachments.clear());
      final ok = res['ok'] == true || res['delivered'] == true;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? '已送出至 Antigravity (${widget.conversation.shortId})'
                : '伺服器回應: ${res['error'] ?? res.toString()}',
          ),
        ),
      );
      await _loadMessages(jumpToBottom: false);
      _scrollToBottom();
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
          ),
        ),
      );
      return;
    }

    // Open local file:// or absolute image paths directly in the fullscreen lightbox modal
    final imgPath = normalizeImagePathCandidate(cleanHref);
    if (imgPath != null) {
      if (!mounted) return;
      final label = text.trim().isNotEmpty ? text.trim() : imgPath.split('/').last;
      await showImageLightboxModal(
        context,
        images: [ImageAttachmentRef(path: imgPath, name: label)],
        fetcher: _api.fetchMediaBytes,
      );
      return;
    }

    final uri = Uri.tryParse(cleanHref);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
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
            tooltip: 'Jump to latest',
            icon: const Icon(Icons.arrow_downward_rounded),
            onPressed: () => _scrollToBottom(),
          ),
          IconButton(
            tooltip: 'Reload transcript',
            icon: const Icon(Icons.refresh),
            onPressed: () => _loadMessages(),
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
                    child: _messages.isEmpty
                        ? ListView(
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                            children: const [
                              SizedBox(height: 80),
                              Center(child: Text('No recent transcript messages.')),
                            ],
                          )
                        : ListView.builder(
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                            itemCount: _messages.length,
                            itemBuilder: (_, index) => _buildBubble(_messages[index]),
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

  Widget _buildBubble(ConversationMessage msg) {
    final isUser = msg.role == 'user';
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
      ),
    );

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(maxWidth: 560),
        decoration: BoxDecoration(
          color: isUser
              ? const Color(0xFF8B5CF6).withValues(alpha: 0.25)
              : const Color(0xFF1C1429),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isUser ? const Color(0xFF8B5CF6) : const Color(0xFF34254D),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              msg.role.toUpperCase(),
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: isUser ? const Color(0xFFFB7299) : const Color(0xFF4FACFE),
              ),
            ),
            const SizedBox(height: 6),
            MarkdownBody(
              data: msg.text,
              selectable: true,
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
    );
  }
}
