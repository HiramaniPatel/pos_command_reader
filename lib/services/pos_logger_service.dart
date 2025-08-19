// Create new file: services/pos_logger_service.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

class POSLogEntry {
  final String commandHex;
  final String? responseHex;
  final String commandDescription;
  final DateTime timestamp;
  final bool isMatched;
  final String? errorMessage;
  final int? processingTimeMs;
  final String cardType;
  final String sessionId;

  POSLogEntry({
    required this.commandHex,
    this.responseHex,
    required this.commandDescription,
    required this.timestamp,
    required this.isMatched,
    this.errorMessage,
    this.processingTimeMs,
    required this.cardType,
    required this.sessionId,
  });

  Map<String, dynamic> toJson() => {
        'commandHex': commandHex,
        'responseHex': responseHex,
        'commandDescription': commandDescription,
        'timestamp': timestamp.toIso8601String(),
        'isMatched': isMatched,
        'errorMessage': errorMessage,
        'processingTimeMs': processingTimeMs,
        'cardType': cardType,
        'sessionId': sessionId,
      };
}

class POSLoggerService {
  static final List<POSLogEntry> _currentSessionLogs = [];
  static String? _currentSessionId;
  static String? _currentCardType;

  // Start new logging session
  static void startLoggingSession(String cardType) {
    _currentSessionId = 'POS_${DateTime.now().millisecondsSinceEpoch}';
    _currentCardType = cardType;
    _currentSessionLogs.clear();
    debugPrint('📝 POS Logging session started: $_currentSessionId');
  }

  // Add log entry to current session
  static void addLogEntry({
    required String commandHex,
    String? responseHex,
    required String commandDescription,
    required bool isMatched,
    String? errorMessage,
    int? processingTimeMs,
  }) {
    if (_currentSessionId == null || _currentCardType == null) {
      debugPrint('⚠️ No active logging session');
      return;
    }

    final entry = POSLogEntry(
      commandHex: commandHex,
      responseHex: responseHex,
      commandDescription: commandDescription,
      timestamp: DateTime.now(),
      isMatched: isMatched,
      errorMessage: errorMessage,
      processingTimeMs: processingTimeMs,
      cardType: _currentCardType!,
      sessionId: _currentSessionId!,
    );

    _currentSessionLogs.add(entry);
    debugPrint(
        '📝 POS Log entry added: ${commandDescription} (${isMatched ? 'SUCCESS' : 'FAILED'})');
  }

  // End session and save to file
  static Future<String?> endLoggingSession({String? reason}) async {
    if (_currentSessionId == null || _currentSessionLogs.isEmpty) {
      debugPrint('⚠️ No active logging session or no logs to save');
      return null;
    }

    try {
      final filePath = await _saveLogsToFile(reason: reason);

      // Clear current session
      final sessionId = _currentSessionId;
      _currentSessionId = null;
      _currentCardType = null;
      _currentSessionLogs.clear();

      debugPrint('📝 POS Logging session ended: $sessionId');
      debugPrint('📁 Log file saved: $filePath');

      return filePath;
    } catch (e) {
      debugPrint('❌ Error saving POS logs: $e');
      return null;
    }
  }

  // Save logs to JSON file in Downloads/posreader directory
  static Future<String> _saveLogsToFile({String? reason}) async {
    try {
      // Request appropriate permissions for Android 11+
      bool hasPermission = false;

      if (Platform.isAndroid) {
        // For Android 11+ (API 30+)
        if (await Permission.manageExternalStorage.isGranted) {
          hasPermission = true;
        } else {
          final status = await Permission.manageExternalStorage.request();
          hasPermission = status.isGranted;
        }

        // Fallback to storage permission for older Android
        if (!hasPermission) {
          final storageStatus = await Permission.storage.request();
          hasPermission = storageStatus.isGranted;
        }
      } else {
        hasPermission =
            true; // iOS doesn't need these permissions for app documents
      }

      if (!hasPermission) {
        debugPrint('❌ Storage permission denied');
        throw Exception('Storage permission denied');
      }

      debugPrint('✅ Storage permission granted');

      // Get appropriate directory
      Directory? targetDir;

      if (Platform.isAndroid) {
        // Try external storage first
        try {
          final externalDir = Directory('/storage/emulated/0/Download');
          if (await externalDir.exists()) {
            targetDir = externalDir;
            debugPrint('📁 Using Downloads directory: ${targetDir.path}');
          }
        } catch (e) {
          debugPrint('⚠️ Cannot access Downloads, using app directory');
        }

        // Fallback to app documents directory
        if (targetDir == null) {
          targetDir = await getApplicationDocumentsDirectory();
          debugPrint('📁 Using app documents directory: ${targetDir.path}');
        }
      } else {
        targetDir = await getApplicationDocumentsDirectory();
      }

      if (targetDir == null) {
        throw Exception('Could not access any storage directory');
      }

      // Create posreader directory
      final posReaderDir = Directory('${targetDir.path}/posreader');
      debugPrint('📁 Creating directory: ${posReaderDir.path}');

      if (!await posReaderDir.exists()) {
        await posReaderDir.create(recursive: true);
        debugPrint('✅ Directory created successfully');
      } else {
        debugPrint('✅ Directory already exists');
      }

      // Create filename with timestamp
      final timestamp = DateTime.now();
      final formattedTime =
          '${timestamp.year}${timestamp.month.toString().padLeft(2, '0')}${timestamp.day.toString().padLeft(2, '0')}_${timestamp.hour.toString().padLeft(2, '0')}${timestamp.minute.toString().padLeft(2, '0')}${timestamp.second.toString().padLeft(2, '0')}';
      final filename = 'pos_log_${_currentCardType}_$formattedTime.json';
      final file = File('${posReaderDir.path}/$filename');

      // Create JSON content
      final logData = {
        'sessionInfo': {
          'sessionId': _currentSessionId,
          'cardType': _currentCardType,
          'startTime': _currentSessionLogs.isNotEmpty
              ? _currentSessionLogs.first.timestamp.toIso8601String()
              : DateTime.now().toIso8601String(),
          'endTime': DateTime.now().toIso8601String(),
          'totalCommands': _currentSessionLogs.length,
          'successfulCommands':
              _currentSessionLogs.where((log) => log.isMatched).length,
          'failedCommands':
              _currentSessionLogs.where((log) => !log.isMatched).length,
          'endReason': reason ?? 'Session completed',
        },
        'statistics': {
          'averageProcessingTime': _calculateAverageProcessingTime(),
          'commandTypes': _getCommandTypeBreakdown(),
          'successRate': _calculateSuccessRate(),
        },
        'commands': _currentSessionLogs.map((log) => log.toJson()).toList(),
      };

      // Write to file
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(logData),
        encoding: utf8,
      );

      return file.path;
    } catch (e) {
      debugPrint('❌ Error saving POS logs store: $e');
      return '';
    }
  }

  static Map<String, dynamic>? getCurrentSessionInfo() {
    if (_currentSessionId == null) return null;

    return {
      'sessionId': _currentSessionId,
      'cardType': _currentCardType,
      'commandCount': _currentSessionLogs.length,
      'isActive': true,
    };
  }

  // Calculate average processing time
  static double _calculateAverageProcessingTime() {
    final validTimes = _currentSessionLogs
        .where((log) => log.processingTimeMs != null)
        .map((log) => log.processingTimeMs!)
        .toList();

    if (validTimes.isEmpty) return 0.0;

    return validTimes.reduce((a, b) => a + b) / validTimes.length;
  }

  // Get command type breakdown
  static Map<String, int> _getCommandTypeBreakdown() {
    final breakdown = <String, int>{};

    for (final log in _currentSessionLogs) {
      final commandType = _extractCommandType(log.commandHex);
      breakdown[commandType] = (breakdown[commandType] ?? 0) + 1;
    }

    return breakdown;
  }

  // Calculate success rate
  static double _calculateSuccessRate() {
    if (_currentSessionLogs.isEmpty) return 0.0;

    final successCount =
        _currentSessionLogs.where((log) => log.isMatched).length;
    return (successCount / _currentSessionLogs.length) * 100;
  }

  // Extract command type from hex
  static String _extractCommandType(String commandHex) {
    if (commandHex.startsWith('00A404') &&
        commandHex.contains('325041592E5359532E444446303100')) {
      return 'PPSE';
    } else if (commandHex.startsWith('00A40400')) {
      return 'AID';
    } else if (commandHex.startsWith('80A8')) {
      return 'GPO';
    } else if (commandHex.startsWith('00B2')) {
      return 'READ_RECORD';
    } else if (commandHex.startsWith('80AE')) {
      return 'GENERATE_AC';
    } else {
      return 'UNKNOWN';
    }
  }

  static Future<String> _saveEmptySessionFile({String? reason}) async {
    try {
      // Get appropriate directory (same logic as _saveLogsToFile)
      bool hasPermission = false;

      if (Platform.isAndroid) {
        if (await Permission.manageExternalStorage.isGranted) {
          hasPermission = true;
        } else {
          final status = await Permission.manageExternalStorage.request();
          hasPermission = status.isGranted;
        }

        if (!hasPermission) {
          final storageStatus = await Permission.storage.request();
          hasPermission = storageStatus.isGranted;
        }
      } else {
        hasPermission = true;
      }

      if (!hasPermission) {
        throw Exception('Storage permission denied');
      }

      Directory? targetDir;

      if (Platform.isAndroid) {
        try {
          final externalDir = Directory('/storage/emulated/0/Download');
          if (await externalDir.exists()) {
            targetDir = externalDir;
          }
        } catch (e) {
          debugPrint('⚠️ Cannot access Downloads, using app directory');
        }

        if (targetDir == null) {
          targetDir = await getApplicationDocumentsDirectory();
        }
      } else {
        targetDir = await getApplicationDocumentsDirectory();
      }

      final posReaderDir = Directory('${targetDir.path}/posreader');
      if (!await posReaderDir.exists()) {
        await posReaderDir.create(recursive: true);
      }

      // Create filename
      final timestamp = DateTime.now();
      final formattedTime =
          '${timestamp.year}${timestamp.month.toString().padLeft(2, '0')}${timestamp.day.toString().padLeft(2, '0')}_${timestamp.hour.toString().padLeft(2, '0')}${timestamp.minute.toString().padLeft(2, '0')}${timestamp.second.toString().padLeft(2, '0')}';
      final filename = 'pos_log_${_currentCardType}_${formattedTime}_EMPTY.txt';
      final file = File('${posReaderDir.path}/$filename');

      // Create empty session content
      final buffer = StringBuffer();
      buffer.writeln('======================================');
      buffer.writeln('       POS INTERACTION LOG (EMPTY)');
      buffer.writeln('======================================');
      buffer.writeln('Session ID: $_currentSessionId');
      buffer.writeln('Card Type: $_currentCardType');
      buffer.writeln('Start Time: ${DateTime.now()}');
      buffer.writeln('End Time: ${DateTime.now()}');
      buffer.writeln('End Reason: ${reason ?? 'Session completed'}');
      buffer.writeln('');
      buffer
          .writeln('⚠️ WARNING: No commands were logged during this session.');
      buffer.writeln('This might indicate:');
      buffer.writeln('1. HCE was started but no POS interaction occurred');
      buffer.writeln('2. POS commands were not properly captured');
      buffer.writeln('3. Logging was not active during POS interaction');
      buffer.writeln('');
      buffer.writeln('======================================');
      buffer.writeln('           END OF LOG');
      buffer.writeln('======================================');

      await file.writeAsString(buffer.toString(), encoding: utf8);

      return file.path;
    } catch (e) {
      debugPrint('❌ Error creating empty session file: $e');
      rethrow;
    }
  }

  // Test permissions and create test file
  static Future<void> testPermissionsAndDirectory() async {
    try {
      debugPrint('🧪 Testing permissions and directory access...');

      // Request permissions
      bool hasPermission = false;

      if (Platform.isAndroid) {
        final manageStatus = await Permission.manageExternalStorage.request();
        if (manageStatus.isGranted) {
          hasPermission = true;
          debugPrint('✅ MANAGE_EXTERNAL_STORAGE permission granted');
        } else {
          debugPrint('❌ MANAGE_EXTERNAL_STORAGE permission denied');

          // Try storage permission
          final storageStatus = await Permission.storage.request();
          if (storageStatus.isGranted) {
            hasPermission = true;
            debugPrint('✅ STORAGE permission granted');
          } else {
            debugPrint('❌ STORAGE permission denied');
          }
        }
      }

      if (!hasPermission) {
        debugPrint('❌ No storage permissions available');
        return;
      }

      // Test directory creation
      Directory? targetDir;

      if (Platform.isAndroid) {
        // Try Downloads first
        final downloadsDir = Directory('/storage/emulated/0/Download');
        if (await downloadsDir.exists()) {
          targetDir = downloadsDir;
          debugPrint('✅ Downloads directory accessible: ${targetDir.path}');
        } else {
          debugPrint('❌ Downloads directory not accessible');
          // Use app documents
          targetDir = await getApplicationDocumentsDirectory();
          debugPrint('✅ Using app documents: ${targetDir.path}');
        }
      } else {
        targetDir = await getApplicationDocumentsDirectory();
      }

      // Create test directory
      final testDir = Directory('${targetDir.path}/posreader');
      if (!await testDir.exists()) {
        await testDir.create(recursive: true);
        debugPrint('✅ Test directory created: ${testDir.path}');
      } else {
        debugPrint('✅ Test directory already exists: ${testDir.path}');
      }

      // Create test file - CHANGED TO TXT
      final testFile = File(
          '${testDir.path}/test_${DateTime.now().millisecondsSinceEpoch}.txt');
      await testFile
          .writeAsString('Test file created successfully at ${DateTime.now()}');
      debugPrint('✅ Test file created: ${testFile.path}');

      // Verify file
      if (await testFile.exists()) {
        final content = await testFile.readAsString();
        debugPrint('✅ Test file verified, content: $content');

        // Clean up test file
        await testFile.delete();
        debugPrint('✅ Test file cleaned up');
      }
    } catch (e) {
      debugPrint('❌ Permission test failed: $e');
    }
  }
}
