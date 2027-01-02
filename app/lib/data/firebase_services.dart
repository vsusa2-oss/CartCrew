import 'dart:async';
import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:play_install_referrer/play_install_referrer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:speech_to_text/speech_to_text.dart';
import 'browser.dart';
import 'models.dart';
import 'services.dart';

/// The OAuth web client id from Firebase console > Authentication > Google. Google Sign-In needs it.
const googleServerClientId = String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');

class FirebaseAuthService implements AuthService {
  FirebaseAuthService(this._prefs);
  final SharedPreferences _prefs;
  final _auth = FirebaseAuth.instance;
  Future<void>? _googleReady;

  @override
  Stream<Account?> get changes => _auth.userChanges().map((u) => u == null
      ? null
      : Account(uid: u.uid, phone: u.phoneNumber, email: u.email, displayName: u.displayName, photoUrl: u.photoURL));

  AppError _error(FirebaseAuthException e) {
    final text = e.message ?? '';
    final seconds = RegExp(r'Try again in (\d+) seconds').firstMatch(text)?.group(1);
    if (seconds != null) {
      return AppError('Too many codes requested. Try again in ${(int.parse(seconds) / 60).ceil()} min.', retryAfter: int.parse(seconds), code: 'rate-limited');
    }
    final message = switch (e.code) {
      'invalid-verification-code' => "Code doesn't match",
      'session-expired' || 'code-expired' => 'That code has expired. Send a new one.',
      'invalid-phone-number' => "That phone number isn't valid.",
      'too-many-requests' || 'quota-exceeded' => 'Too many attempts. Try again later.',
      'network-request-failed' => "You're offline. Connect and try again.",
      'credential-already-in-use' || 'account-exists-with-different-credential' => 'That number already has a CartCrew account. Sign out and sign in with the number instead.',
      'popup-closed-by-user' || 'cancelled-popup-request' => 'Google sign-in was cancelled.',
      'popup-blocked' => 'Your browser blocked the Google window. Allow pop-ups for this page and try again.',
      'user-mismatch' => 'Use the same account you are signed in with.',
      'invalid-action-code' || 'expired-action-code' => 'That sign-in link has expired. Send a new one.',
      _ => "Sign-in didn't work. Try again.",
    };
    return AppError(message, code: e.code);
  }

  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on FirebaseAuthException catch (e) {
      throw _error(e);
    }
  }

  Future<void> _use(AuthCredential credential, OtpPurpose purpose) => _guard(() async {
    final user = _auth.currentUser;
    switch (purpose) {
      case OtpPurpose.signIn:
        await _auth.signInWithCredential(credential);
      case OtpPurpose.link:
        await user!.linkWithCredential(credential);
      case OtpPurpose.reauthenticate:
        await user!.reauthenticateWithCredential(credential);
    }
    // The rules and functions read phone_number and auth_time from the token, so get a new one now.
    await _auth.currentUser?.getIdToken(true);
  });

  @override
  Future<String> sendCode(String phone, OtpPurpose purpose, {void Function()? onAuto}) {
    final sent = Completer<String>();
    unawaited(_auth.verifyPhoneNumber(
      phoneNumber: phone,
      verificationCompleted: (credential) async {
        try {
          await _use(credential, purpose);
          onAuto?.call();
          if (!sent.isCompleted) sent.complete('');
        } on AppError catch (e) {
          if (!sent.isCompleted) sent.completeError(e);
        }
      },
      verificationFailed: (e) {
        if (!sent.isCompleted) sent.completeError(_error(e));
      },
      codeSent: (id, _) {
        if (!sent.isCompleted) sent.complete(id);
      },
      codeAutoRetrievalTimeout: (_) {},
    ).catchError((Object e) {
      if (!sent.isCompleted) sent.completeError(e is FirebaseAuthException ? _error(e) : const AppError("Couldn't send a code. Try again."));
    }));
    return sent.future;
  }

  @override
  Future<void> verifyCode(String verificationId, String code, OtpPurpose purpose) =>
      _use(PhoneAuthProvider.credential(verificationId: verificationId, smsCode: code), purpose);

  @override
  Future<void> google({bool reauthenticate = false}) async {
    if (kIsWeb) {
      // Safari only opens the window while it still counts as the person's tap, so nothing may come before this.
      final provider = GoogleAuthProvider();
      await _guard(() => reauthenticate ? _auth.currentUser!.reauthenticateWithPopup(provider) : _auth.signInWithPopup(provider));
      await _auth.currentUser?.getIdToken(true);
      return;
    }
    final google = GoogleSignIn.instance;
    try {
      await (_googleReady ??= google.initialize(serverClientId: googleServerClientId.isEmpty ? null : googleServerClientId));
      final account = await google.authenticate();
      await _use(GoogleAuthProvider.credential(idToken: account.authentication.idToken), reauthenticate ? OtpPurpose.reauthenticate : OtpPurpose.signIn);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) throw const AppError('Google sign-in was cancelled.', code: 'cancelled');
      throw const AppError("Google sign-in didn't work. Try your phone number.");
    }
  }

  @override
  Future<void> sendEmailLink(String email) => _guard(() async {
    await _auth.sendSignInLinkToEmail(
      email: email,
      actionCodeSettings: ActionCodeSettings(
        url: '$publicUrl/signin', handleCodeInApp: true,
        androidPackageName: kIsWeb ? null : 'app.cartcrew', androidInstallApp: true, iOSBundleId: kIsWeb ? null : 'app.cartcrew',
      ),
    );
    await _prefs.setString('emailForLink', email);
  });

  @override
  Future<bool> completeEmailLink(Uri link) async {
    final url = link.toString();
    if (!_auth.isSignInWithEmailLink(url)) return false;
    final email = _prefs.getString('emailForLink');
    if (email == null) throw const AppError('Open the link on the phone you asked for it on.');
    await _guard(() => _auth.signInWithEmailLink(email: email, emailLink: url));
    await _prefs.remove('emailForLink');
    return true;
  }

  @override
  Future<void> signOut() async {
    await _auth.signOut();
    if (_googleReady != null) await GoogleSignIn.instance.signOut();
  }
}

class FirebaseApi implements Api {
  final _functions = FirebaseFunctions.instance;

  Future<Map<String, Object?>> _call(String name, [Map<String, Object?> data = const {}, int seconds = 30]) async {
    try {
      final r = await _functions.httpsCallable(name, options: HttpsCallableOptions(timeout: Duration(seconds: seconds))).call<Object?>(data);
      return (r.data as Map).cast<String, Object?>();
    } on FirebaseFunctionsException catch (e) {
      final details = e.details is Map ? e.details as Map : const {};
      // Functions write their messages for people, except for these two, which come from the SDK.
      // On the web, the SDK adds the HTTP status to the end: "Try again. [503]".
      final said = e.message?.replaceFirst(RegExp(r'\s*\[\d{3}\]$'), '');
      final message = switch (e.code) {
        'internal' || 'unknown' => 'Something went wrong. Try again.',
        'unavailable' when said == null || said == 'UNAVAILABLE' => "You're offline. Connect and try again.",
        _ => said ?? 'Something went wrong. Try again.',
      };
      throw AppError(message, retryAfter: (details['retryAfter'] as num?)?.toInt(), code: details['reason'] as String? ?? e.code);
    } on PlatformException {
      throw const AppError('Something went wrong. Try again.');
    }
  }

  SentInvite _sent(Map<String, Object?> r) =>
      (id: r['inviteId']! as String, joinUrl: r['joinUrl']! as String, code: r['backupCode']! as String, smsSent: r['smsSent'] == true);

  @override
  Future<void> createHousehold({required String name, required Country country, required String postalCode, String? address, String? photoUrl}) =>
      _call('createHousehold', {'name': name, 'country': country.code, 'postalCode': postalCode, 'address': ?address, 'photoUrl': ?photoUrl});

  @override
  Future<SentInvite> sendPhoneInvite(String hid, String phone, {required bool admin}) async =>
      _sent(await _call('sendPhoneInvite', {'householdId': hid, 'phoneE164': phone, 'role': admin ? 'ADMIN' : 'MEMBER'}));

  @override
  Future<SentInvite> resendInvite(String hid, String inviteId) async => _sent(await _call('resendInvite', {'householdId': hid, 'inviteId': inviteId}));

  @override
  Future<void> revokeInvite(String hid, String inviteId) => _call('revokeInvite', {'householdId': hid, 'inviteId': inviteId});

  @override
  Future<List<FoundInvite>> pendingInvites() async => [
    for (final i in ((await _call('getPendingInvites'))['invites']! as List).cast<Map<Object?, Object?>>())
      (inviteId: i['inviteId']! as String, householdId: i['householdId']! as String, householdName: i['householdName']! as String, isAdmin: i['role'] == 'ADMIN'),
  ];

  @override
  Future<void> acceptInvite({String? token, String? code, FoundInvite? found}) => _call('acceptInvite', {
    'token': ?token, 'backupCode': ?code, 'householdId': ?found?.householdId, 'inviteId': ?found?.inviteId,
  });

  @override
  Future<void> manageMember(String hid, String uid, String action) => _call('manageMember', {'householdId': hid, 'uid': uid, 'action': action});

  @override
  Future<void> separateStores(String hid, String storeId) => _call('separateStores', {'householdId': hid, 'storeId': storeId});

  @override
  Future<void> deleteAccount() => _call('deleteAccount');

  @override
  Future<List<NearbyStore>> nearbyStores({required Country country, String? postalCode, double? lat, double? lng}) async {
    final r = await _call('getNearbyStores', {'country': country.code, 'postalCode': ?postalCode, 'lat': ?lat, 'lng': ?lng, 'radiusMeters': 12000});
    return [for (final s in r['stores']! as List) NearbyStore.fromJson((s as Map).cast<String, Object?>())];
  }

  @override
  Future<List<Product>> searchProducts(String text) async => [
    for (final p in (await _call('searchProducts', {'text': text}))['products']! as List) Product.fromJson((p as Map).cast<String, Object?>()),
  ];

  @override
  Future<Plan> planItems(String text) async {
    final r = await _call('planItems', {'text': text});
    return (items: [for (final i in r['items']! as List) PlannedItem.fromJson((i as Map).cast<String, Object?>())], question: r['question'] as String?);
  }

  @override
  Future<void> findPictures(List<String> names) => _call('findPictures', {'names': names}, 120);

  @override
  Future<List<String?>> findAisles(List<String> names) async => ((await _call('findAisles', {'names': names}))['aisles'] as List).cast<String?>();

  @override
  Future<void> disconnectAssistant(String id) => _call('disconnectAssistant', {'id': id});

  @override
  Future<String> uploadPhoto(Uint8List bytes) async {
    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      final ref = FirebaseStorage.instance.ref('uploads/$uid/${DateTime.now().microsecondsSinceEpoch}.jpg');
      await ref.putData(bytes, SettableMetadata(contentType: 'image/jpeg'));
      return await ref.getDownloadURL();
    } on FirebaseException {
      throw const AppError("Couldn't upload the photo. Try again.");
    }
  }
}

class PhoneDevice implements Device {
  PhoneDevice(this._prefs);
  final SharedPreferences _prefs;
  late final _messaging = FirebaseMessaging.instance;

  @override
  Stream<bool> get online async* {
    bool up(List<ConnectivityResult> r) => !r.every((c) => c == ConnectivityResult.none);
    yield up(await Connectivity().checkConnectivity());
    yield* Connectivity().onConnectivityChanged.map(up).distinct();
  }

  @override
  Stream<Uri> get links => AppLinks().uriLinkStream;

  @override
  Future<String?> installToken() async {
    if (kIsWeb || !Platform.isAndroid || _prefs.getBool('referrerRead') == true) return null;
    try {
      final referrer = (await PlayInstallReferrer.installReferrer).installReferrer ?? '';
      await _prefs.setBool('referrerRead', true);
      return Uri.splitQueryString(referrer)['join'];
    } on PlatformException {
      return null; // Not installed from Google Play.
    }
  }

  // The users/{uid}.fcmTokens schema is built on tokens; register() hands out installation ids instead.
  @override
  Future<String?> pushToken() async {
    if (kIsWeb) return null; // Notifications need the installed app.
    final s = await _messaging.requestPermission();
    // ignore: deprecated_member_use
    return s.authorizationStatus == AuthorizationStatus.denied ? null : _messaging.getToken();
  }

  @override
  bool get remembersAnswers => !kIsWeb;

  @override
  Future<void> askForEverything() async {
    for (final ask in <Future<Object?> Function()>[_messaging.requestPermission, SpeechToText().initialize, Geolocator.requestPermission]) {
      try {
        await ask();
      } catch (_) {
        // Each one is optional, and is asked for again only when it's needed.
      }
    }
  }

  @override
  // ignore: deprecated_member_use
  Stream<String> get pushTokenChanges => kIsWeb ? const Stream.empty() : _messaging.onTokenRefresh;

  @override
  Future<String> timeZone() async => kIsWeb ? browserTimeZone() : await const MethodChannel('cartcrew/device').invokeMethod<String>('timeZone') ?? 'UTC';
}
