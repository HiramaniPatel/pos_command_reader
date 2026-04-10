import 'dart:async';

import 'package:flutter/material.dart';

import '../models/pos_interaction.dart';
import '../services/firebase_log_service.dart';
import '../services/g8_emv_service.dart';
import '../services/storage_service.dart';
import '../widgets/card_display_widget.dart';

/// G8 EMV Reader Screen
///
/// This screen provides an interface for reading EMV cards using the G8 reader.
///
/// Features:
/// - Standard EMV card reading (PPSE -> AID -> GPO -> READ RECORD)
/// - Automatic card type detection (VISA, MasterCard, RuPay)
/// - PAN and expiry date extraction
/// - Detailed sequential logging to Firebase with device info
/// - Data storage compatible with existing StorageService
class G8EMVReaderScreen extends StatefulWidget {
  const G8EMVReaderScreen({Key? key}) : super(key: key);

  @override
  State<G8EMVReaderScreen> createState() => _G8EMVReaderScreenState();
}

class _G8EMVReaderScreenState extends State<G8EMVReaderScreen> {
  bool _isScanning = false;
  bool _isG8Available = false;
  String _statusMessage = 'Initializing...';
  List<String> _logEntries = [];
  Map<String, dynamic>? _lastReadData;
  Map<String, dynamic>? _validationResult;

  // PHASE 4: Full Read Mode toggle — when ON, GENERATE AC is sent to physical card
  bool _isFullReadMode = false;

  // Transaction amount for GPO/PDOL
  final TextEditingController _amountController =
      TextEditingController(text: '100.00');

  // Stream subscriptions
  StreamSubscription? _successSubscription;
  StreamSubscription? _errorSubscription;
  StreamSubscription? _progressSubscription;

  @override
  void initState() {
    super.initState();
    _initializeG8Service();
  }

  @override
  void dispose() {
    _stopReading();
    _successSubscription?.cancel();
    _errorSubscription?.cancel();
    _progressSubscription?.cancel();
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _initializeG8Service() async {
    G8EMVService.initialize();

    await FirebaseLogService.log(
      step: 'SCREEN_INIT',
      level: LogLevel.info,
      message: 'G8 EMV Reader screen initialized',
    );

    final available = await G8EMVService.isAvailable();

    setState(() {
      _isG8Available = available;
      _statusMessage = available
          ? 'G8 Reader ready. Tap card to read.'
          : 'NFC not available on this device';
    });

    if (available) {
      _setupG8Listeners();
      _startG8Reading();
    }
  }

  void _setupG8Listeners() {
    _successSubscription = G8EMVService.onReadSuccess.listen((data) {
      _handleG8Success(data);
    });

    _errorSubscription = G8EMVService.onReadError.listen((data) {
      _handleG8Error(data);
    });

    _progressSubscription = G8EMVService.onReadProgress.listen((data) {
      _handleG8Progress(data);
    });
  }

  Future<void> _startG8Reading() async {
    if (!_isG8Available) {
      _showSnackBar('G8 Reader not available');
      return;
    }

    setState(() {
      _isScanning = true;
      _logEntries.clear();
      _statusMessage = 'Hold your card near the device...';
    });

    // Set dynamic transaction amount before reading
    final amount = double.tryParse(_amountController.text) ?? 100.00;
    await G8EMVService.setTransactionParams(amount: amount);
    _log('Transaction amount set: ${amount.toStringAsFixed(2)}');

    // Start a new Firebase logging session
    await FirebaseLogService.startSession();
    _log('Session started: ${FirebaseLogService.currentSessionId}');
    _log(
        'Device: ${FirebaseLogService.deviceDetails?.displayName ?? "Unknown"}');

    final result = await G8EMVService.startReading();

    if (result['status'] == 'error') {
      setState(() {
        _statusMessage = 'Error: ${result['message']}';
        _isScanning = false;
      });

      // End session with error
      await FirebaseLogService.endSession(
        status: 'ERROR',
        errorMessage: result['message'] as String?,
      );
    } else {
      _log('G8 Reader started: ${result['message']}');
    }
  }

  /// PHASE 4: Toggle Full Read Mode with a warning dialog on enable.
  Future<void> _toggleFullReadMode(bool enable) async {
    if (enable) {
      // Show confirmation dialog before enabling
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Enable Full Read Mode?'),
          content: const Text(
            'Full Read Mode sends a GENERATE AC command to the physical card.\n\n'
            '⚠️  This initiates a real payment authorization on the card.\n'
            '⚠️  Each tap consumes one ATC counter value (single-use).\n\n'
            'Only enable this if you need a real ARQC for an online POS terminal.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Enable', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    setState(() => _isFullReadMode = enable);
    if (enable) {
      await G8EMVService.enableFullReadMode();
      _log('PHASE 4: Full Read Mode ENABLED — next tap will send GENERATE AC to card');
    } else {
      await G8EMVService.disableFullReadMode();
      _log('PHASE 4: Full Read Mode DISABLED — standard read only');
    }
  }

  Future<void> _stopReading() async {
    await G8EMVService.stopReading();

    // End session if still in progress
    if (FirebaseLogService.currentSessionId != null) {
      await FirebaseLogService.endSession(
        status: 'CANCELLED',
        errorMessage: 'User stopped reading',
      );
    }

    if (mounted) {
      setState(() {
        _isScanning = false;
      });
    }
  }

  void _handleG8Success(Map<String, dynamic> data) async {
    // Stop NFC reader mode immediately to prevent duplicate tag discoveries
    await G8EMVService.stopReading();

    setState(() {
      _isScanning = false;
    });

    // Check if read completed fully or was interrupted
    final readComplete = data['readComplete'] as bool? ?? true;
    final partialError = data['partialError'] as String? ?? '';
    final isPartial = !readComplete && partialError.isNotEmpty;

    // Process the G8 result
    final responses = G8EMVService.processG8Result(data);
    final cardType = G8EMVService.getCardType(data);
    final pan = G8EMVService.getPAN(data);
    final expiry = G8EMVService.getExpiryDate(data);
    final log = G8EMVService.getLog(data);

    // Add native log lines to UI
    if (log != null) {
      _log(log);
    }

    final issuerCountry = G8EMVService.getIssuerCountry(data);
    final appLabel = G8EMVService.getApplicationLabel(data);
    final deviceCountry = G8EMVService.getDeviceCountry(data);

    _log(isPartial ? '=== G8 PARTIAL READ ===' : '=== G8 READ SUCCESS ===');
    if (isPartial) _log('Interrupted: $partialError');
    _log('Card Type: $cardType');
    if (appLabel != null) _log('Application: $appLabel');
    if (pan != null) _log('PAN: $pan');
    if (expiry != null) _log('Expiry: $expiry');
    if (issuerCountry != null) _log('Issuer Country: $issuerCountry');
    if (deviceCountry != null) {
      _log(
          'Device Country: ${deviceCountry['locale_country_name'] ?? 'Unknown'}');
      if (deviceCountry.containsKey('sim_country')) {
        _log('SIM Country: ${deviceCountry['sim_country']}');
      }
    }
    _log('Responses: ${responses.length} commands');

    // PHASE 4: Full Read Mode result indicators
    final hasRealCryptogram = responses['HAS_REAL_CRYPTOGRAM'] == 'true';
    final cardDeclined = responses['REAL_CRYPTOGRAM_AAC'] == 'true';
    if (hasRealCryptogram) {
      _log('🔑 PHASE 4: Real ARQC captured — single-use cryptogram stored');
      if (cardDeclined) {
        _log('⚠️ PHASE 4: Card returned AAC — card declined this transaction');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('⚠️ Card declined (AAC) — re-read card before using POS mode'),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 5),
            ),
          );
        }
      } else {
        _log('✅ PHASE 4: ARQC/TC stored — tap POS now before the next card read');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('🔑 Real ARQC captured — go to POS Mode and tap the terminal'),
              backgroundColor: Colors.green,
              duration: Duration(seconds: 5),
            ),
          );
        }
      }
      // Auto-disable Full Read Mode after one successful capture
      setState(() => _isFullReadMode = false);
      await G8EMVService.disableFullReadMode();
    }

    // Log every individual response with its hex data
    await FirebaseLogService.log(
      step: 'RESULT_SUMMARY',
      level: isPartial ? LogLevel.warning : LogLevel.success,
      message:
          '${isPartial ? "Partial read" : "Card read complete"} - Type: $cardType, PAN: ${pan ?? "N/A"}, '
          'Expiry: ${expiry ?? "N/A"}, Commands: ${responses.length}'
          '${isPartial ? ", Error: $partialError" : ""}',
      rawData: responses.keys.join(', '),
    );

    // Log each response key-value for deep analysis
    for (final entry in responses.entries) {
      if (entry.key == 'G8_LOG' || entry.key == 'CARD_TYPE') continue;
      await FirebaseLogService.log(
        step: 'RESPONSE_DATA',
        level: LogLevel.debug,
        message: '${entry.key} response data',
        rawData: entry.value,
        responseHex: entry.value,
        responseLength: entry.value.length ~/ 2,
      );
    }

    // Run validation
    final validation = StorageService.validateEMVData(responses);
    _log('Validation: ${validation['isValid'] ? 'PASSED' : 'HAS ISSUES'}');
    for (final err in (validation['errors'] as List)) {
      _log('  ERROR: $err');
    }
    for (final warn in (validation['warnings'] as List)) {
      _log('  WARN: $warn');
    }

    // Store the data (works for both full and partial reads)
    await _storeG8Data(data, responses);

    setState(() {
      _lastReadData = data;
      _validationResult = validation;
      _statusMessage = isPartial
          ? 'Partial read - Type: $cardType${pan != null ? " (PAN found)" : ""}'
          : 'Card read successfully! Type: $cardType';
    });

    // End Firebase session
    await FirebaseLogService.endSession(
      status: isPartial ? 'PARTIAL' : 'SUCCESS',
      cardType: cardType,
      pan: pan,
      expiryDate: expiry,
      totalCommands: responses.length,
      errorMessage: isPartial ? partialError : null,
    );

    // Refresh UI logs from Firebase service
    _refreshLogsFromFirebase();

    // Always show dialog when we have card details (PAN or cardType detected)
    if (pan != null || cardType != 'UNKNOWN') {
      _showSuccessDialog(data, responses, isPartial: isPartial);
    } else if (isPartial) {
      _showSnackBar('Card removed too early - no card details recovered');
    }
  }

  void _handleG8Error(Map<String, dynamic> data) async {
    final error = data['error'] as String? ?? 'Unknown error';

    setState(() {
      _isScanning = false;
      _statusMessage = 'Error: $error';
    });

    _log('=== G8 READ ERROR ===');
    _log('Error: $error');

    // End Firebase session with error
    await FirebaseLogService.endSession(
      status: 'ERROR',
      errorMessage: error,
    );

    _refreshLogsFromFirebase();
    _showSnackBar('Error reading card: $error');
  }

  void _handleG8Progress(Map<String, dynamic> data) {
    final message = data['message'] as String? ?? '';
    _log('Progress: $message');

    setState(() {
      _statusMessage = message;
    });
  }

  Future<void> _storeG8Data(
    Map<String, dynamic> g8Data,
    Map<String, String> responses,
  ) async {
    try {
      // Validate required keys before calling StorageService which throws
      // if PPSE/AID/GPO are missing. This can happen when G8 native returns
      // success but GPO failed for all AIDs (partial read).
      final hasPPSE = responses.containsKey('PPSE');
      final hasAID = responses.containsKey('AID');
      final hasGPO = responses.containsKey('GPO');

      if (!hasPPSE || !hasAID || !hasGPO) {
        final missing = [
          if (!hasPPSE) 'PPSE',
          if (!hasAID) 'AID',
          if (!hasGPO) 'GPO',
        ].join(', ');

        _log(
            'WARNING: Missing core commands ($missing) - storing partial data');
        await FirebaseLogService.logError(
          step: 'STORE_DATA',
          message: 'Missing core EMV commands: $missing. '
              'Card data is partial - GPO may have failed for all AIDs.',
          rawData: 'Available keys: ${responses.keys.join(", ")}',
        );

        // Still store the virtual card display if we have PAN/expiry
        final cardData = g8Data.toVirtualCardData();
        if ((g8Data['pan'] as String?)?.isNotEmpty == true) {
          final virtualCard = VirtualCardDisplay(
            cardNumber: cardData['cardNumber'] as String,
            expiryDate: cardData['expiryDate'] as String,
            cardHolderName: cardData['cardHolderName'] as String,
            cardType: cardData['cardType'] as String,
            isActive: cardData['isActive'] as bool,
          );
          await StorageService.storeVirtualCardDisplay(virtualCard);
          _log('Partial data: Virtual card stored (PAN available)');
        }
        return;
      }

      await FirebaseLogService.log(
        step: 'STORE_DATA',
        level: LogLevel.info,
        message: 'Storing EMV data locally (${responses.length} entries)',
      );

      // Include the amount used during card read so POS mode can detect mismatches
      final readAmount = _amountController.text;
      responses['READ_AMOUNT'] = readAmount;

      await StorageService.storeFixedEMVData(responses);

      final cardData = g8Data.toVirtualCardData();
      final virtualCard = VirtualCardDisplay(
        cardNumber: cardData['cardNumber'] as String,
        expiryDate: cardData['expiryDate'] as String,
        cardHolderName: cardData['cardHolderName'] as String,
        cardType: cardData['cardType'] as String,
        isActive: cardData['isActive'] as bool,
      );

      await StorageService.storeVirtualCardDisplay(virtualCard);

      _log('Data stored successfully');
      await FirebaseLogService.log(
        step: 'STORE_DATA',
        level: LogLevel.success,
        message: 'EMV data stored successfully to local storage',
      );
    } catch (e) {
      _log('Error storing data: $e');
      await FirebaseLogService.logError(
        step: 'STORE_DATA',
        message: 'Failed to store EMV data locally',
        errorDetail: e.toString(),
      );
    }
  }

  /// Refresh the UI log list from Firebase service's current session logs
  void _refreshLogsFromFirebase() {
    final firebaseLogs = FirebaseLogService.getCurrentSessionFormattedLogs();
    setState(() {
      _logEntries = [...firebaseLogs];
    });
  }

  void _log(String message) {
    debugPrint('[G8] $message');
    setState(() {
      _logEntries.add(message);
    });
  }

  void _showSuccessDialog(
    Map<String, dynamic> data,
    Map<String, String> responses, {
    bool isPartial = false,
  }) {
    final cardType = G8EMVService.getCardType(data);
    final pan = G8EMVService.getPAN(data) ?? 'N/A';
    final expiry = G8EMVService.getExpiryDate(data) ?? 'N/A';
    final device =
        FirebaseLogService.deviceDetails?.displayName ?? 'Unknown Device';
    final issuerCountry = G8EMVService.getIssuerCountry(data);
    final appLabel = G8EMVService.getApplicationLabel(data);
    final deviceCountry = G8EMVService.getDeviceCountry(data);
    final partialError = data['partialError'] as String? ?? '';

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isPartial ? 'Partial Card Read' : 'Card Read Successfully'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isPartial) ...[
              Text(
                'Card was removed early but data was recovered.',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.orange.shade700,
                    fontStyle: FontStyle.italic),
              ),
              if (partialError.isNotEmpty)
                Text(
                  partialError,
                  style: TextStyle(fontSize: 11, color: Colors.orange.shade600),
                ),
              const SizedBox(height: 8),
            ],
            Text(
                'Card Type: $cardType${appLabel != null ? " ($appLabel)" : ""}'),
            const SizedBox(height: 8),
            Text('PAN: $pan'),
            const SizedBox(height: 8),
            Text('Expiry: $expiry'),
            const SizedBox(height: 8),
            if (issuerCountry != null) ...[
              Text('Issuer Country: $issuerCountry'),
              const SizedBox(height: 8),
            ],
            Text('Commands: ${responses.length}'),
            const Divider(),
            Text('Device: $device',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 4),
            if (deviceCountry != null)
              Text(
                  'Device Country: ${deviceCountry['locale_country_name'] ?? 'Unknown'}'
                  '${deviceCountry.containsKey('sim_country') ? " | SIM: ${deviceCountry['sim_country']}" : ""}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 4),
            Text('Logs: ${FirebaseLogService.currentLogCount} entries sent',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              Navigator.pop(context, true);
            },
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final device =
        FirebaseLogService.deviceDetails?.displayName ?? 'Unknown Device';

    return Scaffold(
      appBar: AppBar(
        title: const Text('G8 EMV Card Reader'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _isScanning ? null : _startG8Reading,
            tooltip: 'Restart reading',
          ),
        ],
      ),
      body: Column(
        children: [
          // Device Info Bar
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: Colors.blueGrey.shade50,
            child: Row(
              children: [
                const Icon(Icons.phone_android,
                    size: 16, color: Colors.blueGrey),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Device: $device',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.blueGrey,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (FirebaseLogService.currentSessionId != null)
                  Text(
                    'Logs: ${FirebaseLogService.currentLogCount}',
                    style:
                        const TextStyle(fontSize: 11, color: Colors.blueGrey),
                  ),
              ],
            ),
          ),

          // Transaction Amount Input
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.attach_money, size: 20, color: Colors.green),
                  const SizedBox(width: 8),
                  const Text(
                    'Amount:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _amountController,
                      enabled: !_isScanning,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        isDense: true,
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                        border: OutlineInputBorder(),
                        hintText: '100.00',
                      ),
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'INR',
                    style: TextStyle(
                        color: Colors.grey.shade600,
                        fontSize: 12,
                        fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
          ),

          // Status Card
          Card(
            margin: const EdgeInsets.all(16),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        _isScanning ? Icons.nfc : Icons.credit_card,
                        size: 48,
                        color: _isScanning
                            ? Colors.green
                            : (_isG8Available ? Colors.blue : Colors.grey),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _statusMessage,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_isScanning) ...[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(),
                  ],
                ],
              ),
            ),
          ),

          // Card Display (shown after successful read)
          if (_lastReadData != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: CardDisplayWidget(
                pan: _lastReadData!['pan'] as String?,
                expiryDate: _lastReadData!['expiryDate'] as String?,
                cardType: _lastReadData!['cardType'] as String? ?? 'UNKNOWN',
                applicationLabel: _lastReadData!['applicationLabel'] as String?,
                issuerCountry: _lastReadData!['issuerCountryName'] as String?,
              ),
            ),

          if (_lastReadData != null) const SizedBox(height: 8),

          // Validation status
          if (_validationResult != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: (_validationResult!['isValid'] as bool)
                      ? Colors.green.shade50
                      : Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: (_validationResult!['isValid'] as bool)
                        ? Colors.green.shade200
                        : Colors.orange.shade200,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      (_validationResult!['isValid'] as bool)
                          ? Icons.check_circle
                          : Icons.warning,
                      size: 16,
                      color: (_validationResult!['isValid'] as bool)
                          ? Colors.green
                          : Colors.orange,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        (_validationResult!['isValid'] as bool)
                            ? 'All EMV data validated - ${_validationResult!['validRecords']}/${_validationResult!['totalRecords']} records OK'
                            : 'Validation issues: ${(_validationResult!['errors'] as List).length} errors, ${(_validationResult!['warnings'] as List).length} warnings',
                        style: TextStyle(
                          fontSize: 12,
                          color: (_validationResult!['isValid'] as bool)
                              ? Colors.green.shade700
                              : Colors.orange.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          if (_validationResult != null) const SizedBox(height: 8),

          // Log Section
          Expanded(
            child: Card(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Reading Log (${_logEntries.length})',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (_logEntries.isNotEmpty)
                          TextButton(
                            onPressed: () =>
                                setState(() => _logEntries.clear()),
                            child: const Text('Clear'),
                          ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: _logEntries.length,
                      itemBuilder: (context, index) {
                        final entry = _logEntries[index];
                        final isError = entry.toLowerCase().contains('error');
                        final isSuccess =
                            entry.toLowerCase().contains('success') ||
                                entry.contains('===');

                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            entry,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: isError
                                  ? Colors.red.shade700
                                  : isSuccess
                                      ? Colors.green.shade700
                                      : Colors.black87,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // PHASE 4: Full Read Mode Toggle
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Container(
              decoration: BoxDecoration(
                color: _isFullReadMode
                    ? Colors.orange.shade50
                    : Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _isFullReadMode ? Colors.orange : Colors.grey.shade300,
                ),
              ),
              child: SwitchListTile(
                title: const Text(
                  'Full Read Mode (Phase 4)',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                subtitle: Text(
                  _isFullReadMode
                      ? '⚠️  GENERATE AC will be sent to card — single-use cryptogram. Card ATC will increment.'
                      : 'Standard read only. Enable to capture real ARQC for online POS terminals.',
                  style: TextStyle(
                    fontSize: 12,
                    color: _isFullReadMode ? Colors.orange.shade800 : Colors.grey.shade600,
                  ),
                ),
                value: _isFullReadMode,
                activeColor: Colors.orange,
                onChanged: _isScanning
                    ? null
                    : (val) => _toggleFullReadMode(val),
              ),
            ),
          ),

          // Action Buttons
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isScanning ? _stopReading : _startG8Reading,
                    icon: Icon(_isScanning ? Icons.stop : Icons.play_arrow),
                    label: Text(_isScanning ? 'Stop' : 'Start Reading'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isScanning ? Colors.red : Colors.green,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
