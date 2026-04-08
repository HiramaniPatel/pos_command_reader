import '../services/apdu_service.dart'; // reuse parseTlvRecursive, hexToBytes, bytesToHex

/// Represents one entry from the Application File Locator (tag 94).
/// AFL format: SFI(5b) | rec_start(8b) | rec_end(8b) | num_sda_records(8b) per 4-byte group.
class AflEntry {
  final int sfi; // Short File Identifier (1-30)
  final int recordStart; // First record number to read
  final int recordEnd; // Last record number to read
  final int
      sdaRecords; // Records included in SDA (not used for reading, kept for completeness)
  AflEntry(
      {required this.sfi,
      required this.recordStart,
      required this.recordEnd,
      required this.sdaRecords});
  @override
  String toString() =>
      'AflEntry(SFI=$sfi rec=$recordStart-$recordEnd sda=$sdaRecords)';
}

/// Parses the raw value bytes of EMV tag 94 (Application File Locator).
/// Returns a list of AflEntry in the order specified by the card.
/// Returns [] if data is empty, malformed, or length is not a multiple of 4.
List<AflEntry> parseAfl(List<int> aflBytes) {
  if (aflBytes.isEmpty || aflBytes.length % 4 != 0) return [];
  final entries = <AflEntry>[];
  for (int i = 0; i < aflBytes.length; i += 4) {
    final byte0 = aflBytes[i];
    final sfi = (byte0 >> 3) & 0x1F; // upper 5 bits of byte 0
    final recStart = aflBytes[i + 1];
    final recEnd = aflBytes[i + 2];
    final sdaRecs = aflBytes[i + 3];
    if (sfi == 0 || recStart == 0 || recEnd < recStart)
      continue; // invalid entry
    entries.add(AflEntry(
        sfi: sfi,
        recordStart: recStart,
        recordEnd: recEnd,
        sdaRecords: sdaRecs));
  }
  return entries;
}

/// Converts an AflEntry into the list of READ RECORD APDU command hex strings
/// using the standard formula: P1 = record, P2 = (SFI<<3)|4, Le = 00
List<Map<String, String>> aflEntryToReadRecordCommands(AflEntry entry) {
  final cmds = <Map<String, String>>[];
  for (int rec = entry.recordStart; rec <= entry.recordEnd; rec++) {
    final p2 = ((entry.sfi << 3) | 4) & 0xFF;
    final p1Hex = rec.toRadixString(16).padLeft(2, '0').toUpperCase();
    final p2Hex = p2.toRadixString(16).padLeft(2, '0').toUpperCase();
    final commandHex = '00B2${p1Hex}${p2Hex}00';
    final key = 'READ_RECORD_${rec}_SFI${entry.sfi}';
    cmds.add({
      'name': key,
      'command': commandHex,
      'sfi': '${entry.sfi}',
      'record': '$rec'
    });
  }
  return cmds;
}

/// Top-level entry point: given the hex string of a GPO response (with or without SW 9000),
/// extract tag 94 and convert it into the exact list of READ RECORD commands to send.
/// Returns null if tag 94 is not found — caller should fall back to brute-force.
List<Map<String, String>>? buildReadRecordCommandsFromGpoResponse(
    String gpoResponseHex) {
  try {
    // Strip trailing SW word (last 4 hex chars = 2 bytes)
    final dataHex = gpoResponseHex.length >= 4
        ? gpoResponseHex.substring(0, gpoResponseHex.length - 4)
        : gpoResponseHex;
    if (dataHex.isEmpty) return null;
    final tlv = parseTlvRecursive(hexToBytes(dataHex));
    // Tag 94 may be at top level (Template 1) or inside tag 77 (Template 2)
    List<int>? afl = tlv['94'];
    if (afl == null) {
      // Try inside 80 (response message template 1) — raw AFL without TLV wrapper
      // In template 1, format is: 80 {len} {AIP:2} {AFL:remainder}
      final template1 = tlv['80'];
      if (template1 != null && template1.length > 2) {
        afl = template1.sublist(2); // skip AIP bytes
      }
    }
    if (afl == null || afl.isEmpty) return null;
    final entries = parseAfl(afl);
    if (entries.isEmpty) return null;
    final allCmds = <Map<String, String>>[];
    for (final entry in entries) {
      allCmds.addAll(aflEntryToReadRecordCommands(entry));
    }
    return allCmds.isEmpty ? null : allCmds;
  } catch (e) {
    return null; // graceful: any parse error triggers fallback
  }
}
