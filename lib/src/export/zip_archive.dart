import 'dart:convert';
import 'dart:typed_data';

/// Minimal zero-dependency PKZIP archive builder (STORE method 0 + CRC-32).
///
/// Used for multi-file browser downloads and optional native ZIP exports
/// without pulling in external archive packages.
class ZipArchiveBuilder {
  final List<_ZipEntry> _entries = [];

  void addFile(String fileName, Uint8List bytes) {
    _entries.add(_ZipEntry(nameBytes: utf8.encode(fileName), data: bytes));
  }

  Uint8List build() {
    final output = BytesBuilder(copy: false);
    final centralDirectory = BytesBuilder(copy: false);
    var offset = 0;

    for (final entry in _entries) {
      final crc = _crc32(entry.data);
      final nameLen = entry.nameBytes.length;
      final dataLen = entry.data.length;

      // Local file header (30 bytes + filename).
      final localHeader = ByteData(30);
      localHeader.setUint32(0, 0x04034b50, Endian.little);
      localHeader.setUint16(4, 20, Endian.little); // version needed: 2.0
      localHeader.setUint16(6, 0x0800, Endian.little); // UTF-8 filename flag
      localHeader.setUint16(8, 0, Endian.little); // STORE (no compression)
      localHeader.setUint16(10, 0, Endian.little); // mod time
      localHeader.setUint16(12, 0, Endian.little); // mod date
      localHeader.setUint32(14, crc, Endian.little);
      localHeader.setUint32(18, dataLen, Endian.little);
      localHeader.setUint32(22, dataLen, Endian.little);
      localHeader.setUint16(26, nameLen, Endian.little);
      localHeader.setUint16(28, 0, Endian.little); // extra len

      output.add(localHeader.buffer.asUint8List());
      output.add(entry.nameBytes);
      output.add(entry.data);

      // Central directory file header (46 bytes + filename).
      final central = ByteData(46);
      central.setUint32(0, 0x02014b50, Endian.little);
      central.setUint16(4, 20, Endian.little); // version made by
      central.setUint16(6, 20, Endian.little); // version needed
      central.setUint16(8, 0x0800, Endian.little); // UTF-8 flag
      central.setUint16(10, 0, Endian.little); // STORE
      central.setUint16(12, 0, Endian.little);
      central.setUint16(14, 0, Endian.little);
      central.setUint32(16, crc, Endian.little);
      central.setUint32(20, dataLen, Endian.little);
      central.setUint32(24, dataLen, Endian.little);
      central.setUint16(28, nameLen, Endian.little);
      central.setUint16(30, 0, Endian.little); // extra len
      central.setUint16(32, 0, Endian.little); // comment len
      central.setUint16(34, 0, Endian.little); // disk number start
      central.setUint16(36, 0, Endian.little); // internal attrs
      central.setUint32(38, 0, Endian.little); // external attrs
      central.setUint32(42, offset, Endian.little);

      centralDirectory.add(central.buffer.asUint8List());
      centralDirectory.add(entry.nameBytes);

      offset += 30 + nameLen + dataLen;
    }

    final centralBytes = centralDirectory.toBytes();
    final centralOffset = offset;

    // End of central directory record (22 bytes).
    final eocd = ByteData(22);
    eocd.setUint32(0, 0x06054b50, Endian.little);
    eocd.setUint16(4, 0, Endian.little);
    eocd.setUint16(6, 0, Endian.little);
    eocd.setUint16(8, _entries.length, Endian.little);
    eocd.setUint16(10, _entries.length, Endian.little);
    eocd.setUint32(12, centralBytes.length, Endian.little);
    eocd.setUint32(16, centralOffset, Endian.little);
    eocd.setUint16(20, 0, Endian.little);

    output.add(centralBytes);
    output.add(eocd.buffer.asUint8List());
    return output.toBytes();
  }

  static final Uint32List _crcTable = _buildCrcTable();

  static Uint32List _buildCrcTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[i] = c;
    }
    return table;
  }

  static int _crc32(Uint8List data) {
    var crc = 0xffffffff;
    for (var i = 0; i < data.length; i++) {
      crc = _crcTable[(crc ^ data[i]) & 0xff] ^ (crc >>> 8);
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }
}

class _ZipEntry {
  const _ZipEntry({required this.nameBytes, required this.data});
  final List<int> nameBytes;
  final Uint8List data;
}
