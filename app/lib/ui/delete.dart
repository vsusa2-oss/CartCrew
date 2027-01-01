import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import 'item_picture.dart';
import 'widgets.dart';

/// Removes things from the list or from Home Stock at once, with a few seconds to change your mind.
void deleteWithUndo(BuildContext context, List<Entry> gone) => showUndo(
  context, gone.length == 1 ? 'Deleted ${gone.single.name}' : 'Deleted ${gone.length} items', AppState.read(context).deleteSoon(gone.map((e) => e.id)));

void openDeleteScreen(BuildContext context, List<Entry> Function(AppState) pick, {String? first}) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DeleteScreen(pick: pick, first: first)));

/// Tick some, or all, and delete them together.
class DeleteScreen extends StatefulWidget {
  const DeleteScreen({super.key, required this.pick, this.first});
  final List<Entry> Function(AppState) pick;
  final String? first;
  @override
  State<DeleteScreen> createState() => _DeleteScreenState();
}

class _DeleteScreenState extends State<DeleteScreen> {
  late final _ticked = {?widget.first};

  Future<void> _delete(List<Entry> gone) async {
    if (gone.length > 1 && !await confirm(context, title: 'Delete ${gone.length} items?', body: 'They disappear for everyone at home.', action: 'Delete')) return;
    if (!mounted) return;
    deleteWithUndo(context, gone);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final all = widget.pick(app);
    final gone = all.where((e) => _ticked.contains(e.id)).toList();
    final every = all.isNotEmpty && gone.length == all.length;
    return Scaffold(
      appBar: AppBar(title: const Text('Choose what to delete')),
      body: all.isEmpty
          ? const Center(child: EmptyState(icon: Icons.inbox_outlined, title: 'Nothing here'))
          : ListView(children: [
              CheckboxListTile(
                controlAffinity: ListTileControlAffinity.leading, tristate: true, value: every ? true : (gone.isEmpty ? false : null),
                title: Text('Select all ${all.length}'),
                onChanged: (_) => setState(() => every ? _ticked.clear() : _ticked.addAll(all.map((e) => e.id))),
              ),
              const Divider(height: 1),
              for (final e in all)
                CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading, value: _ticked.contains(e.id),
                  title: Text(e.name), subtitle: Text(app.storeName(e.storeId)),
                  secondary: ItemPicture(e.name, e.category, photoUrl: e.photoUrl, size: 44, canOpen: false),
                  onChanged: (v) => setState(() => v! ? _ticked.add(e.id) : _ticked.remove(e.id)),
                ),
            ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: gone.isEmpty ? null : () => _delete(gone), icon: const Icon(Icons.delete_outline),
            label: Text(gone.isEmpty ? 'Delete' : 'Delete ${gone.length} ${gone.length == 1 ? 'item' : 'items'}'),
          ),
        ),
      ),
    );
  }
}
