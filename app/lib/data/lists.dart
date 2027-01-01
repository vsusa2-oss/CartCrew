import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'models.dart';

typedef Undo = void Function();

/// List changes for one home. Each one lands in the local cache at once and syncs when it can, so
/// nothing here waits for the network. firestore.rules decides conflicts; see [buy].
class Lists {
  Lists(this.db, this.hid, this.uid, this.onError);
  final FirebaseFirestore db;
  final String hid, uid;
  final void Function(String message) onError;

  DocumentReference<Json> get _home => db.doc('households/$hid');
  DocumentReference<Json> _item(String id) => _home.collection('items').doc(id);
  DocumentReference<Json> _stock(String id) => _home.collection('homeStock').doc(id);
  Json get _stamp => {'updatedBy': uid, 'updatedAt': FieldValue.serverTimestamp(), 'source': 'app'};

  void _send(Future<void> write, String failure) {
    unawaited(write.catchError((Object _) => onError(failure)));
  }

  void _batch(void Function(WriteBatch b) fill, String failure) {
    final b = db.batch();
    fill(b);
    _send(b.commit(), failure);
  }

  Json _newItem({required String name, required String storeId, required Category category, String? qty, String? notes, String? photoUrl, String? linkUrl}) => {
    'name': tidy(name), 'nameLower': normalize(name), 'storeId': storeId, 'category': category.name,
    'status': ItemStatus.toBuy.code, 'addedBy': uid, ..._stamp,
    'qty': qty, 'notes': notes, 'photoUrl': photoUrl, 'linkUrl': linkUrl,
    'boughtBy': null, 'boughtAt': null, 'alsoTappedBy': <String>[],
  };

  Undo add({required String name, required String storeId, required Category category, String? qty, String? notes, String? photoUrl, String? linkUrl}) {
    final ref = _home.collection('items').doc();
    _send(ref.set(_newItem(name: name, storeId: storeId, category: category, qty: qty, notes: notes, photoUrl: photoUrl, linkUrl: linkUrl)), "Couldn't add $name.");
    return () => _send(ref.delete(), "Couldn't undo. $name is still on the list.");
  }

  /// Two writes on purpose. If someone else bought the item first, the rules refuse the first write and
  /// keep their credit, and the second still records this tap. Both survive the app being closed offline.
  Undo buy(Item item, StockEntry? before) {
    final stock = _stock(stockIdFor(item.name));
    _batch((b) {
      b.update(_item(item.id), {'status': ItemStatus.bought.code, 'boughtBy': uid, 'boughtAt': FieldValue.serverTimestamp(), ..._stamp});
      b.set(stock, {
        'name': item.name, 'nameLower': item.nameLower, 'category': item.category.name, 'preferredStoreId': item.storeId,
        'lastBoughtBy': uid, 'lastBoughtAt': FieldValue.serverTimestamp(), 'inStock': true,
      });
    }, 'Someone already updated ${item.name}.');
    _send(_item(item.id).update({'alsoTappedBy': FieldValue.arrayUnion([uid])}), "Couldn't record your tap on ${item.name}.");
    return () {
      _batch((b) {
        b.update(_item(item.id), {'status': ItemStatus.toBuy.code, 'boughtBy': null, 'boughtAt': null, ..._stamp});
        before == null ? b.delete(stock) : b.set(stock, before.raw);
      }, "Couldn't undo. Someone else bought ${item.name}.");
      _send(_item(item.id).update({'alsoTappedBy': FieldValue.arrayRemove([uid])}), "Couldn't undo your tap on ${item.name}.");
    };
  }

  Undo _setStatus(Item item, ItemStatus to, [Json extra = const {}]) {
    _send(_item(item.id).update({'status': to.code, ...extra, ..._stamp}), 'Someone already updated ${item.name}.');
    return () => _send(_item(item.id).update({'status': item.status.code, 'storeId': item.storeId, ..._stamp}), "Couldn't undo the change to ${item.name}.");
  }

  /// No shop has it, so it leaves every shop's list and waits under Unavailable.
  Undo notAnywhere(Item item) => _setStatus(item, ItemStatus.notAvailable, {'storeId': anyStoreId});

  /// Rules let only the last person who changed an item delete it, which is how the activity feed knows who did.
  void delete(Entry e) {
    if (e is StockEntry) return _send(_stock(e.id).delete(), "Couldn't delete ${e.name}.");
    unawaited(_item(e.id).update(_stamp).catchError((Object _) {}));
    _send(_item(e.id).delete(), "Couldn't delete ${e.name}.");
  }

  Undo backToList(Item item, {String? storeId}) => _setStatus(item, ItemStatus.toBuy, {'storeId': ?storeId});

  /// Sends only the fields that changed, so an offline note never overwrites someone else's status change.
  void edit(Item item, Json changes) {
    if (changes.isEmpty) return;
    _send(_item(item.id).update({...changes, ..._stamp}), "Couldn't save ${item.name}.");
  }

  /// Uses a batch, so if two people restock the same thing offline the rules keep just one list item.
  Undo restock(StockEntry s, String storeId) {
    final ref = _home.collection('items').doc();
    _batch((b) {
      b.set(ref, _newItem(name: s.name, storeId: storeId, category: s.category));
      b.update(_stock(s.id), {'inStock': false});
    }, '${s.name} is already back on the list.');
    return () => _batch((b) {
      b.delete(ref);
      b.update(_stock(s.id), {'inStock': true});
    }, "Couldn't undo the restock of ${s.name}.");
  }

  /// Returns the home's own entry when it has this shop already.
  String addCustomStore(String name, Country country, Iterable<Store> existing) {
    if (existing.where((s) => !s.away && storeKey(s.name) == storeKey(name)).firstOrNull case final same?) return same.id;
    final ref = _home.collection('stores').doc();
    _send(ref.set({'name': tidy(name), 'category': 'store', 'source': 'custom', 'country': country.code, 'openCount': 0}), "Couldn't add $name.");
    return ref.id;
  }

  String addNearbyStore(NearbyStore s, Iterable<Store> existing) {
    final id = s.placeId.replaceAll('/', '_');
    final old = existing.where((e) => e.id == id).firstOrNull;
    // Another map can know the same shop by another id, a few streets away at most.
    if (old == null) {
      final same = existing.where((e) => !e.away && storeKey(e.name) == storeKey(s.name) && e.lat != null && e.lng != null && (e.lat! - s.lat).abs() < .0045 && (e.lng! - s.lng).abs() < .0045);
      if (same.isNotEmpty) return same.first.id;
    }
    if (old != null && old.away) {
      _send(_home.collection('stores').doc(id).update({'away': false, 'distanceMeters': s.distanceMeters}), "Couldn't add ${s.name}.");
    } else if (old == null) {
      _send(_home.collection('stores').doc(id).set({
        'name': s.name, 'category': s.category, 'source': s.source, 'placeId': s.placeId,
        'distanceMeters': s.distanceMeters, 'lat': s.lat, 'lng': s.lng, 'openCount': 0,
      }), "Couldn't add ${s.name}.");
    }
    return id;
  }
}
