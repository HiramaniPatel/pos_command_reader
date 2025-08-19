import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:pos_command_reader/firebase_options.dart';
import 'package:pos_command_reader/services/Firebase_logging_service.dart';
import 'package:pos_command_reader/services/emv_transaction_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/home_screen.dart';
import 'services/storage_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  await FirebaseLoggingService.initialize();

  // Initialize storage service
  final prefs = await SharedPreferences.getInstance();
  StorageService.initialize(prefs);
  EMVTransactionService.initialize(prefs); // ADD THIS LINE

  runApp(const EMVSimulatorApp());
}

class EMVSimulatorApp extends StatelessWidget {
  const EMVSimulatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EMV Card Simulator',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}
