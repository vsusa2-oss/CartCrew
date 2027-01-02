import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'item_picture.dart';
import 'quick_add.dart';
import 'store_badge.dart';
import 'widgets.dart';

/// Where each unit starts and how it counts up, when that isn't one by one. The units are in functions/src/search.ts.
const _starts = {'g': 200, 'ml': 500, 'oz': 8}, _steps = {'g': 100, 'ml': 250, 'oz': 4};

String _number(num n) => n == n.roundToDouble() ? '${n.round()}' : '$n';

/// "200 g", "1 tube", "3 loaves".
String amountText(num n, String unit) {
  if (n <= 1 || const {'g', 'kg', 'ml', 'L', 'lb', 'oz', 'dozen'}.contains(unit)) return '${_number(n)} $unit';
  return '${_number(n)} ${unit == 'loaf' ? 'loaves' : unit.endsWith('x') || unit.endsWith('ch') ? '${unit}es' : '${unit}s'}';
}

/// What shops near the home sell for [query], one card for each shop.
class ProductResults extends StatefulWidget {
  const ProductResults(this.query, {super.key});
  final String query;
  @override
  State<ProductResults> createState() => _ProductResultsState();
}

class _ProductResultsState extends State<ProductResults> {
  Timer? _wait;
  List<Product>? _found;
  String? _error;
  int _picked = 0;

  @override
  void initState() {
    super.initState();
    _soon();
  }

  /// Not for every letter.
  void _soon() => _wait = Timer(const Duration(milliseconds: 600), _search);

  @override
  void didUpdateWidget(ProductResults old) {
    super.didUpdateWidget(old);
    if (old.query == widget.query) return;
    _wait?.cancel();
    _found = null;
    _error = null;
    _soon();
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  Future<void> _search() async {
    final query = widget.query, app = AppState.read(context);
    setState(() => _error = null);
    List<Product>? found;
    String? error;
    try {
      found = await app.products(query);
    } on AppError catch (e) {
      error = e.message;
    } catch (_) {
      error = "We couldn't search the shops just now.";
    }
    if (!mounted || query != widget.query) return;
    setState(() {
      _found = found;
      _error = error;
      _picked = 0;
    });
  }

  Future<void> _choose(Product p, LikelyStore s) async {
    final wanted = await showModalBottomSheet<({String qty, String? notes})>(context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => _AmountSheet(p, s));
    if (wanted == null || !mounted) return;
    final app = AppState.read(context);
    final keep = await askWhereListed(context, {p.name: s.id});
    if (keep == null || !mounted) return;
    final storeId = keep[p.name] ?? s.id ?? app.lists!.addNearbyStore(s.nearby!, app.stores);
    final undo = app.addItem(name: p.name, storeId: storeId, category: p.category, qty: wanted.qty, notes: wanted.notes);
    showAdded(context, 'Added ${p.name}, ${wanted.qty}, to ${keep[p.name] == null ? s.name : app.storeName(storeId)}', p.name, storeId, undo);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), theme = Theme.of(context), found = _found;
    final quiet = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget page(List<Widget> children) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
        Semantics(container: true, header: true, child: Text('At shops near you', style: theme.textTheme.titleLarge)),
        ...children,
      ]),
    );

    if (_error != null) return page([ErrorLine(_error!), OutlinedButton(onPressed: _search, child: const Text('Try again'))]);
    if (found == null) {
      return page(app.online
          ? [Semantics(liveRegion: true, child: Text('Looking in the shops near you…', style: quiet)), const LinearProgressIndicator()]
          : [Text('Searching the shops needs a connection.', style: quiet)]);
    }
    if (found.every((p) => p.stores.isEmpty)) return page([Text('We don\'t know a shop near you that sells "${widget.query}".', style: quiet)]);
    final product = found[_picked];
    return page([
      if (found.length > 1)
        Wrap(spacing: 8, children: [
          for (final (i, p) in found.indexed) ChoiceChip(label: Text(p.name), selected: i == _picked, onSelected: (_) => setState(() => _picked = i)),
        ]),
      Text(product.stores.isEmpty ? "We don't know a shop near you that sells this." : 'Shops that usually sell it. Tap one to choose how much.', style: quiet),
      for (final s in product.stores) _ResultCard(product, s, onTap: () => _choose(product, s)),
    ]);
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard(this.product, this.store, {required this.onTap});
  final Product product;
  final LikelyStore store;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final listed = app.listed(product.name).where((i) => i.storeId == (store.id ?? store.nearby?.placeId)).firstOrNull;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(spacing: 12, children: [
            ItemPicture(product.name, product.category, emoji: product.emoji, size: (MediaQuery.sizeOf(context).width * .28).clamp(80, 120), canOpen: false),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 4, children: [
                Text(product.name, style: theme.textTheme.titleMedium),
                Row(spacing: 8, children: [
                  StoreBadge.named(store.name, store.category, size: 24),
                  Expanded(child: Text([store.name, if (store.distanceMeters case final m?) app.country.distance(m)].join(' · '))),
                ]),
                if (product.details.isNotEmpty) Text(product.details, style: small),
                if (listed != null) Text(['On the list', ?listed.qty].join(' · '), style: small?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
              ]),
            ),
            Icon(listed == null ? Icons.add_circle : Icons.check_circle, size: 32, color: theme.colorScheme.primary),
          ]),
        ),
      ),
    );
  }
}

/// How much of [product], in the units it is sold by.
class _AmountSheet extends StatefulWidget {
  const _AmountSheet(this.product, this.store);
  final Product product;
  final LikelyStore store;
  @override
  State<_AmountSheet> createState() => _AmountSheetState();
}

class _AmountSheetState extends State<_AmountSheet> {
  late final _units = widget.product.units.isEmpty ? const ['piece'] : widget.product.units;
  late String _unit = _units.first;
  late final _count = TextEditingController(text: '${_starts[_unit] ?? 1}');
  final _notes = TextEditingController();
  String? _size;

  @override
  void dispose() {
    _count.dispose();
    _notes.dispose();
    super.dispose();
  }

  num? get _n {
    final n = num.tryParse(_count.text.trim().replaceAll(',', '.'));
    return n != null && n > 0 && n < 100000 ? n : null;
  }

  num _next(int by) => (_n ?? 0) + by * (_steps[_unit] ?? 1);
  void _step(int by) => setState(() => _count.text = _number(_next(by)));

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), theme = Theme.of(context), p = widget.product, s = widget.store, n = _n;
    final small = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final stock = app.atHome(p.name);
    final notes = [if (_size != null) 'size $_size', if (tidy(_notes.text).isNotEmpty) tidy(_notes.text)].join(', ');
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
        Row(spacing: 16, children: [
          ItemPicture(p.name, p.category, emoji: p.emoji, size: (MediaQuery.sizeOf(context).width * .36).clamp(104, 160)),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [
              Text(p.name, style: theme.textTheme.titleLarge),
              Row(spacing: 8, children: [StoreBadge.named(s.name, s.category, size: 28), Expanded(child: Text(s.name, style: theme.textTheme.titleMedium))]),
              if (p.details.isNotEmpty) Text(p.details, style: small),
            ]),
          ),
        ]),
        Text("Usually sold here. CartCrew can't see this shop's shelves or prices.", style: small),
        if (stock != null) Text('Already in stock at home, bought by ${app.nameOf(stock.lastBoughtBy)}. You can still add more.'),
        Text('How much?', style: theme.textTheme.labelLarge),
        if (_units.length > 1)
          Wrap(spacing: 8, children: [
            for (final u in _units)
              ChoiceChip(
                label: Text(u), selected: u == _unit,
                onSelected: (_) => setState(() {
                  _unit = u;
                  _count.text = '${_starts[u] ?? 1}';
                }),
              ),
          ]),
        Row(mainAxisAlignment: MainAxisAlignment.center, spacing: 12, children: [
          IconButton.filledTonal(tooltip: 'Less', iconSize: 28, onPressed: _next(-1) > 0 ? () => _step(-1) : null, icon: const Icon(Icons.remove)),
          SizedBox(
            width: 120,
            child: TextField(
              controller: _count, maxLength: 6, textAlign: TextAlign.center, keyboardType: const TextInputType.numberWithOptions(decimal: true), style: theme.textTheme.headlineSmall,
              decoration: InputDecoration(labelText: 'Amount', counterText: '', errorText: n == null ? 'Type a number' : null), onChanged: (_) => setState(() {}),
            ),
          ),
          IconButton.filledTonal(tooltip: 'More', iconSize: 28, onPressed: () => _step(1), icon: const Icon(Icons.add)),
        ]),
        if (p.sizes.isNotEmpty) ...[
          Text('Size', style: theme.textTheme.labelLarge),
          Wrap(spacing: 8, children: [
            for (final z in p.sizes) ChoiceChip(label: Text(z), selected: z == _size, onSelected: (on) => setState(() => _size = on ? z : null)),
          ]),
        ],
        TextField(
          controller: _notes, maxLength: 200, textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Brand, colour or notes (optional)', counterText: ''), onChanged: (_) => setState(() {}),
        ),
        FilledButton(
          onPressed: n == null ? null : () => Navigator.pop(context, (qty: amountText(n, _unit), notes: notes.isEmpty ? null : notes)),
          child: Text(n == null ? 'Add to list' : 'Add ${amountText(n, _unit)} to ${s.name}'),
        ),
      ]),
    );
  }
}
