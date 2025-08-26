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
      debugPrint('=== HOME SCREEN DATA CHECK START ===');

      // Check if StorageService is initialized
      if (!StorageService.isInitialized()) {
        debugPrint('❌ StorageService not initialized');
        _hasStoredData = false;
        _storedEMVData = null;
        return;
      }

      // Perform comprehensive data check
      bool dataExists = false;
      Map<String, dynamic>? validData;

      try {
        // Method 1: Use the enhanced hasFixedEMVData
        final hasData = StorageService.hasFixedEMVData();
        debugPrint('hasFixedEMVData() result: $hasData');

        if (hasData) {
          // Method 2: Try to actually get the data
          final data = StorageService.getFixedEMVData();
          debugPrint(
              'getFixedEMVData() result: ${data != null ? 'DATA FOUND' : 'NULL'}');

          if (data != null) {
            final responses = data['responses'] as Map<String, dynamic>?;
            final cardType = data['cardType'] as String?;

            debugPrint('Response count: ${responses?.length ?? 0}');
            debugPrint('Card type: $cardType');

            if (responses != null && responses.isNotEmpty) {
              // Verify essential commands
              final hasCore = responses.containsKey('PPSE') &&
                  responses.containsKey('AID') &&
                  responses.containsKey('GPO');

              debugPrint('Has core commands: $hasCore');

              if (hasCore) {
                dataExists = true;
                validData = data;
                debugPrint('✅ VALID EMV DATA CONFIRMED');
              } else {
                debugPrint('⚠️ Data exists but missing core commands');
              }
            } else {
              debugPrint('⚠️ Data structure exists but responses are empty');
            }
          } else {
            debugPrint('⚠️ hasFixedEMVData=true but getFixedEMVData=null');
          }
        } else {
          debugPrint('📭 No stored EMV data found');
        }
      } catch (e) {
        debugPrint('❌ Error during data check: $e');
        dataExists = false;
        validData = null;
      }

      // Set final state
      _hasStoredData = dataExists;
      _storedEMVData = validData;

      debugPrint('=== FINAL RESULT ===');
      debugPrint('_hasStoredData: $_hasStoredData');
      debugPrint(
          'POS button will be: ${_hasStoredData ? 'ENABLED' : 'DISABLED'}');
      debugPrint('===================');

      _buildAPDUData();
    });
  }

  void _forceRefreshData() {
    debugPrint('🔄 FORCE REFRESH TRIGGERED');
    _checkStoredData();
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
        actions: [
          // Temporary debug button - remove after fixing
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _forceRefreshData,
            tooltip: 'Debug: Force Refresh Data',
          ),
        ],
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
}
