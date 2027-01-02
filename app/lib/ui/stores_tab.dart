import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'assistants.dart';
import 'delete.dart';
import 'item_card.dart';
import 'quick_add.dart';
import 'theme.dart';
import 'stock_and_search.dart';
import 'store_badge.dart';
import 'widgets.dart';

class StoresTab extends StatelessWidget {
  const StoresTab({super.key, required this.openStock});
  final VoidCallback openStock;

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    void show(String title, Iterable<Item> Function(AppState) pick, String empty) =>
        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StatusListScreen(title: title, pick: pick, empty: empty)));
    final stores = app.activeStores;
    final linked = app.connectedApps.map((c) => c.name).toSet();
    // First in line until something is connected, then out of the way but still there to change.
    final assistants = Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: const Icon(Icons.auto_awesome_outlined), trailing: const Icon(Icons.chevron_right),
          title: Text(linked.isEmpty ? 'Connect Gemini, Claude or ChatGPT' : '${linked.join(', ')} connected'),
          subtitle: Text(linked.isEmpty ? 'Then ask it to add things to your list' : 'Change it or add another'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const AssistantsScreen())),
        ),
      ),
    );
    return ListView(padding: const EdgeInsets.only(bottom: 96), children: [
      const ConnectionNotice(),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, backgroundColor: Theme.of(context).colorScheme.surfaceContainerLowest),
          icon: const Icon(Icons.search), label: const Text('Search a product in every shop'),
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SearchScreen())),
        ),
      ),
      if (app.loading) const Skeleton(tiles: true) else ...[
        Padding(
          padding: const EdgeInsets.all(16),
          child: IntrinsicHeight(
            child: Row(spacing: 8, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _Kpi(ItemStatus.toBuy, 'To buy', app.withStatus(ItemStatus.toBuy).length, () => show('To buy', (a) => a.withStatus(ItemStatus.toBuy), 'All stocked up')),
              _Kpi(ItemStatus.bought, 'Bought today', app.boughtToday.length, () => show('Bought today', (a) => a.boughtToday, 'Nothing bought yet today')),
              _Kpi(null, 'In stock', app.stock.where((s) => s.inStock).length, openStock),
              _Kpi(ItemStatus.notAvailable, 'Unavailable', app.withStatus(ItemStatus.notAvailable).length, () => show('Unavailable', (a) => a.withStatus(ItemStatus.notAvailable), 'Nothing is marked unavailable')),
            ]),
          ),
        ),
        if (linked.isEmpty) assistants,
        if (stores.isEmpty)
          EmptyState(icon: Icons.shopping_basket_outlined, title: 'All stocked up — tap + to add an item', action: app.localStores.length < 2 ? 'Find stores near you' : null, onAction: () => pickStore(context))
        else
          for (final s in stores) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: _StoreCard(s)),
        if (linked.isNotEmpty) assistants,
      ],
    ]);
  }
}

class _Kpi extends StatelessWidget {
  const _Kpi(this.status, this.label, this.value, this.onTap);
  final ItemStatus? status;
  final String label;
  final int value;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = status == null ? theme.colorScheme.onSurface : statusLook(context, status!).color;
    return Expanded(
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('$value', style: theme.textTheme.headlineMedium?.copyWith(color: color)),
              Text(label, style: theme.textTheme.labelSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ),
      ),
    );
  }
}

class _StoreCard extends StatelessWidget {
  const _StoreCard(this.store);
  final Store store;
  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    final open = app.withStatus(ItemStatus.toBuy).where((i) => i.storeId == store.id).toList();
    final people = open.expand((i) => i.askedBy).map((u) => app.members.where((m) => m.uid == u).firstOrNull?.name).nonNulls.toSet().take(3).toList();
    void go() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ShopScreen(storeId: store.id)));
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: go,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(spacing: 12, children: [
            Row(spacing: 12, children: [
              StoreBadge(store),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(store.distanceMeters == null ? store.name : '${store.name} · ${app.country.distance(store.distanceMeters!)}', style: theme.textTheme.titleMedium),
                  Text(open.map((i) => i.name).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ]),
              ),
            ]),
            Row(children: [
              Expanded(
                child: Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  StatusPill(ItemStatus.toBuy, label: open.length == 1 ? '1 item' : '${open.length} items'),
                  Semantics(
                    label: 'Requested by ${people.join(', ')}', excludeSemantics: true,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [for (final p in people) Align(widthFactor: .7, child: Avatar(p, radius: 13))]),
                  ),
                ]),
              ),
              FilledButton(onPressed: go, child: const Text('Shop now')),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Every item with one status, across all stores.
class StatusListScreen extends StatelessWidget {
  const StatusListScreen({super.key, required this.title, required this.pick, required this.empty});
  final String title, empty;
  final Iterable<Item> Function(AppState) pick;
  @override
  Widget build(BuildContext context) {
    final items = pick(AppState.of(context)).toList();
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [if (items.isNotEmpty) IconButton(tooltip: 'Choose what to delete', icon: const Icon(Icons.delete_sweep_outlined), onPressed: () => openDeleteScreen(context, (a) => pick(a).toList()))]),
      body: items.isEmpty
          ? Center(child: EmptyState(icon: Icons.inbox_outlined, title: empty))
          : ListView.separated(
              padding: const EdgeInsets.all(16), itemCount: items.length, separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, i) => ItemCard(items[i], key: ValueKey(items[i].id), showStore: true),
            ),
    );
  }
}

/// Shop Mode. No ads, and every change shows before it syncs.
class ShopScreen extends StatefulWidget {
  const ShopScreen({super.key, required this.storeId});
  final String storeId;
  @override
  State<ShopScreen> createState() => _ShopScreenState();
}

class _ShopScreenState extends State<ShopScreen> {
  ItemStatus? _filter = ItemStatus.toBuy;

  Future<void> _reset(List<Item> unavailable) async {
    final lists = AppState.read(context).lists!;
    if (!await confirm(context, title: 'Reset this trip?', body: 'The ${unavailable.length} unavailable ${unavailable.length == 1 ? 'item goes' : 'items go'} back on the list for your next visit. Bought items stay bought.', action: 'Reset trip')) return;
    final undo = [for (final i in unavailable) lists.backToList(i)];
    if (mounted) showUndo(context, 'Trip reset', () => [for (final u in undo) u()]);
  }

  Future<void> _separate(String name) async {
    final app = AppState.read(context);
    if (!await confirm(context, title: 'Separate $name?', body: 'We combined two entries for $name into one. This brings both back, each with its own items.', action: 'Separate')) return;
    try {
      await app.api.separateStores(app.household!.id, widget.storeId);
      if (mounted) showMessage(context, '$name is two shops again');
    } on AppError catch (e) {
      if (mounted) showMessage(context, e.message);
    }
  }

  List<Item> _all(AppState app) => app.items.where((i) => i.storeId == widget.storeId && (i.status != ItemStatus.bought || DateUtils.isSameDay(i.boughtAt, DateTime.now()))).toList();
  List<Item> _shown(AppState app) => app.byAisle(_all(app).where((i) => _filter == null || i.status == _filter));

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final store = app.store(widget.storeId);
    final all = _all(app), shown = _shown(app);
    final unavailable = all.where((i) => i.status == ItemStatus.notAvailable).toList();
    final pending = all.where((i) => i.pending).length;
    final name = app.storeName(widget.storeId);
    return Scaffold(
      appBar: AppBar(
        title: Text(name),
        actions: [
          Tooltip(
            message: pending == 0 ? 'All changes are synced' : '$pending changes are waiting to sync',
            child: Row(spacing: 4, children: [
              Icon(pending == 0 ? Icons.cloud_done_outlined : Icons.cloud_upload_outlined, size: 18),
              Text(pending == 0 ? 'Synced' : 'Pending $pending', style: Theme.of(context).textTheme.labelLarge),
            ]),
          ),
          if (store != null && store.id != anyStoreId)
            IconButton(tooltip: 'Directions to $name', icon: const Icon(Icons.directions_outlined), onPressed: () => launchUrl(store.mapsUri, mode: LaunchMode.externalApplication)),
          PopupMenuButton<void>(itemBuilder: (_) => [
            PopupMenuItem(enabled: shown.isNotEmpty, onTap: () => openDeleteScreen(context, _shown), child: const Text('Choose what to delete')),
            PopupMenuItem(enabled: unavailable.isNotEmpty, onTap: () => _reset(unavailable), child: const Text('Reset trip')),
            if (app.isCombined(widget.storeId) && app.isAdmin) PopupMenuItem(onTap: () => _separate(name), child: const Text('Separate combined shops')),
          ]),
        ],
      ),
      floatingActionButton: FloatingActionButton(tooltip: 'Add an item for $name', onPressed: () => openItemSheet(context, storeId: widget.storeId), child: const Icon(Icons.add)),
      body: Column(children: [
        const ConnectionNotice(),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(spacing: 8, children: [
            for (final s in [ItemStatus.toBuy, ItemStatus.notAvailable, ItemStatus.bought, null])
              ChoiceChip(
                label: Text('${s?.label ?? 'All'} ${s == null ? all.length : all.where((i) => i.status == s).length}'),
                selected: _filter == s, onSelected: (_) => setState(() => _filter = s),
              ),
          ]),
        ),
        Expanded(
          child: app.loading
              ? const SingleChildScrollView(child: Skeleton(rows: 5))
              : shown.isEmpty
              ? SingleChildScrollView(
                  child: _filter == ItemStatus.toBuy
                      ? EmptyState(icon: Icons.celebration_outlined, title: 'Nothing left at $name! Finish Trip?', action: 'Finish trip', onAction: () => Navigator.pop(context))
                      : const EmptyState(icon: Icons.inbox_outlined, title: 'Nothing here'),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 96), itemCount: shown.length, separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, i) {
                    final aisle = app.aisleOf(shown[i]);
                    return Column(key: ValueKey(shown[i].id), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (i == 0 || aisle != app.aisleOf(shown[i - 1]))
                        Padding(
                          padding: EdgeInsets.only(top: i == 0 ? 0 : 12, bottom: 8),
                          child: Semantics(
                            container: true,
                            header: true,
                            child: Text('${aisle.label} · ${shown.where((x) => app.aisleOf(x) == aisle).length}', style: Theme.of(context).textTheme.titleMedium),
                          ),
                        ),
                      ItemCard(shown[i]),
                    ]);
                  },
                ),
        ),
      ]),
    );
  }
}
