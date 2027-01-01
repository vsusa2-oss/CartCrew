import 'package:firebase_core/firebase_core.dart';

/// Values come from --dart-define-from-file=firebase.env.json (see README). Running
/// `flutterfire configure` replaces this file and works too.
class DefaultFirebaseOptions {
  static const currentPlatform = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_API_KEY'),
    appId: String.fromEnvironment('FIREBASE_APP_ID'),
    messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID'),
    projectId: String.fromEnvironment('FIREBASE_PROJECT_ID'),
    storageBucket: String.fromEnvironment('FIREBASE_STORAGE_BUCKET'),
    authDomain: String.fromEnvironment('FIREBASE_AUTH_DOMAIN'),
  );
  static bool get isSet => currentPlatform.apiKey.isNotEmpty && currentPlatform.projectId.isNotEmpty;
}
