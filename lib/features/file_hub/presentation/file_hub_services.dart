import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

class _BoundedBytesSink implements Sink<List<int>> {
  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _length = 0;

  _BoundedBytesSink(this.maxBytes);

  @override
  void add(List<int> chunk) {
    if (chunk.length > maxBytes - _length) {
      throw const FormatException('ZIP decompressed data exceeds extraction safety limits.');
    }
    _length += chunk.length;
    _builder.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

class PureDartZipEngine {
  static final List<int> _crcTable = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    return c;
  });

  static int _crc32(Uint8List bytes) {
    var c = 0xffffffff;
    for (final b in bytes) {
      c = _crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
    }
    return (c ^ 0xffffffff) & 0xffffffff;
  }

  static Future<int> createZip(List<String> sourcePaths, File outZip) async {
    const maxArchiveBytes = 128 * 1024 * 1024;
    const maxEntries = 1000;
    const maxEntryBytes = 64 * 1024 * 1024;
    const maxTotalInputBytes = 128 * 1024 * 1024;
    final filesToPack = <(String, File)>[];
    final seenNames = <String>{};
    final outputPath = p.normalize(outZip.absolute.path);

    void addFile(String archiveName, File file) {
      final normalizedName = archiveName.replaceAll('\\', '/');
      if (normalizedName.isEmpty ||
          normalizedName.startsWith('/') ||
          normalizedName.split('/').contains('..') ||
          !seenNames.add(normalizedName)) {
        throw const FormatException('ZIP contains an invalid or duplicate file path.');
      }
      if (filesToPack.length >= maxEntries) {
        throw const FormatException('ZIP creation is limited to 1,000 files.');
      }
      filesToPack.add((normalizedName, file));
    }

    for (final src in sourcePaths) {
      final type = FileSystemEntity.typeSync(src, followLinks: false);
      if (type == FileSystemEntityType.file) {
        final file = File(src);
        if (p.normalize(file.absolute.path) != outputPath) {
          addFile(p.basename(src), file);
        }
      } else if (type == FileSystemEntityType.directory) {
        final baseParent = p.dirname(src);
        for (final entity in Directory(src).listSync(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File &&
              FileSystemEntity.typeSync(entity.path, followLinks: false) ==
                  FileSystemEntityType.file &&
              p.normalize(entity.absolute.path) != outputPath) {
            addFile(
              p.relative(entity.path, from: baseParent).replaceAll('\\', '/'),
              entity,
            );
          }
        }
      }
    }

    final out = BytesBuilder(copy: false);
    final centralDir = BytesBuilder(copy: false);
    var offset = 0;
    var centralSize = 0;
    var count = 0;
    var totalInputBytes = 0;
    final rawDeflate = ZLibEncoder(raw: true);

    for (final (relName, file) in filesToPack) {
      final nameBytes = utf8.encode(relName);
      if (nameBytes.length > 65535) {
        throw const FormatException('ZIP file path is too long.');
      }
      final fileLength = await file.length();
      if (fileLength > maxEntryBytes ||
          totalInputBytes + fileLength > maxTotalInputBytes) {
        throw const FormatException('ZIP creation exceeds the 128 MB safety limit.');
      }
      final rawBytes = await file.readAsBytes();
      if (rawBytes.length != fileLength ||
          rawBytes.length > maxEntryBytes ||
          totalInputBytes + rawBytes.length > maxTotalInputBytes) {
        throw const FormatException('File changed or exceeded ZIP creation limits.');
      }
      totalInputBytes += rawBytes.length;
      final crc = _crc32(rawBytes);
      final compressed = Uint8List.fromList(rawDeflate.convert(rawBytes));
      final useDeflate = compressed.length < rawBytes.length;
      final payload = useDeflate ? compressed : rawBytes;
      final method = useDeflate ? 8 : 0;

      final lfh = ByteData(30 + nameBytes.length);
      lfh.setUint32(0, 0x04034b50, Endian.little);
      lfh.setUint16(4, 20, Endian.little);
      lfh.setUint16(6, 0x0800, Endian.little);
      lfh.setUint16(8, method, Endian.little);
      lfh.setUint16(10, 0, Endian.little);
      lfh.setUint16(12, 0, Endian.little);
      lfh.setUint32(14, crc, Endian.little);
      lfh.setUint32(18, payload.length, Endian.little);
      lfh.setUint32(22, rawBytes.length, Endian.little);
      lfh.setUint16(26, nameBytes.length, Endian.little);
      lfh.setUint16(28, 0, Endian.little);
      for (var i = 0; i < nameBytes.length; i++) {
        lfh.setUint8(30 + i, nameBytes[i]);
      }

      final lfhBytes = lfh.buffer.asUint8List();
      final cdh = ByteData(46 + nameBytes.length);
      cdh.setUint32(0, 0x02014b50, Endian.little);
      cdh.setUint16(4, 20, Endian.little);
      cdh.setUint16(6, 20, Endian.little);
      cdh.setUint16(8, 0x0800, Endian.little);
      cdh.setUint16(10, method, Endian.little);
      cdh.setUint16(12, 0, Endian.little);
      cdh.setUint16(14, 0, Endian.little);
      cdh.setUint32(16, crc, Endian.little);
      cdh.setUint32(20, payload.length, Endian.little);
      cdh.setUint32(24, rawBytes.length, Endian.little);
      cdh.setUint16(28, nameBytes.length, Endian.little);
      cdh.setUint16(30, 0, Endian.little);
      cdh.setUint16(32, 0, Endian.little);
      cdh.setUint16(34, 0, Endian.little);
      cdh.setUint16(36, 0, Endian.little);
      cdh.setUint32(38, 0, Endian.little);
      cdh.setUint32(42, offset, Endian.little);
      for (var i = 0; i < nameBytes.length; i++) {
        cdh.setUint8(46 + i, nameBytes[i]);
      }

      final centralBytes = cdh.buffer.asUint8List();
      final nextOffset = offset + lfhBytes.length + payload.length;
      final nextCentralSize = centralSize + centralBytes.length;
      if (nextOffset + nextCentralSize + 22 > maxArchiveBytes) {
        throw const FormatException('ZIP archive would exceed the 128 MB safety limit.');
      }
      out.add(lfhBytes);
      out.add(payload);
      centralDir.add(centralBytes);
      offset = nextOffset;
      centralSize = nextCentralSize;
      count++;
    }

    final cdBytes = centralDir.toBytes();
    out.add(cdBytes);
    final eocd = ByteData(22);
    eocd.setUint32(0, 0x06054b50, Endian.little);
    eocd.setUint16(4, 0, Endian.little);
    eocd.setUint16(6, 0, Endian.little);
    eocd.setUint16(8, count, Endian.little);
    eocd.setUint16(10, count, Endian.little);
    eocd.setUint32(12, cdBytes.length, Endian.little);
    eocd.setUint32(16, offset, Endian.little);
    eocd.setUint16(20, 0, Endian.little);
    out.add(eocd.buffer.asUint8List());

    await outZip.writeAsBytes(out.toBytes(), flush: true);
    return count;
  }

  static String _validatedZipPath(String rootPath, String entryName) {
    // ZIP paths are POSIX paths. Reject platform-specific absolute paths,
    // drive prefixes, backslashes and traversal before joining with the root.
    if (entryName.isEmpty ||
        entryName.startsWith('/') ||
        entryName.codeUnits.contains(92) ||
        RegExp(r'^[a-zA-Z]:').hasMatch(entryName)) {
      throw const FormatException('Unsafe ZIP entry path.');
    }
    final normalizedName = p.posix.normalize(entryName);
    if (normalizedName == '.' ||
        normalizedName == '..' ||
        normalizedName.startsWith('../') ||
        normalizedName.split('/').contains('..')) {
      throw const FormatException('ZIP entry escapes extraction directory.');
    }
    final destination = p.normalize(p.joinAll([rootPath, ...normalizedName.split('/')]));
    if (!p.isWithin(rootPath, destination)) {
      throw const FormatException('ZIP entry escapes extraction directory.');
    }
    return destination;
  }

  static Future<int> extractZip(
    File zipFile,
    Directory targetDir, {
    void Function(int current, int total)? onProgress,
  }) async {
    const maxArchiveBytes = 128 * 1024 * 1024;
    const maxEntries = 1000;
    const maxEntryBytes = 64 * 1024 * 1024;
    const maxTotalExtractedBytes = 256 * 1024 * 1024;
    final archiveLength = await zipFile.length();
    if (archiveLength <= 0 || archiveLength > maxArchiveBytes) {
      throw const FormatException('ZIP archive exceeds the 128 MB safety limit.');
    }
    final bytes = await zipFile.readAsBytes();
    final data = ByteData.sublistView(bytes);
    if (!targetDir.existsSync()) targetDir.createSync(recursive: true);
    final rootPath = await targetDir.resolveSymbolicLinks();

    int eocdPos = -1;
    for (int i = bytes.length - 22; i >= 0 && i >= bytes.length - 65557; i--) {
      if (i + 4 <= bytes.length && data.getUint32(i, Endian.little) == 0x06054b50) {
        eocdPos = i;
        break;
      }
    }
    if (eocdPos < 0 || eocdPos + 22 > bytes.length) {
      throw const FormatException('Invalid ZIP archive.');
    }

    final diskNumber = data.getUint16(eocdPos + 4, Endian.little);
    final centralDirectoryDisk = data.getUint16(eocdPos + 6, Endian.little);
    final entriesOnDisk = data.getUint16(eocdPos + 8, Endian.little);
    final totalEntries = data.getUint16(eocdPos + 10, Endian.little);
    final centralDirectorySize = data.getUint32(eocdPos + 12, Endian.little);
    final centralDirectoryOffset = data.getUint32(eocdPos + 16, Endian.little);
    final archiveCommentLength = data.getUint16(eocdPos + 20, Endian.little);
    if (entriesOnDisk == 0xffff ||
        totalEntries == 0xffff ||
        centralDirectorySize == 0xffffffff ||
        centralDirectoryOffset == 0xffffffff ||
        diskNumber != 0 ||
        centralDirectoryDisk != 0 ||
        entriesOnDisk != totalEntries ||
        eocdPos + 22 + archiveCommentLength != bytes.length ||
        centralDirectoryOffset + centralDirectorySize != eocdPos) {
      throw const FormatException('Multi-disk or inconsistent ZIP archives are not supported.');
    }
    if (totalEntries > maxEntries) {
      throw const FormatException('ZIP archive contains too many entries.');
    }
    var cdPos = centralDirectoryOffset;
    final cdEnd = centralDirectoryOffset + centralDirectorySize;
    final rawInflate = ZLibDecoder(raw: true);
    int extracted = 0;
    var totalUncompressedBytes = 0;
    final seenLocalOffsets = <int>{};
    final seenDestinations = <String>{};

    for (var idx = 0; idx < totalEntries; idx++) {
      if (cdPos < 0 || cdPos + 46 > bytes.length ||
          data.getUint32(cdPos, Endian.little) != 0x02014b50) {
        throw const FormatException('Invalid ZIP central directory.');
      }
      final madeBy = data.getUint16(cdPos + 4, Endian.little);
      final centralFlags = data.getUint16(cdPos + 8, Endian.little);
      final method = data.getUint16(cdPos + 10, Endian.little);
      final expectedCrc = data.getUint32(cdPos + 16, Endian.little);
      final compSize = data.getUint32(cdPos + 20, Endian.little);
      final uncompressedSize = data.getUint32(cdPos + 24, Endian.little);
      final nameLen = data.getUint16(cdPos + 28, Endian.little);
      final extraLen = data.getUint16(cdPos + 30, Endian.little);
      final commentLen = data.getUint16(cdPos + 32, Endian.little);
      final externalAttributes = data.getUint32(cdPos + 38, Endian.little);
      final localHeaderOffset = data.getUint32(cdPos + 42, Endian.little);
      final diskStart = data.getUint16(cdPos + 34, Endian.little);
      final entryEnd = cdPos + 46 + nameLen + extraLen + commentLen;
      if (compSize == 0xffffffff ||
          uncompressedSize == 0xffffffff ||
          localHeaderOffset == 0xffffffff ||
          diskStart != 0 ||
          (centralFlags & 0x2041) != 0) {
        throw const FormatException('ZIP64, encrypted, or split entries are not supported.');
      }
      if (entryEnd > cdEnd) {
        throw const FormatException('Truncated ZIP central directory.');
      }

      final centralName = bytes.sublist(
        cdPos + 46,
        cdPos + 46 + nameLen,
      );
      final entryName = utf8.decode(
        centralName,
        allowMalformed: false,
      );
      cdPos = entryEnd;

      // Reject Unix symbolic links: they can redirect later writes outside root.
      final hostSystem = madeBy >> 8;
      final unixMode = (externalAttributes >> 16) & 0xffff;
      if (hostSystem == 3 && (unixMode & 0xf000) == 0xa000) {
        throw const FormatException('ZIP symbolic links are not supported.');
      }

      final destination = _validatedZipPath(rootPath, entryName);
      if (!seenDestinations.add(destination)) {
        throw const FormatException('ZIP contains duplicate destination paths.');
      }
      if (entryName.endsWith('/')) {
        final dir = Directory(destination);
        dir.createSync(recursive: true);
        final resolvedDir = await dir.resolveSymbolicLinks();
        if (!p.isWithin(rootPath, resolvedDir) && resolvedDir != rootPath) {
          throw const FormatException('ZIP directory resolves outside extraction root.');
        }
        continue;
      }

      if (uncompressedSize > maxEntryBytes ||
          totalUncompressedBytes + uncompressedSize > maxTotalExtractedBytes ||
          (uncompressedSize > 0 && compSize == 0) ||
          (compSize > 0 && uncompressedSize > compSize * 200)) {
        throw const FormatException('ZIP entry exceeds extraction safety limits.');
      }
      if (!seenLocalOffsets.add(localHeaderOffset) ||
          localHeaderOffset + 30 > centralDirectoryOffset ||
          localHeaderOffset + 30 > bytes.length ||
          data.getUint32(localHeaderOffset, Endian.little) != 0x04034b50) {
        throw const FormatException('Invalid ZIP local file header.');
      }
      final localFlags = data.getUint16(localHeaderOffset + 6, Endian.little);
      final localMethod = data.getUint16(localHeaderOffset + 8, Endian.little);
      final lfhNameLen = data.getUint16(localHeaderOffset + 26, Endian.little);
      final lfhExtraLen = data.getUint16(localHeaderOffset + 28, Endian.little);
      final localNameStart = localHeaderOffset + 30;
      final localNameEnd = localNameStart + lfhNameLen;
      if (localFlags != centralFlags ||
          localMethod != method ||
          lfhNameLen != centralName.length ||
          localNameEnd > centralDirectoryOffset ||
          localNameEnd > bytes.length ||
          !bytes.sublist(localNameStart, localNameEnd).asMap().entries.every(
            (entry) => entry.value == centralName[entry.key],
          )) {
        throw const FormatException('ZIP local and central headers do not match.');
      }
      final dataStart = localNameEnd + lfhExtraLen;
      final dataEnd = dataStart + compSize;
      if (dataStart < localNameEnd ||
          dataStart > centralDirectoryOffset ||
          dataEnd > centralDirectoryOffset ||
          dataEnd > bytes.length ||
          dataEnd < dataStart) {
        throw const FormatException('Invalid ZIP entry data range.');
      }
      final slice = bytes.sublist(dataStart, dataEnd);

      final remainingTotalBytes = maxTotalExtractedBytes - totalUncompressedBytes;
      final outputLimit = [
        maxEntryBytes,
        remainingTotalBytes,
        uncompressedSize,
      ].reduce((a, b) => a < b ? a : b);

      Uint8List outBytes;
      if (method == 0) {
        if (slice.length > outputLimit) {
          throw const FormatException('ZIP entry exceeds extraction safety limits.');
        }
        outBytes = Uint8List.fromList(slice);
      } else if (method == 8) {
        // Stream decompression into a bounded sink. Never let an attacker-controlled
        // DEFLATE stream allocate its full expanded size before enforcing limits.
        final boundedOutput = _BoundedBytesSink(outputLimit);
        final input = rawInflate.startChunkedConversion(boundedOutput);
        input.add(slice);
        input.close();
        outBytes = boundedOutput.takeBytes();
      } else {
        throw const FormatException('Unsupported ZIP compression method.');
      }

      if (outBytes.length != uncompressedSize) {
        throw const FormatException('ZIP entry size does not match its directory record.');
      }
      if (_crc32(outBytes) != expectedCrc) {
        throw const FormatException('ZIP entry CRC check failed.');
      }
      totalUncompressedBytes += outBytes.length;
      final outFile = File(destination);
      if (FileSystemEntity.typeSync(destination, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const FormatException('ZIP extraction will not overwrite existing files or links.');
      }
      outFile.parent.createSync(recursive: true);
      final resolvedParent = await outFile.parent.resolveSymbolicLinks();
      if (!p.isWithin(rootPath, resolvedParent) && resolvedParent != rootPath) {
        throw const FormatException('ZIP file resolves outside extraction root.');
      }
      await outFile.writeAsBytes(outBytes, flush: true);
      extracted++;
      onProgress?.call(idx + 1, totalEntries);
    }
    if (cdPos != cdEnd) {
      throw const FormatException('ZIP central directory size is inconsistent.');
    }
    return extracted;
  }
}
