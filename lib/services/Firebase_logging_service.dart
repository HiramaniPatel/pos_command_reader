// firebase_logging_service.dart

import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:pos_command_reader/models/emv_logging_models.dart';

class FirebaseLoggingService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static const String EMV_READING_COLLECTION = 'emv_reading_logs';
  static const String POS_INTERACTION_COLLECTION = 'pos_interaction_logs';

  // Collections references
  static final CollectionReference _emvReadingCollection =
      _firestore.collection(EMV_READING_COLLECTION);
  static final CollectionReference _posInteractionCollection =
      _firestore.collection(POS_INTERACTION_COLLECTION);

  // Current session trackers
  static String? _currentEMVSessionId;
  static String? _currentPOSSessionId;
  static List<APDUCommandLog> _currentEMVCommands = [];
  static List<POSCommandLog> _currentPOSCommands = [];
  static DateTime? _emvSessionStart;
  static DateTime? _posSessionStart;

  /// Initialize Firebase logging service
  static Future<void> initialize() async {
    try {
      // Ensure Firestore is initialized
      await _firestore.enableNetwork();
      debugPrint('✅ Firebase Logging Service initialized');
    } catch (e) {
      debugPrint('❌ Error initializing Firebase Logging Service: $e');
    }
  }

  /// Start EMV reading session
  static String startEMVReadingSession(String cardType) {
    _currentEMVSessionId = 'emv_${DateTime.now().millisecondsSinceEpoch}';
    _currentEMVCommands.clear();
    _emvSessionStart = DateTime.now();

    debugPrint('🔵 EMV Reading Session Started: $_currentEMVSessionId');
    return _currentEMVSessionId!;
  }

  /// Log APDU command during EMV reading
  static Future<void> logAPDUCommand({
    required String commandName,
    required String commandHex,
    String? responseHex,
    required DateTime timestamp,
    required Duration processingTime,
    required APDUStatus status,
    String? errorMessage,
    String? statusWord,
    Map<String, dynamic>? metadata,
    required String description,
  }) async {
    if (_currentEMVSessionId == null) return;

    try {
      final commandLog = APDUCommandLog(
        commandName: commandName,
        commandHex: commandHex,
        responseHex: responseHex,
        timestamp: timestamp,
        processingTime: processingTime,
        status: status,
        errorMessage: errorMessage,
        statusWord: statusWord,
        metadata: metadata,
        description: description,
        commandLength: commandHex.length ~/ 2,
        responseLength:
            responseHex?.length != null ? responseHex!.length ~/ 2 : null,
      );

      _currentEMVCommands.add(commandLog);

      // Real-time logging for critical commands
      if (commandName == 'PPSE' ||
          commandName == 'AID' ||
          commandName == 'GPO') {
        await _saveEMVCommandToFirestore(commandLog);
      }

      debugPrint('📝 APDU Command logged: $commandName (${status.toString()})');
    } catch (e) {
      debugPrint('❌ Error logging APDU command: $e');
    }
  }

  /// End EMV reading session and save to Firestore
  static Future<void> endEMVReadingSession({
    required String cardType,
    required EMVReadingStatus status,
    String? errorMessage,
    Map<String, dynamic>? metadata,
  }) async {
    if (_currentEMVSessionId == null || _emvSessionStart == null) return;

    try {
      final deviceInfo = await _getDeviceInfo();
      final totalDuration = DateTime.now().difference(_emvSessionStart!);

      final successful = _currentEMVCommands
          .where((c) => c.status == APDUStatus.success)
          .length;
      final failed = _currentEMVCommands
          .where((c) => c.status == APDUStatus.failed)
          .length;

      final emvLog = EMVReadingLog(
        sessionId: _currentEMVSessionId!,
        cardType: cardType,
        timestamp: _emvSessionStart!,
        deviceInfo: deviceInfo,
        commands: List.from(_currentEMVCommands),
        status: status,
        metadata: metadata ?? {},
        errorMessage: errorMessage,
        totalCommands: _currentEMVCommands.length,
        successfulCommands: successful,
        failedCommands: failed,
        totalDuration: totalDuration,
      );

      await _emvReadingCollection
          .doc(_currentEMVSessionId)
          .set(emvLog.toFirestore());

      debugPrint(
          '✅ EMV Reading Session saved to Firestore: $_currentEMVSessionId');
      debugPrint(
          '📊 Total Commands: ${_currentEMVCommands.length}, Success: $successful, Failed: $failed');

      // Reset session
      _currentEMVSessionId = null;
      _currentEMVCommands.clear();
      _emvSessionStart = null;
    } catch (e) {
      debugPrint('❌ Error saving EMV reading session: $e');
    }
  }

  /// Start POS interaction session
  static String startPOSInteractionSession(String cardType) {
    _currentPOSSessionId = 'pos_${DateTime.now().millisecondsSinceEpoch}';
    _currentPOSCommands.clear();
    _posSessionStart = DateTime.now();

    debugPrint('🟡 POS Interaction Session Started: $_currentPOSSessionId');
    return _currentPOSSessionId!;
  }

  /// Log POS command interaction
  static Future<void> logPOSCommand({
    required String receivedCommand,
    required String sentResponse,
    required DateTime timestamp,
    required Duration processingTime,
    required bool isMatched,
    required String commandDescription,
    String? errorMessage,
    Map<String, dynamic>? metadata,
  }) async {
    if (_currentPOSSessionId == null) return;

    try {
      final commandType = _determineCommandType(receivedCommand);

      final posCommandLog = POSCommandLog(
        receivedCommand: receivedCommand,
        sentResponse: sentResponse,
        timestamp: timestamp,
        processingTime: processingTime,
        isMatched: isMatched,
        commandDescription: commandDescription,
        errorMessage: errorMessage,
        metadata: metadata,
        commandLength: receivedCommand.length ~/ 2,
        responseLength: sentResponse.length ~/ 2,
        commandType: commandType,
      );

      _currentPOSCommands.add(posCommandLog);

      // Real-time logging for unmatched commands (potential issues)
      if (!isMatched || errorMessage != null) {
        await _savePOSCommandToFirestore(posCommandLog);
      }

      debugPrint(
          '📝 POS Command logged: $commandType (${isMatched ? 'MATCHED' : 'UNMATCHED'})');
    } catch (e) {
      debugPrint('❌ Error logging POS command: $e');
    }
  }

  /// End POS interaction session and save to Firestore
  static Future<void> endPOSInteractionSession({
    required String cardType,
    required POSInteractionStatus status,
    String? errorMessage,
    Map<String, dynamic>? metadata,
    String? transactionId,
    String? detectedAmount,
    bool isTransactionMode = false,
  }) async {
    if (_currentPOSSessionId == null || _posSessionStart == null) return;

    try {
      final deviceInfo = await _getDeviceInfo();
      final totalDuration = DateTime.now().difference(_posSessionStart!);

      final matched = _currentPOSCommands.where((c) => c.isMatched).length;
      final unmatched = _currentPOSCommands.where((c) => !c.isMatched).length;

      final posLog = POSInteractionLog(
        sessionId: _currentPOSSessionId!,
        cardType: cardType,
        timestamp: _posSessionStart!,
        deviceInfo: deviceInfo,
        commands: List.from(_currentPOSCommands),
        status: status,
        metadata: metadata ?? {},
        errorMessage: errorMessage,
        totalCommands: _currentPOSCommands.length,
        matchedCommands: matched,
        unmatchedCommands: unmatched,
        totalDuration: totalDuration,
        transactionId: transactionId,
        detectedAmount: detectedAmount,
        isTransactionMode: isTransactionMode,
      );

      await _posInteractionCollection
          .doc(_currentPOSSessionId)
          .set(posLog.toFirestore());

      debugPrint(
          '✅ POS Interaction Session saved to Firestore: $_currentPOSSessionId');
      debugPrint(
          '📊 Total Commands: ${_currentPOSCommands.length}, Matched: $matched, Unmatched: $unmatched');

      // Reset session
      _currentPOSSessionId = null;
      _currentPOSCommands.clear();
      _posSessionStart = null;
    } catch (e) {
      debugPrint('❌ Error saving POS interaction session: $e');
    }
  }

  /// Save individual EMV command to Firestore (for real-time monitoring)
  static Future<void> _saveEMVCommandToFirestore(
      APDUCommandLog commandLog) async {
    try {
      await _emvReadingCollection
          .doc(_currentEMVSessionId)
          .collection('commands')
          .add(commandLog.toFirestore());
    } catch (e) {
      debugPrint('❌ Error saving EMV command to Firestore: $e');
    }
  }

  /// Save individual POS command to Firestore (for real-time monitoring)
  static Future<void> _savePOSCommandToFirestore(
      POSCommandLog commandLog) async {
    try {
      await _posInteractionCollection
          .doc(_currentPOSSessionId)
          .collection('commands')
          .add(commandLog.toFirestore());
    } catch (e) {
      debugPrint('❌ Error saving POS command to Firestore: $e');
    }
  }

  /// Get device information for logging
  static Future<String> _getDeviceInfo() async {
    try {
      final deviceInfo = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final androidInfo = await deviceInfo.androidInfo;
        return '${androidInfo.brand} ${androidInfo.model} (Android ${androidInfo.version.release})';
      } else if (Platform.isIOS) {
        final iosInfo = await deviceInfo.iosInfo;
        return '${iosInfo.name} ${iosInfo.model} (iOS ${iosInfo.systemVersion})';
      }
      return 'Unknown Device';
    } catch (e) {
      return 'Device Info Error: $e';
    }
  }

  /// Determine command type from hex command
  static String _determineCommandType(String hexCommand) {
    final normalized = hexCommand.toUpperCase();

    if (normalized.startsWith('00A404') &&
        normalized.contains('325041592E5359532E4444463031')) {
      return 'PPSE';
    } else if (normalized.startsWith('00A40400')) {
      return 'AID';
    } else if (normalized.startsWith('80A8')) {
      return 'GPO';
    } else if (normalized.startsWith('00B2')) {
      return 'READ_RECORD';
    } else if (normalized.startsWith('80AE')) {
      return 'GENERATE_AC';
    } else {
      return 'UNKNOWN';
    }
  }

  /// Get EMV reading logs (for dashboard/analysis)
  static Stream<QuerySnapshot> getEMVReadingLogs({int limit = 50}) {
    return _emvReadingCollection
        .orderBy('timestampMillis', descending: true)
        .limit(limit)
        .snapshots();
  }

  /// Get POS interaction logs (for dashboard/analysis)
  static Stream<QuerySnapshot> getPOSInteractionLogs({int limit = 50}) {
    return _posInteractionCollection
        .orderBy('timestampMillis', descending: true)
        .limit(limit)
        .snapshots();
  }

  /// Get error logs for analysis
  static Future<List<Map<String, dynamic>>> getErrorLogs({
    required String collection,
    DateTime? since,
  }) async {
    try {
      Query query = collection == EMV_READING_COLLECTION
          ? _emvReadingCollection
          : _posInteractionCollection;

      if (since != null) {
        query = query.where('timestampMillis',
            isGreaterThan: since.millisecondsSinceEpoch);
      }

      query = query
          .where('errorMessage', isNotEqualTo: null)
          .orderBy('timestampMillis', descending: true)
          .limit(100);

      final snapshot = await query.get();
      return snapshot.docs
          .map((doc) => doc.data() as Map<String, dynamic>)
          .toList();
    } catch (e) {
      debugPrint('❌ Error getting error logs: $e');
      return [];
    }
  }

  /// Update current EMV session with metadata
  static void updateEMVSessionMetadata(Map<String, dynamic> metadata) {
    // This can be used to add dynamic information during the session
  }

  /// Update current POS session with metadata
  static void updatePOSSessionMetadata(Map<String, dynamic> metadata) {
    // This can be used to add dynamic information during the session
  }

  /// Force save current sessions (emergency backup)
  static Future<void> forceSaveCurrentSessions() async {
    if (_currentEMVSessionId != null) {
      await endEMVReadingSession(
        cardType: 'UNKNOWN',
        status: EMVReadingStatus.cancelled,
        errorMessage: 'Force saved',
      );
    }

    if (_currentPOSSessionId != null) {
      await endPOSInteractionSession(
        cardType: 'UNKNOWN',
        status: POSInteractionStatus.failed,
        errorMessage: 'Force saved',
      );
    }
  }
}
