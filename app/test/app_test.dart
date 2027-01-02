import 'dart:convert';
import 'dart:io';

import 'package:cartcrew/app.dart';
import 'package:cartcrew/data/app_state.dart';
import 'package:cartcrew/data/demo.dart';
import 'package:cartcrew/data/lists.dart';
import 'package:cartcrew/data/models.dart';
import 'package:cartcrew/data/parse_items.dart';
import 'package:cartcrew/ui/item_card.dart';
import 'package:cartcrew/ui/phone_field.dart';
import 'package:cartcrew/ui/product_results.dart';
import 'package:cartcrew/ui/sign_in.dart';
import 'package:cartcrew/ui/store_badge.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show Blob;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

late FakeFirebaseFirestore db;
late DemoAuth auth;
late AppState app;

class _Phone extends DemoDevice {
  int asked = 0, tokens = 0;
  @override
  bool get remembersAnswers => true;
  @override
  Future<void> askForEverything() async => asked++;
  @override
  Future<String?> pushToken() async {
    tokens++;
    return null;
  }
}

Future<void> open(WidgetTester t, {bool sample = true, Size size = const Size(390, 844), double textScale = 1}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearAllTestValues);
  SharedPreferences.setMockInitialValues({});
  db = FakeFirebaseFirestore();
  auth = DemoAuth();
  await seedSample(db);
  app = AppState(auth: auth, api: DemoApi(db, auth), device: DemoDevice(), prefs: await SharedPreferences.getInstance(), firestore: () => db);
  await t.pumpWidget(CartCrewApp(state: app));
  if (sample) auth.become(sampleAccount);
  await welcomed(t);
  if (!sample) await tap(t, find.text('Get started'));
}

/// The welcome page closes by itself after four seconds.
Future<void> welcomed(WidgetTester t) async {
  await t.pumpAndSettle();
  await t.pump(const Duration(seconds: 4));
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) await t.scrollUntilVisible(f, 150, scrollable: find.byType(Scrollable).first);
  await t.ensureVisible(f.first);
  await t.pumpAndSettle();
  await t.tap(f.first);
  await t.pumpAndSettle();
}

/// Something on the card of one item.
Finder on(String item, String what) => find.descendant(of: find.ancestor(of: find.text(item), matching: find.byType(ItemCard)), matching: find.text(what));

Item named(String n) => app.items.firstWhere((i) => i.name == n);

void main() {
  // Real fonts, so overflow checks measure what people see.
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final (family, file) in [('Figtree', 'assets/fonts/Figtree.ttf'), ('Bricolage', 'assets/fonts/BricolageGrotesque.ttf')]) {
      await (FontLoader(family)..addFont(rootBundle.load(file))).load();
    }
  });

  test('categories, phone numbers, postal codes', () {
    expect(guessCategory('toilet paper'), Category.home);
    expect(guessCategory('blue tie size M'), Category.clothing);
    expect(guessCategory('T-shirt'), Category.clothing);
    expect(guessCategory('paracetamol'), Category.pharmacy);
    expect(guessCategory('Basmati rice'), Category.groceries);
    expect(guessCategory('gift'), Category.other);
    expect(toE164(Country.us, '(512) 555-0123'), '+15125550123');
    expect(toE164(Country.gb, '07400 123456'), '+447400123456');
    expect(toE164(Country.india, '98765 43210'), '+919876543210');
    expect(toE164(Country.us, '+91 98765 43210'), '+919876543210');
    expect(toE164(Country.us, '123'), isNull);
    expect(toE164(Country.us, 'abc'), isNull);
    expect(Country.gb.validPostal('sw1a 1aa'), isTrue);
    expect(Country.india.validPostal('060001'), isFalse);
    // The same id as stockId("milk") in functions/src/common.ts.
    expect(stockIdFor('  Milk '), stockIdFor('milk'));
    expect(stockIdFor('milk'), '8825e76530f87ff5c737b325');
  });

  test('five wrong codes lock the number', () async {
    SharedPreferences.setMockInitialValues({});
    final lock = OtpLock(await SharedPreferences.getInstance(), '+15125550123');
    expect([for (var i = 0; i < 5; i++) await lock.miss()], [4, 3, 2, 1, 0]);
    expect(lock.remaining!.inMinutes, inInclusiveRange(14, 15));
  });

  testWidgets('voice text becomes items', (t) async {
    await open(t);
    List<String> parse(String s) => [for (final i in parseItems(s, app.stores)) [i.name, i.qty, i.notes, if (i.storeId != null) app.storeName(i.storeId!), if (i.newStore != null) 'new ${i.newStore}'].nonNulls.join('|')];
    expect(parse('Add paneer at Desi Bazaar and eggs at HEB'), ['Paneer|Desi Bazaar', 'Eggs|H-E-B']);
    expect(parse('Add blue tie size M for Target'), ['Blue tie|size M|Target']);
    expect(parse('- 2 gallons of milk\n* **Bread**\n3. paracetamol for cvs'), ['Milk|2 gallons', 'Bread', 'Paracetamol|CVS Pharmacy']);
    expect(parse('Buy paneer at Costco'), ['Paneer|Costco']);
    expect(parse('2 packets of Maggi, 500 grams paneer, 1/2 kg onions, 3 tins tomatoes, a loaf of bread, two kilos of rice, 6 eggs, a can opener, 7 up, a dozen bananas'), [
      'Maggi|2 packets', 'Paneer|500 grams', 'Onions|1/2 kg', 'Tomatoes|3 tins', 'Bread|a loaf', 'Rice|two kilos', 'Eggs|6', 'A can opener', '7 up', 'Bananas|a dozen',
    ]);
    expect(parse('buy paneer at trader joe\'s'), ['Paneer|new Trader joe\'s']);
    expect(parse('milk at home'), ['Milk|at home']);
    expect(parse('candles for the party'), ['Candles|for the party']);
    expect(parse('add milk to cartcrew.'), ['Milk']);
    await tap(t, find.byTooltip('Add by voice'));
    await t.enterText(find.widgetWithText(TextField, 'Your list'), 'butter and jam at costco');
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    await tap(t, find.text('Add 2 items'));
    expect([named('Butter').storeId, named('Jam').storeId], ['any', 'costco']);
  });

  testWidgets('pick a different assistant and disconnect one', (t) async {
    await open(t);
    await tap(t, find.byTooltip('Account'));
    await tap(t, find.text('AI assistants'));
    expect(find.text('Connect Gemini'), findsOneWidget);
    await tap(t, find.text('ChatGPT'));
    expect(app.profile!.assistant, Assistant.chatgpt);
    expect(find.text('Connect ChatGPT'), findsOneWidget);
    expect(find.textContaining('only on Business'), findsOneWidget);
    await tap(t, find.text('Disconnect'));
    await tap(t, find.text('Disconnect').last);
    expect(app.connectedApps, isEmpty);
  });

  testWidgets('a dish becomes ingredients and a thing gets a likely store', (t) async {
    await open(t);
    await tap(t, find.byTooltip('Add by voice'));
    await t.enterText(find.widgetWithText(TextField, 'Your list'), 'butter chicken and a denim jacket');
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('To make Butter chicken'), findsOneWidget);
    // Tomatoes are already on the sample list, so 10 of the 11 stay ticked.
    await tap(t, find.text('Add 10 items'));
    expect([named('Garam masala').storeId, named('Garam masala').notes], ['desi', 'For Butter chicken']);
    expect(app.storeName(named('Denim jacket').storeId), 'Ross Dress for Less');
  });

  testWidgets('the phone is asked for everything once', (t) async {
    await open(t, sample: false);
    final phone = _Phone();
    app = AppState(auth: auth, api: DemoApi(db, auth), device: phone, prefs: await SharedPreferences.getInstance(), firestore: () => db);
    await t.pumpWidget(CartCrewApp(key: UniqueKey(), state: app));
    auth.become(sampleAccount);
    await welcomed(t);
    expect([find.text('Allow everything once').evaluate().length, phone.tokens], [1, 0]);
    await tap(t, find.text('Allow all'));
    expect([phone.asked, phone.tokens, app.askFirst], [1, 1, false]);
    expect(find.text('Add item'), findsOneWidget);
  });

  testWidgets('the full address is optional and can be added later', (t) async {
    await open(t);
    await tap(t, find.text('Family'));
    await tap(t, find.text('Add your address'));
    await t.enterText(find.widgetWithText(TextField, 'Full address (optional)'), '12 Oak St, Leander');
    await t.pumpAndSettle();
    await tap(t, find.text('Save'));
    expect(app.household!.address, '12 Oak St, Leander');
    expect(find.text('12 Oak St, Leander'), findsOneWidget);
  });

  testWidgets('dashboard shows only stores with something to buy, nearest first', (t) async {
    await open(t);
    expect(app.activeStores.map((s) => s.name), ['H-E-B', 'Costco', 'Target', 'Desi Bazaar']);
    expect(find.textContaining('H-E-B · 1.8 mi'), findsOneWidget);
    expect(find.textContaining('CVS'), findsNothing);
    expect(app.boughtToday.length, lessThanOrEqualTo(1));
  });

  testWidgets('bought updates home stock, and undo puts both back', (t) async {
    await open(t);
    await tap(t, find.textContaining('H-E-B ·'));
    await tap(t, on('Milk', 'Bought'));
    expect(named('Milk').status, ItemStatus.bought);
    expect(named('Milk').alsoTappedBy, isEmpty);
    expect(app.stockFor('milk')!.inStock, isTrue);
    await tap(t, find.text('Undo'));
    expect(named('Milk').status, ItemStatus.toBuy);
    expect(named('Milk').boughtBy, isNull);
    expect(app.stockFor('milk'), isNull);
  });

  testWidgets('the undo bar closes by itself', (t) async {
    await open(t);
    await tap(t, find.textContaining('H-E-B ·'));
    await tap(t, find.text('Not here'));
    await tap(t, find.text('Not available anywhere'));
    expect(find.text('Undo'), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('delete one with undo, then several at once', (t) async {
    await open(t);
    Future<int> left() async => (await db.collection('households/sample/items').get()).docs.length;
    final before = await left();
    await tap(t, find.textContaining('H-E-B ·'));
    await tap(t, on('Milk', 'Delete'));
    expect(app.items.any((i) => i.name == 'Milk'), isFalse);
    await tap(t, find.text('Undo'));
    await t.pump(const Duration(seconds: 7));
    expect(named('Milk').status, ItemStatus.toBuy);
    await tap(t, find.byType(PopupMenuButton<void>));
    await tap(t, find.text('Choose what to delete'));
    await tap(t, find.textContaining('Select all'));
    await tap(t, find.text('Delete 2 items'));
    await tap(t, find.text('Delete'));
    expect(await left(), before);
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(await left(), before - 2);
    expect(app.items.any((i) => i.name == 'Milk' || i.name == 'Tomatoes'), isFalse);
  });

  test('a store gets its own logo, and only its own', () {
    String? logo(String name) => logoFor(name)?.split('/').last;
    for (final (name, file) in [
      ('Costco Wholesale', 'costco'), ('H-E-B plus!', 'heb'), ('HEB', 'heb'), ('Trader Joe’s', 'traderjoes'), ('The Home Depot', 'homedepot'),
      ('Wal-Mart', 'walmart'), ('M&S Simply Food', 'marksandspencer'), ('B&Q', 'bq'),
    ]) {
      expect(logo(name), '$file.png');
      expect(File('assets/logos/$file.png').existsSync(), isTrue);
    }
    for (final name in ['Hebron Market', 'Next Door Deli', 'Aldine Foods', 'Max Medical', 'DMart', '']) {
      expect(logo(name), isNull, reason: name);
    }
  });

  testWidgets('a generic picture shows for an item, and an icon until then', (t) async {
    await open(t);
    await tap(t, find.textContaining('H-E-B ·'));
    expect(find.text('🥛'), findsOneWidget);
    final dot = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    await db.doc('pictures/${stockIdFor('Rye bread')}').set({'bytes': Blob(dot), 'version': 3});
    app.lists!.add(name: 'Rye bread', storeId: 'heb', category: Category.groceries);
    await t.pumpAndSettle();
    await tap(t, find.bySemanticsLabel('Picture of Rye bread'));
    expect(find.textContaining('made by AI'), findsOneWidget);
  });

  testWidgets('not here, then move to another store', (t) async {
    await open(t);
    await tap(t, find.textContaining('H-E-B ·'));
    await tap(t, on('Milk', 'Not here'));
    expect(find.text('H-E-B'), findsOneWidget); // only the title: the shop that lacks it isn't offered
    await tap(t, find.text('Target'));
    expect([named('Milk').status, named('Milk').storeId], [ItemStatus.toBuy, 'target']);
    await tap(t, find.text('Undo'));
    expect([named('Milk').status, named('Milk').storeId], [ItemStatus.toBuy, 'heb']);
    await tap(t, on('Milk', 'Not here'));
    await tap(t, find.text('Not available anywhere'));
    expect([named('Milk').status, named('Milk').storeId], [ItemStatus.notAvailable, anyStoreId]);
    expect(find.text('Milk'), findsNothing);
    await tap(t, find.text('Undo'));
    expect([named('Milk').status, named('Milk').storeId], [ItemStatus.toBuy, 'heb']);
  });

  testWidgets('a shop the home has is used again, not added twice', (t) async {
    await open(t);
    final before = app.stores.length;
    expect(app.lists!.addCustomStore('h e b', app.country, app.stores), 'heb');
    await t.pumpAndSettle();
    expect(app.stores.length, before);
  });

  testWidgets('quick add warns about stock, needs a store, and still adds', (t) async {
    await open(t);
    await tap(t, find.text('Add item'));
    await t.enterText(find.byType(TextField).first, 'eggs');
    await t.pumpAndSettle();
    expect(find.textContaining('Already In Stock at Home — Bought by Priya'), findsOneWidget);
    FilledButton button() => t.widget(find.widgetWithText(FilledButton, 'Add to list'));
    expect(button().onPressed, isNull);
    await tap(t, find.widgetWithText(ChoiceChip, 'Costco'));
    expect(button().onPressed, isNotNull);
    await tap(t, find.text('Add to list'));
    expect(app.withStatus(ItemStatus.toBuy).where((i) => i.nameLower == 'eggs' && i.storeId == 'costco'), hasLength(1));
    expect(find.text('Added eggs to Costco'), findsOneWidget);
    await tap(t, find.text('Undo'));
    expect(app.withStatus(ItemStatus.toBuy).where((i) => i.nameLower == 'eggs'), isEmpty);
  });

  test('what counts as the same thing', () {
    for (final same in [['Eggs', 'egg', 'the eggs'], ['Cookies', 'cookie'], ['Shoes', 'shoe'], ['Cheeses', 'cheese'], ['Berries', 'berry'], ['Boxes', 'box'], ['Crème fraîche', 'creme fraiche']]) {
      expect({for (final n in same) itemKey(n)}, hasLength(1), reason: '$same');
    }
    for (final (a, b) in [('can', 'cane'), ('tap', 'tape'), ('cap', 'cape')]) {
      expect(itemKey(a), isNot(itemKey(b)));
    }
    expect(itemKey('Milk 1 gallon'), isNot(itemKey('Milk 2 gallons')));
    const food = Category.groceries, wear = Category.clothing;
    expect([sameKind('2%, For kheer', food, '2%', food), sameKind('2%', food, null, food), sameKind('2%', food, 'organic', food)], [true, true, false]);
    expect([sameKind('For kids', wear, null, wear), sameKind('Size M', wear, 'size m', wear)], [false, true]);
  });

  testWidgets('a shop shows similar things next to each other, and remembers where', (t) async {
    await open(t);
    final shop = named('Milk').storeId;
    for (final n in ['Toor dal', 'Eggs', 'Carrots', 'Basmati rice']) {
      app.addItem(name: n, storeId: shop, category: Category.groceries);
    }
    await t.pumpAndSettle();
    expect([for (final i in app.byAisle(app.withStatus(ItemStatus.toBuy).where((i) => i.storeId == shop))) i.name], ['Carrots', 'Tomatoes', 'Basmati rice', 'Toor dal', 'Eggs', 'Milk']);
    expect(jsonDecode(app.prefs.getString('aisles')!), containsPair(stockIdFor('Eggs'), 'dairy 🥛'));
    await tap(t, find.textContaining('H-E-B ·'));
    await t.scrollUntilVisible(find.textContaining('Rice, dal, lentils & seeds · 2'), 120, scrollable: find.byType(Scrollable).last);
  });

  testWidgets('the same item from two people shows once, and again after it is bought', (t) async {
    await open(t);
    final milk = named('Milk'), items = db.collection('households').doc(app.household!.id).collection('items');
    final ben = app.members.firstWhere((m) => m.uid != milk.addedBy).uid;
    final raw = (await items.doc(milk.id).get()).data()!;
    List<Item> milks() => app.withStatus(ItemStatus.toBuy).where((i) => i.name == 'Milk').toList();
    await items.doc('twin').set({...raw, 'addedBy': ben, 'qty': '3 pints'});
    await items.doc('brand').set({...raw, 'addedBy': ben, 'notes': 'Horizon organic'});
    await t.pumpAndSettle();
    expect(milks(), hasLength(2));
    final one = milks().firstWhere((i) => i.notes != 'Horizon organic');
    expect(one.askedBy.toSet(), {milk.addedBy, ben});
    expect(one.qty, contains('3 pints'));
    await items.doc('brand').delete();
    await items.doc('twin').delete();
    await items.doc(milk.id).update({'status': 'BOUGHT', 'boughtBy': ben, 'boughtAt': raw['updatedAt']});
    await t.pumpAndSettle();
    expect(app.addItem(name: 'Milk', storeId: 'heb', category: Category.groceries), isNotNull);
    await t.pumpAndSettle();
    expect(milks(), hasLength(1));
  });

  testWidgets('an item on another shop\'s list is asked about first', (t) async {
    await open(t);
    int milks() => app.withStatus(ItemStatus.toBuy).where((i) => i.nameLower == 'milk').length;
    Future<void> add() async {
      await tap(t, find.text('Add item'));
      await t.enterText(find.byType(TextField).first, 'milk');
      await t.pumpAndSettle();
      await tap(t, find.widgetWithText(ChoiceChip, 'Costco'));
      await tap(t, find.text('Add to list'));
      expect(find.text('Already on another list'), findsOneWidget);
    }
    await add();
    await tap(t, find.text('Keep at H-E-B'));
    expect([milks(), named('Milk').askedBy.contains(app.uid)], [1, true]);
    await add();
    await tap(t, find.text('Buy it at both'));
    expect(milks(), 2);
  });

  testWidgets('words that are not shopping are questioned, not added', (t) async {
    await open(t);
    final before = app.items.length;
    await tap(t, find.byTooltip('Add by voice'));
    await t.enterText(find.widgetWithText(TextField, 'Your list'), 'Sorry about today add');
    await t.pumpAndSettle();
    expect(find.text('Add to list'), findsNothing);
    await tap(t, find.text('Check my list'));
    expect(find.textContaining("doesn't sound like something to buy"), findsOneWidget);
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Add to list')).onPressed, isNull);
    await t.tapAt(const Offset(10, 10));
    await t.pumpAndSettle();
    await tap(t, find.text('Add item'));
    await t.enterText(find.byType(TextField).first, 'Butter chicken');
    await t.pumpAndSettle();
    await tap(t, find.widgetWithText(ChoiceChip, 'Any store'));
    await tap(t, find.text('Add to list'));
    expect(find.text('Butter chicken is a dish. Do you want its ingredients?'), findsOneWidget);
    expect(app.items.length, before);
    await tap(t, find.text('Add "Butter chicken" as it is'));
    expect(named('Butter chicken').storeId, 'any');
  });

  testWidgets('after moving to India only local stores are offered, and back again', (t) async {
    await open(t);
    Future<void> move(Country c, String postal) async {
      await app.saveHome(name: 'Home', country: c, postalCode: postal);
      await t.pumpAndSettle();
      await tap(t, find.text('Add item'));
    }

    await move(Country.india, '560001');
    expect([app.activeStores.isNotEmpty, app.localStores.length, find.widgetWithText(ChoiceChip, 'Costco').evaluate().length], [true, 1, 0]);
    await tap(t, find.text('More stores'));
    await tap(t, find.text('Find stores near 560001'));
    expect(find.text('DMart'), findsOneWidget);
    await tap(t, find.text('DMart'));
    expect(find.widgetWithText(ChoiceChip, 'DMart'), findsOneWidget);
    Navigator.of(t.element(find.text('Which store?'))).pop();
    await t.pumpAndSettle();
    await move(Country.us, '78641');
    expect([find.widgetWithText(ChoiceChip, 'DMart').evaluate().length, app.localStores.any((s) => s.name == 'Costco')], [0, true]);
  });

  testWidgets('a second home has its own list, and switching brings the first back', (t) async {
    await open(t);
    final first = app.household!.name, before = app.activeStores.length;
    await tap(t, find.text(first));
    await tap(t, find.text('Add another home'));
    await tap(t, find.text('Create a new home'));
    await t.enterText(find.widgetWithText(TextField, 'Home name'), 'Pune Home');
    await t.enterText(find.widgetWithText(TextField, 'ZIP code'), '10001');
    await t.pumpAndSettle();
    await tap(t, find.text('Create home'));
    expect([app.household!.name, app.activeStores.length, app.homes.length], ['Pune Home', 0, 2]);
    await tap(t, find.text('Pune Home'));
    await tap(t, find.text(first));
    expect([app.household!.name, app.activeStores.length], [first, before]);
    await app.api.manageMember(app.household!.id, app.uid, 'remove');
    await t.pumpAndSettle();
    expect(app.household!.name, 'Pune Home');
  });

  testWidgets('a store named in the item is understood', (t) async {
    await open(t);
    await tap(t, find.text('Add item'));
    await t.enterText(find.byType(TextField).first, 'Buy ghee at Costco');
    await t.pumpAndSettle();
    await tap(t, find.text('Add to list'));
    expect([named('Ghee').storeId, find.text('Added Ghee to Costco').evaluate().length], ['costco', 1]);
    await tap(t, find.text('Add item'));
    await t.enterText(find.byType(TextField).first, '2 kg atta at Sri Kirana');
    await t.pumpAndSettle();
    expect(find.text('Sri Kirana (new)'), findsOneWidget);
    await tap(t, find.text('Add to list'));
    expect([app.storeName(named('Atta').storeId), named('Atta').qty], ['Sri Kirana', '2 kg']);
  });

  testWidgets('a custom store can be added while adding an item', (t) async {
    await open(t);
    await tap(t, find.text('Add item'));
    await t.enterText(find.byType(TextField).first, 'Jaggery');
    await tap(t, find.text('More stores'));
    await t.enterText(find.widgetWithText(TextField, 'Find a store or type a new name'), 'Sri Kirana');
    await t.pumpAndSettle();
    await tap(t, find.text('Add "Sri Kirana"'));
    await tap(t, find.text('Add to list'));
    expect(app.storeName(named('Jaggery').storeId), 'Sri Kirana');
  });

  testWidgets('running low moves stock back to the list', (t) async {
    await open(t);
    await tap(t, find.text('Home Stock'));
    await tap(t, find.text('Running low'));
    expect(app.stockFor('eggs')!.inStock, isFalse);
    expect(app.withStatus(ItemStatus.toBuy).where((i) => i.nameLower == 'eggs'), hasLength(1));
  });

  testWidgets('search finds every kind of item and offers quick add', (t) async {
    await open(t);
    await tap(t, find.byTooltip('Search'));
    Future<void> type(String q) async {
      await t.enterText(find.byType(TextField), q);
      await t.pump(const Duration(milliseconds: 250));
      await t.pumpAndSettle();
    }

    await type('LADLE');
    expect(find.text('Steel ladle'), findsOneWidget);
    expect(find.text('Jump to store'), findsOneWidget);
    await type('parac');
    expect(find.text('Restock'), findsOneWidget);
    await type('saffron');
    expect(find.text("Quick-Add 'saffron'"), findsOneWidget);
  });

  testWidgets('a product shows at every shop that sells it, and is added in its own amounts', (t) async {
    await open(t);
    await tap(t, find.text('Search a product in every shop'));
    Future<void> type(String q) async {
      await t.enterText(find.byType(TextField), q);
      await t.pump(const Duration(milliseconds: 250));
      await t.pump(const Duration(milliseconds: 700));
      await t.pumpAndSettle();
    }

    await type('banana');
    for (final s in ['H-E-B', 'Costco', 'Target', 'Desi Bazaar', 'Walmart']) {
      expect(find.textContaining('$s · '), findsOneWidget);
    }
    expect(find.text('🍌'), findsNWidgets(5)); // until there is a picture
    await tap(t, find.textContaining('Costco · '));
    await tap(t, find.text('lb'));
    await tap(t, find.byTooltip('More'));
    await tap(t, find.text('Add 2 lb to Costco'));
    expect([named('Bananas').storeId, named('Bananas').qty], ['costco', '2 lb']);
    await tap(t, find.textContaining('Walmart · '));
    await tap(t, find.text('Add 1 piece to Walmart'));
    expect(find.text('Already on another list'), findsOneWidget);
    await tap(t, find.text('Buy it at both'));
    expect(app.listed('Bananas').map((i) => app.storeName(i.storeId)).toSet(), {'Costco', 'Walmart'});
    await type('denim jacket');
    expect(find.textContaining('Ross Dress for Less · '), findsOneWidget);
    expect(find.textContaining('CVS'), findsNothing);
    await type('medicine');
    expect(find.textContaining('CVS Pharmacy · '), findsOneWidget);
    expect(find.textContaining('Ross'), findsNothing);
    await type('zzz');
    expect(find.textContaining("We don't know a shop"), findsOneWidget);
  });

  test('amounts read naturally', () {
    expect([amountText(200, 'g'), amountText(1, 'tube'), amountText(10, 'piece'), amountText(3, 'loaf'), amountText(2, 'box'), amountText(1.5, 'kg')], ['200 g', '1 tube', '10 pieces', '3 loaves', '2 boxes', '1.5 kg']);
  });

  testWidgets('edit sends only changed fields', (t) async {
    await open(t);
    final ref = db.doc('households/sample/items/${named('Milk').id}');
    final lists = Lists(db, 'sample', 'rohan', (_) {}), stale = named('Milk');
    await ref.update({'status': 'NOT_AVAILABLE'});
    lists.edit(stale, {'notes': 'oat'});
    final d = (await ref.get()).data()!;
    expect([d['status'], d['notes'], d['qty']], ['NOT_AVAILABLE', 'oat', '2 gallons']);
  });

  testWidgets('a second shopper shows as "also tapped by"', (t) async {
    await open(t);
    await db.doc('households/sample/items/${named('Milk').id}').update({'status': 'BOUGHT', 'boughtBy': 'priya', 'alsoTappedBy': ['priya', 'dev']});
    await t.pumpAndSettle();
    await tap(t, find.textContaining('H-E-B ·'));
    await tap(t, find.textContaining('All '));
    expect(find.textContaining('Bought by Priya (also tapped by Dev)'), findsOneWidget);
  });

  testWidgets('every start shows the welcome page, and only newcomers get a button', (t) async {
    await open(t);
    for (final signedIn in [true, false]) {
      if (!signedIn) auth.become(null);
      await t.pumpWidget(CartCrewApp(key: UniqueKey(), state: app));
      await t.pump(const Duration(milliseconds: 3500));
      expect([find.text('CartCrew').evaluate().length, find.text('Add item').evaluate().length, find.text('Get started').hitTestable().evaluate().length], [1, 0, signedIn ? 0 : 1]);
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect([find.text('Add item').evaluate().length, find.text('Get started').hitTestable().evaluate().length], signedIn ? [1, 0] : [0, 1]);
    }
    await tap(t, find.text('Get started'));
    expect(find.text('Text me a code'), findsOneWidget);
  });

  for (final (size, scale) in [(const Size(320, 568), 1.0), (const Size(390, 844), 2.0), (const Size(700, 340), 1.3), (const Size(1280, 800), 1.0)]) {
    testWidgets('the welcome page fits at $size, text x$scale', (t) async {
      final handle = t.ensureSemantics();
      await open(t, size: size, textScale: scale);
      auth.become(null);
      await t.pumpWidget(CartCrewApp(key: UniqueKey(), state: app));
      await welcomed(t);
      expect(find.text('Get started').hitTestable(), findsOneWidget);
      await expectLater(t, meetsGuideline(textContrastGuideline));
      await expectLater(t, meetsGuideline(androidTapTargetGuideline));
      handle.dispose();
    });
  }

  testWidgets('sign in by phone, name, create a home', (t) async {
    await open(t, sample: false);
    await t.enterText(find.widgetWithText(TextField, 'Phone number'), '5125550177');
    await t.pumpAndSettle();
    await tap(t, find.text('Text me a code'));
    final code = find.widgetWithText(TextField, '6-digit code');
    await t.enterText(code, '000000');
    await t.pump();
    await t.pump();
    expect(find.text("Code doesn't match — 4 attempts left"), findsOneWidget);
    await t.enterText(code, '123456');
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Your name'), 'Asha');
    await t.pumpAndSettle();
    await tap(t, find.text('Continue'));
    await tap(t, find.text('Create a new home'));
    await t.enterText(find.widgetWithText(TextField, 'Home name'), 'Asha House');
    await t.enterText(find.widgetWithText(TextField, 'ZIP code'), '1');
    await t.pumpAndSettle();
    await tap(t, find.text('Create home'));
    expect(find.textContaining("doesn't look right"), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'ZIP code'), '78641');
    await tap(t, find.text('Create home'));
    expect(find.text('All stocked up — tap + to add an item'), findsOneWidget);
    expect(app.household!.name, 'Asha House');
    await app.signOut();
    await t.pumpAndSettle();
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  testWidgets('failures show as a toast and offline shows the strip', (t) async {
    await open(t);
    app.say('Someone already updated Milk.');
    await t.pumpAndSettle();
    expect(find.text('Someone already updated Milk.'), findsOneWidget);
    (app.device as DemoDevice).connection.add(false);
    await t.pumpAndSettle();
    expect(find.text('Offline — changes sync automatically'), findsOneWidget);
  });

  for (final (size, scale) in [(const Size(320, 640), 1.0), (const Size(390, 844), 2.0)]) {
    testWidgets('no overflow and big enough targets at $size, text x$scale', (t) async {
      final handle = t.ensureSemantics();
      await open(t, size: size, textScale: scale);
      await expectLater(t, meetsGuideline(androidTapTargetGuideline));
      await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
      await tap(t, find.text('Home Stock'));
      await tap(t, find.text('Family'));
      await tap(t, find.text('Invite by phone'));
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      await tap(t, find.text('Stores'));
      await t.scrollUntilVisible(find.textContaining('H-E-B ·'), 200, scrollable: find.byType(Scrollable).first);
      await tap(t, find.textContaining('H-E-B ·'));
      await expectLater(t, meetsGuideline(androidTapTargetGuideline));
      await tap(t, find.text('Edit'));
      handle.dispose();
    });
  }
}

