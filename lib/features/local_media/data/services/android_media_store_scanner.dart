import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';

class ScannedVideo {
  const ScannedVideo({
    required this.uri,
    required this.fileName,
    required this.mimeType,
    required this.sizeBytes,
    required this.dateModifiedSeconds,
    required this.durationMs,
    required this.folderName,
  });

  final String uri;
  final String fileName;
  final String? mimeType;
  final int sizeBytes;
  final int dateModifiedSeconds;
  final int durationMs;
  final String folderName;

  factory ScannedVideo.fromMap(Map<Object?, Object?> map) {
    final uri = map['uri'];
    final fileName = map['fileName'];
    final sizeBytes = map['sizeBytes'];
    final dateModified = map['dateModified'];
    final durationMs = map['durationMs'];

    if (uri is! String ||
        uri.isEmpty ||
        fileName is! String ||
        fileName.isEmpty ||
        sizeBytes is! num ||
        dateModified is! num ||
        durationMs is! num) {
      throw const FormatException('Invalid video metadata from Android.');
    }

    final mimeType = map['mimeType'];
    final folderName = map['folderName'];

    return ScannedVideo(
      uri: uri,
      fileName: fileName,
      mimeType: mimeType is String ? mimeType : null,
      sizeBytes: sizeBytes.toInt(),
      dateModifiedSeconds: dateModified.toInt(),
      durationMs: durationMs.toInt(),
      folderName: folderName is String ? folderName : '',
    );
  }
}

class AndroidMediaStoreScanner {
  AndroidMediaStoreScanner({MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel('com.example.orixon/local_media');

  final MethodChannel _channel;
  final Map<String, Future<Uint8List?>> _thumbnailCache = {};
  Future<Directory>? _diskCacheDirectory;

  Future<Directory> _getDiskCacheDirectory() {
    return _diskCacheDirectory ??= getApplicationSupportDirectory().then((root) async {
      final directory = Directory(p.join(root.path, 'orixon_thumbs_v2'));
      await directory.create(recursive: true);
      return directory;
    });
  }

  Future<String> _thumbnailCacheKey(String uri, int width, int height) async {
    var source = uri;
    if (!uri.startsWith('content://')) {
      try {
        final stat = await File(uri).stat();
        source = '$uri|${stat.size}|${stat.modified.microsecondsSinceEpoch}';
      } catch (_) {}
    }
    var hash = 0x811c9dc5;
    for (final unit in '$source|$width|$height'.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  Future<Uint8List?> getVideoThumbnail(
    String uri, {
    int maxWidth = 512,
    int maxHeight = 288,
  }) {
    if (uri.isEmpty) return Future.value(null);

    final cacheKey = '$uri|$maxWidth|$maxHeight';
    return _thumbnailCache.putIfAbsent(cacheKey, () async {
      try {
        final directory = await _getDiskCacheDirectory();
        final fileName = await _thumbnailCacheKey(uri, maxWidth, maxHeight);
        final cachedFile = File(p.join(directory.path, '$fileName.thumb'));
        if (await cachedFile.exists()) {
          final cached = await cachedFile.readAsBytes();
          if (cached.isNotEmpty) return cached;
        }
        final bytes = await _channel.invokeMethod<Uint8List>('getVideoThumbnail', {
          'uri': uri,
          'maxWidth': maxWidth,
          'maxHeight': maxHeight,
        });
        if (bytes != null && bytes.isNotEmpty) {
          try {
            await cachedFile.writeAsBytes(bytes, flush: true);
          } catch (_) {}
        }
        return bytes;
      } on PlatformException {
        return null;
      } on MissingPluginException {
        return null;
      } on FileSystemException {
        return null;
      }
    });
  }

  Future<bool> hasVideoPermission() async {
    return await _channel.invokeMethod<bool>('hasVideoPermission') ?? false;
  }

  Future<bool> requestVideoPermission() async {
    return await _channel.invokeMethod<bool>('requestVideoPermission') ?? false;
  }

  Future<List<ScannedVideo>> scanVideos() async {
    final result = await _channel.invokeMethod<List<dynamic>>('scanVideos');

    if (result == null) {
      return const [];
    }

    return result
        .map((item) {
          if (item is! Map) {
            throw const FormatException('Invalid video entry from Android.');
          }
          return ScannedVideo.fromMap(Map<Object?, Object?>.from(item));
        })
        .toList(growable: false);
  }
}
