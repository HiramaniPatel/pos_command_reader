import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:pos_command_reader/services/emv_transaction_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/home_screen.dart';
import 'services/firebase_log_service.dart';
import 'services/pos_firebase_service.dart';
import 'services/storage_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    // Initialize Firebase
    await Firebase.initializeApp();
    print('Firebase initialized successfully');

    // Initialize Firebase Log Service (loads device info)
    await FirebaseLogService.initialize();
    print('FirebaseLogService initialized successfully');

    // Initialize SharedPreferences
    final prefs = await SharedPreferences.getInstance();
    print('SharedPreferences initialized successfully');

    // Initialize StorageService with error handling
    StorageService.initialize(prefs);
    print('StorageService initialized successfully');

    // Initialize EMVTransactionService
    EMVTransactionService.initialize(prefs);
    print('EMVTransactionService initialized successfully');

    // Initialize POS Firebase service
    await PosFirebaseService.initialize();
    print('PosFirebaseService initialized successfully');

    // Verify initialization worked
    if (!StorageService.isInitialized()) {
      throw Exception('StorageService initialization failed');
    }

    print('All services initialized successfully');
  } catch (e, stackTrace) {
    print('CRITICAL ERROR in main(): $e');
    print('Stack trace: $stackTrace');
    // Still run the app but with error logging
  }

  runApp(const EMVSimulatorApp());
}

class EMVSimulatorApp extends StatelessWidget {
  const EMVSimulatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EMV Card Simulator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}
