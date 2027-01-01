import 'dart:async';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/lists.dart' show Undo;
import '../data/models.dart';
import '../data/parse_items.dart';
import '../data/services.dart';
import 'onboarding.dart' show currentPosition;
import 'voice.dart';
import 'store_badge.dart';
import 'widgets.dart';

/// Adds an item, or edits [item].
Future<void> openItemSheet(BuildContext context, {Item? item, String? name, String? storeId}) => showModalBottomSheet<void>(
  context: context, isScrollControlled: true, useSafeArea: true,
  builder: (_) => _ItemSheet(item: item, name: name, storeId: storeId),
);

class _ItemSheet extends StatefulWidget {
  const _ItemSheet({this.item, this.name, this.storeId});
  final Item? item;
  final String? name, storeId;
  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> {
  late final _item = widget.item;
  late final _name = TextEditingController(text: _item?.name ?? widget.name);
  late final _qty = TextEditingController(text: _item?.qty);
  late final _notes = TextEditingController(text: _item?.notes);
  late final _link = TextEditingController(text: _item?.linkUrl);
  // A home without stores has only one choice, so it's already made.
  late final _onlyAny = AppState.read(context).localStores.every((s) => s.id == anyStoreId);
  late String? _storeId = _item?.storeId ?? widget.storeId;

  /// "Buy paneer at Costco" typed as one line: the item, the amount and the shop, when it is one clear item.
  ParsedItem? get _said {
    if (_item != null) return null;
    final all = parseItems(_name.text, AppState.read(context).localStores);
    return all.length == 1 && (all.single.storeId != null || all.single.newStore != null) ? all.single : null;
  }

  String? get _chosen => _storeId ?? _said?.storeId ?? (_onlyAny && _said?.newStore == null ? anyStoreId : null);
  late Category? _category = _item?.category;
  late String? _photoUrl = _item?.photoUrl;
  String? _dismissedWarning;
  bool _checking = false;
  ({String message, bool list})? _doubt;

  @override
  void dispose() {
    for (final c in [_name, _qty, _notes, _link]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _clean(TextEditingController c) => tidy(c.text).isEmpty ? null : tidy(c.text);
  String? get _url {
    final v = _clean(_link);
    return v == null || v.contains('://') ? v : 'https://$v';
  }

  bool get _linkOk => _url == null || RegExp(r'^https?://\S+\.\S+$').hasMatch(_url!);
  bool get _ready => tidy(_name.text).length >= 2 && (_chosen != null || _said?.newStore != null) && _linkOk;

  void _save() {
    final app = AppState.read(context), lists = app.lists!, item = _item;
    final name = tidy(_name.text);
    if (item == null) return unawaited(_add());
    lists.edit(item, {
      if (name != item.name) ...{'name': name, 'nameLower': normalize(name)},
      if (_storeId != item.storeId) 'storeId': _storeId,
      if (_category != item.category) 'category': _category!.name,
      if (_clean(_qty) != item.qty) 'qty': _clean(_qty),
      if (_clean(_notes) != item.notes) 'notes': _clean(_notes),
      if (_url != item.linkUrl) 'linkUrl': _url,
      if (_photoUrl != item.photoUrl) 'photoUrl': _photoUrl,
    });
    Navigator.pop(context);
  }

  /// Anything the home hasn't bought before, or that isn't a plain known word, is checked first.
  Future<void> _add() async {
    final app = AppState.read(context), lists = app.lists!, text = tidy(_name.text), said = _said, guess = said?.name ?? text;
    final known = app.stockFor(guess) != null || app.items.any((i) => i.nameLower == normalize(guess)) || (!guess.contains(' ') && guessCategory(guess) != Category.other);
    PlannedItem? checked;
    if (app.online && !known && _doubt == null) {
      setState(() => _checking = true);
      Plan? plan;
      try {
        plan = await app.api.planItems(text).timeout(const Duration(seconds: 20));
      } catch (_) {
        // Checking is a help, never a reason to lose what someone typed.
      }
      if (!mounted) return;
      setState(() => _checking = false);
      if (tidy(_name.text) != text) return;
      if (plan != null) {
        final dish = plan.items.map((i) => i.dish).nonNulls.firstOrNull;
        if (plan.question != null || plan.items.length != 1 || dish != null) {
          return setState(() => _doubt = (
            message: plan!.question ?? (dish == null ? 'This sounds like ${plan.items.length} things, not one.' : '$dish is a dish. Do you want its ingredients?'),
            list: plan.items.isNotEmpty,
          ));
        }
        checked = plan.items.single;
      }
    }
    final name = checked?.name ?? guess, near = checked?.stores.firstOrNull, newStore = checked?.newStore ?? said?.newStore;
    final keep = await askWhereListed(context, {name: _storeId ?? said?.storeId ?? (newStore != null ? null : _named(text, near) ? near!.id : anyStoreId)});
    if (keep == null || !mounted) return;
    final storeId = keep[name] ?? _storeId ?? said?.storeId ?? (newStore != null ? lists.addCustomStore(newStore, app.country, app.stores) : _named(text, near) ? near!.id ?? lists.addNearbyStore(near.nearby!, app.stores) : anyStoreId);
    final storeName = app.stores.where((s) => s.id == storeId).firstOrNull?.name ?? newStore ?? near?.name ?? 'your list';
    final undo = app.addItem(
      name: name, storeId: storeId, category: _category ?? checked?.category ?? guessCategory(name),
      qty: _clean(_qty) ?? checked?.qty ?? said?.qty, notes: _clean(_notes) ?? checked?.notes ?? said?.notes, photoUrl: _photoUrl, linkUrl: _url,
    );
    showAdded(context, 'Added $name to $storeName', name, storeId, undo);
    Navigator.pop(context);
  }

  /// A likely store is only a guess here, so it is used by itself only when the person said its name.
  bool _named(String text, LikelyStore? s) => s != null && normalize(text).contains(normalize(s.name));

  void _openList() {
    final nav = Navigator.of(context);
    nav.pop();
    openVoiceSheet(nav.context, text: _name.text);
  }

  Future<void> _photo() async {
    final api = AppState.read(context).api;
    final file = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1200, imageQuality: 75);
    if (file == null) return;
    final url = await api.uploadPhoto(await file.readAsBytes());
    if (mounted) setState(() => _photoUrl = url);
  }

  Future<void> _more() async {
    final id = await pickStore(context);
    if (id != null && mounted) setState(() => _storeId = id);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    final said = _said, chosen = _chosen;
    final key = normalize(said?.name ?? _name.text);
    final stock = _item == null && key.length >= 2 ? app.atHome(key) : null;
    final open = _item == null && key.length >= 2 ? app.listed(key) : const <Item>[];
    final listed = open.where((i) => i.storeId == chosen).firstOrNull ?? open.firstOrNull;
    final warning = key == _dismissedWarning ? null
        : listed != null ? 'Already on the list for ${app.storeName(listed.storeId)}, added by ${app.namesOf(listed.askedBy)}'
        : stock != null ? 'Already In Stock at Home — Bought by ${app.nameOf(stock.lastBoughtBy)} on ${shortDate(stock.lastBoughtAt)}'
        : null;
    // The chosen store always shows, even when it isn't one of the nearest.
    final near = AppState.byDistance(app.stores.where((s) => s.id != anyStoreId && (!s.away || s.id == chosen)));
    final chips = [...near.take(3), ...near.skip(3).where((s) => s.id == chosen)];

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
        Text(_item == null ? 'Add an item' : 'Edit item', style: theme.textTheme.titleLarge),
        TextField(
          controller: _name, autofocus: _item == null, maxLength: 120, textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'What do you need?', hintText: 'toilet paper, paneer at Costco…', counterText: ''),
          onChanged: (_) => setState(() => _doubt = null),
        ),
        if (warning != null)
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
              decoration: BoxDecoration(color: const Color(0xFFFFE9B8), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                const Icon(Icons.info_outline, size: 20, color: Color(0xFF3D2A00)),
                const SizedBox(width: 10),
                Expanded(child: Text('$warning. ${listed == null ? 'You can still add more.' : listed.storeId == chosen ? 'It stays there once, with your name added.' : 'You can still add it.'}', style: const TextStyle(color: Color(0xFF3D2A00)))),
                IconButton(tooltip: 'Dismiss', onPressed: () => setState(() => _dismissedWarning = key), icon: const Icon(Icons.close, size: 20, color: Color(0xFF3D2A00))),
              ]),
            ),
          ),
        if (_item == null && app.online && key.length >= 3)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined, size: 18), label: const Text('Find ingredients and stores'),
              onPressed: _openList,
            ),
          ),
        Text('Which store?', style: theme.textTheme.labelLarge),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(spacing: 8, children: [
            if (chosen == null && said?.newStore != null) ChoiceChip(label: Text('${said!.newStore} (new)'), selected: true, onSelected: (_) {}),
            for (final s in chips) ChoiceChip(label: Text(s.name), selected: chosen == s.id, onSelected: (_) => setState(() => _storeId = s.id)),
            ChoiceChip(label: const Text('Any store'), selected: chosen == anyStoreId, onSelected: (_) => setState(() => _storeId = anyStoreId)),
            ActionChip(avatar: const Icon(Icons.add, size: 18), label: const Text('More stores'), onPressed: _more),
          ]),
        ),
        ExpansionTile(
          title: const Text('Details (optional)'), tilePadding: EdgeInsets.zero, shape: const Border(), initiallyExpanded: _item != null,
          childrenPadding: const EdgeInsets.symmetric(vertical: 8), expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
              TextField(controller: _qty, maxLength: 40, decoration: const InputDecoration(labelText: 'Quantity', hintText: '2 gallons', counterText: '')),
              TextField(controller: _notes, maxLength: 500, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Size, colour, brand, notes', counterText: '')),
              TextField(controller: _link, maxLength: 1900, keyboardType: TextInputType.url, decoration: InputDecoration(labelText: 'Link', counterText: '', errorText: _linkOk ? null : "That link doesn't look right"), onChanged: (_) => setState(() {})),
              DropdownButtonFormField<Category>(
                key: ValueKey(_category ?? guessCategory(_name.text)), initialValue: _category ?? guessCategory(_name.text),
                decoration: const InputDecoration(labelText: 'Category'),
                items: [for (final c in Category.values) DropdownMenuItem(value: c, child: Text(c.label))],
                onChanged: (c) => setState(() => _category = c),
              ),
              ActionButton(label: _photoUrl == null ? 'Take a photo' : 'Retake photo', icon: Icons.photo_camera_outlined, outlined: true, onPressed: app.online ? _photo : null),
            ]),
          ],
        ),
        if (_doubt case final doubt?) ...[
          Semantics(liveRegion: true, child: Text(doubt.message, style: theme.textTheme.titleMedium)),
          if (doubt.list) FilledButton(onPressed: _openList, child: const Text('Show me the list')),
          OutlinedButton(onPressed: _ready ? _save : null, child: Text('Add "${tidy(_name.text)}" as it is')),
        ] else
          FilledButton(onPressed: _ready && !_checking ? _save : null, child: Text(_checking ? 'Checking…' : _item == null ? 'Add to list' : 'Save')),
      ]),
    );
  }
}

/// Says what became of an addition. Without an [undo], the thing was on that list already.
void showAdded(BuildContext context, String message, String name, String storeId, Undo? undo) => undo != null
    ? showUndo(context, message, undo)
    : showMessage(context, '$name was already on the list for ${AppState.read(context).storeName(storeId)}, so it stays there once with your name on it');

/// Asks before something goes on a second shop's list. [wanted] has the shop for each name, or null for a shop that is new.
/// Returns the shops for the things that stay where they are, or null when the person changed their mind.
Future<Map<String, String>?> askWhereListed(BuildContext context, Map<String, String?> wanted) async {
  final app = AppState.read(context);
  final there = <String, Item>{};
  wanted.forEach((name, storeId) {
    final open = app.listed(name);
    if (open.isNotEmpty && !open.any((i) => i.storeId == storeId)) there[name] = open.first;
  });
  if (there.isEmpty) return const {};
  final one = there.length == 1, shops = {for (final i in there.values) app.storeName(i.storeId)};
  return showDialog<Map<String, String>>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(one ? 'Already on another list' : 'Some are already on another list'),
      content: SingleChildScrollView(
        child: Text([for (final e in there.entries) '${e.key} is on the list for ${app.storeName(e.value.storeId)}, added by ${app.namesOf(e.value.askedBy)}.'].join('\n')),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, const <String, String>{}), child: Text(one ? 'Buy it at both' : 'Buy them at both')),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, {for (final e in there.entries) e.key: e.value.storeId}),
          child: Text(shops.length == 1 ? 'Keep at ${shops.single}' : 'Keep them there'),
        ),
      ],
    ),
  );
}

/// Returns the id of a store in the home, adding a nearby or custom one when needed.
Future<String?> pickStore(BuildContext context, {String? exclude}) => showModalBottomSheet<String>(
  context: context, isScrollControlled: true, useSafeArea: true,
  builder: (_) => FractionallySizedBox(heightFactor: .85, child: _StorePicker(exclude: exclude)),
);

class _StorePicker extends StatefulWidget {
  const _StorePicker({this.exclude});
  final String? exclude;
  @override
  State<_StorePicker> createState() => _StorePickerState();
}

class _StorePickerState extends State<_StorePicker> {
  final _query = TextEditingController();
  List<NearbyStore>? _nearby;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _find({bool gps = false}) async {
    final app = AppState.read(context), home = app.household!;
    final here = gps ? await currentPosition() : null;
    if (gps && here == null) throw const AppError('Location is off. Search by postal code instead.');
    final found = await app.api.nearbyStores(country: home.country, postalCode: here == null ? home.postalCode : null, lat: here?.latitude, lng: here?.longitude);
    if (mounted) setState(() => _nearby = found);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final q = normalize(_query.text);
    bool match(String name) => normalize(name).contains(q);
    final mine = AppState.byDistance(app.localStores.where((s) => s.id != widget.exclude && match(s.name)));
    final known = app.localStores.map((s) => s.placeId ?? s.id).toSet();
    final nearby = _nearby?.where((s) => !known.contains(s.placeId) && match(s.name)).toList();
    final exact = app.localStores.any((s) => storeKey(s.name) == storeKey(q));
    return ListView(padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom), children: [
      Text('Choose a store', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      TextField(controller: _query, maxLength: 80, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Find a store or type a new name', counterText: '', prefixIcon: Icon(Icons.search)), onChanged: (_) => setState(() {})),
      if (q.isNotEmpty && !exact)
        ListTile(
          contentPadding: EdgeInsets.zero, leading: const CircleAvatar(child: Icon(Icons.add)), title: Text('Add "${tidy(_query.text)}"'), subtitle: const Text('Your own store'),
          onTap: () => Navigator.pop(context, app.lists!.addCustomStore(_query.text, app.country, app.stores)),
        ),
      for (final s in mine)
        ListTile(
          contentPadding: EdgeInsets.zero, leading: StoreBadge(s, size: 40), title: Text(s.name),
          subtitle: s.distanceMeters == null ? null : Text(app.country.distance(s.distanceMeters!)),
          onTap: () => Navigator.pop(context, s.id),
        ),
      const SizedBox(height: 12),
      if (nearby == null) ...[
        ActionButton(label: 'Find stores near ${app.household?.postalCode ?? 'home'}', icon: Icons.location_on_outlined, onPressed: app.online ? _find : null),
        const SizedBox(height: 8),
        ActionButton(label: 'Use my location', icon: Icons.my_location, outlined: true, onPressed: app.online ? () => _find(gps: true) : null),
      ] else ...[
        Text('Nearby', style: Theme.of(context).textTheme.labelLarge),
        if (nearby.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('No more stores found here. Type a name to add your own.')),
        for (final s in nearby)
          ListTile(
            contentPadding: EdgeInsets.zero, leading: StoreBadge.named(s.name, s.category),
            title: Text(s.name), subtitle: Text(app.country.distance(s.distanceMeters)),
            onTap: () => Navigator.pop(context, app.lists!.addNearbyStore(s, app.stores)),
          ),
        if (nearby.any((s) => s.source == 'places')) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Google Maps')),
        if (nearby.any((s) => s.source == 'osm')) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Store data © OpenStreetMap contributors')),
      ],
    ]);
  }
}
