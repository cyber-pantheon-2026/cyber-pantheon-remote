import 'package:flutter/material.dart';
import '../models/remote_models.dart';
import '../services/image_cache_service.dart';

/// Opens the fullscreen pinch-zoom/drag image lightbox modal.
Future<void> showImageLightboxModal(
  BuildContext context, {
  required List<ImageAttachmentRef> images,
  required MediaBytesFetcher fetcher,
  int initialIndex = 0,
  ImageCacheService? cacheService,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close image preview',
    barrierColor: Colors.black.withValues(alpha: 0.92),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, _, __) => ImageLightboxDialog(
      images: images,
      initialIndex: initialIndex,
      fetcher: fetcher,
      cacheService: cacheService ?? ImageCacheService.instance,
    ),
    transitionBuilder: (_, anim, __, child) => FadeTransition(
      opacity: anim,
      child: child,
    ),
  );
}

/// Compact horizontal strip of rounded image thumbnails rendered inside a chat bubble.
class InlineImageStrip extends StatelessWidget {
  final List<ImageAttachmentRef> images;
  final MediaBytesFetcher fetcher;
  final ImageCacheService? cacheService;

  const InlineImageStrip({
    super.key,
    required this.images,
    required this.fetcher,
    this.cacheService,
  });

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    final cache = cacheService ?? ImageCacheService.instance;

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: SizedBox(
        height: 118,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: images.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (ctx, idx) {
            final img = images[idx];
            return _InlineImageThumb(
              image: img,
              fetcher: fetcher,
              cacheService: cache,
              onTap: () => showImageLightboxModal(
                ctx,
                images: images,
                initialIndex: idx,
                fetcher: fetcher,
                cacheService: cache,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _InlineImageThumb extends StatefulWidget {
  final ImageAttachmentRef image;
  final MediaBytesFetcher fetcher;
  final ImageCacheService cacheService;
  final VoidCallback onTap;

  const _InlineImageThumb({
    required this.image,
    required this.fetcher,
    required this.cacheService,
    required this.onTap,
  });

  @override
  State<_InlineImageThumb> createState() => _InlineImageThumbState();
}

class _InlineImageThumbState extends State<_InlineImageThumb> {
  CachedImageResult? _result;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _InlineImageThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image.path != widget.image.path) {
      _load();
    }
  }

  Future<void> _load({bool forceRefresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.cacheService.loadImage(
        widget.image.path,
        widget.fetcher,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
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

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _error != null ? () => _load(forceRefresh: true) : widget.onTap,
      child: Container(
        width: 146,
        decoration: BoxDecoration(
          color: const Color(0xFF140D20),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: const Color(0xFF423060)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_loading)
              const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.broken_image_outlined,
                      size: 22,
                      color: Colors.amberAccent,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.image.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10.5, color: Colors.white70),
                    ),
                    const Text(
                      'Tap to retry',
                      style: TextStyle(fontSize: 9.5, color: Color(0xFF4FACFE)),
                    ),
                  ],
                ),
              )
            else if (_result != null)
              Image.memory(
                _result!.bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => const Center(
                  child: Icon(Icons.broken_image_outlined, color: Colors.white54),
                ),
              ),
            if (_result != null && _result!.fromCache)
              Positioned(
                top: 5,
                right: 5,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: const Color(0xFF4ADE80).withValues(alpha: 0.65),
                    ),
                  ),
                  child: const Text(
                    'Cached',
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF4ADE80),
                    ),
                  ),
                ),
              ),
            if (_error == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.8),
                      ],
                    ),
                  ),
                  child: Text(
                    widget.image.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Fullscreen Pinch-Zoom / Drag / Double-Tap Image Lightbox Modal with multi-image PageView.
class ImageLightboxDialog extends StatefulWidget {
  final List<ImageAttachmentRef> images;
  final int initialIndex;
  final MediaBytesFetcher fetcher;
  final ImageCacheService cacheService;

  const ImageLightboxDialog({
    super.key,
    required this.images,
    required this.fetcher,
    required this.cacheService,
    this.initialIndex = 0,
  });

  @override
  State<ImageLightboxDialog> createState() => _ImageLightboxDialogState();
}

class _ImageLightboxDialogState extends State<ImageLightboxDialog> {
  late final PageController _pageController;
  late int _currentIndex;
  bool _isZoomed = false;
  final Map<int, bool> _cachedFlags = {};
  final Map<int, int> _reloadSeq = {};

  @override
  void initState() {
    super.initState();
    final safeIdx = widget.images.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.images.length - 1);
    _currentIndex = safeIdx;
    _pageController = PageController(initialPage: safeIdx);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _triggerReloadCurrent() {
    setState(() {
      _reloadSeq[_currentIndex] = (_reloadSeq[_currentIndex] ?? 0) + 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.images.isEmpty) {
      return const SizedBox.shrink();
    }
    final active = widget.images[_currentIndex];
    final isCached = _cachedFlags[_currentIndex] == true;

    return Material(
      color: Colors.transparent,
      child: Stack(
        children: [
          Positioned.fill(
            child: PageView.builder(
              controller: _pageController,
              physics: _isZoomed
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              itemCount: widget.images.length,
              onPageChanged: (idx) {
                setState(() {
                  _currentIndex = idx;
                  _isZoomed = false;
                });
              },
              itemBuilder: (_, idx) {
                final img = widget.images[idx];
                return _ZoomableLightboxPage(
                  key: ValueKey('${img.path}_${_reloadSeq[idx] ?? 0}'),
                  image: img,
                  fetcher: widget.fetcher,
                  cacheService: widget.cacheService,
                  forceRefresh: (_reloadSeq[idx] ?? 0) > 0,
                  onCacheState: (fromCache) {
                    if (mounted && _cachedFlags[idx] != fromCache) {
                      setState(() => _cachedFlags[idx] = fromCache);
                    }
                  },
                  onZoomChanged: (zoomed) {
                    if (mounted && idx == _currentIndex && _isZoomed != zoomed) {
                      setState(() => _isZoomed = zoomed);
                    }
                  },
                );
              },
            ),
          ),

          // Top translucent bar (SafeArea)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.78),
                    Colors.transparent,
                  ],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 8, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              active.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                if (widget.images.length > 1) ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '${_currentIndex + 1} / ${widget.images.length}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (isCached)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF4ADE80)
                                          .withValues(alpha: 0.2),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: const Color(0xFF4ADE80)
                                            .withValues(alpha: 0.6),
                                      ),
                                    ),
                                    child: const Text(
                                      'Cached',
                                      style: TextStyle(
                                        color: Color(0xFF4ADE80),
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Reload from host',
                        icon: const Icon(Icons.refresh_rounded, color: Colors.white),
                        onPressed: _triggerReloadCurrent,
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: const Icon(Icons.close_rounded, color: Colors.white),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Bottom hint bar (SafeArea)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.72),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: Text(
                      'Pinch to zoom · Drag to pan · Double-tap to zoom / reset',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ZoomableLightboxPage extends StatefulWidget {
  final ImageAttachmentRef image;
  final MediaBytesFetcher fetcher;
  final ImageCacheService cacheService;
  final bool forceRefresh;
  final ValueChanged<bool> onCacheState;
  final ValueChanged<bool> onZoomChanged;

  const _ZoomableLightboxPage({
    super.key,
    required this.image,
    required this.fetcher,
    required this.cacheService,
    required this.forceRefresh,
    required this.onCacheState,
    required this.onZoomChanged,
  });

  @override
  State<_ZoomableLightboxPage> createState() => _ZoomableLightboxPageState();
}

class _ZoomableLightboxPageState extends State<_ZoomableLightboxPage> {
  final TransformationController _transform = TransformationController();
  TapDownDetails? _doubleTapDetails;
  CachedImageResult? _result;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_handleTransformChanged);
    _load(forceRefresh: widget.forceRefresh);
  }

  @override
  void dispose() {
    _transform.removeListener(_handleTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  void _handleTransformChanged() {
    final scale = _transform.value.getMaxScaleOnAxis();
    widget.onZoomChanged(scale > 1.05);
  }

  Future<void> _load({bool forceRefresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.cacheService.loadImage(
        widget.image.path,
        widget.fetcher,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _loading = false;
      });
      widget.onCacheState(res.fromCache);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  void _handleDoubleTap() {
    final currentScale = _transform.value.getMaxScaleOnAxis();
    if (currentScale > 1.15) {
      _transform.value = Matrix4.identity();
      return;
    }
    const targetScale = 2.8;
    final pos = _doubleTapDetails?.localPosition ?? Offset.zero;
    final dx = -pos.dx * (targetScale - 1);
    final dy = -pos.dy * (targetScale - 1);
    final m = Matrix4.identity()
      ..setEntry(0, 0, targetScale)
      ..setEntry(1, 1, targetScale)
      ..setEntry(0, 3, dx)
      ..setEntry(1, 3, dy);
    _transform.value = m;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 36),
              const SizedBox(height: 10),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => _load(forceRefresh: true),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      onDoubleTapDown: (d) => _doubleTapDetails = d,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 0.8,
        maxScale: 6.0,
        panEnabled: true,
        scaleEnabled: true,
        child: Center(
          child: Image.memory(
            _result!.bytes,
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        ),
      ),
    );
  }
}
