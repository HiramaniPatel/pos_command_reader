import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'firebase_log_service.dart';

/// G8 EMV Reader Service
///
/// This service provides an interface to the native Android G8 EMV card reader
/// ported from TalkToYourCreditCardG8-master project.
///
/// The G8 reader uses standard EMV commands:
/// 1. SELECT PPSE - Get available applications
/// 2. SELECT AID - Select specific application
/// 3. GET PROCESSING OPTIONS - Get AFL (Application File Locator)
/// 4. READ RECORD - Read card data files
///
/// Supports: VISA, MasterCard, RuPay, and other EMV-compliant cards
///
/// All steps are logged to Firebase with device details and sequence numbers.
class G8EMVService {
  static const MethodChannel _channel =
      MethodChannel('g8_emv_reader_channel');
  static const EventChannel _eventChannel =
      EventChannel('g8_emv_reader_events');

  // Stream controllers for native events
  static final StreamController<Map<String, dynamic>> _readSuccessController =
      StreamController<Map<String, dynamic>>.broadcast();
  static final StreamController<Map<String, dynamic>> _readErrorController =
      StreamController<Map<String, dynamic>>.broadcast();
  static final StreamController<Map<String, dynamic>> _readProgressController =
      StreamController<Map<String, dynamic>>.broadcast();

  // Public streams
  static Stream<Map<String, dynamic>> get onReadSuccess =>
      _readSuccessController.stream;
  static Stream<Map<String, dynamic>> get onReadError =>
      _readErrorController.stream;
  static Stream<Map<String, dynamic>> get onReadProgress =>
      _readProgressController.stream;

  // Method call handler for native callbacks
  static bool _initialized = false;

  /// Initialize the G8 service
  static void initialize() {
    if (_initialized) return;

    _channel.setMethodCallHandler(_handleMethodCall);
    _initialized = true;
    debugPrint('G8EMVService initialized');
  }

  /// Handle method calls from native Android
  static Future<dynamic> _handleMethodCall(MethodCall call) async {
    debugPrint('G8 Native call: ${call.method}');

    switch (call.method) {
      case 'onG8ReadSuccess':
        final data = Map<String, dynamic>.from(call.arguments as Map);
        // Deliver event to UI immediately, then log to Firebase in background
        _readSuccessController.add(data);
        _logNativeSuccess(data);
        break;

      case 'onG8ReadError':
        final data = Map<String, dynamic>.from(call.arguments as Map);
        // Log native error to Firebase
        await _logNativeError(data);
        _readErrorController.add(data);
        break;

      case 'onG8ReadProgress':
        final data = Map<String, dynamic>.from(call.arguments as Map);
        // Log native progress to Firebase
        await _logNativeProgress(data);
        _readProgressController.add(data);
        break;

      default:
        debugPrint('Unknown method call: ${call.method}');
        await FirebaseLogService.log(
          step: 'NATIVE_UNKNOWN',
          level: LogLevel.warning,
          message: 'Unknown native method call: ${call.method}',
        );
    }
  }

  // ===========================================================================
  // Firebase Logging for Native Events
  // ===========================================================================

  /// Log the full native success data to Firebase - every APDU response in sequence
  static Future<void> _logNativeSuccess(Map<String, dynamic> data) async {
    final responses = data['responses'] as Map<dynamic, dynamic>?;
    final cardType = data['cardType'] as String? ?? 'UNKNOWN';
    final pan = data['pan'] as String? ?? '';
    final expiryDate = data['expiryDate'] as String? ?? '';
    final nativeLog = data['log'] as String? ?? '';
    final issuerCountryCode = data['issuerCountryCode'] as String? ?? '';
    final issuerCountryName = data['issuerCountryName'] as String? ?? '';
    final applicationLabel = data['applicationLabel'] as String? ?? '';
    final deviceCountry = data['deviceCountry'] as Map<dynamic, dynamic>?;

    // Log card type detection
    await FirebaseLogService.log(
      step: 'CARD_TYPE_DETECTED',
      level: LogLevel.success,
      message: 'Card type identified: $cardType'
          '${applicationLabel.isNotEmpty ? " ($applicationLabel)" : ""}',
      rawData: 'cardType=$cardType, applicationLabel=$applicationLabel',
    );

    // Log country details
    if (issuerCountryCode.isNotEmpty) {
      await FirebaseLogService.log(
        step: 'ISSUER_COUNTRY',
        level: LogLevel.info,
        message: 'Issuer Country: $issuerCountryName (code: $issuerCountryCode)',
        rawData: 'issuerCountryCode=$issuerCountryCode',
      );
    }
    if (deviceCountry != null) {
      final localeCountryName = deviceCountry['locale_country_name'] ?? '';
      final simCountry = deviceCountry['sim_country'] ?? '';
      final networkCountry = deviceCountry['network_country'] ?? '';
      await FirebaseLogService.log(
        step: 'DEVICE_COUNTRY',
        level: LogLevel.info,
        message: 'Device Country: $localeCountryName'
            '${simCountry.toString().isNotEmpty ? ", SIM: $simCountry" : ""}'
            '${networkCountry.toString().isNotEmpty ? ", Network: $networkCountry" : ""}',
        rawData:
            'locale=${deviceCountry['locale_country']}, sim=$simCountry, network=$networkCountry',
      );
    }

    // Log each APDU response in order
    if (responses != null) {
      // Sort keys to maintain EMV command sequence
      final sortedKeys = responses.keys.map((k) => k.toString()).toList()
        ..sort(_emvCommandOrder);

      for (final key in sortedKeys) {
        final value = responses[key]?.toString() ?? '';
        final step = _mapKeyToStep(key);

        await FirebaseLogService.logApduExchange(
          step: step,
          description: 'Native response for $key',
          commandHex: _getCommandForKey(key),
          responseHex: value,
          responseLength: value.length ~/ 2,
          isSuccess: _isSuccessResponse(value),
        );
      }
    }

    // Log PAN extraction
    if (pan.isNotEmpty) {
      await FirebaseLogService.logDataExtracted(
        step: 'PAN_EXTRACTED',
        description: 'PAN extracted from card data',
        rawData: 'PAN=$pan (${pan.length} digits)',
      );
    }

    // Log expiry extraction
    if (expiryDate.isNotEmpty) {
      await FirebaseLogService.logDataExtracted(
        step: 'EXPIRY_EXTRACTED',
        description: 'Expiry date extracted from card data',
        rawData: 'EXPIRY=$expiryDate',
      );
    }

    // Log full native log from Kotlin side
    if (nativeLog.isNotEmpty) {
      // Split native log into individual lines and log each as a sub-entry
      final lines = nativeLog.split('\n').where((l) => l.trim().isNotEmpty);
      for (final line in lines) {
        await FirebaseLogService.log(
          step: 'NATIVE_LOG',
          level: _detectLogLevel(line),
          message: line.trim(),
        );
      }
    }
  }

  /// Log native error event to Firebase
  static Future<void> _logNativeError(Map<String, dynamic> data) async {
    final error = data['error'] as String? ?? 'Unknown native error';

    await FirebaseLogService.logError(
      step: 'NATIVE_ERROR',
      message: 'Native card read failed',
      errorDetail: error,
    );
  }

  /// Log native progress event to Firebase
  static Future<void> _logNativeProgress(Map<String, dynamic> data) async {
    final message = data['message'] as String? ?? 'Progress update';

    await FirebaseLogService.log(
      step: 'NATIVE_PROGRESS',
      level: LogLevel.info,
      message: message,
    );
  }

  // ===========================================================================
  // EMV Command Ordering & Mapping Helpers
  // ===========================================================================

  /// Sort EMV command keys in logical execution order
  static int _emvCommandOrder(String a, String b) {
    const order = {
      'PPSE': 0,
      'AID': 1,
      'GPO': 2,
    };
    final orderA = order[a] ?? (a.startsWith('READ_RECORD_') ? 3 : 99);
    final orderB = order[b] ?? (b.startsWith('READ_RECORD_') ? 3 : 99);
    if (orderA != orderB) return orderA.compareTo(orderB);
    return a.compareTo(b);
  }

  /// Map a response key to a meaningful step name
  static String _mapKeyToStep(String key) {
    if (key == 'PPSE') return 'STEP1_SELECT_PPSE';
    if (key == 'AID') return 'STEP3_SELECT_AID';
    if (key == 'GPO') return 'STEP5_GET_PROCESSING_OPTIONS';
    if (key.startsWith('READ_RECORD_')) return 'STEP6_READ_RECORD';
    return 'RESPONSE_$key';
  }

  /// Get the standard APDU command description for a key
  static String _getCommandForKey(String key) {
    if (key == 'PPSE') return '00A404000E325041592E5359532E444446303100';
    if (key == 'AID') return '00A40400[AID_LENGTH][AID_BYTES]00';
    if (key == 'GPO') return '80A80000[PDOL_DATA]00';
    if (key.startsWith('READ_RECORD_')) return '00B2[P1][P2]00';
    return 'UNKNOWN';
  }

  /// Check if a hex response ends with 9000 (success)
  static bool _isSuccessResponse(String hexResponse) {
    return hexResponse.length >= 4 &&
        hexResponse.substring(hexResponse.length - 4).toUpperCase() == '9000';
  }

  /// Detect log level from native log line content
  static LogLevel _detectLogLevel(String line) {
    final lower = line.toLowerCase();
    if (lower.contains('error') || lower.contains('failed')) {
      return LogLevel.error;
    }
    if (lower.contains('warning') || lower.contains('trying next')) {
      return LogLevel.warning;
    }
    if (lower.contains('pan:') ||
        lower.contains('expir') ||
        lower.contains('completed') ||
        lower.contains('success')) {
      return LogLevel.success;
    }
    if (lower.contains('step') || lower.contains('****')) {
      return LogLevel.info;
    }
    return LogLevel.debug;
  }

  // ===========================================================================
  // Public API (unchanged interface)
  // ===========================================================================

  /// Check if G8 reader is available (NFC enabled)
  static Future<bool> isAvailable() async {
    try {
      final result = await _channel.invokeMethod<bool>('isG8Available');
      final available = result ?? false;

      await FirebaseLogService.log(
        step: 'NFC_CHECK',
        level: available ? LogLevel.info : LogLevel.warning,
        message: 'NFC availability check: ${available ? "Available" : "Not available"}',
      );

      return available;
    } catch (e) {
      debugPrint('Error checking G8 availability: $e');
      await FirebaseLogService.logError(
        step: 'NFC_CHECK',
        message: 'Failed to check NFC availability',
        errorDetail: e.toString(),
      );
      return false;
    }
  }

  /// Set transaction parameters before reading the card.
  /// [amount] is the amount in major currency units (e.g., 100.00).
  /// [countryCode] is the ISO 3166-1 numeric code as hex (e.g., "0356" for India).
  /// [currencyCode] is the ISO 4217 numeric code as hex (e.g., "0356" for INR).
  static Future<void> setTransactionParams({
    required double amount,
    String countryCode = '0356',
    String currencyCode = '0356',
  }) async {
    try {
      // Convert amount to 6-byte BCD: amount in minor units, zero-padded
      final amountCents = (amount * 100).round();
      final amountBcd = amountCents.toString().padLeft(12, '0');

      await _channel.invokeMethod('setTransactionParams', {
        'amountBcd': amountBcd,
        'countryCode': countryCode,
        'currencyCode': currencyCode,
      });

      debugPrint('Transaction params set: amount=$amount ($amountBcd), '
          'country=$countryCode, currency=$currencyCode');

      await FirebaseLogService.log(
        step: 'SET_PARAMS',
        level: LogLevel.info,
        message: 'Transaction params: amount=$amount, '
            'country=$countryCode, currency=$currencyCode',
        rawData: 'amountBcd=$amountBcd',
      );
    } catch (e) {
      debugPrint('Error setting transaction params: $e');
    }
  }

  /// Start G8 EMV card reading
  static Future<Map<String, dynamic>> startReading() async {
    try {
      initialize();

      await FirebaseLogService.log(
        step: 'START_READING',
        level: LogLevel.info,
        message: 'Invoking native startG8Reading',
      );

      final result = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('startG8Reading');

      if (result == null) {
        await FirebaseLogService.logError(
          step: 'START_READING',
          message: 'Native returned null response for startG8Reading',
        );
        return {'status': 'error', 'message': 'Null response from native'};
      }

      final resultMap = Map<String, dynamic>.from(result);

      await FirebaseLogService.log(
        step: 'START_READING',
        level: resultMap['status'] == 'started'
            ? LogLevel.success
            : LogLevel.error,
        message:
            'startG8Reading result: ${resultMap['status']} - ${resultMap['message']}',
      );

      return resultMap;
    } on PlatformException catch (e) {
      debugPrint('G8 start reading error: ${e.message}');
      await FirebaseLogService.logError(
        step: 'START_READING',
        message: 'PlatformException starting G8 reading',
        errorDetail: '${e.code}: ${e.message}',
      );
      return {
        'status': 'error',
        'message': e.message ?? 'Unknown error',
        'code': e.code,
      };
    } catch (e) {
      debugPrint('G8 start reading error: $e');
      await FirebaseLogService.logError(
        step: 'START_READING',
        message: 'Exception starting G8 reading',
        errorDetail: e.toString(),
      );
      return {'status': 'error', 'message': e.toString()};
    }
  }

  /// Stop G8 EMV card reading
  static Future<Map<String, dynamic>> stopReading() async {
    try {
      await FirebaseLogService.log(
        step: 'STOP_READING',
        level: LogLevel.info,
        message: 'Invoking native stopG8Reading',
      );

      final result = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('stopG8Reading');

      if (result == null) {
        return {'status': 'error', 'message': 'Null response from native'};
      }

      return Map<String, dynamic>.from(result);
    } on PlatformException catch (e) {
      debugPrint('G8 stop reading error: ${e.message}');
      await FirebaseLogService.logError(
        step: 'STOP_READING',
        message: 'PlatformException stopping G8 reading',
        errorDetail: '${e.code}: ${e.message}',
      );
      return {
        'status': 'error',
        'message': e.message ?? 'Unknown error',
        'code': e.code,
      };
    } catch (e) {
      debugPrint('G8 stop reading error: $e');
      await FirebaseLogService.logError(
        step: 'STOP_READING',
        message: 'Exception stopping G8 reading',
        errorDetail: e.toString(),
      );
      return {'status': 'error', 'message': e.toString()};
    }
  }

  // ── PHASE 4: Full Read Mode ────────────────────────────────────────────────

  /// Enable Full Read Mode — the next G8 card read will also send GENERATE AC
  /// to the physical card, capturing a real ARQC (single-use cryptogram).
  ///
  /// ⚠️ WARNING: This initiates a real payment authorization on the card.
  /// Each enable+tap consumes exactly one ATC counter value on the card.
  static Future<void> enableFullReadMode() async {
    try {
      await _channel.invokeMethod('enableFullReadMode');
      debugPrint('✅ PHASE 4: Full Read Mode enabled');
    } catch (e) {
      debugPrint('⚠️ PHASE 4: Failed to enable Full Read Mode: $e');
    }
  }

  /// Disable Full Read Mode — return to standard read-only mode.
  static Future<void> disableFullReadMode() async {
    try {
      await _channel.invokeMethod('disableFullReadMode');
      debugPrint('✅ PHASE 4: Full Read Mode disabled');
    } catch (e) {
      debugPrint('⚠️ PHASE 4: Failed to disable Full Read Mode: $e');
    }
  }

  // ── END PHASE 4 ────────────────────────────────────────────────────────────

  /// Process G8 read result and convert to standard EMV data format
  static Map<String, String> processG8Result(Map<String, dynamic> g8Data) {
    final responses = <String, String>{};

    final g8Responses = g8Data['responses'] as Map<dynamic, dynamic>?;
    if (g8Responses != null) {
      g8Responses.forEach((key, value) {
        if (value is String) {
          responses[key.toString()] = value;
        }
      });
    }

    _mapG8ResponsesToStandard(responses, g8Data);

    final cardType = g8Data['cardType'] as String? ?? 'UNKNOWN';
    responses['CARD_TYPE'] = cardType;

    final pan = g8Data['pan'] as String?;
    if (pan != null && pan.isNotEmpty) {
      responses['PAN'] = pan;
    }

    final expiry = g8Data['expiryDate'] as String?;
    if (expiry != null && expiry.isNotEmpty) {
      responses['EXPIRY_DATE'] = expiry;
    }

    final log = g8Data['log'] as String?;
    if (log != null) {
      responses['G8_LOG'] = log;
    }

    final issuerCountryCode = g8Data['issuerCountryCode'] as String?;
    if (issuerCountryCode != null && issuerCountryCode.isNotEmpty) {
      responses['ISSUER_COUNTRY_CODE'] = issuerCountryCode;
    }

    final issuerCountryName = g8Data['issuerCountryName'] as String?;
    if (issuerCountryName != null && issuerCountryName.isNotEmpty) {
      responses['ISSUER_COUNTRY_NAME'] = issuerCountryName;
    }

    final applicationLabel = g8Data['applicationLabel'] as String?;
    if (applicationLabel != null && applicationLabel.isNotEmpty) {
      responses['APPLICATION_LABEL'] = applicationLabel;
    }

    return responses;
  }

  /// Map G8 response keys to the format StorageService/HCE expects.
  ///
  /// G8EMVReader.kt now outputs: READ_RECORD_{record}_SFI{sfi}
  /// StorageService expects the same format for most cases, except:
  ///   - SFI 2 records 1-4 use legacy keys: READ_RECORD_1..READ_RECORD_4
  ///
  /// This method ensures both formats are stored so HCE lookup works
  /// regardless of which APDU the POS sends.
  static void _mapG8ResponsesToStandard(
    Map<String, String> responses,
    Map<String, dynamic> g8Data,
  ) {
    final g8Responses = g8Data['responses'] as Map<dynamic, dynamic>?;
    if (g8Responses == null) return;

    // Pattern: READ_RECORD_{record}_SFI{sfi}
    final sfiPattern = RegExp(r'^READ_RECORD_(\d+)_SFI(\d+)$');

    for (final key in g8Responses.keys) {
      final keyStr = key.toString();
      final value = g8Responses[key];
      if (value is! String) continue;

      final match = sfiPattern.firstMatch(keyStr);
      if (match == null) continue;

      final record = int.parse(match.group(1)!);
      final sfi = int.parse(match.group(2)!);

      // Key with SFI is already in responses (copied in processG8Result).
      // Now add the legacy alias that StorageService's commandToKeyMap uses.
      //
      // StorageService maps SFI 2 records 1-4 APDU commands to legacy keys
      // READ_RECORD_1..READ_RECORD_4 (no SFI suffix). Add those aliases so
      // HCE can find them when a POS sends 00B2011400..00B2041400.
      if (sfi == 2 && record >= 1 && record <= 4) {
        final legacyKey = 'READ_RECORD_$record';
        if (!responses.containsKey(legacyKey)) {
          responses[legacyKey] = value;
        }
      }
    }

    // Ensure standard PPSE/AID/GPO keys exist
    if (!responses.containsKey('PPSE') && g8Responses['PPSE'] != null) {
      responses['PPSE'] = g8Responses['PPSE'] as String;
    }
    if (!responses.containsKey('AID') && g8Responses['AID'] != null) {
      responses['AID'] = g8Responses['AID'] as String;
    }
    if (!responses.containsKey('GPO') && g8Responses['GPO'] != null) {
      responses['GPO'] = g8Responses['GPO'] as String;
    }
  }

  /// Get card type from G8 data
  static String getCardType(Map<String, dynamic> g8Data) {
    return g8Data['cardType'] as String? ?? 'UNKNOWN';
  }

  /// Get PAN from G8 data
  static String? getPAN(Map<String, dynamic> g8Data) {
    final pan = g8Data['pan'] as String?;
    return pan?.isNotEmpty == true ? pan : null;
  }

  /// Get expiry date from G8 data
  static String? getExpiryDate(Map<String, dynamic> g8Data) {
    final expiry = g8Data['expiryDate'] as String?;
    return expiry?.isNotEmpty == true ? expiry : null;
  }

  /// Get reading log from G8 data
  static String? getLog(Map<String, dynamic> g8Data) {
    return g8Data['log'] as String?;
  }

  /// Get issuer country name from G8 data
  static String? getIssuerCountry(Map<String, dynamic> g8Data) {
    final name = g8Data['issuerCountryName'] as String?;
    return name?.isNotEmpty == true ? name : null;
  }

  /// Get application label from G8 data
  static String? getApplicationLabel(Map<String, dynamic> g8Data) {
    final label = g8Data['applicationLabel'] as String?;
    return label?.isNotEmpty == true ? label : null;
  }

  /// Get device country info from G8 data
  static Map<String, String>? getDeviceCountry(Map<String, dynamic> g8Data) {
    final dc = g8Data['deviceCountry'] as Map<dynamic, dynamic>?;
    if (dc == null) return null;
    return dc.map((k, v) => MapEntry(k.toString(), v.toString()));
  }

  /// Dispose the service
  static void dispose() {
    _readSuccessController.close();
    _readErrorController.close();
    _readProgressController.close();
    _initialized = false;
  }
}

/// G8 EMV Reader Mode
enum G8ReaderMode {
  standard,
  g8;
}

/// Extension to convert G8 data to VirtualCardDisplay
extension G8DataExtension on Map<String, dynamic> {
  Map<String, dynamic> toVirtualCardData() {
    final cardType = this['cardType'] as String? ?? 'VISA';
    final pan = this['pan'] as String? ?? '';
    final expiry = this['expiryDate'] as String? ?? '';

    String displayPan = pan;
    if (pan.length >= 16) {
      displayPan = '**** **** **** ${pan.substring(pan.length - 4)}';
    }

    return {
      'cardNumber': displayPan,
      'expiryDate': expiry,
      'cardHolderName': 'CARD HOLDER',
      'cardType': cardType,
      'isActive': true,
    };
  }
}