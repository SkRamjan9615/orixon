import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:orixon/features/file_hub/presentation/file_hub_services.dart';

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (0xedb88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

Uint8List _storedZip(String name, List<int> payload, {bool corruptCrc = false}) {
  final nameBytes = name.codeUnits;
  final crc = _crc32(payload) ^ (corruptCrc ? 1 : 0);
  final local = ByteData(30 + nameBytes.length + payload.length);
  local.setUint32(0, 0x04034b50, Endian.little);
  local.setUint16(4, 20, Endian.little);
  local.setUint16(6, 0x0800, Endian.little);
  local.setUint16(8, 0, Endian.little);
  local.setUint32(14, crc, Endian.little);
  local.setUint32(18, payload.length, Endian.little);
  local.setUint32(22, payload.length, Endian.little);
  local.setUint16(26, nameBytes.length, Endian.little);
  for (var i = 0; i < nameBytes.length; i++) {
    local.setUint8(30 + i, nameBytes[i]);
  }
  for (var i = 0; i < payload.length; i++) {
    local.setUint8(30 + nameBytes.length + i, payload[i]);
  }

  final centralOffset = local.lengthInBytes;
  final central = ByteData(46 + nameBytes.length);
  central.setUint32(0, 0x02014b50, Endian.little);
  central.setUint16(4, 20, Endian.little);
  central.setUint16(6, 20, Endian.little);
  central.setUint16(8, 0x0800, Endian.little);
  central.setUint16(10, 0, Endian.little);
  central.setUint32(16, crc, Endian.little);
  central.setUint32(20, payload.length, Endian.little);
  central.setUint32(24, payload.length, Endian.little);
  central.setUint16(28, nameBytes.length, Endian.little);
  central.setUint32(42, 0, Endian.little);
  for (var i = 0; i < nameBytes.length; i++) {
    central.setUint8(46 + i, nameBytes[i]);
  }

  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, 1, Endian.little);
  eocd.setUint16(10, 1, Endian.little);
  eocd.setUint32(12, central.lengthInBytes, Endian.little);
  eocd.setUint32(16, centralOffset, Endian.little);

  return Uint8List.fromList([
    ...local.buffer.asUint8List(),
    ...central.buffer.asUint8List(),
    ...eocd.buffer.asUint8List(),
  ]);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('orixon_zip_security_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('extracts a valid stored entry and verifies its contents', () async {
    final archive = File('${tempDir.path}/valid.zip');
    await archive.writeAsBytes(_storedZip('folder/video.txt', 'safe'.codeUnits));
    final target = Directory('${tempDir.path}/out');

    final count = await PureDartZipEngine.extractZip(archive, target);

    expect(count, 1);
    expect(await File('${target.path}/folder/video.txt').readAsString(), 'safe');
  });

  test('rejects parent traversal without writing outside extraction root', () async {
    final archive = File('${tempDir.path}/traversal.zip');
    await archive.writeAsBytes(_storedZip('../outside.txt', 'blocked'.codeUnits));
    final target = Directory('${tempDir.path}/out');

    await expectLater(
      PureDartZipEngine.extractZip(archive, target),
      throwsA(isA<FormatException>()),
    );
    expect(await File('${tempDir.path}/outside.txt').exists(), isFalse);
  });

  test('rejects entries with an invalid CRC', () async {
    final archive = File('${tempDir.path}/bad_crc.zip');
    await archive.writeAsBytes(
      _storedZip('bad.txt', 'payload'.codeUnits, corruptCrc: true),
    );

    await expectLater(
      PureDartZipEngine.extractZip(archive, Directory('${tempDir.path}/out')),
      throwsA(isA<FormatException>()),
    );
  });
}
