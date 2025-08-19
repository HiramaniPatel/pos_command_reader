/// Converts hex string to bytes
List<int> hexToBytes(String hexStr) {
  return List.generate(
    hexStr.length ~/ 2,
    (i) => int.parse(hexStr.substring(i * 2, i * 2 + 2), radix: 16),
  );
}

/// Converts bytes to hex string
String bytesToHex(List<int> bytes) {
  return bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

/// Recursive TLV parser
Map<String, List<int>> parseTlvRecursive(
  List<int> data, [
  int start = 0,
  int? end,
]) {
  Map<String, List<int>> result = {};
  int i = start;
  end ??= data.length;

  while (i < end) {
    // Read tag (handle multi-byte)
    String tag;
    if ((data[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([data[i], data[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([data[i]]);
      i += 1;
    }

    // Read length
    int length = data[i];
    i += 1;
    if (length > 0x80) {
      int lenBytes = length - 0x80;
      length = 0;
      for (int j = 0; j < lenBytes; j++) {
        length = (length << 8) + data[i];
        i++;
      }
    }

    // Read value
    List<int> value = data.sublist(i, i + length);
    i += length;

    result[tag] = value;

    // Recursively parse constructed tags (bit 6 of first tag byte is 1)
    if ((int.parse(tag.substring(0, 2), radix: 16) & 0x20) != 0) {
      result.addAll(parseTlvRecursive(value));
    }
  }

  return result;
}

/// Build GPO APDU from AID SELECT response (TLV hex string)
List<int> generateGpoFromAidSelect(String aidSelectHex) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  // Find PDOL (tag 9F38)
  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in AID SELECT response');
  }

  // Define dummy values for known PDOL tags
  final pdolMap = {
    '9F66': '26000000',
    '9F02': '000000010000',
    '9F03': '000000000000',
    '9F1A': '0356',
    '95': '0000000000',
    '5F2A': '0356',
    '9A': '250715',
    '9C': '00',
    '9F37': '11223344',
  };

  // Parse PDOL template data
  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = pdolMap[tag] ??
        List.filled(
          len,
          0x00,
        ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
        'Length mismatch for $tag: expected $len, got ${value.length}',
      );
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80, // CLA
    0xA8, // INS
    0x00, // P1
    0x00, // P2
    gpoField.length, // Lc
    ...gpoField,
    0x00, // Le
  ];
}

// KEEP EXISTING: RuPay GPO generation (DO NOT CHANGE)
List<int> generateRupayGpoFromAidSelect(String aidSelectHex) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  // Find PDOL (tag 9F38) - same as Visa
  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in RuPay AID SELECT response');
  }

  // Use RuPay-specific PDOL mapping (KEEP YOUR WORKING VERSION)
  final rupayPdolMap = _getRupayPdolMap();

  // Parse PDOL template data (same logic as Visa)
  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = rupayPdolMap[tag] ??
        List.filled(len, 0x00)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
        'RuPay PDOL length mismatch for $tag: expected $len, got ${value.length}',
      );
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80, // CLA
    0xA8, // INS
    0x00, // P1
    0x00, // P2
    gpoField.length, // Lc
    ...gpoField,
    0x00, // Le
  ];
}

// KEEP EXISTING: MasterCard GPO generation (DO NOT CHANGE)
List<int> generateMasterCardGpoFromAidSelect(String aidSelectHex) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  // Find PDOL (tag 9F38) - same as other cards
  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in MasterCard AID SELECT response');
  }

  // Use MasterCard-specific PDOL mapping (KEEP YOUR WORKING VERSION)
  final masterCardPdolMap = _getMasterCardPdolMap();

  // Parse PDOL template data (same logic as other cards)
  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = masterCardPdolMap[tag] ??
        List.filled(len, 0x00)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
        'MasterCard PDOL length mismatch for $tag: expected $len, got ${value.length}',
      );
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80, // CLA
    0xA8, // INS
    0x00, // P1
    0x00, // P2
    gpoField.length, // Lc
    ...gpoField,
    0x00, // Le
  ];
}

// NEW: Helper functions for dynamic amount support
String _getAmountBCD(String detectedAmount) {
  // Amount templates (same as Android)
  const amountTemplates = {
    "0.01": "000000000001",
    "0.50": "000000000050",
    "1.00": "000000000100",
    "2.00": "000000000200",
    "5.00": "000000000500",
    "10.00": "000000001000",
    "15.00": "000000001500",
    "20.00": "000000002000",
    "25.00": "000000002500",
    "30.00": "000000003000",
    "40.00": "000000004000",
    "50.00": "000000005000",
    "75.00": "000000007500",
    "100.00": "000000010000",
    "150.00": "000000015000",
    "200.00": "000000020000",
    "250.00": "000000025000",
    "300.00": "000000030000",
    "500.00": "000000050000",
    "1000.00": "000000100000",
  };

  // Try exact template match first
  if (amountTemplates.containsKey(detectedAmount)) {
    return amountTemplates[detectedAmount]!;
  }

  // Dynamic conversion if not in templates
  try {
    final amount = double.parse(detectedAmount);
    final cents = (amount * 100).round();
    return cents.toString().padLeft(12, '0');
  } catch (e) {
    print('Amount conversion failed for $detectedAmount, using \$100 fallback');
    return "000000010000"; // Fallback to working $100
  }
}

// KEEP EXISTING FUNCTIONS (DO NOT CHANGE THESE)
Map<String, String> _getRupayPdolMap() {
  return {
    '9F66': '36000000', // Terminal Transaction Qualifiers (RuPay specific)
    '9F02': '000000010000', // Amount Authorized (KEEP $100)
    '9F03': '000000000000', // Amount Other
    '9F1A': '0356', // Terminal Country Code (India)
    '95': '0000000000', // Terminal Verification Results
    '5F2A': '0356', // Transaction Currency Code (INR)
    '9A': '250715', // Transaction Date
    '9C': '00', // Transaction Type
    '9F37': '11223344', // Unpredictable Number
    '9F35': '22', // Terminal Type (RuPay specific)
    '9F40': '6000F0A001', // Additional Terminal Capabilities (RuPay)
    '9F33': '6048C8', // Terminal Capabilities (RuPay)
    '9F34': '5E0300', // CVM Results (RuPay)
    '9F53': '52', // Transaction Category Code (RuPay)
  };
}

Map<String, String> _getMasterCardPdolMap() {
  return {
    '9F66': '36804000', // Terminal Transaction Qualifiers (MasterCard specific)
    '9F02': '000000010000', // Amount Authorized (KEEP $100)
    '9F03': '000000000000', // Amount Other
    '9F1A': '0840', // Terminal Country Code (US/International)
    '95': '0000000000', // Terminal Verification Results
    '5F2A': '0840', // Transaction Currency Code (USD)
    '9A': '250715', // Transaction Date
    '9C': '00', // Transaction Type
    '9F37': '11223344', // Unpredictable Number
    '9F35': '22', // Terminal Type (MasterCard specific)
    '9F40': '6000F0A001', // Additional Terminal Capabilities
    '9F33': '6048C8', // Terminal Capabilities
    '9F34': '5E0300', // CVM Results
    '9F53': '52', // Transaction Category Code
    '9F26': '0123456789ABCDEF', // Application Cryptogram (MasterCard)
  };
}

List<int> generateGpoFromAidSelectWithAmount(
    String aidSelectHex, String detectedAmount,
    [String? posTTQ]) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  // Find PDOL (tag 9F38)
  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in AID SELECT response');
  }

  // Get smart amount BCD and POS-matching TTQ
  final amountBCD = _getAmountBCD(detectedAmount);
  final smartTTQ = _getSmartTTQForAmount(detectedAmount, posTTQ);

  print(
      '💡 Smart GPO: Amount=$detectedAmount, SmartTTQ=$smartTTQ, AmountBCD=$amountBCD');

  // Define smart PDOL values matching POS expectations
  final smartPdolMap = {
    '9F66': smartTTQ, // Smart TTQ matching POS expectations
    '9F02': amountBCD, // Amount Authorized (DYNAMIC)
    '9F03': '000000000000', // Amount Other
    '9F1A': '0566', // Terminal Country Code (match your POS logs)
    '95': '0000000000', // Terminal Verification Results
    '5F2A': '0156', // Transaction Currency Code (match your POS logs)
    '9A': '250729', // Transaction Date (match your POS pattern)
    '9C': '00', // Transaction Type
    '9F37': _generateSmartUN(), // Smart Unpredictable Number
  };

  // Parse PDOL template data with smart values
  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = smartPdolMap[tag] ??
        List.filled(len, 0x00)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
        'Smart PDOL length mismatch for $tag: expected $len, got ${value.length}',
      );
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80, // CLA
    0xA8, // INS
    0x00, // P1
    0x00, // P2
    gpoField.length, // Lc
    ...gpoField,
    0x00, // Le
  ];
}

String _getSmartTTQForAmount(String detectedAmount, [String? posTTQ]) {
  // If we detected POS TTQ, use it directly for perfect matching
  if (posTTQ != null && posTTQ.length == 8) {
    print('🎯 Using detected POS TTQ: $posTTQ for amount $detectedAmount');
    return posTTQ;
  }

  // POS TTQ mapping based on your successful patterns
  const posTTQMapping = {
    // High value amounts (>=$100) - Enhanced security (your working pattern)
    "100.00": "36804000",
    "150.00": "36804000",
    "200.00": "36804000",
    "250.00": "36804000",
    "300.00": "36804000",
    "500.00": "36804000",
    "1000.00": "36804000",

    // Medium value amounts ($25-$99) - Standard security (your detected $75 pattern)
    "75.00": "36C04000",
    "50.00": "36C04000",
    "40.00": "36C04000",
    "30.00": "36C04000",
    "25.00": "36C04000",

    // Low value amounts (<$25) - Basic security
    "20.00": "36404000",
    "15.00": "36404000",
    "10.00": "36404000",
    "5.00": "36404000",
    "2.00": "36404000",
    "1.00": "36404000",
    "0.50": "36404000",
    "0.01": "36404000",
  };

  // Try exact match first
  if (posTTQMapping.containsKey(detectedAmount)) {
    final ttq = posTTQMapping[detectedAmount]!;
    print('💡 Template TTQ: $ttq for amount $detectedAmount');
    return ttq;
  }

  // Determine TTQ based on amount value
  try {
    final amount = double.parse(detectedAmount);
    String smartTTQ;
    if (amount >= 100.0) {
      smartTTQ = "36804000"; // High value - your working $100 TTQ
    } else if (amount >= 25.0) {
      smartTTQ = "36C04000"; // Medium value - your detected $75 TTQ
    } else {
      smartTTQ = "36404000"; // Low value - basic TTQ
    }

    print(
        '💡 Dynamic TTQ: $smartTTQ for amount \$${amount.toStringAsFixed(2)}');
    return smartTTQ;
  } catch (e) {
    print('TTQ determination failed for $detectedAmount, using high security');
    return "36804000"; // Fallback to your working $100 TTQ
  }
}

String _generateSmartUN() {
  final now = DateTime.now();
  final timestamp = now.millisecondsSinceEpoch;
  final random = (timestamp & 0xFFFF) ^ (now.microsecond & 0xFFFF);
  return random.toRadixString(16).padLeft(8, '0').toUpperCase();
}

List<int> generateSmartGpoFromAidSelect(
    String aidSelectHex, String detectedAmount,
    [String? posTTQ]) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  // Find PDOL (tag 9F38)
  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in AID SELECT response');
  }

  // Get smart amount BCD and POS-matching TTQ
  final amountBCD = _getAmountBCD(detectedAmount);
  final smartTTQ = _getSmartTTQForAmount(detectedAmount, posTTQ);

  print(
      '💡 Smart GPO: Amount=$detectedAmount, SmartTTQ=$smartTTQ, AmountBCD=$amountBCD');

  // Define smart PDOL values matching POS expectations
  final smartPdolMap = {
    '9F66': smartTTQ, // Smart TTQ matching POS expectations
    '9F02': amountBCD, // Amount Authorized (DYNAMIC)
    '9F03': '000000000000', // Amount Other
    '9F1A': '0566', // Terminal Country Code (match your POS logs)
    '95': '0000000000', // Terminal Verification Results
    '5F2A': '0156', // Transaction Currency Code (match your POS logs)
    '9A': '250729', // Transaction Date (match your POS pattern)
    '9C': '00', // Transaction Type
    '9F37': _generateSmartUN(), // Smart Unpredictable Number
  };

  // Parse PDOL template data with smart values
  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = smartPdolMap[tag] ??
        List.filled(len, 0x00)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
        'Smart PDOL length mismatch for $tag: expected $len, got ${value.length}',
      );
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80, // CLA
    0xA8, // INS
    0x00, // P1
    0x00, // P2
    gpoField.length, // Lc
    ...gpoField,
    0x00, // Le
  ];
}

List<int> generateVisa50DollarGPO(String aidSelectHex) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  // Find PDOL (tag 9F38) - same as your existing logic
  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in VISA AID SELECT response');
  }

  // $50 specific PDOL values (based on your debug log analysis)
  final visa50PdolMap = {
    '9F66': '36C04000', // TTQ for $50 (medium security)
    '9F02': '000000005000', // Amount: $50.00 (5000 cents)
    '9F03': '000000000000', // Amount Other
    '9F1A': '0840', // Terminal Country Code (US)
    '95': '0000000000', // Terminal Verification Results
    '5F2A': '0840', // Transaction Currency Code (USD)
    '9A': '250715', // Transaction Date
    '9C': '00', // Transaction Type
    '9F37': '11223344', // Unpredictable Number
    '9F35': '22', // Terminal Type
    '9F40': '6000F0A001', // Additional Terminal Capabilities
    '9F33': '6048C8', // Terminal Capabilities
  };

  // Parse PDOL template with $50 values
  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = visa50PdolMap[tag] ??
        List.filled(len, 0x00)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
        'VISA \$50 PDOL length mismatch for $tag: expected $len, got ${value.length}',
      );
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80, // CLA
    0xA8, // INS
    0x00, // P1
    0x00, // P2
    gpoField.length, // Lc
    ...gpoField,
    0x00, // Le
  ];
}

List<int> generateVisa50FocusedGPO(String aidSelectHex) {
  final aidBytes = hexToBytes(aidSelectHex);
  final tlvMap = parseTlvRecursive(aidBytes);

  final pdol = tlvMap['9F38'];
  if (pdol == null) {
    throw Exception('PDOL (9F38) not found in VISA AID SELECT response');
  }

  // FOCUSED: $50 PDOL values that generate extended responses
  final visa50PdolMap = {
    '9F66': '36C04000', // TTQ for $50 (proven from your debug)
    '9F02': '000000005000', // $50.00 amount (5000 cents)
    '9F03': '000000000000', // Amount Other
    '9F1A': '0840', // Terminal Country Code
    '95': '0000000000', // Terminal Verification Results
    '5F2A': '0840', // Currency Code USD
    '9A': '250715', // Transaction Date
    '9C': '00', // Transaction Type
    '9F37': '11223344', // Unpredictable Number
  };

  final pdolData = <int>[];
  int i = 0;
  while (i < pdol.length) {
    String tag;
    if ((pdol[i] & 0x1F) == 0x1F) {
      tag = bytesToHex([pdol[i], pdol[i + 1]]);
      i += 2;
    } else {
      tag = bytesToHex([pdol[i]]);
      i += 1;
    }

    int len = pdol[i];
    i++;

    final valueHex = visa50PdolMap[tag] ??
        List.filled(len, 0x00)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
    final value = hexToBytes(valueHex);

    if (value.length != len) {
      throw Exception(
          'VISA \$50 PDOL mismatch for $tag: expected $len, got ${value.length}');
    }

    pdolData.addAll(value);
  }

  final gpoField = [0x83, pdolData.length, ...pdolData];
  return [
    0x80,
    0xA8,
    0x00,
    0x00,
    gpoField.length,
    ...gpoField,
    0x00,
  ];
}
