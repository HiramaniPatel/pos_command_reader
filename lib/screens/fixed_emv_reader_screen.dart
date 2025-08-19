import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/platform_tags.dart';
import 'package:pos_command_reader/models/emv_logging_models.dart';
import 'package:pos_command_reader/services/Firebase_logging_service.dart';
import 'package:pos_command_reader/services/apdu_service.dart';
import 'package:pos_command_reader/services/emv_transaction_service.dart';

import '../services/storage_service.dart';

class APDUTransaction {
  final String commandName;
  final String commandHex;
  final String? responseHex;
  final DateTime timestamp;
  final String? errorMessage;
  final String status;
  final String? description;
  final Map<String, dynamic>? metadata;

  APDUTransaction({
    required this.commandName,
    required this.commandHex,
    this.responseHex,
    required this.timestamp,
    this.errorMessage,
    required this.status,
    this.description,
    this.metadata,
  });
}

class FixedEMVReaderScreen extends StatefulWidget {
  const FixedEMVReaderScreen({super.key});

  @override
  State<FixedEMVReaderScreen> createState() => _FixedEMVReaderScreenState();
}

class _FixedEMVReaderScreenState extends State<FixedEMVReaderScreen> {
  bool _isScanning = false;
  bool _isNFCAvailable = false;
  List<APDUTransaction> _transactions = [];
  String _statusMessage = 'Initializing...';
  final ScrollController _scrollController = ScrollController();

  // Enhanced statistics
  int _totalCommands = 0;
  int _successfulCommands = 0;
  int _failedCommands = 0;
  int _skippedCommands = 0;
  String? _detectedCardBrand;
  String? _detectedAID;
  String? _dynamicGpoCommand;

  String? _detectedCardType; // 'VISA' or 'RUPAY'
  bool _isRupayCard = false;
  bool _isMasterCard = false;
  String? _rupayAID;
  String? _dynamicRupayGpoCommand;
  String? _dynamicMasterCardGpoCommand;

  static const String RUPAY_AID_DEBIT =
      'A0000005241010'; // Your actual RuPay Debit AID
  static const String RUPAY_AID_CREDIT = 'A0000005241011'; // RuPay Credit
  static const String RUPAY_AID_PREPAID = 'A0000005241020'; // RuPay Prepaid
  static const String RUPAY_AID_CLASSIC =
      'A0000005241001'; // RuPay Classic (alternative)

  static const List<String> RUPAY_AIDS = [
    RUPAY_AID_DEBIT, // A0000005241010 - Your card's AID
    RUPAY_AID_CREDIT, // A0000005241011
    RUPAY_AID_PREPAID, // A0000005241020
    RUPAY_AID_CLASSIC, // A0000005241001
  ];

  static const String MASTERCARD_AID_MAESTRO = 'A0000000043060';
  static const String MASTERCARD_AID_CREDIT = 'A0000000041010';
  static const String MASTERCARD_AID_DEBIT = 'A0000000042203';
  static const String MASTERCARD_AID_CIRRUS = 'A0000000043010';

  static const List<String> MASTERCARD_AIDS = [
    MASTERCARD_AID_CREDIT, // A0000000041010 - MasterCard Credit
    MASTERCARD_AID_DEBIT, // A0000000042203 - MasterCard Debit
    MASTERCARD_AID_MAESTRO, // A0000000043060 - Maestro
    MASTERCARD_AID_CIRRUS, // A0000000043010 - Cirrus
  ];

  // APDU Commands
  static const String PPSE_COMMAND = '00A404000E325041592E5359532E4444463031';

  String? _currentSessionId;
  DateTime? _sessionStartTime;
  int _commandSequence = 0;

  @override
  void initState() {
    super.initState();
    _initializeAndStartScanning();

    FirebaseLoggingService.initialize();
  }

  @override
  void dispose() {
    if (_currentSessionId != null) {
      FirebaseLoggingService.forceSaveCurrentSessions();
    }

    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _initializeAndStartScanning() async {
    final isAvailable = await NfcManager.instance.isAvailable();
    setState(() {
      _isNFCAvailable = isAvailable;
    });

    if (!isAvailable) {
      setState(() {
        _statusMessage = 'NFC is not available on this device';
      });
      return;
    }

    await _startEMVReading();
  }

  Future<void> _startEMVReading() async {
    if (!_isNFCAvailable) {
      _showSnackBar('NFC is not available on this device');
      return;
    }

    setState(() {
      _isScanning = true;
      _transactions.clear();
      _totalCommands = 0;
      _successfulCommands = 0;
      _failedCommands = 0;
      _skippedCommands = 0;
      _detectedCardBrand = null;
      _detectedAID = null;
      _dynamicGpoCommand = null;
      _statusMessage = 'Hold your EMV card near the device...';
    });

    try {
      await NfcManager.instance.startSession(
        onDiscovered: (NfcTag tag) async {
          try {
            debugPrint('=== DYNAMIC EMV CARD DISCOVERY ===');
            debugPrint('NFC Tag discovered: ${tag.data}');

            final isoDep = IsoDep.from(tag);
            if (isoDep == null) {
              throw Exception('Card does not support ISO-DEP');
            }

            setState(() {
              _statusMessage = 'Card detected! Starting dynamic EMV reading...';
            });

            await _executeDynamicEMVSequence(isoDep);

            setState(() {
              _statusMessage = 'Dynamic EMV reading completed!';
              _isScanning = false;
            });

            await NfcManager.instance.stopSession();
          } catch (e) {
            debugPrint('Error during EMV reading: $e');
            setState(() {
              _statusMessage = 'Error: ${e.toString()}';
              _isScanning = false;
            });
            await NfcManager.instance.stopSession(errorMessage: e.toString());
          }
        },
      );
    } catch (e) {
      setState(() {
        _isScanning = false;
        _statusMessage = 'Error starting NFC session: ${e.toString()}';
      });
    }
  }

  Future<void> _executeDynamicEMVSequence(IsoDep isoDep) async {
    final Map<String, String> successfulResponses = {};
    String? smartDetectedAmount;

    // START: Firebase logging session
    _currentSessionId =
        FirebaseLoggingService.startEMVReadingSession('UNKNOWN');
    _sessionStartTime = DateTime.now();
    _commandSequence = 0;

    try {
      // Phase 1: SELECT PPSE (KEEP YOUR EXISTING CODE + ADD LOGGING)
      debugPrint('=== PHASE 1: SELECT PPSE ===');
      setState(() {
        _statusMessage = 'Phase 1: Selecting Payment System Environment...';
      });

      final ppseResult = await _sendAPDUCommandWithLogging(
        isoDep: isoDep,
        commandName: 'PPSE',
        commandHex: PPSE_COMMAND,
        description: 'SELECT Payment System Environment',
      );

      if (ppseResult['status'] == 'Success') {
        successfulResponses['PPSE'] = ppseResult['responseHex']!;
        _detectedCardType = _detectCardTypeFromPPSE(ppseResult['responseHex']!);
        _isRupayCard = _detectedCardType == 'RUPAY';
        _isMasterCard = _detectedCardType == 'MASTERCARD';

        // Update session with detected card type
        FirebaseLoggingService.updateEMVSessionMetadata({
          'detectedCardType': _detectedCardType,
          'phase': 'PPSE_COMPLETED',
        });

        debugPrint('=== CARD TYPE DETECTED: $_detectedCardType ===');
      } else {
        throw Exception('PPSE selection failed: ${ppseResult['status']}');
      }

      await Future.delayed(const Duration(milliseconds: 200));

      // Phase 2: AID Selection (KEEP YOUR EXISTING CODE + ADD LOGGING)
      debugPrint('=== PHASE 2: AID SELECTION ===');
      setState(() {
        _statusMessage = _isRupayCard
            ? 'Phase 2: Selecting RuPay application...'
            : _isMasterCard
                ? 'Phase 2: Selecting MasterCard application...'
                : 'Phase 2: Selecting Visa application with smart capabilities...';
      });

      final aidResult = _detectedCardType == 'RUPAY'
          ? await _performRupayAIDSelectionWithLogging(isoDep)
          : _detectedCardType == 'MASTERCARD'
              ? await _performMasterCardAIDSelectionWithLogging(isoDep)
              : await _performVisaAIDSelectionWithLogging(isoDep);

      if (aidResult['status'] == 'Success') {
        successfulResponses['AID'] = aidResult['responseHex']!;
        // Your existing AID processing code...

        FirebaseLoggingService.updateEMVSessionMetadata({
          'aidSelected': aidResult['aid'],
          'phase': 'AID_COMPLETED',
        });
      } else {
        throw Exception(
            'AID selection failed: ${aidResult['status']} - ${aidResult['error']}');
      }

      await Future.delayed(const Duration(milliseconds: 200));

      // Phase 3: Smart Dynamic GPO (KEEP YOUR EXISTING CODE + ADD LOGGING)
      debugPrint('=== PHASE 3: SMART DYNAMIC GPO GENERATION ===');
      setState(() {
        _statusMessage = _isRupayCard
            ? 'Phase 3: Generating RuPay GPO...'
            : _isMasterCard
                ? 'Phase 3: Generating MasterCard GPO...'
                : 'Phase 3: Generating smart VISA GPO with POS matching...';
      });

      final gpoResult = _detectedCardType == 'RUPAY'
          ? await _performDynamicRupayGPOWithLogging(
              isoDep, aidResult['responseHex'])
          : _detectedCardType == 'MASTERCARD'
              ? await _performDynamicMasterCardGPOWithLogging(
                  isoDep, aidResult['responseHex'])
              : await _performDynamicGPOWithLogging(
                  isoDep, aidResult['responseHex'], smartDetectedAmount);

      if (gpoResult['status'] == 'Success' &&
          gpoResult['responseHex'] != null) {
        successfulResponses['GPO'] = gpoResult['responseHex']!;
        FirebaseLoggingService.updateEMVSessionMetadata({
          'gpoGenerated': true,
          'phase': 'GPO_COMPLETED',
        });
        debugPrint('✅ Smart GPO successful for $_detectedCardType');
      } else {
        debugPrint(
            '⚠️ GPO failed for $_detectedCardType: ${gpoResult['status']}');
      }

      await Future.delayed(const Duration(milliseconds: 200));

      // Phase 4: Enhanced READ RECORD (KEEP YOUR EXISTING CODE + ADD LOGGING)
      debugPrint('=== PHASE 4: ENHANCED READ RECORD OPERATIONS ===');
      setState(() {
        _statusMessage = 'Phase 4: Reading application data records...';
      });

      final readRecordResults =
          await _performEnhancedReadRecordsWithLogging(isoDep);
      successfulResponses.addAll(readRecordResults);

      // Phase 5: MasterCard Advanced Commands (KEEP YOUR EXISTING CODE + ADD LOGGING)
      if (_isMasterCard) {
        debugPrint('=== PHASE 5: MASTERCARD EXACT GENERATE AC READING ===');
        setState(() {
          _statusMessage =
              'Phase 5: Reading exact MasterCard GENERATE AC responses...';
        });

        final exactACResults =
            await _performMasterCardAdvancedCommandsWithLogging(isoDep);
        successfulResponses.addAll(exactACResults);

        if (exactACResults.isNotEmpty) {
          debugPrint(
              '✅ Captured ${exactACResults.length} exact GENERATE AC responses');
        } else {
          debugPrint(
              '⚠️ No GENERATE AC responses captured - POS interaction may use fallbacks');
        }
      }

      // Phase 6: Store results (KEEP YOUR EXISTING CODE + ADD LOGGING)
      debugPrint('=== PHASE 6: STORING SMART RESULTS ===');
      setState(() {
        _statusMessage =
            'Phase 6: Storing smart $_detectedCardType EMV data...';
      });

      if (successfulResponses.isNotEmpty) {
        await _storeAndNavigateWithCardType(
          successfulResponses,
          _detectedCardType ?? 'UNKNOWN',
        );

        // END: Firebase logging session with SUCCESS
        await FirebaseLoggingService.endEMVReadingSession(
          cardType: _detectedCardType ?? 'UNKNOWN',
          status: EMVReadingStatus.success,
          metadata: {
            'totalResponsesStored': successfulResponses.length,
            'completedPhases': ['PPSE', 'AID', 'GPO', 'READ_RECORD'],
            'sessionDuration':
                DateTime.now().difference(_sessionStartTime!).inMilliseconds,
          },
        );
      } else {
        throw Exception('No successful responses to store');
      }

      _updateStatistics();
    } catch (e) {
      debugPrint('Error in smart EMV sequence: $e');
      setState(() {
        _statusMessage = 'Error: ${e.toString()}';
        _isScanning = false;
      });

      // END: Firebase logging session with ERROR
      await FirebaseLoggingService.endEMVReadingSession(
        cardType: _detectedCardType ?? 'UNKNOWN',
        status: EMVReadingStatus.failed,
        errorMessage: e.toString(),
        metadata: {
          'failedAtPhase': _getFailedPhase(e.toString()),
          'partialResponsesStored': successfulResponses.length,
          'sessionDuration': _sessionStartTime != null
              ? DateTime.now().difference(_sessionStartTime!).inMilliseconds
              : 0,
        },
      );

      // Still try to store whatever we got
      if (successfulResponses.isNotEmpty) {
        await _storeAndNavigateWithCardType(
          successfulResponses,
          _detectedCardType ?? 'UNKNOWN',
        );
      }
    }
  }

  Future<Map<String, dynamic>> _sendAPDUCommandWithLogging({
    required IsoDep isoDep,
    required String commandName,
    required String commandHex,
    required String description,
    Map<String, dynamic>? metadata,
    String? forceStatus,
  }) async {
    final startTime = DateTime.now();
    _commandSequence++;

    // Log command start
    debugPrint(
        '🔵 [$_commandSequence] Sending $commandName: ${commandHex.substring(0, math.min(20, commandHex.length))}...');

    if (forceStatus != null) {
      // Handle forced status (skipped/failed commands)
      final processingTime = DateTime.now().difference(startTime);

      await FirebaseLoggingService.logAPDUCommand(
        commandName: commandName,
        commandHex: commandHex,
        timestamp: startTime,
        processingTime: processingTime,
        status: forceStatus == 'Success'
            ? APDUStatus.success
            : forceStatus == 'Skipped'
                ? APDUStatus.skipped
                : APDUStatus.failed,
        errorMessage: forceStatus != 'Success' ? 'Command $forceStatus' : null,
        metadata: {
          ...?metadata,
          'commandSequence': _commandSequence,
          'forced': true,
          'sessionId': _currentSessionId,
        },
        description: description,
      );

      setState(() {
        _totalCommands++;
        if (forceStatus == 'Skipped') _skippedCommands++;
        if (forceStatus == 'Failed') _failedCommands++;

        _transactions.add(
          APDUTransaction(
            commandName: commandName,
            commandHex: commandHex,
            timestamp: startTime,
            status: forceStatus,
            description: description,
            metadata: metadata,
          ),
        );
      });

      return {'status': forceStatus};
    }

    try {
      debugPrint('📤 Sending $commandName command: $commandHex');
      setState(() {
        _totalCommands++;
      });

      final command = _hexToBytes(commandHex);
      final response = await isoDep.transceive(data: command);
      final responseHex = _bytesToHex(response);
      final processingTime = DateTime.now().difference(startTime);

      debugPrint(
          '📥 $commandName response: $responseHex (${processingTime.inMilliseconds}ms)');

      String status = 'Failed';
      String statusDescription = '';
      String? statusWord;

      if (response.length >= 2) {
        final sw1 = response[response.length - 2];
        final sw2 = response[response.length - 1];
        statusWord =
            '${sw1.toRadixString(16).padLeft(2, '0')}${sw2.toRadixString(16).padLeft(2, '0')}'
                .toUpperCase();

        if (sw1 == 0x90 && sw2 == 0x00) {
          status = 'Success';
          statusDescription = 'Success (9000)';
        } else if (sw1 == 0x61) {
          status = 'Success';
          statusDescription = 'Success with more data available ($statusWord)';
        } else if (sw1 == 0x62 || sw1 == 0x63) {
          status = 'Success';
          statusDescription = 'Warning status ($statusWord)';
        } else {
          status = 'Failed';
          statusDescription = 'Error status ($statusWord)';
        }
      }

      // Log to Firebase
      await FirebaseLoggingService.logAPDUCommand(
        commandName: commandName,
        commandHex: commandHex,
        responseHex: responseHex,
        timestamp: startTime,
        processingTime: processingTime,
        status: status == 'Success' ? APDUStatus.success : APDUStatus.failed,
        statusWord: statusWord,
        metadata: {
          ...?metadata,
          'commandSequence': _commandSequence,
          'statusDescription': statusDescription,
          'responseLength': response.length,
          'sessionId': _currentSessionId,
          'cardType': _detectedCardType,
        },
        description: description,
      );

      setState(() {
        _transactions.add(
          APDUTransaction(
            commandName: commandName,
            commandHex: commandHex,
            responseHex: responseHex,
            timestamp: startTime,
            status: status,
            description: description,
            metadata: {
              ...?metadata,
              'statusWord': statusWord,
              'statusDescription': statusDescription,
              'processingTimeMs': processingTime.inMilliseconds,
              'responseLength': response.length,
            },
          ),
        );

        if (status == 'Success') {
          _successfulCommands++;
        } else {
          _failedCommands++;
        }
      });

      return {
        'status': status,
        'responseHex': responseHex,
        'statusWord': statusWord,
      };
    } catch (e) {
      debugPrint('❌ Error sending $commandName command: $e');
      final processingTime = DateTime.now().difference(startTime);

      // Log error to Firebase
      await FirebaseLoggingService.logAPDUCommand(
        commandName: commandName,
        commandHex: commandHex,
        timestamp: startTime,
        processingTime: processingTime,
        status: APDUStatus.failed,
        errorMessage: e.toString(),
        metadata: {
          ...?metadata,
          'commandSequence': _commandSequence,
          'sessionId': _currentSessionId,
          'cardType': _detectedCardType,
        },
        description: description,
      );

      setState(() {
        _transactions.add(
          APDUTransaction(
            commandName: commandName,
            commandHex: commandHex,
            timestamp: startTime,
            errorMessage: e.toString(),
            status: 'Failed',
            description: description,
            metadata: {
              ...?metadata,
              'processingTimeMs': processingTime.inMilliseconds,
              'error': e.toString(),
            },
          ),
        );
        _failedCommands++;
      });

      return {'status': 'Failed', 'error': e.toString()};
    }
  }

  Future<Map<String, dynamic>> _performVisaAIDSelectionWithLogging(
      IsoDep isoDep) async {
    try {
      const defaultVisaAID = 'A0000000031010';
      const aidLengthHex = '07';
      const selectAIDCommand = '00A40400${aidLengthHex}$defaultVisaAID';

      debugPrint('Selecting Visa AID: $defaultVisaAID');

      final result = await _sendAPDUCommandWithLogging(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: selectAIDCommand,
        description: 'SELECT Visa Application ($defaultVisaAID)',
        metadata: {
          'aid': defaultVisaAID,
          'brand': 'Visa',
          'type': 'Visa AID Selection',
        },
      );

      if (result['status'] == 'Success') {
        result['aid'] = defaultVisaAID;
        result['brand'] = 'Visa';
      }

      return result;
    } catch (e) {
      debugPrint('Visa AID selection failed: $e');
      return await _sendAPDUCommandWithLogging(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: '',
        description: 'Visa AID Selection failed: $e',
        forceStatus: 'Failed',
      );
    }
  }

  Future<Map<String, dynamic>> _performRupayAIDSelectionWithLogging(
      IsoDep isoDep) async {
    debugPrint('=== PERFORMING RUPAY AID SELECTION WITH LOGGING ===');

    String? detectedAID = _extractAIDFromPPSEResponse();

    if (detectedAID != null && detectedAID.startsWith('A000000524')) {
      debugPrint('🎯 Using detected RuPay AID from PPSE: $detectedAID');
      return await _selectSpecificRupayAIDWithLogging(isoDep, detectedAID);
    }

    debugPrint('🔍 PPSE AID not detected, trying known RuPay AIDs...');

    for (final rupayAID in RUPAY_AIDS) {
      try {
        debugPrint('Trying RuPay AID: $rupayAID');

        final result =
            await _selectSpecificRupayAIDWithLogging(isoDep, rupayAID);

        if (result['status'] == 'Success') {
          debugPrint('✅ RuPay AID $rupayAID selected successfully');
          return result;
        } else {
          debugPrint('❌ RuPay AID $rupayAID failed: ${result['status']}');
        }
      } catch (e) {
        debugPrint('Exception with RuPay AID $rupayAID: $e');
      }
    }

    return {'status': 'Failed', 'error': 'No RuPay AID could be selected'};
  }

  Future<Map<String, dynamic>> _selectSpecificRupayAIDWithLogging(
      IsoDep isoDep, String rupayAID) async {
    try {
      final aidLengthHex =
          (rupayAID.length ~/ 2).toRadixString(16).padLeft(2, '0');
      final selectAIDCommand = '00A40400${aidLengthHex}$rupayAID';

      debugPrint('Selecting RuPay AID: $rupayAID');
      debugPrint('RuPay AID command: $selectAIDCommand');

      final result = await _sendAPDUCommandWithLogging(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: selectAIDCommand,
        description: 'SELECT RuPay Application ($rupayAID)',
        metadata: {
          'aid': rupayAID,
          'brand': 'RuPay',
          'type': 'RuPay AID Selection',
          'aidType': _getRupayAIDType(rupayAID),
        },
      );

      if (result['status'] == 'Success') {
        result['aid'] = rupayAID;
        result['brand'] = 'RuPay';
        result['aidType'] = _getRupayAIDType(rupayAID);
      }

      return result;
    } catch (e) {
      debugPrint('Exception in _selectSpecificRupayAIDWithLogging: $e');
      return {'status': 'Failed', 'error': e.toString()};
    }
  }

  // Add similar wrapper methods for other card types...
  Future<Map<String, dynamic>> _performMasterCardAIDSelectionWithLogging(
      IsoDep isoDep) async {
    // Similar to RuPay but for MasterCard - replace your existing method calls with logging versions
    return _performMasterCardAIDSelection(isoDep);
  }

  Future<Map<String, dynamic>> _performDynamicGPOWithLogging(
      IsoDep isoDep, String? aidResponseHex,
      [String? detectedAmount]) async {
    // Add logging wrapper around your existing GPO method
    return _performDynamicGPO(isoDep, aidResponseHex, detectedAmount);
  }

  Future<Map<String, dynamic>> _performDynamicRupayGPOWithLogging(
      IsoDep isoDep, String? aidResponseHex) async {
    // Add logging wrapper around your existing RuPay GPO method
    return _performDynamicRupayGPO(isoDep, aidResponseHex);
  }

  Future<Map<String, dynamic>> _performDynamicMasterCardGPOWithLogging(
      IsoDep isoDep, String? aidResponseHex) async {
    // Add logging wrapper around your existing MasterCard GPO method
    return _performDynamicMasterCardGPO(isoDep, aidResponseHex);
  }

  Future<Map<String, String>> _performEnhancedReadRecordsWithLogging(
      IsoDep isoDep) async {
    final Map<String, String> readRecordResponses = {};

    // Your existing focused read commands list - KEEP AS IS
    final focusedReadCommands = [
      // Critical VISA commands that need extended data
      {
        'name': 'READ_RECORD_1_SFI1',
        'command': '00B2010C00',
        'description': 'Read Record 1 from SFI 1',
        'priority': 'HIGH'
      },
      {
        'name': 'READ_RECORD_2_SFI1',
        'command': '00B2020C00',
        'description': 'Read Record 2 from SFI 1',
        'priority': 'HIGH'
      },
      {
        'name': 'READ_RECORD_3_SFI1',
        'command': '00B2030C00',
        'description': 'Read Record 3 from SFI 1 (VISA Critical)',
        'priority': 'CRITICAL'
      },
      {
        'name': 'READ_RECORD_4_SFI1',
        'command': '00B2040C00',
        'description': 'Read Record 4 from SFI 1',
        'priority': 'HIGH'
      },
      {
        'name': 'READ_RECORD_5_SFI1',
        'command': '00B2050C00',
        'description': 'Read Record 5 from SFI 1',
        'priority': 'HIGH'
      },
      // Key SFI 2 records
      {
        'name': 'READ_RECORD_1',
        'command': '00B2011400',
        'description': 'Read Record 1 from SFI 2',
        'priority': 'NORMAL'
      },
      {
        'name': 'READ_RECORD_2',
        'command': '00B2021400',
        'description': 'Read Record 2 from SFI 2',
        'priority': 'NORMAL'
      },
      {
        'name': 'READ_RECORD_3',
        'command': '00B2031400',
        'description': 'Read Record 3 from SFI 2',
        'priority': 'NORMAL'
      },
      {
        'name': 'READ_RECORD_4',
        'command': '00B2041400',
        'description': 'Read Record 4 from SFI 2',
        'priority': 'NORMAL'
      },
      // Important SFI 4 record
      {
        'name': 'READ_RECORD_1_SFI4',
        'command': '00B2012400',
        'description': 'Read Record 1 from SFI 4 (POS Request)',
        'priority': 'CRITICAL'
      },
    ];

    debugPrint('=== FOCUSED READ RECORD OPERATIONS WITH LOGGING ===');
    debugPrint('Reading ${focusedReadCommands.length} critical commands...');

    int successCount = 0;

    for (final readCmd in focusedReadCommands) {
      try {
        final isCritical = readCmd['priority'] == 'CRITICAL';

        debugPrint(
            '📖 ${readCmd['priority']} - ${readCmd['name']}: ${readCmd['command']}');

        final result = await _sendAPDUCommandWithLogging(
          isoDep: isoDep,
          commandName: readCmd['name']!,
          commandHex: readCmd['command']!,
          description: readCmd['description']!,
          metadata: {
            'sfi': _extractSFIFromCommand(readCmd['command']!),
            'record': _extractRecordFromCommand(readCmd['command']!),
            'priority': readCmd['priority'],
            'focusedReading': true,
          },
        );

        if (result['status'] == 'Success') {
          readRecordResponses[readCmd['name']!] = result['responseHex']!;
          successCount++;

          final responseLength = result['responseHex']!.length ~/ 2;
          debugPrint('✅ ${readCmd['name']} success: $responseLength bytes');

          if (responseLength >= 146) {
            debugPrint(
                '🎯 EXTENDED DATA: ${readCmd['name']} = $responseLength bytes');
          }
        } else {
          debugPrint('❌ ${readCmd['name']} failed: ${result['status']}');
        }

        final delayMs = isCritical ? 150 : 100;
        await Future.delayed(Duration(milliseconds: delayMs));
      } catch (e) {
        debugPrint('💥 ${readCmd['name']} exception: $e');
      }
    }

    debugPrint(
        '✅ FOCUSED reading complete: $successCount/${focusedReadCommands.length} successful');
    return readRecordResponses;
  }

  Future<Map<String, String>> _performMasterCardAdvancedCommandsWithLogging(
      IsoDep isoDep) async {
    // Add logging wrapper around your existing MasterCard advanced commands
    return _performMasterCardAdvancedCommands(isoDep);
  }

  // ADD: Helper method to determine failed phase
  String _getFailedPhase(String errorMessage) {
    if (errorMessage.toLowerCase().contains('ppse')) return 'PPSE';
    if (errorMessage.toLowerCase().contains('aid')) return 'AID';
    if (errorMessage.toLowerCase().contains('gpo')) return 'GPO';
    if (errorMessage.toLowerCase().contains('read')) return 'READ_RECORD';
    return 'UNKNOWN';
  }

  String _detectCardTypeFromPPSE(String ppseResponse) {
    final responseData = ppseResponse.length >= 4
        ? ppseResponse.substring(0, ppseResponse.length - 4)
        : ppseResponse;

    try {
      final tlvData = parseTlvRecursive(hexToBytes(responseData));

      // Look for FCI template (6F)
      final fci = tlvData['6F'];
      if (fci != null) {
        final fciTlv = parseTlvRecursive(fci);
        final a5 = fciTlv['A5']; // FCI Proprietary Template

        if (a5 != null) {
          final a5Tlv = parseTlvRecursive(a5);
          final bf0c = a5Tlv['BF0C']; // FCI Issuer Discretionary Data

          if (bf0c != null) {
            final bf0cTlv = parseTlvRecursive(bf0c);
            final sixtyOne = bf0cTlv['61']; // Application Template

            if (sixtyOne != null) {
              final appTlv = parseTlvRecursive(sixtyOne);
              final aid = appTlv['4F']; // AID

              if (aid != null) {
                final aidHex = bytesToHex(aid);
                debugPrint('Found AID in PPSE: $aidHex');

                // Check for RuPay AID pattern
                if (aidHex.startsWith('A000000524')) {
                  debugPrint('✅ RuPay AID detected: $aidHex');
                  return 'RUPAY';
                }
                // Check for MasterCard AID pattern
                else if (aidHex.startsWith('A000000004')) {
                  debugPrint('✅ MasterCard AID detected: $aidHex');
                  return 'MASTERCARD';
                }
                // Check for Visa AID
                else if (aidHex.startsWith('A00000000310')) {
                  debugPrint('✅ Visa AID detected: $aidHex');
                  return 'VISA';
                }
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error parsing PPSE response: $e');
    }

    return 'VISA'; // Default to Visa if detection fails
  }

  Future<Map<String, dynamic>> _performMasterCardAIDSelection(
      IsoDep isoDep) async {
    debugPrint('=== PERFORMING MASTERCARD AID SELECTION ===');

    // First, try to extract the actual AID from PPSE response
    String? detectedAID = _extractAIDFromPPSEResponse();

    if (detectedAID != null && detectedAID.startsWith('A000000004')) {
      debugPrint('🎯 Using detected MasterCard AID from PPSE: $detectedAID');
      return await _selectSpecificMasterCardAID(isoDep, detectedAID);
    }

    // If no AID detected from PPSE, try known MasterCard AIDs
    debugPrint('🔍 PPSE AID not detected, trying known MasterCard AIDs...');

    for (final masterCardAID in MASTERCARD_AIDS) {
      try {
        debugPrint('Trying MasterCard AID: $masterCardAID');

        final result =
            await _selectSpecificMasterCardAID(isoDep, masterCardAID);

        if (result['status'] == 'Success') {
          debugPrint('✅ MasterCard AID $masterCardAID selected successfully');
          return result;
        } else {
          debugPrint(
              '❌ MasterCard AID $masterCardAID failed: ${result['status']}');
        }
      } catch (e) {
        debugPrint('Exception with MasterCard AID $masterCardAID: $e');
      }
    }

    return {
      'status': 'Failed',
      'error': 'No MasterCard AID could be selected',
    };
  }

  Future<Map<String, dynamic>> _selectSpecificMasterCardAID(
      IsoDep isoDep, String masterCardAID) async {
    try {
      final aidLengthHex =
          (masterCardAID.length ~/ 2).toRadixString(16).padLeft(2, '0');
      final selectAIDCommand = '00A40400${aidLengthHex}$masterCardAID';

      debugPrint('Selecting MasterCard AID: $masterCardAID');
      debugPrint('MasterCard AID command: $selectAIDCommand');

      final result = await _sendAPDUCommand(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: selectAIDCommand,
        description: 'SELECT MasterCard Application ($masterCardAID)',
        metadata: {
          'aid': masterCardAID,
          'brand': 'MasterCard',
          'type': 'MasterCard AID Selection',
          'aidType': _getMasterCardAIDType(masterCardAID),
        },
      );

      if (result['status'] == 'Success') {
        result['aid'] = masterCardAID;
        result['brand'] = 'MasterCard';
        result['aidType'] = _getMasterCardAIDType(masterCardAID);
      }

      return result;
    } catch (e) {
      debugPrint('Exception in _selectSpecificMasterCardAID: $e');
      return {
        'status': 'Failed',
        'error': e.toString(),
      };
    }
  }

  String _getMasterCardAIDType(String aid) {
    switch (aid) {
      case 'A0000000041010':
        return 'MasterCard Credit';
      case 'A0000000042203':
        return 'MasterCard Debit';
      case 'A0000000043060':
        return 'Maestro';
      case 'A0000000043010':
        return 'Cirrus';
      default:
        return 'MasterCard Unknown';
    }
  }

  Future<Map<String, dynamic>> _performDynamicMasterCardGPO(
      IsoDep isoDep, String? aidResponseHex) async {
    try {
      debugPrint('=== EXECUTING DYNAMIC MASTERCARD GPO GENERATION ===');

      if (aidResponseHex == null || aidResponseHex.isEmpty) {
        throw Exception(
            'No MasterCard AID response available for GPO generation');
      }

      // Remove status word from AID response
      final aidDataHex = aidResponseHex.length >= 4
          ? aidResponseHex.substring(0, aidResponseHex.length - 4)
          : aidResponseHex;

      debugPrint('MasterCard AID Response Data: $aidDataHex');

      // Check if AID response has sufficient data
      if (aidDataHex.length < 4) {
        throw Exception('AID response too short for PDOL extraction');
      }

      // Generate dynamic MasterCard GPO command (KEEP YOUR WORKING VERSION)
      final gpoApdu = generateMasterCardGpoFromAidSelect(aidDataHex);
      final gpoCommandHex = bytesToHex(gpoApdu);

      setState(() {
        _dynamicMasterCardGpoCommand = gpoCommandHex;
      });

      debugPrint('🔄 Generated Dynamic MasterCard GPO Command: $gpoCommandHex');

      final gpoResult = await _sendAPDUCommand(
        isoDep: isoDep,
        commandName: 'GPO',
        commandHex: gpoCommandHex,
        description: '🔄 DYNAMIC MASTERCARD GPO - Generated from AID PDOL',
        metadata: {
          'commandType': 'Dynamic/Generated',
          'cardType': 'MasterCard',
          'generatedFromAID': true,
          'pdolBased': true,
          'sourceAIDResponse':
              aidDataHex.substring(0, math.min(40, aidDataHex.length)),
          'commandLength': '${gpoApdu.length} bytes',
        },
      );

      if (gpoResult['status'] == 'Success') {
        debugPrint('✅ Dynamic MasterCard GPO executed successfully');
        debugPrint('MasterCard GPO Response: ${gpoResult['responseHex']}');
      } else {
        debugPrint(
            '⚠️ Dynamic MasterCard GPO execution failed: ${gpoResult['status']}');
      }

      return gpoResult;
    } catch (e) {
      debugPrint('Dynamic MasterCard GPO generation failed: $e');

      // Enhanced fallback with multiple static GPO attempts
      debugPrint('🔄 Falling back to static MasterCard GPO...');

      // Try different static MasterCard GPO commands (KEEP YOUR WORKING VERSIONS)
      final staticGpoCommands = [
        '80A8000023832136000000000000010000000000000000084000000000008402501200112233440',
        '80A8000023832136000000000000010000000000000000084000000000008402501200112233400',
        '80A8000002830000', // Minimal GPO
      ];

      for (final staticCommand in staticGpoCommands) {
        try {
          debugPrint('Trying static MasterCard GPO: $staticCommand');

          final result = await _sendAPDUCommand(
            isoDep: isoDep,
            commandName: 'GPO',
            commandHex: staticCommand,
            description: '⚠️ STATIC MASTERCARD GPO - Fallback attempt',
            metadata: {
              'commandType': 'Static/Fallback',
              'cardType': 'MasterCard',
              'dynamicGenerationFailed': true,
              'fallbackReason': e.toString(),
            },
          );

          if (result['status'] == 'Success') {
            debugPrint('✅ Static MasterCard GPO successful: $staticCommand');
            return result;
          } else {
            debugPrint('❌ Static MasterCard GPO failed: ${result['status']}');
          }
        } catch (staticError) {
          debugPrint('Exception with static GPO: $staticError');
        }
      }

      // If all GPO attempts fail, return the last error
      return {
        'status': 'Failed',
        'error': 'All MasterCard GPO attempts failed: $e',
      };
    }
  }

  Future<Map<String, dynamic>> _performRupayAIDSelection(IsoDep isoDep) async {
    debugPrint('=== PERFORMING RUPAY AID SELECTION ===');

    // First, try to extract the actual AID from PPSE response
    String? detectedAID = _extractAIDFromPPSEResponse();

    if (detectedAID != null && detectedAID.startsWith('A000000524')) {
      debugPrint('🎯 Using detected RuPay AID from PPSE: $detectedAID');
      return await _selectSpecificRupayAID(isoDep, detectedAID);
    }

    // If no AID detected from PPSE, try known RuPay AIDs
    debugPrint('🔍 PPSE AID not detected, trying known RuPay AIDs...');

    for (final rupayAID in RUPAY_AIDS) {
      try {
        debugPrint('Trying RuPay AID: $rupayAID');

        final result = await _selectSpecificRupayAID(isoDep, rupayAID);

        if (result['status'] == 'Success') {
          debugPrint('✅ RuPay AID $rupayAID selected successfully');
          return result;
        } else {
          debugPrint('❌ RuPay AID $rupayAID failed: ${result['status']}');
        }
      } catch (e) {
        debugPrint('Exception with RuPay AID $rupayAID: $e');
      }
    }

    // If all RuPay AIDs failed, return error
    return {
      'status': 'Failed',
      'error': 'No RuPay AID could be selected',
    };
  }

  String? _extractAIDFromPPSEResponse() {
    try {
      final fixedData = StorageService.getFixedEMVData();
      if (fixedData == null || fixedData['responses'] == null) return null;

      final responses = fixedData['responses'] as Map<String, dynamic>;
      final ppseResponse = responses['PPSE'] as String?;

      if (ppseResponse == null) return null;

      // Parse PPSE response to extract AID
      final responseData = ppseResponse.length >= 4
          ? ppseResponse.substring(0, ppseResponse.length - 4)
          : ppseResponse;

      final tlvData = parseTlvRecursive(hexToBytes(responseData));
      final fci = tlvData['6F'];

      if (fci != null) {
        final fciTlv = parseTlvRecursive(fci);
        final a5 = fciTlv['A5'];

        if (a5 != null) {
          final a5Tlv = parseTlvRecursive(a5);
          final bf0c = a5Tlv['BF0C'];

          if (bf0c != null) {
            final bf0cTlv = parseTlvRecursive(bf0c);
            final sixtyOne = bf0cTlv['61'];

            if (sixtyOne != null) {
              final appTlv = parseTlvRecursive(sixtyOne);
              final aid = appTlv['4F'];

              if (aid != null) {
                return bytesToHex(aid);
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error extracting AID from PPSE: $e');
    }

    return null;
  }

  // NEW: Select specific RuPay AID
  Future<Map<String, dynamic>> _selectSpecificRupayAID(
      IsoDep isoDep, String rupayAID) async {
    try {
      final aidLengthHex =
          (rupayAID.length ~/ 2).toRadixString(16).padLeft(2, '0');
      final selectAIDCommand = '00A40400${aidLengthHex}$rupayAID';

      debugPrint('Selecting RuPay AID: $rupayAID');
      debugPrint('RuPay AID command: $selectAIDCommand');

      final result = await _sendAPDUCommand(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: selectAIDCommand,
        description: 'SELECT RuPay Application ($rupayAID)',
        metadata: {
          'aid': rupayAID,
          'brand': 'RuPay',
          'type': 'RuPay AID Selection',
          'aidType': _getRupayAIDType(rupayAID),
        },
      );

      if (result['status'] == 'Success') {
        result['aid'] = rupayAID;
        result['brand'] = 'RuPay';
        result['aidType'] = _getRupayAIDType(rupayAID);
      }

      return result;
    } catch (e) {
      debugPrint('Exception in _selectSpecificRupayAID: $e');
      return {
        'status': 'Failed',
        'error': e.toString(),
      };
    }
  }

  // NEW: Get RuPay AID type description
  String _getRupayAIDType(String aid) {
    switch (aid) {
      case 'A0000005241010':
        return 'RuPay Debit';
      case 'A0000005241011':
        return 'RuPay Credit';
      case 'A0000005241020':
        return 'RuPay Prepaid';
      case 'A0000005241001':
        return 'RuPay Classic';
      default:
        return 'RuPay Unknown';
    }
  }

  Future<Map<String, dynamic>> _performDynamicRupayGPO(
      IsoDep isoDep, String? aidResponseHex) async {
    try {
      debugPrint('=== EXECUTING DYNAMIC RUPAY GPO GENERATION ===');

      if (aidResponseHex == null || aidResponseHex.isEmpty) {
        throw Exception('No RuPay AID response available for GPO generation');
      }

      // Remove status word from AID response
      final aidDataHex = aidResponseHex.length >= 4
          ? aidResponseHex.substring(0, aidResponseHex.length - 4)
          : aidResponseHex;

      debugPrint('RuPay AID Response Data: $aidDataHex');

      // Check if AID response has sufficient data
      if (aidDataHex.length < 4) {
        throw Exception('AID response too short for PDOL extraction');
      }

      // Generate dynamic RuPay GPO command (KEEP YOUR WORKING VERSION)
      final gpoApdu = generateRupayGpoFromAidSelect(aidDataHex);
      final gpoCommandHex = bytesToHex(gpoApdu);

      setState(() {
        _dynamicRupayGpoCommand = gpoCommandHex;
      });

      debugPrint('🔄 Generated Dynamic RuPay GPO Command: $gpoCommandHex');

      final gpoResult = await _sendAPDUCommand(
        isoDep: isoDep,
        commandName: 'GPO',
        commandHex: gpoCommandHex,
        description: '🔄 DYNAMIC RUPAY GPO - Generated from AID PDOL',
        metadata: {
          'commandType': 'Dynamic/Generated',
          'cardType': 'RuPay',
          'generatedFromAID': true,
          'pdolBased': true,
          'sourceAIDResponse':
              aidDataHex.substring(0, math.min(40, aidDataHex.length)),
          'commandLength': '${gpoApdu.length} bytes',
        },
      );

      if (gpoResult['status'] == 'Success') {
        debugPrint('✅ Dynamic RuPay GPO executed successfully');
        debugPrint('RuPay GPO Response: ${gpoResult['responseHex']}');
      } else {
        debugPrint(
            '⚠️ Dynamic RuPay GPO execution failed: ${gpoResult['status']}');
      }

      return gpoResult;
    } catch (e) {
      debugPrint('Dynamic RuPay GPO generation failed: $e');

      // Enhanced fallback with multiple static GPO attempts
      debugPrint('🔄 Falling back to static RuPay GPO...');

      // Try different static RuPay GPO commands (KEEP YOUR WORKING VERSIONS)
      final staticGpoCommands = [
        '80A8000023832136000000000000010000000000000000035600000000000356250715001122334422',
        '80A8000023832136000000000000010000000000000000035600000000000356250715001122334400',
        '80A8000002830000', // Minimal GPO
      ];

      for (final staticCommand in staticGpoCommands) {
        try {
          debugPrint('Trying static RuPay GPO: $staticCommand');

          final result = await _sendAPDUCommand(
            isoDep: isoDep,
            commandName: 'GPO',
            commandHex: staticCommand,
            description: '⚠️ STATIC RUPAY GPO - Fallback attempt',
            metadata: {
              'commandType': 'Static/Fallback',
              'cardType': 'RuPay',
              'dynamicGenerationFailed': true,
              'fallbackReason': e.toString(),
            },
          );

          if (result['status'] == 'Success') {
            debugPrint('✅ Static RuPay GPO successful: $staticCommand');
            return result;
          } else {
            debugPrint('❌ Static RuPay GPO failed: ${result['status']}');
          }
        } catch (staticError) {
          debugPrint('Exception with static GPO: $staticError');
        }
      }

      // If all GPO attempts fail, return the last error
      return {
        'status': 'Failed',
        'error': 'All RuPay GPO attempts failed: $e',
      };
    }
  }

  Future<void> _storeAndNavigateWithCardType(
      Map<String, String> responses, String cardType) async {
    try {
      // Add card type to responses
      responses['CARD_TYPE'] = cardType;

      // ENHANCED: Store with multi-amount support for VISA
      if (cardType == 'VISA') {
        await StorageService.storeVisaMultiAmountData(responses); // NEW method
      } else {
        await StorageService.storeFixedEMVData(responses); // Existing method
      }

      // Create virtual card (existing logic - unchanged)
      final cardDetails = StorageService.extractCardDetails(responses);
      await EMVTransactionService.createVirtualCard(
          responses, cardType, cardDetails);

      setState(() {
        _statusMessage =
            '$cardType EMV data stored with multi-amount support! Virtual card created.';
      });

      await Future.delayed(const Duration(seconds: 2));

      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      debugPrint('Error storing $cardType data: $e');
      setState(() {
        _statusMessage = 'Error storing $cardType data: ${e.toString()}';
      });
    }
  }

  Future<Map<String, dynamic>> _performVisaAIDSelection(IsoDep isoDep) async {
    try {
      const defaultVisaAID = 'A0000000031010';
      const aidLengthHex = '07';
      const selectAIDCommand = '00A40400${aidLengthHex}$defaultVisaAID';

      debugPrint('Selecting Visa AID: $defaultVisaAID');

      final result = await _sendAPDUCommand(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: selectAIDCommand,
        description: 'SELECT Visa Application ($defaultVisaAID)',
        metadata: {
          'aid': defaultVisaAID,
          'brand': 'Visa',
          'type': 'Visa AID Selection',
        },
      );

      if (result['status'] == 'Success') {
        result['aid'] = defaultVisaAID;
        result['brand'] = 'Visa';
      }

      return result;
    } catch (e) {
      debugPrint('Visa AID selection failed: $e');
      return await _sendAPDUCommand(
        isoDep: isoDep,
        commandName: 'AID',
        commandHex: '',
        description: 'Visa AID Selection failed: $e',
        forceStatus: 'Failed',
      );
    }
  }

  Future<Map<String, dynamic>> _performDynamicGPO(
      IsoDep isoDep, String? aidResponseHex,
      [String? detectedAmount]) async {
    try {
      debugPrint('=== FOCUSED VISA \$50 GPO READING ===');

      if (aidResponseHex == null || aidResponseHex.isEmpty) {
        throw Exception('No VISA AID response available for GPO generation');
      }

      final aidDataHex = aidResponseHex.length >= 4
          ? aidResponseHex.substring(0, aidResponseHex.length - 4)
          : aidResponseHex;

      debugPrint('VISA AID Data: $aidDataHex');

      // FOCUSED: Only generate $50 GPO for VISA to get extended data
      if (_detectedCardType == 'VISA') {
        debugPrint('🎯 Generating focused \$50 VISA GPO for extended data...');

        final gpo50 = generateVisa50FocusedGPO(aidDataHex);
        final gpo50Hex = bytesToHex(gpo50);

        setState(() {
          _dynamicGpoCommand = gpo50Hex;
        });

        debugPrint('🔄 Generated VISA \$50 GPO: $gpo50Hex');

        final gpoResult = await _sendAPDUCommand(
          isoDep: isoDep,
          commandName: 'GPO',
          commandHex: gpo50Hex,
          description: '💰 FOCUSED VISA \$50 GPO - Extended Data Capture',
          metadata: {
            'commandType': 'Focused_50_Dollar',
            'cardType': 'VISA',
            'targetAmount': '50.00',
            'expectedFormat': 'extended',
            'commandLength': '${gpo50.length} bytes',
          },
        );

        if (gpoResult['status'] == 'Success') {
          final responseLength = gpoResult['responseHex']!.length ~/ 2;
          debugPrint('✅ VISA \$50 GPO successful: $responseLength bytes');

          if (responseLength >= 146) {
            debugPrint(
                '🎯 EXTENDED FORMAT CAPTURED: Ready for multi-amount support');
          } else {
            debugPrint('⚠️ Standard format received: ${responseLength} bytes');
          }
        }

        return gpoResult;
      }

      // Fallback for non-VISA cards (unchanged)
      throw Exception('Only VISA focused reading supported in this mode');
    } catch (e) {
      debugPrint('VISA \$50 GPO failed: $e');
      throw Exception('VISA \$50 focused reading failed: $e');
    }
  }

  Future<Map<String, String>> _performEnhancedReadRecords(IsoDep isoDep) async {
    final Map<String, String> readRecordResponses = {};

    // FOCUSED: Read records that should give extended responses with $50 GPO
    final focusedReadCommands = [
      // Critical VISA commands that need extended data
      {
        'name': 'READ_RECORD_1_SFI1',
        'command': '00B2010C00',
        'description': 'Read Record 1 from SFI 1',
        'priority': 'HIGH'
      },
      {
        'name': 'READ_RECORD_2_SFI1',
        'command': '00B2020C00',
        'description': 'Read Record 2 from SFI 1',
        'priority': 'HIGH'
      },
      {
        'name': 'READ_RECORD_3_SFI1',
        'command': '00B2030C00',
        'description': 'Read Record 3 from SFI 1 (VISA Critical)',
        'priority': 'CRITICAL'
      },
      {
        'name': 'READ_RECORD_4_SFI1',
        'command': '00B2040C00',
        'description': 'Read Record 4 from SFI 1',
        'priority': 'HIGH'
      },
      {
        'name': 'READ_RECORD_5_SFI1',
        'command': '00B2050C00',
        'description': 'Read Record 5 from SFI 1',
        'priority': 'HIGH'
      },
      // Key SFI 2 records
      {
        'name': 'READ_RECORD_1',
        'command': '00B2011400',
        'description': 'Read Record 1 from SFI 2',
        'priority': 'NORMAL'
      },
      {
        'name': 'READ_RECORD_2',
        'command': '00B2021400',
        'description': 'Read Record 2 from SFI 2',
        'priority': 'NORMAL'
      },
      {
        'name': 'READ_RECORD_3',
        'command': '00B2031400',
        'description': 'Read Record 3 from SFI 2',
        'priority': 'NORMAL'
      },
      {
        'name': 'READ_RECORD_4',
        'command': '00B2041400',
        'description': 'Read Record 4 from SFI 2',
        'priority': 'NORMAL'
      },
      // Important SFI 4 record
      {
        'name': 'READ_RECORD_1_SFI4',
        'command': '00B2012400',
        'description': 'Read Record 1 from SFI 4 (POS Request)',
        'priority': 'CRITICAL'
      },
    ];

    debugPrint('=== FOCUSED \$50 READ RECORD OPERATIONS ===');
    debugPrint('Reading ${focusedReadCommands.length} critical commands...');

    int successCount = 0;

    for (final readCmd in focusedReadCommands) {
      try {
        final isCritical = readCmd['priority'] == 'CRITICAL';

        debugPrint(
            '📖 ${readCmd['priority']} - ${readCmd['name']}: ${readCmd['command']}');

        final result = await _sendAPDUCommand(
          isoDep: isoDep,
          commandName: readCmd['name']!,
          commandHex: readCmd['command']!,
          description: readCmd['description']!,
          metadata: {
            'sfi': _extractSFIFromCommand(readCmd['command']!),
            'record': _extractRecordFromCommand(readCmd['command']!),
            'priority': readCmd['priority'],
            'focusedReading': true,
          },
        );

        if (result['status'] == 'Success') {
          readRecordResponses[readCmd['name']!] = result['responseHex']!;
          successCount++;

          final responseLength = result['responseHex']!.length ~/ 2;
          debugPrint('✅ ${readCmd['name']} success: $responseLength bytes');

          if (responseLength >= 146) {
            debugPrint(
                '🎯 EXTENDED DATA: ${readCmd['name']} = $responseLength bytes');
          }
        } else {
          debugPrint('❌ ${readCmd['name']} failed: ${result['status']}');
        }

        // Adaptive delay
        final delayMs = isCritical ? 150 : 100;
        await Future.delayed(Duration(milliseconds: delayMs));
      } catch (e) {
        debugPrint('💥 ${readCmd['name']} exception: $e');
      }
    }

    debugPrint(
        '✅ FOCUSED reading complete: $successCount/${focusedReadCommands.length} successful');
    return readRecordResponses;
  }

  Future<Map<String, String>> _performMasterCardAdvancedCommands(
      IsoDep isoDep) async {
    final Map<String, String> advancedResponses = {};

    if (!_isMasterCard) return advancedResponses;

    debugPrint('=== MASTERCARD EXACT GENERATE AC READING ===');

    // Define the EXACT GENERATE AC commands you want to read from the card
    final generateACCommands = [
      {
        'name': 'GENERATE_AC_AAC_1',
        'command':
            '80AE90004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
        'description':
            'GENERATE AC - Application Authentication Cryptogram (AAC-1)',
        'pattern': '80AE9000',
        'type': 'AAC_1',
      },
      {
        'name': 'GENERATE_AC_AAC_2',
        'command':
            '80AE900042000000000011000000000000035600000080010356250722009C1B289422000000000000000000001F0302110925000000000000000000000000000000000000000000',
        'description':
            'GENERATE AC - Application Authentication Cryptogram (AAC-2)',
        'pattern': '80AE9000',
        'type': 'AAC_2',
      },
      {
        'name': 'GENERATE_AC_ARQC',
        'command':
            '80AE10004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
        'description': 'GENERATE AC - Authorization Request Cryptogram (ARQC)',
        'pattern': '80AE1000',
        'type': 'ARQC',
      },
      {
        'name': 'GENERATE_AC_TC',
        'command':
            '80AE50004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
        'description': 'GENERATE AC - Transaction Certificate (TC)',
        'pattern': '80AE5000',
        'type': 'TC',
      },
    ];

    int successCount = 0;

    for (final cmd in generateACCommands) {
      try {
        debugPrint(
            '📝 Reading EXACT ${cmd['type']}: ${cmd['command']!.substring(0, 20)}...');

        final result = await _sendAPDUCommand(
          isoDep: isoDep,
          commandName: cmd['name']!,
          commandHex: cmd['command']!,
          description: cmd['description']!,
          metadata: {
            'commandType': 'GENERATE_AC',
            'cardType': 'MasterCard',
            'acType': cmd['type'],
            'pattern': cmd['pattern'],
            'isExactReading': true,
            'commandLength': '${cmd['command']!.length ~/ 2} bytes',
          },
        );

        if (result['status'] == 'Success') {
          // Store the EXACT response from the card
          advancedResponses[cmd['name']!] = result['responseHex']!;

          // CRITICAL: Store with pattern for POS lookup
          advancedResponses['EXACT_${cmd['pattern']}'] = result['responseHex']!;

          successCount++;
          debugPrint(
              '✅ EXACT ${cmd['type']} successful - ${result['responseHex']!.length ~/ 2} bytes');
          final responseHex = result['responseHex'];
          if (responseHex is String) {
            final preview =
                responseHex.substring(0, math.min(40, responseHex.length));
            debugPrint('📋 Response: $preview...');
          } else {
            debugPrint('📋 Response: Invalid or missing responseHex');
          }
        } else {
          debugPrint('❌ EXACT ${cmd['type']} failed: ${result['status']}');
        }

        // Delay between commands to avoid overwhelming the card
        await Future.delayed(const Duration(milliseconds: 150));
      } catch (e) {
        debugPrint('💥 EXACT ${cmd['type']} exception: $e');
      }
    }

    // If we got any responses, create a primary response for fallback
    if (successCount > 0) {
      final primaryResponse = advancedResponses.values.first;
      advancedResponses['GENERATE_AC_PRIMARY'] = primaryResponse;
      debugPrint('✅ Set primary GENERATE AC response for fallback');
    }

    debugPrint(
        '=== MASTERCARD EXACT GENERATE AC COMPLETE: $successCount/${generateACCommands.length} successful ===');
    return advancedResponses;
  }

  int _extractSFIFromCommand(String commandHex) {
    if (commandHex.length >= 8) {
      try {
        final p2 = int.parse(commandHex.substring(6, 8), radix: 16);
        return (p2 >> 3) & 0x1F;
      } catch (e) {
        return 0;
      }
    }
    return 0;
  }

  int _extractRecordFromCommand(String commandHex) {
    if (commandHex.length >= 6) {
      try {
        return int.parse(commandHex.substring(4, 6), radix: 16);
      } catch (e) {
        return 0;
      }
    }
    return 0;
  }

  Future<Map<String, dynamic>> _sendAPDUCommand({
    required IsoDep isoDep,
    required String commandName,
    required String commandHex,
    required String description,
    Map<String, dynamic>? metadata,
    String? forceStatus,
  }) async {
    final startTime = DateTime.now();

    if (forceStatus != null) {
      setState(() {
        _totalCommands++;
        if (forceStatus == 'Skipped') _skippedCommands++;
        if (forceStatus == 'Failed') _failedCommands++;

        _transactions.add(APDUTransaction(
          commandName: commandName,
          commandHex: commandHex,
          timestamp: startTime,
          status: forceStatus,
          description: description,
          metadata: metadata,
        ));
      });

      return {'status': forceStatus};
    }

    try {
      debugPrint('Sending $commandName command: $commandHex');
      setState(() {
        _totalCommands++;
      });

      final command = _hexToBytes(commandHex);
      final response = await isoDep.transceive(data: command);
      final responseHex = _bytesToHex(response);
      final processingTime = DateTime.now().difference(startTime);

      debugPrint(
          '$commandName response: $responseHex (${processingTime.inMilliseconds}ms)');

      String status = 'Failed';
      String statusDescription = '';

      if (response.length >= 2) {
        final sw1 = response[response.length - 2];
        final sw2 = response[response.length - 1];
        final statusWord =
            '${sw1.toRadixString(16).padLeft(2, '0')}${sw2.toRadixString(16).padLeft(2, '0')}'
                .toUpperCase();

        if (sw1 == 0x90 && sw2 == 0x00) {
          status = 'Success';
          statusDescription = 'Success (9000)';
        } else if (sw1 == 0x61) {
          status = 'Success';
          statusDescription = 'Success with more data available ($statusWord)';
        } else if (sw1 == 0x62 || sw1 == 0x63) {
          status = 'Success';
          statusDescription = 'Warning status ($statusWord)';
        } else {
          status = 'Failed';
          statusDescription = 'Error status ($statusWord)';
        }
      }

      setState(() {
        _transactions.add(APDUTransaction(
          commandName: commandName,
          commandHex: commandHex,
          responseHex: responseHex,
          timestamp: startTime,
          status: status,
          description: description,
          metadata: {
            ...?metadata,
            'statusWord': responseHex.length >= 4
                ? responseHex.substring(responseHex.length - 4)
                : '',
            'statusDescription': statusDescription,
            'processingTimeMs': processingTime.inMilliseconds,
            'responseLength': response.length,
          },
        ));

        if (status == 'Success') {
          _successfulCommands++;
        } else {
          _failedCommands++;
        }
      });

      return {
        'status': status,
        'responseHex': responseHex,
        'statusWord': responseHex.length >= 4
            ? responseHex.substring(responseHex.length - 4)
            : '',
      };
    } catch (e) {
      debugPrint('Error sending $commandName command: $e');
      final processingTime = DateTime.now().difference(startTime);

      setState(() {
        _transactions.add(APDUTransaction(
          commandName: commandName,
          commandHex: commandHex,
          timestamp: startTime,
          errorMessage: e.toString(),
          status: 'Failed',
          description: description,
          metadata: {
            ...?metadata,
            'processingTimeMs': processingTime.inMilliseconds,
            'error': e.toString(),
          },
        ));
        _failedCommands++;
      });

      return {'status': 'Failed', 'error': e.toString()};
    }
  }

  void _updateStatistics() {
    // Statistics are updated in real-time during command execution
  }

  Uint8List _hexToBytes(String hex) {
    final cleanHex = hex.replaceAll(' ', '');
    final bytes = <int>[];
    for (int i = 0; i < cleanHex.length; i += 2) {
      bytes.add(int.parse(cleanHex.substring(i, i + 2), radix: 16));
    }
    return Uint8List.fromList(bytes);
  }

  String _bytesToHex(Uint8List bytes) {
    return bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _formatHex(String hex) {
    return hex.replaceAllMapped(
        RegExp(r'.{2}'), (match) => '${match.group(0)} ');
  }

  String _formatTimestamp(DateTime timestamp) {
    return '${timestamp.hour.toString().padLeft(2, '0')}:'
        '${timestamp.minute.toString().padLeft(2, '0')}:'
        '${timestamp.second.toString().padLeft(2, '0')}.'
        '${timestamp.millisecond.toString().padLeft(3, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Dynamic GPO EMV Reader'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildStatusCard(),
            const SizedBox(height: 16),
            if (_dynamicGpoCommand != null) _buildGpoCommandCard(),
            const SizedBox(height: 16),
            _buildTransactionsList(),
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
            Row(
              children: [
                Icon(
                  _isScanning
                      ? Icons.nfc
                      : _isNFCAvailable
                          ? Icons.nfc
                          : Icons.nfc_outlined,
                  size: 32,
                  color: _isScanning
                      ? Colors.blue
                      : _isNFCAvailable
                          ? Colors.green
                          : Colors.grey,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isNFCAvailable
                            ? 'Dynamic EMV Reader Ready'
                            : 'NFC Not Available',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _statusMessage,
                        style: TextStyle(
                          color: _isScanning ? Colors.blue : Colors.grey,
                          fontWeight:
                              _isScanning ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      if (_detectedCardType != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: _detectedCardType == 'RUPAY'
                                ? Colors.orange[100]
                                : Colors.blue[100],
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '🏦 $_detectedCardType Card Detected',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _detectedCardType == 'RUPAY'
                                  ? Colors.orange[800]
                                  : Colors.blue[800],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (_isScanning) ...[
              const SizedBox(height: 16),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGpoCommandCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome, color: Colors.green[700], size: 18),
                const SizedBox(width: 8),
                const Text(
                  '🔄 Generated Dynamic GPO Command',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.green[50],
                borderRadius: BorderRadius.circular(4),
              ),
              child: SelectableText(
                _dynamicGpoCommand ?? '',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 10),
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              '• Generated from AID response PDOL\n'
              '• Uses proper terminal data format\n'
              '• Dynamically constructed for this card',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTransactionsList() {
    if (_transactions.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            children: [
              Icon(Icons.credit_card, size: 64, color: Colors.grey),
              const SizedBox(height: 16),
              const Text(
                'Ready for Dynamic GPO EMV Reading',
                style: TextStyle(fontSize: 16, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              const Text(
                '🔄 Dynamic GPO Features:\n'
                '• Generates GPO from AID PDOL data\n'
                '• Proper terminal data construction\n'
                '• Enhanced READ RECORD coverage\n'
                '• Supports SFI 1, 2, 3 records\n'
                '• Includes POS requested commands',
                style: TextStyle(color: Colors.grey, fontSize: 12),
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
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '📋 APDU Transactions (Dynamic GPO):',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.green[100],
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${_transactions.length} commands',
                  style: TextStyle(
                    color: Colors.green[800],
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 400,
          child: ListView.builder(
            controller: _scrollController,
            itemCount: _transactions.length,
            itemBuilder: (context, index) {
              final transaction = _transactions[index];

              Color cardColor;
              IconData iconData;
              Color iconColor;
              bool isDynamicGPO = transaction.commandName == 'GPO' &&
                  transaction.description?.contains('DYNAMIC') == true;

              if (isDynamicGPO) {
                cardColor = Colors.green[50]!;
                iconData = Icons.auto_awesome;
                iconColor = Colors.green;
              } else {
                switch (transaction.status) {
                  case 'Success':
                    cardColor = Colors.green[50]!;
                    iconData = Icons.check_circle;
                    iconColor = Colors.green;
                    break;
                  case 'Failed':
                    cardColor = Colors.red[50]!;
                    iconData = Icons.error;
                    iconColor = Colors.red;
                    break;
                  case 'Skipped':
                    cardColor = Colors.orange[50]!;
                    iconData = Icons.skip_next;
                    iconColor = Colors.orange;
                    break;
                  default:
                    cardColor = Colors.grey[50]!;
                    iconData = Icons.help;
                    iconColor = Colors.grey;
                }
              }

              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                color: cardColor,
                child: ExpansionTile(
                  title: Text(
                    '${index + 1}. ${transaction.commandName}${isDynamicGPO ? ' (Dynamic)' : ''}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${_formatTimestamp(transaction.timestamp)} - ${transaction.status}',
                        style: TextStyle(
                          fontSize: 12,
                          color: iconColor,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (transaction.description != null)
                        Text(
                          transaction.description!,
                          style: const TextStyle(
                              fontSize: 11, fontStyle: FontStyle.italic),
                        ),
                    ],
                  ),
                  leading: CircleAvatar(
                    backgroundColor: iconColor.withOpacity(0.2),
                    child: Icon(iconData, color: iconColor, size: 20),
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Special Dynamic GPO indicator
                          if (isDynamicGPO) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.green[100],
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: Colors.green[300]!),
                              ),
                              child: const Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '🔄 DYNAMIC GPO COMMAND',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12),
                                  ),
                                  SizedBox(height: 4),
                                  Text(
                                    '• Generated from AID response PDOL\n'
                                    '• Uses proper terminal data values\n'
                                    '• Dynamically constructed for this card\n'
                                    '• More compatible than static commands',
                                    style: TextStyle(fontSize: 10),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],

                          // Command section
                          if (transaction.commandHex.isNotEmpty) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isDynamicGPO
                                    ? Colors.green[50]
                                    : Colors.blue[50],
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                    color: isDynamicGPO
                                        ? Colors.green[200]!
                                        : Colors.blue[200]!),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isDynamicGPO
                                        ? 'Dynamic GPO Command:'
                                        : 'Command (Request):',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  const SizedBox(height: 4),
                                  SelectableText(
                                    _formatHex(transaction.commandHex),
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Length: ${transaction.commandHex.length ~/ 2} bytes',
                                    style: const TextStyle(
                                        fontSize: 10, color: Colors.grey),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],

                          // Enhanced metadata display
                          if (transaction.metadata != null &&
                              transaction.metadata!.isNotEmpty) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.grey[100],
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Metadata:',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12),
                                  ),
                                  const SizedBox(height: 4),
                                  ...transaction.metadata!.entries.map((entry) {
                                    return Text(
                                      '${entry.key}: ${entry.value}',
                                      style: const TextStyle(fontSize: 10),
                                    );
                                  }).toList(),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],

                          // Response section
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(4),
                              border:
                                  Border.all(color: iconColor.withOpacity(0.3)),
                            ),
                            child: transaction.responseHex != null
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        isDynamicGPO
                                            ? 'Dynamic GPO Response (${transaction.status}):'
                                            : 'Response (${transaction.status}):',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold),
                                      ),
                                      const SizedBox(height: 4),
                                      SelectableText(
                                        _formatHex(transaction.responseHex!),
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            'Length: ${transaction.responseHex!.length ~/ 2} bytes',
                                            style: const TextStyle(
                                                fontSize: 10,
                                                color: Colors.grey),
                                          ),
                                          if (transaction.responseHex!.length >=
                                              4)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2),
                                              decoration: BoxDecoration(
                                                color:
                                                    iconColor.withOpacity(0.2),
                                                borderRadius:
                                                    BorderRadius.circular(3),
                                              ),
                                              child: Text(
                                                'SW: ${transaction.responseHex!.substring(transaction.responseHex!.length - 4)}',
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  )
                                : Text(
                                    transaction.errorMessage ??
                                        'No response (${transaction.status})',
                                    style: TextStyle(
                                      color: iconColor,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
