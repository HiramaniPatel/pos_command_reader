class EMVResponse {
  final String command;
  final String response;
  final DateTime timestamp;
  final String? description;

  EMVResponse({
    required this.command,
    required this.response,
    required this.timestamp,
    this.description,
  });

  Map<String, dynamic> toJson() => {
        'command': command,
        'response': response,
        'timestamp': timestamp.toIso8601String(),
        'description': description,
      };

  factory EMVResponse.fromJson(Map<String, dynamic> json) => EMVResponse(
        command: json['command'],
        response: json['response'],
        timestamp: DateTime.parse(json['timestamp']),
        description: json['description'],
      );
}

class APDUCommand {
  final String hex;
  final String name;
  final String description;

  const APDUCommand({
    required this.hex,
    required this.name,
    required this.description,
  });

  static const selectPPSE = APDUCommand(
    hex: '00A404000E325041592E5359532E4444463031',
    name: 'PPSE',
    description: 'SELECT Payment System Environment',
  );

  static const selectAID = APDUCommand(
    hex: '',
    name: 'AID',
    description: 'SELECT Application',
  );

  static const gpo = APDUCommand(
    hex: '', // Will be constructed based on PDOL
    name: 'GPO',
    description: 'GET PROCESSING OPTIONS',
  );
}
