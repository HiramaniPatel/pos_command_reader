import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';

/// Firebase logging service for POS/HCE interactions.
///
/// Logs every APDU command received from POS terminals, responses sent back,
/// transaction lifecycle events, errors, and disconnection details.
///
/// Each APDU entry includes:
///   - commandHex / responseHex (full hex data)
///   - commandType (SELECT_PPSE, SELECT_AID, GPO, READ_RECORD, GENERATE_AC, etc.)
///   - sw1sw2 and human-readable swDescription (SUCCESS, FILE_NOT_FOUND, etc.)
///   - matched: whether a cached response was found
///   - processingTimeMs: how fast the response was served
///
/// At session end, a summary is written:
///   - Total commands, success/error counts
///   - EMV flow progress (PPSE->AID->GPO->READ_RECORD->GENERATE_AC)
///   - Last command before disconnect (critical for debugging failures)
///   - Full duration of the session
///
/// Firestore structure:
///   Collection: pos_hce_sessions
///     Document: {sessionId}
///       - sessionId, device details, card config, status
///       - apduLog: array of command/response entries
///       - flowSummary: which EMV steps were reached
///       - lastApduCommand: last command before disconnect
///       - disconnectReason: why the POS session ended
class PosFirebaseService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static const String _collection = 'pos_hce_sessions';

  static bool _initialized = false;
  static String? _deviceModel;
  static String? _deviceId;

  // Current session state
  static String? _currentSessionId;
  static int _apduSequence = 0;
  static final List<Map<String, dynamic>> _apduLog = [];
  static DateTime? _sessionStartTime;
  static String? _lastApduCommand;
  static String? _lastApduResponse;
  static String? _lastApduDescription;
  static String? _lastCommandType;
  static String? _cardTypeUsed;
  static int _successCount = 0;
  static int _errorCount = 0;

  // EMV flow tracking - which steps the POS completed
  static bool _ppseCompleted = false;
  static bool _aidCompleted = false;
  static bool _gpoCompleted = false;
  static int _readRecordCount = 0;
  static bool _generateACCompleted = false;

  // Extracted data from APDU parsing
  static String? _posAmount;
  static String? _posCurrency;
  static String? _posCountryCode;
  static String? _posTransactionType;
  static String? _posDate;
  static String? _extractedPAN;
  static String? _extractedExpiry;
  static String? _extractedIssuerCountry;
  static String? _cryptogramType; // TC, ARQC, AAC
  static String? _selectedAID;
  static String? _pdolDefinition; // raw PDOL from AID response

  /// Initialize once at app startup.
  static Future<void> initialize() async {
    if (_initialized) return;
    try {
      final deviceInfo = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final android = await deviceInfo.androidInfo;
        _deviceModel = '${android.manufacturer} ${android.model}';
        _deviceId = android.id;
      } else {
        _deviceModel = 'Unknown';
        _deviceId = 'unknown';
      }
      _initialized = true;
      debugPrint('[PosFirebase] Initialized: $_deviceModel');
    } catch (e) {
      debugPrint('[PosFirebase] Init error: $e');
      _deviceModel = 'error';
      _deviceId = 'error';
      _initialized = true;
    }
  }

  /// Start a new POS interaction session.
  static Future<String> startSession({
    required String cardType,
    int? cachedResponseCount,
    String? readAmount,
  }) async {
    _sessionStartTime = DateTime.now();
    _apduSequence = 0;
    _apduLog.clear();
    _lastApduCommand = null;
    _lastApduResponse = null;
    _lastApduDescription = null;
    _lastCommandType = null;
    _cardTypeUsed = cardType;
    _successCount = 0;
    _errorCount = 0;
    _ppseCompleted = false;
    _aidCompleted = false;
    _gpoCompleted = false;
    _readRecordCount = 0;
    _generateACCompleted = false;
    _posAmount = null;
    _posCurrency = null;
    _posCountryCode = null;
    _posTransactionType = null;
    _posDate = null;
    _extractedPAN = null;
    _extractedExpiry = null;
    _extractedIssuerCountry = null;
    _cryptogramType = null;
    _selectedAID = null;
    _pdolDefinition = null;

    _currentSessionId =
        'POS_${_sessionStartTime!.millisecondsSinceEpoch}_${_deviceId ?? 'unknown'}';

    try {
      await _firestore.collection(_collection).doc(_currentSessionId).set({
        'sessionId': _currentSessionId,
        'device': _deviceModel,
        'deviceId': _deviceId,
        'cardType': cardType,
        'startedAt': FieldValue.serverTimestamp(),
        'status': 'IN_PROGRESS',
        'apduLog': [],
        'flowSummary': {
          'ppse': false,
          'aid': false,
          'gpo': false,
          'readRecordCount': 0,
          'generateAC': false,
        },
        'lastApduCommand': '',
        'lastCommandType': '',
        'lastApduDescription': '',
        'disconnectReason': '',
        'errorMessage': '',
        'successCount': 0,
        'errorCount': 0,
        'totalCommands': 0,
        if (cachedResponseCount != null)
          'cachedResponseCount': cachedResponseCount,
        if (readAmount != null) 'cardReadAmount': readAmount,
      });
      debugPrint('[PosFirebase] Session started: $_currentSessionId');
    } catch (e) {
      debugPrint('[PosFirebase] Error starting session: $e');
    }

    return _currentSessionId!;
  }

  /// Log an APDU command received from POS and the response sent back.
  ///
  /// This is the primary logging method called for EVERY APDU exchange.
  /// The resulting Firebase entry shows exactly what POS asked and what we replied.
  static Future<void> logApdu({
    required String commandHex,
    required String responseHex,
    required String description,
    required bool matched,
    String? commandType,
    String? sw1sw2,
    String? swDescription,
    int? processingTimeMs,
    int? commandLength,
    int? responseLength,
    String? error,
  }) async {
    _apduSequence++;
    _lastApduCommand = commandHex;
    _lastApduResponse = responseHex;
    _lastApduDescription = description;
    _lastCommandType = commandType ?? _classifyCommand(commandHex);

    if (matched) {
      _successCount++;
    } else {
      _errorCount++;
    }

    // Track EMV flow progress
    _trackEMVFlow(_lastCommandType!, matched);

    // Extract data from key commands
    if (matched) {
      _extractDataFromExchange(
        commandHex: commandHex,
        responseHex: responseHex,
        commandType: _lastCommandType!,
      );
    }

    // Build human-readable description
    final humanDesc = _getHumanReadableDescription(
      commandHex: commandHex,
      commandType: _lastCommandType!,
      matched: matched,
      swDescription: swDescription,
    );

    final entry = {
      'sequence': _apduSequence,
      'timestamp': DateTime.now().toIso8601String(),
      'direction': 'POS -> APP -> POS',
      'commandHex': commandHex,
      'commandType': _lastCommandType,
      'commandDescription': humanDesc,
      'responseHex': responseHex,
      'matched': matched,
      'status': matched ? 'RESPONDED' : 'NO_MATCH',
      'sw1sw2': sw1sw2 ?? _extractSW(responseHex),
      'swDescription': swDescription ?? _describeSW(_extractSW(responseHex)),
      'commandLength': commandLength ?? commandHex.length ~/ 2,
      'responseLength': responseLength ?? responseHex.length ~/ 2,
      if (processingTimeMs != null) 'processingTimeMs': processingTimeMs,
      if (error != null) 'error': error,
    };

    _apduLog.add(entry);

    debugPrint(
        '[POS-APDU #$_apduSequence] ${matched ? "OK" : "MISS"} '
        '$_lastCommandType | '
        'CMD=${commandHex.length > 30 ? '${commandHex.substring(0, 30)}...' : commandHex} | '
        'RSP=${responseHex.length > 30 ? '${responseHex.substring(0, 30)}...' : responseHex} | '
        'SW=${sw1sw2 ?? _extractSW(responseHex)}');

    // Push to Firestore in real-time
    if (_currentSessionId != null) {
      try {
        await _firestore
            .collection(_collection)
            .doc(_currentSessionId)
            .update({
          'apduLog': FieldValue.arrayUnion([entry]),
          'lastApduCommand': commandHex,
          'lastCommandType': _lastCommandType,
          'lastApduDescription': humanDesc,
          'totalCommands': _apduSequence,
          'successCount': _successCount,
          'errorCount': _errorCount,
          'flowSummary': {
            'ppse': _ppseCompleted,
            'aid': _aidCompleted,
            'gpo': _gpoCompleted,
            'readRecordCount': _readRecordCount,
            'generateAC': _generateACCompleted,
          },
        });
      } catch (e) {
        debugPrint('[PosFirebase] Error pushing APDU log: $e');
      }
    }
  }

  /// Log a POS error event.
  static Future<void> logError({
    required String step,
    required String message,
    String? commandHex,
    String? detail,
  }) async {
    _errorCount++;

    final entry = {
      'sequence': ++_apduSequence,
      'timestamp': DateTime.now().toIso8601String(),
      'type': 'ERROR',
      'step': step,
      'message': message,
      if (commandHex != null) 'commandHex': commandHex,
      if (detail != null) 'detail': detail,
    };

    _apduLog.add(entry);
    debugPrint('[POS-ERROR] $step: $message');

    if (_currentSessionId != null) {
      try {
        await _firestore
            .collection(_collection)
            .doc(_currentSessionId)
            .update({
          'apduLog': FieldValue.arrayUnion([entry]),
          'errorCount': _errorCount,
          'errorMessage': message,
        });
      } catch (e) {
        debugPrint('[PosFirebase] Error pushing error log: $e');
      }
    }
  }

  /// Log when POS interaction stops (deactivation/disconnect).
  ///
  /// [reason] should describe why: LINK_LOSS, DESELECTED, USER_STOPPED, etc.
  /// This also records the last APDU command that was processed, which is
  /// critical for debugging failed transactions.
  static Future<void> logDisconnect({
    required String reason,
    String? lastCommand,
    String? lastResponse,
    int? totalProcessed,
    bool? ppseResponded,
    bool? aidResponded,
    bool? gpoResponded,
  }) async {
    final flowReached = _getFlowReachedDescription();

    final entry = {
      'sequence': ++_apduSequence,
      'timestamp': DateTime.now().toIso8601String(),
      'type': 'DISCONNECT',
      'reason': reason,
      'lastApduCommand': lastCommand ?? _lastApduCommand ?? '',
      'lastApduResponse': lastResponse ?? _lastApduResponse ?? '',
      'lastApduDescription': _lastApduDescription ?? '',
      'lastCommandType': _lastCommandType ?? '',
      'totalProcessed': totalProcessed ?? _apduSequence - 1,
      'emvFlowReached': flowReached,
      'flowDetail': {
        'ppse': ppseResponded ?? _ppseCompleted,
        'aid': aidResponded ?? _aidCompleted,
        'gpo': gpoResponded ?? _gpoCompleted,
        'readRecordCount': _readRecordCount,
        'generateAC': _generateACCompleted,
      },
    };

    _apduLog.add(entry);
    debugPrint(
        '[POS-DISCONNECT] Reason: $reason | Flow: $flowReached | '
        'Last: ${_lastCommandType ?? "none"} | '
        'Stats: ${_successCount}ok/${_errorCount}err');

    if (_currentSessionId != null) {
      try {
        await _firestore
            .collection(_collection)
            .doc(_currentSessionId)
            .update({
          'apduLog': FieldValue.arrayUnion([entry]),
          'disconnectReason': reason,
          'lastApduCommand': lastCommand ?? _lastApduCommand ?? '',
          'lastCommandType': _lastCommandType ?? '',
          'lastApduDescription': _lastApduDescription ?? '',
          'emvFlowReached': flowReached,
        });
      } catch (e) {
        debugPrint('[PosFirebase] Error pushing disconnect log: $e');
      }
    }
  }

  /// Log a dynamic event (amount detected, GPO rebuilt, etc.)
  static Future<void> logEvent({
    required String event,
    required String message,
    Map<String, dynamic>? data,
  }) async {
    final entry = {
      'sequence': ++_apduSequence,
      'timestamp': DateTime.now().toIso8601String(),
      'type': 'EVENT',
      'event': event,
      'message': message,
      if (data != null) ...data,
    };

    _apduLog.add(entry);
    debugPrint('[POS-EVENT] $event: $message');

    if (_currentSessionId != null) {
      try {
        await _firestore
            .collection(_collection)
            .doc(_currentSessionId)
            .update({
          'apduLog': FieldValue.arrayUnion([entry]),
        });
      } catch (e) {
        debugPrint('[PosFirebase] Error pushing event log: $e');
      }
    }
  }

  /// End the current POS session with a comprehensive summary.
  static Future<void> endSession({
    required String status,
    String? errorMessage,
    String? transactionAmount,
  }) async {
    if (_currentSessionId == null) return;

    final flowReached = _getFlowReachedDescription();
    final durationMs = _sessionStartTime != null
        ? DateTime.now().difference(_sessionStartTime!).inMilliseconds
        : 0;

    // Build the APDU conversation summary - a concise view of the entire exchange
    final conversationSummary = _buildConversationSummary();

    try {
      await _firestore.collection(_collection).doc(_currentSessionId).update({
        'completedAt': FieldValue.serverTimestamp(),
        'status': status,
        'errorMessage': errorMessage ?? '',
        'successCount': _successCount,
        'errorCount': _errorCount,
        'totalCommands': _apduSequence,
        'lastApduCommand': _lastApduCommand ?? '',
        'lastCommandType': _lastCommandType ?? '',
        'lastApduDescription': _lastApduDescription ?? '',
        'disconnectReason':
            status == 'DISCONNECTED' ? 'POS_LINK_LOSS' : '',
        if (transactionAmount != null) 'transactionAmount': transactionAmount,
        'durationMs': durationMs,
        'apduLog': _apduLog,
        // Summary fields for quick Firebase inspection
        'emvFlowReached': flowReached,
        'flowSummary': {
          'ppse': _ppseCompleted,
          'aid': _aidCompleted,
          'gpo': _gpoCompleted,
          'readRecordCount': _readRecordCount,
          'generateAC': _generateACCompleted,
        },
        'conversationSummary': conversationSummary,
        // Extracted EMV data for quick Firebase inspection
        'extractedData': {
          'posAmount': _posAmount ?? '',
          'posCurrency': _posCurrency ?? '',
          'posCurrencyName': _getCurrencyName(_posCurrency),
          'posCountryCode': _posCountryCode ?? '',
          'posCountryName': _getCountryName(_posCountryCode),
          'posDate': _posDate ?? '',
          'posTransactionType': _posTransactionType ?? '',
          'selectedAID': _selectedAID ?? '',
          'cardNetwork': _selectedAID != null
              ? _identifyCardNetwork(_selectedAID!)
              : '',
          'cardPAN': _extractedPAN ?? '',
          'cardExpiry': _extractedExpiry ?? '',
          'cardIssuerCountry': _extractedIssuerCountry ?? '',
          'cardIssuerCountryName': _getCountryName(_extractedIssuerCountry),
          'cryptogramType': _cryptogramType ?? '',
        },
      });

      debugPrint(
          '[PosFirebase] Session ended: $_currentSessionId -> $status '
          '(${_successCount}ok/${_errorCount}err, ${_apduSequence} cmds, '
          'flow=$flowReached, ${durationMs}ms)');
    } catch (e) {
      debugPrint('[PosFirebase] Error ending session: $e');
    }

    _currentSessionId = null;
    _sessionStartTime = null;
  }

  // ===========================================================================
  // EMV Flow Tracking
  // ===========================================================================

  /// Track which EMV steps the POS has completed
  static void _trackEMVFlow(String commandType, bool matched) {
    if (!matched) return; // Only track successful responses

    switch (commandType) {
      case 'SELECT_PPSE':
        _ppseCompleted = true;
        break;
      case 'SELECT_AID':
        _aidCompleted = true;
        break;
      case 'GPO':
        _gpoCompleted = true;
        break;
      case 'READ_RECORD':
        _readRecordCount++;
        break;
      case 'GENERATE_AC':
        _generateACCompleted = true;
        break;
    }
  }

  /// Get human-readable description of how far POS got in EMV flow
  static String _getFlowReachedDescription() {
    if (_generateACCompleted) return 'COMPLETE (GENERATE_AC done)';
    if (_readRecordCount > 0) {
      return 'READ_RECORD ($_readRecordCount records read)';
    }
    if (_gpoCompleted) return 'GPO (waiting for READ_RECORD)';
    if (_aidCompleted) return 'SELECT_AID (waiting for GPO)';
    if (_ppseCompleted) return 'PPSE (waiting for SELECT_AID)';
    return 'NOT_STARTED';
  }

  // ===========================================================================
  // APDU Classification & Description
  // ===========================================================================

  /// Classify command hex into a type string
  static String _classifyCommand(String hexCommand) {
    final upper = hexCommand.toUpperCase();
    if (upper.startsWith('00A404000E325041592E5359532E')) return 'SELECT_PPSE';
    if (upper.startsWith('00A40400')) return 'SELECT_AID';
    if (upper.startsWith('80A8')) return 'GPO';
    if (upper.startsWith('00B2')) return 'READ_RECORD';
    if (upper.startsWith('80AE')) return 'GENERATE_AC';
    if (upper.startsWith('80CA')) return 'GET_DATA';
    if (upper.startsWith('0084')) return 'GET_CHALLENGE';
    if (upper.startsWith('00A4')) return 'SELECT';
    return 'UNKNOWN_CMD';
  }

  /// Get a human-readable description for the APDU exchange
  static String _getHumanReadableDescription({
    required String commandHex,
    required String commandType,
    required bool matched,
    String? swDescription,
  }) {
    final status = matched ? 'OK' : 'FAILED';
    final sw = swDescription ?? '';

    switch (commandType) {
      case 'SELECT_PPSE':
        return 'POS asked to select PPSE (Payment System Environment) -> $status [$sw]';
      case 'SELECT_AID':
        final aid = _extractAIDFromCommand(commandHex);
        final cardNetwork = _identifyCardNetwork(aid);
        return 'POS selected AID: $aid ($cardNetwork) -> $status [$sw]';
      case 'GPO':
        return 'POS sent GET PROCESSING OPTIONS (start transaction) -> $status [$sw]';
      case 'READ_RECORD':
        final recordInfo = _parseReadRecordParams(commandHex);
        return 'POS asked to READ RECORD $recordInfo -> $status [$sw]';
      case 'GENERATE_AC':
        final acType = _parseGenerateACType(commandHex);
        return 'POS sent GENERATE AC ($acType) -> $status [$sw]';
      case 'GET_DATA':
        return 'POS sent GET DATA -> $status [$sw]';
      case 'GET_CHALLENGE':
        return 'POS sent GET CHALLENGE -> $status [$sw]';
      default:
        return 'POS sent unknown command (${commandHex.substring(0, commandHex.length.clamp(0, 8))}) -> $status [$sw]';
    }
  }

  /// Extract AID hex from a SELECT AID command
  static String _extractAIDFromCommand(String hexCommand) {
    // SELECT AID: 00A40400[Lc][AID]00
    if (hexCommand.length < 12) return 'unknown';
    try {
      final lc = int.parse(hexCommand.substring(8, 10), radix: 16);
      final aidStart = 10;
      final aidEnd = aidStart + (lc * 2);
      if (aidEnd <= hexCommand.length) {
        return hexCommand.substring(aidStart, aidEnd);
      }
    } catch (_) {}
    return hexCommand.substring(10, hexCommand.length.clamp(10, hexCommand.length));
  }

  /// Identify card network from AID
  static String _identifyCardNetwork(String aid) {
    final upper = aid.toUpperCase();
    if (upper.startsWith('A000000003')) return 'VISA';
    if (upper.startsWith('A000000004')) return 'MasterCard';
    if (upper.startsWith('A000000524')) return 'RuPay';
    if (upper.startsWith('A000000025')) return 'Amex';
    if (upper.startsWith('A000000065')) return 'JCB';
    if (upper.startsWith('A000000152')) return 'Discover';
    return 'Unknown Network';
  }

  /// Parse READ RECORD P1/P2 into human-readable description
  static String _parseReadRecordParams(String hexCommand) {
    if (hexCommand.length < 8) return '?';
    try {
      final p1 = int.parse(hexCommand.substring(4, 6), radix: 16);
      final p2 = int.parse(hexCommand.substring(6, 8), radix: 16);
      final sfi = (p2 >> 3) & 0x1F;
      return 'Record $p1, SFI $sfi';
    } catch (_) {
      return '?';
    }
  }

  /// Parse GENERATE AC type (AAC, ARQC, TC)
  static String _parseGenerateACType(String hexCommand) {
    if (hexCommand.length < 6) return 'UNKNOWN';
    try {
      final p1 = int.parse(hexCommand.substring(4, 6), radix: 16);
      final type = (p1 >> 6) & 0x03;
      switch (type) {
        case 0:
          return 'AAC (decline)';
        case 1:
          return 'TC (approve offline)';
        case 2:
          return 'ARQC (go online)';
        case 3:
          return 'RFU';
        default:
          return 'UNKNOWN';
      }
    } catch (_) {
      return 'UNKNOWN';
    }
  }

  // ===========================================================================
  // SW1SW2 Analysis
  // ===========================================================================

  /// Extract last 4 hex chars (SW1SW2) from response
  static String _extractSW(String responseHex) {
    if (responseHex.length >= 4) {
      return responseHex.substring(responseHex.length - 4).toUpperCase();
    }
    return responseHex.toUpperCase();
  }

  /// Get human-readable SW description
  static String _describeSW(String sw) {
    switch (sw.toUpperCase()) {
      case '9000':
        return 'SUCCESS';
      case '6A82':
        return 'FILE_NOT_FOUND';
      case '6A81':
        return 'FUNCTION_NOT_SUPPORTED';
      case '6A86':
        return 'INCORRECT_P1P2';
      case '6A88':
        return 'REFERENCED_DATA_NOT_FOUND';
      case '6D00':
        return 'INS_NOT_SUPPORTED';
      case '6E00':
        return 'CLA_NOT_SUPPORTED';
      case '6700':
        return 'WRONG_LENGTH';
      case '6985':
        return 'CONDITIONS_NOT_SATISFIED';
      case '6984':
        return 'REFERENCED_DATA_INVALIDATED';
      case '6283':
        return 'SELECTED_FILE_INVALIDATED';
      default:
        return 'SW=$sw';
    }
  }

  // ===========================================================================
  // Conversation Summary
  // ===========================================================================

  /// Build a concise conversation summary showing the POS<->APP exchange
  static List<Map<String, dynamic>> _buildConversationSummary() {
    final summary = <Map<String, dynamic>>[];

    for (final entry in _apduLog) {
      if (entry['type'] == 'ERROR' ||
          entry['type'] == 'EVENT' ||
          entry['type'] == 'DISCONNECT') {
        summary.add({
          'seq': entry['sequence'],
          'type': entry['type'],
          'message': entry['message'] ?? entry['reason'] ?? '',
        });
      } else {
        // APDU exchange entry
        summary.add({
          'seq': entry['sequence'],
          'posAsked': entry['commandType'] ?? 'UNKNOWN',
          'commandHex': entry['commandHex'] ?? '',
          'weReplied': entry['matched'] == true ? 'CACHED_RESPONSE' : 'ERROR_6A82',
          'responseHex': _truncateHex(entry['responseHex'] as String? ?? '', 40),
          'sw': entry['sw1sw2'] ?? '',
          'swMeaning': entry['swDescription'] ?? '',
          'result': entry['matched'] == true ? 'OK' : 'FAILED',
          'description': entry['commandDescription'] ?? '',
        });
      }
    }

    return summary;
  }

  /// Truncate hex string for summary display
  static String _truncateHex(String hex, int maxLen) {
    if (hex.length <= maxLen) return hex;
    return '${hex.substring(0, maxLen)}...(${hex.length ~/ 2} bytes)';
  }

  // ===========================================================================
  // Accessors
  // ===========================================================================

  static String? get currentSessionId => _currentSessionId;
  static bool get hasActiveSession => _currentSessionId != null;
  static int get totalCommands => _apduSequence;
  static int get successCount => _successCount;
  static int get errorCount => _errorCount;
  static String? get lastCommand => _lastApduCommand;
  static String? get lastCommandDescription => _lastApduDescription;
  static List<Map<String, dynamic>> get apduLog => List.unmodifiable(_apduLog);

  /// Generate a dynamic debug key for storing error info.
  /// Format: POS_{cardType}_{timestamp}_{lastStep}
  static String generateDebugKey() {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final card = _cardTypeUsed ?? 'UNKNOWN';
    final step = _lastApduDescription?.replaceAll(' ', '_') ?? 'NONE';
    return 'POS_${card}_${ts}_$step';
  }

  // ===========================================================================
  // EMV Data Extraction from APDU Exchanges
  // ===========================================================================

  /// Extract meaningful data from APDU command/response pairs.
  /// Called for every matched APDU exchange to build up the extractedData map.
  static void _extractDataFromExchange({
    required String commandHex,
    required String responseHex,
    required String commandType,
  }) {
    try {
      switch (commandType) {
        case 'SELECT_AID':
          _extractFromAIDResponse(commandHex, responseHex);
          break;
        case 'GPO':
          _extractFromGPOCommand(commandHex);
          _extractFromGPOResponse(responseHex);
          break;
        case 'READ_RECORD':
          _extractFromReadRecord(responseHex);
          break;
      }
    } catch (e) {
      debugPrint('[PosFirebase] Data extraction error: $e');
    }
  }

  /// Extract PDOL definition from AID SELECT response
  static void _extractFromAIDResponse(String commandHex, String responseHex) {
    _selectedAID = _extractAIDFromCommand(commandHex);

    // Try to find PDOL (tag 9F38) in response
    final pdol = _findTag(responseHex, '9F38');
    if (pdol != null) {
      _pdolDefinition = pdol;
      debugPrint('[PosFirebase] PDOL found: $_pdolDefinition');
    }
  }

  /// Parse GPO command to extract POS terminal transaction data (amount, currency, etc.)
  /// using the PDOL definition from the AID response.
  static void _extractFromGPOCommand(String commandHex) {
    if (commandHex.length < 14) return;

    // GPO: 80A8[P1P2][Lc][83][len][PDOL data...]
    // Skip: 80A80000 = 8 chars, Lc = 2 chars, 83 = 2 chars, len = 2 chars
    // PDOL data starts at char 14
    final pdolDataStart = 14;
    if (commandHex.length <= pdolDataStart) return;

    final pdolData = commandHex.substring(pdolDataStart);

    if (_pdolDefinition != null) {
      // Parse using known PDOL structure
      _parsePDOLData(pdolData, _pdolDefinition!);
    } else {
      // Fallback: try standard VISA PDOL layout
      // TTQ(4) + Amount(6) + AmountOther(6) + Country(2) + TVR(5) + Currency(2) + Date(3) + Type(1) + UN(4)
      _parsePDOLDataWithStandardLayout(pdolData);
    }
  }

  /// Parse PDOL data using the PDOL definition (tag list with lengths)
  static void _parsePDOLData(String pdolData, String pdolDef) {
    // Parse PDOL definition to get tag-length pairs
    final fields = _parsePDOLDefinition(pdolDef);
    int offset = 0;

    for (final field in fields) {
      final tag = field['tag'] as String;
      final len = field['len'] as int;
      final hexLen = len * 2;

      if (offset + hexLen > pdolData.length) break;

      final value = pdolData.substring(offset, offset + hexLen);

      switch (tag) {
        case '9F02': // Amount Authorized
          _posAmount = _bcdToDecimalAmount(value);
          debugPrint('[PosFirebase] POS Amount: $_posAmount (raw=$value)');
          break;
        case '9F03': // Amount Other
          // Skip - usually 0
          break;
        case '9F1A': // Terminal Country Code
          _posCountryCode = _bcdToString(value);
          debugPrint('[PosFirebase] POS Country: $_posCountryCode');
          break;
        case '5F2A': // Transaction Currency Code
          _posCurrency = _bcdToString(value);
          debugPrint('[PosFirebase] POS Currency: $_posCurrency');
          break;
        case '9A': // Transaction Date
          _posDate = _bcdDateToString(value);
          debugPrint('[PosFirebase] POS Date: $_posDate');
          break;
        case '9C': // Transaction Type
          final typeVal = int.tryParse(value, radix: 16) ?? 0;
          _posTransactionType = typeVal == 0 ? 'Purchase' : 'Type=$typeVal';
          break;
      }

      offset += hexLen;
    }
  }

  /// Parse PDOL definition into tag-length pairs
  static List<Map<String, dynamic>> _parsePDOLDefinition(String pdolDef) {
    final fields = <Map<String, dynamic>>[];
    int i = 0;

    while (i < pdolDef.length) {
      String tag;
      // Check if 2-byte tag (first byte starts with 1F, 5F, 9F, DF)
      if (i + 2 <= pdolDef.length) {
        final firstByte = int.tryParse(pdolDef.substring(i, i + 2), radix: 16) ?? 0;
        if ((firstByte & 0x1F) == 0x1F) {
          // 2-byte tag
          if (i + 4 > pdolDef.length) break;
          tag = pdolDef.substring(i, i + 4);
          i += 4;
        } else {
          // 1-byte tag
          tag = pdolDef.substring(i, i + 2);
          i += 2;
        }
      } else {
        break;
      }

      // Length byte
      if (i + 2 > pdolDef.length) break;
      final len = int.tryParse(pdolDef.substring(i, i + 2), radix: 16) ?? 0;
      i += 2;

      fields.add({'tag': tag.toUpperCase(), 'len': len});
    }

    return fields;
  }

  /// Fallback: parse PDOL data assuming standard VISA layout
  static void _parsePDOLDataWithStandardLayout(String pdolData) {
    // Standard layout: TTQ(4) + Amount(6) + AmountOther(6) + Country(2) +
    //                  TVR(5) + Currency(2) + Date(3) + Type(1) + UN(4) = 33 bytes = 66 hex
    if (pdolData.length < 66) return;

    final amountHex = pdolData.substring(8, 20); // bytes 4-9
    _posAmount = _bcdToDecimalAmount(amountHex);

    final countryHex = pdolData.substring(32, 36); // bytes 16-17
    _posCountryCode = _bcdToString(countryHex);

    final currencyHex = pdolData.substring(46, 50); // bytes 23-24
    _posCurrency = _bcdToString(currencyHex);

    final dateHex = pdolData.substring(50, 56); // bytes 25-27
    _posDate = _bcdDateToString(dateHex);

    final typeHex = pdolData.substring(56, 58); // byte 28
    final typeVal = int.tryParse(typeHex, radix: 16) ?? 0;
    _posTransactionType = typeVal == 0 ? 'Purchase' : 'Type=$typeVal';
  }

  /// Extract cryptogram type and Track 2 data from GPO response
  static void _extractFromGPOResponse(String responseHex) {
    // Remove SW (last 4 chars)
    final data = responseHex.length > 4
        ? responseHex.substring(0, responseHex.length - 4)
        : responseHex;

    // Extract CID (tag 9F27) - cryptogram type
    final cid = _findTag(data, '9F27');
    if (cid != null && cid.length >= 2) {
      final cidByte = int.tryParse(cid.substring(0, 2), radix: 16) ?? 0;
      final type = (cidByte >> 6) & 0x03;
      switch (type) {
        case 0:
          _cryptogramType = 'AAC (Transaction Declined)';
          break;
        case 1:
          _cryptogramType = 'TC (Approved Offline)';
          break;
        case 2:
          _cryptogramType = 'ARQC (Online Authorization Required)';
          break;
        default:
          _cryptogramType = 'Unknown (CID=$cid)';
      }
      debugPrint('[PosFirebase] Cryptogram: $_cryptogramType');
    }

    // Extract Track 2 (tag 57) for PAN/Expiry
    final track2 = _findTag(data, '57');
    if (track2 != null) {
      _extractFromTrack2(track2);
    }
  }

  /// Extract PAN and expiry from READ RECORD responses
  static void _extractFromReadRecord(String responseHex) {
    final data = responseHex.length > 4
        ? responseHex.substring(0, responseHex.length - 4)
        : responseHex;

    // Extract PAN (tag 5A)
    if (_extractedPAN == null) {
      final pan = _findTag(data, '5A');
      if (pan != null) {
        _extractedPAN = pan.replaceAll('F', '').replaceAll('f', '');
        debugPrint('[PosFirebase] PAN: $_extractedPAN');
      }
    }

    // Extract Expiry (tag 5F24)
    if (_extractedExpiry == null) {
      final expiry = _findTag(data, '5F24');
      if (expiry != null && expiry.length >= 4) {
        final yy = expiry.substring(0, 2);
        final mm = expiry.substring(2, 4);
        _extractedExpiry = '$mm/20$yy';
        debugPrint('[PosFirebase] Expiry: $_extractedExpiry');
      }
    }

    // Extract Issuer Country (tag 5F28)
    if (_extractedIssuerCountry == null) {
      final country = _findTag(data, '5F28');
      if (country != null) {
        _extractedIssuerCountry = _bcdToString(country);
        debugPrint('[PosFirebase] Issuer Country: $_extractedIssuerCountry');
      }
    }
  }

  /// Extract PAN and expiry from Track 2 data
  static void _extractFromTrack2(String track2) {
    // Track 2 format: PAN + 'D' + YYMM + ServiceCode + ...
    final dIdx = track2.toUpperCase().indexOf('D');
    if (dIdx > 0) {
      if (_extractedPAN == null) {
        _extractedPAN = track2.substring(0, dIdx).replaceAll('F', '').replaceAll('f', '');
      }
      if (_extractedExpiry == null && dIdx + 4 < track2.length) {
        final yymm = track2.substring(dIdx + 1, dIdx + 5);
        final yy = yymm.substring(0, 2);
        final mm = yymm.substring(2, 4);
        _extractedExpiry = '$mm/20$yy';
      }
    }
  }

  // ===========================================================================
  // TLV Parsing Helpers
  // ===========================================================================

  /// Find a TLV tag in hex data and return its value
  static String? _findTag(String hex, String targetTag) {
    final upper = hex.toUpperCase();
    final tag = targetTag.toUpperCase();
    int idx = 0;

    while (idx < upper.length - 4) {
      // Check for the tag
      if (upper.substring(idx).startsWith(tag)) {
        idx += tag.length;
        if (idx + 2 > upper.length) return null;

        // Parse length
        int len;
        if (upper.substring(idx, idx + 2) == '81') {
          // 2-byte length
          idx += 2;
          if (idx + 2 > upper.length) return null;
          len = int.parse(upper.substring(idx, idx + 2), radix: 16);
          idx += 2;
        } else if (upper.substring(idx, idx + 2) == '82') {
          // 3-byte length
          idx += 2;
          if (idx + 4 > upper.length) return null;
          len = int.parse(upper.substring(idx, idx + 4), radix: 16);
          idx += 4;
        } else {
          len = int.parse(upper.substring(idx, idx + 2), radix: 16);
          idx += 2;
        }

        final valueEnd = idx + (len * 2);
        if (valueEnd > upper.length) return null;
        return upper.substring(idx, valueEnd);
      }

      idx += 2; // Move to next byte position
    }

    return null;
  }

  /// Convert BCD hex to decimal amount string (e.g., "000000000100" -> "1.00")
  static String _bcdToDecimalAmount(String bcdHex) {
    try {
      // Parse BCD digits
      int value = 0;
      for (int i = 0; i < bcdHex.length; i += 2) {
        final byte = int.parse(bcdHex.substring(i, i + 2), radix: 16);
        final tens = (byte >> 4) & 0x0F;
        final ones = byte & 0x0F;
        if (tens > 9 || ones > 9) {
          // Not valid BCD, fallback to hex
          value = int.parse(bcdHex, radix: 16);
          break;
        }
        value = value * 100 + tens * 10 + ones;
      }
      // Format as amount with 2 decimal places
      final dollars = value ~/ 100;
      final cents = value % 100;
      return '$dollars.${cents.toString().padLeft(2, '0')}';
    } catch (_) {
      return bcdHex;
    }
  }

  /// Convert BCD hex to plain digit string (e.g., "0356" -> "0356")
  static String _bcdToString(String bcdHex) {
    return bcdHex;
  }

  /// Convert BCD date hex to readable string (e.g., "260404" -> "2026-04-04")
  static String _bcdDateToString(String dateHex) {
    if (dateHex.length < 6) return dateHex;
    return '20${dateHex.substring(0, 2)}-${dateHex.substring(2, 4)}-${dateHex.substring(4, 6)}';
  }

  // ===========================================================================
  // Country & Currency Lookups
  // ===========================================================================

  static String _getCountryName(String? code) {
    if (code == null || code.isEmpty) return '';
    const countries = {
      '0036': 'Australia', '0050': 'Bangladesh', '0076': 'Brazil',
      '0124': 'Canada', '0156': 'China', '0250': 'France',
      '0276': 'Germany', '0356': 'India', '0360': 'Indonesia',
      '0380': 'Italy', '0392': 'Japan', '0410': 'South Korea',
      '0458': 'Malaysia', '0524': 'Nepal', '0528': 'Netherlands',
      '0566': 'Nigeria', '0586': 'Pakistan', '0608': 'Philippines',
      '0643': 'Russia', '0682': 'Saudi Arabia', '0702': 'Singapore',
      '0710': 'South Africa', '0724': 'Spain', '0756': 'Switzerland',
      '0764': 'Thailand', '0784': 'UAE', '0826': 'United Kingdom',
      '0840': 'United States',
    };
    return countries[code] ?? 'Unknown ($code)';
  }

  static String _getCurrencyName(String? code) {
    if (code == null || code.isEmpty) return '';
    const currencies = {
      '0036': 'AUD', '0124': 'CAD', '0156': 'CNY',
      '0344': 'HKD', '0356': 'INR', '0360': 'IDR',
      '0392': 'JPY', '0410': 'KRW', '0458': 'MYR',
      '0524': 'NPR', '0566': 'NGN', '0586': 'PKR',
      '0643': 'RUB', '0682': 'SAR', '0702': 'SGD',
      '0710': 'ZAR', '0764': 'THB', '0784': 'AED',
      '0826': 'GBP', '0840': 'USD', '0978': 'EUR',
      '0986': 'BRL',
    };
    return currencies[code] ?? 'Unknown ($code)';
  }
}
