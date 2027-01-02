import 'package:flutter/foundation.dart';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

typedef Json = Map<String, dynamic>;
typedef Doc = DocumentSnapshot<Json>;

const anyStoreId = 'any';
const deletedUid = 'deleted';

enum ItemStatus {
  toBuy('TO_BUY', 'To buy'),
  bought('BOUGHT', 'Bought'),
  notAvailable('NOT_AVAILABLE', 'Unavailable'),
  noLongerNeeded('NO_LONGER_NEEDED', 'Skipped');

  const ItemStatus(this.code, this.label);
  final String code;
  final String label;
  static ItemStatus parse(Object? code) => values.firstWhere((s) => s.code == code, orElse: () => toBuy);
}

enum Category {
  groceries('Groceries'),
  pharmacy('Pharmacy'),
  clothing('Clothing'),
  home('Home & Utensils'),
  hardware('Hardware'),
  other('Other');

  const Category(this.label);
  final String label;
  static Category parse(Object? name) => values.firstWhere((c) => c.name == name, orElse: () => other);
}

enum Country {
  us('US', 'United States', '1', 'ZIP code', '78641'),
  gb('GB', 'United Kingdom', '44', 'Postcode', 'SW1A 1AA'),
  india('IN', 'India', '91', 'PIN code', '560001');

  const Country(this.code, this.label, this.dialCode, this.postalLabel, this.postalHint);
  final String code, label, dialCode, postalLabel, postalHint;
  static Country parse(Object? code) => values.firstWhere((c) => c.code == code, orElse: () => us);

  /// Same patterns as requirePostal() in functions/src/households.ts.
  bool validPostal(String v) => switch (this) {
    us => RegExp(r'^\d{5}(-\d{4})?$'),
    gb => RegExp(r'^([A-Z]{1,2}\d[A-Z\d]? ?\d[A-Z]{2}|GIR ?0AA)$'),
    india => RegExp(r'^[1-9]\d{2} ?\d{3}$'),
  }.hasMatch(v.trim().toUpperCase());

  String distance(int meters) {
    final (value, unit) = this == india ? (meters / 1000, 'km') : (meters / 1609.344, 'mi');
    return '${value.toStringAsFixed(1)} $unit';
  }
}

String tidy(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');
String normalize(String name) => tidy(name).toLowerCase();

String _stem(String w) {
  final one = w.length > 3 && w.endsWith('s') && !RegExp(r'(ss|us|is)$').hasMatch(w) ? w.substring(0, w.length - 1) : w;
  return one.replaceFirstMapped(RegExp(r'([sxzoi]|ch|sh)e$'), (m) => m[1]!).replaceFirstMapped(RegExp(r'(.)y$'), (m) => '${m[1]}i');
}

const _accents = {'àáâãäåāă': 'a', 'çćč': 'c', 'èéêëēęě': 'e', 'ìíîïī': 'i', 'ñńň': 'n', 'òóôõöō': 'o', 'śšş': 's', 'ùúûüūů': 'u', 'ýÿ': 'y', 'źžż': 'z'};
String _plain(String s) {
  var out = s.toLowerCase().replaceAll(RegExp('[\u0300-\u036f]'), '');
  _accents.forEach((from, to) => out = out.replaceAll(RegExp('[$from]'), to));
  return out;
}

/// "Eggs", "egg" and "the eggs" are one thing to buy. Must match itemKey() in functions/src/assistant/match.ts.
String itemKey(String name) {
  final words = _plain(name).replaceAll(RegExp("['’]"), '').split(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true)).where((w) => w.isNotEmpty).toList();
  final kept = words.where((w) => !const {'the', 'a', 'an', 'some', 'of', 'my', 'our'}.contains(w)).toList();
  final key = {for (final w in kept.isEmpty ? words : kept) _stem(w)}.join();
  return key.isEmpty ? normalize(name) : key;
}

List<String> _parts(String? s, Pattern by) => [for (final p in (s ?? '').split(by)) if (p.trim().isNotEmpty) p.trim()];
String? _joined(List<String> a, List<String> b, String by) {
  final all = [...a, ...b.where((p) => !a.any((q) => q.toLowerCase() == p.toLowerCase()))];
  return all.isEmpty ? null : all.join(by);
}

/// For these, "for kids" or no size at all can mean a different thing.
bool _exact(Category c) => c == Category.clothing || c == Category.pharmacy;
String _details(String? notes, Category category) =>
    (_parts(notes, ',').where((p) => _exact(category) || !p.toLowerCase().startsWith('for ')).map((p) => p.toLowerCase()).toList()..sort()).join(',');

/// Another size or brand is another thing. Someone who named none is happy with the one that was named.
/// What it's for, such as "For butter chicken", doesn't matter.
bool sameKind(String? a, Category ca, String? b, Category cb) {
  final x = _details(a, ca), y = _details(b, cb);
  return x == y || (!_exact(ca) && !_exact(cb) && (x.isEmpty || y.isEmpty));
}

/// Must match stockId() in functions/src/common.ts.
String stockIdFor(String name) => sha256.convert(utf8.encode(normalize(name))).toString().substring(0, 24);

DateTime? _time(Object? v) => v is Timestamp ? v.toDate() : null;

/// Something with a name that a person can look at or delete: a list item or a Home Stock row.
abstract interface class Entry {
  String get id;
  String get name;
  String get storeId;
  Category get category;
  String? get photoUrl;
}

/// Where things stand together in a shop, in the order a list shows them. Gemini chooses one for each item: see functions/src/aisles.ts.
enum Aisle {
  vegetables('Vegetables & herbs', '🥬'),
  fruit('Fruit', '🍎'),
  staples('Rice, dal, lentils & seeds', '🍚'),
  dairy('Milk, eggs & dairy', '🥛'),
  meat('Meat & fish', '🍗'),
  bakery('Bread & bakery', '🍞'),
  pantry('Pasta, cereal & tins', '🥫'),
  cooking('Spices, oil & sauces', '🧂'),
  snacks('Snacks & sweets', '🍪'),
  drinks('Drinks', '🧃'),
  frozen('Frozen', '🧊'),
  household('Cleaning & home', '🧽'),
  care('Health & personal care', '🧴'),
  baby('Baby & toys', '🍼'),
  pets('Pets', '🐾'),
  clothes('Clothes & shoes', '👕'),
  hardware('Hardware & electronics', '🔧'),
  other('Other things', '🛍️');

  const Aisle(this.label, this.emoji);
  final String label, emoji;
}

class Item implements Entry {
  Item.fromDoc(Doc d) : this._(d.id, d.data()!, d.metadata.hasPendingWrites);
  Item._(this.id, Json d, this.pending)
    : _raw = d,
      name = d['name'] as String? ?? '',
      storeId = d['storeId'] as String? ?? anyStoreId,
      category = Category.parse(d['category']),
      status = ItemStatus.parse(d['status']),
      addedBy = d['addedBy'] as String? ?? '',
      qty = d['qty'] as String?,
      notes = d['notes'] as String?,
      photoUrl = d['photoUrl'] as String?,
      linkUrl = d['linkUrl'] as String?,
      boughtBy = d['boughtBy'] as String?,
      // The server fills timestamps in; until it does, the change was made just now.
      boughtAt = _time(d['boughtAt']) ?? (d['status'] == 'BOUGHT' ? DateTime.now() : null),
      updatedAt = _time(d['updatedAt']) ?? DateTime.now(),
      tappedBy = [...?(d['alsoTappedBy'] as List?)?.cast<String>()],
      askedBy = [d['addedBy'] as String? ?? '', ...?(d['askedBy'] as List?)?.cast<String>()];

  @override
  final String id, name, storeId;
  @override
  final Category category;
  @override
  final String? photoUrl;
  final String addedBy;
  final ItemStatus status;
  final String? qty, notes, linkUrl, boughtBy;
  final DateTime? boughtAt;
  final DateTime updatedAt;
  final List<String> tappedBy;
  /// Everyone who asked for it, the first one first.
  final List<String> askedBy;
  final Json _raw;
  final bool pending;

  /// Every shopper records their own tap, so the credited buyer is filtered out here.
  Iterable<String> get alsoTappedBy => status == ItemStatus.bought ? tappedBy.where((u) => u != boughtBy) : const [];
  String get nameLower => normalize(name);

  /// This item and [o] as one, or null when they are different things to buy. The server does the same for good in
  /// together() in functions/src/tidy.ts, and this shows it at once and while offline.
  Item? plus(Item o) {
    if (storeId != o.storeId || itemKey(name) != itemKey(o.name) || !sameKind(notes, category, o.notes, o.category)) return null;
    bool differ(String? a, String? b) => a != null && b != null && a != b;
    if (differ(linkUrl, o.linkUrl) || differ(photoUrl, o.photoUrl)) return null;
    final amount = _joined(_parts(qty, ' + '), _parts(o.qty, ' + '), ' + '), note = _joined(_parts(notes, ','), _parts(o.notes, ','), ', ');
    if ((amount?.length ?? 0) > 40 || (note?.length ?? 0) > 500) return null;
    return Item._(id, {
      ..._raw, 'qty': amount, 'notes': note, 'linkUrl': linkUrl ?? o.linkUrl, 'photoUrl': photoUrl ?? o.photoUrl,
      'askedBy': {...askedBy, ...o.askedBy}.where((u) => u != addedBy).toList(),
    }, pending || o.pending);
  }

  /// One entry for each thing to buy. What the server already has comes first, then the oldest.
  static List<Item> once(Iterable<Item> items) {
    final out = <Item>[];
    for (final i in items.toList()..sort((a, b) => a.pending == b.pending ? a.updatedAt.compareTo(b.updatedAt) : a.pending ? 1 : -1)) {
      final at = i.status == ItemStatus.toBuy ? out.indexWhere((o) => o.status == ItemStatus.toBuy && o.plus(i) != null) : -1;
      at < 0 ? out.add(i) : out[at] = out[at].plus(i)!;
    }
    return out;
  }

  String get details => [qty, notes].where((s) => s != null && s.isNotEmpty).join(' · ');
}

/// "H-E-B", "HEB" and "h e b" are one shop.
String storeKey(String name) => name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]', unicode: true), '');

class Store {
  Store.fromDoc(Doc d)
    : id = d.id,
      name = d.data()!['name'] as String? ?? '',
      category = d.data()!['category'] as String? ?? 'store',
      away = d.data()!['away'] == true,
      mergedInto = d.data()!['mergedInto'] as String?,
      distanceMeters = d.data()!['away'] == true ? null : (d.data()!['distanceMeters'] as num?)?.toInt(),
      placeId = d.data()!['source'] == 'places' ? d.data()!['placeId'] as String? : null,
      lat = (d.data()!['lat'] as num?)?.toDouble(),
      lng = (d.data()!['lng'] as num?)?.toDouble();

  final String id, name, category;
  final int? distanceMeters;
  final String? placeId;

  /// Left behind when the home moved. Its items still show, but nothing new is offered there.
  final bool away;

  /// The same shop under another entry, which has this one's items now.
  final String? mergedInto;
  final double? lat, lng;

  Uri get mapsUri => Uri.https('www.google.com', '/maps/search/', {
    'api': '1',
    'query': lat != null && placeId == null ? '$lat,$lng' : name,
    'query_place_id': ?placeId,
  });
}

/// A search result from getNearbyStores, not yet one of the home's stores.
class NearbyStore {
  NearbyStore.fromJson(Json d)
    : placeId = d['placeId'] as String,
      name = d['name'] as String,
      category = d['category'] as String? ?? 'store',
      source = d['source'] as String,
      distanceMeters = (d['distanceMeters'] as num).toInt(),
      lat = (d['lat'] as num).toDouble(),
      lng = (d['lng'] as num).toDouble();
  final String placeId, name, category, source;
  final int distanceMeters;
  final double lat, lng;
}

/// A store likely to sell something: one of the home's own, or one nearby that isn't on the list yet.
class LikelyStore {
  LikelyStore.fromJson(Json d)
    : id = d['id'] as String?,
      name = d['name'] as String,
      category = d['category'] as String? ?? 'store',
      distanceMeters = (d['distanceMeters'] as num?)?.toInt(),
      nearby = d['id'] == null ? NearbyStore.fromJson(d) : null;
  final String? id;
  final String name, category;
  final int? distanceMeters;
  final NearbyStore? nearby;
}

/// Something found by searchProducts, with the stores that usually sell it.
class Product {
  Product.fromJson(Json d)
    : name = d['name'] as String,
      details = d['details'] as String? ?? '',
      emoji = d['emoji'] as String? ?? '',
      category = Category.values.asNameMap()[d['category']] ?? Category.other,
      units = (d['units'] as List? ?? const []).cast<String>(),
      sizes = (d['sizes'] as List? ?? const []).cast<String>(),
      stores = [for (final s in d['stores'] as List) LikelyStore.fromJson((s as Map).cast<String, Object?>())];
  final String name, details, emoji;
  final Category category;
  final List<String> units, sizes;
  final List<LikelyStore> stores;
}

/// What planItems understood: an ingredient of [dish], or a thing on its own.
class PlannedItem {
  PlannedItem.fromJson(Json d)
    : name = d['name'] as String,
      qty = d['qty'] as String?,
      notes = d['notes'] as String?,
      dish = d['dish'] as String?,
      newStore = d['newStore'] as String?,
      category = Category.values.asNameMap()[d['category']] ?? Category.other,
      stores = [for (final s in d['stores'] as List) LikelyStore.fromJson((s as Map).cast<String, Object?>())];
  final String name;
  /// A shop the person named that isn't one of theirs and wasn't found nearby.
  final String? newStore;
  final String? qty, notes, dish;
  final Category category;
  final List<LikelyStore> stores;
}

class StockEntry implements Entry {
  StockEntry.fromDoc(Doc d)
    : id = d.id,
      raw = d.data()!,
      name = d.data()!['name'] as String? ?? '',
      category = Category.parse(d.data()!['category']),
      preferredStoreId = d.data()!['preferredStoreId'] as String? ?? anyStoreId,
      lastBoughtBy = d.data()!['lastBoughtBy'] as String? ?? '',
      lastBoughtAt = _time(d.data()!['lastBoughtAt']) ?? DateTime.now(),
      inStock = d.data()!['inStock'] as bool? ?? false;
  @override
  final String id, name;
  @override
  final Category category;
  final String preferredStoreId, lastBoughtBy;
  final DateTime lastBoughtAt;
  final bool inStock;

  @override
  String get storeId => preferredStoreId;
  @override
  String? get photoUrl => null;

  /// The stored fields, so Undo can put the row back exactly.
  final Json raw;
}

class Member {
  Member.fromDoc(Doc d)
    : uid = d.id,
      name = d.data()!['displayName'] as String? ?? 'Member',
      phoneMasked = d.data()!['phoneMasked'] as String? ?? '',
      isAdmin = d.data()!['role'] == 'ADMIN',
      lastActiveAt = _time(d.data()!['lastActiveAt']);
  final String uid, name, phoneMasked;
  final bool isAdmin;
  final DateTime? lastActiveAt;
}

class Invite {
  Invite.fromDoc(Doc d)
    : id = d.id,
      phoneMasked = d.data()!['phoneMasked'] as String? ?? '',
      isAdmin = d.data()!['role'] == 'ADMIN',
      code = d.data()!['backupCode'] as String? ?? '',
      expiresAt = _time(d.data()!['expiresAt']) ?? DateTime.now(),
      lastSentAt = _time(d.data()!['lastSentAt']) ?? DateTime.now();
  final String id, phoneMasked, code;
  final bool isAdmin;
  final DateTime expiresAt, lastSentAt;
}

class Activity {
  Activity.fromDoc(Doc d)
    : actorUid = d.data()!['actorUid'] as String? ?? '',
      actorName = d.data()!['actorName'] as String? ?? '',
      summary = d.data()!['summary'] as String? ?? '',
      type = d.data()!['type'] as String? ?? '',
      createdAt = _time(d.data()!['createdAt']) ?? DateTime.now();
  final String actorUid, actorName, summary, type;
  final DateTime createdAt;
}

class Household {
  Household.fromDoc(Doc d)
    : id = d.id,
      name = d.data()!['name'] as String? ?? '',
      country = Country.parse(d.data()!['country']),
      postalCode = d.data()!['postalCode'] as String? ?? '',
      code = d.data()!['backupCode'] as String? ?? '',
      area = d.data()!['area'] as String?,
      address = d.data()!['address'] as String?,
      photoUrl = d.data()!['photoUrl'] as String?;
  final String id, name, postalCode, code;
  final Country country;
  final String? address, photoUrl;

  /// The place the home's stores were last measured from, written by the server.
  final String? area;
  bool get moved => area != '${country.code}_$postalCode';
}

const _publicUrl = String.fromEnvironment('PUBLIC_URL');
/// In a browser CartCrew's own address is the one it was opened from.
final publicUrl = _publicUrl.isNotEmpty ? _publicUrl : kIsWeb ? Uri.base.origin : 'https://cartcrew.app';
final mcpServerUrl = '$publicUrl/mcp';

enum Assistant {
  gemini('Gemini'),
  siri('Siri'),
  chatgpt('ChatGPT'),
  claude('Claude'),
  other('Another assistant');

  const Assistant(this.label);
  final String label;
  static Assistant? parse(Object? name) => values.where((a) => a.name == name).firstOrNull;
}

/// An assistant that holds a live access token for this person's home.
class ConnectedApp {
  ConnectedApp.fromDoc(Doc d)
    : id = d.id,
      assistant = Assistant.parse(d.data()!['source']) ?? Assistant.other,
      name = d.data()!['clientName'] as String? ?? 'Assistant',
      canWrite = (d.data()!['scopes'] as List? ?? const []).contains('items:write'),
      lastUsedAt = _time(d.data()!['lastUsedAt']);
  final String id, name;
  final Assistant assistant;
  final bool canWrite;
  final DateTime? lastUsedAt;
}

class QuietHours {
  const QuietHours(this.start, this.end);
  final String start, end;
}

class Profile {
  Profile.fromDoc(Doc d)
    : displayName = d.data()?['displayName'] as String? ?? '',
      householdId = d.data()?['householdId'] as String?,
      homeIds = {...?(d.data()?['homeIds'] as List?)?.cast<String>(), ?(d.data()?['householdId'] as String?)},
      phone = d.data()?['phoneE164'] as String?,
      assistant = Assistant.parse(d.data()?['assistant']),
      quietHours = switch (d.data()?['quietHours']) {
        {'start': final String s, 'end': final String e} => QuietHours(s, e),
        _ => null,
      };
  final String displayName;
  /// The home that is open, one of [homeIds].
  final String? householdId, phone;
  final Set<String> homeIds;
  final Assistant? assistant;
  final QuietHours? quietHours;
}

const _keywords = {
  Category.pharmacy: 'paracetamol acetaminophen ibuprofen aspirin tylenol advil crocin dolo medicine tablet tablets capsule syrup ointment bandage '
      'bandages vitamin vitamins antacid inhaler thermometer sanitizer sunscreen plaster plasters prescription',
  Category.clothing: 'shirt shirts tshirt tie ties trousers jeans pants shorts socks sock dress skirt saree sari kurta jacket coat sweater hoodie '
      'shoes sandals belt hat cap gloves scarf underwear bra pyjamas pajamas',
  Category.hardware: 'screw screws nail nails hammer drill bulb bulbs battery batteries tape paint brush wire plug fuse hinge glue wrench '
      'screwdriver sandpaper hose extension ladder',
  Category.home: 'toilet tissue tissues towel towels detergent soap shampoo bleach sponge sponges mop broom bucket pan pot plate plates bowl '
      'bowls cup cups mug knife spoon spoons fork forks foil napkins trash bin candle candles pillow sheets toothpaste toothbrush utensils',
  Category.groceries: 'milk bread egg eggs rice dal atta flour sugar salt oil ghee butter cheese yogurt curd paneer chicken fish meat beef lamb '
      'tomato tomatoes onion onions potato potatoes garlic ginger banana bananas apple apples fruit vegetables spinach carrot carrots '
      'cereal pasta noodles tea coffee juice water snacks biscuits cookies chips spices masala turmeric cumin beans lentils yoghurt',
};

/// Guesses a category from whole words, in the order above, so "toilet paper" and "blue tie size M" land well.
Category guessCategory(String name) {
  final words = normalize(name.replaceAll(RegExp(r't[- ]shirt', caseSensitive: false), 'tshirt')).split(RegExp(r'[^a-z]+')).toSet();
  for (final MapEntry(:key, :value) in _keywords.entries) {
    if (value.split(' ').any(words.contains)) return key;
  }
  return Category.other;
}
