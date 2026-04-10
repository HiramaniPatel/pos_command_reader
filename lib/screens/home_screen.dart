import 'package:flutter/material.dart';

import '../services/storage_service.dart';
import '../widgets/card_display_widget.dart';
import 'g8_emv_reader_screen.dart';
import 'pos_mode_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _hasStoredData = false;
  Map<String, dynamic>? _storedEMVData;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkStoredData();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkStoredData();
    }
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
    });
  }

  void _forceRefreshData() {
    _checkStoredData();
  }

  void _navigateToG8Reader() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const G8EMVReaderScreen()),
    );

    // Always refresh state after returning from G8 reader,
    // regardless of how the user navigated back.
    _checkStoredData();

    if (result == true) {
      _showSnackBar('G8 EMV data successfully stored!');
    }
  }

  void _navigateToPOSMode() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const POSModeScreen()),
    );
    _checkStoredData();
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
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _forceRefreshData,
            tooltip: 'Refresh Data',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Stored Card Display
            if (_hasStoredData && _storedEMVData != null)
              CardDisplayWidget.fromStoredData(_storedEMVData!),

            if (_hasStoredData) const SizedBox(height: 16),

            // Action buttons row
            Row(
              children: [
                // G8 EMV Reader Card
                Expanded(
                  child: Card(
                    child: InkWell(
                      onTap: () => _navigateToG8Reader(),
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.all(16.0),
                        child: Column(
                          children: [
                            Icon(
                              Icons.credit_card,
                              size: 32,
                              color: Colors.orange,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Read Card',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'G8 EMV Reader',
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

                // POS Mode Card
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
                                'POS Mode',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: _hasStoredData ? null : Colors.grey,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _hasStoredData
                                    ? 'HCE Emulation'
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

            const SizedBox(height: 16),

            // Status info
            if (_hasStoredData && _storedEMVData != null) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.check_circle,
                              size: 16, color: Colors.green),
                          const SizedBox(width: 8),
                          const Text(
                            'Card Data Ready',
                            style: TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Type: ${_storedEMVData!['cardType'] ?? 'Unknown'} | '
                        'Responses: ${(_storedEMVData!['responses'] as Map?)?.length ?? 0} | '
                        'Stored: ${_storedEMVData!['timestamp'] ?? 'N/A'}',
                        style:
                            const TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ),
            ] else ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      Icon(Icons.nfc, size: 48, color: Colors.grey.shade400),
                      const SizedBox(height: 8),
                      const Text(
                        'No card data stored',
                        style: TextStyle(color: Colors.grey),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Tap "Read Card" to scan an EMV card',
                        style: TextStyle(color: Colors.grey, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
