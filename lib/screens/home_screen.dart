import 'package:flutter/material.dart';

import '../services/storage_service.dart';
import 'fixed_emv_reader_screen.dart';
import 'pos_mode_screen.dart';

class APDUCommandResponse {
  final String commandName;
  final String commandHex;
  final String responseHex;
  final String description;

  APDUCommandResponse({
    required this.commandName,
    required this.commandHex,
    required this.responseHex,
    required this.description,
  });
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _hasStoredData = false;
  Map<String, dynamic>? _storedEMVData;
  List<APDUCommandResponse> _apduData = [];

  // Fixed APDU Commands used for reading - Extended with READ RECORD
  static const Map<String, Map<String, String>> _fixedCommands = {
    'PPSE': {
      'command': '00A404000E325041592E5359532E4444463031',
      'description': 'SELECT Payment System Environment'
    },
    'AID': {
      'command': '00A4040007A0000000031010',
      'description': 'SELECT Visa Application (A0000000031010)'
    },
    'GPO': {
      'command':
          '80A8000023832126000000000000010000000000000000035600000000000356250714001122334400',
      'description': 'GET PROCESSING OPTIONS with PDOL data'
    },
    'READ_RECORD_1': {
      'command': '00B2011400',
      'description': 'READ RECORD 1 from SFI 2'
    },
    'READ_RECORD_2': {
      'command': '00B2021400',
      'description': 'READ RECORD 2 from SFI 2'
    },
    'READ_RECORD_3': {
      'command': '00B2031400',
      'description': 'READ RECORD 3 from SFI 2'
    },
    'READ_RECORD_4': {
      'command': '00B2041400',
      'description': 'READ RECORD 4 from SFI 2'
    },
  };

  @override
  void initState() {
    super.initState();
    _checkStoredData();
  }

  void _checkStoredData() {
    setState(() {
      _hasStoredData = StorageService.hasFixedEMVData();
      _storedEMVData = StorageService.getFixedEMVData();
      _buildAPDUData();
    });
  }

  void _buildAPDUData() {
    _apduData.clear();

    if (_storedEMVData != null && _storedEMVData!['responses'] != null) {
      final responses = _storedEMVData!['responses'] as Map<String, dynamic>;

      // Build APDU command-response pairs in order
      final commandOrder = [
        'PPSE',
        'AID',
        'GPO',
        'READ_RECORD_1',
        'READ_RECORD_2',
        'READ_RECORD_3',
        'READ_RECORD_4'
      ];

      for (final commandKey in commandOrder) {
        if (responses.containsKey(commandKey) &&
            _fixedCommands.containsKey(commandKey)) {
          _apduData.add(APDUCommandResponse(
            commandName: commandKey,
            commandHex: _fixedCommands[commandKey]!['command']!,
            responseHex: responses[commandKey] as String,
            description: _fixedCommands[commandKey]!['description']!,
          ));
        }
      }
    }
  }

  String _formatTimestamp(String isoString) {
    try {
      final dateTime = DateTime.parse(isoString);
      return '${dateTime.day}/${dateTime.month}/${dateTime.year} '
          '${dateTime.hour.toString().padLeft(2, '0')}:'
          '${dateTime.minute.toString().padLeft(2, '0')}';
    } catch (e) {
      return 'Unknown';
    }
  }

  String _formatHex(String hex) {
    // Add spaces every 2 characters for better readability
    return hex.replaceAllMapped(
        RegExp(r'.{2}'), (match) => '${match.group(0)} ');
  }

  String _getDisplayName(String commandName) {
    switch (commandName) {
      case 'PPSE':
        return 'PPSE Transaction';
      case 'AID':
        return 'AID Selection';
      case 'GPO':
        return 'GPO Transaction';
      case 'READ_RECORD_1':
        return 'Read Record 1';
      case 'READ_RECORD_2':
        return 'Read Record 2';
      case 'READ_RECORD_3':
        return 'Read Record 3';
      case 'READ_RECORD_4':
        return 'Read Record 4';
      default:
        return commandName;
    }
  }

  Color _getTextColor(String commandName) {
    if (commandName.startsWith('READ_RECORD')) {
      return Colors.purple[800]!;
    } else if (commandName == 'GPO') {
      return Colors.orange[800]!;
    } else if (commandName == 'AID') {
      return Colors.green[800]!;
    }
    return Colors.blue[800]!;
  }

  String _getCommandBreakdown(String commandName, String commandHex) {
    switch (commandName) {
      case 'PPSE':
        return 'CLA: 00 (ISO) | INS: A4 (SELECT) | P1: 04 (by name) | P2: 00 | Lc: 0E | Data: 2PAY.SYS.DDF01';
      case 'AID':
        return 'CLA: 00 (ISO) | INS: A4 (SELECT) | P1: 04 (by name) | P2: 00 | Lc: 07 | Data: Visa AID';
      case 'GPO':
        return 'CLA: 80 (EMV) | INS: A8 (GPO) | P1: 00 | P2: 00 | Lc: 23 | Data: PDOL with test values';
      case 'READ_RECORD_1':
        return 'CLA: 00 (ISO) | INS: B2 (READ RECORD) | P1: 01 (record 1) | P2: 14 (SFI 2) | Le: 00';
      case 'READ_RECORD_2':
        return 'CLA: 00 (ISO) | INS: B2 (READ RECORD) | P1: 02 (record 2) | P2: 14 (SFI 2) | Le: 00';
      case 'READ_RECORD_3':
        return 'CLA: 00 (ISO) | INS: B2 (READ RECORD) | P1: 03 (record 3) | P2: 14 (SFI 2) | Le: 00';
      case 'READ_RECORD_4':
        return 'CLA: 00 (ISO) | INS: B2 (READ RECORD) | P1: 04 (record 4) | P2: 14 (SFI 2) | Le: 00';
      default:
        return 'Standard EMV APDU command structure';
    }
  }

  void _navigateToEMVReader() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const FixedEMVReaderScreen()),
    );

    if (result == true) {
      _checkStoredData();
      _showSnackBar('EMV data successfully stored!');
    }
  }

  void _navigateToPOSMode() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const POSModeScreen()),
    );
  }

  void _clearStoredData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Stored Data'),
        content:
            const Text('Are you sure you want to clear all stored EMV data?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await StorageService.clearAllData();
      _checkStoredData();

      if (mounted) {
        _showSnackBar('All EMV data cleared');
      }
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('EMV Card Simulator'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // // Status Card
            // Card(
            //   child: Padding(
            //     padding: const EdgeInsets.all(16.0),
            //     child: Column(
            //       crossAxisAlignment: CrossAxisAlignment.start,
            //       children: [
            //         Row(
            //           children: [
            //             Icon(
            //               _hasStoredData ? Icons.check_circle : Icons.info,
            //               color: _hasStoredData ? Colors.green : Colors.orange,
            //             ),
            //             const SizedBox(width: 8),
            //             Text(
            //               'EMV Data Status',
            //               style: Theme.of(context).textTheme.titleMedium,
            //             ),
            //           ],
            //         ),
            //         const SizedBox(height: 8),
            //         Text(
            //           _hasStoredData
            //               ? 'EMV card data is stored and ready for simulation'
            //               : 'No EMV card data stored. Read a card first.',
            //           style: Theme.of(context).textTheme.bodyMedium,
            //         ),
            //         if (_hasStoredData && _storedEMVData != null) ...[
            //           const SizedBox(height: 8),
            //           Text(
            //             'Last read: ${_formatTimestamp(_storedEMVData!['timestamp'])}',
            //             style:
            //                 const TextStyle(color: Colors.grey, fontSize: 12),
            //           ),
            //           Text(
            //             'Total transactions: ${_apduData.length}',
            //             style:
            //                 const TextStyle(color: Colors.grey, fontSize: 12),
            //           ),
            //           const SizedBox(height: 12),
            //           OutlinedButton.icon(
            //             onPressed: _clearStoredData,
            //             icon: const Icon(Icons.delete),
            //             label: const Text('Clear Stored Data'),
            //           ),
            //         ],
            //       ],
            //     ),
            //   ),
            // ),
            //
            // const SizedBox(height: 24),
            //
            // // Action Cards Row
            Row(
              children: [
                // EMV Reader Card
                Expanded(
                  child: Card(
                    child: InkWell(
                      onTap: () => _navigateToEMVReader(),
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.all(16.0),
                        child: Column(
                          children: [
                            Icon(
                              Icons.nfc,
                              size: 32,
                              color: Theme.of(context).primaryColor,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Read EMV Card',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Scan with 7 commands',
                              style:
                                  TextStyle(color: Colors.grey, fontSize: 12),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(width: 8),

                // POS Simulation Card
                Expanded(
                  child: Card(
                    child: InkWell(
                      onTap: _hasStoredData ? () => _navigateToPOSMode() : null,
                      borderRadius: BorderRadius.circular(12),
                      child: Opacity(
                        opacity: _hasStoredData ? 1.0 : 0.5,
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            children: [
                              Icon(
                                Icons.point_of_sale,
                                size: 32,
                                color: _hasStoredData
                                    ? Theme.of(context).primaryColor
                                    : Colors.grey,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'POS Simulation',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: _hasStoredData ? null : Colors.grey,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _hasStoredData
                                    ? 'Simulate stored card'
                                    : 'Read card first',
                                style: const TextStyle(
                                    color: Colors.grey, fontSize: 12),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),

            // Stored APDU Data
            // if (_apduData.isNotEmpty) ...[
            //   const SizedBox(height: 24),
            //   Row(
            //     mainAxisAlignment: MainAxisAlignment.spaceBetween,
            //     children: [
            //       Text(
            //         'Stored APDU Transactions',
            //         style: Theme.of(context).textTheme.bodyMedium,
            //       ),
            //       Container(
            //         padding:
            //             const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            //         decoration: BoxDecoration(
            //           color: Colors.blue[100],
            //           borderRadius: BorderRadius.circular(12),
            //         ),
            //         child: Text(
            //           '${_apduData.length} commands',
            //           style: TextStyle(
            //             fontSize: 12,
            //             color: Colors.blue[800],
            //             fontWeight: FontWeight.bold,
            //           ),
            //         ),
            //       ),
            //     ],
            //   ),
            //
            //   const SizedBox(height: 16),
            //
            //   // APDU Transaction List
            //   ...List.generate(_apduData.length, (index) {
            //     return _buildAPDUCard(_apduData[index], index);
            //   }),
            // ],
            //
            // const SizedBox(height: 24),
            //
            // // Instructions Card
            // const Card(
            //   child: Padding(
            //     padding: EdgeInsets.all(16.0),
            //     child: Column(
            //       crossAxisAlignment: CrossAxisAlignment.start,
            //       children: [
            //         Text(
            //           'Extended EMV Command Sequence:',
            //           style: TextStyle(fontWeight: FontWeight.bold),
            //         ),
            //         SizedBox(height: 8),
            //         Text('1. PPSE: Selects payment environment'),
            //         Text('2. AID: Selects Visa application'),
            //         Text('3. GPO: Gets processing options'),
            //         Text('4-7. READ RECORD: Reads application data'),
            //         SizedBox(height: 12),
            //         Text(
            //           'READ RECORD Commands:',
            //           style: TextStyle(fontWeight: FontWeight.bold),
            //         ),
            //         SizedBox(height: 4),
            //         Text('• Records 1-4 from Short File Identifier (SFI) 2'),
            //         Text('• Contains application data like PAN, track data'),
            //         Text('• Used for transaction processing'),
            //       ],
            //     ),
            //   ),
            // ),
            //
            // // Add some bottom padding
            // const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildAPDUCard(APDUCommandResponse apdu, int index) {
    // Determine card color based on command type
    Color cardColor = Colors.blue[50]!;
    Color borderColor = Colors.blue[200]!;

    if (apdu.commandName.startsWith('READ_RECORD')) {
      cardColor = Colors.purple[50]!;
      borderColor = Colors.purple[200]!;
    } else if (apdu.commandName == 'GPO') {
      cardColor = Colors.orange[50]!;
      borderColor = Colors.orange[200]!;
    } else if (apdu.commandName == 'AID') {
      cardColor = Colors.green[50]!;
      borderColor = Colors.green[200]!;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: 1),
        ),
        child: ExpansionTile(
          title: Text(
            '${index + 1}. ${_getDisplayName(apdu.commandName)}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          subtitle: Text(apdu.description),
          leading: CircleAvatar(
            backgroundColor: cardColor,
            child: Text(
              '${index + 1}',
              style: TextStyle(
                color: _getTextColor(apdu.commandName),
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          children: [
            Container(
              color: cardColor,
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Command Section
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.blue[50],
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.blue[200]!),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.arrow_upward,
                                  color: Colors.blue[700], size: 16),
                              const SizedBox(width: 8),
                              const Text(
                                'Command (Sent to Card)',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SelectableText(
                            _formatHex(apdu.commandHex),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Length: ${apdu.commandHex.length ~/ 2} bytes',
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.grey,
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 12),

                    // Response Section
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.green[50],
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.green[200]!),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.arrow_downward,
                                  color: Colors.green[700], size: 16),
                              const SizedBox(width: 8),
                              const Text(
                                'Response (From Card)',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SelectableText(
                            _formatHex(apdu.responseHex),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Length: ${apdu.responseHex.length ~/ 2} bytes',
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey,
                                ),
                              ),
                              if (apdu.responseHex.length >= 4)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: apdu.responseHex.endsWith('9000')
                                        ? Colors.green[200]
                                        : Colors.orange[200],
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                  child: Text(
                                    'SW: ${apdu.responseHex.substring(apdu.responseHex.length - 4)}',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    // Command Breakdown
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.grey[100],
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Command Breakdown:',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _getCommandBreakdown(
                                apdu.commandName, apdu.commandHex),
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
