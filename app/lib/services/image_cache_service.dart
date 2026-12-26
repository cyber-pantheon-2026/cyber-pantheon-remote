import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'remote_api.dart';

typedef MediaBytesFetcher = Future<MediaFetchResult> Function(
  String absPath, {
  String? ifNoneMatch,
});

class CachedImageResult {
  final Uint8List bytes;
  final bool fromCache;
  final String? etag;

  const CachedImageResult({
    required this.bytes,
    required this.fromCache,
    this.etag,
  });
}

class ImageCacheStats {
  final int fileCount;
  final int totalBytes;

  const ImageCacheStats({
    required this.fileCount,
    required this.totalBytes,
  });
}

/// Two-tier local image cache (in-memory LRU + persistent disk cache under temp dir)
/// with SHA-256 keyed filenames and automatic 100 MB disk budget pruning.
class ImageCacheService {
  static final ImageCacheService instance = ImageCacheService();

  final Directory? _overrideCacheDir;
  final int maxMemoryEntries;
  final int maxDiskBytes;
  final bool enableDiskCache;

  final LinkedHashMap<String, Uint8List> _memoryLru =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<CachedImageResult>> _inFlight = {};
  Directory? _resolvedDir;

  ImageCacheService({
    Directory? overrideCacheDir,
    this.maxMemoryEntries = 24,
    this.maxDiskBytes = 100 * 1024 * 1024, // 100 MB
    this.enableDiskCache = true,
  }) : _overrideCacheDir = overrideCacheDir;

  static String hashKey(String absPath) {
    return sha256.convert(utf8.encode(absPath)).toString();
  }

  Future<Directory> _ensureCacheDir() async {
    if (_resolvedDir != null) {
      if (!await _resolvedDir!.exists()) {
        await _resolvedDir!.create(recursive: true);
      }
      return _resolvedDir!;
    }
    final base = _overrideCacheDir ?? await getTemporaryDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}remote_image_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _resolvedDir = dir;
    return dir;
  }

  void _putMemory(String key, Uint8List bytes) {
    _memoryLru.remove(key);
    _memoryLru[key] = bytes;
    while (_memoryLru.length > maxMemoryEntries) {
      _memoryLru.remove(_memoryLru.keys.first);
    }
  }

  Uint8List? _getMemory(String key) {
    final hit = _memoryLru.remove(key);
    if (hit != null) {
      _memoryLru[key] = hit;
    }
    return hit;
  }

  Future<CachedImageResult> loadImage(
    String absPath,
    MediaBytesFetcher fetcher, {
    bool forceRefresh = false,
  }) {
    final key = hashKey(absPath);

    if (!forceRefresh) {
      final memHit = _getMemory(key);
      if (memHit != null) {
        return Future.value(
          CachedImageResult(bytes: memHit, fromCache: true),
        );
      }
      final existing = _inFlight[key];
      if (existing != null) return existing;
    }

    final future = _loadFromDiskOrNetwork(
      absPath,
      key,
      fetcher,
      forceRefresh: forceRefresh,
    );
    _inFlight[key] = future;
    future.whenComplete(() {
      if (_inFlight[key] == future) {
        _inFlight.remove(key);
      }
    });
    return future;
  }

  Future<CachedImageResult> _loadFromDiskOrNetwork(
    String absPath,
    String key,
    MediaBytesFetcher fetcher, {
    required bool forceRefresh,
  }) async {
    Directory? dir;
    File? imgFile;
    File? etagFile;
    String? savedEtag;

    if (enableDiskCache) {
      try {
        dir = await _ensureCacheDir();
        imgFile = File('${dir.path}${Platform.pathSeparator}$key.img');
        etagFile = File('${dir.path}${Platform.pathSeparator}$key.etag');
        if (await etagFile.exists()) {
          savedEtag = (await etagFile.readAsString()).trim();
        }

        if (!forceRefresh && await imgFile.exists()) {
          final bytes = await imgFile.readAsBytes();
          if (bytes.isNotEmpty) {
            _putMemory(key, bytes);
            // Touch mtime so LRU pruning preserves recently viewed images
            try {
              await imgFile.setLastModified(DateTime.now());
            } catch (_) {
              // Ignore mtime update failures on restricted filesystems
            }
            return CachedImageResult(
              bytes: bytes,
              fromCache: true,
              etag: savedEtag,
            );
          }
        }
      } catch (_) {
        // Fall back cleanly to network fetch if disk cache unavailable
      }
    }

    final fetched = await fetcher(
      absPath,
      ifNoneMatch: forceRefresh ? savedEtag : null,
    );

    if (fetched.notModified && imgFile != null && await imgFile.exists()) {
      final bytes = await imgFile.readAsBytes();
      if (bytes.isNotEmpty) {
        _putMemory(key, bytes);
        return CachedImageResult(
          bytes: bytes,
          fromCache: true,
          etag: fetched.etag ?? savedEtag,
        );
      }
    }

    final bytes = fetched.bytes;
    if (bytes == null || bytes.isEmpty) {
      throw const RemoteApiException('MEDIA_EMPTY', '圖片內容為空');
    }

    _putMemory(key, bytes);

    if (imgFile != null) {
      try {
        await imgFile.writeAsBytes(bytes, flush: true);
        if (etagFile != null && fetched.etag != null && fetched.etag!.isNotEmpty) {
          await etagFile.writeAsString(fetched.etag!, flush: true);
        }
        await _pruneDiskCacheIfNeeded(dir!);
      } catch (_) {
        // Ignore non-fatal disk write error
      }
    }

    return CachedImageResult(
      bytes: bytes,
      fromCache: false,
      etag: fetched.etag,
    );
  }

  Future<void> _pruneDiskCacheIfNeeded(Directory dir) async {
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      var total = 0;

      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.img')) {
          final st = await entity.stat();
          total += st.size;
          entries.add((file: entity, size: st.size, modified: st.modified));
        }
      }

      if (total <= maxDiskBytes) return;

      // Sort oldest first and prune down to 85% budget
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      final targetBytes = (maxDiskBytes * 0.85).round();

      for (final entry in entries) {
        if (total <= targetBytes) break;
        try {
          await entry.file.delete();
          final etagPath =
              '${entry.file.path.substring(0, entry.file.path.length - 4)}.etag';
          final etagFile = File(etagPath);
          if (await etagFile.exists()) {
            await etagFile.delete();
          }
          total -= entry.size;
        } catch (_) {
          // Continue pruning remaining entries
        }
      }
    } catch (_) {
      // Ignore prune failures
    }
  }

  Future<ImageCacheStats> getCacheStats() async {
    try {
      final dir = await _ensureCacheDir();
      var count = 0;
      var total = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.img')) {
          final st = await entity.stat();
          count++;
          total += st.size;
        }
      }
      return ImageCacheStats(fileCount: count, totalBytes: total);
    } catch (_) {
      return const ImageCacheStats(fileCount: 0, totalBytes: 0);
    }
  }

  Future<void> clearCache() async {
    _memoryLru.clear();
    _inFlight.clear();
    try {
      final dir = await _ensureCacheDir();
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File) {
            try {
              await entity.delete();
            } catch (_) {
              // Ignore individual file errors
            }
          }
        }
      }
    } catch (_) {
      // Ignore cleanup errors
    }
  }
}
