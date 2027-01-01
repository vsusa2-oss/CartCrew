import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/app_state.dart';
import 'data/demo.dart';

/// CartCrew without Firebase, for trying the screens. Build with `-t lib/main_demo.dart`.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setUrlStrategy(null); // The browser preview runs in a frame that doesn't allow URL changes.
  final db = FakeFirebaseFirestore(), auth = DemoAuth(), api = DemoApi(db, auth);
  await seedSample(db);
  api.watchForActivity('sample');
  runApp(CartCrewApp(
    state: AppState(
      auth: auth, api: api, device: DemoDevice(), prefs: await SharedPreferences.getInstance(), firestore: () => db,
      openSample: () async => auth.become(sampleAccount),
    ),
  ));
}
