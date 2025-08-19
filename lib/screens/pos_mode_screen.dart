import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pos_command_reader/models/emv_logging_models.dart';
import 'package:pos_command_reader/models/emv_transaction_models.dart';
import 'package:pos_command_reader/services/Firebase_logging_service.dart';
import 'package:pos_command_reader/services/emv_transaction_service.dart';
import 'package:pos_command_reader/services/pos_logger_service.dart';

import '../models/pos_interaction.dart';
import '../services/storage_service.dart';

class POSModeScreen extends StatefulWidget {
  const POSModeScreen({super.key});

  @override
  State<POSModeScreen> createState() => _POSModeScreenState();
}

class _POSModeScreenState extends State<POSModeScreen> {
  static const MethodChannel _channel = MethodChannel('emv_hce_channel');

  bool _isHCEActive = false;
  bool _isHCESupported = false;
  List<POSInteraction> _interactions = [];
  Map<String, String> _storedResponses = {};
  Map<String, String> _storedAIDResponses = {};
  final ScrollController _scrollController = ScrollController();
  VirtualCardDisplay? _virtualCard;

  // Pre-computed response cache for instant lookups
  Map<String, String> _responseCache = {};
  bool _visaAIDSelected = false;
  int _totalCommands = 0;
  int _matchedRequests = 0;
  int _unhandledRequests = 0;
  int _postAIDCommands = 0;
  String _currentSequence = 'Waiting for first command...';

  String? _storedCardType;
  bool _isRupayCard = false;
  bool _deactivationPrevented = false;

  String _expectedNextCommand = 'PPSE';
  int _transactionStep = 0;

  bool _isMasterCard = false;
  bool _hasStoredData = false;

  bool _transactionMode = false;
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _merchantController =
      TextEditingController(text: 'Test Merchant');
  EMVTransaction? _lastTransaction;
  List<EMVTransaction> _transactionHistory = [];
  bool _waitingForPOS = false;
  EMVTransaction? _activeTransaction;
  String _transactionProgress = '';
  int _progressPercentage = 0;
  List<String> _remainingSteps = [];

  bool _dynamicMode = false;
  bool _waitingForAmount = false;
  String? _detectedAmount;
  String? _detectedCurrency;
  String? _autoTransactionId;

  bool _debugMode = false;
  List<String> _debugLogs = [];
  String? _lastGPOCommand;
  Map<String, dynamic>? _lastDetectionAttempt;

  String? _currentPOSSessionId;
  DateTime? _posSessionStartTime;
  int _posCommandSequence = 0;
  bool _firebaseLoggingActive = false;

  bool _isLoggingActive = false;
  String? _currentLogSessionId;

  @override
  void initState() {
    super.initState();
    _loadStoredDataAndBuildCache();
    _initializeHCE();
    _setupMethodCallHandler();
    _updateAndroidResponseCache();

    _loadTransactionHistory();
    _createVirtualCardIfNeeded();
    _loadVirtualCard();

    FirebaseLoggingService.initialize();
  }

  @override
  void dispose() {
    if (_firebaseLoggingActive && _currentPOSSessionId != null) {
      FirebaseLoggingService.endPOSInteractionSession(
        cardType: _storedCardType ?? 'UNKNOWN',
        status: POSInteractionStatus.completed,
        metadata: {
          'disposedByApp': true,
          'totalInteractions': _interactions.length,
          'sessionDuration': _posSessionStartTime != null
              ? DateTime.now().difference(_posSessionStartTime!).inMilliseconds
              : 0,
        },
      );
    }

    _scrollController.dispose();
    _amountController.dispose(); // NEW
    _merchantController.dispose(); // NEW
    super.dispose();
  }

  void _loadVirtualCard() {
    setState(() {
      _virtualCard = StorageService.getOrCreateDefaultCard();
    });
  }

  void _loadTransactionHistory() {
    setState(() {
      _transactionHistory = EMVTransactionService.getTransactionHistory();
    });
  }

  Future<void> _createVirtualCardIfNeeded() async {
    final existingCard = EMVTransactionService.getVirtualCard();
    if (existingCard == null && _storedResponses.isNotEmpty) {
      await EMVTransactionService.createVirtualCard(
        _storedResponses,
        _storedCardType ?? 'UNKNOWN',
        null, // You can extract card details from READ_RECORD data if available
      );
      print('💳 Virtual card created for ${_storedCardType}');
    }
  }

  String _formatTimestamp(DateTime timestamp) {
    return '${timestamp.day}/${timestamp.month}/${timestamp.year} '
        '${timestamp.hour.toString().padLeft(2, '0')}:'
        '${timestamp.minute.toString().padLeft(2, '0')}';
  }

  void _loadStoredDataAndBuildCache() {
    setState(() {
      final fixedData = StorageService.getFixedEMVData();

      if (fixedData != null && fixedData['responses'] != null) {
        _storedResponses = Map<String, String>.from(fixedData['responses']);
        _storedCardType = fixedData['cardType'] as String?;
        _isRupayCard = _storedCardType == 'RUPAY';
        _isMasterCard = _storedCardType == 'MASTERCARD';
        _hasStoredData = _storedResponses.isNotEmpty;

        // Check if this is $50 focused data
        final focusedAmount = fixedData['focusedAmount'] as String?;
        if (focusedAmount == '50.00') {
          debugPrint(
              '💰 Loaded VISA \$50 focused data (${_storedResponses.length} responses)');
        }

        _buildOptimized50Cache();
      }

      _interactions = StorageService.getPOSInteractions();
    });
  }

  void _buildOptimized50Cache() {
    _responseCache.clear();

    if (_storedResponses.isEmpty) return;

    debugPrint('🔧 Building optimized \$50 response cache...');

    // PPSE (unchanged)
    final ppseCommand = '00A404000E325041592E5359532E444446303100';
    if (_storedResponses.containsKey('PPSE')) {
      _responseCache[ppseCommand] = _storedResponses['PPSE']!;
    }

    // VISA AID (unchanged)
    if (_storedResponses.containsKey('AID')) {
      _responseCache['00A4040007A000000003101000'] = _storedResponses['AID']!;
    }

    // GPO with $50 optimization
    if (_storedResponses.containsKey('GPO')) {
      _responseCache['GPO_PATTERN'] = _storedResponses['GPO']!;
      _responseCache['80A8'] = _storedResponses['GPO']!;
    }

    // OPTIMIZED: Critical READ RECORD commands with extended data support
    final optimizedReadRecords = {
      'READ_RECORD_1_SFI1': '00B2010C00',
      'READ_RECORD_2_SFI1': '00B2020C00',
      'READ_RECORD_3_SFI1': '00B2030C00', // Critical command
      'READ_RECORD_4_SFI1': '00B2040C00',
      'READ_RECORD_5_SFI1': '00B2050C00',
      'READ_RECORD_1': '00B2011400',
      'READ_RECORD_2': '00B2021400',
      'READ_RECORD_3': '00B2031400',
      'READ_RECORD_4': '00B2041400',
      'READ_RECORD_1_SFI4': '00B2012400', // POS request
    };

    optimizedReadRecords.forEach((storageKey, command) {
      if (_storedResponses.containsKey(storageKey)) {
        _responseCache[command] = _storedResponses[storageKey]!;

        final responseLength = _storedResponses[storageKey]!.length ~/ 2;
        debugPrint(
            '✅ \$50 optimized: $command -> $storageKey ($responseLength bytes)');

        if (command == '00B2030C00') {
          debugPrint('🎯 CRITICAL VISA COMMAND CACHED: $command');
        }
      }
    });

    debugPrint(
        '✅ \$50 optimized cache ready: ${_responseCache.length} commands');
  }

  void _logDebug(String message) {
    if (_debugMode) {
      final timestamp = DateTime.now().toString().substring(11, 23);
      setState(() {
        _debugLogs.add('[$timestamp] $message');
        // Keep only last 50 logs
        if (_debugLogs.length > 50) {
          _debugLogs.removeAt(0);
        }
      });
    }
    debugPrint(message);
  }

  void _testAmountParsing() {
    _logDebug('🧪 TESTING AMOUNT PARSING WITH REAL SCENARIOS');

    // Test different amount formats based on your logs
    final testAmounts = {
      // Your actual detected values
      '000000000076': '\$0.76 (76 cents)', // $76 scenario
      '000000000001': '\$0.01 (1 cent)', // $100 scenario (wrong detection)

      // Expected correct values for common amounts
      '000000007600': '\$76.00 (7600 cents)', // Correct $76
      '000000010000': '\$100.00 (10000 cents)', // Correct $100
      '000000005000': '\$50.00 (5000 cents)',
      '000000002500': '\$25.00 (2500 cents)',
      '000000001000': '\$10.00 (1000 cents)',
      '000000000500': '\$5.00 (500 cents)',
      '000000000100': '\$1.00 (100 cents)',

      // Binary format tests
      '00001DCC': '\$76.00 (7600 in binary)', // 7600 in hex
      '00002710': '\$100.00 (10000 in binary)', // 10000 in hex
    };

    for (final entry in testAmounts.entries) {
      final hex = entry.key;
      final expected = entry.value;

      try {
        // Simulate amount parsing
        final amountInCents = int.parse(hex, radix: 16);
        final dollars = amountInCents ~/ 100;
        final cents = amountInCents % 100;
        final formatted = '\$${dollars}.${cents.toString().padLeft(2, '0')}';

        _logDebug(
            '🧪 $hex → $amountInCents cents → $formatted (expected: $expected)');
      } catch (e) {
        _logDebug('🧪 ❌ $hex → ERROR: $e');
      }
    }

    _showSnackBar('Enhanced amount parsing test completed - check debug logs');
  }

  Future<void> _updateAndroidResponseCache() async {
    try {
      // Debug what we're sending
      _debugPrintStoredResponses();
      final cacheData = Map<String, String>.from(_storedResponses);
      cacheData['CARD_TYPE'] = _storedCardType ?? 'VISA';

      // Send the stored responses directly to Android
      await _channel.invokeMethod('updateResponseCache', {
        'responses': _storedResponses, // Send the actual stored responses
      });

      debugPrint('✅ Android cache updated with card type: ${_storedCardType}');

      debugPrint(
          '✅ Android response cache updated with ${_storedResponses.length} responses');

      if (_isRupayCard) {
        debugPrint('🔒 RuPay deactivation protection should now be active');
      }

      // Verify by checking specific commands
      final ppseCommand = '00A404000E325041592E5359532E444446303100';
      final visaAIDCommand = '00A4040007A000000003101000';

      debugPrint(
          '🔍 Checking cache for PPSE: ${_storedResponses.containsKey('PPSE')}');
      debugPrint(
          '🔍 Checking cache for AID: ${_storedResponses.containsKey('AID')}');
      debugPrint(
          '🔍 Checking cache for GPO: ${_storedResponses.containsKey('GPO')}');
    } catch (e) {
      debugPrint('❌ Failed to update Android response cache: $e');
    }
  }

  void _buildResponseCache() {
    _responseCache.clear();

    if (_storedResponses.isEmpty) return;

    print(
        '🔧 Building response cache for ${_isRupayCard ? 'RuPay' : 'Visa'} card...');

    if (_storedResponses.containsKey('READ_RECORD_3_SFI1')) {
      _responseCache['00B2030C00'] = _storedResponses['READ_RECORD_3_SFI1']!;
      print(
          '🎯 CRITICAL VISA COMMAND CACHED: 00B2030C00 -> READ_RECORD_3_SFI1');
      print('🎯 Response: ${_storedResponses['READ_RECORD_3_SFI1']}');
    } else {
      print('❌ CRITICAL: READ_RECORD_3_SFI1 not found in stored responses!');
      print(
          'Available keys: ${_storedResponses.keys.where((k) => k.contains('SFI1')).join(', ')}');
    }

    // Cache PPSE command (same for both cards)
    final ppseCommand = '00A404000E325041592E5359532E444446303100';
    if (_storedResponses.containsKey('PPSE')) {
      _responseCache[ppseCommand] = _storedResponses['PPSE']!;
    }

    // Cache AID command based on card type
    if (_storedResponses.containsKey('AID')) {
      if (_isRupayCard) {
        // RuPay AID commands
        _responseCache['00A4040008A000000524101000'] = _storedResponses['AID']!;
        _responseCache['00A4040008A000000524101100'] = _storedResponses['AID']!;
        _responseCache['00A4040008A000000524102000'] = _storedResponses['AID']!;
      } else if (_isMasterCard) {
        // MasterCard AID commands
        _responseCache['00A4040007A000000004101000'] = _storedResponses['AID']!;
        _responseCache['00A4040007A000000004220300'] = _storedResponses['AID']!;
        _responseCache['00A4040007A000000004306000'] = _storedResponses['AID']!;
        _responseCache['00A4040007A000000004301000'] =
            _storedResponses['AID']!; // Cirrus
      } else {
        // Visa AID command
        _responseCache['00A4040007A000000003101000'] = _storedResponses['AID']!;
      }
    }

    // Cache GPO pattern
    if (_storedResponses.containsKey('GPO')) {
      _responseCache['80A8'] = _storedResponses['GPO']!; // Pattern for any GPO
    }

    if (_isMasterCard) {
      var exactResponsesCached = 0;

      // Cache EXACT pattern-based responses (highest priority)
      _storedResponses.forEach((key, response) {
        if (key.startsWith('EXACT_')) {
          final pattern = key.substring('EXACT_'.length);
          _responseCache[pattern] = response;
          exactResponsesCached++;
          print(
              '✅ EXACT MasterCard GENERATE AC cached: $pattern -> ${response.substring(0, 16)}...');
        }
      });

      // Cache direct EXACT responses
      final exactACKeys = [
        'GENERATE_AC_AAC_2',
        'GENERATE_AC_AAC_3',
        'GENERATE_AC_ARQC',
        'GENERATE_AC_TC',
        'GENERATE_AC_PRIMARY'
      ];

      for (final key in exactACKeys) {
        if (_storedResponses.containsKey(key)) {
          final response = _storedResponses[key]!;

          // Cache with multiple patterns for compatibility
          if (key == 'GENERATE_AC_AAC_2' ||
              key == 'GENERATE_AC_AAC_3' ||
              key == 'GENERATE_AC_PRIMARY') {
            _responseCache['80AE9000'] = response; // Most common pattern
          }
          if (key == 'GENERATE_AC_ARQC') {
            _responseCache['80AE1000'] = response;
          }
          if (key == 'GENERATE_AC_TC') {
            _responseCache['80AE5000'] = response;
          }

          exactResponsesCached++;
          print('✅ EXACT MasterCard GENERATE AC cached: $key');
        }
      }

      if (exactResponsesCached > 0) {
        print(
            '🔐 EXACT GENERATE AC responses ready: $exactResponsesCached cached');
      } else {
        print('⚠️ No EXACT GENERATE AC responses found - will use fallbacks');
      }
    }

    // Cache READ RECORD commands (same for both cards)
    final readRecordMappings = {
      // SFI 1 records - CRITICAL FOR VISA
      'READ_RECORD_1_SFI1': '00B2010C00',
      'READ_RECORD_2_SFI1': '00B2020C00',
      'READ_RECORD_3_SFI1': '00B2030C00', // 🎯 YOUR CRITICAL COMMAND
      'READ_RECORD_4_SFI1': '00B2040C00',
      'READ_RECORD_5_SFI1': '00B2050C00',
      'READ_RECORD_6_SFI1': '00B2060C00',

      // SFI 2 records - existing ones
      'READ_RECORD_1': '00B2011400',
      'READ_RECORD_2': '00B2021400',
      'READ_RECORD_3': '00B2031400',
      'READ_RECORD_4': '00B2041400',
      'READ_RECORD_5_SFI2': '00B2051400',

      // SFI 3 records
      'READ_RECORD_1_SFI3': '00B2011C00',
      'READ_RECORD_2_SFI3': '00B2021C00',
      'READ_RECORD_3_SFI3': '00B2031C00',
      'READ_RECORD_4_SFI3': '00B2041C00',
      'READ_RECORD_5_SFI3': '00B2051C00',
      'READ_RECORD_6_SFI3': '00B2061C00',

      // SFI 4 records
      'READ_RECORD_1_SFI4': '00B2012400',
      'READ_RECORD_2_SFI4': '00B2022400',
      'READ_RECORD_3_SFI4': '00B2032400',
      'READ_RECORD_4_SFI4': '00B2042400',

      // SFI 5 records
      'READ_RECORD_1_SFI5': '00B2012C00',
      'READ_RECORD_2_SFI5': '00B2022C00',

      // SFI 6 records
      'READ_RECORD_1_SFI6': '00B2013400',

      // SFI 7 records
      'READ_RECORD_1_SFI7': '00B2013C00',
    };

    readRecordMappings.forEach((storageKey, command) {
      if (_storedResponses.containsKey(storageKey)) {
        _responseCache[command] = _storedResponses[storageKey]!;

        if (command == '00B2030C00') {
          print('🎯 VERIFIED: Critical VISA command cached: $command');
          print('🎯 Full response: ${_storedResponses[storageKey]}');
        } else {
          print('✅ Read record cached: $command -> $storageKey');
        }
      }
    });

    if (_storedCardType == 'VISA' || _storedCardType == null) {
      _buildVisaEnhancedCache();
    }

    print('✅ Response cache built: ${_responseCache.length} commands cached');

    if (_responseCache.containsKey('00B2030C00')) {
      print('🎯 VERIFICATION SUCCESS: 00B2030C00 is ready for POS interaction');
      print(
          '🎯 Response length: ${_responseCache['00B2030C00']!.length} characters');
    } else {
      print('❌ CRITICAL ERROR: 00B2030C00 not found in cache!');
      print(
          'Available commands: ${_responseCache.keys.where((k) => k.startsWith('00B2')).join(', ')}');
    }

    if (_isMasterCard) {
      print('🔍 MasterCard EXACT GENERATE AC coverage:');
      final acPatterns = ['80AE9000', '80AE1000', '80AE5000'];
      acPatterns.forEach((pattern) {
        if (_responseCache.containsKey(pattern)) {
          print(
              '  ✅ $pattern (EXACT) -> ${_responseCache[pattern]!.substring(0, 16)}...');
        } else {
          print('  ⚠️ $pattern -> No exact response available');
        }
      });
    }
  }

  String? _getVisaExtendedResponse(String command, String? detectedAmount) {
    if (_storedCardType != 'VISA' || detectedAmount == null) {
      return null;
    }

    try {
      final amountValue = double.parse(detectedAmount);

      // Use proven responses for $100+ (your working system - unchanged)
      if (amountValue >= 100.0) {
        return _responseCache[command];
      }

      // For lower amounts, try to get extended response
      if (amountValue < 100.0) {
        return _getExtendedFormatResponse(command, amountValue);
      }
    } catch (e) {
      debugPrint('Error in VISA extended response: $e');
    }

    return _responseCache[command]; // Fallback to your proven responses
  }

  String? _getExtendedFormatResponse(String command, double amount) {
    // Check for extended format responses first
    final extendedKey = '${command}_EXTENDED';
    if (_responseCache.containsKey(extendedKey)) {
      debugPrint(
          '✅ Using extended format for $command at \$${amount.toStringAsFixed(2)}');
      return _responseCache[extendedKey];
    }

    // Check for long format responses
    final longKey = '${command}_LONG';
    if (_responseCache.containsKey(longKey)) {
      debugPrint(
          '✅ Using long format for $command at \$${amount.toStringAsFixed(2)}');
      return _responseCache[longKey];
    }

    // Generate extended response from base response
    final baseResponse = _responseCache[command];
    if (baseResponse != null && amount < 100.0) {
      return _generateExtendedResponse(baseResponse, command);
    }

    return null;
  }

  String? _generateExtendedResponse(String baseResponse, String command) {
    if (command.startsWith('00B2') && baseResponse.length == 178) {
      // 89 bytes
      // Add the missing 57 bytes (114 hex chars) based on your debug analysis
      final extendedData =
          'E31CBA8EDAA4330D50EB91158117D434096D4ECC5102710F0C03802DD1CC2ECE705E722F9B52FA69E63E1CAF6779CB620CB1000003010001';
      final newResponse = baseResponse.substring(0, baseResponse.length - 4) +
          extendedData +
          '9000';

      debugPrint(
          '🔧 Generated extended response: ${newResponse.length ~/ 2} bytes');
      return newResponse;
    }

    return baseResponse;
  }

  void _debugVisaCommand() {
    debugPrint('=== VISA COMMAND DEBUG ===');
    debugPrint('Card Type: $_storedCardType');
    debugPrint('Stored Responses Count: ${_storedResponses.length}');
    debugPrint('Response Cache Count: ${_responseCache.length}');

    // Check if your command is stored
    if (_storedResponses.containsKey('READ_RECORD_3_SFI1')) {
      final response = _storedResponses['READ_RECORD_3_SFI1']!;
      debugPrint('✅ READ_RECORD_3_SFI1 stored: $response');
    } else {
      debugPrint('❌ READ_RECORD_3_SFI1 NOT FOUND in stored responses');
      debugPrint(
          'Available SFI1 keys: ${_storedResponses.keys.where((k) => k.contains('SFI1')).join(', ')}');
    }

    // Check if your command is cached
    if (_responseCache.containsKey('00B2030C00')) {
      final response = _responseCache['00B2030C00']!;
      debugPrint('✅ 00B2030C00 cached: $response');

      // Verify it matches your expected response
      if (response == '700A9F0702C0805F280203569000') {
        debugPrint('🎯 PERFECT MATCH: Response matches your card data');
      } else {
        debugPrint(
            '⚠️ MISMATCH: Expected 700A9F0702C0805F280203569000, got $response');
      }
    } else {
      debugPrint('❌ 00B2030C00 NOT FOUND in response cache');
      debugPrint(
          'Available READ commands: ${_responseCache.keys.where((k) => k.startsWith('00B2')).join(', ')}');
    }

    debugPrint('=== END VISA DEBUG ===');
  }

  void _buildVisaEnhancedCache() {
    if (!(_storedCardType == 'VISA' || _storedCardType == null)) return;

    print('🏦 Building enhanced VISA response cache...');

    // Enhanced VISA SFI 1 records (including your required command)
    final visaSfi1Mappings = {
      'READ_RECORD_1_SFI1': '00B2010C00',
      'READ_RECORD_2_SFI1': '00B2020C00',
      'READ_RECORD_3_SFI1': '00B2030C00', // YOUR REQUIRED COMMAND
      'READ_RECORD_4_SFI1': '00B2040C00',
      'READ_RECORD_5_SFI1': '00B2050C00',
      'READ_RECORD_6_SFI1': '00B2060C00',
    };

    visaSfi1Mappings.forEach((storageKey, command) {
      if (_storedResponses.containsKey(storageKey)) {
        _responseCache[command] = _storedResponses[storageKey]!;
        print('✅ VISA SFI1 cached: $command -> $storageKey');

        if (command == '00B2030C00') {
          print('🎯 REQUIRED VISA COMMAND CACHED: $command');
        }
      }
    });

    // Enhanced VISA SFI 3 records
    final visaSfi3Mappings = {
      'READ_RECORD_1_SFI3': '00B2011C00',
      'READ_RECORD_2_SFI3': '00B2021C00',
      'READ_RECORD_3_SFI3': '00B2031C00',
      'READ_RECORD_4_SFI3': '00B2041C00',
      'READ_RECORD_5_SFI3': '00B2051C00',
      'READ_RECORD_6_SFI3': '00B2061C00',
    };

    visaSfi3Mappings.forEach((storageKey, command) {
      if (_storedResponses.containsKey(storageKey)) {
        _responseCache[command] = _storedResponses[storageKey]!;
        print('✅ VISA SFI3 cached: $command -> $storageKey');
      }
    });

    // VISA SFI 7 (advanced)
    if (_storedResponses.containsKey('READ_RECORD_1_SFI7')) {
      _responseCache['00B2013C00'] = _storedResponses['READ_RECORD_1_SFI7']!;
      print('✅ VISA SFI7 cached: 00B2013C00');
    }

    final visaCommandCount =
        visaSfi1Mappings.length + visaSfi3Mappings.length + 1;
    print(
        '🏦 VISA enhanced cache built: $visaCommandCount additional commands');
  }

  Future<void> _initializeHCE() async {
    try {
      final bool isSupported = await _channel.invokeMethod('isHCESupported');
      setState(() {
        _isHCESupported = isSupported;
      });

      if (!isSupported) {
        _showSnackBar('HCE not supported on this device');
      }
    } on PlatformException catch (e) {
      _showSnackBar('Error checking HCE support: ${e.message}');
    }
  }

  void _setupMethodCallHandler() {
    _channel.setMethodCallHandler((MethodCall call) async {
      debugPrint('📱 Method call received: ${call.method}');

      switch (call.method) {
        case 'onAPDUReceived':
          final String apduHex = call.arguments['apdu'] as String;
          _handlePOSCommandUltraFast(apduHex);
          break;

        case 'onPOSLogEntry':
          debugPrint('📝 onPOSLogEntry method called - handling...');
          _handleNativePOSLogEntry(call.arguments);
          break;

        case 'onHCEDeactivated':
          _onHCEDeactivated(call.arguments);
          break;

        case 'onHCEDeactivationPrevented':
          _onHCEDeactivationPrevented(call.arguments);
          break;

        case 'onHCEDeactivationBlocked':
          _onHCEDeactivationBlocked(call.arguments);
          break;

        case 'onConnectionStabilityProtection':
          _onConnectionStabilityProtection(call.arguments);
          break;

        case 'onTransactionStarted':
          _onTransactionStarted(call.arguments);
          break;

        case 'onTransactionProgress':
          _onTransactionProgress(call.arguments);
          break;

        case 'onTransactionCompleted':
          _onTransactionCompleted(call.arguments);
          break;

        case 'onDynamicModeEnabled':
          _onDynamicModeEnabled(call.arguments);
          break;

        case 'onDynamicAmountDetected':
          _logDebug('💰 Amount detection success received');
          _onDynamicAmountDetected(call.arguments);
          break;

        case 'onSmartAmountDetected':
          _logDebug('🎯 Smart POS-aware amount detection received');
          _onSmartAmountDetected(call.arguments);
          break;

        case 'onAmountDetected':
          _logDebug('💰 Legacy amount detection received');
          _onDynamicAmountDetected(call.arguments);
          break;

        case 'onAmountDetectionFailed':
          _onAmountDetectionFailed(call.arguments);
          break;

        case 'onGPOAnalysis':
          _onGPOAnalysis(call.arguments);
          break;

        default:
          debugPrint('❓ Unknown method call: ${call.method}');
          break;
      }
    });
  }

  void _handleNativePOSLogEntry(Map<String, dynamic> args) {
    try {
      debugPrint('📝 Processing native log entry...');

      final sessionId = args['sessionId'] as String?;
      final commandHex = args['commandHex'] as String;
      final responseHex = args['responseHex'] as String;
      final commandDescription = args['commandDescription'] as String;
      final isMatched = args['isMatched'] as bool;
      final processingTimeMs = args['processingTimeMs'] as int;
      final errorMessage = args['errorMessage'] as String?;

      debugPrint(
          '📝 Native log: $commandDescription (${isMatched ? 'SUCCESS' : 'FAILED'})');

      // Add to POS logger
      if (_isLoggingActive && sessionId == _currentLogSessionId) {
        POSLoggerService.addLogEntry(
          commandHex: commandHex,
          responseHex: responseHex,
          commandDescription: commandDescription,
          isMatched: isMatched,
          processingTimeMs: processingTimeMs,
          errorMessage: errorMessage,
        );

        debugPrint('📝 ✅ Log added to session');
        _showSnackBar('📝 Native log captured: $commandDescription');
      } else {
        debugPrint(
            '⚠️ Session mismatch: expected $_currentLogSessionId, got $sessionId');
      }
    } catch (e) {
      debugPrint('❌ Error in _handleNativePOSLogEntry: $e');
    }
  }

  void _onConnectionStabilityProtection(Map<String, dynamic> args) {
    final reason = args['reason'] as int;
    final reasonText = args['reasonText'] as String;
    final commandSequence = args['commandSequence'] as int;
    final timeSinceLastCommand = args['timeSinceLastCommand'] as int;
    final cardType = args['cardType'] as String?;

    print('🛡️ Connection Stability Protection Activated');
    print('🛡️ Reason: $reasonText');
    print('🛡️ Commands Processed: $commandSequence');
    print('🛡️ Time Since Last: ${timeSinceLastCommand}ms');
    print('🛡️ Card Type: $cardType');

    // Log protection event to Firebase
    if (_firebaseLoggingActive) {
      FirebaseLoggingService.updatePOSSessionMetadata({
        'connectionProtectionActivated': true,
        'protectionReason': reasonText,
        'protectionTime': DateTime.now().toIso8601String(),
        'commandsProcessedAtProtection': commandSequence,
        'timeSinceLastCommand': timeSinceLastCommand,
      });
    }

    setState(() {
      _currentSequence = 'Connection Protected - Transaction continuing...';
    });

    _showConnectionStabilityNotification(
        reasonText, commandSequence, timeSinceLastCommand);
  }

// NEW: Show connection stability notification
  void _showConnectionStabilityNotification(
      String reasonText, int commandSequence, int timeSinceLastCommand) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.wifi_protected_setup, color: Colors.blue),
            SizedBox(width: 8),
            Text('Connection Protected'),
          ],
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blue[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.blue[200]!),
              ),
              child: Column(
                children: [
                  const Icon(Icons.shield, color: Colors.blue, size: 32),
                  const SizedBox(height: 8),
                  const Text(
                    'Connection Stability Active',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Preventing premature disconnection',
                    style: TextStyle(
                      color: Colors.grey,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildConnectionDetailRow('Interruption Attempt', reasonText),
            _buildConnectionDetailRow('Commands Processed', '$commandSequence'),
            _buildConnectionDetailRow(
                'Connection Age', '${timeSinceLastCommand}ms'),
            _buildConnectionDetailRow('Protection Status', 'ACTIVE'),
            _buildConnectionDetailRow('Action Taken', 'Connection Maintained'),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.green[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.green[200]!),
              ),
              child: const Row(
                children: [
                  Icon(Icons.check_circle, color: Colors.green, size: 16),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Your transaction is continuing safely. The app prevented early disconnection and is maintaining the NFC connection with the POS terminal.',
                      style: TextStyle(fontSize: 12, color: Colors.green),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Continue'),
          ),
        ],
      ),
    );

    // Auto-close after 3 seconds
    Timer(const Duration(seconds: 3), () {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    });
  }

  void _onAmountDetectionFailed(Map<String, dynamic> args) {
    final reason = args['reason'] as String? ?? 'Unknown';
    final gpoData = args['gpoData'] as String? ?? '';
    final strategies = args['strategiesAttempted'] as List<dynamic>? ?? [];

    _logDebug('❌ Amount detection failed: $reason');
    _logDebug(
        '📥 GPO Data: ${gpoData.substring(0, math.min(40, gpoData.length))}...');
    _logDebug('🔍 Strategies tried: ${strategies.join(', ')}');

    setState(() {
      _lastDetectionAttempt = {
        'status': 'FAILED',
        'reason': reason,
        'gpoData': gpoData,
        'strategies': strategies,
        'timestamp': DateTime.now().toIso8601String(),
      };
    });

    _showSnackBar('❌ Amount detection failed - check debug logs');
  }

  void _onGPOAnalysis(Map<String, dynamic> args) {
    final pdolData = args['pdolData'] as String? ?? '';
    final dataLength = args['dataLength'] as int? ?? 0;
    final candidates = args['candidates'] as List<dynamic>? ?? [];

    _logDebug('🔍 GPO Analysis received');
    _logDebug('📊 PDOL Data: $pdolData');
    _logDebug('📏 Data Length: $dataLength bytes');
    _logDebug('🎯 Candidates: ${candidates.length}');

    for (int i = 0; i < candidates.length; i++) {
      final candidate = candidates[i] as Map<String, dynamic>;
      _logDebug(
          '  Candidate ${i + 1}: ${candidate['amount']} (${candidate['confidence']}%)');
    }

    setState(() {
      _lastDetectionAttempt = {
        'status': 'ANALYZING',
        'pdolData': pdolData,
        'dataLength': dataLength,
        'candidates': candidates,
        'timestamp': DateTime.now().toIso8601String(),
      };
    });
  }

  void _onDynamicAmountDetected(Map<String, dynamic> args) {
    final amount = args['amount'] as String;
    final currency = args['currency'] as String;
    final currencyName = args['currencyName'] as String;
    final transactionId = args['transactionId'] as String;
    final merchantName = args['merchantName'] as String;
    final detectionType = args['detectionType'] as String? ?? 'standard';

    final templateAmount = args['templateAmount'] as String? ?? amount;
    final templateAvailable = args['templateAvailable'] as bool? ?? false;

    // Log amount detection to Firebase
    if (_firebaseLoggingActive) {
      FirebaseLoggingService.updatePOSSessionMetadata({
        'amountDetected': true,
        'detectedAmount': amount,
        'detectedCurrency': currency,
        'detectedCurrencyName': currencyName,
        'detectionType': detectionType,
        'templateAmount': templateAmount,
        'templateAvailable': templateAvailable,
        'amountDetectionTime': DateTime.now().toIso8601String(),
        'autoTransactionId': transactionId,
      });
    }

    _logDebug('💰 ENHANCED AMOUNT DETECTION SUCCESS!');
    _logDebug('💰 Amount: $amount $currencyName');
    _logDebug('💰 Template Amount: $templateAmount');
    _logDebug('💰 Template Available: $templateAvailable');

    setState(() {
      _detectedAmount = amount;
      _detectedCurrency = currency;
      _autoTransactionId = transactionId;
      _waitingForAmount = false;
      _transactionMode = true;
      _transactionProgress = templateAvailable
          ? 'Amount detected: $amount $currencyName (Template Optimized)'
          : 'Amount detected: $amount $currencyName (Dynamic Conversion)';

      _lastDetectionAttempt = {
        'status': 'SUCCESS',
        'amount': amount,
        'currency': currency,
        'currencyName': currencyName,
        'detectionType': detectionType,
        'templateAmount': templateAmount,
        'templateAvailable': templateAvailable,
        'timestamp': DateTime.now().toIso8601String(),
      };
    });

    _showSnackBar(
        '💰 Amount detected: $amount $currencyName ${templateAvailable ? "(Optimized)" : ""}');
    _showEnhancedAmountDetectionDialog(
        amount, currencyName, detectionType, templateAvailable);
  }

  void _onSmartAmountDetected(Map<String, dynamic> args) {
    final amount = args['amount'] as String;
    final currency = args['currency'] as String;
    final currencyName = args['currencyName'] as String;
    final transactionId = args['transactionId'] as String;
    final merchantName = args['merchantName'] as String;
    final detectionType = args['detectionType'] as String? ?? 'smart_pos_aware';

    // NEW: Smart POS TTQ matching information
    final templateAmount = args['templateAmount'] as String? ?? amount;
    final templateAvailable = args['templateAvailable'] as bool? ?? false;
    final posTTQ = args['posTTQ'] as String?;
    final expectedTTQ = args['expectedTTQ'] as String?;
    final ttqMatches = args['ttqMatches'] as bool? ?? false;

    _logDebug('🎯 SMART POS-AWARE AMOUNT DETECTION SUCCESS!');
    _logDebug('💰 Amount: $amount $currencyName');
    _logDebug('💰 Template Amount: $templateAmount');
    _logDebug('💰 Template Available: $templateAvailable');
    _logDebug('🎯 POS TTQ: $posTTQ');
    _logDebug('🎯 Expected TTQ: $expectedTTQ');
    _logDebug('🎯 TTQ Matches: $ttqMatches');
    _logDebug('💰 Currency Code: $currency');
    _logDebug('💰 Detection Type: $detectionType');

    setState(() {
      _detectedAmount = amount;
      _detectedCurrency = currency;
      _autoTransactionId = transactionId;
      _waitingForAmount = false;
      _transactionMode = true;
      _transactionProgress = ttqMatches
          ? 'Amount detected: $amount $currencyName (Perfect POS Match)'
          : templateAvailable
              ? 'Amount detected: $amount $currencyName (Template Optimized)'
              : 'Amount detected: $amount $currencyName (Dynamic Conversion)';

      _lastDetectionAttempt = {
        'status': 'SUCCESS',
        'amount': amount,
        'currency': currency,
        'currencyName': currencyName,
        'detectionType': detectionType,
        'templateAmount': templateAmount,
        'templateAvailable': templateAvailable,
        'posTTQ': posTTQ,
        'expectedTTQ': expectedTTQ,
        'ttqMatches': ttqMatches,
        'timestamp': DateTime.now().toIso8601String(),
      };
    });

    final statusMessage = ttqMatches
        ? 'Perfect POS match'
        : templateAvailable
            ? 'Template optimized'
            : 'Dynamic conversion';

    _showSnackBar('🎯 Amount detected: $amount $currencyName ($statusMessage)');
    _showSmartAmountDetectionDialog(amount, currencyName, detectionType,
        templateAvailable, ttqMatches, posTTQ, expectedTTQ);
  }

  void _showSmartAmountDetectionDialog(
      String amount,
      String currencyName,
      String detectionType,
      bool templateOptimized,
      bool ttqMatches,
      String? posTTQ,
      String? expectedTTQ) {
    Color primaryColor;
    IconData primaryIcon;
    String statusTitle;

    if (ttqMatches) {
      primaryColor = Colors.green;
      primaryIcon = Icons.check_circle;
      statusTitle = 'Perfect POS Match!';
    } else if (templateOptimized) {
      primaryColor = Colors.blue;
      primaryIcon = Icons.speed;
      statusTitle = 'Template Optimized';
    } else {
      primaryColor = Colors.orange;
      primaryIcon = Icons.auto_awesome;
      statusTitle = 'Dynamic Conversion';
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(primaryIcon, color: primaryColor),
            const SizedBox(width: 8),
            Text(statusTitle),
          ],
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [primaryColor.withOpacity(0.7), primaryColor],
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                children: [
                  Icon(primaryIcon, color: Colors.white, size: 32),
                  const SizedBox(height: 8),
                  Text(
                    amount,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    currencyName,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      ttqMatches
                          ? 'PERFECT POS MATCH'
                          : templateOptimized
                              ? 'TEMPLATE OPTIMIZED'
                              : 'DYNAMIC CONVERSION',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildDetectionDetailRow(
                'Detected Amount', '$amount $currencyName'),
            _buildDetectionDetailRow('Currency', currencyName),
            _buildDetectionDetailRow(
                'Detection Method', detectionType.toUpperCase()),

            // Smart TTQ information
            if (posTTQ != null) ...[
              _buildDetectionDetailRow('POS TTQ', posTTQ),
              if (expectedTTQ != null)
                _buildDetectionDetailRow('Expected TTQ', expectedTTQ),
              _buildDetectionDetailRow('TTQ Match', ttqMatches ? 'YES' : 'NO'),
            ],

            _buildDetectionDetailRow(
                'Optimization',
                ttqMatches
                    ? 'Perfect POS Match'
                    : templateOptimized
                        ? 'Template Optimized'
                        : 'Dynamic Conversion'),
            _buildDetectionDetailRow(
                'Transaction ID', _autoTransactionId ?? 'N/A'),
            _buildDetectionDetailRow(
                'Status', _detectedAmount != null ? 'SUCCESS' : 'PENDING'),

            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: primaryColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: primaryColor.withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  Icon(primaryIcon, color: primaryColor, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      ttqMatches
                          ? 'This amount perfectly matches your POS terminal\'s security requirements for maximum compatibility and success rate.'
                          : templateOptimized
                              ? 'This amount uses pre-optimized templates for maximum POS compatibility and fastest response times.'
                              : 'Transaction will proceed with dynamically converted amount data optimized for your POS terminal.',
                      style: TextStyle(fontSize: 12, color: primaryColor),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Continue Transaction'),
          ),
        ],
      ),
    );
  }

  void _showEnhancedAmountDetectionDialog(String amount, String currencyName,
      String detectionType, bool templateOptimized) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(templateOptimized ? Icons.speed : Icons.auto_awesome,
                color: templateOptimized ? Colors.blue : Colors.green),
            const SizedBox(width: 8),
            Text(templateOptimized
                ? 'Amount Detected (Optimized)'
                : 'Amount Detected!'),
          ],
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: templateOptimized
                      ? [Colors.blue[400]!, Colors.blue[600]!]
                      : [Colors.green[400]!, Colors.green[600]!],
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                children: [
                  Icon(templateOptimized ? Icons.flash_on : Icons.payments,
                      color: Colors.white, size: 32),
                  const SizedBox(height: 8),
                  Text(
                    amount,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    currencyName,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 16,
                    ),
                  ),
                  if (templateOptimized) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text(
                        'TEMPLATE OPTIMIZED',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildDetectionDetailRow(
                'Detected Amount', '$amount $currencyName'),
            _buildDetectionDetailRow('Currency', currencyName),
            _buildDetectionDetailRow(
                'Detection Method', detectionType.toUpperCase()),
            _buildDetectionDetailRow(
                'Optimization',
                templateOptimized
                    ? 'Template Optimized'
                    : 'Dynamic Conversion'),
            _buildDetectionDetailRow(
                'Transaction ID', _autoTransactionId ?? 'N/A'),
            _buildDetectionDetailRow(
                'Status', _detectedAmount != null ? 'SUCCESS' : 'PENDING'),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: templateOptimized ? Colors.blue[50] : Colors.green[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                    color: templateOptimized
                        ? Colors.blue[200]!
                        : Colors.green[200]!),
              ),
              child: Row(
                children: [
                  Icon(templateOptimized ? Icons.speed : Icons.info,
                      color: templateOptimized ? Colors.blue : Colors.green,
                      size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      templateOptimized
                          ? 'This amount uses pre-optimized templates for maximum POS compatibility and fastest response times.'
                          : 'Transaction will proceed with dynamically converted amount data for this specific value.',
                      style: TextStyle(
                          fontSize: 12,
                          color:
                              templateOptimized ? Colors.blue : Colors.green),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Continue Transaction'),
          ),
        ],
      ),
    );
  }

  void _onDynamicModeEnabled(Map<String, dynamic> args) {
    print('🔄 Dynamic amount detection enabled');

    setState(() {
      _waitingForAmount = true;
      _transactionProgress = 'Waiting for POS to initiate transaction...';
    });

    _showSnackBar('🔄 Dynamic mode enabled - Present card to POS');
  }

  void _onTransactionStarted(Map<String, dynamic> args) {
    print('🦊 Real POS Transaction Started');
    print('🦊 ID: ${args['transactionId']}');
    print('🦊 Amount: ${args['amount']}');
    print('🦊 Merchant: ${args['merchant']}');

    // Update Firebase session with transaction info
    if (_firebaseLoggingActive) {
      FirebaseLoggingService.updatePOSSessionMetadata({
        'transactionStarted': true,
        'transactionId': args['transactionId'],
        'transactionAmount': args['amount'],
        'merchantName': args['merchant'],
        'transactionStartTime': DateTime.now().toIso8601String(),
      });
    }

    setState(() {
      _transactionProgress =
          'Transaction started - Waiting for POS commands...';
      _progressPercentage = 0;
      _waitingForPOS = false;
    });

    _showSnackBar('🦊 Real POS transaction started!');
  }

  void _onTransactionProgress(Map<String, dynamic> args) {
    final completedStep = args['completedStep'] as String;
    final remainingSteps = List<String>.from(args['remainingSteps'] ?? []);
    final progress = args['progress'] as int;

    print('🏦 Transaction Progress: $completedStep completed');
    print('🏦 Remaining: ${remainingSteps.join(', ')}');

    setState(() {
      _transactionProgress = 'Processing: $completedStep completed';
      _progressPercentage = progress;
      _remainingSteps = remainingSteps;
    });

    // Special handling for VISA critical command
    if (completedStep == 'READ_RECORD' && _storedCardType == 'VISA') {
      _showSnackBar('🎯 VISA critical command processed!');
    }
  }

  void _onTransactionCompleted(Map<String, dynamic> args) {
    final status = args['status'] as String;
    final duration = args['duration'] as int;
    final commandCount = args['commandCount'] as int;
    final reason = args['reason'] as String? ?? '';

    print('🦊 Real POS Transaction Completed');
    print('🦊 Status: $status');
    print('🦊 Duration: ${duration}ms');
    print('🦊 Commands: $commandCount');

    // Update Firebase session with completion info
    if (_firebaseLoggingActive) {
      FirebaseLoggingService.updatePOSSessionMetadata({
        'transactionCompleted': true,
        'transactionStatus': status,
        'transactionDuration': duration,
        'transactionCommandCount': commandCount,
        'transactionReason': reason,
        'transactionEndTime': DateTime.now().toIso8601String(),
      });
    }

    setState(() {
      _transactionMode = false;
      _waitingForPOS = false;
      _transactionProgress = status == 'COMPLETED'
          ? '✅ Transaction completed successfully!'
          : '⚠️ Transaction interrupted';
      _progressPercentage = status == 'COMPLETED' ? 100 : 0;
    });

    _showTransactionCompletionDialog(status, duration, commandCount, reason);
  }

  void _showTransactionCompletionDialog(
      String status, int duration, int commandCount, String reason) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(
              status == 'COMPLETED' ? Icons.check_circle : Icons.warning,
              color: status == 'COMPLETED' ? Colors.green : Colors.orange,
            ),
            const SizedBox(width: 8),
            Text(status == 'COMPLETED'
                ? 'Transaction Completed'
                : 'Transaction Status'),
          ],
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildTransactionDetailRow('Status', status),
            _buildTransactionDetailRow('Duration', '${duration}ms'),
            _buildTransactionDetailRow(
                'Commands Processed', commandCount.toString()),
            _buildTransactionDetailRow(
                'Card Type', _storedCardType ?? 'Unknown'),
            if (reason.isNotEmpty)
              _buildTransactionDetailRow('Details', reason),
            if (status == 'COMPLETED') ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green[50],
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.green[200]!),
                ),
                child: Column(
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.verified, color: Colors.green, size: 20),
                        SizedBox(width: 8),
                        Text(
                          'EMV Card Validation Successful',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, color: Colors.green),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Your virtual EMV card successfully completed the full transaction flow with the real POS device.',
                      style: TextStyle(fontSize: 12),
                    ),
                    if (_storedCardType == 'VISA') ...[
                      const SizedBox(height: 8),
                      const Text(
                        '🎯 VISA critical command (00B2030C00) was processed successfully!',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.blue),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _onHCEDeactivationBlocked(Map<String, dynamic> args) {
    print('🔒 HCE Deactivation COMPLETELY BLOCKED');
    print('🔒 Reason: ${args['reasonText']}');
    print('🔒 Card Type: ${args['cardType']}');
    print('🔒 Prevention Active: ${args['preventDeactivation']}');

    setState(() {
      _deactivationPrevented = true;
      _currentSequence = _isRupayCard
          ? 'RuPay Protection Active - HCE cannot deactivate, waiting for next command...'
          : 'Deactivation blocked - Waiting for next command...';
    });
  }

  void _onHCEDeactivationPrevented(Map<String, dynamic> args) {
    print('🔄 HCE Deactivation Prevented - Transaction in progress');
    print('🔄 Reason: ${args['reasonText']}');

    setState(() {
      _currentSequence = 'Transaction active - Waiting for next POS command...';
    });
  }

  void _handlePOSCommandUltraFast(String commandHex) {
    final startTime = DateTime.now();
    final normalizedCommand = _normalizeHexFixed(commandHex);

    _posCommandSequence++;

    // SPEED ENHANCEMENT: Pre-validate command before processing
    if (normalizedCommand.isEmpty || normalizedCommand.length < 8) {
      _sendResponseUltraFastWithLogging('6E00', normalizedCommand,
          'Invalid command format', startTime, false);
      _sendResponseUltraFast('6E00');
      // NEW: Log error
      if (_isLoggingActive) {
        POSLoggerService.addLogEntry(
          commandHex: commandHex,
          responseHex: '6E00',
          commandDescription: '❌ Invalid Command - Too Short',
          isMatched: false,
          errorMessage: 'Command too short or empty',
          processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
        );
        debugPrint('📝 Logged invalid command');
      }
      return;
    }

    // CRITICAL VISA COMMAND - HIGHEST PRIORITY (your proven logic - unchanged)
    if (normalizedCommand == '00B2030C00') {
      debugPrint('🎯 CRITICAL VISA COMMAND: 00B2030C00');
      final response = _responseCache['00B2030C00'];
      if (response != null) {
        final processingTime = DateTime.now().difference(startTime);
        debugPrint(
            '🎯 \$50 OPTIMIZED RESPONSE: ${response.length ~/ 2} bytes (${processingTime.inMilliseconds}ms)');
        _sendResponseUltraFastWithLogging(response, normalizedCommand,
            '🎯 VISA Required Command (00B2030C00)', startTime, true);

        _sendResponseUltraFast(response);

        // NEW: Log success
        if (_isLoggingActive) {
          POSLoggerService.addLogEntry(
            commandHex: commandHex,
            responseHex: response,
            commandDescription: '🎯 CRITICAL VISA COMMAND (00B2030C00)',
            isMatched: true,
            processingTimeMs: processingTime.inMilliseconds,
          );
          debugPrint('📝 Logged critical VISA command');
        }
        return;
      }
    }

    // Handle GPO commands with amount detection logging
    if (normalizedCommand.startsWith('80A8')) {
      _lastGPOCommand = normalizedCommand;
      _logDebug(
          '🔍 GPO Command received: ${normalizedCommand.substring(0, 20)}...');
      _logDebug('🔍 GPO Length: ${normalizedCommand.length} chars');
      _logDebug('🔍 Dynamic Mode: ${_dynamicMode ? "ENABLED" : "DISABLED"}');
    }

    if (normalizedCommand.isEmpty) {
      _sendResponseUltraFastWithLogging(
          '6E00', normalizedCommand, 'Empty command', startTime, false);

      return;
    }

    print(
        '⚡ POS Command: $normalizedCommand (${_isMasterCard ? 'MASTERCARD' : _isRupayCard ? 'RUPAY' : 'VISA'})');

    // MasterCard GENERATE AC detection and logging
    if (_isMasterCard && normalizedCommand.startsWith('80AE')) {
      print(
          '🔍 MasterCard GENERATE AC detected: ${normalizedCommand.substring(0, 16)}...');
      print('🔍 Command length: ${normalizedCommand.length ~/ 2} bytes');
      print('🔍 Pattern: ${normalizedCommand.substring(0, 8)}');
    }

    // Check cache first (SPEED OPTIMIZATION)
    final cachedResponse = _responseCache[normalizedCommand];
    if (cachedResponse != null) {
      final processingTime = DateTime.now().difference(startTime);

      if (normalizedCommand.startsWith('80A8')) {
        debugPrint(
            '💰 \$50 GPO Response: ${cachedResponse.length ~/ 2} bytes (${processingTime.inMilliseconds}ms)');
      }

      _sendResponseUltraFastWithLogging(cachedResponse, normalizedCommand,
          '✅ Cached Response', startTime, true);
      if (_isLoggingActive) {
        POSLoggerService.addLogEntry(
          commandHex: commandHex,
          responseHex: cachedResponse,
          commandDescription: '🔥 GPO Command → Processing Options',
          isMatched: true,
          processingTimeMs: processingTime.inMilliseconds,
        );
        debugPrint('📝 Logged GPO command');
      }
      return;
    }

    // Enhanced VISA response with amount detection
    if (_storedCardType == 'VISA' && _detectedAmount != null) {
      final extendedResponse =
          _getVisaExtendedResponse(normalizedCommand, _detectedAmount!);
      if (extendedResponse != null) {
        _sendResponseUltraFastWithLogging(extendedResponse, normalizedCommand,
            '🎯 VISA Extended Response', startTime, true);
        return;
      }
    }

    // Optimized VISA command handling
    if (_storedCardType == 'VISA') {
      final response =
          _handleVisaCommandOptimized(normalizedCommand, startTime);
      if (response != null) {
        _sendResponseUltraFastWithLogging(response, normalizedCommand,
            '🎯 VISA Optimized Response', startTime, true);
        return;
      }
    }

    // MasterCard GENERATE AC pattern handling
    if (_isMasterCard && normalizedCommand.startsWith('80AE')) {
      final generateACResponse = _handleGenerateACPattern(normalizedCommand);
      if (generateACResponse != null) {
        _sendResponseUltraFastWithLogging(generateACResponse, normalizedCommand,
            '✅ MasterCard GENERATE AC (Pattern Match)', startTime, true);
        if (_isLoggingActive) {
          POSLoggerService.addLogEntry(
            commandHex: commandHex,
            responseHex: generateACResponse,
            commandDescription: '✅ MasterCard GENERATE AC → Cryptogram',
            isMatched: true,
            processingTimeMs: DateTime.now().timeZoneOffset.inMilliseconds,
          );
          debugPrint('📝 Logged GENERATE AC command');
        }
        return;
      }
    }

    // Handle AID commands with filtering
    if (isAIDCommand(normalizedCommand)) {
      final result = handleAIDCommand(normalizedCommand, startTime);
      final resultHex = bytesToHex(result);
      final isAccepted = resultHex != '6A82';
      _sendResponseUltraFastWithLogging(
          resultHex,
          normalizedCommand,
          isAccepted ? '✅ AID ACCEPTED' : '❌ AID REJECTED',
          startTime,
          isAccepted);
      if (_isLoggingActive) {
        final isSuccess = resultHex.endsWith('9000');
        POSLoggerService.addLogEntry(
          commandHex: commandHex,
          responseHex: resultHex,
          commandDescription: isSuccess
              ? '✅ AID Selection → Application Selected'
              : '❌ AID Selection → Rejected',
          isMatched: isSuccess,
          processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
        );
        debugPrint('📝 Logged AID command');
      }
      return;
    }

    // Enhanced GPO handling
    if (isGPOCommand(normalizedCommand)) {
      final result = handleGPOCommand(normalizedCommand, startTime);
      final resultHex = bytesToHex(result);
      _sendResponseUltraFastWithLogging(resultHex, normalizedCommand,
          '🔄 GPO Response', startTime, resultHex != '6A82');
      return;
    }

    // READ_RECORD pattern matching
    if (normalizedCommand.startsWith('00B2')) {
      final readRecordResponse = findReadRecordResponse(normalizedCommand);
      if (readRecordResponse != null) {
        final processingTime = DateTime.now().difference(startTime);

        if (normalizedCommand == '00B2030C00') {
          debugPrint(
              '🎯 VISA Required Command: Pattern match (${processingTime.inMilliseconds}ms)');
        }

        _sendResponseUltraFastWithLogging(readRecordResponse, normalizedCommand,
            '✅ READ RECORD Response', startTime, true);
        if (_isLoggingActive) {
          POSLoggerService.addLogEntry(
            commandHex: commandHex,
            responseHex: readRecordResponse,
            commandDescription: '✅ READ RECORD → Application Data',
            isMatched: true,
            processingTimeMs: processingTime.inMilliseconds,
          );
          debugPrint('📝 Logged READ RECORD command');
        }
        return;
      }
    }

    // Default response for unknown commands
    print('❓ Unknown: $normalizedCommand');
    _sendResponseUltraFastWithLogging('6A82', normalizedCommand,
        '❓ Unknown Command ➜ Application Not Found', startTime, false);
    _sendResponseUltraFast('6A82');

    // NEW: Log unknown command
    if (_isLoggingActive) {
      POSLoggerService.addLogEntry(
        commandHex: commandHex,
        responseHex: cachedResponse,
        commandDescription: '✅ PPSE → Payment Systems Available',
        isMatched: true,
        processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
      );
      debugPrint('📝 Logged PPSE command');
    }
  }

  // ADD: Enhanced response sending with Firebase logging
  void _sendResponseUltraFastWithLogging(String responseHex, String commandHex,
      String description, DateTime startTime, bool isMatched) {
    final processingTime = DateTime.now().difference(startTime);

    // Send response immediately for speed
    _channel.invokeMethod('sendResponse', {'response': responseHex});
    debugPrint('⚡ ULTRA-FAST Response sent: $responseHex');

    // Log to Firebase asynchronously (non-blocking)
    if (_firebaseLoggingActive && _currentPOSSessionId != null) {
      _logPOSCommandToFirebase(commandHex, responseHex, description, startTime,
          processingTime, isMatched);
    }

    // Update UI asynchronously
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateUIAsync(
          commandHex, responseHex, description, isMatched, startTime);
    });
  }

  // ADD: Async Firebase logging method
  Future<void> _logPOSCommandToFirebase(
      String commandHex,
      String responseHex,
      String description,
      DateTime startTime,
      Duration processingTime,
      bool isMatched) async {
    try {
      final commandType = _determineCommandType(commandHex);

      await FirebaseLoggingService.logPOSCommand(
        receivedCommand: commandHex,
        sentResponse: responseHex,
        timestamp: startTime,
        processingTime: processingTime,
        isMatched: isMatched,
        commandDescription: description,
        errorMessage: !isMatched ? 'Command not matched in cache' : null,
        metadata: {
          'commandSequence': _posCommandSequence,
          'commandType': commandType,
          'sessionId': _currentPOSSessionId,
          'cardType': _storedCardType,
          'responseLength': responseHex.length ~/ 2,
          'commandLength': commandHex.length ~/ 2,
          'transactionMode': _transactionMode,
          'dynamicMode': _dynamicMode,
          'detectedAmount': _detectedAmount,
          'processingTimeMs': processingTime.inMilliseconds,
        },
      );
    } catch (e) {
      debugPrint('❌ Error logging POS command to Firebase: $e');
    }
  }

  // ADD: Enhanced command type determination
  String _determineCommandType(String hexCommand) {
    final normalized = hexCommand.toUpperCase();

    if (normalized.startsWith('00A404') &&
        normalized.contains('325041592E5359532E4444463031')) {
      return 'PPSE';
    } else if (normalized.startsWith('00A40400')) {
      return 'AID';
    } else if (normalized.startsWith('80A8')) {
      return 'GPO';
    } else if (normalized.startsWith('00B2')) {
      // Enhanced READ RECORD classification
      if (normalized == '00B2030C00') {
        return 'READ_RECORD_CRITICAL_VISA';
      } else if (normalized.endsWith('0C00')) {
        return 'READ_RECORD_SFI1';
      } else if (normalized.endsWith('1400')) {
        return 'READ_RECORD_SFI2';
      } else if (normalized.endsWith('1C00')) {
        return 'READ_RECORD_SFI3';
      } else if (normalized.endsWith('2400')) {
        return 'READ_RECORD_SFI4';
      } else {
        return 'READ_RECORD';
      }
    } else if (normalized.startsWith('80AE')) {
      return 'GENERATE_AC';
    } else {
      return 'UNKNOWN';
    }
  }

  Future<void> _storeAndNavigateWithCardType(
      Map<String, String> responses, String cardType) async {
    try {
      responses['CARD_TYPE'] = cardType;

      // Use focused $50 storage for VISA
      if (cardType == 'VISA') {
        await StorageService.storeVisa50Data(responses);
      } else {
        await StorageService.storeFixedEMVData(responses);
      }

      final cardDetails = StorageService.extractCardDetails(responses);
      await EMVTransactionService.createVirtualCard(
          responses, cardType, cardDetails);

      debugPrint('$cardType \$50 focused data stored successfully!');

      await Future.delayed(const Duration(seconds: 2));

      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      debugPrint('Error storing $cardType \$50 data: $e');
    }
  }

  String? _getVisaAmountSpecificResponse(
      String command, String detectedAmount) {
    try {
      final amountValue = double.parse(detectedAmount);

      // Use proven responses for $100+ (your working system)
      if (amountValue >= 100.0) {
        return _responseCache[command];
      }

      // For lower amounts, try extended response
      final baseResponse = _responseCache[command];
      if (baseResponse != null && amountValue < 100.0) {
        return _extendResponseForLowerAmount(
            baseResponse, command, detectedAmount);
      }
    } catch (e) {
      debugPrint('Error in amount-specific response: $e');
    }

    return null;
  }

  String? _extendResponseForLowerAmount(
      String baseResponse, String command, String detectedAmount) {
    if (command.startsWith('00B2') && baseResponse.length == 178) {
      // 89 bytes
      // Extend to 146 bytes for lower amounts (matches your debug log analysis)
      final extendedData =
          'E31CBA8EDAA4330D50EB91158117D434096D4ECC5102710F0C03802DD1CC2ECE705E722F9B52FA69E63E1CAF6779CB620CB1000003010001';
      return baseResponse.substring(0, baseResponse.length - 4) +
          extendedData +
          '9000';
    }

    return baseResponse; // Keep original if no extension needed
  }

  void _clearInteractions() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Fast Response Log'),
        content: const Text('Clear all logged interactions?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await StorageService.clearPOSInteractions();
      setState(() {
        _interactions.clear();
        _totalCommands = 0;
        _matchedRequests = 0;
        _unhandledRequests = 0;
        _postAIDCommands = 0;
        _visaAIDSelected = false;
      });
      _showSnackBar('🗑️ Fast response log cleared');
    }
  }

  String? _handleVisaCommandOptimized(
      String normalizedCommand, DateTime startTime) {
    // OPTIMIZED: VISA-specific command handling for maximum speed

    // Priority 1: Required VISA command
    if (normalizedCommand == '00B2030C00') {
      final response = _responseCache[normalizedCommand];
      if (response != null) {
        final processingTime = DateTime.now().difference(startTime);
        debugPrint(
            '🎯 VISA Required Command: Direct lookup (${processingTime.inMilliseconds}ms)');

        WidgetsBinding.instance.addPostFrameCallback((_) {
          _updateUIAsync('', response, '🎯 VISA Required Command (00B2030C00)',
              true, startTime);
        });
        return response;
      }
    }

    // Priority 2: VISA SFI 1 commands (fast lookup)
    if (normalizedCommand.startsWith('00B2') &&
        normalizedCommand.endsWith('0C00')) {
      final response = _responseCache[normalizedCommand];
      if (response != null) {
        debugPrint(
            '🏦 VISA SFI1 command: ${normalizedCommand.substring(0, 8)}');
        return response;
      }
    }

    // Priority 3: VISA SFI 3 commands (fast lookup)
    if (normalizedCommand.startsWith('00B2') &&
        normalizedCommand.endsWith('1C00')) {
      final response = _responseCache[normalizedCommand];
      if (response != null) {
        debugPrint(
            '🏦 VISA SFI3 command: ${normalizedCommand.substring(0, 8)}');
        return response;
      }
    }

    return null; // Let normal processing handle it
  }

  String _getEnhancedCommandDescription(String normalizedCommand) {
    // Enhanced descriptions for VISA commands
    if (normalizedCommand == '00B2030C00') {
      return '🎯 VISA Required Command → SFI 1, Record 3';
    }

    // VISA SFI 1 commands
    if (normalizedCommand.startsWith('00B2') &&
        normalizedCommand.endsWith('0C00')) {
      final record = normalizedCommand.substring(4, 6);
      return '🏦 VISA SFI 1 → Record $record';
    }

    // VISA SFI 3 commands
    if (normalizedCommand.startsWith('00B2') &&
        normalizedCommand.endsWith('1C00')) {
      final record = normalizedCommand.substring(4, 6);
      return '🏦 VISA SFI 3 → Record $record';
    }

    // Fall back to existing description
    return _getCommandDescription(normalizedCommand);
  }

  void _debugGenerateACCache() {
    if (!_isMasterCard) return;

    print('=== GENERATE AC DEBUG INFO ===');
    print('Stored Responses with GENERATE AC:');
    _storedResponses.forEach((key, value) {
      if (key.contains('GENERATE_AC') || key.contains('AC_PATTERN')) {
        print('  $key -> ${value.substring(0, 20)}...');
      }
    });

    print('Response Cache with GENERATE AC patterns:');
    _responseCache.forEach((key, value) {
      if (key.startsWith('80AE')) {
        print('  $key -> ${value.substring(0, 20)}...');
      }
    });

    print('=== END DEBUG INFO ===');
  }

// ENHANCED: More robust compatible response generation
  String _generateCompatibleACResponse(String pattern) {
    print(
        '🔧 Generating compatible GENERATE AC response for pattern: $pattern');

    switch (pattern.toUpperCase()) {
      case '80AE9000': // AAC - Application Authentication Cryptogram (Decline)
        print(
            '📱 Generating AAC (Application Authentication Cryptogram) response');
        return '771E9F2701809F360200AA9F4B81F09F370411223344820225009000';

      case '80AE1000': // ARQC - Authorization Request Cryptogram (Online)
        print('📱 Generating ARQC (Authorization Request Cryptogram) response');
        return '771E9F2701809F360200109F4B81F09F370411223344820225009000';

      case '80AE5000': // TC - Transaction Certificate (Approved)
        print('📱 Generating TC (Transaction Certificate) response');
        return '771E9F2701809F360200509F4B81F09F370411223344820225009000';

      default: // Generic compatible response
        print('📱 Generating generic GENERATE AC response');
        return '771E9F2701809F360200019F4B81F09F370411223344820225009000';
    }
  }

// ENHANCED: Handle GENERATE AC with pattern matching
  String? _handleGenerateACPattern(String command) {
    print(
        '🔐 Processing GENERATE AC with pattern matching: ${command.substring(0, 16)}...');

    // Extract pattern (first 8 chars: 80AE + P1 + P2)
    final pattern =
        command.length >= 8 ? command.substring(0, 8) : command.substring(0, 4);
    print('🔍 GENERATE AC pattern: $pattern');

    // Try pattern-based lookup
    final patternResponse = _responseCache[pattern];
    if (patternResponse != null) {
      print('✅ Using pattern-based GENERATE AC response: $pattern');
      return patternResponse;
    }

    // Try generic 80AE lookup
    final genericResponse = _responseCache['80AE'];
    if (genericResponse != null) {
      print('✅ Using generic GENERATE AC response');
      return genericResponse;
    }

    // Try stored responses by key
    final generateACKeys = [
      'GENERATE_AC_PATTERN',
      'GENERATE_AC_ARQC',
      'GENERATE_AC_TC',
      'GENERATE_AC_FALLBACK'
    ];
    for (final key in generateACKeys) {
      if (_storedResponses.containsKey(key)) {
        print('✅ Using stored GENERATE AC response: $key');
        return _storedResponses[key];
      }
    }

    // Generate compatible response based on pattern
    print(
        '⚠️ Generating compatible GENERATE AC response for pattern: $pattern');
    return _generateCompatibleACResponse(pattern);
  }

  String _getCommandDescription(String normalizedCommand) {
    if (_isPPSECommand(normalizedCommand)) {
      return '✅ PPSE → Payment Systems Available';
    } else if (_isCardSpecificAIDCommand(normalizedCommand)) {
      return _isMasterCard
          ? '✅ MasterCard AID → Application Selected'
          : _isRupayCard
              ? '✅ RuPay AID → Application Selected'
              : '✅ Visa AID → Application Selected';
    } else if (normalizedCommand.startsWith('80A8')) {
      return _isMasterCard
          ? '✅ MasterCard GPO → Processing Options'
          : _isRupayCard
              ? '✅ RuPay GPO → Processing Options'
              : '✅ Visa GPO → Processing Options';
    } else if (normalizedCommand.startsWith('80AE')) {
      return '✅ MasterCard GENERATE AC → Cryptogram';
    } else if (normalizedCommand.startsWith('00B2')) {
      return '✅ READ RECORD Response';
    }
    return '✅ Cached Response';
  }

  bool isAIDCommand(String normalizedCommand) {
    return normalizedCommand.startsWith('00A40400') &&
        !normalizedCommand.contains('325041592E5359532E444446303100');
  }

  bool isGPOCommand(String normalizedCommand) {
    return normalizedCommand.startsWith('80A8');
  }

  List<int> handleAIDCommand(String normalizedCommand, DateTime startTime) {
    if (_isCardSpecificAIDCommand(normalizedCommand)) {
      print('✅ AID ACCEPTED');
      final cachedResponse = _responseCache.values.firstWhere(
        (response) => response.endsWith('9000'),
        orElse: () => '6A82',
      );
      return hexToBytes(cachedResponse);
    } else {
      print('❌ AID REJECTED');
      return hexToBytes('6A82');
    }
  }

  List<int> handleGPOCommand(String normalizedCommand, DateTime startTime) {
    print('🔄 GPO: $normalizedCommand');

    if (normalizedCommand == '80A80000028300' ||
        normalizedCommand == '80A800000283000') {
      print('🔄 GPO FALLBACK detected');
    }

    final cachedGpoResponse = _responseCache['80A8'] ?? _storedResponses['GPO'];

    if (cachedGpoResponse != null) {
      return hexToBytes(cachedGpoResponse);
    }

    return hexToBytes('6A82');
  }

  String? findReadRecordResponse(String hexCommand) {
    // Direct cache lookup first
    final cached = _responseCache[hexCommand];
    if (cached != null) return cached;

    // Pattern variations for compatibility
    final patternVariations = [
      hexCommand,
      hexCommand.substring(0, 8) + '00',
      hexCommand.substring(0, 10),
    ];

    for (final pattern in patternVariations) {
      final response = _responseCache[pattern];
      if (response != null) return response;
    }

    return null;
  }

  List<int> hexToBytes(String hex) {
    final result = <int>[];
    for (int i = 0; i < hex.length; i += 2) {
      result.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return result;
  }

  String bytesToHex(List<int> bytes) {
    return bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  bool _isCardSpecificAIDCommand(String normalizedCommand) {
    if (_isRupayCard) {
      // RuPay AID patterns (unchanged)
      return normalizedCommand.startsWith('00A40400') &&
          normalizedCommand.contains('A000000524');
    } else if (_isMasterCard) {
      // MasterCard AID patterns - FIXED
      return normalizedCommand.startsWith('00A40400') &&
          normalizedCommand.contains('A000000004');
    } else {
      // Visa AID pattern (unchanged)
      return normalizedCommand.startsWith('00A40400') &&
          normalizedCommand.contains('A00000000310');
    }
  }

  void _sendResponseUltraFast(String responseHex) {
    // Direct channel call with no error handling to minimize latency
    _channel.invokeMethod('sendResponse', {'response': responseHex});
    debugPrint('⚡ ULTRA-FAST Response sent: $responseHex');
  }

  // FIXED: Proper hex normalization
  String _normalizeHexFixed(String hex) {
    if (hex.isEmpty) return '';

    // Remove all non-hex characters and convert to uppercase
    final cleaned = hex.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();

    debugPrint('🔧 Hex normalization: "$hex" -> "$cleaned"');

    return cleaned;
  }

  void _updateUIAsync(String commandHex, String responseHex, String description,
      bool isMatched, DateTime startTime) async {
    final interaction = POSInteraction(
      receivedCommand: commandHex,
      sentResponse: responseHex,
      commandDescription: description,
      timestamp: startTime,
      isMatched: isMatched,
    );

    setState(() {
      _interactions.insert(0, interaction);
      _totalCommands++;
      if (isMatched) {
        _matchedRequests++;
      } else {
        _unhandledRequests++;
      }
      _currentSequence = description;
    });

    // Store interaction asynchronously
    StorageService.storePOSInteraction(interaction);

    if (_isLoggingActive) {
      final processingTime =
          DateTime.now().difference(startTime).inMilliseconds;
      POSLoggerService.addLogEntry(
        commandHex: commandHex,
        responseHex: responseHex,
        commandDescription: description,
        isMatched: isMatched,
        processingTimeMs: processingTime,
      );
    }
  }

  // Fast command detection methods
  bool _isPPSECommand(String normalizedCommand) {
    return normalizedCommand.startsWith('00A404') &&
        normalizedCommand.contains('325041592E5359532E4444463031');
  }

  void _onHCEDeactivated(Map<String, dynamic> args) {
    print('❌ HCE Deactivated');
    print('❌ Card Type: ${args['cardType']}');

    if (_isLoggingActive) {
      POSLoggerService.endLoggingSession(reason: 'HCE Deactivated')
          .then((logFilePath) {
        if (logFilePath != null) {
          final fileName = logFilePath.split('/').last;
          _showSnackBar('📁 Log saved: $fileName');
          debugPrint('📁 Full log path: $logFilePath');
        }
      }).catchError((e) {
        debugPrint('❌ Error saving log on deactivation: $e');
      });

      setState(() {
        _isLoggingActive = false;
        _currentLogSessionId = null;
      });
    }

    // End Firebase session on deactivation
    if (_firebaseLoggingActive && _currentPOSSessionId != null) {
      FirebaseLoggingService.endPOSInteractionSession(
        cardType: _storedCardType ?? 'UNKNOWN',
        status: POSInteractionStatus.completed,
        metadata: {
          'deactivationReason': args['reasonText'] ?? 'HCE Deactivated',
          'totalInteractions': _interactions.length,
          'matchedRequests': _matchedRequests,
          'unhandledRequests': _unhandledRequests,
          'sessionDuration': _posSessionStartTime != null
              ? DateTime.now().difference(_posSessionStartTime!).inMilliseconds
              : 0,
          'deactivatedBy': 'system',
        },
      );
      _firebaseLoggingActive = false;
    }

    setState(() {
      _isHCEActive = false;
      _visaAIDSelected = false;
      _deactivationPrevented = false;
      _currentSequence = 'HCE deactivated - Transaction complete';
    });

    _showSnackBar('HCE deactivated - Session logged to Firebase');
  }

  void _debugPrintStoredResponses() {
    debugPrint('=== DEBUG: STORED RESPONSES ===');
    debugPrint('_storedResponses length: ${_storedResponses.length}');
    debugPrint('Card Type: $_storedCardType');

    // VISA-specific debug info
    if (_storedCardType == 'VISA') {
      debugPrint('=== VISA ENHANCED DEBUG ===');
      debugPrint(
          'Required Command (00B2030C00): ${_storedResponses.containsKey('READ_RECORD_3_SFI1') ? 'AVAILABLE' : 'MISSING'}');

      final visaCommands = _storedResponses.keys
          .where((k) =>
              k.contains('SFI1') || k.contains('SFI3') || k.contains('SFI7'))
          .toList();
      debugPrint('VISA-specific commands: ${visaCommands.length}');
      visaCommands.forEach((cmd) {
        final response = _storedResponses[cmd]!;
        debugPrint(
            '  $cmd: ${response.substring(0, math.min(20, response.length))}...');
      });
    }

    _storedResponses.forEach((key, value) {
      debugPrint(
          '$key: ${value.substring(0, math.min(50, value.length))}${value.length > 50 ? '...' : ''}');
    });

    debugPrint('=== DEBUG: RESPONSE CACHE ===');
    debugPrint('_responseCache length: ${_responseCache.length}');

    // Check if required VISA command is cached
    if (_responseCache.containsKey('00B2030C00')) {
      debugPrint('🎯 REQUIRED VISA COMMAND IN CACHE: 00B2030C00');
    }

    debugPrint('=== END DEBUG ===');
  }

  void _testMethodHandler() {
    debugPrint('🧪 Testing method handler...');

    // Simulate receiving a native log entry
    final testArgs = {
      'sessionId': _currentLogSessionId,
      'cardType': _storedCardType,
      'commandHex': '00A404000E325041592E5359532E444446303100',
      'responseHex': '6F2A840E325041592E5359532E4444463031A518BF0C15',
      'commandDescription': 'Test PPSE Command',
      'isMatched': true,
      'processingTimeMs': 5,
      'errorMessage': null,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    };

    try {
      _handleNativePOSLogEntry(testArgs);
      debugPrint('✅ Method handler test successful');
      _showSnackBar('Method handler test successful');
    } catch (e) {
      debugPrint('❌ Method handler test failed: $e');
      _showSnackBar('Method handler test failed: $e');
    }
  }

  Future<void> _startHCE() async {
    if (!_isHCESupported) {
      _showSnackBar('HCE not supported on this device');
      return;
    }

    if (_storedResponses.isEmpty) {
      _showSnackBar('❌ No EMV data found! Please read a card first.');
      return;
    }

    try {
      await _updateAndroidResponseCache();
      await Future.delayed(const Duration(milliseconds: 200));
      await _channel.invokeMethod('startHCE');

      // START: Firebase POS session logging
      final cardType = _storedCardType ?? 'UNKNOWN';
      POSLoggerService.startLoggingSession(cardType);
      setState(() {
        _isLoggingActive = true;
        _currentLogSessionId =
            POSLoggerService.getCurrentSessionInfo()?['sessionId'];
      });

      await _channel.invokeMethod('enableNativeLogging', {
        'sessionId': _currentLogSessionId,
        'cardType': cardType,
      });

      setState(() {
        _isHCEActive = true;
        _visaAIDSelected = false;
        _postAIDCommands = 0;
        _transactionStep = 0;
        _expectedNextCommand = 'PPSE';
        _deactivationPrevented = false;
        _currentSequence = _isMasterCard
            ? 'MasterCard Mode - Ready for POS interaction...'
            : _isRupayCard
                ? 'RuPay Mode - Ready for POS (deactivation protection will activate after PPSE)...'
                : 'Visa Mode - Ready for POS interaction...';
      });

      POSLoggerService.startLoggingSession(cardType);
      setState(() {
        _isLoggingActive = true;
        _currentLogSessionId =
            POSLoggerService.getCurrentSessionInfo()?['sessionId'];
      });

      print(
          '🟡 ${_isMasterCard ? 'MasterCard' : _isRupayCard ? 'RuPay' : 'Visa'} HCE started with Firebase logging');
      print('📊 POS Session ID: $_currentPOSSessionId');

      print(
          '🚀 ${_isMasterCard ? 'MasterCard' : _isRupayCard ? 'RuPay' : 'Visa'} HCE started');
      print('📝 POS Logging started: $_currentLogSessionId');

      // Log session metadata
      FirebaseLoggingService.updatePOSSessionMetadata({
        'cardType': _storedCardType,
        'responseCount': _storedResponses.length,
        'hceMode': _isMasterCard
            ? 'MasterCard'
            : _isRupayCard
                ? 'RuPay'
                : 'Visa',
        'sessionStarted': DateTime.now().toIso8601String(),
      });

      _showSnackBar(
        _isMasterCard
            ? '🟡 MasterCard HCE started with logging'
            : _isRupayCard
                ? '🟡 RuPay HCE started with logging'
                : '🟡 Visa HCE started with logging',
      );
    } on PlatformException catch (e) {
      _showSnackBar('Error starting HCE: ${e.message}');

      // Log error to Firebase
      if (_firebaseLoggingActive) {
        await FirebaseLoggingService.endPOSInteractionSession(
          cardType: _storedCardType ?? 'UNKNOWN',
          status: POSInteractionStatus.failed,
          errorMessage: 'HCE start failed: ${e.message}',
        );
        _firebaseLoggingActive = false;
      }
    }
  }

  // UPDATE: _stopHCE method - ADD Firebase session end
  Future<void> _stopHCE() async {
    if (_deactivationPrevented) {
      _showSnackBar('⚠️ Cannot stop HCE - Deactivation protection is active');
      return;
    }

    try {
      await _channel.invokeMethod('stopHCE');

      // NEW: Disable native logging
      await _channel.invokeMethod('disableNativeLogging');

      POSLoggerService.startLoggingSession('VISA');

      // Add some test log entries
      POSLoggerService.addLogEntry(
        commandHex: '00A404000E325041592E5359532E444446303100',
        responseHex: 'bad error',
        commandDescription: 'PPSE Command',
        isMatched: true,
        processingTimeMs: 5,
      );

      // END: Firebase POS session logging
      if (_isLoggingActive) {
        try {
          final logFilePath = await POSLoggerService.endLoggingSession(
              reason: 'User stopped HCE');
          if (logFilePath != null) {
            final fileName = logFilePath.split('/').last;
            _showSnackBar('📁 Log saved: $fileName');
            debugPrint('📁 Full log path: $logFilePath');
          } else {
            _showSnackBar('⚠️ No logs to save');
          }
        } catch (e) {
          debugPrint('❌ Error saving log file: $e');
          _showSnackBar('❌ Error saving log file');
        }

        setState(() {
          _isLoggingActive = false;
          _currentLogSessionId = null;
        });
      }

      if (_isLoggingActive) {
        try {
          final logFilePath = await POSLoggerService.endLoggingSession(
              reason: 'User stopped HCE');
          if (logFilePath != null) {
            final fileName = logFilePath.split('/').last;
            _showSnackBar('📁 Log saved: $fileName');
            debugPrint('📁 Full log path: $logFilePath');
          } else {
            _showSnackBar('⚠️ No logs to save');
          }
        } catch (e) {
          debugPrint('❌ Error saving log file: $e');
          _showSnackBar('❌ Error saving log file');
        }

        setState(() {
          _isLoggingActive = false;
          _currentLogSessionId = null;
        });
      }

      setState(() {
        _isHCEActive = false;
        _visaAIDSelected = false;
        _deactivationPrevented = false;
        _currentSequence = 'Stopped - Not listening for commands';
      });

      _showSnackBar('HCE stopped - Session logged to Firebase');
    } on PlatformException catch (e) {
      _showSnackBar('Error stopping HCE: ${e.message}');
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _buildSFICoverageText() {
    final sfiCounts = <int, int>{};

    // Count commands by SFI
    _responseCache.keys
        .where((key) => key.startsWith('00B2'))
        .forEach((command) {
      if (command.length >= 8) {
        try {
          final p2 = int.parse(command.substring(6, 8), radix: 16);
          final sfi = (p2 >> 3) & 0x1F;
          sfiCounts[sfi] = (sfiCounts[sfi] ?? 0) + 1;
        } catch (e) {
          // Ignore parsing errors
        }
      }
    });

    if (sfiCounts.isEmpty) return 'No READ RECORD commands cached';

    return sfiCounts.entries
        .map((entry) => 'SFI ${entry.key}: ${entry.value} records')
        .join(', ');
  }

  void _showEditCardDialog() {
    if (_virtualCard == null) return;

    final cardNumberController =
        TextEditingController(text: _virtualCard!.cardNumber);
    final expiryController =
        TextEditingController(text: _virtualCard!.expiryDate);
    final nameController =
        TextEditingController(text: _virtualCard!.cardHolderName);

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit Card Details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: cardNumberController,
              decoration: const InputDecoration(
                labelText: 'Card Number',
                hintText: '**** **** **** 1234',
              ),
              maxLength: 19,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: expiryController,
              decoration: const InputDecoration(
                labelText: 'Expiry Date',
                hintText: 'MM/YY',
              ),
              maxLength: 5,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                labelText: 'Card Holder Name',
                hintText: 'JOHN DOE',
              ),
              textCapitalization: TextCapitalization.characters,
              maxLength: 26,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              final updatedCard = _virtualCard!.copyWith(
                cardNumber: cardNumberController.text.trim(),
                expiryDate: expiryController.text.trim(),
                cardHolderName: nameController.text.trim().toUpperCase(),
              );

              StorageService.storeVirtualCardDisplay(updatedCard);
              setState(() {
                _virtualCard = updatedCard;
              });

              Navigator.pop(context);
              _showSnackBar('Card details updated successfully');
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('POS Mode - Fixed Fast Response'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          if (_isHCEActive)
            Container(
              margin: const EdgeInsets.only(right: 16),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.green[600],
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.flash_on, size: 12, color: Colors.white),
                  const SizedBox(width: 4),
                  Text(
                    _visaAIDSelected ? 'FAST MODE' : 'LISTENING',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      body: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildStatusCard(),
            const SizedBox(height: 16),
            _buildVirtualCard(),
            const SizedBox(height: 16),
            _buildDebugButtons()
            // const SizedBox(height: 16),
            // _buildDebugSection(), // Add this line
            // const SizedBox(height: 16),
            // _buildCacheStatusCard(),
            // const SizedBox(height: 16),
            // _buildStatisticsCard(),
            //
            // const SizedBox(height: 16),
            // _buildEnhancedDynamicPOSMode(),
            // const SizedBox(height: 16),
            // _buildAmountDetectionHistory(),
            // const SizedBox(height: 16),
            // _buildControlButtons(),
            // const SizedBox(height: 16),
            // _buildInteractionsList(),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // HCE Support Status
            Row(
              children: [
                Icon(
                  _isHCESupported ? Icons.check_circle : Icons.error,
                  color: _isHCESupported ? Colors.green : Colors.red,
                ),
                const SizedBox(width: 8),
                Text(
                  'HCE Support: ${_isHCESupported ? 'Available' : 'Not Available'}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),

            // POS Mode Status with Connection Stability
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  _isHCEActive ? Icons.wifi_protected_setup : Icons.flash_off,
                  color: _isHCEActive
                      ? (_deactivationPrevented ? Colors.orange : Colors.blue)
                      : Colors.grey,
                ),
                const SizedBox(width: 8),
                Text(
                  'POS Mode: ${_isHCEActive ? (_deactivationPrevented ? 'Protected Active' : 'Active with Stability') : 'Inactive'}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),

            if (_isLoggingActive) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.description, color: Colors.green),
                  const SizedBox(width: 8),
                  Text(
                    'Logging: Active',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.green[100],
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Session: ${_currentLogSessionId?.substring(4, 14) ?? 'Unknown'}',
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.green[800],
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ],

            // Card Type and Protection Status
            if (_storedCardType != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.shield,
                    color: _isMasterCard
                        ? Colors.red
                        : _isRupayCard
                            ? Colors.orange
                            : Colors.blue,
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: _isMasterCard
                          ? Colors.red[100]
                          : _isRupayCard
                              ? Colors.orange[100]
                              : Colors.blue[100],
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '🛡️ $_storedCardType Card (Connection Protected)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: _isMasterCard
                            ? Colors.red[800]
                            : _isRupayCard
                                ? Colors.orange[800]
                                : Colors.blue[800],
                      ),
                    ),
                  ),
                ],
              ),
            ],

            // Current Status with Connection Info
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _isHCEActive
                    ? (_deactivationPrevented
                        ? Colors.orange[50]
                        : Colors.blue[50])
                    : Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _isHCEActive
                      ? (_deactivationPrevented
                          ? Colors.orange[200]!
                          : Colors.blue[200]!)
                      : Colors.grey[300]!,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _deactivationPrevented
                        ? '🔒 Protected Status:'
                        : '🛡️ Current Status:',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _currentSequence,
                    style: const TextStyle(fontSize: 13),
                  ),
                  if (_isHCEActive) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.green[100],
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.wifi_protected_setup,
                              size: 14, color: Colors.green),
                          SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              'Connection Stability: ACTIVE - Prevents early disconnection',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.green,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_isHCEActive) ...[
              const SizedBox(height: 16),
              const LinearProgressIndicator(
                backgroundColor: Colors.blue,
                valueColor: AlwaysStoppedAnimation<Color>(Colors.green),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCacheStatusCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '🗂️ Response Cache Status:',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _responseCache.isNotEmpty
                    ? Colors.green[50]
                    : Colors.orange[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _responseCache.isNotEmpty
                      ? Colors.green[200]!
                      : Colors.orange[200]!,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _responseCache.isNotEmpty
                            ? Icons.check_circle
                            : Icons.warning,
                        color: _responseCache.isNotEmpty
                            ? Colors.green
                            : Colors.orange,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${_responseCache.length} cached responses available',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: _responseCache.isNotEmpty
                              ? Colors.green[800]
                              : Colors.orange[800],
                        ),
                      ),
                    ],
                  ),

                  // POS requested commands status
                  const SizedBox(height: 8),
                  const Text(
                    'POS Requested Commands:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),

                  // Check for specific POS commands
                  Row(
                    children: [
                      Icon(
                        _responseCache.containsKey('00B2012400')
                            ? Icons.check
                            : Icons.close,
                        color: _responseCache.containsKey('00B2012400')
                            ? Colors.green
                            : Colors.red,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '00B2012400 (NEW: SFI 4, Record 1)',
                        style: TextStyle(
                          fontSize: 10,
                          color: _responseCache.containsKey('00B2012400')
                              ? Colors.green[700]
                              : Colors.red[700],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Icon(
                        _responseCache.containsKey('00B2050C00')
                            ? Icons.check
                            : Icons.close,
                        color: _responseCache.containsKey('00B2050C00')
                            ? Colors.green
                            : Colors.red,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '00B2050C00 (PREV: SFI 1, Record 5)',
                        style: TextStyle(
                          fontSize: 10,
                          color: _responseCache.containsKey('00B2050C00')
                              ? Colors.green[700]
                              : Colors.red[700],
                        ),
                      ),
                    ],
                  ),

                  if (_responseCache.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'Available SFI Coverage:',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _buildSFICoverageText(),
                      style: const TextStyle(fontSize: 10),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    const Text(
                      '⚠️ No stored EMV data found. Read a card first to enable POS requests.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatisticsCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Fixed Fast Response Statistics:',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildStatCard('Total', _totalCommands, Colors.blue),
                _buildStatCard('Matched', _matchedRequests, Colors.green),
                _buildStatCard('Unhandled', _unhandledRequests, Colors.red),
              ],
            ),
            if (_postAIDCommands > 0) ...[
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _buildStatCard('Post-AID', _postAIDCommands, Colors.purple),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStatCard(String label, int value, Color color) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            value.toString(),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _buildControlButtons() {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _isHCESupported && !_isHCEActive ? _startHCE : null,
            icon: Icon(_isMasterCard
                ? Icons.credit_card
                : _isRupayCard
                    ? Icons.shield
                    : Icons.flash_on),
            label: Text(_isMasterCard
                ? 'Start MasterCard Mode'
                : _isRupayCard
                    ? 'Start RuPay Mode'
                    : 'Start Visa Mode'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _isHCEActive
                  ? Colors.grey
                  : _isMasterCard
                      ? Colors.red
                      : _isRupayCard
                          ? Colors.orange
                          : Colors.green,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ElevatedButton.icon(
            onPressed:
                _isHCEActive && !_deactivationPrevented ? _stopHCE : null,
            icon: const Icon(Icons.stop),
            label: Text(_deactivationPrevented ? 'Protected' : 'Stop'),
            style: ElevatedButton.styleFrom(
              backgroundColor: (!_isHCEActive || _deactivationPrevented)
                  ? Colors.grey
                  : Colors.red,
            ),
          ),
        ),
        const SizedBox(width: 8),
        ElevatedButton.icon(
          onPressed: _interactions.isNotEmpty ? _clearInteractions : null,
          icon: const Icon(Icons.clear),
          label: const Text('Clear'),
        ),
      ],
    );
  }

  Widget _buildInteractionsList() {
    if (_interactions.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.flash_on, size: 64, color: Colors.grey),
              const SizedBox(height: 16),
              const Text(
                '⚡ Fixed Fast Response Mode Ready',
                style: TextStyle(fontSize: 16, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              Text(
                _isHCEActive
                    ? '🚀 Listening with fixed hex processing\n'
                        '⚡ Response cache: ${_responseCache.length} entries\n'
                        '🔧 Fixed normalization and immediate responses'
                    : '▶️ Start fixed fast mode for optimized performance\n'
                        '📊 Pre-computed responses ready\n'
                        '🔍 Fixed hex processing and instant analysis',
                style: const TextStyle(color: Colors.grey, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '📋 Fast Response Log:',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.blue[100],
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '${_interactions.length} logged',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.blue[800],
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 400,
          child: ListView.builder(
            itemCount: _interactions.length,
            itemBuilder: (context, index) {
              final interaction = _interactions[index];

              Color cardColor =
                  interaction.isMatched ? Colors.green[50]! : Colors.red[50]!;
              IconData iconData =
                  interaction.isMatched ? Icons.flash_on : Icons.warning;
              Color iconColor =
                  interaction.isMatched ? Colors.green : Colors.red;

              return Card(
                margin: const EdgeInsets.only(bottom: 4),
                color: cardColor,
                child: ListTile(
                  dense: true,
                  leading: CircleAvatar(
                    backgroundColor: iconColor.withOpacity(0.2),
                    radius: 16,
                    child: Icon(iconData, color: iconColor, size: 16),
                  ),
                  title: Text(
                    '${index + 1}. ${interaction.commandDescription}',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    '${interaction.timestamp.hour.toString().padLeft(2, '0')}:'
                    '${interaction.timestamp.minute.toString().padLeft(2, '0')}:'
                    '${interaction.timestamp.second.toString().padLeft(2, '0')}.'
                    '${interaction.timestamp.millisecond.toString().padLeft(3, '0')} - '
                    '${interaction.isMatched ? "⚡ Fast" : "⚠️ Unhandled"}',
                    style: const TextStyle(fontSize: 10),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildDetectionDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120, // Increased width for better alignment
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDebugSection() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '🔧 Enhanced Debug Information:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                Switch(
                  value: _debugMode,
                  onChanged: (value) {
                    setState(() {
                      _debugMode = value;
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('Stored Responses: ${_storedResponses.length}'),
            Text('Response Cache: ${_responseCache.length}'),
            Text('Card Type: ${_storedCardType ?? "Unknown"}'),
            Text('Dynamic Mode: ${_dynamicMode ? "Enabled" : "Disabled"}'),
            if (_lastGPOCommand != null) ...[
              const SizedBox(height: 12),
              const Text(
                '📥 Last GPO Command:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.grey[100],
                  borderRadius: BorderRadius.circular(4),
                ),
                child: SelectableText(
                  _lastGPOCommand!,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 10),
                ),
              ),
            ],
            if (_lastDetectionAttempt != null) ...[
              const SizedBox(height: 12),
              const Text(
                '🔍 Last Detection Attempt:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.blue[50],
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Status: ${_lastDetectionAttempt!['status']}',
                        style: const TextStyle(fontSize: 11)),
                    Text(
                        'Amount: ${_lastDetectionAttempt!['amount'] ?? "Not detected"}',
                        style: const TextStyle(fontSize: 11)),
                    Text(
                        'Currency: ${_lastDetectionAttempt!['currency'] ?? "Not detected"}',
                        style: const TextStyle(fontSize: 11)),
                    Text(
                        'Strategy: ${_lastDetectionAttempt!['strategy'] ?? "Unknown"}',
                        style: const TextStyle(fontSize: 11)),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: _debugPrintStoredResponses,
                    child: const Text('Print Debug Info'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: _testAmountParsing,
                    child: const Text('Test Amount Parsing'),
                  ),
                ),
              ],
            ),
            if (_debugMode && _debugLogs.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                '📋 Debug Logs:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              Container(
                height: 200,
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _debugLogs.join('\n'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: Colors.green,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: () {
                  setState(() {
                    _debugLogs.clear();
                  });
                },
                child: const Text('Clear Logs'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTransactionDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVirtualCard() {
    if (_virtualCard == null) return const SizedBox.shrink();

    Color cardColor;
    Color gradientStart;
    Color gradientEnd;

    switch (_virtualCard!.cardType.toUpperCase()) {
      case 'VISA':
        cardColor = Colors.blue[700]!;
        gradientStart = Colors.blue[400]!;
        gradientEnd = Colors.blue[700]!;
        break;
      case 'MASTERCARD':
        cardColor = Colors.red[700]!;
        gradientStart = Colors.red[400]!;
        gradientEnd = Colors.red[700]!;
        break;
      case 'RUPAY':
        cardColor = Colors.orange[700]!;
        gradientStart = Colors.orange[400]!;
        gradientEnd = Colors.orange[700]!;
        break;
      default:
        cardColor = Colors.grey[700]!;
        gradientStart = Colors.grey[400]!;
        gradientEnd = Colors.grey[700]!;
    }

    return GestureDetector(
      onTap: () {
        if (_isHCESupported && !_isHCEActive) {
          _startHCE();
        }
        if (_isHCEActive && !_deactivationPrevented) {
          _stopHCE();
        }
      },
      child: Card(
        elevation: 8,
        margin: const EdgeInsets.all(16),
        child: Container(
          height: 200,
          width: double.infinity,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [gradientStart, gradientEnd],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Card header with edit button
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _virtualCard!.cardType.toUpperCase(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: _isHCEActive ? Colors.green : Colors.red,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _isHCEActive ? 'ACTIVE' : 'INACTIVE',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: _showEditCardDialog,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Icon(
                              Icons.edit,
                              color: Colors.white,
                              size: 16,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),

                const Spacer(),

                // Card number
                Text(
                  _virtualCard!.cardNumber,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 2.0,
                    fontFamily: 'monospace',
                  ),
                ),

                const SizedBox(height: 16),

                // Bottom row with name and expiry
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'CARD HOLDER',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 10,
                            letterSpacing: 1.0,
                          ),
                        ),
                        Text(
                          _virtualCard!.cardHolderName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 1.0,
                          ),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const Text(
                          'VALID THRU',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 10,
                            letterSpacing: 1.0,
                          ),
                        ),
                        Text(
                          _virtualCard!.expiryDate,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 1.0,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEnhancedDynamicPOSMode() {
    final virtualCard = EMVTransactionService.getVirtualCard();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.psychology, // Smart brain icon
                  color: _isMasterCard
                      ? Colors.red
                      : _isRupayCard
                          ? Colors.orange
                          : Colors.blue,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '🧠 Smart POS-Aware Dynamic Detection',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),

            // Smart Virtual Card Display
            if (virtualCard != null) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: _isMasterCard
                        ? [Colors.red[400]!, Colors.red[600]!]
                        : _isRupayCard
                            ? [Colors.orange[400]!, Colors.orange[600]!]
                            : [Colors.blue[400]!, Colors.blue[600]!],
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.psychology, color: Colors.white),
                        const SizedBox(width: 8),
                        Text(
                          '${virtualCard.cardType} Smart POS-Aware Card',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Learns POS behavior and matches Terminal Transaction Qualifiers',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Perfect Match: \$100+ | Smart Match: \$25-\$99 | Auto Match: <\$25',
                      style: TextStyle(
                        color: Colors.white60,
                        fontSize: 10,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Analyzes POS TTQ patterns for maximum compatibility',
                      style: TextStyle(
                        color: Colors.white60,
                        fontSize: 10,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text(
                            'SMART POS MATCHING',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 8,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Used ${virtualCard.transactionCount} times',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Smart instructions with TTQ matching information
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '🧠 Smart POS-Aware Amount Detection:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '1. Click "Start Universal Mode"\n'
                    '2. POS operator enters amount and starts reading\n'
                    '3. Present phone to POS terminal\n'
                    '4. App analyzes POS Terminal Transaction Qualifiers (TTQ)\n'
                    '5. Automatically matches POS security requirements\n'
                    '6. Perfect compatibility with your specific POS model\n'
                    '7. Higher success rate than standard detection',
                    style: TextStyle(fontSize: 11),
                  ),
                  const SizedBox(height: 12),

                  // TTQ Matching levels
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green[50],
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.green[200]!),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.check_circle,
                                size: 14, color: Colors.green[600]),
                            const SizedBox(width: 4),
                            Text(
                              'Perfect POS Match (Highest Success Rate):',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.green[700],
                                  fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          '✅ \$100+ amounts with TTQ 36804000 (Your proven pattern)',
                          style: TextStyle(fontSize: 10, color: Colors.green),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 8),

                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.blue[50],
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.blue[200]!),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.speed,
                                size: 14, color: Colors.blue[600]),
                            const SizedBox(width: 4),
                            Text(
                              'Smart Match (Optimized):',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.blue[700],
                                  fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          '⚡ \$25-\$99 amounts with TTQ 36C04000 (Your \$75 pattern)',
                          style: TextStyle(fontSize: 10, color: Colors.blue),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 8),

                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.orange[50],
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.orange[200]!),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.auto_awesome,
                            size: 14, color: Colors.orange[600]),
                        const SizedBox(width: 4),
                        const Expanded(
                          child: Text(
                            'Auto Match: <\$25 amounts with TTQ 36404000 (Basic security)',
                            style: TextStyle(
                                fontSize: 10,
                                color: Colors.orange,
                                fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAmountDetectionHistory() {
    final recentDetections = _transactionHistory
        .where((t) =>
            t.transactionId.startsWith('DYN_') ||
            t.transactionId.startsWith('POS_AUTO_'))
        .take(5)
        .toList();

    if (recentDetections.isEmpty) return const SizedBox.shrink();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '📊 Recent Amount Detections',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            ...recentDetections
                .map((transaction) => Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.green[50],
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.green[200]!),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome,
                              color: Colors.green[600], size: 18),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Detected: \${transaction.amount} ${transaction.currency}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14),
                                ),
                                Text(
                                  '${transaction.merchantName} • ${transaction.commands.length} commands',
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.grey),
                                ),
                                Text(
                                  _formatTimestamp(transaction.timestamp),
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.green[100],
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'AUTO',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.green,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ))
                .toList(),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDebugButtons() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '🧪 Debug & Testing:',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: () async {
                      _showSnackBar('Testing permissions...');
                      await POSLoggerService.testPermissionsAndDirectory();
                      _showSnackBar('Permission test complete - check logs');
                    },
                    child: const Text('Test Permissions'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () async {
                      if (!_isLoggingActive) {
                        // Start a test logging session
                        POSLoggerService.startLoggingSession('TEST');
                        setState(() {
                          _isLoggingActive = true;
                          _currentLogSessionId = POSLoggerService
                              .getCurrentSessionInfo()?['sessionId'];
                        });

                        // Add some test log entries
                        POSLoggerService.addLogEntry(
                          commandHex:
                              '00A404000E325041592E5359532E444446303100',
                          responseHex:
                              '6F2A840E325041592E5359532E4444463031A518BF0C15',
                          commandDescription: 'Test PPSE Command',
                          isMatched: true,
                          processingTimeMs: 5,
                        );

                        POSLoggerService.addLogEntry(
                          commandHex: '00A4040007A000000003101000',
                          responseHex:
                              '6F1C840CA000000003101000A50C9F38039F1A029000',
                          commandDescription: 'Test AID Command',
                          isMatched: true,
                          processingTimeMs: 3,
                        );

                        POSLoggerService.addLogEntry(
                          commandHex:
                              '00A404000E325041592E5359532E444446303100',
                          responseHex:
                              '6F2A840E325041592E5359532E4444463031A518BF0C15',
                          commandDescription: 'Test PPSE Command',
                          isMatched: true,
                          processingTimeMs: 5,
                        );

                        POSLoggerService.addLogEntry(
                          commandHex: '00A4040007A000000003101000',
                          responseHex:
                              '6F1C840CA000000003101000A50C9F38039F1A029000',
                          commandDescription: 'Test AID Command',
                          isMatched: true,
                          processingTimeMs: 3,
                        );

                        POSLoggerService.addLogEntry(
                          commandHex: '80A8000002830000',
                          responseHex:
                              '8012940410201040100000000000000000000000009000',
                          commandDescription: 'Test GPO Command',
                          isMatched: true,
                          processingTimeMs: 7,
                        );

                        POSLoggerService.addLogEntry(
                          commandHex: '00B2011400',
                          responseHex:
                              '701C570F5A0847612345678901234F8F0101A80C8201018301018401018501',
                          commandDescription: 'Test READ RECORD Command',
                          isMatched: true,
                          processingTimeMs: 4,
                        );

                        _showSnackBar(
                            'Test session started with 4 sample commands');

                        _showSnackBar('Test session started with sample data');
                      } else {
                        _showSnackBar('Logging already active');
                      }
                    },
                    child: const Text('Start Test Log'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: _isLoggingActive
                        ? () async {
                            try {
                              final logFilePath =
                                  await POSLoggerService.endLoggingSession(
                                      reason: 'Manual test end');
                              if (logFilePath != null) {
                                final fileName = logFilePath.split('/').last;
                                _showSnackBar('📁 Test log saved: $fileName');
                                debugPrint(
                                    '📁 Full test log path: $logFilePath');
                              }
                              setState(() {
                                _isLoggingActive = false;
                                _currentLogSessionId = null;
                              });
                            } catch (e) {
                              _showSnackBar('❌ Error saving test log: $e');
                            }
                          }
                        : null,
                    child: const Text('End Test Log'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () {
                      final sessionInfo =
                          POSLoggerService.getCurrentSessionInfo();
                      if (sessionInfo != null) {
                        _showSnackBar(
                            'Active: ${sessionInfo['sessionId']} (${sessionInfo['commandCount']} cmds)');
                      } else {
                        _showSnackBar('No active logging session');
                      }
                    },
                    child: const Text('Check Status'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                ElevatedButton(
                  onPressed: _testMethodHandler,
                  child: const Text('Test Method Handler'),
                )
              ],
            ),
          ],
        ),
      ),
    );
  }
}
