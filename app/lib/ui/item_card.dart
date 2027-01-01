import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import 'delete.dart';
import 'item_picture.dart';
import 'quick_add.dart';
import 'store_badge.dart';
import 'widgets.dart';

/// One item with its one-tap actions. Open items show Bought, Not here, Edit and Delete.
class ItemCard extends StatelessWidget {
  const ItemCard(this.item, {super.key, this.showStore = false});
  final Item item;
  final bool showStore;

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    final lists = app.lists;
    final also = item.alsoTappedBy.map(app.nameOf).join(', ');
    final who = switch (item.status) {
      ItemStatus.bought => 'Bought by ${app.nameOf(item.boughtBy)}${also.isEmpty ? '' : ' (also tapped by $also)'} · ${shortDate(item.boughtAt ?? item.updatedAt)}',
      _ => 'Added by ${app.namesOf(item.askedBy)}',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 12, children: [
            ItemPicture(item.name, item.category, photoUrl: item.photoUrl),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
                Text(item.name, style: theme.textTheme.titleMedium?.copyWith(decoration: item.status == ItemStatus.bought ? TextDecoration.lineThrough : null)),
                if (item.details.isNotEmpty) Text(item.details),
                Text(showStore ? '${app.storeName(item.storeId)} · $who' : who, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ]),
            ),
            if (item.linkUrl != null) IconButton(tooltip: 'Open link for ${item.name}', icon: const Icon(Icons.link), onPressed: () => launchUrl(Uri.parse(item.linkUrl!), mode: LaunchMode.externalApplication)),
            if (item.pending) const Tooltip(message: 'Waiting to sync', child: Icon(Icons.cloud_upload_outlined, size: 18)),
            if (item.status != ItemStatus.toBuy) StatusPill(item.status),
          ]),
          const SizedBox(height: 8),
          if (lists != null)
            switch (item.status) {
              ItemStatus.toBuy => Row(spacing: 4, children: [
                Expanded(
                  flex: 4,
                  child: FilledButton(
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                    onPressed: () => showUndo(context, 'Bought ${item.name}. Added to Home Stock.', lists.buy(item, app.stockFor(item.name))),
                    child: const FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [Icon(Icons.check, size: 20), Text('Bought')])),
                  ),
                ),
                _Small(Icons.remove_shopping_cart_outlined, 'Not here', item.name, () => _notHere(context)),
                _Small(Icons.edit_outlined, 'Edit', item.name, () => openItemSheet(context, item: item)),
                _Small(Icons.delete_outline, 'Delete', item.name, () => deleteWithUndo(context, [item])),
              ]),
              ItemStatus.notAvailable => Row(spacing: 8, children: [
                Expanded(child: FilledButton.tonal(onPressed: () => _move(context), child: const Text('Move to another store'))),
                OutlinedButton(onPressed: () => showUndo(context, '${item.name} is back on the list', lists.backToList(item)), child: const Text('Try again')),
                _Delete(item),
              ]),
              _ => Align(alignment: Alignment.centerRight, child: _Delete(item)),
            },
        ]),
      ),
    );
  }

  Future<void> _notHere(BuildContext context) async {
    final app = AppState.read(context);
    final to = await showModalBottomSheet<String>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => _NotHereSheet(item));
    if (to == null || !context.mounted) return;
    if (to == _nowhere) return showUndo(context, '${item.name} is not available anywhere', app.lists!.notAnywhere(item));
    if (to == _another) return _move(context);
    showUndo(context, 'Moved ${item.name} to ${app.storeName(to)}', app.lists!.backToList(item, storeId: to));
  }

  Future<void> _move(BuildContext context) async {
    final app = AppState.read(context);
    final id = await pickStore(context, exclude: item.storeId);
    if (id == null || !context.mounted) return;
    showUndo(context, 'Moved ${item.name} to ${app.storeName(id)}', app.lists!.backToList(item, storeId: id));
  }
}

const _nowhere = '/nowhere', _another = '/another'; // ids never hold a slash

/// Asks where else to get something that a shop didn't have.
class _NotHereSheet extends StatelessWidget {
  const _NotHereSheet(this.item);
  final Item item;
  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), theme = Theme.of(context);
    final others = AppState.byDistance(app.localStores.where((s) => s.id != item.storeId && s.id != anyStoreId));
    final here = item.storeId == anyStoreId ? '' : ' at ${app.storeName(item.storeId)}';
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
        child: Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${item.name} isn\'t available$here', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          const Text('Pick another shop, and it moves to that list.'),
          const SizedBox(height: 8),
          Flexible(child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
          for (final s in others)
            ListTile(
              contentPadding: EdgeInsets.zero, leading: StoreBadge(s, size: 40), title: Text(s.name),
              subtitle: s.distanceMeters == null ? null : Text(app.country.distance(s.distanceMeters!)), onTap: () => Navigator.pop(context, s.id),
            ),
          ListTile(contentPadding: EdgeInsets.zero, leading: const CircleAvatar(child: Icon(Icons.search)), title: const Text('Find another shop'), onTap: () => Navigator.pop(context, _another)),
          ])),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: () => Navigator.pop(context, _nowhere), icon: const Icon(Icons.remove_shopping_cart_outlined), label: const Text('Not available anywhere')),
        ])),
      ),
    );
  }
}

class _Delete extends StatelessWidget {
  const _Delete(this.item);
  final Item item;
  @override
  Widget build(BuildContext context) => IconButton(tooltip: 'Delete ${item.name}', icon: const Icon(Icons.delete_outline), onPressed: () => deleteWithUndo(context, [item]));
}

class _Small extends StatelessWidget {
  const _Small(this.icon, this.label, this.itemName, this.onTap);
  final IconData icon;
  final String label, itemName;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Expanded(
    flex: 3,
    child: Semantics(
      button: true, label: '$label: $itemName', excludeSemantics: true, onTap: onTap,
      child: InkWell(
        borderRadius: BorderRadius.circular(12), onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, spacing: 2, children: [
            Icon(icon, size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelMedium),
          ]),
        ),
      ),
    ),
  );
}
