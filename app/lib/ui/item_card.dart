import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import 'delete.dart';
import 'item_picture.dart';
import 'quick_add.dart';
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
      _ => 'Added by ${app.nameOf(item.addedBy)}',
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
                _Small(Icons.remove_shopping_cart_outlined, 'Not here', item.name, () => showUndo(context, '${item.name} marked unavailable', lists.notHere(item))),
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

  Future<void> _move(BuildContext context) async {
    final app = AppState.read(context);
    final id = await pickStore(context, exclude: item.storeId);
    if (id == null || !context.mounted) return;
    showUndo(context, 'Moved ${item.name} to ${app.storeName(id)}', app.lists!.backToList(item, storeId: id));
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
