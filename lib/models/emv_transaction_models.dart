class EMVTransaction {
  final String transactionId;
  final String amount;
  final String currency;
  final String cardType;
  final DateTime timestamp;
  final String terminalId;
  final String merchantName;
  final TransactionStatus status;
  final List<EMVCommand> commands;
  final String? authCode;
  final String? responseCode;

  EMVTransaction({
    required this.transactionId,
    required this.amount,
    required this.currency,
    required this.cardType,
    required this.timestamp,
    required this.terminalId,
    required this.merchantName,
    required this.status,
    required this.commands,
    this.authCode,
    this.responseCode,
  });

  Map<String, dynamic> toJson() => {
        'transactionId': transactionId,
        'amount': amount,
        'currency': currency,
        'cardType': cardType,
        'timestamp': timestamp.toIso8601String(),
        'terminalId': terminalId,
        'merchantName': merchantName,
        'status': status.toString(),
        'commands': commands.map((c) => c.toJson()).toList(),
        'authCode': authCode,
        'responseCode': responseCode,
      };

  factory EMVTransaction.fromJson(Map<String, dynamic> json) => EMVTransaction(
        transactionId: json['transactionId'],
        amount: json['amount'],
        currency: json['currency'],
        cardType: json['cardType'],
        timestamp: DateTime.parse(json['timestamp']),
        terminalId: json['terminalId'],
        merchantName: json['merchantName'],
        status: TransactionStatus.values.firstWhere(
          (e) => e.toString() == json['status'],
        ),
        commands: (json['commands'] as List)
            .map((c) => EMVCommand.fromJson(c))
            .toList(),
        authCode: json['authCode'],
        responseCode: json['responseCode'],
      );
}

class EMVCommand {
  final String name;
  final String command;
  final String? response;
  final DateTime timestamp;
  final int processingTimeMs;
  final bool successful;

  EMVCommand({
    required this.name,
    required this.command,
    this.response,
    required this.timestamp,
    required this.processingTimeMs,
    required this.successful,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'command': command,
        'response': response,
        'timestamp': timestamp.toIso8601String(),
        'processingTimeMs': processingTimeMs,
        'successful': successful,
      };

  factory EMVCommand.fromJson(Map<String, dynamic> json) => EMVCommand(
        name: json['name'],
        command: json['command'],
        response: json['response'],
        timestamp: DateTime.parse(json['timestamp']),
        processingTimeMs: json['processingTimeMs'],
        successful: json['successful'],
      );
}

enum TransactionStatus {
  initialized,
  processing,
  completed,
  approved,
  declined,
  error,
  cancelled
}

class VirtualCardProfile {
  final String cardType;
  final String? cardNumber; // Masked: **** **** **** 1234
  final String? expiryDate; // MM/YY
  final String? cardholderName;
  final Map<String, String> emvData;
  final DateTime lastUsed;
  final int transactionCount;

  VirtualCardProfile({
    required this.cardType,
    this.cardNumber,
    this.expiryDate,
    this.cardholderName,
    required this.emvData,
    required this.lastUsed,
    required this.transactionCount,
  });

  Map<String, dynamic> toJson() => {
        'cardType': cardType,
        'cardNumber': cardNumber,
        'expiryDate': expiryDate,
        'cardholderName': cardholderName,
        'emvData': emvData,
        'lastUsed': lastUsed.toIso8601String(),
        'transactionCount': transactionCount,
      };

  factory VirtualCardProfile.fromJson(Map<String, dynamic> json) =>
      VirtualCardProfile(
        cardType: json['cardType'],
        cardNumber: json['cardNumber'],
        expiryDate: json['expiryDate'],
        cardholderName: json['cardholderName'],
        emvData: Map<String, String>.from(json['emvData']),
        lastUsed: DateTime.parse(json['lastUsed']),
        transactionCount: json['transactionCount'],
      );
}
