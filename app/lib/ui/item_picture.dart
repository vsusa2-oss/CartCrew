import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/models.dart';

/// The family's own photo, or else a generic picture of the product, or else an icon for its kind.
class ItemPicture extends StatelessWidget {
  const ItemPicture(this.name, this.category, {super.key, this.photoUrl, this.size = 52, this.canOpen = true});
  final String name;
  final Category category;
  final String? photoUrl;
  final double size;
  final bool canOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final found = photoUrl == null ? AppState.of(context).picture(name) : null;
    final icon = ColoredBox(
      color: scheme.secondaryContainer,
      child: Icon(switch (category) {
        Category.groceries => Icons.local_grocery_store_outlined,
        Category.pharmacy => Icons.medication_outlined,
        Category.clothing => Icons.checkroom_outlined,
        Category.home => Icons.chair_outlined,
        Category.hardware => Icons.handyman_outlined,
        Category.other => Icons.inventory_2_outlined,
      }, size: size * .5, color: scheme.onSecondaryContainer),
    );
    Widget image(BoxFit fit, Widget fallback) => photoUrl != null
        ? Image.network(photoUrl!, fit: fit, errorBuilder: (_, _, _) => fallback)
        : Image.memory(found!, fit: fit, gaplessPlayback: true, errorBuilder: (_, _, _) => fallback);
    final has = photoUrl != null || found != null;
    final tile = ExcludeSemantics(child: SizedBox.square(dimension: size, child: ClipRRect(borderRadius: BorderRadius.circular(10), child: has ? image(BoxFit.cover, icon) : icon)));
    if (!has || !canOpen) return tile;
    return Semantics(
      button: true, label: 'Picture of $name',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(name),
            content: Column(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
              ClipRRect(borderRadius: BorderRadius.circular(12), child: image(BoxFit.contain, const Icon(Icons.image_not_supported_outlined))),
              if (found != null) Text('Example picture made by AI', style: Theme.of(context).textTheme.bodySmall),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            ],
          ),
        ),
        child: tile,
      ),
    );
  }
}
