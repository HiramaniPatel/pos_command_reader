class POSInteraction {
  final String receivedCommand;
  final String sentResponse;
  final String commandDescription;
  final DateTime timestamp;
  final bool isMatched;

  POSInteraction({
    required this.receivedCommand,
    required this.sentResponse,
    required this.commandDescription,
    required this.timestamp,
    required this.isMatched,
  });

  Map<String, dynamic> toJson() => {
        'receivedCommand': receivedCommand,
        'sentResponse': sentResponse,
        'commandDescription': commandDescription,
        'timestamp': timestamp.toIso8601String(),
        'isMatched': isMatched,
      };

  factory POSInteraction.fromJson(Map<String, dynamic> json) => POSInteraction(
        receivedCommand: json['receivedCommand'],
        sentResponse: json['sentResponse'],
        commandDescription: json['commandDescription'],
        timestamp: DateTime.parse(json['timestamp']),
        isMatched: json['isMatched'],
      );
}

class TransactionContext {
  final String amount;
  final String currency;
  final String merchantId;
  final String terminalId;
  final DateTime timestamp;
  final String transactionType;

  TransactionContext({
    required this.amount,
    required this.currency,
    required this.merchantId,
    required this.terminalId,
    required this.timestamp,
    required this.transactionType,
  });

  // Generate transaction-specific data
  String generateTransactionData() {
    return '${amount}${currency}${merchantId}${_formatDate(timestamp)}';
  }

  String _formatDate(DateTime date) {
    return '${date.year.toString().substring(2)}${date.month.toString().padLeft(2, '0')}${date.day.toString().padLeft(2, '0')}';
  }
}

class CryptogramProcessor {
  static String generateARQC(String transactionData, String cardSecret) {
    // IMPORTANT: This is for TESTING only
    // Real implementation requires HSM and proper cryptographic keys
    return _mockCryptogram(transactionData, cardSecret, 'ARQC');
  }

  static String generateTC(String transactionData, String cardSecret) {
    // Transaction Certificate for offline approval
    return _mockCryptogram(transactionData, cardSecret, 'TC');
  }

  static String generateAAC(String transactionData, String cardSecret) {
    // Application Authentication Cryptogram for decline
    return _mockCryptogram(transactionData, cardSecret, 'AAC');
  }

  static String _mockCryptogram(String data, String secret, String type) {
    // MOCK IMPLEMENTATION FOR TESTING ONLY
    // Real cryptograms require proper 3DES/AES encryption
    final hash = data.hashCode ^ secret.hashCode ^ type.hashCode;
    return hash.toRadixString(16).padLeft(8, '0').toUpperCase();
  }
}

// 3. PAYMENT TERMINAL SIMULATOR (FOR TESTING)
class PaymentTerminalSimulator {
  final String terminalId;
  final String merchantId;
  bool isTestMode = true; // ALWAYS true for safety

  PaymentTerminalSimulator({
    required this.terminalId,
    required this.merchantId,
  });

  Future<PaymentResult> processPayment({
    required String amount,
    required String currency,
    required Map<String, String> cardData,
  }) async {
    if (!isTestMode) {
      throw Exception('PRODUCTION MODE DISABLED FOR SECURITY');
    }

    print('🏦 SIMULATED PAYMENT PROCESSING');
    print('Terminal: $terminalId');
    print('Merchant: $merchantId');
    print('Amount: $amount $currency');

    // Simulate EMV transaction flow
    final context = TransactionContext(
      amount: amount,
      currency: currency,
      merchantId: merchantId,
      terminalId: terminalId,
      timestamp: DateTime.now(),
      transactionType: 'PURCHASE',
    );

    // Simulate authorization process
    await Future.delayed(Duration(seconds: 2)); // Simulate network delay

    // Mock authorization decision
    final authResult = _simulateAuthorization(context, cardData);

    return PaymentResult(
      approved: authResult['approved'] as bool,
      authCode: authResult['authCode'] as String,
      responseCode: authResult['responseCode'] as String,
      message: authResult['message'] as String,
      transactionId: _generateTransactionId(),
    );
  }

  Map<String, dynamic> _simulateAuthorization(
      TransactionContext context, Map<String, String> cardData) {
    // SIMULATION: Always approve for testing
    // Real system would check:
    // - Card validity
    // - Available balance
    // - Risk factors
    // - Issuer authorization

    return {
      'approved': true,
      'authCode':
          'TEST${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}',
      'responseCode': '00', // Approval code
      'message': 'APPROVED - TEST TRANSACTION',
    };
  }

  String _generateTransactionId() {
    return 'TEST_${DateTime.now().millisecondsSinceEpoch}';
  }
}

// 4. PAYMENT RESULT DATA CLASS
class PaymentResult {
  final bool approved;
  final String authCode;
  final String responseCode;
  final String message;
  final String transactionId;

  PaymentResult({
    required this.approved,
    required this.authCode,
    required this.responseCode,
    required this.message,
    required this.transactionId,
  });

  @override
  String toString() {
    return '''
Payment Result:
- Approved: $approved
- Auth Code: $authCode
- Response: $responseCode
- Message: $message
- Transaction ID: $transactionId
''';
  }
}

class PaymentTestingController {
  static bool _testModeEnabled = true; // SAFETY: Always true

  static Future<PaymentResult> simulatePaymentFlow({
    required Map<String, String> emvData,
    required String amount,
    required String currency,
  }) async {
    if (!_testModeEnabled) {
      throw Exception('PRODUCTION PAYMENTS NOT ALLOWED');
    }

    print('🧪 STARTING PAYMENT SIMULATION');
    print('EMV Data Available: ${emvData.keys.length} responses');
    print('Amount: $amount $currency');

    // Validate EMV data completeness
    final requiredCommands = ['PPSE', 'AID', 'GPO'];
    for (final cmd in requiredCommands) {
      if (!emvData.containsKey(cmd)) {
        throw Exception('Missing required EMV data: $cmd');
      }
    }

    // Create test terminal
    final terminal = PaymentTerminalSimulator(
      terminalId: 'TEST_TERM_001',
      merchantId: 'TEST_MERCH_001',
    );

    // Process simulated payment
    final result = await terminal.processPayment(
      amount: amount,
      currency: currency,
      cardData: emvData,
    );

    print('🧪 PAYMENT SIMULATION COMPLETE');
    print(result.toString());

    return result;
  }
}

class VirtualCardDisplay {
  final String cardNumber;
  final String expiryDate;
  final String cardHolderName;
  final String cardType;
  final bool isActive;

  VirtualCardDisplay({
    required this.cardNumber,
    required this.expiryDate,
    required this.cardHolderName,
    required this.cardType,
    required this.isActive,
  });

  Map<String, dynamic> toJson() => {
        'cardNumber': cardNumber,
        'expiryDate': expiryDate,
        'cardHolderName': cardHolderName,
        'cardType': cardType,
        'isActive': isActive,
      };

  factory VirtualCardDisplay.fromJson(Map<String, dynamic> json) =>
      VirtualCardDisplay(
        cardNumber: json['cardNumber'],
        expiryDate: json['expiryDate'],
        cardHolderName: json['cardHolderName'],
        cardType: json['cardType'],
        isActive: json['isActive'],
      );

  VirtualCardDisplay copyWith({
    String? cardNumber,
    String? expiryDate,
    String? cardHolderName,
    String? cardType,
    bool? isActive,
  }) {
    return VirtualCardDisplay(
      cardNumber: cardNumber ?? this.cardNumber,
      expiryDate: expiryDate ?? this.expiryDate,
      cardHolderName: cardHolderName ?? this.cardHolderName,
      cardType: cardType ?? this.cardType,
      isActive: isActive ?? this.isActive,
    );
  }

  static String getDefaultCardNumber(String cardType) {
    switch (cardType.toUpperCase()) {
      case 'VISA':
        return '**** **** **** 1234';
      case 'MASTERCARD':
        return '**** **** **** 5678';
      case 'RUPAY':
        return '**** **** **** 9012';
      default:
        return '**** **** **** 0000';
    }
  }

  static String getDefaultExpiryDate() {
    final now = DateTime.now();
    final futureDate = DateTime(now.year + 3, now.month);
    return '${futureDate.month.toString().padLeft(2, '0')}/${futureDate.year.toString().substring(2)}';
  }
}
