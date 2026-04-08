import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/emv_response.dart';
import '../models/pos_interaction.dart';

class StorageService {
  static late SharedPreferences _prefs;
  static const String _emvResponsesKey = 'emv_responses';
  static const String _posInteractionsKey = 'pos_interactions';
  static const String _fixedEMVDataKey = 'fixed_emv_data';
  static const String _virtualCardDisplayKey = 'virtual_card_display';

  static bool _initialized = false;

  static void initialize(SharedPreferences prefs) {
    _prefs = prefs;
    _initialized = true;
    debugPrint('✅ StorageService initialized successfully');
  }

  static bool isInitialized() {
    return _initialized;
  }

  static Future<void> storeVirtualCardDisplay(VirtualCardDisplay card) async {
    await _prefs.setString(_virtualCardDisplayKey, json.encode(card.toJson()));
  }

  static VirtualCardDisplay? getVirtualCardDisplay() {
    final jsonString = _prefs.getString(_virtualCardDisplayKey);
    if (jsonString == null) return null;

    try {
      return VirtualCardDisplay.fromJson(json.decode(jsonString));
    } catch (e) {
      debugPrint('Error parsing virtual card display: $e');
      return null;
    }
  }

  static VirtualCardDisplay getOrCreateDefaultCard() {
    final existing = getVirtualCardDisplay();
    if (existing != null) return existing;

    // Create default card based on stored EMV data
    final emvData = getFixedEMVData();
    final cardType = emvData?['cardType'] as String? ?? 'VISA';

    final defaultCard = VirtualCardDisplay(
      cardNumber: VirtualCardDisplay.getDefaultCardNumber(cardType),
      expiryDate: VirtualCardDisplay.getDefaultExpiryDate(),
      cardHolderName: 'CARD HOLDER',
      cardType: cardType,
      isActive: true,
    );

    // Store the default card
    storeVirtualCardDisplay(defaultCard);
    return defaultCard;
  }

  static Future<void> clearVirtualCardDisplay() async {
    await _prefs.remove(_virtualCardDisplayKey);
  }

  // Enhanced EMV Data Storage with AID-specific support
  static Future<void> storeFixedEMVData(Map<String, String> responses) async {
    try {
      // CRITICAL: Verify initialization
      if (!_initialized) {
        throw Exception(
            'StorageService not initialized! Call StorageService.initialize() first.');
      }

      final cardType = responses['CARD_TYPE'] ?? 'UNKNOWN';

      debugPrint('=== STORAGE ATTEMPT START ===');
      debugPrint('Card Type: $cardType');
      debugPrint('Response Count: ${responses.length}');
      debugPrint('SharedPreferences initialized: $_initialized');

      // Verify critical commands exist
      final hasPPSE = responses.containsKey('PPSE');
      final hasAID = responses.containsKey('AID');
      final hasGPO = responses.containsKey('GPO');
      debugPrint('Core commands - PPSE: $hasPPSE, AID: $hasAID, GPO: $hasGPO');

      if (!hasPPSE || !hasAID || !hasGPO) {
        throw Exception(
            'Missing core EMV commands - cannot store incomplete data');
      }

      // Run data validation
      final validation = validateEMVData(responses);
      debugPrint('Validation result: ${validation['isValid']}');
      if ((validation['errors'] as List).isNotEmpty) {
        debugPrint('Validation errors: ${validation['errors']}');
      }
      if ((validation['warnings'] as List).isNotEmpty) {
        debugPrint('Validation warnings: ${validation['warnings']}');
      }

      final data = {
        'responses': responses,
        'cardType': cardType,
        'timestamp': DateTime.now().toIso8601String(),
        'version': '3.1',
        'commands': _buildCommandDictionary(responses),
        'aidMapping': _buildAIDMapping(responses, cardType),
        'statistics': _calculateResponseStatistics(responses),
        'validation': validation,
        'comprehensive': cardType == 'VISA' ? true : false,
      };

      // Convert to JSON string
      final jsonString = json.encode(data);
      debugPrint('JSON string length: ${jsonString.length} characters');

      // Attempt to store
      final success = await _prefs.setString(_fixedEMVDataKey, jsonString);
      debugPrint('Storage operation success: $success');

      if (!success) {
        throw Exception('SharedPreferences.setString returned false');
      }

      // Immediate verification
      final verification = _prefs.getString(_fixedEMVDataKey);
      if (verification == null) {
        throw Exception('Immediate verification failed - stored data is null');
      }

      debugPrint('✅ STORAGE VERIFIED - Data length: ${verification.length}');

      // Parse verification
      final verifyParsed = json.decode(verification);
      final verifyResponses = verifyParsed['responses'] as Map<String, dynamic>;
      debugPrint(
          '✅ PARSE VERIFIED - Response count: ${verifyResponses.length}');

      debugPrint('=== STORAGE SUCCESSFUL ===');
    } catch (e, stackTrace) {
      debugPrint('❌ STORAGE FAILED: $e');
      debugPrint('Stack trace: $stackTrace');
      rethrow;
    }
  }

  // Build command dictionary with enhanced AID tracking
  static Map<String, dynamic> _buildCommandDictionary(
      Map<String, String> responses) {
    final commands = <String, dynamic>{};

    // Standard EMV commands (existing)
    commands['PPSE'] = '00A404000E325041592E5359532E4444463031';

    if (responses.containsKey('AID')) {
      commands['AID'] =
          '00A4040007A0000000031010'; // Default, enhanced by AID mapping
    }

    commands['GPO'] = '80A80000028300'; // Default empty PDOL

    // READ RECORD commands (existing)
    for (int i = 1; i <= 4; i++) {
      commands['READ_RECORD_$i'] =
          '00B201${(2 << 3 | 4).toRadixString(16).padLeft(2, '0').toUpperCase()}00';
    }

    // NEW: MasterCard Advanced Commands
    if (responses.containsKey('GENERATE_AC_1') ||
        responses.containsKey('GENERATE_AC_2') ||
        responses.containsKey('GENERATE_AC_3')) {
      commands['GENERATE_AC'] = '80AE'; // Pattern for GENERATE AC commands
    }

    final generateACPatterns = <String>[];
    responses.forEach((key, value) {
      if (key.startsWith('AC_PATTERN_')) {
        final pattern = key.substring('AC_PATTERN_'.length);
        generateACPatterns.add(pattern);
      }
    });

    if (generateACPatterns.isNotEmpty) {
      commands['GENERATE_AC_PATTERNS'] = generateACPatterns;
      commands['GENERATE_AC_SUPPORT'] = true;
    }

    return commands;
  }

  static Map<String, dynamic> _buildVisaCommandDictionary(
      Map<String, String> responses) {
    final commands = <String, dynamic>{};

    commands['PPSE'] = '00A404000E325041592E5359532E444446303100';
    commands['VISA_AID'] = '00A4040007A0000000031010';
    commands['GPO'] = '80A80000028300';

    final visaReadRecords = <String, String>{};
    final sfiCounts = <int, int>{};

    // Process all SFI records
    for (int sfi = 1; sfi <= 7; sfi++) {
      final sfiCommands = _getSFICommands(sfi);
      int sfiCount = 0;

      sfiCommands.forEach((key, command) {
        if (responses.containsKey(key)) {
          visaReadRecords['SFI${sfi}_${key.split('_').last}'] = command;
          sfiCount++;
        }
      });

      if (sfiCount > 0) {
        sfiCounts[sfi] = sfiCount;
      }
    }

    commands['VISA_READ_RECORDS'] = visaReadRecords;
    commands['VISA_COMMAND_COUNT'] = visaReadRecords.length;
    commands['SFI_COVERAGE'] = sfiCounts;

    debugPrint(
        'COMPREHENSIVE VISA DICTIONARY: ${visaReadRecords.length} commands across ${sfiCounts.length} SFIs');
    sfiCounts.forEach((sfi, count) {
      debugPrint('  SFI $sfi: $count records');
    });

    return commands;
  }

  static Map<String, String> _getSFICommands(int sfi) {
    final sfiHex =
        ((sfi << 3) | 4).toRadixString(16).padLeft(2, '0').toUpperCase();

    switch (sfi) {
      case 1:
        return {
          'READ_RECORD_1_SFI1': '00B2010C00',
          'READ_RECORD_2_SFI1': '00B2020C00',
          'READ_RECORD_3_SFI1': '00B2030C00', // Critical
          'READ_RECORD_4_SFI1': '00B2040C00',
          'READ_RECORD_5_SFI1': '00B2050C00',
          'READ_RECORD_6_SFI1': '00B2060C00',
          'READ_RECORD_7_SFI1': '00B2070C00',
          'READ_RECORD_8_SFI1': '00B2080C00',
          // NEW ADDITIONS
          'READ_RECORD_9_SFI1': '00B2090C00',
          'READ_RECORD_10_SFI1': '00B20A0C00',
          'READ_RECORD_11_SFI1': '00B20B0C00',
          'READ_RECORD_12_SFI1': '00B20C0C00',
        };

// Updated SFI 2 (add records 9-10)
      case 2:
        return {
          'READ_RECORD_1': '00B2011400',
          'READ_RECORD_2': '00B2021400',
          'READ_RECORD_3': '00B2031400',
          'READ_RECORD_4': '00B2041400',
          'READ_RECORD_5_SFI2': '00B2051400',
          'READ_RECORD_6_SFI2': '00B2061400',
          'READ_RECORD_7_SFI2': '00B2071400',
          'READ_RECORD_8_SFI2': '00B2081400',
          // NEW ADDITIONS
          'READ_RECORD_9_SFI2': '00B2091400',
          'READ_RECORD_10_SFI2': '00B20A1400',
        };

// Updated SFI 3 (add records 9-10)
      case 3:
        return {
          'READ_RECORD_1_SFI3': '00B2011C00',
          'READ_RECORD_2_SFI3': '00B2021C00',
          'READ_RECORD_3_SFI3': '00B2031C00',
          'READ_RECORD_4_SFI3': '00B2041C00',
          'READ_RECORD_5_SFI3': '00B2051C00',
          'READ_RECORD_6_SFI3': '00B2061C00',
          'READ_RECORD_7_SFI3': '00B2071C00',
          'READ_RECORD_8_SFI3': '00B2081C00',
          // NEW ADDITIONS
          'READ_RECORD_9_SFI3': '00B2091C00',
          'READ_RECORD_10_SFI3': '00B20A1C00',
        };

// Updated SFI 4 (add records 9-10)
      case 4:
        return {
          'READ_RECORD_1_SFI4': '00B2012400',
          'READ_RECORD_2_SFI4': '00B2022400',
          'READ_RECORD_3_SFI4': '00B2032400',
          'READ_RECORD_4_SFI4': '00B2042400',
          'READ_RECORD_5_SFI4': '00B2052400',
          'READ_RECORD_6_SFI4': '00B2062400',
          'READ_RECORD_7_SFI4': '00B2072400',
          'READ_RECORD_8_SFI4': '00B2082400',
          // NEW ADDITIONS
          'READ_RECORD_9_SFI4': '00B2092400',
          'READ_RECORD_10_SFI4': '00B20A2400',
        };

// Updated SFI 5 (add records 7-8)
      case 5:
        return {
          'READ_RECORD_1_SFI5': '00B2012C00',
          'READ_RECORD_2_SFI5': '00B2022C00',
          'READ_RECORD_3_SFI5': '00B2032C00',
          'READ_RECORD_4_SFI5': '00B2042C00',
          'READ_RECORD_5_SFI5': '00B2052C00',
          'READ_RECORD_6_SFI5': '00B2062C00',
          // NEW ADDITIONS
          'READ_RECORD_7_SFI5': '00B2072C00',
          'READ_RECORD_8_SFI5': '00B2082C00',
        };

// Updated SFI 6 (add records 6-8)
      case 6:
        return {
          'READ_RECORD_1_SFI6': '00B2013400',
          'READ_RECORD_2_SFI6': '00B2023400',
          'READ_RECORD_3_SFI6': '00B2033400',
          'READ_RECORD_4_SFI6': '00B2043400',
          'READ_RECORD_5_SFI6': '00B2053400',
          // NEW ADDITIONS
          'READ_RECORD_6_SFI6': '00B2063400',
          'READ_RECORD_7_SFI6': '00B2073400',
          'READ_RECORD_8_SFI6': '00B2083400',
        };

// Updated SFI 7 (add records 5-8)
      case 7:
        return {
          'READ_RECORD_1_SFI7': '00B2013C00',
          'READ_RECORD_2_SFI7': '00B2023C00',
          'READ_RECORD_3_SFI7': '00B2033C00',
          'READ_RECORD_4_SFI7': '00B2043C00',
          // NEW ADDITIONS
          'READ_RECORD_5_SFI7': '00B2053C00',
          'READ_RECORD_6_SFI7': '00B2063C00',
          'READ_RECORD_7_SFI7': '00B2073C00',
          'READ_RECORD_8_SFI7': '00B2083C00',
        };

// NEW SFI 8 support
      case 8:
        return {
          'READ_RECORD_1_SFI8': '00B2014400',
          'READ_RECORD_2_SFI8': '00B2024400',
          'READ_RECORD_3_SFI8': '00B2034400',
          'READ_RECORD_4_SFI8': '00B2044400',
        };

// NEW SFI 9 support
      case 9:
        return {
          'READ_RECORD_1_SFI9': '00B2014C00',
          'READ_RECORD_2_SFI9': '00B2024C00',
        };

// NEW SFI 10 support
      case 10:
        return {
          'READ_RECORD_1_SFI10': '00B2015400',
          'READ_RECORD_2_SFI10': '00B2025400',
        };

      default:
        return {};
    }
  }

  // Build AID mapping from stored responses
  static Map<String, dynamic> _buildAIDMapping(
      Map<String, String> responses, String cardType) {
    final aidMapping = <String, dynamic>{
      'supportedAIDs': <String>[],
      'primaryAID': null,
      'aidResponses': <String, String>{},
      'cardType': cardType,
    };

    if (responses.containsKey('AID')) {
      String primaryAID;

      if (cardType == 'RUPAY') {
        primaryAID = 'A0000005241010'; // RuPay Debit
      } else if (cardType == 'MASTERCARD') {
        primaryAID = 'A0000000041010'; // MasterCard Credit (most common)
      } else {
        primaryAID = 'A0000000031010'; // Default Visa
      }

      aidMapping['supportedAIDs'] = [primaryAID];
      aidMapping['primaryAID'] = primaryAID;
      aidMapping['aidResponses'] = {
        primaryAID: responses['AID']!,
      };

      debugPrint('Built AID mapping for $cardType: $primaryAID');
    }

    return aidMapping;
  }

  // Enhanced card type detection
  static String? getStoredCardType() {
    final data = getFixedEMVData();
    return data?['cardType'] as String?;
  }

// Calculate comprehensive statistics
  static Map<String, dynamic> _calculateResponseStatistics(
      Map<String, String> responses) {
    final stats = <String, dynamic>{
      'totalResponses': responses.length,
      'hasCore': _hasCoreResponses(responses),
      'readRecordCount': 0,
      'averageResponseLength': 0,
      'readMethod': responses.values.isNotEmpty ? 'afl_or_brute_force' : 'none',
      'supportedCommands': <String>[],
    };

    int totalLength = 0;
    for (final entry in responses.entries) {
      totalLength += entry.value.length;
      stats['supportedCommands'].add(entry.key);

      if (entry.key.startsWith('READ_RECORD')) {
        stats['readRecordCount']++;
      }
    }

    stats['averageResponseLength'] =
        responses.isNotEmpty ? totalLength ~/ responses.length : 0;

    return stats;
  }

  static bool _hasCoreResponses(Map<String, String> responses) {
    return responses.containsKey('PPSE') && responses.containsKey('AID');
  }

  // ===========================================================================
  // EMV Data Validation (Requirement 1)
  // ===========================================================================

  /// Validate all captured EMV data and return a validation report.
  /// Called after card reading to ensure data integrity before storage.
  static Map<String, dynamic> validateEMVData(Map<String, String> responses) {
    final errors = <String>[];
    final warnings = <String>[];
    final validated = <String, bool>{};

    // 1. Validate PAN
    final pan = responses['PAN'];
    if (pan != null && pan.isNotEmpty) {
      if (pan.length < 13 || pan.length > 19) {
        errors.add('PAN length invalid: ${pan.length} digits (expected 13-19)');
        validated['PAN'] = false;
      } else if (!RegExp(r'^\d+$').hasMatch(pan)) {
        errors.add('PAN contains non-numeric characters');
        validated['PAN'] = false;
      } else {
        validated['PAN'] = true;
      }
    } else {
      warnings.add('PAN not present in card data');
      validated['PAN'] = false;
    }

    // 2. Validate Expiry Date
    final expiry = responses['EXPIRY_DATE'];
    if (expiry != null && expiry.isNotEmpty) {
      if (expiry.length != 4 && expiry.length != 6) {
        errors.add('Expiry format invalid: $expiry (expected YYMM or YYMMDD)');
        validated['EXPIRY'] = false;
      } else {
        final year = int.tryParse(expiry.substring(0, 2));
        final month = int.tryParse(expiry.substring(2, 4));
        if (year == null || month == null || month < 1 || month > 12) {
          errors.add('Expiry date values invalid: year=$year, month=$month');
          validated['EXPIRY'] = false;
        } else {
          validated['EXPIRY'] = true;
        }
      }
    } else {
      warnings.add('Expiry date not present');
      validated['EXPIRY'] = false;
    }

    // 3. Validate APDU responses end with 9000
    for (final key in ['PPSE', 'AID', 'GPO']) {
      final resp = responses[key];
      if (resp != null && resp.isNotEmpty) {
        if (resp.length >= 4 &&
            resp.substring(resp.length - 4).toUpperCase() == '9000') {
          validated[key] = true;
        } else {
          errors.add('$key response does not end with 9000: '
              '...${resp.substring(resp.length > 8 ? resp.length - 8 : 0)}');
          validated[key] = false;
        }
      }
    }

    // 4. Validate READ RECORD responses
    int validRecords = 0;
    int totalRecords = 0;
    for (final entry in responses.entries) {
      if (entry.key.startsWith('READ_RECORD')) {
        totalRecords++;
        if (entry.value.length >= 4 &&
            entry.value.substring(entry.value.length - 4).toUpperCase() ==
                '9000') {
          validRecords++;
        } else {
          warnings.add('${entry.key} response missing 9000 status');
        }
      }
    }
    validated['READ_RECORDS'] = totalRecords > 0 && validRecords == totalRecords;

    // 5. Validate card type
    final cardType = responses['CARD_TYPE'] ?? 'UNKNOWN';
    final validTypes = ['VISA', 'MASTERCARD', 'RUPAY', 'AMEX', 'DISCOVER', 'JCB'];
    validated['CARD_TYPE'] =
        validTypes.contains(cardType.toUpperCase());
    if (!validated['CARD_TYPE']! && cardType != 'UNKNOWN') {
      warnings.add('Unrecognized card type: $cardType');
    }

    // 6. Validate hex format of all responses
    final hexPattern = RegExp(r'^[0-9A-Fa-f]*$');
    for (final entry in responses.entries) {
      if (entry.key == 'CARD_TYPE' ||
          entry.key == 'G8_LOG' ||
          entry.key == 'ISSUER_COUNTRY_NAME' ||
          entry.key == 'APPLICATION_LABEL') {
        continue;
      }
      if (!hexPattern.hasMatch(entry.value)) {
        warnings.add('${entry.key} contains non-hex characters');
      }
    }

    final isValid = errors.isEmpty;
    return {
      'isValid': isValid,
      'errors': errors,
      'warnings': warnings,
      'validated': validated,
      'totalFields': responses.length,
      'validRecords': validRecords,
      'totalRecords': totalRecords,
    };
  }

  static Map<String, dynamic>? getFixedEMVData() {
    try {
      if (!_initialized) {
        debugPrint('❌ GET DATA FAILED: StorageService not initialized');
        return null;
      }

      final jsonString = _prefs.getString(_fixedEMVDataKey);

      if (jsonString == null) {
        debugPrint('⚠️ GET DATA: No stored data found');
        return null;
      }

      debugPrint('📖 GET DATA: Found data (${jsonString.length} characters)');

      final data = json.decode(jsonString) as Map<String, dynamic>;
      final responses = data['responses'] as Map<String, dynamic>?;

      debugPrint('📖 Parsed data - Response count: ${responses?.length ?? 0}');
      debugPrint('📖 Card type: ${data['cardType']}');

      return data;
    } catch (e) {
      debugPrint('❌ GET DATA ERROR: $e');
      return null;
    }
  }

  static Future<void> clearFixedEMVData() async {
    await _prefs.remove(_fixedEMVDataKey);
  }

  static bool hasFixedEMVData() {
    try {
      final data = getFixedEMVData();
      if (data == null) {
        debugPrint('🔍 HAS DATA CHECK: No data');
        return false;
      }

      final responses = data['responses'] as Map<String, dynamic>?;
      if (responses == null || responses.isEmpty) {
        debugPrint('🔍 HAS DATA CHECK: Empty responses');
        return false;
      }

      // Verify core commands
      final hasCore = responses.containsKey('PPSE') &&
          responses.containsKey('AID') &&
          responses.containsKey('GPO');

      debugPrint(
          '🔍 HAS DATA CHECK: ${responses.length} responses, core commands: $hasCore');

      return hasCore;
    } catch (e) {
      debugPrint('❌ HAS DATA CHECK ERROR: $e');
      return false;
    }
  }

  // Enhanced command matching with AID-specific support
  static String? getResponseForCommand(String commandHex) {
    final normalizedCommand = _normalizeHex(commandHex);
    debugPrint('=== ENHANCED STORAGE: Looking for response ===');
    debugPrint('Normalized command: $normalizedCommand');

    final fixedData = getFixedEMVData();
    if (fixedData == null || fixedData['responses'] == null) {
      debugPrint('No fixed EMV data available');
      return null;
    }

    final responses = fixedData['responses'] as Map<String, dynamic>;
    debugPrint('Available responses: ${responses.keys.join(', ')}');

    // 1. PPSE command
    if (_isPPSECommand(normalizedCommand)) {
      debugPrint('Detected PPSE command');
      return responses['PPSE'] as String?;
    }

    // 2. AID command with enhanced AID support
    if (_isAIDCommand(normalizedCommand)) {
      debugPrint('Detected AID command');
      final requestedAID = _extractAIDFromCommand(normalizedCommand);
      if (requestedAID != null) {
        final aidMapping = fixedData['aidMapping'] as Map<String, dynamic>?;
        if (aidMapping?['aidResponses'] != null) {
          final aidResponses =
              aidMapping!['aidResponses'] as Map<String, dynamic>;
          if (aidResponses.containsKey(requestedAID)) {
            return aidResponses[requestedAID] as String?;
          }
        }
      }
      return responses['AID'] as String?;
    }

    // 3. GPO command
    if (_isGPOCommand(normalizedCommand)) {
      debugPrint('Detected GPO command');
      return responses['GPO'] as String?;
    }

    if (_isGenerateACCommand(normalizedCommand)) {
      debugPrint(
          'Detected GENERATE AC command: ${normalizedCommand.substring(0, 16)}...');

      // PRIORITY 1: Extract pattern and look for EXACT response
      final pattern = normalizedCommand.length >= 8
          ? normalizedCommand.substring(0, 8)
          : normalizedCommand;
      debugPrint('GENERATE AC pattern: $pattern');

      // Try EXACT pattern-based lookup first
      final exactKey = 'EXACT_$pattern';
      if (responses.containsKey(exactKey)) {
        debugPrint('✅ Found EXACT GENERATE AC response: $exactKey');
        return responses[exactKey] as String?;
      }

      // PRIORITY 2: Try direct EXACT command responses
      final exactACKeys = [
        'GENERATE_AC_AAC_1',
        'GENERATE_AC_AAC_2',
        'GENERATE_AC_ARQC',
        'GENERATE_AC_TC'
      ];
      for (final key in exactACKeys) {
        if (responses.containsKey(key)) {
          debugPrint('✅ Found EXACT GENERATE AC response: $key');
          return responses[key] as String?;
        }
      }

      // PRIORITY 3: Try primary exact response
      if (responses.containsKey('GENERATE_AC_PRIMARY')) {
        debugPrint('✅ Using primary EXACT GENERATE AC response');
        return responses['GENERATE_AC_PRIMARY'] as String?;
      }

      // PRIORITY 4: Legacy pattern-based responses (backward compatibility)
      final patternKey = 'AC_PATTERN_$pattern';
      if (responses.containsKey(patternKey)) {
        debugPrint('✅ Found legacy pattern response: $patternKey');
        return responses[patternKey] as String?;
      }

      // PRIORITY 5: Last resort - no exact response found
      debugPrint(
          '⚠️ No exact GENERATE AC response found for pattern: $pattern');
      return null; // Let POS mode handle fallback
    }
    // 4. ENHANCED READ RECORD command matching
    final readRecordKey = _enhancedMatchReadRecordCommand(normalizedCommand);
    if (readRecordKey != null) {
      debugPrint('Detected READ RECORD command: $readRecordKey');
      if (responses.containsKey(readRecordKey)) {
        debugPrint('Found READ RECORD response');
        return responses[readRecordKey] as String?;
      }
    }

    debugPrint('No matching response found');
    return null;
  }

  static bool _isGenerateACCommand(String normalizedCommand) {
    return normalizedCommand.startsWith('80AE');
  }

  static String? _enhancedMatchReadRecordCommand(String normalizedCommand) {
    if (!_isReadRecordCommand(normalizedCommand) ||
        normalizedCommand.length < 10) {
      return null;
    }

    try {
      final recordHex = normalizedCommand.substring(4, 6);
      final sfiAndMode = normalizedCommand.substring(6, 8);

      final recordNumber = int.parse(recordHex, radix: 16);
      final sfiAndModeInt = int.parse(sfiAndMode, radix: 16);
      final sfi = (sfiAndModeInt >> 3) & 0x1F;

      debugPrint(
          'Parsed READ RECORD: Record=$recordNumber, SFI=$sfi, Command=$normalizedCommand');

      // COMPREHENSIVE: All possible VISA READ RECORD command mappings
      final commandToKeyMap = {
        // === SFI 1 (0x0C) - Application Elementary Files ===
        '00B2010C00': 'READ_RECORD_1_SFI1',
        '00B2020C00': 'READ_RECORD_2_SFI1',
        '00B2030C00': 'READ_RECORD_3_SFI1', // CRITICAL VISA COMMAND
        '00B2040C00': 'READ_RECORD_4_SFI1',
        '00B2050C00': 'READ_RECORD_5_SFI1',
        '00B2060C00': 'READ_RECORD_6_SFI1',
        '00B2070C00': 'READ_RECORD_7_SFI1',
        '00B2080C00': 'READ_RECORD_8_SFI1',

        // === SFI 2 (0x14) - Track Equivalent Data ===
        '00B2011400': 'READ_RECORD_1',
        '00B2021400': 'READ_RECORD_2',
        '00B2031400': 'READ_RECORD_3',
        '00B2041400': 'READ_RECORD_4',
        '00B2051400': 'READ_RECORD_5_SFI2',
        '00B2061400': 'READ_RECORD_6_SFI2',
        '00B2071400': 'READ_RECORD_7_SFI2',
        '00B2081400': 'READ_RECORD_8_SFI2',

        // === SFI 3 (0x1C) - Application Data ===
        '00B2011C00': 'READ_RECORD_1_SFI3',
        '00B2021C00': 'READ_RECORD_2_SFI3',
        '00B2031C00': 'READ_RECORD_3_SFI3',
        '00B2041C00': 'READ_RECORD_4_SFI3',
        '00B2051C00': 'READ_RECORD_5_SFI3',
        '00B2061C00': 'READ_RECORD_6_SFI3',
        '00B2071C00': 'READ_RECORD_7_SFI3',
        '00B2081C00': 'READ_RECORD_8_SFI3',

        // === SFI 4 (0x24) - POS Requested Data ===
        '00B2012400': 'READ_RECORD_1_SFI4',
        '00B2022400': 'READ_RECORD_2_SFI4',
        '00B2032400': 'READ_RECORD_3_SFI4',
        '00B2042400': 'READ_RECORD_4_SFI4',
        '00B2052400': 'READ_RECORD_5_SFI4',
        '00B2062400': 'READ_RECORD_6_SFI4',
        '00B2072400': 'READ_RECORD_7_SFI4',
        '00B2082400': 'READ_RECORD_8_SFI4',

        // === SFI 5 (0x2C) - Additional Application Data ===
        '00B2012C00': 'READ_RECORD_1_SFI5',
        '00B2022C00': 'READ_RECORD_2_SFI5',
        '00B2032C00': 'READ_RECORD_3_SFI5',
        '00B2042C00': 'READ_RECORD_4_SFI5',
        '00B2052C00': 'READ_RECORD_5_SFI5',
        '00B2062C00': 'READ_RECORD_6_SFI5',

        // === SFI 6 (0x34) - Extended Application Data ===
        '00B2013400': 'READ_RECORD_1_SFI6',
        '00B2023400': 'READ_RECORD_2_SFI6',
        '00B2033400': 'READ_RECORD_3_SFI6',
        '00B2043400': 'READ_RECORD_4_SFI6',
        '00B2053400': 'READ_RECORD_5_SFI6',

        // === SFI 7 (0x3C) - Proprietary Application Data ===
        '00B2013C00': 'READ_RECORD_1_SFI7',
        '00B2023C00': 'READ_RECORD_2_SFI7',
        '00B2033C00': 'READ_RECORD_3_SFI7',
        '00B2043C00': 'READ_RECORD_4_SFI7',
      };

      // Try exact command match first
      if (commandToKeyMap.containsKey(normalizedCommand)) {
        final key = commandToKeyMap[normalizedCommand]!;
        debugPrint('EXACT match: $normalizedCommand -> $key');

        // Special logging for critical command
        if (normalizedCommand == '00B2030C00') {
          debugPrint('CRITICAL VISA COMMAND: 00B2030C00 -> READ_RECORD_3_SFI1');
        }

        return key;
      }

      debugPrint('No exact mapping found for: $normalizedCommand');
      return null;
    } catch (e) {
      debugPrint('Error parsing READ RECORD command: $e');
      return null;
    }
  }

  static Map<String, String>? extractCardDetails(
      Map<String, String> responses) {
    final cardDetails = <String, String>{};

    try {
      // Try to extract PAN from READ_RECORD responses
      for (final entry in responses.entries) {
        if (entry.key.startsWith('READ_RECORD') ||
            entry.key.startsWith('READ_record')) {
          final response = entry.value;
          if (response.contains('5A')) {
            // PAN tag
            // Extract PAN (simplified - real implementation needs proper TLV parsing)
            final pan = _extractPANFromTLV(response);
            if (pan != null) {
              cardDetails['maskedPAN'] = _maskPAN(pan);
            }
          }

          if (response.contains('5F24')) {
            // Expiry date tag
            final expiry = _extractExpiryFromTLV(response);
            if (expiry != null) {
              cardDetails['expiry'] = expiry;
            }
          }

          if (response.contains('5F20')) {
            // Cardholder name tag
            final name = _extractNameFromTLV(response);
            if (name != null) {
              cardDetails['holderName'] = name;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error extracting card details: $e');
    }

    return cardDetails.isNotEmpty ? cardDetails : null;
  }

  static String? _extractPANFromTLV(String response) {
    // Simplified PAN extraction - look for 5A tag
    try {
      final index = response.indexOf('5A');
      if (index != -1 && index + 4 < response.length) {
        final lengthHex = response.substring(index + 2, index + 4);
        final length = int.parse(lengthHex, radix: 16);
        if (length > 0 && index + 4 + (length * 2) <= response.length) {
          return response.substring(index + 4, index + 4 + (length * 2));
        }
      }
    } catch (e) {
      debugPrint('Error extracting PAN: $e');
    }
    return null;
  }

  static String _maskPAN(String pan) {
    if (pan.length < 8) return pan;
    final first4 = pan.substring(0, 4);
    final last4 = pan.substring(pan.length - 4);
    return '$first4 **** **** $last4';
  }

  static String? _extractExpiryFromTLV(String response) {
    // Simplified expiry extraction - look for 5F24 tag
    try {
      final index = response.indexOf('5F24');
      if (index != -1 && index + 6 < response.length) {
        final expiryHex = response.substring(index + 6, index + 10);
        // Convert YYMM to MM/YY format
        if (expiryHex.length == 4) {
          final yy = expiryHex.substring(0, 2);
          final mm = expiryHex.substring(2, 4);
          return '$mm/$yy';
        }
      }
    } catch (e) {
      debugPrint('Error extracting expiry: $e');
    }
    return null;
  }

  static String? _extractNameFromTLV(String response) {
    // Simplified name extraction - look for 5F20 tag
    try {
      final index = response.indexOf('5F20');
      if (index != -1 && index + 4 < response.length) {
        final lengthHex = response.substring(index + 2, index + 4);
        final length = int.parse(lengthHex, radix: 16);
        if (length > 0 && index + 4 + (length * 2) <= response.length) {
          final nameHex =
              response.substring(index + 4, index + 4 + (length * 2));
          // Convert hex to ASCII
          final nameBytes = <int>[];
          for (int i = 0; i < nameHex.length; i += 2) {
            nameBytes.add(int.parse(nameHex.substring(i, i + 2), radix: 16));
          }
          return String.fromCharCodes(nameBytes).trim();
        }
      }
    } catch (e) {
      debugPrint('Error extracting name: $e');
    }
    return null;
  }

  // Extract AID from SELECT AID command
  static String? _extractAIDFromCommand(String commandHex) {
    try {
      final normalized = _normalizeHex(commandHex);
      debugPrint('Extracting AID from command: $normalized');

      // Format: 00A40400[Length][AID][Le?]
      if (normalized.startsWith('00A40400') && normalized.length > 10) {
        final lengthHex = normalized.substring(8, 10);
        final length = int.parse(lengthHex, radix: 16);
        final aidStart = 10;
        final aidEnd = aidStart + (length * 2);

        if (aidEnd <= normalized.length) {
          final aid = normalized.substring(aidStart, aidEnd);
          debugPrint('Successfully extracted AID: $aid');
          return aid;
        }
      }

      debugPrint('Could not extract AID from command');
      return null;
    } catch (e) {
      debugPrint('Error extracting AID from command: $e');
      return null;
    }
  }

  // Enhanced command detection methods
  static bool _isPPSECommand(String normalizedCommand) {
    return normalizedCommand.startsWith('00A404') &&
        normalizedCommand.contains('325041592E5359532E4444463031');
  }

  static bool _isAIDCommand(String normalizedCommand) {
    return normalizedCommand.startsWith('00A40400') &&
        !normalizedCommand.contains('325041592E5359532E4444463031');
  }

  static bool _isGPOCommand(String normalizedCommand) {
    return normalizedCommand.startsWith('80A8');
  }

  static bool _isReadRecordCommand(String normalizedCommand) {
    return normalizedCommand.startsWith('00B2');
  }

  static String _normalizeHex(String hex) {
    return hex.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
  }

  static Map<String, dynamic> analyzeCommand(String commandHex) {
    final normalizedCommand = _normalizeHex(commandHex);

    final analysis = {
      'normalized': normalizedCommand,
      'isPPSE': _isPPSECommand(normalizedCommand),
      'isAID': _isAIDCommand(normalizedCommand),
      'isGPO': _isGPOCommand(normalizedCommand),
      'isReadRecord': _isReadRecordCommand(normalizedCommand),
      'isGenerateAC': _isGenerateACCommand(normalizedCommand),
      'readRecordMatch': _enhancedMatchReadRecordCommand(normalizedCommand),
      'length': normalizedCommand.length ~/ 2,
      'hasResponse': getResponseForCommand(commandHex) != null,
      'commandStructure': _analyzeCommandStructure(normalizedCommand),
    };

    if (analysis['isGenerateAC'] as bool) {
      final pattern = normalizedCommand.length >= 8
          ? normalizedCommand.substring(0, 8)
          : normalizedCommand;
      analysis['generateACPattern'] = pattern;
      analysis['generateACType'] = _getGenerateACType(normalizedCommand);
      analysis['dataLength'] = (normalizedCommand.length - 10) ~/ 2;
      analysis['isPatternMatch'] = true;

      // Check if we have a pattern-based response
      final fixedData = getFixedEMVData();
      if (fixedData?['responses'] != null) {
        final responses = fixedData!['responses'] as Map<String, dynamic>;
        analysis['hasPatternResponse'] =
            responses.containsKey('AC_PATTERN_$pattern');
      }
    }

    // Enhanced READ RECORD analysis
    if (analysis['isReadRecord'] as bool) {
      final sfi = _extractSFIFromReadRecord(normalizedCommand);
      final record = _extractRecordFromReadRecord(normalizedCommand);

      analysis['sfi'] = sfi;
      analysis['record'] = record;
      analysis['sfiName'] = 'SFI $sfi';
      analysis['isNewPosRequest'] = normalizedCommand == '00B2012400';
      analysis['isPreviousPosRequest'] = normalizedCommand == '00B2050C00';
      analysis['isPosRequested'] = normalizedCommand == '00B2012400' ||
          normalizedCommand == '00B2050C00';
    }

    // Add AID-specific analysis
    if (analysis['isAID'] as bool) {
      analysis['extractedAID'] = _extractAIDFromCommand(commandHex);
      analysis['aidBrand'] =
          _determineAIDBrand(analysis['extractedAID'] as String?);
    }

    return analysis;
  }

  static String _getGenerateACType(String command) {
    if (command.length < 6) return 'Unknown';

    final p1 = command.substring(4, 6);
    switch (p1.toUpperCase()) {
      case '10':
        return 'ARQC (Authorization Request Cryptogram)';
      case '50':
        return 'TC (Transaction Certificate)';
      case '90':
        return 'AAC (Application Authentication Cryptogram)';
      default:
        return 'Unknown GENERATE AC Type';
    }
  }

  static int _extractSFIFromReadRecord(String normalizedCommand) {
    if (normalizedCommand.length >= 8) {
      try {
        final p2 = int.parse(normalizedCommand.substring(6, 8), radix: 16);
        return (p2 >> 3) & 0x1F;
      } catch (e) {
        return 0;
      }
    }
    return 0;
  }

  static int _extractRecordFromReadRecord(String normalizedCommand) {
    if (normalizedCommand.length >= 6) {
      try {
        return int.parse(normalizedCommand.substring(4, 6), radix: 16);
      } catch (e) {
        return 0;
      }
    }
    return 0;
  }

  static Map<String, dynamic> _analyzeCommandStructure(
      String normalizedCommand) {
    if (normalizedCommand.length < 8) {
      return {'valid': false, 'reason': 'Command too short'};
    }

    final cla = normalizedCommand.substring(0, 2);
    final ins = normalizedCommand.substring(2, 4);
    final p1 = normalizedCommand.substring(4, 6);
    final p2 = normalizedCommand.substring(6, 8);

    String commandType = 'Unknown';
    if (cla == '00' && ins == 'A4') commandType = 'SELECT';
    if (cla == '80' && ins == 'A8') commandType = 'GET PROCESSING OPTIONS';
    if (cla == '00' && ins == 'B2') commandType = 'READ RECORD';

    return {
      'valid': true,
      'cla': cla,
      'ins': ins,
      'p1': p1,
      'p2': p2,
      'commandType': commandType,
      'dataLength': (normalizedCommand.length - 8) ~/ 2,
    };
  }

  // Determine AID brand
  static String _determineAIDBrand(String? aid) {
    if (aid == null) return 'Unknown';

    final upperAID = aid.toUpperCase();
    if (upperAID.startsWith('A000000003')) return 'Visa';
    if (upperAID.startsWith('A000000004')) return 'MasterCard';
    if (upperAID.startsWith('A000000524')) return 'RuPay';
    if (upperAID.startsWith('A000000025')) return 'American Express';
    if (upperAID.startsWith('A000000065')) return 'JCB';
    if (upperAID.startsWith('A000000152')) return 'Discover';

    return 'Unknown';
  }

  // Get supported AIDs from stored data
  static List<String> getSupportedAIDs() {
    final fixedData = getFixedEMVData();
    if (fixedData?['aidMapping'] != null) {
      final aidMapping = fixedData!['aidMapping'] as Map<String, dynamic>;
      return List<String>.from(aidMapping['supportedAIDs'] ?? []);
    }
    return [];
  }

  // Get AID-specific response
  static String? getAIDSpecificResponse(String aid) {
    final fixedData = getFixedEMVData();
    if (fixedData?['aidMapping'] != null) {
      final aidMapping = fixedData!['aidMapping'] as Map<String, dynamic>;
      final aidResponses = aidMapping['aidResponses'] as Map<String, dynamic>?;
      return aidResponses?[aid] as String?;
    }
    return null;
  }

  // EMV Response Storage (for dynamic responses)
  static Future<void> storeEMVResponse(EMVResponse response) async {
    final responses = getStoredEMVResponses();
    responses[response.command] = response;

    final jsonMap =
        responses.map((key, value) => MapEntry(key, value.toJson()));
    await _prefs.setString(_emvResponsesKey, json.encode(jsonMap));
  }

  static Map<String, EMVResponse> getStoredEMVResponses() {
    final jsonString = _prefs.getString(_emvResponsesKey);
    if (jsonString == null) return {};

    try {
      final Map<String, dynamic> jsonMap = json.decode(jsonString);
      return jsonMap.map((key, value) =>
          MapEntry(key, EMVResponse.fromJson(value as Map<String, dynamic>)));
    } catch (e) {
      return {};
    }
  }

  // POS Interaction Storage - enhanced for AID tracking
  static Future<void> storePOSInteraction(POSInteraction interaction) async {
    final interactions = getPOSInteractions();
    interactions.add(interaction);

    // Keep last 150 interactions (increased for AID tracking)
    if (interactions.length > 150) {
      interactions.removeRange(0, interactions.length - 150);
    }

    final jsonList = interactions.map((i) => i.toJson()).toList();
    await _prefs.setString(_posInteractionsKey, json.encode(jsonList));
  }

  static List<POSInteraction> getPOSInteractions() {
    final jsonString = _prefs.getString(_posInteractionsKey);
    if (jsonString == null) return [];

    try {
      final List<dynamic> jsonList = json.decode(jsonString);
      return jsonList.map((json) => POSInteraction.fromJson(json)).toList();
    } catch (e) {
      return [];
    }
  }

  // Clear methods
  static Future<void> clearEMVResponses() async {
    await _prefs.remove(_emvResponsesKey);
  }

  static Future<void> clearPOSInteractions() async {
    await _prefs.remove(_posInteractionsKey);
  }

  static Future<void> clearAllData() async {
    await clearEMVResponses();
    await clearPOSInteractions();
    await clearFixedEMVData();
  }

  // Status check methods
  static bool hasStoredEMVData() {
    return hasFixedEMVData() || getStoredEMVResponses().isNotEmpty;
  }

  // Enhanced statistics with AID support
  static Map<String, dynamic> getStorageStats() {
    final fixedData = getFixedEMVData();
    final dynamicResponses = getStoredEMVResponses();
    final interactions = getPOSInteractions();

    // Enhanced AID analysis
    final supportedAIDs = getSupportedAIDs();
    final aidInteractions = interactions
        .where((i) => i.commandDescription.contains('AID'))
        .toList();
    final matchedAIDRequests = aidInteractions.where((i) => i.isMatched).length;
    final rejectedAIDRequests =
        aidInteractions.where((i) => !i.isMatched).length;

    return {
      'hasFixedData': hasFixedEMVData(),
      'fixedDataCount': fixedData?['responses']?.length ?? 0,
      'dynamicResponseCount': dynamicResponses.length,
      'interactionCount': interactions.length,
      'supportedAIDCount': supportedAIDs.length,
      'supportedAIDs': supportedAIDs,
      'aidRequestCount': aidInteractions.length,
      'matchedAIDRequests': matchedAIDRequests,
      'rejectedAIDRequests': rejectedAIDRequests,
      'lastFixedDataTime': fixedData?['timestamp'],
      'version': fixedData?['version'] ?? '1.0',
      'hasCoreResponses': fixedData != null
          ? _hasCoreResponses(
              Map<String, String>.from(fixedData['responses'] ?? {}))
          : false,
    };
  }

  // Get command patterns for debugging
  static Map<String, String> getCommandPatterns() {
    return {
      'PPSE': '00A404...325041592E5359532E4444463031',
      'AID': '00A40400[Length][AID] (AID-specific matching)',
      'GPO': '80A8... (with proper PDOL construction)',
      'READ_RECORD_SFI1': '00B2[Record]0C00 (SFI 1)',
      'READ_RECORD_SFI2': '00B2[Record]1400 (SFI 2)',
      'READ_RECORD_SFI3': '00B2[Record]1C00 (SFI 3)',
      'READ_RECORD_SFI4': '00B2[Record]2400 (SFI 4) - NEW POS REQUEST',
      'READ_RECORD_SFI5': '00B2[Record]2C00 (SFI 5)',
      'POS_REQUEST_NEW': '00B2012400 (SFI 4, Record 1)',
      'POS_REQUEST_PREV': '00B2050C00 (SFI 1, Record 5)',
    };
  }

  // Enhanced debugging information
  static Map<String, dynamic> getDebugInfo() {
    final fixedData = getFixedEMVData();
    final interactions = getPOSInteractions();

    // Check for POS requested commands
    final posRequestedCommands = {
      '00B2012400': 'READ_RECORD_1_SFI4',
      '00B2050C00': 'READ_RECORD_5_SFI1',
    };

    final posCommandStatus = <String, dynamic>{};
    for (final entry in posRequestedCommands.entries) {
      final command = entry.key;
      final storageKey = entry.value;
      final hasStored =
          fixedData?['responses']?.containsKey(storageKey) ?? false;
      final interactionCount = interactions
          .where((i) =>
              i.receivedCommand.toUpperCase().replaceAll(' ', '') == command)
          .length;

      posCommandStatus[command] = {
        'storageKey': storageKey,
        'hasStoredResponse': hasStored,
        'interactionCount': interactionCount,
        'description': command == '00B2012400'
            ? 'SFI 4, Record 1 (NEW)'
            : 'SFI 1, Record 5 (PREVIOUS)',
      };
    }

    return {
      'storage': getStorageStats(),
      'patterns': getCommandPatterns(),
      'posRequestedCommands': posCommandStatus,
      'recentInteractions': interactions
          .take(5)
          .map((i) => {
                'command': i.receivedCommand.length > 20
                    ? '${i.receivedCommand.substring(0, 20)}...'
                    : i.receivedCommand,
                'description': i.commandDescription.split('\n')[0],
                'matched': i.isMatched,
                'timestamp': i.timestamp.toIso8601String(),
              })
          .toList(),
      'aidMapping': fixedData?['aidMapping'],
      'commands': fixedData?['commands'],
    };
  }

  static Future<void> storeVisaMultiAmountData(
      Map<String, String> responses) async {
    final cardType = responses['CARD_TYPE'] ?? 'VISA';

    // Keep your existing storage UNCHANGED
    await storeFixedEMVData(responses);

    // ADD new multi-amount storage (safe addition)
    final multiAmountData = {
      'baseResponses': responses, // Your proven $100 responses
      'cardType': cardType,
      'timestamp': DateTime.now().toIso8601String(),
      'version': '2.4', // Increment version
      'multiAmountSupport': true,
      'amountTemplates': {
        'high_amount': responses, // $100+ (your working format - 89 bytes)
        'medium_amount': responses, // $50-$99 (will be enhanced)
        'low_amount': responses, // <$50 (will be enhanced)
      },
      'responseLengths': {
        'high_amount': 89, // Your proven length
        'medium_amount': 146, // Extended length for $50
        'low_amount': 146, // Extended length for small amounts
      }
    };

    await _prefs.setString(
        'visa_multi_amount_data', json.encode(multiAmountData));
    debugPrint(
        '✅ VISA multi-amount data stored (base functionality preserved)');
  }

// ADD this new method for template selection (100% safe)
  static String? getVisaResponseForAmount(
      String command, String? detectedAmount) {
    // First try your existing method (100% backward compatible)
    final existingResponse = getResponseForCommand(command);
    if (existingResponse != null) {
      return existingResponse; // Your proven responses work!
    }

    // NEW: Multi-amount logic (only if existing fails)
    if (detectedAmount != null) {
      final multiData = _getVisaMultiAmountData();
      if (multiData != null) {
        final amountValue = double.tryParse(detectedAmount) ?? 100.0;
        final templateKey = _getTemplateKey(amountValue);
        final templates = multiData['amountTemplates'] as Map<String, dynamic>?;

        if (templates != null && templates.containsKey(templateKey)) {
          final template = templates[templateKey] as Map<String, dynamic>;
          return _getResponseFromTemplate(command, template);
        }
      }
    }

    return null;
  }

// ADD helper methods (100% safe additions)
  static Map<String, dynamic>? _getVisaMultiAmountData() {
    final jsonString = _prefs.getString('visa_multi_amount_data');
    if (jsonString == null) return null;

    try {
      return json.decode(jsonString) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('Error loading VISA multi-amount data: $e');
      return null;
    }
  }

  static String _getTemplateKey(double amount) {
    if (amount >= 100.0) return 'high_amount'; // Your proven $100+ format
    if (amount >= 50.0) return 'medium_amount'; // Extended format for $50-$99
    return 'low_amount'; // Extended format for <$50
  }

  static String? _getResponseFromTemplate(
      String command, Map<String, dynamic> template) {
    // Your existing command mapping logic (unchanged)
    if (template.containsKey(command)) {
      return template[command] as String?;
    }
    return null;
  }

  static Future<void> storeVisaExtendedData(
      Map<String, String> responses) async {
    final cardType = responses['CARD_TYPE'] ?? 'VISA';

    // Store your existing data first (unchanged)
    await storeFixedEMVData(responses);

    // NEW: Enhanced storage for multi-amount VISA data
    final extendedData = {
      'baseResponses': responses,
      'cardType': cardType,
      'timestamp': DateTime.now().toIso8601String(),
      'version': '2.5',
      'extendedSupport': true,
      'responseFormats': _analyzeResponseFormats(responses),
      'amountSpecific': {
        'format_89': _extract89ByteResponses(responses), // Your $100 format
        'format_146':
            _extract146ByteResponses(responses), // $50 extended format
      }
    };

    await _prefs.setString('visa_extended_data', json.encode(extendedData));
    debugPrint('✅ VISA extended multi-amount data stored');
  }

// ADD helper methods for response analysis (100% safe)
  static Map<String, dynamic> _analyzeResponseFormats(
      Map<String, String> responses) {
    final formats = <String, List<String>>{
      'short_format': [], // 89 bytes or less
      'long_format': [], // 146 bytes or more
    };

    responses.forEach((key, response) {
      final byteLength = response.length ~/ 2;
      if (byteLength <= 89) {
        formats['short_format']!.add(key);
      } else if (byteLength >= 146) {
        formats['long_format']!.add(key);
      }
    });

    return {
      'shortCount': formats['short_format']!.length,
      'longCount': formats['long_format']!.length,
      'shortCommands': formats['short_format'],
      'longCommands': formats['long_format'],
    };
  }

  static Map<String, String> _extract89ByteResponses(
      Map<String, String> responses) {
    final shortResponses = <String, String>{};
    responses.forEach((key, response) {
      if (response.length <= 178) {
        // 89 bytes * 2
        shortResponses[key] = response;
      }
    });
    return shortResponses;
  }

  static Map<String, String> _extract146ByteResponses(
      Map<String, String> responses) {
    final longResponses = <String, String>{};
    responses.forEach((key, response) {
      if (response.length >= 292) {
        // 146 bytes * 2
        longResponses[key] = response;
      }
    });
    return longResponses;
  }

  static Future<void> storeVisa50Data(Map<String, String> responses) async {
    final cardType = 'VISA';
    responses['CARD_TYPE'] = cardType;

    // Store with enhanced metadata for $50 operation
    final visa50Data = {
      'responses': responses,
      'cardType': cardType,
      'timestamp': DateTime.now().toIso8601String(),
      'version': '2.6',
      'focusedAmount': '50.00',
      'extendedFormat': true,
      'responseLengths': _analyzeResponseLengths(responses),
      'commands': _buildVisa50CommandDictionary(responses),
    };

    await _prefs.setString(_fixedEMVDataKey, json.encode(visa50Data));
    debugPrint('✅ VISA \$50 focused data stored successfully');
  }

// ADD helper methods
  static Map<String, int> _analyzeResponseLengths(
      Map<String, String> responses) {
    final lengths = <String, int>{};
    responses.forEach((key, response) {
      lengths[key] = response.length ~/ 2;
    });
    return lengths;
  }

  static Map<String, String> _buildVisa50CommandDictionary(
      Map<String, String> responses) {
    return {
      'PPSE': '00A404000E325041592E5359532E444446303100',
      'VISA_AID': '00A4040007A0000000031010',
      'GPO_50': 'Dynamic GPO for \$50',
      'CRITICAL_READ': '00B2030C00', // Your critical command
      'POS_REQUEST': '00B2012400', // POS requested command
    };
  }
}
