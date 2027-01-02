import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import 'delete.dart';
import 'item_picture.dart';
import 'product_results.dart';
import 'quick_add.dart';
import 'stores_tab.dart';
import 'widgets.dart';

class StockTab extends StatelessWidget {
  const StockTab({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final stock = app.stock.where((s) => s.inStock).toList();
    return ListView(padding: const EdgeInsets.only(bottom: 96), children: [
      const ConnectionNotice(),
      if (app.loading) const Skeleton(rows: 5)
      else if (stock.isEmpty) const EmptyState(icon: Icons.kitchen_outlined, title: 'Items checked off as Bought appear here automatically')
      else ...[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: () => openDeleteScreen(context, (a) => a.stock.where((s) => s.inStock).toList()), icon: const Icon(Icons.delete_sweep_outlined), label: const Text('Choose what to delete'))),
        ),
        for (final c in Category.values)
          if (stock.where((s) => s.category == c).toList() case final rows when rows.isNotEmpty)
            ExpansionTile(
              key: PageStorageKey(c), initiallyExpanded: true, shape: const Border(),
              title: Text('${c.label} (${rows.length})', style: Theme.of(context).textTheme.titleMedium),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              children: [for (final s in rows) Padding(padding: const EdgeInsets.only(bottom: 8), child: _StockCard(s))],
            ),
      ],
    ]);
  }
}

Future<void> _restock(BuildContext context, StockEntry s) async {
  final app = AppState.read(context);
  final usual = app.store(s.preferredStoreId)?.away ?? false ? anyStoreId : s.preferredStoreId;
  final keep = await askWhereListed(context, {s.name: usual});
  if (keep == null || !context.mounted) return;
  final at = keep[s.name] ?? usual;
  showUndo(context, '${s.name} is back on the list for ${app.storeName(at)}', app.lists!.restock(s, at));
}

class _StockCard extends StatelessWidget {
  const _StockCard(this.s);
  final StockEntry s;
  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
        child: Row(spacing: 12, children: [
          ItemPicture(s.name, s.category),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name, style: theme.textTheme.titleMedium),
              Text('Bought by ${app.nameOf(s.lastBoughtBy)} · ${shortDate(s.lastBoughtAt)}\n${app.storeName(s.preferredStoreId)}', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ]),
          ),
          FilledButton.tonal(onPressed: () => _restock(context, s), child: const Text('Running low')),
        ]),
      ),
    );
  }
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _text = TextEditingController();
  Timer? _debounce;
  String _q = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _typed(String v) {
    _debounce?.cancel();
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: 200), () => setState(() => _q = normalize(v)));
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final busy = normalize(_text.text) != _q;
    final items = _q.isEmpty ? <Item>[] : app.items.where((i) => i.nameLower.contains(_q)).toList();
    final stock = _q.isEmpty ? <StockEntry>[] : app.stock.where((s) => s.inStock && normalize(s.name).contains(_q)).toList();
    final open = items.where((i) => i.status == ItemStatus.toBuy || i.status == ItemStatus.notAvailable);
    // A bought item that is in stock already shows as its stock row; older ones show once per name.
    final seen = {...stock.map((s) => normalize(s.name)), ...open.map((i) => i.nameLower)};
    final archived = items.where((i) => (i.status == ItemStatus.bought || i.status == ItemStatus.noLongerNeeded) && seen.add(i.nameLower));
    final none = open.isEmpty && stock.isEmpty && archived.isEmpty;

    Widget row({required Entry of, required Widget status, required String who, required String action, required VoidCallback onAction}) => ListTile(
      leading: ItemPicture(of.name, of.category, photoUrl: of.photoUrl, size: 48),
      title: Text(of.name, style: Theme.of(context).textTheme.titleMedium),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [Text('${app.storeName(of.storeId)} · $who'), status]),
      trailing: TextButton(onPressed: onAction, child: Text(action)),
    );
    Future<void> addAgain(Item i) async {
      final keep = await askWhereListed(context, {i.name: i.storeId});
      if (keep == null || !context.mounted) return;
      final at = keep[i.name] ?? i.storeId;
      showAdded(context, '${i.name} is back on the list', i.name, at, app.addItem(name: i.name, storeId: at, category: i.category, qty: i.qty, notes: i.notes));
    }

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _text, autofocus: true, textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search for a product', border: InputBorder.none, enabledBorder: InputBorder.none, filled: false,
            suffixIcon: _text.text.isEmpty ? null : IconButton(tooltip: 'Clear', icon: const Icon(Icons.close), onPressed: () {
              _text.clear();
              _typed('');
            }),
          ),
          onChanged: _typed,
        ),
        bottom: busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3)) : null,
      ),
      body: ListView(children: [
        const ConnectionNotice(offlineText: "Offline — searching what's saved on this phone"),
        if (_q.isEmpty) const EmptyState(icon: Icons.search, title: 'Type a product, such as banana, milk or denim jacket, to see the shops that sell it'),
        if (!none) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Semantics(container: true, header: true, child: Text('On your lists and at home', style: Theme.of(context).textTheme.titleLarge))),
        for (final i in open)
          row(
            of: i, status: StatusPill(i.status), who: app.namesOf(i.askedBy), action: 'Jump to store',
            onAction: () => Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => ShopScreen(storeId: i.storeId))),
          ),
        for (final s in stock)
          row(of: s, status: const StatusPill(ItemStatus.bought, label: 'In stock'), who: app.nameOf(s.lastBoughtBy), action: 'Restock', onAction: () => _restock(context, s)),
        for (final i in archived)
          row(of: i, status: StatusPill(i.status), who: app.nameOf(i.boughtBy ?? i.addedBy), action: 'Restock', onAction: () => addAgain(i)),
        if (_q.length >= 2) ...[
          ProductResults(_q),
          Center(child: TextButton.icon(icon: const Icon(Icons.add), label: Text("Quick-Add '${tidy(_text.text)}'"), onPressed: () => openItemSheet(context, name: tidy(_text.text)))),
          const SizedBox(height: 24),
        ],
      ]),
    );
  }
}
