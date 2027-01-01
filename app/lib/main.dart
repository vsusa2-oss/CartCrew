import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/app_state.dart';
import 'data/firebase_services.dart';
import 'firebase_options.dart';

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
  if (!DefaultFirebaseOptions.isSet) {
    runApp(const MaterialApp(home: Scaffold(body: Center(child: Padding(padding: EdgeInsets.all(24), child: Text('This build has no Firebase project. See "Connect Firebase" in README.md.'))))));
    return;
  }
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  final prefs = await SharedPreferences.getInstance();
  runApp(CartCrewApp(
    state: AppState(auth: FirebaseAuthService(prefs), api: FirebaseApi(), device: PhoneDevice(prefs), prefs: prefs, firestore: _firestore, clearCache: _clearCache),
  ));
}
