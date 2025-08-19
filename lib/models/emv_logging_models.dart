// emv_logging_models.dart

class EMVReadingLog {
  final String sessionId;
  final String cardType;
  final DateTime timestamp;
  final String deviceInfo;
  final List<APDUCommandLog> commands;
  final EMVReadingStatus status;
  final Map<String, dynamic> metadata;
  final String? errorMessage;
  final int totalCommands;
  final int successfulCommands;
  final int failedCommands;
  final Duration totalDuration;

  EMVReadingLog({
    required this.sessionId,
    required this.cardType,
    required this.timestamp,
    required this.deviceInfo,
    required this.commands,
    required this.status,
    required this.metadata,
    this.errorMessage,
    required this.totalCommands,
    required this.successfulCommands,
    required this.failedCommands,
    required this.totalDuration,
  });

  Map<String, dynamic> toFirestore() => {
        'sessionId': sessionId,
        'cardType': cardType,
        'timestamp': timestamp.toIso8601String(),
        'timestampMillis': timestamp.millisecondsSinceEpoch,
        'deviceInfo': deviceInfo,
        'commands': commands.map((c) => c.toFirestore()).toList(),
        'status': status.toString(),
        'metadata': metadata,
        'errorMessage': errorMessage,
        'totalCommands': totalCommands,
        'successfulCommands': successfulCommands,
        'failedCommands': failedCommands,
        'totalDurationMs': totalDuration.inMilliseconds,
        'successRate': totalCommands > 0
            ? (successfulCommands / totalCommands * 100).round()
            : 0,
        'createdAt': DateTime.now().toIso8601String(),
      };

  factory EMVReadingLog.fromFirestore(Map<String, dynamic> data) =>
      EMVReadingLog(
        sessionId: data['sessionId'] ?? '',
        cardType: data['cardType'] ?? '',
        timestamp: DateTime.parse(data['timestamp']),
        deviceInfo: data['deviceInfo'] ?? '',
        commands: (data['commands'] as List<dynamic>?)
                ?.map((c) => APDUCommandLog.fromFirestore(c))
                .toList() ??
            [],
        status: EMVReadingStatus.values.firstWhere(
          (e) => e.toString() == data['status'],
          orElse: () => EMVReadingStatus.failed,
        ),
        metadata: Map<String, dynamic>.from(data['metadata'] ?? {}),
        errorMessage: data['errorMessage'],
        totalCommands: data['totalCommands'] ?? 0,
        successfulCommands: data['successfulCommands'] ?? 0,
        failedCommands: data['failedCommands'] ?? 0,
        totalDuration: Duration(milliseconds: data['totalDurationMs'] ?? 0),
      );
}

class APDUCommandLog {
  final String commandName;
  final String commandHex;
  final String? responseHex;
  final DateTime timestamp;
  final Duration processingTime;
  final APDUStatus status;
  final String? errorMessage;
  final String? statusWord;
  final Map<String, dynamic>? metadata;
  final String description;
  final int commandLength;
  final int? responseLength;

  APDUCommandLog({
    required this.commandName,
    required this.commandHex,
    this.responseHex,
    required this.timestamp,
    required this.processingTime,
    required this.status,
    this.errorMessage,
    this.statusWord,
    this.metadata,
    required this.description,
    required this.commandLength,
    this.responseLength,
  });

  Map<String, dynamic> toFirestore() => {
        'commandName': commandName,
        'commandHex': commandHex,
        'responseHex': responseHex,
        'timestamp': timestamp.toIso8601String(),
        'timestampMillis': timestamp.millisecondsSinceEpoch,
        'processingTimeMs': processingTime.inMilliseconds,
        'status': status.toString(),
        'errorMessage': errorMessage,
        'statusWord': statusWord,
        'metadata': metadata ?? {},
        'description': description,
        'commandLength': commandLength,
        'responseLength': responseLength,
        'isSuccess': status == APDUStatus.success,
        'hasError': errorMessage != null,
      };

  factory APDUCommandLog.fromFirestore(Map<String, dynamic> data) =>
      APDUCommandLog(
        commandName: data['commandName'] ?? '',
        commandHex: data['commandHex'] ?? '',
        responseHex: data['responseHex'],
        timestamp: DateTime.parse(data['timestamp']),
        processingTime: Duration(milliseconds: data['processingTimeMs'] ?? 0),
        status: APDUStatus.values.firstWhere(
          (e) => e.toString() == data['status'],
          orElse: () => APDUStatus.failed,
        ),
        errorMessage: data['errorMessage'],
        statusWord: data['statusWord'],
        metadata: Map<String, dynamic>.from(data['metadata'] ?? {}),
        description: data['description'] ?? '',
        commandLength: data['commandLength'] ?? 0,
        responseLength: data['responseLength'],
      );
}

class POSInteractionLog {
  final String sessionId;
  final String cardType;
  final DateTime timestamp;
  final String deviceInfo;
  final List<POSCommandLog> commands;
  final POSInteractionStatus status;
  final Map<String, dynamic> metadata;
  final String? errorMessage;
  final int totalCommands;
  final int matchedCommands;
  final int unmatchedCommands;
  final Duration totalDuration;
  final String? transactionId;
  final String? detectedAmount;
  final bool isTransactionMode;

  POSInteractionLog({
    required this.sessionId,
    required this.cardType,
    required this.timestamp,
    required this.deviceInfo,
    required this.commands,
    required this.status,
    required this.metadata,
    this.errorMessage,
    required this.totalCommands,
    required this.matchedCommands,
    required this.unmatchedCommands,
    required this.totalDuration,
    this.transactionId,
    this.detectedAmount,
    required this.isTransactionMode,
  });

  Map<String, dynamic> toFirestore() => {
        'sessionId': sessionId,
        'cardType': cardType,
        'timestamp': timestamp.toIso8601String(),
        'timestampMillis': timestamp.millisecondsSinceEpoch,
        'deviceInfo': deviceInfo,
        'commands': commands.map((c) => c.toFirestore()).toList(),
        'status': status.toString(),
        'metadata': metadata,
        'errorMessage': errorMessage,
        'totalCommands': totalCommands,
        'matchedCommands': matchedCommands,
        'unmatchedCommands': unmatchedCommands,
        'totalDurationMs': totalDuration.inMilliseconds,
        'matchRate': totalCommands > 0
            ? (matchedCommands / totalCommands * 100).round()
            : 0,
        'transactionId': transactionId,
        'detectedAmount': detectedAmount,
        'isTransactionMode': isTransactionMode,
        'createdAt': DateTime.now().toIso8601String(),
      };

  factory POSInteractionLog.fromFirestore(Map<String, dynamic> data) =>
      POSInteractionLog(
        sessionId: data['sessionId'] ?? '',
        cardType: data['cardType'] ?? '',
        timestamp: DateTime.parse(data['timestamp']),
        deviceInfo: data['deviceInfo'] ?? '',
        commands: (data['commands'] as List<dynamic>?)
                ?.map((c) => POSCommandLog.fromFirestore(c))
                .toList() ??
            [],
        status: POSInteractionStatus.values.firstWhere(
          (e) => e.toString() == data['status'],
          orElse: () => POSInteractionStatus.failed,
        ),
        metadata: Map<String, dynamic>.from(data['metadata'] ?? {}),
        errorMessage: data['errorMessage'],
        totalCommands: data['totalCommands'] ?? 0,
        matchedCommands: data['matchedCommands'] ?? 0,
        unmatchedCommands: data['unmatchedCommands'] ?? 0,
        totalDuration: Duration(milliseconds: data['totalDurationMs'] ?? 0),
        transactionId: data['transactionId'],
        detectedAmount: data['detectedAmount'],
        isTransactionMode: data['isTransactionMode'] ?? false,
      );
}

class POSCommandLog {
  final String receivedCommand;
  final String sentResponse;
  final DateTime timestamp;
  final Duration processingTime;
  final bool isMatched;
  final String commandDescription;
  final String? errorMessage;
  final Map<String, dynamic>? metadata;
  final int commandLength;
  final int responseLength;
  final String commandType;

  POSCommandLog({
    required this.receivedCommand,
    required this.sentResponse,
    required this.timestamp,
    required this.processingTime,
    required this.isMatched,
    required this.commandDescription,
    this.errorMessage,
    this.metadata,
    required this.commandLength,
    required this.responseLength,
    required this.commandType,
  });

  Map<String, dynamic> toFirestore() => {
        'receivedCommand': receivedCommand,
        'sentResponse': sentResponse,
        'timestamp': timestamp.toIso8601String(),
        'timestampMillis': timestamp.millisecondsSinceEpoch,
        'processingTimeMs': processingTime.inMilliseconds,
        'isMatched': isMatched,
        'commandDescription': commandDescription,
        'errorMessage': errorMessage,
        'metadata': metadata ?? {},
        'commandLength': commandLength,
        'responseLength': responseLength,
        'commandType': commandType,
        'hasError': errorMessage != null,
      };

  factory POSCommandLog.fromFirestore(Map<String, dynamic> data) =>
      POSCommandLog(
        receivedCommand: data['receivedCommand'] ?? '',
        sentResponse: data['sentResponse'] ?? '',
        timestamp: DateTime.parse(data['timestamp']),
        processingTime: Duration(milliseconds: data['processingTimeMs'] ?? 0),
        isMatched: data['isMatched'] ?? false,
        commandDescription: data['commandDescription'] ?? '',
        errorMessage: data['errorMessage'],
        metadata: Map<String, dynamic>.from(data['metadata'] ?? {}),
        commandLength: data['commandLength'] ?? 0,
        responseLength: data['responseLength'] ?? 0,
        commandType: data['commandType'] ?? '',
      );
}

enum EMVReadingStatus {
  success,
  partial,
  failed,
  cancelled,
}

enum APDUStatus {
  success,
  failed,
  skipped,
  timeout,
}

enum POSInteractionStatus {
  active,
  completed,
  failed,
  timeout,
}
