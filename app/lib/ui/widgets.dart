import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/lists.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'theme.dart';

/// Shows a 5-second Undo for a change that was just made.
void showUndo(BuildContext context, String message, Undo undo) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message), duration: const Duration(seconds: 5), persist: false,
      action: SnackBarAction(label: 'Undo', onPressed: undo),
    ));
}

void showMessage(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

/// Runs a server action behind a button, with a spinner while it runs and the error below it.
class ActionButton extends StatefulWidget {
  const ActionButton({super.key, required this.label, required this.onPressed, this.icon, this.outlined = false});
  final String label;
  final IconData? icon;
  final bool outlined;
  final Future<void> Function()? onPressed;
  @override
  State<ActionButton> createState() => _ActionButtonState();
}

class _ActionButtonState extends State<ActionButton> {
  bool _busy = false;
  String? _error;

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onPressed!();
    } on AppError catch (e) {
      if (e.code != 'cancelled') _error = e.message;
    } catch (_) {
      _error = 'Something went wrong. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = widget.onPressed == null || _busy ? null : _run;
    final child = _busy
        ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5, semanticsLabel: 'Working'))
        : Row(mainAxisSize: MainAxisSize.min, children: [
            if (widget.icon != null) ...[Icon(widget.icon, size: 20), const SizedBox(width: 8)],
            Flexible(child: Text(widget.label, textAlign: TextAlign.center)),
          ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      widget.outlined ? OutlinedButton(onPressed: onPressed, child: child) : FilledButton(onPressed: onPressed, child: child),
      if (_error != null) ErrorLine(_error!),
    ]);
  }
}

class ErrorLine extends StatelessWidget {
  const ErrorLine(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ),
  );
}

class StoreBadge extends StatelessWidget {
  const StoreBadge(this.store, {super.key, this.size = 44});
  final Store store;
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: size, height: size, alignment: Alignment.center,
      decoration: BoxDecoration(color: store.id == anyStoreId ? Theme.of(context).colorScheme.onSurfaceVariant : colorFor(store.name), borderRadius: BorderRadius.circular(size * .28)),
      child: store.id == anyStoreId
          ? Icon(Icons.storefront, color: Theme.of(context).colorScheme.surface, size: size * .5)
          : Text(store.name.characters.first.toUpperCase(), style: TextStyle(fontFamily: 'Bricolage', color: Colors.white, fontSize: size * .5, fontVariations: const [FontVariation('wght', 700)])),
    ),
  );
}

class Avatar extends StatelessWidget {
  const Avatar(this.name, {super.key, this.radius = 20});
  final String name;
  final double radius;
  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: radius, backgroundColor: colorFor(name),
    child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(), style: TextStyle(color: Colors.white, fontSize: radius * .9), textScaler: TextScaler.noScaling),
  );
}

class StatusPill extends StatelessWidget {
  const StatusPill(this.status, {super.key, this.label});
  final ItemStatus status;
  final String? label;
  @override
  Widget build(BuildContext context) {
    final look = statusLook(context, status);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(look.icon, size: 16, color: look.color),
      const SizedBox(width: 4),
      Flexible(child: Text(label ?? status.label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: look.color))),
    ]);
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
    child: Column(children: [
      Icon(icon, size: 48, color: Theme.of(context).colorScheme.primary),
      const SizedBox(height: 16),
      Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
      if (action != null) ...[const SizedBox(height: 16), FilledButton(onPressed: onAction, child: Text(action!))],
    ]),
  );
}

/// Grey blocks in the shape of the content that is loading.
class Skeleton extends StatelessWidget {
  const Skeleton({super.key, this.tiles = false, this.rows = 3});
  final bool tiles;
  final int rows;
  @override
  Widget build(BuildContext context) {
    Widget block(double h) => Container(height: h, decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(16)));
    return Semantics(
      label: 'Loading',
      child: _Pulse(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            if (tiles) Row(spacing: 8, children: [for (var i = 0; i < 4; i++) Expanded(child: block(84))]),
            for (var i = 0; i < rows; i++) Padding(padding: const EdgeInsets.only(top: 12), child: block(92)),
          ]),
        ),
      ),
    );
  }
}

class _Pulse extends StatefulWidget {
  const _Pulse({required this.child});
  final Widget child;
  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900), lowerBound: .45);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _c.value = 1 : _c.repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _c, child: widget.child);
}

/// The amber strip and the retry card that sit above any list.
class ConnectionNotice extends StatelessWidget {
  const ConnectionNotice({super.key, this.offlineText = 'Offline — changes sync automatically'});
  final String offlineText;
  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    if (!app.online) {
      return Semantics(
        liveRegion: true,
        child: Container(
          width: double.infinity, color: const Color(0xFFFFD78A), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(spacing: 8, children: [
            const Icon(Icons.cloud_off, size: 18, color: Color(0xFF3D2A00)),
            Expanded(child: Text(offlineText, style: const TextStyle(color: Color(0xFF3D2A00)))),
          ]),
        ),
      );
    }
    if (!app.failed) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: ListTile(
        leading: const Icon(Icons.sync_problem), title: const Text("Couldn't refresh your lists"),
        trailing: TextButton(onPressed: app.retry, child: const Text('Retry')),
      ),
    );
  }
}

Future<bool> confirm(BuildContext context, {required String title, required String body, required String action}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title), content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    ) ??
    false;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String shortDate(DateTime d) => '${_months[d.month - 1]} ${d.day}';
String ago(DateTime d) {
  final t = DateTime.now().difference(d);
  if (t.inMinutes < 1) return 'just now';
  if (t.inHours < 1) return '${t.inMinutes} min ago';
  if (t.inDays < 1) return '${t.inHours} h ago';
  return t.inDays < 7 ? '${t.inDays} d ago' : shortDate(d);
}
