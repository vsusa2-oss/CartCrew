import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';

import 'models.dart';
import 'parse_items.dart';
import 'services.dart';

/// Stand-ins for Firebase, used by main_demo.dart and the tests. Everything lives in memory.
class DemoAuth implements AuthService {
  final _changes = StreamController<Account?>.broadcast();
  Account? _account;
  String? _sentTo;

  void become(Account? a) {
    _account = a;
    _changes.add(a);
  }

  @override
  Stream<Account?> get changes async* {
    yield _account;
    yield* _changes.stream;
  }

  @override
  Future<String> sendCode(String phone, OtpPurpose purpose, {void Function()? onAuto}) async {
    _sentTo = phone;
    return 'demo';
  }

  @override
  Future<void> verifyCode(String verificationId, String code, OtpPurpose purpose) async {
    if (code != '123456') throw const AppError("Code doesn't match", code: 'invalid-verification-code');
    if (purpose == OtpPurpose.reauthenticate) return;
    become(Account(uid: purpose == OtpPurpose.link ? _account!.uid : 'u$_sentTo', phone: _sentTo));
  }

  @override
  Future<void> google({bool reauthenticate = false}) async {
    if (!reauthenticate) become(const Account(uid: 'google', email: 'you@example.com', displayName: 'Sam'));
  }

  @override
  Future<void> sendEmailLink(String email) async {}
  @override
  Future<bool> completeEmailLink(Uri link) async => false;
  @override
  Future<void> signOut() async => become(null);
}

class DemoDevice implements Device {
  final connection = StreamController<bool>.broadcast(), openedLinks = StreamController<Uri>.broadcast();
  @override
  Stream<bool> get online => connection.stream;
  @override
  Stream<Uri> get links => openedLinks.stream;
  @override
  Future<String?> installToken() async => null;
  @override
  Future<String?> pushToken() async => null;
  @override
  bool get remembersAnswers => false;
  @override
  Future<void> askForEverything() async {}
  @override
  Stream<String> get pushTokenChanges => const Stream.empty();
  @override
  Future<String> timeZone() async => 'America/Chicago';
}

class DemoApi implements Api {
  DemoApi(this.db, this.auth);
  final FakeFirebaseFirestore db;
  final DemoAuth auth;
  var _n = 0;

  String get _uid => auth._account!.uid;
  DocumentReference<Json> _home(String hid) => db.doc('households/$hid');

  @override
  Future<void> createHousehold({required String name, required Country country, required String postalCode, String? address, String? photoUrl}) async {
    final hid = 'home${_n++}', home = _home(hid);
    final user = (await db.doc('users/$_uid').get()).data()!;
    await home.set({'name': name, 'country': country.code, 'postalCode': postalCode, 'area': '${country.code}_$postalCode', 'address': address, 'photoUrl': photoUrl, 'backupCode': 'K7M2QX', 'createdBy': _uid, 'plan': 'free'});
    await home.collection('stores').doc(anyStoreId).set({'name': 'Any store', 'category': 'any', 'source': 'custom', 'openCount': 0});
    await home.collection('members').doc(_uid).set({'role': 'ADMIN', 'displayName': user['displayName'], 'phoneMasked': '', 'joinedAt': Timestamp.now(), 'lastActiveAt': Timestamp.now()});
    await db.doc('users/$_uid').update({'householdId': hid, 'homeIds': {...Profile.fromDoc(await db.doc('users/$_uid').get()).homeIds, hid}.toList()});
    watchForActivity(hid);
  }

  /// Does what the onItemWritten function does on the server: writes the activity feed.
  void watchForActivity(String hid) {
    final last = <String, ItemStatus>{};
    var first = true;
    _home(hid).collection('items').snapshots().listen((s) async {
      for (final d in s.docs) {
        final item = Item.fromDoc(d), before = last[item.id];
        last[item.id] = item.status;
        if (first || before == item.status) continue;
        final by = d.data()['updatedBy'] as String;
        final (type, verb) = switch (item.status) {
          ItemStatus.bought => ('ITEM_BOUGHT', 'bought'),
          ItemStatus.notAvailable => ('ITEM_NOT_AVAILABLE', "couldn't find"),
          ItemStatus.noLongerNeeded => ('ITEM_SKIPPED', 'skipped'),
          ItemStatus.toBuy => before == null ? ('ITEM_ADDED', 'added') : ('ITEM_REOPENED', 'put back'),
        };
        final name = (await _home(hid).collection('members').doc(by).get()).data()?['displayName'] as String? ?? 'Member';
        await _home(hid).collection('activityLogs').add({'type': type, 'actorUid': by, 'actorName': name, 'summary': '$verb ${item.name}', 'itemId': item.id, 'storeId': item.storeId, 'createdAt': Timestamp.now()});
      }
      first = false;
    });
  }

  @override
  Future<SentInvite> sendPhoneInvite(String hid, String phone, {required bool admin}) async {
    final code = '${482000 + _n++}';
    final ref = await _home(hid).collection('invitations').add({
      'phoneMasked': '+${phone.substring(1, phone.length - 10)} •••-•••-${phone.substring(phone.length - 4)}', 'role': admin ? 'ADMIN' : 'MEMBER', 'status': 'PENDING', 'backupCode': code,
      'expiresAt': Timestamp.fromDate(DateTime.now().add(const Duration(days: 7))), 'lastSentAt': Timestamp.now(), 'createdBy': _uid,
    });
    return (id: ref.id, joinUrl: 'https://cartcrew.app/join/demo', code: code, smsSent: false);
  }

  @override
  Future<SentInvite> resendInvite(String hid, String inviteId) async {
    final ref = _home(hid).collection('invitations').doc(inviteId);
    await ref.update({'lastSentAt': Timestamp.now()});
    return (id: inviteId, joinUrl: 'https://cartcrew.app/join/demo', code: (await ref.get()).data()!['backupCode'] as String, smsSent: false);
  }

  @override
  Future<void> revokeInvite(String hid, String inviteId) => _home(hid).collection('invitations').doc(inviteId).update({'status': 'REVOKED'});
  @override
  Future<List<FoundInvite>> pendingInvites() async => const [];
  @override
  Future<void> acceptInvite({String? token, String? code, FoundInvite? found}) async => throw const AppError("Joining another person's home needs the real app.", code: 'not-found');

  @override
  Future<void> separateStores(String hid, String storeId) async {}

  @override
  Future<void> manageMember(String hid, String uid, String action) async {
    final ref = _home(hid).collection('members').doc(uid);
    if (action != 'remove') return ref.update({'role': action == 'promote' ? 'ADMIN' : 'MEMBER'});
    await ref.delete();
    if (uid != _uid) return;
    final left = Profile.fromDoc(await db.doc('users/$uid').get()).homeIds.difference({hid}).toList();
    await db.doc('users/$uid').update({'householdId': left.firstOrNull, 'homeIds': left});
  }

  @override
  Future<void> deleteAccount() => db.doc('users/$_uid').delete();

  @override
  Future<List<NearbyStore>> nearbyStores({required Country country, String? postalCode, double? lat, double? lng}) async {
    // The same as the server's followHome, but by country alone.
    final home = _home((await db.doc('users/$_uid').get()).data()!['householdId'] as String);
    for (final s in (await home.collection('stores').get()).docs) {
      final its = s.data()['country'] ?? (s.id.startsWith('demo_') ? s.id.split('_')[1] : 'US');
      if (s.id != anyStoreId) await s.reference.update({'country': its, 'away': its != country.code});
    }
    if (postalCode != null) await home.update({'area': '${country.code}_$postalCode'});
    return [
    for (final (i, name) in switch (country) {
      Country.us => ['Walgreens', 'Walmart Supercenter', 'Home Depot', 'Lowe\'s'],
      Country.gb => ['Tesco Express', 'Boots', 'Sainsbury\'s', 'B&Q'],
      Country.india => ['Apollo Pharmacy', 'DMart', 'Reliance Fresh', 'Nilgiris'],
    }.indexed)
      NearbyStore.fromJson({'placeId': 'demo_${country.code}_$i', 'name': name, 'source': 'custom', 'distanceMeters': 1900 + 2300 * i, 'lat': 30.5, 'lng': -97.8}),
    ];
  }

  /// A few fixed answers. The real app asks Gemini on the server.
  @override
  Future<List<Product>> searchProducts(String text) async {
    Json own(String id, String name, int meters) => {'id': id, 'name': name, 'distanceMeters': meters};
    Json near(String name, String category, int meters) => {'placeId': 'demo_$name', 'name': name, 'category': category, 'source': 'custom', 'distanceMeters': meters, 'lat': 30.5, 'lng': -97.8};
    final heb = own('heb', 'H-E-B', 2900), costco = own('costco', 'Costco', 6760), target = own('target', 'Target', 7100), desi = own('desi', 'Desi Bazaar', 9800), cvs = own('cvs', 'CVS Pharmacy', 1770);
    final walmart = near('Walmart', 'supermarket', 4200), walgreens = near('Walgreens', 'pharmacy', 1900), ross = near('Ross Dress for Less', 'clothes', 5400);
    final food = [heb, costco, target, desi, walmart], clothes = [target, walmart, ross], medicine = [cvs, heb, target, walgreens, walmart];
    Product p(String emoji, String name, String category, String details, List<String> units, List<Json> stores, [List<String> sizes = const []]) =>
        Product.fromJson({'emoji': emoji, 'name': name, 'category': category, 'details': details, 'units': units, 'sizes': sizes, 'stores': stores});
    final said = normalize(text);
    return [
      if (said.startsWith('banana')) p('🍌', 'Bananas', 'groceries', 'Sold loose or as a bunch of 5 to 7', ['piece', 'bunch', 'lb'], food),
      if (said == 'milk') ...[
        p('🥛', 'Milk', 'groceries', 'Fresh, in a jug or carton', ['gallon', 'half gallon', 'carton'], food), p('🥛', 'Whole milk', 'groceries', 'Full fat, best for chai and curd', ['gallon', 'half gallon'], food),
        p('🥛', 'Almond milk', 'groceries', 'Dairy free, sweetened or unsweetened', ['carton'], [heb, costco, target, walmart]),
      ],
      if (said.startsWith('cloth')) ...[
        p('👕', 'T-shirt', 'clothing', 'Short sleeves, plain or printed', ['piece', 'pack'], clothes, ['S', 'M', 'L', 'XL']), p('👖', 'Jeans', 'clothing', 'Sold by waist and length', ['pair'], clothes, ['30', '32', '34', '36']),
      ],
      if (said == 'denim jacket') p('🧥', 'Denim jacket', 'clothing', 'Button front, usually cotton', ['piece'], clothes, ['S', 'M', 'L', 'XL']),
      if (said == 'medicine') ...[
        p('💊', 'Pain reliever', 'pharmacy', 'Tablets, capsules or liquid', ['box', 'bottle', 'strip'], medicine), p('🧴', 'Cough syrup', 'pharmacy', 'Liquid in a bottle', ['bottle'], medicine),
        p('🧴', 'Antiseptic cream', 'pharmacy', 'Cream in a tube', ['tube'], medicine),
      ],
    ];
  }

  /// A few fixed answers. The real app asks Gemini on the server.
  @override
  Future<Plan> planItems(String text) async {
    final said = normalize(text);
    if (said.contains('sorry')) return (items: <PlannedItem>[], question: "That doesn't sound like something to buy. What do you need?");
    Json own(String id, String name, int meters) => {'id': id, 'name': name, 'distanceMeters': meters};
    final heb = own('heb', 'H-E-B', 2900), desi = own('desi', 'Desi Bazaar', 9800), target = own('target', 'Target', 7100);
    final ross = {'placeId': 'demo_ross', 'name': 'Ross Dress for Less', 'category': 'clothes', 'source': 'custom', 'distanceMeters': 5400, 'lat': 30.5, 'lng': -97.8};
    final known = [
      if (said.contains('butter chicken'))
        for (final (name, qty, stores) in [
          ('Chicken thighs', '1.5 lb', [heb]), ('Butter', '1 stick', [heb]), ('Tomatoes', '1.5 lb', [heb, desi]), ('Heavy cream', '1 cup', [heb]), ('Plain yogurt', '1 cup', [heb, desi]),
          ('Onion', '1', [heb]), ('Ginger garlic paste', '1 jar', [desi]), ('Garam masala', '1 pack', [desi, heb]), ('Kashmiri chili powder', '1 pack', [desi]), ('Kasuri methi', '1 pack', [desi]),
        ])
          PlannedItem.fromJson({'name': name, 'qty': qty, 'dish': 'Butter chicken', 'category': 'groceries', 'stores': stores}),
      if (said.contains('denim jacket')) PlannedItem.fromJson({'name': 'Denim jacket', 'category': 'clothing', 'stores': [ross, target]}),
    ];
    if (known.isNotEmpty) return (items: known, question: null);
    final hid = (await db.doc('users/$_uid').get()).data()!['householdId'];
    final stores = [for (final d in (await _home('$hid').collection('stores').get()).docs) Store.fromDoc(d)];
    return (items: [
      for (final i in parseItems(text, stores))
        PlannedItem.fromJson({'name': i.name, 'qty': i.qty, 'notes': i.notes, 'newStore': i.newStore, 'category': guessCategory(i.name).name, 'stores': [for (final s in stores) if (s.id == i.storeId) own(s.id, s.name, s.distanceMeters ?? 0)]}),
    ], question: null);
  }

  @override
  Future<void> findPictures(List<String> names) async {}

  /// The demo has no Gemini, so it knows a few things only.
  @override
  Future<List<String?>> findAisles(List<String> names) async => [
    for (final n in names) if (_aisles.entries.where((e) => e.value.contains(n)).firstOrNull?.key case final k?) '$k ${Aisle.values.byName(k).emoji}' else null,
  ];
  static const _aisles = {
    'vegetables': ['tomatoes', 'carrots', 'coriander', 'ginger', 'onions'],
    'staples': ['toor dal', 'basmati rice', 'atta', 'chia seeds'],
    'dairy': ['milk', 'eggs', 'paneer', 'yogurt'],
    'cooking': ['olive oil', 'garam masala'],
    'household': ['toilet paper', 'dish soap'],
  };

  @override
  Future<void> disconnectAssistant(String id) => db.doc('users/$_uid/connectedApps/$id').update({'status': 'REVOKED'});

  @override
  Future<String> uploadPhoto(Uint8List bytes) async => throw const AppError('Photos need the real app.');
}

const sampleAccount = Account(uid: 'rohan', phone: '+15125550123');

/// "The Sharma Home" from the product spec, with a few days of shopping in it.
Future<void> seedSample(FakeFirebaseFirestore db) async {
  final now = DateTime.now(), home = db.doc('households/sample');
  Timestamp at(Duration ago) => Timestamp.fromDate(now.subtract(ago));
  await db.doc('users/rohan').set({'displayName': 'Rohan', 'phoneE164': sampleAccount.phone, 'householdId': 'sample'});
  await home.set({'name': 'The Sharma Home', 'country': 'US', 'postalCode': '78641', 'area': 'US_78641', 'backupCode': 'K7M2QX', 'createdBy': 'rohan', 'plan': 'free'});
  for (final (uid, name, role, phone, ago) in [
    ('rohan', 'Rohan', 'ADMIN', '+1 •••-•••-0123', Duration.zero),
    ('priya', 'Priya', 'ADMIN', '+1 •••-•••-4821', const Duration(minutes: 12)),
    ('dev', 'Dev', 'MEMBER', '+1 •••-•••-7730', const Duration(hours: 5)),
  ]) {
    await home.collection('members').doc(uid).set({'role': role, 'displayName': name, 'phoneMasked': phone, 'joinedAt': at(const Duration(days: 20)), 'lastActiveAt': at(ago)});
  }
  for (final (id, name, meters) in [(anyStoreId, 'Any store', null), ('costco', 'Costco', 6760), ('heb', 'H-E-B', 2900), ('desi', 'Desi Bazaar', 9800), ('cvs', 'CVS Pharmacy', 1770), ('target', 'Target', 7100)]) {
    await home.collection('stores').doc(id).set({'name': name, 'category': 'store', 'source': 'custom', 'openCount': 0, 'distanceMeters': ?meters});
  }
  Json item(String name, String store, String by, {String status = 'TO_BUY', String? qty, String? notes, String? boughtBy, Duration ago = const Duration(hours: 3)}) => {
    'name': name, 'nameLower': normalize(name), 'storeId': store, 'category': guessCategory(name).name, 'status': status, 'addedBy': by, 'updatedBy': boughtBy ?? by, 'updatedAt': at(ago),
    'qty': qty, 'notes': notes, 'boughtBy': boughtBy, 'boughtAt': boughtBy == null ? null : at(ago), 'alsoTappedBy': <String>[],
  };
  for (final i in [
    item('Toilet paper', 'costco', 'priya', qty: '30 rolls'),
    item('Olive oil', 'costco', 'rohan', qty: '2 L', notes: 'extra virgin'),
    item('AA batteries', 'costco', 'dev', qty: '24 pack'),
    item('Milk', 'heb', 'priya', qty: '2 gallons', notes: 'low-fat'),
    item('Tomatoes', 'heb', 'rohan'),
    item('Paneer', 'desi', 'priya', qty: '400 g'),
    item('Basmati rice', 'desi', 'priya', qty: '10 lb'),
    item('Blue tie', 'target', 'dev', notes: 'size M'),
    item('Steel ladle', 'target', 'priya', status: 'NOT_AVAILABLE'),
    item('Eggs', 'heb', 'priya', status: 'BOUGHT', boughtBy: 'priya', ago: const Duration(minutes: 40)),
    item('Paracetamol', 'cvs', 'rohan', status: 'BOUGHT', boughtBy: 'priya', ago: const Duration(days: 4)),
    item('Dish soap', 'target', 'dev', status: 'BOUGHT', boughtBy: 'dev', ago: const Duration(days: 2)),
  ]) {
    await home.collection('items').add(i);
    if (i['status'] == 'BOUGHT') {
      await home.collection('homeStock').doc(stockIdFor(i['name'] as String)).set({
        'name': i['name'], 'nameLower': i['nameLower'], 'category': i['category'], 'preferredStoreId': i['storeId'], 'lastBoughtBy': i['boughtBy'], 'lastBoughtAt': i['boughtAt'], 'inStock': true,
      });
    }
  }
  await db.doc('users/rohan/connectedApps/c1').set({'source': 'claude', 'clientName': 'Claude', 'scopes': ['items:read', 'items:write'], 'status': 'ACTIVE', 'lastUsedAt': at(const Duration(hours: 2))});
  for (final (uid, name, type, summary, ago) in [
    ('priya', 'Priya', 'ITEM_BOUGHT', 'bought Eggs at H-E-B via Gemini', const Duration(minutes: 40)),
    ('dev', 'Dev', 'ITEM_ADDED', 'added AA batteries for Costco', const Duration(hours: 3)),
  ]) {
    await home.collection('activityLogs').add({'actorUid': uid, 'actorName': name, 'type': type, 'summary': summary, 'createdAt': at(ago)});
  }
}
