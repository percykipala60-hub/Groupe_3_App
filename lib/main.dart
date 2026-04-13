import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'home_screen.dart';
import 'splash_screen.dart';
import 'firebase_options.dart'; // Généré via FlutterFire CLI

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (e) {
    debugPrint("Erreur d'initialisation Firebase : $e");
  }
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Drone Monitoring',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF1B2838),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF171A21),
          elevation: 2,
          shadowColor: Colors.black,
          centerTitle: true,
          titleTextStyle: TextStyle(color: Color(0xFFC7D5E0), fontSize: 22, fontWeight: FontWeight.bold, letterSpacing: 1.2),
          iconTheme: IconThemeData(color: Color(0xFFC7D5E0)),
        ),
        textTheme: const TextTheme(bodyMedium: TextStyle(color: Color(0xFFC7D5E0))),
        colorScheme: const ColorScheme.dark(primary: Color(0xFF66C0F4), surface: Color(0xFF1B2838)),
      ),
      home: const SplashScreen(),
    );
  }
}