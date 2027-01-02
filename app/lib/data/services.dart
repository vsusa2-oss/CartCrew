import 'dart:typed_data';

import 'models.dart';

/// An error whose message can be shown as it is.
class AppError implements Exception {
  const AppError(this.message, {this.retryAfter, this.code});
  final String message;
  final int? retryAfter;
  final String? code;
  @override
  String toString() => message;
}

class Account {
  const Account({required this.uid, this.phone, this.email, this.displayName, this.photoUrl});
  final String uid;
  final String? phone, email, displayName, photoUrl;
}

enum OtpPurpose { signIn, link, reauthenticate }

abstract interface class AuthService {
  Stream<Account?> get changes;

  /// Returns a verification id. [onAuto] runs when Android reads the SMS by itself and finishes the sign-in.
  Future<String> sendCode(String phone, OtpPurpose purpose, {void Function()? onAuto});
  Future<void> verifyCode(String verificationId, String code, OtpPurpose purpose);
  Future<void> google({bool reauthenticate = false});
  Future<void> sendEmailLink(String email);

  /// Returns false when the link isn't a sign-in link.
  Future<bool> completeEmailLink(Uri link);
  Future<void> signOut();
}

typedef Plan = ({List<PlannedItem> items, String? question});
typedef SentInvite = ({String id, String joinUrl, String code, bool smsSent});
typedef FoundInvite = ({String inviteId, String householdId, String householdName, bool isAdmin});

/// The Cloud Functions in functions/src.
abstract interface class Api {
  Future<void> createHousehold({required String name, required Country country, required String postalCode, String? address, String? photoUrl});
  Future<SentInvite> sendPhoneInvite(String hid, String phone, {required bool admin});
  Future<SentInvite> resendInvite(String hid, String inviteId);
  Future<void> revokeInvite(String hid, String inviteId);
  Future<List<FoundInvite>> pendingInvites();
  Future<void> acceptInvite({String? token, String? code, FoundInvite? found});
  Future<void> manageMember(String hid, String uid, String action);
  Future<void> separateStores(String hid, String storeId);
  Future<void> deleteAccount();
  Future<List<NearbyStore>> nearbyStores({required Country country, String? postalCode, double? lat, double? lng});
  /// Turns a dish into ingredients, finds likely stores, and asks about what made no sense. Nothing is added until the person agrees.
  Future<Plan> planItems(String text);
  Future<List<Product>> searchProducts(String text);
  /// Finds generic pictures for these names and saves them under `pictures/`.
  Future<void> findPictures(List<String> names);

  /// The [Aisle] name and an emoji for each of up to 60 names, such as "fruit 🍌", or null where there is no answer yet.
  Future<List<String?>> findAisles(List<String> names);
  Future<void> disconnectAssistant(String id);
  Future<String> uploadPhoto(Uint8List bytes);
}

abstract interface class Device {
  Stream<bool> get online;

  /// Join links and email sign-in links, including the one that opened the app.
  Stream<Uri> get links;

  /// The invite token that came through Google Play, on the first launch only.
  Future<String?> installToken();
  Future<String?> pushToken();

  /// Whether this phone remembers an answer. Browsers decide for themselves when to ask again.
  bool get remembersAnswers;

  /// Asks for notifications, microphone and location, one after the other. Any of them may be refused.
  Future<void> askForEverything();
  Stream<String> get pushTokenChanges;
  Future<String> timeZone();
}
