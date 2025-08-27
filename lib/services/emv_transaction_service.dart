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

    // Standard EMV sequence (unchanged)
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
      final visaCommands = _getAvailableVisaCommands(emvData);
      sequence.addAll(visaCommands);
      print(
          '📋 COMPREHENSIVE VISA sequence: ${visaCommands.length} additional commands');
    } else if (cardType == 'MASTERCARD') {
      // Keep MasterCard logic unchanged
      sequence.addAll([
        {'name': 'GENERATE_AC_ARQC', 'delay': 80},
        {'name': 'GENERATE_AC_TC', 'delay': 70},
      ]);
    }
    // RuPay uses standard sequence only (unchanged)

    for (final step in sequence) {
      final startTime = DateTime.now();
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

      final isCritical = step['name'] == 'READ_RECORD_3_SFI1';
      if (isCritical && hasResponse) {
        print(
            '🎯 CRITICAL VISA COMMAND: ${step['name']}: SUCCESS (${processingTime}ms)');
      } else {
        print(
            '✅ ${step['name']}: ${hasResponse ? 'SUCCESS' : 'FAILED'} (${processingTime}ms)');
      }
    }

    return commands;
  }

  static List<Map<String, Object>> _getAvailableVisaCommands(
      Map<String, String> emvData) {
    final availableCommands = <Map<String, Object>>[];

    // Define all possible VISA commands with priorities
    final possibleCommands = [
      // Critical SFI 1 commands
      {'name': 'READ_RECORD_3_SFI1', 'delay': 30, 'priority': 'CRITICAL'},
      {'name': 'READ_RECORD_1_SFI1', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_2_SFI1', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_4_SFI1', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_5_SFI1', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_6_SFI1', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_7_SFI1', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_8_SFI1', 'delay': 25, 'priority': 'NORMAL'},

      // SFI 3 commands
      {'name': 'READ_RECORD_1_SFI3', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_2_SFI3', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_3_SFI3', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_4_SFI3', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_5_SFI3', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_6_SFI3', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_7_SFI3', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_8_SFI3', 'delay': 25, 'priority': 'NORMAL'},

      // SFI 4 commands
      {'name': 'READ_RECORD_1_SFI4', 'delay': 35, 'priority': 'CRITICAL'},
      {'name': 'READ_RECORD_2_SFI4', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_3_SFI4', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_4_SFI4', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_5_SFI4', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_6_SFI4', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_7_SFI4', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_8_SFI4', 'delay': 25, 'priority': 'NORMAL'},

      // SFI 5 commands
      {'name': 'READ_RECORD_1_SFI5', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_2_SFI5', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_3_SFI5', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_4_SFI5', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_5_SFI5', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_6_SFI5', 'delay': 25, 'priority': 'NORMAL'},

      // SFI 6 commands
      {'name': 'READ_RECORD_1_SFI6', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_2_SFI6', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_3_SFI6', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_4_SFI6', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_5_SFI6', 'delay': 25, 'priority': 'NORMAL'},

      // SFI 7 commands
      {'name': 'READ_RECORD_1_SFI7', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_2_SFI7', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_3_SFI7', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_4_SFI7', 'delay': 25, 'priority': 'NORMAL'},

      {'name': 'READ_RECORD_9_SFI1', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_10_SFI1', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_11_SFI1', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_12_SFI1', 'delay': 25, 'priority': 'NORMAL'},

      // Additional SFI 2 commands
      {'name': 'READ_RECORD_9_SFI2', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_10_SFI2', 'delay': 25, 'priority': 'NORMAL'},

      // Additional SFI 3 commands
      {'name': 'READ_RECORD_9_SFI3', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_10_SFI3', 'delay': 25, 'priority': 'NORMAL'},

      // Additional SFI 4 commands
      {'name': 'READ_RECORD_9_SFI4', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_10_SFI4', 'delay': 25, 'priority': 'NORMAL'},

      // Additional SFI 5 commands
      {'name': 'READ_RECORD_7_SFI5', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_8_SFI5', 'delay': 25, 'priority': 'NORMAL'},

      // Additional SFI 6 commands
      {'name': 'READ_RECORD_6_SFI6', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_7_SFI6', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_8_SFI6', 'delay': 25, 'priority': 'NORMAL'},

      // Additional SFI 7 commands
      {'name': 'READ_RECORD_5_SFI7', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_6_SFI7', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_7_SFI7', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_8_SFI7', 'delay': 25, 'priority': 'NORMAL'},

      // NEW SFI 8 commands
      {'name': 'READ_RECORD_1_SFI8', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_2_SFI8', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_3_SFI8', 'delay': 30, 'priority': 'HIGH'},
      {'name': 'READ_RECORD_4_SFI8', 'delay': 25, 'priority': 'NORMAL'},

      // NEW SFI 9 commands
      {'name': 'READ_RECORD_1_SFI9', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_2_SFI9', 'delay': 25, 'priority': 'NORMAL'},

      // NEW SFI 10 commands
      {'name': 'READ_RECORD_1_SFI10', 'delay': 25, 'priority': 'NORMAL'},
      {'name': 'READ_RECORD_2_SFI10', 'delay': 25, 'priority': 'NORMAL'},
    ];

    // Only add commands that have stored responses
    for (final cmd in possibleCommands) {
      if (emvData.containsKey(cmd['name'] as String)) {
        availableCommands.add(cmd);
      }
    }

    availableCommands.sort((a, b) {
      final priorityOrder = {'CRITICAL': 0, 'HIGH': 1, 'NORMAL': 2};
      return (priorityOrder[a['priority']]! as int)
          .compareTo(priorityOrder[b['priority']]! as int);
    });

    return availableCommands;
  }

  static String _getCommandHex(String commandName, String cardType) {
    final commandMap = {
      // Standard commands (unchanged)
      'PPSE': '00A404000E325041592E5359532E444446303100',
      'AID': cardType == 'RUPAY'
          ? '00A4040008A000000524101000'
          : cardType == 'MASTERCARD'
              ? '00A4040007A000000004101000'
              : '00A4040007A000000003101000',
      'GPO':
          '80A8000023832136000000000000010000000000000000084000000000008402501200112233440',

      // SFI 2 commands (unchanged)
      'READ_RECORD_1': '00B2011400',
      'READ_RECORD_2': '00B2021400',
      'READ_RECORD_3': '00B2031400',
      'READ_RECORD_4': '00B2041400',

      // COMPREHENSIVE VISA commands
      // SFI 1
      'READ_RECORD_1_SFI1': '00B2010C00',
      'READ_RECORD_2_SFI1': '00B2020C00',
      'READ_RECORD_3_SFI1': '00B2030C00', // Critical
      'READ_RECORD_4_SFI1': '00B2040C00',
      'READ_RECORD_5_SFI1': '00B2050C00',
      'READ_RECORD_6_SFI1': '00B2060C00',
      'READ_RECORD_7_SFI1': '00B2070C00',
      'READ_RECORD_8_SFI1': '00B2080C00',

      // SFI 3
      'READ_RECORD_1_SFI3': '00B2011C00',
      'READ_RECORD_2_SFI3': '00B2021C00',
      'READ_RECORD_3_SFI3': '00B2031C00',
      'READ_RECORD_4_SFI3': '00B2041C00',
      'READ_RECORD_5_SFI3': '00B2051C00',
      'READ_RECORD_6_SFI3': '00B2061C00',
      'READ_RECORD_7_SFI3': '00B2071C00',
      'READ_RECORD_8_SFI3': '00B2081C00',

      // SFI 4
      'READ_RECORD_1_SFI4': '00B2012400',
      'READ_RECORD_2_SFI4': '00B2022400',
      'READ_RECORD_3_SFI4': '00B2032400',
      'READ_RECORD_4_SFI4': '00B2042400',
      'READ_RECORD_5_SFI4': '00B2052400',
      'READ_RECORD_6_SFI4': '00B2062400',
      'READ_RECORD_7_SFI4': '00B2072400',
      'READ_RECORD_8_SFI4': '00B2082400',

      // SFI 5
      'READ_RECORD_1_SFI5': '00B2012C00',
      'READ_RECORD_2_SFI5': '00B2022C00',
      'READ_RECORD_3_SFI5': '00B2032C00',
      'READ_RECORD_4_SFI5': '00B2042C00',
      'READ_RECORD_5_SFI5': '00B2052C00',
      'READ_RECORD_6_SFI5': '00B2062C00',

      // SFI 6
      'READ_RECORD_1_SFI6': '00B2013400',
      'READ_RECORD_2_SFI6': '00B2023400',
      'READ_RECORD_3_SFI6': '00B2033400',
      'READ_RECORD_4_SFI6': '00B2043400',
      'READ_RECORD_5_SFI6': '00B2053400',

      // SFI 7
      'READ_RECORD_1_SFI7': '00B2013C00',
      'READ_RECORD_2_SFI7': '00B2023C00',
      'READ_RECORD_3_SFI7': '00B2033C00',
      'READ_RECORD_4_SFI7': '00B2043C00',

      // Additional SFI 1 commands
      'READ_RECORD_9_SFI1': '00B2090C00',
      'READ_RECORD_10_SFI1': '00B20A0C00',
      'READ_RECORD_11_SFI1': '00B20B0C00',
      'READ_RECORD_12_SFI1': '00B20C0C00',

      // Additional SFI 2 commands
      'READ_RECORD_9_SFI2': '00B2091400',
      'READ_RECORD_10_SFI2': '00B20A1400',

      // Additional SFI 3 commands
      'READ_RECORD_9_SFI3': '00B2091C00',
      'READ_RECORD_10_SFI3': '00B20A1C00',

      // Additional SFI 4 commands
      'READ_RECORD_9_SFI4': '00B2092400',
      'READ_RECORD_10_SFI4': '00B20A2400',

      // Additional SFI 5 commands
      'READ_RECORD_7_SFI5': '00B2072C00',
      'READ_RECORD_8_SFI5': '00B2082C00',

      // Additional SFI 6 commands
      'READ_RECORD_6_SFI6': '00B2063400',
      'READ_RECORD_7_SFI6': '00B2073400',
      'READ_RECORD_8_SFI6': '00B2083400',

      // Additional SFI 7 commands
      'READ_RECORD_5_SFI7': '00B2053C00',
      'READ_RECORD_6_SFI7': '00B2063C00',
      'READ_RECORD_7_SFI7': '00B2073C00',
      'READ_RECORD_8_SFI7': '00B2083C00',

      // NEW SFI 8 commands
      'READ_RECORD_1_SFI8': '00B2014400',
      'READ_RECORD_2_SFI8': '00B2024400',
      'READ_RECORD_3_SFI8': '00B2034400',
      'READ_RECORD_4_SFI8': '00B2044400',

      // NEW SFI 9 commands
      'READ_RECORD_1_SFI9': '00B2014C00',
      'READ_RECORD_2_SFI9': '00B2024C00',

      // NEW SFI 10 commands
      'READ_RECORD_1_SFI10': '00B2015400',
      'READ_RECORD_2_SFI10': '00B2025400',

      // MasterCard commands (unchanged)
      'GENERATE_AC_ARQC':
          '80AE10004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
      'GENERATE_AC_TC':
          '80AE50004200000000001100000000000003560000008001035625072100406EE5E322000000000000000000001F0302154731000000000000000000000000000000000000000000',
    };

    return commandMap[commandName] ?? '00000000';
  }

  static bool _determineTransactionOutcome(
      List<EMVCommand> commands, String amount, String cardType) {
    // Base logic unchanged
    final successfulCommands = commands.where((c) => c.successful).length;
    final totalCommands = commands.length;
    final successRate = successfulCommands / totalCommands;

    bool hasRequiredCommands =
        commands.any((c) => c.name == 'PPSE' && c.successful) &&
            commands.any((c) => c.name == 'AID' && c.successful);

    final amountValue = double.tryParse(amount) ?? 0;
    bool amountAllowed = amountValue <= 1000;

    // Enhanced VISA approval with comprehensive support
    bool cardSpecificApproval = true;
    if (cardType == 'VISA') {
      final criticalCommands = [
        'READ_RECORD_3_SFI1', // Original critical
        'READ_RECORD_1_SFI4', // POS critical
      ];

      final highPriorityCommands = [
        'READ_RECORD_1_SFI1',
        'READ_RECORD_2_SFI1',
        'READ_RECORD_4_SFI1',
        'READ_RECORD_5_SFI1',
        'READ_RECORD_1_SFI3',
        'READ_RECORD_2_SFI3',
        'READ_RECORD_3_SFI3',
        'READ_RECORD_4_SFI3',
        'READ_RECORD_2_SFI4',
        'READ_RECORD_3_SFI4',
        'READ_RECORD_4_SFI4',
        'READ_RECORD_1_SFI5',
        'READ_RECORD_2_SFI5',
        'READ_RECORD_1_SFI6',
      ];

      final criticalSuccess = criticalCommands
          .any((cmd) => commands.any((c) => c.name == cmd && c.successful));

      final highPrioritySuccess = highPriorityCommands
          .where((cmd) => commands.any((c) => c.name == cmd && c.successful))
          .length;

      // Approval if critical command succeeds OR multiple high priority succeed
      cardSpecificApproval = criticalSuccess || (highPrioritySuccess >= 3);

      print(
          '🎯 COMPREHENSIVE VISA APPROVAL: Critical=$criticalSuccess, HighPriority=$highPrioritySuccess/25');
    }

    final approved = hasRequiredCommands &&
        amountAllowed &&
        cardSpecificApproval &&
        successRate > 0.6; // Lowered threshold due to more commands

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
