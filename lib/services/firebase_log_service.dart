import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';

/// Log levels for categorizing log entries
enum LogLevel { info, warning, error, debug, success }

/// Represents a single sequential log entry
class EmvLogEntry {
  final int sequence;
  final DateTime timestamp;
  final String step;
  final LogLevel level;
  final String message;
  final String? rawData;
  final String? commandHex;
  final String? responseHex;
  final int? responseLength;
  final int? durationMs;

  EmvLogEntry({
    required this.sequence,
    required this.timestamp,
    required this.step,
    required this.level,
    required this.message,
    this.rawData,
    this.commandHex,
    this.responseHex,
    this.responseLength,
    this.durationMs,
  });

  Map<String, dynamic> toMap() {
    return {
      'sequence': sequence,
      'timestamp': timestamp.toIso8601String(),
      'step': step,
      'level': level.name.toUpperCase(),
      'message': message,
      if (rawData != null) 'rawData': rawData,
      if (commandHex != null) 'commandHex': commandHex,
      if (responseHex != null) 'responseHex': responseHex,
      if (responseLength != null) 'responseLength': responseLength,
      if (durationMs != null) 'durationMs': durationMs,
    };
  }
}

/// Device information collected once and reused across sessions
class DeviceDetails {
  final String deviceName;
  final String deviceModel;
  final String manufacturer;
  final String osVersion;
  final String sdkVersion;
  final String deviceId;
  final String platform;

  DeviceDetails({
    required this.deviceName,
    required this.deviceModel,
    required this.manufacturer,
    required this.osVersion,
    required this.sdkVersion,
    required this.deviceId,
    required this.platform,
  });

  Map<String, dynamic> toMap() {
    return {
      'deviceName': deviceName,
      'deviceModel': deviceModel,
      'manufacturer': manufacturer,
      'osVersion': osVersion,
      'sdkVersion': sdkVersion,
      'deviceId': deviceId,
      'platform': platform,
    };
  }

  String get displayName => '$manufacturer $deviceModel';
}

/// Firebase Logging Service for G8 EMV Card Reader
///
/// Sends structured, sequential logs to Firestore for every card read session.
/// Each session contains device details, card data read, and step-by-step logs.
///
/// Firestore structure:
///   Collection: g8_emv_sessions
///     Document: {sessionId}
///       - sessionId, device details, card info, status
///       - logs: array of sequential EmvLogEntry maps
class FirebaseLogService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static const String _collection = 'g8_emv_sessions';

  static DeviceDetails? _deviceDetails;
  static bool _initialized = false;

  // Current session state
  static String? _currentSessionId;
  static int _sequenceCounter = 0;
  static final List<EmvLogEntry> _currentLogs = [];
  static DateTime? _sessionStartTime;

  /// Initialize the service - call once at app startup after Firebase.initializeApp()
  static Future<void> initialize() async {
    if (_initialized) return;
    await _loadDeviceInfo();
    _initialized = true;
    debugPrint('[FirebaseLog] Initialized with device: ${_deviceDetails?.displayName}');
  }

  /// Get current device details
  static DeviceDetails? get deviceDetails => _deviceDetails;

  /// Get current session ID
  static String? get currentSessionId => _currentSessionId;

  /// Load device information using device_info_plus
  static Future<void> _loadDeviceInfo() async {
    try {
      final deviceInfo = DeviceInfoPlugin();

      if (Platform.isAndroid) {
        final android = await deviceInfo.androidInfo;
        _deviceDetails = DeviceDetails(
          deviceName: android.device,
          deviceModel: android.model,
          manufacturer: android.manufacturer,
          osVersion: android.version.release,
          sdkVersion: android.version.sdkInt.toString(),
          deviceId: android.id,
          platform: 'Android',
        );
      } else if (Platform.isIOS) {
        final ios = await deviceInfo.iosInfo;
        _deviceDetails = DeviceDetails(
          deviceName: ios.name,
          deviceModel: ios.model,
          manufacturer: 'Apple',
          osVersion: ios.systemVersion,
          sdkVersion: ios.systemVersion,
          deviceId: ios.identifierForVendor ?? 'unknown',
          platform: 'iOS',
        );
      } else {
        _deviceDetails = DeviceDetails(
          deviceName: 'unknown',
          deviceModel: 'unknown',
          manufacturer: 'unknown',
          osVersion: 'unknown',
          sdkVersion: 'unknown',
          deviceId: 'unknown',
          platform: Platform.operatingSystem,
        );
      }
    } catch (e) {
      debugPrint('[FirebaseLog] Error loading device info: $e');
      _deviceDetails = DeviceDetails(
        deviceName: 'error',
        deviceModel: 'error',
        manufacturer: 'error',
        osVersion: 'error',
        sdkVersion: 'error',
        deviceId: 'error',
        platform: Platform.operatingSystem,
      );
    }
  }

  // ===========================================================================
  // Session Management
  // ===========================================================================

  /// Start a new logging session for a card read attempt.
  /// Returns the sessionId for tracking.
  static Future<String> startSession() async {
    _sessionStartTime = DateTime.now();
    _sequenceCounter = 0;
    _currentLogs.clear();

    _currentSessionId =
        'G8_${_sessionStartTime!.millisecondsSinceEpoch}_${_deviceDetails?.deviceId ?? 'unknown'}';

    // Create the session document in Firestore
    try {
      await _firestore.collection(_collection).doc(_currentSessionId).set({
        'sessionId': _currentSessionId,
        'device': _deviceDetails?.toMap() ?? {},
        'deviceDisplayName': _deviceDetails?.displayName ?? 'Unknown Device',
        'startedAt': FieldValue.serverTimestamp(),
        'status': 'IN_PROGRESS',
        'cardType': '',
        'pan': '',
        'expiryDate': '',
        'totalCommands': 0,
        'errorMessage': '',
        'logs': [],
      });

      debugPrint('[FirebaseLog] Session started: $_currentSessionId');
    } catch (e) {
      debugPrint('[FirebaseLog] Error creating session: $e');
    }

    // Log the session start
    await log(
      step: 'SESSION_START',
      level: LogLevel.info,
      message:
          'Card read session started on ${_deviceDetails?.displayName ?? 'Unknown Device'}',
    );

    return _currentSessionId!;
  }

  /// End the current session with a final status.
  static Future<void> endSession({
    required String status,
    String? cardType,
    String? pan,
    String? expiryDate,
    int? totalCommands,
    String? errorMessage,
  }) async {
    if (_currentSessionId == null) return;

    // Log session end
    await log(
      step: 'SESSION_END',
      level: status == 'SUCCESS' ? LogLevel.success : LogLevel.error,
      message: status == 'SUCCESS'
          ? 'Card read completed successfully. Card: ${cardType ?? 'N/A'}, PAN: ${_maskPan(pan)}'
          : 'Card read failed: ${errorMessage ?? 'Unknown error'}',
    );

    // Update the session document with final data
    try {
      await _firestore.collection(_collection).doc(_currentSessionId).update({
        'completedAt': FieldValue.serverTimestamp(),
        'status': status,
        'cardType': cardType ?? '',
        'pan': _maskPan(pan),
        'expiryDate': expiryDate ?? '',
        'totalCommands': totalCommands ?? 0,
        'errorMessage': errorMessage ?? '',
        'logs': _currentLogs.map((e) => e.toMap()).toList(),
        'durationMs': _sessionStartTime != null
            ? DateTime.now().difference(_sessionStartTime!).inMilliseconds
            : 0,
      });

      debugPrint('[FirebaseLog] Session ended: $_currentSessionId -> $status');
    } catch (e) {
      debugPrint('[FirebaseLog] Error ending session: $e');
    }

    _currentSessionId = null;
    _sessionStartTime = null;
  }

  // ===========================================================================
  // Logging Methods
  // ===========================================================================

  /// Log a step in the EMV reading process.
  /// This is the primary logging method - call it at every stage.
  static Future<void> log({
    required String step,
    required LogLevel level,
    required String message,
    String? rawData,
    String? commandHex,
    String? responseHex,
    int? responseLength,
    int? durationMs,
  }) async {
    _sequenceCounter++;

    final entry = EmvLogEntry(
      sequence: _sequenceCounter,
      timestamp: DateTime.now(),
      step: step,
      level: level,
      message: message,
      rawData: rawData,
      commandHex: commandHex,
      responseHex: responseHex,
      responseLength: responseLength,
      durationMs: durationMs,
    );

    _currentLogs.add(entry);

    // Print locally for debug console
    final levelTag = level.name.toUpperCase().padRight(7);
    debugPrint(
        '[G8-LOG #${entry.sequence}] [$levelTag] [$step] $message${rawData != null ? ' | data=$rawData' : ''}');

    // Push to Firestore in real-time (update logs array)
    if (_currentSessionId != null) {
      try {
        await _firestore
            .collection(_collection)
            .doc(_currentSessionId)
            .update({
          'logs': FieldValue.arrayUnion([entry.toMap()]),
        });
      } catch (e) {
        debugPrint('[FirebaseLog] Error pushing log #${entry.sequence}: $e');
      }
    }
  }

  /// Convenience: Log an APDU command-response pair with timing
  static Future<void> logApduExchange({
    required String step,
    required String description,
    required String commandHex,
    required String responseHex,
    required int responseLength,
    int? durationMs,
    bool isSuccess = true,
  }) async {
    await log(
      step: step,
      level: isSuccess ? LogLevel.info : LogLevel.warning,
      message: description,
      commandHex: commandHex,
      responseHex: responseHex,
      responseLength: responseLength,
      durationMs: durationMs,
    );
  }

  /// Convenience: Log an error at any step
  static Future<void> logError({
    required String step,
    required String message,
    String? rawData,
    String? errorDetail,
  }) async {
    await log(
      step: step,
      level: LogLevel.error,
      message: '$message${errorDetail != null ? ' | Detail: $errorDetail' : ''}',
      rawData: rawData,
    );
  }

  /// Convenience: Log extracted card data
  static Future<void> logDataExtracted({
    required String step,
    required String description,
    required String rawData,
  }) async {
    await log(
      step: step,
      level: LogLevel.success,
      message: description,
      rawData: rawData,
    );
  }

  // ===========================================================================
  // Utility
  // ===========================================================================

  /// Mask PAN for logging (show first 6 and last 4)
  static String _maskPan(String? pan) {
    if (pan == null || pan.isEmpty) return '';
    if (pan.length <= 10) return pan;
    final first6 = pan.substring(0, 6);
    final last4 = pan.substring(pan.length - 4);
    final masked = '*' * (pan.length - 10);
    return '$first6$masked$last4';
  }

  /// Get formatted log text for UI display (includes device + sequence)
  static String getFormattedLog(EmvLogEntry entry) {
    final device = _deviceDetails?.displayName ?? 'Unknown';
    final time =
        '${entry.timestamp.hour.toString().padLeft(2, '0')}:${entry.timestamp.minute.toString().padLeft(2, '0')}:${entry.timestamp.second.toString().padLeft(2, '0')}.${entry.timestamp.millisecond.toString().padLeft(3, '0')}';
    final level = entry.level.name.toUpperCase().padRight(7);
    final seq = '#${entry.sequence.toString().padLeft(3, '0')}';

    String line = '[$time] $seq [$level] [$device] [${entry.step}] ${entry.message}';

    if (entry.commandHex != null) {
      line += '\n  CMD: ${entry.commandHex}';
    }
    if (entry.responseHex != null) {
      line += '\n  RSP: ${entry.responseHex}';
    }
    if (entry.rawData != null) {
      line += '\n  DATA: ${entry.rawData}';
    }

    return line;
  }

  /// Get all current session logs as formatted strings for UI
  static List<String> getCurrentSessionFormattedLogs() {
    return _currentLogs.map((e) => getFormattedLog(e)).toList();
  }

  /// Get current session logs count
  static int get currentLogCount => _currentLogs.length;
}