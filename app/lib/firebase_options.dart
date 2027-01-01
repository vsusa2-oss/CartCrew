import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Values come from --dart-define-from-file=firebase.env.json (see README). In a browser, Firebase
/// Hosting hands out its own project's settings, so one web build works for every project.
class DefaultFirebaseOptions {
  static const _defined = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_API_KEY'),
    appId: String.fromEnvironment('FIREBASE_APP_ID'),
    messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID'),
    projectId: String.fromEnvironment('FIREBASE_PROJECT_ID'),
    storageBucket: String.fromEnvironment('FIREBASE_STORAGE_BUCKET'),
    authDomain: String.fromEnvironment('FIREBASE_AUTH_DOMAIN'),
  );

  static Future<FirebaseOptions?> load() async {
    if (_defined.apiKey.isNotEmpty && _defined.projectId.isNotEmpty) return _defined;
    if (!kIsWeb) return null;
    final r = await http.get(Uri.parse('/__/firebase/init.json'));
    if (r.statusCode != 200) return null;
    final j = (jsonDecode(r.body) as Map).cast<String, Object?>();
    return FirebaseOptions(
      apiKey: j['apiKey']! as String, appId: j['appId']! as String, messagingSenderId: j['messagingSenderId']! as String,
      projectId: j['projectId']! as String, storageBucket: j['storageBucket'] as String?, authDomain: j['authDomain'] as String?,
    );
  }
}
