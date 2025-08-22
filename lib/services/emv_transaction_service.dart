import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/emv_transaction_models.dart';

class EMVTransactionService {
  static const String _transactionHistoryKey = 'emv_transaction_history';
  static const String _virtualCardKey = 'virtual_card_profile';
  static late SharedPreferences _prefs;

  static void initialize(SharedPreferences prefs) {
    _prefs = prefs;
  }

  // Virtual Card Management
  static Future<void> createVirtualCard(Map<String, String> emvData,
      String cardType, Map<String, String>? cardDetails) async {
    final virtualCard = VirtualCardProfile(
      cardType: cardType,
      cardNumber: cardDetails?['maskedPAN'],
      expiryDate: cardDetails?['expiry'],
      cardholderName: cardDetails?['holderName'],
      emvData: emvData,
      lastUsed: DateTime.now(),
      transactionCount: 0,
    );

    await _prefs.setString(_virtualCardKey, json.encode(virtualCard.toJson()));
    print('💳 Virtual $cardType card created successfully');
  }

  static VirtualCardProfile? getVirtualCard() {
    final jsonString = _prefs.getString(_virtualCardKey);
    if (jsonString == null) return null;

    try {
      return VirtualCardProfile.fromJson(json.decode(jsonString));
    } catch (e) {
      print('Error loading virtual card: $e');
      return null;
    }
  }

  static Future<void> updateVirtualCardUsage() async {
    final card = getVirtualCard();
    if (card == null) return;

    final updatedCard = VirtualCardProfile(
      cardType: card.cardType,
      cardNumber: card.cardNumber,
      expiryDate: card.expiryDate,
      cardholderName: card.cardholderName,
      emvData: card.emvData,
      lastUsed: DateTime.now(),
      transactionCount: card.transactionCount + 1,
    );

    await _prefs.setString(_virtualCardKey, json.encode(updatedCard.toJson()));
  }

  // Transaction Simulation
  static Future<EMVTransaction> simulateTransaction({
    required String amount,
    required String currency,
    required String merchantName,
    required Map<String, String> emvData,
    required String cardType,
  }) async {
    final transactionId = _generateTransactionId();
    final terminalId =
        'TERM_${Random().nextInt(9999).toString().padLeft(4, '0')}';

    print('🏦 Starting EMV Transaction Simulation');
    print('Transaction ID: $transactionId');
    print('Amount: $amount $currency');
    print('Merchant: $merchantName');
    print('Card Type: $cardType');

    final transaction = EMVTransaction(
      transactionId: transactionId,
      amount: amount,
      currency: currency,
      cardType: cardType,
      timestamp: DateTime.now(),
      terminalId: terminalId,
      merchantName: merchantName,
      status: TransactionStatus.initialized,
      commands: [],
    );

    // Simulate EMV command sequence
    final commands = await _simulateEMVCommandSequence(emvData, cardType);

    // Determine transaction outcome
    final isApproved = _determineTransactionOutcome(commands, amount, cardType);

    final finalTransaction = EMVTransaction(
      transactionId: transactionId,
      amount: amount,
      currency: currency,
      cardType: cardType,
      timestamp: DateTime.now(),
      terminalId: terminalId,
      merchantName: merchantName,
      status:
          isApproved ? TransactionStatus.approved : TransactionStatus.declined,
      commands: commands,
      authCode: isApproved ? _generateAuthCode() : null,
      responseCode: isApproved ? '00' : '05', // 00=Approved, 05=Declined
    );

    // Store transaction
    await _storeTransaction(finalTransaction);

    // Update virtual card usage
    await updateVirtualCardUsage();

    print('🏦 Transaction ${isApproved ? 'APPROVED' : 'DECLINED'}');
    return finalTransaction;
  }

  static Future<List<EMVCommand>> _simulateEMVCommandSequence(
      Map<String, String> emvData, String cardType) async {
    final commands = <EMVCommand>[];

    // Standard EMV sequence with realistic timing (EXISTING - DO NOT CHANGE)
    final sequence = [
      {'name': 'PPSE', 'delay': 50},
      {'name': 'AID', 'delay': 30},
      {'name': 'GPO', 'delay': 100},
      {'name': 'READ_RECORD_1', 'delay': 40},
      {'name': 'READ_RECORD_2', 'delay': 35},
      {'name': 'READ_RECORD_3', 'delay': 35},
      {'name': 'READ_RECORD_4', 'delay': 35},
    ];

    // Add card-specific commands
    if (cardType == 'VISA') {
      sequence.addAll([
        {
          'name': 'READ_RECORD_3_SFI1',
          'delay': 30
        }, // Your critical command (EXISTING)
        {'name': 'READ_RECORD_5_SFI1', 'delay': 30}, // (EXISTING)
        {'name': 'READ_RECORD_4_SFI3', 'delay': 35}, // 🆕 NEW VISA SFI3 COMMAND
        {
          'name': 'READ_RECORD_3_SFI4',
          'delay': 35
        }, // 🆕 PREVIOUS VISA SFI4 COMMAND
      ]);
      print(
          '📋 ENHANCED VISA sequence: Added READ_RECORD_4_SFI3 (00B2041C00) and READ_RECORD_3_SFI4 (00B2032400)');
    } else if (cardType == 'MASTERCARD') {
      // Keep MasterCard logic unchanged
      sequence.addAll([
        {'name': 'GENERATE_AC_ARQC', 'delay': 80},
        {'name': 'GENERATE_AC_TC', 'delay': 70},
      ]);
    }
    // RuPay cards use standard sequence only (unchanged)

    for (final step in sequence) {
      final startTime = DateTime.now();

      // Simulate processing delay
      await Future.delayed(Duration(milliseconds: step['delay'] as int));

      final endTime = DateTime.now();
      final processingTime = endTime.difference(startTime).inMilliseconds;

      final hasResponse = emvData.containsKey(step['name']);

      commands.add(EMVCommand(
        name: step['name'] as String,
        command: _getCommandHex(step['name'] as String, cardType),
        response: hasResponse ? emvData[step['name']] : null,
        timestamp: startTime,
        processingTimeMs: processingTime,
        successful: hasResponse,
      ));

      final isNewSFI3Command = step['name'] == 'READ_RECORD_4_SFI3';
      final isNewSFI4Command = step['name'] == 'READ_RECORD_3_SFI4';

      if (isNewSFI3Command) {
        print(
            '🆕 NEW VISA SFI3 COMMAND: ${step['name']}: ${hasResponse ? 'SUCCESS' : 'FAILED'} (${processingTime}ms)');
      } else if (isNewSFI4Command) {
        print(
            '🆕 NEW VISA SFI4 COMMAND: ${step['name']}: ${hasResponse ? 'SUCCESS' : 'FAILED'} (${processingTime}ms)');
      } else {
        print(
            '✅ ${step['name']}: ${hasResponse ? 'SUCCESS' : 'FAILED'} (${processingTime}ms)');
      }
    }

    return commands;
  }

  static String _getCommandHex(String commandName, String cardType) {
    final commandMap = {
      // Standard commands (EXISTING - DO NOT CHANGE)
      'PPSE': '00A404000E325041592E5359532E444446303100',
      'AID': cardType == 'RUPAY'
          ? '00A4040008A000000524101000'
          : cardType == 'MASTERCARD'
              ? '00A4040007A000000004101000'
              : '00A4040007A000000003101000',
      'GPO':
          '80A8000023832136000000000000010000000000000000084000000000008402501200112233440',

      // SFI 2 READ RECORD commands (EXISTING - DO NOT CHANGE)
      'READ_RECORD_1': '00B2011400',
      'READ_RECORD_2': '00B2021400',
      'READ_RECORD_3': '00B2031400',
      'READ_RECORD_4': '00B2041400',

      // VISA-specific commands (EXISTING + NEW)
      'READ_RECORD_3_SFI1':
          '00B2030C00', // Your critical VISA command (EXISTING)
      'READ_RECORD_5_SFI1': '00B2050C00', // (EXISTING)
      'READ_RECORD_4_SFI3': '00B2041C00', // 🆕 NEW VISA SFI3 COMMAND
      'READ_RECORD_3_SFI4': '00B2032400', // 🆕 PREVIOUS VISA SFI4 COMMAND

      // MasterCard-specific commands (EXISTING - DO NOT CHANGE)
      'GENERATE_AC_ARQC':
          '80AE10004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
      'GENERATE_AC_TC':
          '80AE50004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
    };

    return commandMap[commandName] ?? '00000000';
  }

  static bool _determineTransactionOutcome(
      List<EMVCommand> commands, String amount, String cardType) {
    // Realistic approval logic (EXISTING BASE LOGIC - DO NOT CHANGE)
    final successfulCommands = commands.where((c) => c.successful).length;
    final totalCommands = commands.length;
    final successRate = successfulCommands / totalCommands;

    // Basic approval criteria (EXISTING - DO NOT CHANGE)
    bool hasRequiredCommands =
        commands.any((c) => c.name == 'PPSE' && c.successful) &&
            commands.any((c) => c.name == 'AID' && c.successful);

    // Amount-based logic (EXISTING - DO NOT CHANGE)
    final amountValue = double.tryParse(amount) ?? 0;
    bool amountAllowed = amountValue <= 1000; // $1000 daily limit simulation

    // Enhanced card-specific logic for VISA
    bool cardSpecificApproval = true;
    if (cardType == 'VISA') {
      // VISA requires the critical command (EXISTING)
      final hasCriticalCommand =
          commands.any((c) => c.name == 'READ_RECORD_3_SFI1' && c.successful);

      // ENHANCED: Consider new commands as additional verification (optional)
      final hasSFI3Command =
          commands.any((c) => c.name == 'READ_RECORD_4_SFI3' && c.successful);
      final hasSFI4Command =
          commands.any((c) => c.name == 'READ_RECORD_3_SFI4' && c.successful);

      // Any of the critical commands should succeed for approval
      cardSpecificApproval =
          hasCriticalCommand || hasSFI3Command || hasSFI4Command;

      if (hasCriticalCommand && hasSFI3Command && hasSFI4Command) {
        print('🎯 ULTIMATE VISA APPROVAL: All critical commands successful');
      } else if (hasCriticalCommand && (hasSFI3Command || hasSFI4Command)) {
        print(
            '🎯 ENHANCED VISA APPROVAL: Critical + additional commands successful');
      } else if (hasCriticalCommand) {
        print('🎯 STANDARD VISA APPROVAL: Critical command successful');
      } else if (hasSFI3Command) {
        print('🆕 NEW VISA SFI3 APPROVAL: SFI3 command successful');
      } else if (hasSFI4Command) {
        print('🆕 NEW VISA SFI4 APPROVAL: SFI4 command successful');
      }
    }
    // Keep MasterCard and RuPay logic unchanged

    final approved = hasRequiredCommands &&
        amountAllowed &&
        cardSpecificApproval &&
        successRate > 0.7; // 70% command success rate

    return approved;
  }

  static String _generateTransactionId() {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final random = Random().nextInt(999);
    return 'TXN_${timestamp}_$random';
  }

  static String _generateAuthCode() {
    return Random().nextInt(999999).toString().padLeft(6, '0');
  }

  // Transaction History Management
  static Future<void> _storeTransaction(EMVTransaction transaction) async {
    final transactions = getTransactionHistory();
    transactions.insert(0, transaction); // Add to beginning

    // Keep last 50 transactions
    if (transactions.length > 50) {
      transactions.removeRange(50, transactions.length);
    }

    final jsonList = transactions.map((t) => t.toJson()).toList();
    await _prefs.setString(_transactionHistoryKey, json.encode(jsonList));
  }

  static List<EMVTransaction> getTransactionHistory() {
    final jsonString = _prefs.getString(_transactionHistoryKey);
    if (jsonString == null) return [];

    try {
      final List<dynamic> jsonList = json.decode(jsonString);
      return jsonList.map((json) => EMVTransaction.fromJson(json)).toList();
    } catch (e) {
      print('Error loading transaction history: $e');
      return [];
    }
  }

  static Future<void> clearTransactionHistory() async {
    await _prefs.remove(_transactionHistoryKey);
  }

  // Analytics
  static Map<String, dynamic> getTransactionAnalytics() {
    final transactions = getTransactionHistory();
    if (transactions.isEmpty) return {};

    final approved = transactions
        .where((t) => t.status == TransactionStatus.approved)
        .length;
    final declined = transactions
        .where((t) => t.status == TransactionStatus.declined)
        .length;
    final totalAmount = transactions.fold<double>(
        0, (sum, t) => sum + (double.tryParse(t.amount) ?? 0));

    final cardTypes = <String, int>{};
    for (final transaction in transactions) {
      cardTypes[transaction.cardType] =
          (cardTypes[transaction.cardType] ?? 0) + 1;
    }

    return {
      'totalTransactions': transactions.length,
      'approvedCount': approved,
      'declinedCount': declined,
      'approvalRate': transactions.isNotEmpty
          ? (approved / transactions.length * 100).toStringAsFixed(1)
          : '0',
      'totalAmount': totalAmount.toStringAsFixed(2),
      'cardTypeBreakdown': cardTypes,
      'lastTransaction': transactions.isNotEmpty
          ? transactions.first.timestamp.toIso8601String()
          : null,
    };
  }
}
