import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/app_state.dart';
import 'data/browser.dart';
import 'data/firebase_services.dart';
import 'firebase_options.dart';

/// Set to 127.0.0.1 to run against the Firebase emulators.
const _emulators = String.fromEnvironment('EMULATOR_HOST');

FirebaseFirestore _firestore() {
  final db = FirebaseFirestore.instance;
  const settings = Settings(persistenceEnabled: true, cacheSizeBytes: 100 * 1024 * 1024);
  // Signing out makes a new instance, which starts with the default settings.
  if (db.settings.cacheSizeBytes != settings.cacheSizeBytes) db.settings = settings;
  return db;
}

Future<void> _clearCache() async {
  final db = FirebaseFirestore.instance;
  await db.terminate();
  await db.clearPersistence();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final options = await DefaultFirebaseOptions.load();
  if (options == null) {
    runApp(const MaterialApp(home: Scaffold(body: Center(child: Padding(padding: EdgeInsets.all(24), child: Text('This build has no Firebase project. See "Connect Firebase" in README.md.'))))));
    return;
  }
  await Firebase.initializeApp(options: options);
  if (_emulators.isNotEmpty) {
    SemanticsBinding.instance.ensureSemantics(); // Lets browser tests find the controls.
    await FirebaseAuth.instance.useAuthEmulator(_emulators, 9099);
    await FirebaseAuth.instance.setSettings(appVerificationDisabledForTesting: true);
    FirebaseFirestore.instance.useFirestoreEmulator(_emulators, 8080);
    FirebaseFunctions.instance.useFunctionsEmulator(_emulators, 5001);
  }
  if (kIsWeb) clearAddress();
  final prefs = await SharedPreferences.getInstance();
  runApp(CartCrewApp(
    state: AppState(auth: FirebaseAuthService(prefs), api: FirebaseApi(), device: PhoneDevice(prefs), prefs: prefs, firestore: _firestore, clearCache: _clearCache),
  ));
}
