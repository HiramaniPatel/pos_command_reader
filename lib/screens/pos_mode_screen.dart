import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:pos_command_reader/services/emv_transaction_service.dart';

import '../models/pos_interaction.dart';
import '../services/pos_firebase_service.dart';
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
  final ScrollController _scrollController = ScrollController();
  VirtualCardDisplay? _virtualCard;

  // Pre-computed response cache for instant lookups
  Map<String, String> _responseCache = {};
  bool _visaAIDSelected = false;
  String _currentSequence = 'Waiting for first command...';

  String? _storedCardType;
  bool _isRupayCard = false;
  bool _deactivationPrevented = false;

  bool _isMasterCard = false;
  bool _transactionMode = false;
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _merchantController =
      TextEditingController(text: 'Test Merchant');
  bool _waitingForPOS = false;
  String _transactionProgress = '';
  int _progressPercentage = 0;

  bool _waitingForAmount = false;
  String? _detectedAmount;
  String? _detectedCurrency;
  String? _autoTransactionId;

  List<String> _debugLogs = [];
  Map<String, dynamic>? _lastDetectionAttempt;

  bool _hceProperlyInitialized = false;
  bool _nfcSubsystemReady = false;

  // Amount used during card reading (for mismatch detection)
  String? _cardReadAmount;

  @override
  void initState() {
    super.initState();
    _loadStoredDataAndBuildCache();
    _initializeHCE();
    _setupMethodCallHandler();
    _createVirtualCardIfNeeded();
    _loadVirtualCard();
  }

  @override
  void dispose() {
    // Disable HCE when leaving screen
    _forceStopHCE();
    _scrollController.dispose();
    _amountController.dispose();
    _merchantController.dispose();
    super.dispose();
  }

  /// Stop HCE unconditionally (used on dispose/app close).
  Future<void> _forceStopHCE() async {
    try {
      await _channel.invokeMethod('stopHCE');
      _isHCEActive = false;
      debugPrint('HCE disabled on screen close');
    } catch (e) {
      debugPrint('Error stopping HCE on dispose: $e');
    }
  }

  /// Enable HCE - called when user taps the card.
  /// Wakes up NFC subsystem, loads cache, and starts HCE.
  Future<void> _enableHCE() async {
    if (_isHCEActive) {
      _stopHCE();
      return;
    }

    setState(() {
      _currentSequence = 'Preparing HCE...';
    });

    // Wake up NFC subsystem first
    await _wakeUpNFCSubsystem();

    // Load response cache into native
    await _updateAndroidResponseCache();

    // Initialize HCE with card type
    await _performCriticalHCEInitialization();

    // Start HCE
    await _startHCE();
  }

  void _loadVirtualCard() {
    setState(() {
      _virtualCard = StorageService.getOrCreateDefaultCard();
    });
  }

  Future<void> _wakeUpNFCSubsystem() async {
    try {
      debugPrint('🔌 Waking up NFC subsystem...');

      // Step 1: Check if NFC is available (this activates NFC subsystem)
      final isAvailable = await NfcManager.instance.isAvailable();
      if (!isAvailable) {
        debugPrint('❌ NFC not available');
        return;
      }

      // Step 2: Perform a quick "dummy" NFC session to wake up the subsystem
      // This is what EMV reader does - it activates the NFC stack
      await _performDummyNFCSession();

      // Step 3: Give NFC subsystem time to register HCE service
      await Future.delayed(const Duration(milliseconds: 500));

      setState(() {
        _nfcSubsystemReady = true;
      });

      debugPrint('✅ NFC subsystem awakened and ready');
    } catch (e) {
      debugPrint('❌ Failed to wake up NFC subsystem: $e');
      setState(() {
        _nfcSubsystemReady = false;
      });
    }
  }

  Future<void> _performDummyNFCSession() async {
    try {
      debugPrint('🔄 Performing dummy NFC session to activate subsystem...');

      // Start a very brief NFC session that immediately stops
      // This forces Android to initialize the NFC subsystem properly
      bool sessionCompleted = false;

      await NfcManager.instance.startSession(
        onDiscovered: (NfcTag tag) async {
          // Immediately stop - we just want to activate the subsystem
          sessionCompleted = true;
          await NfcManager.instance.stopSession();
        },
      );

      // Wait a short time for session to initialize, then stop it
      await Future.delayed(const Duration(milliseconds: 100));

      if (!sessionCompleted) {
        await NfcManager.instance.stopSession();
      }

      debugPrint('✅ Dummy NFC session completed - subsystem activated');
    } catch (e) {
      debugPrint('⚠️ Dummy NFC session error (expected): $e');
      // This is expected - we just want to activate the subsystem
    }
  }

  Future<void> _performCriticalHCEInitialization() async {
    try {
      debugPrint('🔧 Performing critical HCE initialization...');

      // Step 1: Ensure Android response cache is properly set with card type info
      await _updateAndroidResponseCacheWithCardType();

      // Step 2: Initialize the HCE service with proper card type detection
      await _initializeHCEServiceWithCardType();

      // Step 3: Set proper HCE modes based on card type
      await _configureHCEForCardType();

      setState(() {
        _hceProperlyInitialized = true;
      });

      debugPrint('✅ Critical HCE initialization completed');
    } catch (e) {
      debugPrint('❌ Critical HCE initialization failed: $e');
      setState(() {
        _hceProperlyInitialized = false;
      });
    }
  }

  Future<void> _updateAndroidResponseCacheWithCardType() async {
    try {
      debugPrint('🔧 Updating Android cache with card type detection...');

      // Create enhanced cache data with card type detection
      final enhancedCacheData = Map<String, String>.from(_storedResponses);

      // Add card type detection (this is what EMV reader does automatically)
      enhancedCacheData['CARD_TYPE'] = _storedCardType ?? 'VISA';

      // CRITICAL: Add card type specific initialization
      if (_storedCardType == 'RUPAY') {
        // RuPay specific initialization
        enhancedCacheData['RUPAY_MODE'] = 'true';
        enhancedCacheData['DEACTIVATION_PROTECTION'] = 'true';
      } else if (_storedCardType == 'MASTERCARD') {
        // MasterCard specific initialization
        enhancedCacheData['MASTERCARD_MODE'] = 'true';
        enhancedCacheData['GENERATE_AC_SUPPORT'] = 'true';
      } else {
        // VISA specific initialization (your working case)
        enhancedCacheData['VISA_MODE'] = 'true';
        enhancedCacheData['VISA_ENHANCED'] = 'true';
      }

      // Send to Android with proper initialization
      await _channel.invokeMethod('updateResponseCache', {
        'responses': enhancedCacheData,
      });

      debugPrint('✅ Android cache updated with card type: $_storedCardType');
    } catch (e) {
      debugPrint('❌ Failed to update Android cache: $e');
      throw e;
    }
  }

  // CRITICAL: Initialize HCE service with card type (what EMV reader triggers)
  Future<void> _initializeHCEServiceWithCardType() async {
    try {
      debugPrint(
          '🔧 Initializing HCE service with card type: $_storedCardType');

      // This mimics what happens when EMV reader completes successfully
      if (_storedCardType == 'RUPAY') {
        // RuPay initialization sequence
        await _channel.invokeMethod('initializeRuPayMode');
      } else if (_storedCardType == 'MASTERCARD') {
        // MasterCard initialization sequence
        await _channel.invokeMethod('initializeMasterCardMode');
      } else {
        // VISA initialization sequence (your working case)
        await _channel.invokeMethod('initializeVisaMode');
      }

      debugPrint('✅ HCE service initialized for $_storedCardType');
    } catch (e) {
      // If specific initialization fails, continue with generic initialization
      debugPrint('⚠️ Specific initialization failed, using generic: $e');
    }
  }

  Future<void> _configureHCEForCardType() async {
    try {
      debugPrint('🔧 Configuring HCE for card type: $_storedCardType');

      // Enable dynamic mode if needed (EMV reader does this)
      if (_storedCardType == 'VISA') {
        await _channel.invokeMethod('enableDynamicMode');
        debugPrint('✅ Dynamic mode enabled for VISA');
      }

      // Set card-specific configurations
      final config = {
        'cardType': _storedCardType,
        'responseCount': _storedResponses.length,
        'hasRequiredCommands': _hasRequiredCommands(),
        'initializationSource': 'POS_MODE_STARTUP',
      };

      await _channel.invokeMethod('setCardConfiguration', config);
      debugPrint('✅ Card configuration set: $config');
    } catch (e) {
      debugPrint('⚠️ HCE configuration warning: $e');
      // Continue even if this fails
    }
  }

  bool _hasRequiredCommands() {
    final requiredCommands = ['PPSE', 'AID', 'GPO'];
    return requiredCommands.every((cmd) => _storedResponses.containsKey(cmd));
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

  void _loadStoredDataAndBuildCache() {
    setState(() {
      final fixedData = StorageService.getFixedEMVData();

      if (fixedData != null && fixedData['responses'] != null) {
        _storedResponses = Map<String, String>.from(fixedData['responses']);
        _storedCardType = fixedData['cardType'] as String?;
        _isRupayCard = _storedCardType == 'RUPAY';
        _isMasterCard = _storedCardType == 'MASTERCARD';
        _cardReadAmount = _storedResponses['READ_AMOUNT'];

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

    debugPrint('Building comprehensive VISA response cache...');

    // Standard commands (unchanged)
    final ppseCommand = '00A404000E325041592E5359532E444446303100';
    if (_storedResponses.containsKey('PPSE')) {
      _responseCache[ppseCommand] = _storedResponses['PPSE']!;
    }

    if (_storedResponses.containsKey('AID')) {
      _responseCache['00A4040007A000000003101000'] = _storedResponses['AID']!;
    }

    if (_storedResponses.containsKey('GPO')) {
      _responseCache['GPO_PATTERN'] = _storedResponses['GPO']!;
      _responseCache['80A8'] = _storedResponses['GPO']!;
    }

    // COMPREHENSIVE: All possible VISA READ RECORD commands
    final comprehensiveReadRecords = {
      // SFI 1 commands
      'READ_RECORD_1_SFI1': '00B2010C00',
      'READ_RECORD_2_SFI1': '00B2020C00',
      'READ_RECORD_3_SFI1': '00B2030C00', // Critical command
      'READ_RECORD_4_SFI1': '00B2040C00',
      'READ_RECORD_5_SFI1': '00B2050C00',
      'READ_RECORD_6_SFI1': '00B2060C00',
      'READ_RECORD_7_SFI1': '00B2070C00',
      'READ_RECORD_8_SFI1': '00B2080C00',

      // SFI 2 commands
      'READ_RECORD_1': '00B2011400',
      'READ_RECORD_2': '00B2021400',
      'READ_RECORD_3': '00B2031400',
      'READ_RECORD_4': '00B2041400',
      'READ_RECORD_5_SFI2': '00B2051400',
      'READ_RECORD_6_SFI2': '00B2061400',
      'READ_RECORD_7_SFI2': '00B2071400',
      'READ_RECORD_8_SFI2': '00B2081400',

      // SFI 3 commands
      'READ_RECORD_1_SFI3': '00B2011C00',
      'READ_RECORD_2_SFI3': '00B2021C00',
      'READ_RECORD_3_SFI3': '00B2031C00',
      'READ_RECORD_4_SFI3': '00B2041C00',
      'READ_RECORD_5_SFI3': '00B2051C00',
      'READ_RECORD_6_SFI3': '00B2061C00',
      'READ_RECORD_7_SFI3': '00B2071C00',
      'READ_RECORD_8_SFI3': '00B2081C00',

      // SFI 4 commands
      'READ_RECORD_1_SFI4': '00B2012400', // POS request
      'READ_RECORD_2_SFI4': '00B2022400',
      'READ_RECORD_3_SFI4': '00B2032400',
      'READ_RECORD_4_SFI4': '00B2042400',
      'READ_RECORD_5_SFI4': '00B2052400',
      'READ_RECORD_6_SFI4': '00B2062400',
      'READ_RECORD_7_SFI4': '00B2072400',
      'READ_RECORD_8_SFI4': '00B2082400',

      // SFI 5 commands
      'READ_RECORD_1_SFI5': '00B2012C00',
      'READ_RECORD_2_SFI5': '00B2022C00',
      'READ_RECORD_3_SFI5': '00B2032C00',
      'READ_RECORD_4_SFI5': '00B2042C00',
      'READ_RECORD_5_SFI5': '00B2052C00',
      'READ_RECORD_6_SFI5': '00B2062C00',

      // SFI 6 commands
      'READ_RECORD_1_SFI6': '00B2013400',
      'READ_RECORD_2_SFI6': '00B2023400',
      'READ_RECORD_3_SFI6': '00B2033400',
      'READ_RECORD_4_SFI6': '00B2043400',
      'READ_RECORD_5_SFI6': '00B2053400',

      // SFI 7 commands
      'READ_RECORD_1_SFI7': '00B2013C00',
      'READ_RECORD_2_SFI7': '00B2023C00',
      'READ_RECORD_3_SFI7': '00B2033C00',
      'READ_RECORD_4_SFI7': '00B2043C00',

      // Additional SFI 1 records
      'READ_RECORD_9_SFI1': '00B2090C00',
      'READ_RECORD_10_SFI1': '00B20A0C00',
      'READ_RECORD_11_SFI1': '00B20B0C00',
      'READ_RECORD_12_SFI1': '00B20C0C00',

      // Additional SFI 2 records
      'READ_RECORD_9_SFI2': '00B2091400',
      'READ_RECORD_10_SFI2': '00B20A1400',

      // Additional SFI 3 records
      'READ_RECORD_9_SFI3': '00B2091C00',
      'READ_RECORD_10_SFI3': '00B20A1C00',

      // Additional SFI 4 records
      'READ_RECORD_9_SFI4': '00B2092400',
      'READ_RECORD_10_SFI4': '00B20A2400',

      // Additional SFI 5 records
      'READ_RECORD_7_SFI5': '00B2072C00',
      'READ_RECORD_8_SFI5': '00B2082C00',

      // Additional SFI 6 records
      'READ_RECORD_6_SFI6': '00B2063400',
      'READ_RECORD_7_SFI6': '00B2073400',
      'READ_RECORD_8_SFI6': '00B2083400',

      // Additional SFI 7 records
      'READ_RECORD_5_SFI7': '00B2053C00',
      'READ_RECORD_6_SFI7': '00B2063C00',
      'READ_RECORD_7_SFI7': '00B2073C00',
      'READ_RECORD_8_SFI7': '00B2083C00',

      // NEW SFI 8 records
      'READ_RECORD_1_SFI8': '00B2014400',
      'READ_RECORD_2_SFI8': '00B2024400',
      'READ_RECORD_3_SFI8': '00B2034400',
      'READ_RECORD_4_SFI8': '00B2044400',

      // NEW SFI 9 records
      'READ_RECORD_1_SFI9': '00B2014C00',
      'READ_RECORD_2_SFI9': '00B2024C00',

      // NEW SFI 10 records
      'READ_RECORD_1_SFI10': '00B2015400',
      'READ_RECORD_2_SFI10': '00B2025400',
    };

    int cachedCount = 0;
    int criticalCount = 0;
    Map<int, int> sfiCounts = {};

    comprehensiveReadRecords.forEach((storageKey, command) {
      if (_storedResponses.containsKey(storageKey)) {
        _responseCache[command] = _storedResponses[storageKey]!;
        cachedCount++;

        final responseLength = _storedResponses[storageKey]!.length ~/ 2;
        final sfi = _extractSFIFromCommand(command);
        sfiCounts[sfi] = (sfiCounts[sfi] ?? 0) + 1;

        if (command == '00B2030C00') {
          criticalCount++;
          debugPrint('CRITICAL VISA COMMAND CACHED: $command');
        } else if (responseLength >= 146) {
          debugPrint(
              'EXTENDED DATA CACHED: $command -> $storageKey ($responseLength bytes)');
        } else {
          debugPrint('CACHED: $command -> $storageKey ($responseLength bytes)');
        }
      }
    });

    debugPrint(
        'COMPREHENSIVE VISA cache ready: $cachedCount commands across ${sfiCounts.length} SFIs');
    sfiCounts.forEach((sfi, count) {
      debugPrint('  SFI $sfi: $count records cached');
    });
    debugPrint('Critical commands: $criticalCount');
  }

  void _logDebug(String message) {
    debugPrint(message);
  }

  int _extractSFIFromCommand(String commandHex) {
    if (commandHex.length >= 8) {
      try {
        final p2 = int.parse(commandHex.substring(6, 8), radix: 16);
        return (p2 >> 3) & 0x1F;
      } catch (e) {
        debugPrint('Error extracting SFI: $e');
        return 0;
      }
    }
    return 0;
  }

  // Helper method to extract record number from READ RECORD command
  int _extractRecordFromCommand(String commandHex) {
    if (commandHex.length >= 6) {
      try {
        return int.parse(commandHex.substring(4, 6), radix: 16);
      } catch (e) {
        debugPrint('Error extracting record: $e');
        return 0;
      }
    }
    return 0;
  }

  // Helper method to get SFI description for logging
  String _getSFIDescription(int sfi) {
    switch (sfi) {
      case 1:
        return 'Application Elementary Files';
      case 2:
        return 'Track Equivalent Data';
      case 3:
        return 'Application Data';
      case 4:
        return 'POS Requested Data';
      case 5:
        return 'Additional Application Data';
      case 6:
        return 'Extended Application Data';
      case 7:
        return 'Proprietary Application Data';
      default:
        return 'Unknown SFI';
    }
  }

  // Enhanced method to determine command priority for logging
  String _getCommandPriority(String commandHex) {
    // Critical commands
    if (commandHex == '00B2030C00') return 'CRITICAL'; // Original critical
    if (commandHex == '00B2012400') return 'CRITICAL'; // POS critical

    // High priority commands (SFI 1, 3, 4 records 1-4, SFI 5-6 record 1)
    final highPriorityPatterns = [
      '00B2010C00', '00B2020C00', '00B2040C00', '00B2050C00', // SFI 1
      '00B2011C00', '00B2021C00', '00B2031C00', '00B2041C00', // SFI 3
      '00B2022400', '00B2032400', '00B2042400', // SFI 4
      '00B2012C00', '00B2022C00', // SFI 5
      '00B2013400', // SFI 6
    ];

    if (highPriorityPatterns.contains(commandHex)) return 'HIGH';

    return 'NORMAL';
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

  String? _getVisaExtendedResponse(String command, String? detectedAmount) {
    if (_storedCardType != 'VISA') return null;
    // Always use cached response regardless of amount
    return _responseCache[command];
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
      _logDebug('📱 Method call: ${call.method}');

      switch (call.method) {
        case 'onAPDUReceived':
          final String apduHex = call.arguments['apdu'] as String;
          _handlePOSCommandUltraFast(apduHex);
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
        case 'onConnectionStabilityProtection': // NEW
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
        case 'onPosApduExchange':
          _onPosApduExchange(Map<String, dynamic>.from(call.arguments as Map));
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
          _logDebug('❓ Unknown method call: ${call.method}');
          break;
      }
    });
  }

  void _onConnectionStabilityProtection(Map<String, dynamic> args) {
    final reason = args['reason'] as int;
    final reasonText = args['reasonText'] as String;
    final commandSequence = args['commandSequence'] as int;
    final timeSinceLastCommand = args['timeSinceLastCommand'] as int;
    final cardType = args['cardType'] as String?;

    print('🌐 Connection Stability Protection Activated');
    print('🌐 Reason: $reasonText');
    print('🌐 Commands Processed: $commandSequence');
    print('🌐 Time Since Last: ${timeSinceLastCommand}ms');
    print('🌐 Card Type: $cardType');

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

    // NEW: Enhanced template information
    final templateAmount = args['templateAmount'] as String? ?? amount;
    final templateAvailable = args['templateAvailable'] as bool? ?? false;

    _logDebug('💰 ENHANCED AMOUNT DETECTION SUCCESS!');
    _logDebug('💰 Amount: $amount $currencyName');
    _logDebug('💰 Template Amount: $templateAmount');
    _logDebug('💰 Template Available: $templateAvailable');
    _logDebug('💰 Currency Code: $currency');
    _logDebug('💰 Detection Type: $detectionType');
    _logDebug('💰 Transaction ID: $transactionId');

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
    print('🏦 Real POS Transaction Started');
    print('🏦 ID: ${args['transactionId']}');
    print('🏦 Amount: ${args['amount']}');
    print('🏦 Merchant: ${args['merchant']}');

    setState(() {
      _transactionProgress =
          'Transaction started - Waiting for POS commands...';
      _progressPercentage = 0;
      _waitingForPOS = false;
    });

    _showSnackBar('🏦 Real POS transaction started!');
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

    print('🏦 Real POS Transaction Completed');
    print('🏦 Status: $status');
    print('🏦 Duration: ${duration}ms');
    print('🏦 Commands: $commandCount');

    setState(() {
      _transactionMode = false;
      _waitingForPOS = false;
      _transactionProgress = status == 'COMPLETED'
          ? '✅ Transaction completed successfully!'
          : '⚠️ Transaction interrupted';
      _progressPercentage = status == 'COMPLETED' ? 100 : 0;
    });

    // Show completion dialog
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

    if (normalizedCommand.isEmpty || normalizedCommand.length < 8) {
      _sendResponseUltraFast('6E00');
      return;
    }

    // CRITICAL VISA COMMANDS - HIGHEST PRIORITY (EXISTING + NEW)
    if (normalizedCommand == '00B2030C00') {
      debugPrint('CRITICAL VISA COMMAND: 00B2030C00');
      final response = _responseCache['00B2030C00'];
      if (response != null) {
        final processingTime = DateTime.now().difference(startTime);
        debugPrint(
            'CRITICAL RESPONSE: ${response.length ~/ 2} bytes (${processingTime.inMilliseconds}ms)');
        _sendResponseUltraFast(response);
        return;
      }
    }

    if (normalizedCommand == '00B2032400') {
      debugPrint('🆕 NEW VISA SFI4 COMMAND: 00B2032400');
      final response = _responseCache['00B2032400'];
      if (response != null) {
        final processingTime = DateTime.now().difference(startTime);
        debugPrint(
            '🆕 NEW VISA SFI4 RESPONSE: ${response.length ~/ 2} bytes (${processingTime.inMilliseconds}ms)');
        _sendResponseUltraFast(response);

        WidgetsBinding.instance.addPostFrameCallback((_) {
          _updateUIAsync(commandHex, response,
              '🆕 NEW VISA SFI4 COMMAND (00B2032400)', true, startTime);
        });
        return;
      }
    }

    if (normalizedCommand == '00B2041C00') {
      debugPrint('🆕 NEW VISA SFI3 COMMAND: 00B2041C00');
      final response = _responseCache['00B2041C00'];
      if (response != null) {
        final processingTime = DateTime.now().difference(startTime);
        debugPrint(
            '🆕 NEW VISA SFI3 RESPONSE: ${response.length ~/ 2} bytes (${processingTime.inMilliseconds}ms)');
        _sendResponseUltraFast(response);

        WidgetsBinding.instance.addPostFrameCallback((_) {
          _updateUIAsync(commandHex, response,
              '🆕 NEW VISA SFI3 COMMAND (00B2041C00)', true, startTime);
        });
        return;
      }
    }

    if (normalizedCommand.startsWith('80A8')) {
      _logDebug(
          '🔍 GPO Command received: ${normalizedCommand.substring(0, 20)}...');
      _logDebug('🔍 GPO Length: ${normalizedCommand.length} chars');
    }

    if (normalizedCommand.isEmpty) {
      _sendResponseUltraFast('6E00');
      return;
    }

    print(
        '⚡ POS Command: $normalizedCommand (${_isMasterCard ? 'MASTERCARD' : _isRupayCard ? 'RUPAY' : 'VISA'})');

    if (_isMasterCard && normalizedCommand.startsWith('80AE')) {
      print(
          '🔐 MasterCard GENERATE AC detected: ${normalizedCommand.substring(0, 16)}...');
      print('🔍 Command length: ${normalizedCommand.length ~/ 2} bytes');
      print('🔍 Pattern: ${normalizedCommand.substring(0, 8)}');
    } else {
      print(
          '⚡ POS Command: ${normalizedCommand.substring(0, math.min(16, normalizedCommand.length))}... (${_isMasterCard ? 'MASTERCARD' : _isRupayCard ? 'RUPAY' : 'VISA'})');
    }

    final cachedResponse = _responseCache[normalizedCommand];
    if (cachedResponse != null) {
      final processingTime = DateTime.now().difference(startTime);
      final responseLength = cachedResponse.length ~/ 2;

      // Determine SFI for logging
      final sfi = _extractSFIFromCommand(normalizedCommand);
      debugPrint(
          'COMPREHENSIVE RESPONSE: SFI $sfi command -> $responseLength bytes (${processingTime.inMilliseconds}ms)');

      _sendResponseUltraFast(cachedResponse);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        _updateUIAsync(commandHex, cachedResponse,
            'COMPREHENSIVE VISA (SFI $sfi)', true, startTime);
      });
      return;
    }

    if (_storedCardType == 'VISA' && _detectedAmount != null) {
      final extendedResponse =
          _getVisaExtendedResponse(normalizedCommand, _detectedAmount!);
      if (extendedResponse != null) {
        _sendResponseUltraFast(extendedResponse);
        return;
      }
    }

    if (_storedCardType == 'VISA') {
      final response =
          _handleVisaCommandOptimized(normalizedCommand, startTime);
      if (response != null) {
        _sendResponseUltraFast(response);
        return;
      }
    }

    // VISA GENERATE_AC handling
    if (!_isMasterCard && !_isRupayCard && normalizedCommand.startsWith('80AE')) {
      debugPrint('🔐 VISA GENERATE AC detected');
      final visaACResponse = _handleVisaGenerateAC(normalizedCommand);
      _sendResponseUltraFast(visaACResponse);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _updateUIAsync(
            commandHex, visaACResponse, '✅ VISA GENERATE AC', true, startTime);
      });
      return;
    }

    // Existing logic for other card types (unchanged)
    if (_isMasterCard && normalizedCommand.startsWith('80AE')) {
      final generateACResponse = _handleGenerateACPattern(normalizedCommand);
      if (generateACResponse != null) {
        _sendResponseUltraFast(generateACResponse);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _updateUIAsync(commandHex, generateACResponse,
              '✅ MasterCard GENERATE AC (Pattern Match)', true, startTime);
        });
        return;
      }
    }

    // Handle AID commands with filtering (only if not cached)
    if (isAIDCommand(normalizedCommand)) {
      final result = handleAIDCommand(normalizedCommand, startTime);
      _sendResponseUltraFast(bytesToHex(result));
      return;
    }

    // Enhanced GPO handling with fallback support
    if (isGPOCommand(normalizedCommand)) {
      final result = handleGPOCommand(normalizedCommand, startTime);
      _sendResponseUltraFast(bytesToHex(result));
      return;
    }

    // READ_RECORD pattern matching - ENHANCED for MasterCard
    if (normalizedCommand.startsWith('00B2')) {
      final readRecordResponse = findReadRecordResponse(normalizedCommand);
      if (readRecordResponse != null) {
        final processingTime = DateTime.now().difference(startTime);

        if (normalizedCommand == '00B2030C00') {
          debugPrint(
              '🎯 VISA Required Command: Pattern match (${processingTime.inMilliseconds}ms)');
        }

        _sendResponseUltraFast(readRecordResponse);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _updateUIAsync(commandHex, readRecordResponse,
              '✅ READ RECORD Response', true, startTime);
        });
        return;
      }
    }

    // Default response for unknown commands
    print('❓ Unknown: $normalizedCommand');
    _sendResponseUltraFast('6A82');

    // Log error to Firebase
    PosFirebaseService.logError(
      step: 'UNKNOWN_COMMAND',
      message: 'No cached response for command',
      commandHex: normalizedCommand,
      detail: 'Card type: $_storedCardType, Cache size: ${_responseCache.length}',
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateUIAsync(commandHex, '6A82',
          '❓ Unknown Command → Application Not Found', false, startTime);
    });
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

// ENHANCED: More robust compatible response generation
  String _generateCompatibleACResponse(String pattern) {
    print(
        '🔧 Generating compatible GENERATE AC response for pattern: $pattern');

    switch (pattern.toUpperCase()) {
      case '80AE0000': // AAC - Application Authentication Cryptogram (Decline)
        print(
            '📱 Generating AAC (Application Authentication Cryptogram) response');
        // CID=0x00 = AAC
        return '77149F2701009F360200019F260800000000000000019000';

      case '80AE8000': // ARQC - Authorization Request Cryptogram (Online)
      case '80AE9000':
        print('📱 Generating ARQC (Authorization Request Cryptogram) response');
        // CID=0x80 = ARQC — but return TC to avoid online decline
        return _buildTCResponse();

      case '80AE4000': // TC - Transaction Certificate (Approved)
      case '80AE5000':
        print('📱 Generating TC (Transaction Certificate) response');
        // CID=0x40 = TC (offline approved)
        return _buildTCResponse();

      default: // Any other GENERATE_AC → approve offline with TC
        print('📱 Generating TC (offline approve) GENERATE AC response');
        return _buildTCResponse();
    }
  }

  /// Build a proper TC (offline approved) GENERATE AC response.
  /// Format: 77 14 9F2701 40 9F3602 0001 9F2608 0000000000000001 9000
  String _buildTCResponse() {
    // CID=0x40 = TC (Transaction Certificate = offline approved)
    // ATC=0x0001, AC=fake 8-byte cryptogram
    return '77149F2701409F360200019F260800000000000000019000';
  }

  /// Handle VISA GENERATE_AC: try cache first, then return TC offline approve.
  String _handleVisaGenerateAC(String command) {
    // Try exact command match
    final exact = _responseCache[command];
    if (exact != null) {
      debugPrint('✅ VISA GENERATE AC: exact cache hit');
      return exact;
    }
    // Try 4-byte pattern (80AE + P1 + P2)
    final pattern = command.length >= 8 ? command.substring(0, 8) : command;
    final patternResp = _responseCache[pattern];
    if (patternResp != null) {
      debugPrint('✅ VISA GENERATE AC: pattern cache hit ($pattern)');
      return patternResp;
    }
    // Try generic stored responses
    final generic = _responseCache['80AE'] ??
        _storedResponses['GENERATE_AC_TC'] ??
        _storedResponses['GENERATE_AC_ARQC'];
    if (generic != null) {
      debugPrint('✅ VISA GENERATE AC: generic cache hit');
      return generic;
    }
    // Fallback: generate TC (offline approve) to prevent online decline
    debugPrint('ℹ️ VISA GENERATE AC: no cache, returning TC offline approve');
    return _buildTCResponse();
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
      PosFirebaseService.logError(
        step: 'AID_REJECTED',
        message: 'POS requested AID not matching stored card type',
        commandHex: normalizedCommand,
        detail: 'Expected card type: $_storedCardType',
      );
      return hexToBytes('6A82');
    }
  }

  List<int> handleGPOCommand(String normalizedCommand, DateTime startTime) {
    print('🔄 GPO: $normalizedCommand');

    if (normalizedCommand == '80A80000028300' ||
        normalizedCommand == '80A800000283000') {
      print('🔄 GPO FALLBACK detected');
    }

    // Extract and log the amount from the incoming GPO command
    _extractAndLogGPOAmount(normalizedCommand);

    final cachedGpoResponse = _responseCache['80A8'] ?? _storedResponses['GPO'];

    if (cachedGpoResponse != null) {
      PosFirebaseService.logEvent(
        event: 'GPO_RESPONSE',
        message: 'GPO response sent from cache',
        data: {
          'commandLength': normalizedCommand.length ~/ 2,
          'responseLength': cachedGpoResponse.length ~/ 2,
          'detectedAmount': _detectedAmount,
        },
      );
      return hexToBytes(cachedGpoResponse);
    }

    PosFirebaseService.logError(
      step: 'GPO_MISSING',
      message: 'No GPO response cached',
      commandHex: normalizedCommand,
      detail: 'Card type: $_storedCardType',
    );
    return hexToBytes('6A82');
  }

  /// Extract amount from incoming GPO PDOL data and log it.
  void _extractAndLogGPOAmount(String gpoCommand) {
    try {
      // GPO format: 80A80000[Lc]83[len][PDOL data]00
      // PDOL data contains tag values in the order defined by tag 9F38
      // For VISA: TTQ(4) + Amount(6) + AmountOther(6) + ...
      if (gpoCommand.length < 20) return;

      // Skip header: 80A80000 + Lc(1byte=2hex) + 83 + len(1byte=2hex) = 14 hex chars
      final pdolDataStart = 14;
      if (gpoCommand.length <= pdolDataStart + 8) return;

      final pdolData = gpoCommand.substring(pdolDataStart);
      // TTQ is first 4 bytes (8 hex chars), then Amount is next 6 bytes (12 hex chars)
      if (pdolData.length >= 20) {
        final amountHex = pdolData.substring(8, 20); // 6 bytes after TTQ
        // BCD amount: e.g., "000000010000" = 100.00
        final amountValue = int.tryParse(amountHex) ?? 0;
        final amountDecimal = amountValue / 100.0;

        if (amountDecimal > 0) {
          _logDebug('💰 GPO Amount detected: $amountDecimal (raw: $amountHex)');

          // Check for amount mismatch with card read amount
          final readAmount = double.tryParse(_cardReadAmount ?? '') ?? 0;
          final isMismatch =
              readAmount > 0 && (amountDecimal - readAmount).abs() > 0.01;

          PosFirebaseService.logEvent(
            event: 'GPO_AMOUNT_DETECTED',
            message: isMismatch
                ? 'AMOUNT MISMATCH: POS=$amountDecimal vs CardRead=$readAmount'
                : 'Amount from POS GPO: $amountDecimal',
            data: {
              'amountRaw': amountHex,
              'amountDecimal': amountDecimal.toStringAsFixed(2),
              'cardReadAmount': _cardReadAmount ?? 'unknown',
              'amountMismatch': isMismatch,
              'ttq': pdolData.substring(0, 8),
            },
          );

          if (isMismatch) {
            _logDebug(
                '⚠️ AMOUNT MISMATCH: POS requests $amountDecimal but card was read with $readAmount');
          }
        }
      }
    } catch (e) {
      _logDebug('⚠️ Could not extract GPO amount: $e');
    }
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
      _currentSequence = description;
    });

    // Store interaction asynchronously
    StorageService.storePOSInteraction(interaction);
  }

  void _onHCEDeactivated(Map<String, dynamic> args) {
    final reasonText = args['reasonText'] as String? ?? 'Unknown';
    final lastCmd = args['lastCommand'] as String? ?? '';
    final totalProcessed = args['totalProcessed'] as int? ?? 0;
    final ppseResponded = args['ppseResponded'] as bool? ?? false;
    final aidResponded = args['aidResponded'] as bool? ?? false;
    final gpoResponded = args['gpoResponded'] as bool? ?? false;

    print('❌ HCE Deactivated: $reasonText');
    print('❌ Last Command: $lastCmd');
    print('❌ Total Processed: $totalProcessed');
    print('❌ Flow: PPSE=$ppseResponded, AID=$aidResponded, GPO=$gpoResponded');

    // Log disconnect to Firebase with last APDU info and flow state
    PosFirebaseService.logDisconnect(
      reason: reasonText,
      lastCommand: lastCmd,
      totalProcessed: totalProcessed,
      ppseResponded: ppseResponded,
      aidResponded: aidResponded,
      gpoResponded: gpoResponded,
    );

    // End Firebase session
    PosFirebaseService.endSession(
      status: totalProcessed > 0 ? 'COMPLETED' : 'DISCONNECTED',
      errorMessage: totalProcessed == 0 ? 'POS disconnected without any APDU exchange' : null,
    );

    setState(() {
      _isHCEActive = false;
      _visaAIDSelected = false;
      _deactivationPrevented = false;
      _currentSequence = 'HCE deactivated - $reasonText (${totalProcessed} cmds)';
    });

    _showSnackBar('POS interaction ended: $reasonText');
  }

  /// Handle APDU exchange notification from native HCE service.
  /// Logs every command/response pair to Firebase for debugging.
  void _onPosApduExchange(Map<String, dynamic> args) {
    final commandHex = args['commandHex'] as String? ?? '';
    final responseHex = args['responseHex'] as String? ?? '';
    final description = args['description'] as String? ?? '';
    final commandType = args['commandType'] as String? ?? '';
    final matched = args['matched'] as bool? ?? false;
    final sequence = args['sequence'] as int? ?? 0;
    final processingTimeMs = args['processingTimeMs'] as int?;
    final sw1sw2 = args['sw1sw2'] as String?;
    final swDescription = args['swDescription'] as String?;
    final commandLength = args['commandLength'] as int?;
    final responseLength = args['responseLength'] as int?;

    // Start POS Firebase session on first APDU if not already started
    if (sequence == 1 && !PosFirebaseService.hasActiveSession) {
      PosFirebaseService.startSession(
        cardType: _storedCardType ?? 'UNKNOWN',
        cachedResponseCount: _responseCache.length,
        readAmount: _cardReadAmount,
      );
    }

    // Log to Firebase with full details
    PosFirebaseService.logApdu(
      commandHex: commandHex,
      responseHex: responseHex,
      description: description,
      commandType: commandType,
      matched: matched,
      processingTimeMs: processingTimeMs,
      sw1sw2: sw1sw2,
      swDescription: swDescription,
      commandLength: commandLength,
      responseLength: responseLength,
      error: matched ? null : 'No cached response found for command',
    );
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

  Future<void> _startHCE() async {
    if (!_isHCESupported) {
      _showSnackBar('HCE not supported on this device');
      return;
    }

    if (_storedResponses.isEmpty) {
      _showSnackBar('❌ No EMV data found! Please read a card first.');
      return;
    }

    // CRITICAL: Ensure NFC subsystem is ready before starting HCE
    if (!_nfcSubsystemReady) {
      debugPrint('🔌 NFC subsystem not ready, awakening...');
      _showSnackBar('Preparing NFC subsystem...');

      await _wakeUpNFCSubsystem();

      if (!_nfcSubsystemReady) {
        _showSnackBar('❌ NFC subsystem not ready. Please try again.');
        return;
      }
    }

    try {
      // CRITICAL: Force Android to re-register HCE service
      await _forceHCEServiceRegistration();

      // Update cache after NFC subsystem is ready
      await _updateAndroidResponseCache();
      await Future.delayed(const Duration(milliseconds: 200));

      // Now start HCE - subsystem should be ready
      await _channel.invokeMethod('startHCE');

      // Start Firebase POS session with config details
      await PosFirebaseService.startSession(
        cardType: _storedCardType ?? 'UNKNOWN',
        cachedResponseCount: _responseCache.length,
        readAmount: _cardReadAmount,
      );

      setState(() {
        _isHCEActive = true;
        _visaAIDSelected = false;
        _deactivationPrevented = false;
        _currentSequence = _isMasterCard
            ? 'MasterCard Mode - Ready for POS interaction...'
            : _isRupayCard
                ? 'RuPay Mode - Ready for POS (deactivation protection will activate after PPSE)...'
                : 'Visa Mode - Ready for POS interaction...';
      });

      debugPrint(
          '🚀 ${_isMasterCard ? 'MasterCard' : _isRupayCard ? 'RuPay' : 'Visa'} HCE started with active NFC subsystem');

      _showSnackBar(_isMasterCard
          ? '🚀 MasterCard HCE started - Standard mode'
          : _isRupayCard
              ? '🔒 RuPay HCE started - Protection activates after PPSE'
              : '🚀 Visa HCE started - Standard mode');
    } catch (e) {
      debugPrint('❌ HCE start failed: $e');
      PosFirebaseService.logError(
        step: 'HCE_START',
        message: 'Failed to start HCE',
        detail: e.toString(),
      );
      _showSnackBar('Error starting HCE: ${e.toString()}');
    }
  }

  Future<void> _stopHCE() async {
    if (_deactivationPrevented) {
      _showSnackBar('⚠️ Cannot stop HCE - Deactivation protection is active');
      return;
    }

    try {
      await _channel.invokeMethod('stopHCE');
      setState(() {
        _isHCEActive = false;
        _visaAIDSelected = false;
        _deactivationPrevented = false;
        _currentSequence = 'Stopped - Not listening for commands';
      });
      _showSnackBar('HCE stopped');
    } on PlatformException catch (e) {
      _showSnackBar('Error stopping HCE: ${e.message}');
    }
  }

  Future<void> _forceHCEServiceRegistration() async {
    try {
      debugPrint('📝 Forcing HCE service registration...');

      // This forces Android to recognize and register the HCE service
      await _channel.invokeMethod('forceHCERegistration', {
        'cardType': _storedCardType,
        'responseCount': _storedResponses.length,
      });

      debugPrint('✅ HCE service registration forced');
    } catch (e) {
      debugPrint('⚠️ HCE registration warning: $e');
      // Continue even if this fails
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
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
            _buildVirtualCard(),
            const SizedBox(height: 16),
            _buildInteractionsLog(),
          ],
        ),
      ),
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
        if (_isHCESupported) {
          _enableHCE();
        } else {
          _showSnackBar('HCE not supported on this device');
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

  Widget _buildInteractionsLog() {
    if (_interactions.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Icon(Icons.point_of_sale, size: 48, color: Colors.grey.shade400),
              const SizedBox(height: 8),
              Text(
                _isHCEActive
                    ? 'Waiting for POS commands...'
                    : 'Tap the card above to start HCE',
                style: const TextStyle(color: Colors.grey),
              ),
              if (_currentSequence.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _currentSequence,
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final errorCount = _interactions.where((i) => !i.isMatched).length;
    final successCount = _interactions.where((i) => i.isMatched).length;

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'POS Interactions (${_interactions.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.green.shade50,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '$successCount OK',
                        style: TextStyle(
                            fontSize: 11,
                            color: Colors.green.shade700,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (errorCount > 0) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '$errorCount ERR',
                          style: TextStyle(
                              fontSize: 11,
                              color: Colors.red.shade700,
                              fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () => setState(() => _interactions.clear()),
                      child: const Icon(Icons.clear_all,
                          size: 20, color: Colors.grey),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_currentSequence.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                _currentSequence,
                style: const TextStyle(color: Colors.grey, fontSize: 11),
              ),
            ),
          const Divider(),
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _interactions.length > 50 ? 50 : _interactions.length,
            itemBuilder: (context, index) {
              final interaction = _interactions[index];
              final isError = !interaction.isMatched;
              final cmdPreview = interaction.receivedCommand.length > 20
                  ? '${interaction.receivedCommand.substring(0, 20)}...'
                  : interaction.receivedCommand;

              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                decoration: BoxDecoration(
                  color: isError
                      ? Colors.red.shade50
                      : (index.isEven ? Colors.grey.shade50 : null),
                  border: isError
                      ? Border(
                          left: BorderSide(
                              color: Colors.red.shade400, width: 3))
                      : null,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          isError ? Icons.error_outline : Icons.check_circle,
                          size: 14,
                          color: isError ? Colors.red : Colors.green,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            interaction.commandDescription,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isError
                                  ? Colors.red.shade700
                                  : Colors.black87,
                            ),
                          ),
                        ),
                        Text(
                          '${interaction.sentResponse.length ~/ 2}B',
                          style: const TextStyle(
                              fontSize: 10, color: Colors.grey),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'CMD: $cmdPreview',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 10,
                        color: isError
                            ? Colors.red.shade400
                            : Colors.grey.shade600,
                      ),
                    ),
                    if (isError)
                      Text(
                        'RSP: ${interaction.sentResponse} (No match)',
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 10,
                          color: Colors.red.shade400,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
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
}
