import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lists.dart';
import 'models.dart';
import 'services.dart';

/// Everything the screens read: who is signed in, and live copies of their home's data.
class AppState extends ChangeNotifier {
  AppState({required this.auth, required this.api, required this.device, required this.prefs, required this.firestore, this.clearCache, this.openSample}) {
    _app.add(auth.changes.listen(_onAccount));
    _app.add(device.online.listen((v) {
      if (v && !online) _pictures.removeWhere((_, p) => p == null);
      online = v;
      notifyListeners();
    }));
    _app.add(device.links.listen(_onLink));
    _app.add(device.pushTokenChanges.listen((_) => _savePushToken()));
    unawaited(_readInstallToken());
  }

  final AuthService auth;
  final Api api;
  final Device device;
  final SharedPreferences prefs;

  /// A getter, because signing out closes the Firestore instance and the next one is new.
  final FirebaseFirestore Function() firestore;

  /// Deletes this phone's copy of the lists after signing out.
  final Future<void> Function()? clearCache;

  /// Set in the demo build only.
  final Future<void> Function()? openSample;

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppState read(BuildContext context) => context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;

  final _app = <StreamSubscription<Object?>>[], _user = <StreamSubscription<Object?>>[], _homeSubs = <StreamSubscription<Object?>>[];
  final _messages = StreamController<String>.broadcast();

  /// Failures to show as a toast, whatever screen is open.
  Stream<String> get messages => _messages.stream;
  void say(String message) => _messages.add(message);

  bool started = false, online = true, phoneSkipped = false;
  Account? account;
  Profile? profile;
  String? joinError;
  List<FoundInvite> foundInvites = const [];

  Household? household;
  List<Member> members = const [];
  List<Store> stores = const [], _merged = const [];
  List<Item> _open = const [], _history = const [];
  List<StockEntry> _stock = const [];
  List<Activity> activity = const [];
  List<Invite> invites = const [];
  List<ConnectedApp> connectedApps = const [];
  Lists? lists;

  /// Collections that haven't delivered a first snapshot yet.
  final _waiting = <String>{};
  bool get loading => _waiting.isNotEmpty;
  bool failed = false;

  String get uid => account?.uid ?? '';
  Member? get me => members.where((m) => m.uid == uid).firstOrNull;
  bool get isAdmin => me?.isAdmin ?? false;
  Country get country => household?.country ?? Country.us;

  List<Item> get items => [..._open, ..._history].where((i) => !_deleting.contains(i.id)).toList();
  List<StockEntry> get stock => _stock.where((s) => !_deleting.contains(s.id)).toList();

  /// Hidden now, and deleted for everyone once the Undo bar is gone. Closing the app before that deletes them at once.
  final _deleting = <String>{};
  final _deletes = <Timer, List<Entry>>{};
  Undo deleteSoon(Iterable<String> ids) {
    final gone = <Entry>[...items, ...stock].where((e) => ids.contains(e.id)).toList();
    _deleting.addAll(ids);
    late final Timer timer;
    timer = Timer(const Duration(seconds: 6), () => _delete(timer));
    _deletes[timer] = gone;
    notifyListeners();
    return () {
      if (_deletes.remove(timer) == null) return;
      timer.cancel();
      _deleting.removeAll(gone.map((e) => e.id));
      notifyListeners();
    };
  }

  void _delete(Timer timer) {
    timer.cancel();
    for (final e in _deletes.remove(timer) ?? const <Entry>[]) {
      lists?.delete(e);
      _deleting.remove(e.id); // so a refused delete shows again
    }
  }

  void finishDeletes() => [..._deletes.keys].forEach(_delete);

  /// Generic product pictures, by stockId. Null means none yet, or still being made.
  final _pictures = <String, Uint8List?>{};
  final _unseen = <String>{};
  final _awaited = <String, StreamSubscription<Object?>>{};
  Uint8List? picture(String name) {
    final id = stockIdFor(name);
    if (!_pictures.containsKey(id)) {
      _pictures[id] = null;
      if (_unseen.isEmpty) scheduleMicrotask(_loadPictures);
      _unseen.add(name);
    }
    return _pictures[id];
  }

  /// Must match VERSION in functions/src/pictures.ts. Older pictures show until there is a new one.
  static const pictureVersion = 3;

  Future<void> _loadPictures() async {
    final names = [..._unseen];
    _unseen.clear();
    // Returns the names that have no up-to-date picture yet.
    Future<List<String>> read(List<String> names, List<Source> from) async {
      final missing = <String>[];
      await Future.wait(names.map((name) async {
        final id = stockIdFor(name);
        for (final source in from) {
          try {
            final d = (await firestore().doc('pictures/$id').get(GetOptions(source: source))).data();
            if (d?['bytes'] case final Blob b) _pictures[id] = b.bytes;
            if (d?['bytes'] != null && d?['version'] == pictureVersion) return;
          } catch (_) {
            // Not on this phone yet, or offline.
          }
        }
        missing.add(name);
      }));
      notifyListeners();
      return missing;
    }

    final missing = await read(names, [Source.cache, Source.server]);
    if (!online) return;
    // Each picture shows the moment it is there, also when a busy picture model made the server put it off.
    for (final name in missing) {
      final id = stockIdFor(name);
      _awaited[id] ??= firestore().doc('pictures/$id').snapshots().listen((d) {
        if (d.data()?['bytes'] case final Blob b when d.data()?['version'] == pictureVersion) {
          _pictures[id] = b.bytes;
          _awaited.remove(id)?.cancel();
          notifyListeners();
        }
      }, onError: (_) => _awaited.remove(id));
    }
    for (var i = 0; i < missing.length; i += 6) {
      final some = missing.skip(i).take(6).toList();
      try {
        await api.findPictures(some);
      } catch (_) {
        // Pictures are a help. The emoji stays until the next try.
      }
    }
  }

  /// Where Gemini said each thing stands in a shop, and an emoji that looks like it, such as "fruit 🍌", by stockId. Kept on the phone, because shops often have no signal.
  late final Map<String, String> _aisles = (jsonDecode(prefs.getString('aisles') ?? '{}') as Map).cast();
  final _sent = <String>{}, _unplaced = <String>{};
  List<String>? _place(String name) {
    final known = _aisles[stockIdFor(name)]?.split(' '), key = normalize(name);
    if ((known?.length ?? 0) < 2 && online && _sent.add(key)) {
      if (_unplaced.isEmpty) scheduleMicrotask(_findAisles);
      _unplaced.add(key);
    }
    return known;
  }

  String emojiOf(String name, Category category) => _place(name)?.elementAtOrNull(1) ?? _aisle(name, category).emoji;
  Aisle aisleOf(Item i) => _aisle(i.name, i.category);
  Aisle _aisle(String name, Category category) =>
        Aisle.values.asNameMap()[_place(name)?.first] ??
        switch (category) {
          Category.pharmacy => Aisle.care,
          Category.clothing => Aisle.clothes,
          Category.home => Aisle.household,
          Category.hardware => Aisle.hardware,
          _ => Aisle.other,
        };

  Future<void> _findAisles() async {
    final all = [..._unplaced];
    _unplaced.clear();
    for (var n = 0; n < all.length; n += 60) {
      final names = all.skip(n).take(60).toList();
      try {
        for (final (k, aisle) in (await api.findAisles(names)).indexed) {
          if (aisle != null) _aisles[stockIdFor(names[k])] = aisle;
        }
        await prefs.setString('aisles', jsonEncode(_aisles));
        notifyListeners();
      } catch (_) {
        // The list still works, in fewer groups. The next start of the app asks again.
      }
    }
  }

  /// Searches already made for the open home, so that going back to one is instant.
  final _products = <String, List<Product>>{};
  Future<List<Product>> products(String query) async {
    final key = '${household?.id} ${household?.country.code} ${household?.postalCode} $query';
    return _products[key] ??= await api.searchProducts(query);
  }

  /// Similar things next to each other, as they stand in a shop.
  List<Item> byAisle(Iterable<Item> items) => items.toList()
    ..sort((a, b) {
      final by = aisleOf(a).index.compareTo(aisleOf(b).index);
      return by != 0 ? by : a.nameLower.compareTo(b.nameLower);
    });

  Iterable<Item> withStatus(ItemStatus s) => items.where((i) => i.status == s);
  Iterable<Item> get boughtToday {
    final now = DateTime.now();
    return withStatus(ItemStatus.bought).where((i) => DateUtils.isSameDay(i.boughtAt, now));
  }

  int get pendingCount => items.where((i) => i.pending).length;
  /// Stores to choose from: those near the home's present address.
  Iterable<Store> get localStores => stores.where((s) => !s.away);

  Store? store(String id) => stores.followedBy(_merged).where((s) => s.id == id).firstOrNull;
  bool isCombined(String id) => _merged.any((s) => s.mergedInto == id);
  String storeName(String id) => store(id)?.name ?? (id == anyStoreId ? 'Any store' : 'Store');
  StockEntry? stockFor(String name) => stock.where((s) => s.id == stockIdFor(name)).firstOrNull;
  /// Also finds "eggs" when "egg" is at home.
  StockEntry? atHome(String name) => stock.where((s) => s.inStock && itemKey(s.name) == itemKey(name)).firstOrNull;
  /// What is still to buy under this name, at any shop. Bought things can always be added again.
  List<Item> listed(String name) => withStatus(ItemStatus.toBuy).where((i) => itemKey(i.name) == itemKey(name)).toList();

  /// Returns null when it was on that shop's list already, where it stays one entry with everyone's name and amount.
  Undo? addItem({required String name, required String storeId, required Category category, String? qty, String? notes, String? photoUrl, String? linkUrl}) {
    final same = listed(name).where((i) => i.storeId == storeId && sameKind(i.notes, i.category, notes, category)).firstOrNull;
    if (same != null && same.askedBy.contains(uid) && [qty, notes, photoUrl, linkUrl].every((v) => v == null)) return null;
    final undo = lists!.add(name: name, storeId: storeId, category: category, qty: qty, notes: notes, photoUrl: photoUrl, linkUrl: linkUrl);
    return same == null ? undo : null;
  }

  String nameOf(String? uid) => uid == this.uid
      ? 'you'
      : uid == deletedUid
      ? 'Deleted Member'
      : members.where((m) => m.uid == uid).firstOrNull?.name ?? 'Former member';

  /// "you", "you and Ben" or "you, Ben and Cat".
  String namesOf(List<String> uids) {
    final all = uids.map(nameOf).toList();
    return all.length < 2 ? all.join() : '${all.sublist(0, all.length - 1).join(', ')} and ${all.last}';
  }

  /// Stores with something to buy, nearest first, then stores without a distance by name.
  List<Store> get activeStores => byDistance(stores.where((s) => _open.any((i) => i.storeId == s.id && i.status == ItemStatus.toBuy && !_deleting.contains(i.id))));
  static List<Store> byDistance(Iterable<Store> s) => [...s]
    ..sort((a, b) {
      final d = (a.distanceMeters ?? 1 << 40).compareTo(b.distanceMeters ?? 1 << 40);
      return d != 0 ? d : a.name.compareTo(b.name);
    });

  bool get hasUnread {
    final seen = prefs.getInt('activitySeen') ?? 0;
    return activity.any((a) => a.actorUid != uid && a.createdAt.millisecondsSinceEpoch > seen);
  }

  void markActivitySeen() {
    unawaited(prefs.setInt('activitySeen', DateTime.now().millisecondsSinceEpoch));
    notifyListeners();
  }

  DocumentReference<Json> get _userDoc => firestore().doc('users/$uid');

  void _onAccount(Account? next) {
    final same = started && next?.uid == account?.uid;
    final phoneChanged = next?.phone != account?.phone;
    account = next;
    started = true;
    if (!same) {
      _clearUser();
      if (next != null) {
        _watchProfile();
        _watchAssistants();
      }
    } else if (next != null && phoneChanged) {
      _syncPhone();
      unawaited(findInvites());
    }
    notifyListeners();
  }

  void _watchProfile() {
    var checked = false;
    _user.add(_userDoc.snapshots().listen((d) {
      if (!d.exists) {
        // An empty cache also looks like a missing profile, so only trust the server's answer.
        if (!d.metadata.isFromCache) {
          unawaited(_userDoc.set({
            'displayName': account?.displayName ?? '', 'phoneE164': account?.phone, 'householdId': null,
            'createdAt': FieldValue.serverTimestamp(), 'email': account?.email, 'photoUrl': account?.photoUrl,
          }).catchError((Object _) => say("Couldn't create your profile. Check your connection and sign in again.")));
        }
        return;
      }
      final before = profile?.householdId;
      profile = Profile.fromDoc(d);
      if (!checked) {
        checked = true;
        _syncPhone();
        unawaited(_savePushToken());
        unawaited(findInvites());
      }
      final now = profile!.householdId;
      if (now != before || (now != null && lists == null)) _watchHome(now);
      _watchOthers(profile!.homeIds.difference({now}));
      notifyListeners();
    }, onError: (Object _) {
      failed = true;
      notifyListeners();
    }));
  }

  final _others = <String, (StreamSubscription<Object?>, Household?)>{};

  /// Every home this person belongs to, by name.
  List<Household> get homes => [?household, for (final (_, h) in _others.values) ?h]..sort((a, b) => a.name.compareTo(b.name));

  void _watchOthers(Set<String> ids) {
    for (final id in _others.keys.toList()) {
      if (!ids.contains(id)) unawaited(_others.remove(id)!.$1.cancel());
    }
    for (final id in ids.where((id) => !_others.containsKey(id))) {
      final sub = firestore().doc('households/$id').snapshots().listen((d) {
        if (_others[id] case (final sub, _)) _others[id] = (sub, d.exists ? Household.fromDoc(d) : null);
        notifyListeners();
      }, onError: (Object _) {});
      _others[id] = (sub, null);
    }
  }

  /// Everything on screen follows, because the profile says which home is open.
  Future<void> openHome(String hid) => _userDoc.update({'householdId': hid});

  void _watchAssistants() {
    _user.add(_userDoc.collection('connectedApps').where('status', isEqualTo: 'ACTIVE').snapshots().listen((s) {
      connectedApps = s.docs.map(ConnectedApp.fromDoc).toList();
      notifyListeners();
    }, onError: (Object _) {}));
  }

  void _syncPhone() {
    final phone = account?.phone;
    if (profile != null && phone != null && profile!.phone != phone) {
      unawaited(_userDoc.update({'phoneE164': phone}).catchError((Object _) {}));
    }
  }

  void _watchHome(String? hid) {
    _clearHome();
    if (hid == null) {
      unawaited(findInvites());
      return;
    }
    joinError = null;
    final home = firestore().doc('households/$hid');
    lists = Lists(firestore(), hid, uid, say);

    void fail(Object _) {
      failed = true;
      notifyListeners();
    }

    void watch(String key, Query<Json> q, void Function(List<Doc>) use) {
      _waiting.add(key);
      _homeSubs.add(q.snapshots(includeMetadataChanges: true).listen((s) {
        // Right after sign-in the cache is empty; keep the loading state until the server answers.
        if (!(s.docs.isEmpty && s.metadata.isFromCache && online)) _waiting.remove(key);
        use(s.docs);
        notifyListeners();
      }, onError: fail));
    }

    _homeSubs.add(home.snapshots().listen((d) {
      if (d.exists) household = Household.fromDoc(d);
      if (d.exists && !d.metadata.hasPendingWrites) _followHome();
      notifyListeners();
    }, onError: fail));
    watch('stores', home.collection('stores'), (d) {
      final all = d.map(Store.fromDoc).toList();
      stores = all.where((s) => s.mergedInto == null).toList();
      _merged = all.where((s) => s.mergedInto != null).toList();
    });
    final items = home.collection('items');
    watch('open', items.where('status', whereIn: [ItemStatus.toBuy.code, ItemStatus.notAvailable.code]),
        (d) {
      _open = Item.once(d.map(Item.fromDoc))..sort((a, b) => a.nameLower.compareTo(b.nameLower));
      _open.forEach(aisleOf); // so that the groups are on the phone before the shop, where there may be no signal
    });
    // shortcut: search and history cover the last 300 finished items, add server search when homes outgrow that.
    watch('history', items.where('status', whereIn: [ItemStatus.bought.code, ItemStatus.noLongerNeeded.code]).orderBy('updatedAt', descending: true).limit(300),
        (d) => _history = d.map(Item.fromDoc).toList());
    watch('stock', home.collection('homeStock'), (d) => _stock = d.map(StockEntry.fromDoc).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())));
    _homeSubs.add(home.collection('activityLogs').orderBy('createdAt', descending: true).limit(50).snapshots().listen((s) {
      activity = s.docs.map(Activity.fromDoc).toList();
      notifyListeners();
    }, onError: fail));

    StreamSubscription<Object?>? inviteSub;
    watch('members', home.collection('members'), (d) {
      members = d.map(Member.fromDoc).toList()..sort((a, b) => a.name.compareTo(b.name));
      // Only admins may read invites, and a role can change while the app is open.
      if (isAdmin && inviteSub == null) {
        inviteSub = home.collection('invitations').where('status', isEqualTo: 'PENDING').snapshots().listen((s) {
          invites = s.docs.map(Invite.fromDoc).toList()..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
          notifyListeners();
        }, onError: (Object _) => invites = const []);
        _homeSubs.add(inviteSub!);
      } else if (!isAdmin && inviteSub != null) {
        unawaited(inviteSub!.cancel());
        inviteSub = null;
        invites = const [];
      }
    });
    unawaited(home.collection('members').doc(uid).update({'lastActiveAt': FieldValue.serverTimestamp()}).catchError((Object _) {}));
  }

  void retry() {
    failed = false;
    _clearUser();
    if (account != null) {
      _watchProfile();
      _watchAssistants();
    }
    notifyListeners();
  }

  void _clearHome() {
    finishDeletes();
    _deleting.clear();
    for (final s in _homeSubs) {
      unawaited(s.cancel());
    }
    _homeSubs.clear();
    _waiting.clear();
    household = null;
    lists = null;
    members = const [];
    stores = _merged = const [];
    _open = _history = const [];
    _stock = const [];
    activity = const [];
    invites = const [];
  }

  void _clearUser() {
    for (final s in _awaited.values) {
      unawaited(s.cancel());
    }
    _awaited.clear();
    _pictures.removeWhere((_, bytes) => bytes == null); // asked for again after the next sign-in
    _watchOthers(const {});
    for (final s in _user) {
      unawaited(s.cancel());
    }
    _user.clear();
    profile = null;
    foundInvites = const [];
    connectedApps = const [];
    _clearHome();
  }

  // ---- Joining ----

  Future<void> _readInstallToken() async {
    final token = await device.installToken();
    if (token != null) await _rememberToken(token);
  }

  Future<void> _onLink(Uri link) async {
    final parts = link.pathSegments;
    if (link.host == Uri.parse(publicUrl).host && parts.length == 2 && parts.first == 'join') return _rememberToken(parts.last);
    try {
      await auth.completeEmailLink(link);
    } on AppError catch (e) {
      say(e.message);
    }
  }

  Future<void> _rememberToken(String token) async {
    await prefs.setString('joinToken', token);
    await findInvites();
  }

  bool get hasJoinToken => prefs.getString('joinToken') != null;

  /// Uses a saved invite link first, then looks for invites sent to this phone number.
  /// Someone who has a home is asked about more of them only when they [addHome].
  Future<void> findInvites({bool addHome = false}) async {
    if (account?.phone == null || profile == null || profile!.displayName.isEmpty) return;
    final token = prefs.getString('joinToken');
    final settled = profile!.householdId != null;
    if (settled && token == null && !addHome) return;
    try {
      if (token != null) {
        try {
          await api.acceptInvite(token: token);
          await prefs.remove('joinToken');
          return;
        } on AppError catch (e) {
          if (e.code != 'unavailable') await prefs.remove('joinToken');
          settled ? say(e.message) : joinError = e.message;
        }
      }
      foundInvites = await api.pendingInvites();
    } on AppError catch (e) {
      if (!settled) joinError ??= e.message;
    }
    notifyListeners();
  }

  void skipPhone() {
    phoneSkipped = true;
    notifyListeners();
  }

  // ---- Profile ----

  Future<void> saveName(String name) async {
    final clean = tidy(name);
    final b = firestore().batch()..update(_userDoc, {'displayName': clean});
    for (final hid in profile?.homeIds ?? const <String>{}) {
      b.update(firestore().doc('households/$hid/members/$uid'), {'displayName': clean});
    }
    await b.commit();
    await findInvites();
  }

  Future<void> saveQuietHours(QuietHours? q) async {
    final tz = await device.timeZone();
    await _userDoc.update({'quietHours': q == null ? FieldValue.delete() : {'start': q.start, 'end': q.end, 'tz': tz}});
  }

  Future<void> saveAssistant(Assistant a) => _userDoc.update({'assistant': a.name});

  Future<void> saveHome({required String name, required Country country, required String postalCode, String? address}) async {
    await firestore()
        .doc('households/${household!.id}')
        .update({'name': tidy(name), 'country': country.code, 'postalCode': postalCode.trim().toUpperCase(), 'address': address});
    _followHome();
  }

  String? _asked;

  /// A new address needs its stores measured again. Searching there makes the server do it.
  void _followHome() {
    final home = household;
    if (home == null || !home.moved || !online || _asked == home.postalCode) return;
    _asked = home.postalCode;
    unawaited(api.nearbyStores(country: home.country, postalCode: home.postalCode).then<void>((_) {}, onError: (Object _) {}));
  }

  /// Everything the phone must allow is asked for once, on its own screen, before anything else can ask.
  bool get askFirst => device.remembersAnswers && prefs.getBool('askedForEverything') != true;
  Future<void> answerAll({required bool ask}) async {
    if (ask) await device.askForEverything();
    await prefs.setBool('askedForEverything', true);
    notifyListeners();
    if (ask) unawaited(_savePushToken());
  }

  /// What the mic listens for. Null follows the phone.
  String? get speechLanguage => prefs.getString('speechLanguage') ?? (country == Country.india ? 'en-IN' : null);
  Future<void> saveSpeechLanguage(String? code) => code == null ? prefs.remove('speechLanguage') : prefs.setString('speechLanguage', code);

  Future<void> _savePushToken() async {
    if (account == null || profile == null || askFirst) return;
    try {
      final token = await device.pushToken();
      if (token != null) await _userDoc.update({'fcmTokens': FieldValue.arrayUnion([token])});
    } catch (_) {
      // Push is optional; the activity feed shows the same updates.
    }
  }

  Future<void> signOut() async {
    if (profile != null && online) {
      try {
        final token = await device.pushToken();
        if (token != null) {
          await _userDoc.update({'fcmTokens': FieldValue.arrayRemove([token])}).timeout(const Duration(seconds: 5));
        }
      } catch (_) {
        // The server prunes tokens that stop working.
      }
    }
    await _leave();
  }

  Future<void> deleteAccount() async {
    await api.deleteAccount();
    await _leave();
  }

  Future<void> _leave() async {
    _clearUser();
    await auth.signOut();
    phoneSkipped = false;
    await clearCache?.call();
  }

  @override
  void dispose() {
    _clearUser();
    for (final s in _app) {
      unawaited(s.cancel());
    }
    unawaited(_messages.close());
    super.dispose();
  }
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);
}
