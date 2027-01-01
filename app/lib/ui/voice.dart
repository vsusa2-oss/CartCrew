import 'package:material_ui/material_ui.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/parse_items.dart';
import 'quick_add.dart';
import 'widgets.dart';

/// Speak, type or paste a list, check what was understood, then add it all at once.
Future<void> openVoiceSheet(BuildContext context, {String? text}) => showModalBottomSheet<void>(
  context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => _VoiceSheet(text: text),
);

class _VoiceSheet extends StatefulWidget {
  const _VoiceSheet({this.text});
  final String? text;
  @override
  State<_VoiceSheet> createState() => _VoiceSheetState();
}

class _VoiceSheetState extends State<_VoiceSheet> {
  late final _text = TextEditingController(text: widget.text);
  final _speech = SpeechToText();
  bool _listening = false;
  String? _problem;
  final _left = <String>{};
  final _stores = <String, String>{};

  Future<void> _listen() async {
    if (_listening) return _speech.stop();
    try {
      final ok = await _speech.initialize(
        onStatus: (s) => mounted ? setState(() => _listening = s == 'listening') : null,
        onError: (_) => mounted ? setState(() => _problem = "Didn't catch that. Tap the mic to try again, or type below.") : null,
      );
      if (!mounted) return;
      if (!ok) return setState(() => _problem = "The mic isn't available. Type or paste your list instead.");
      setState(() => _problem = null);
      await _speech.listen(onResult: (r) => setState(() => _text.text = r.recognizedWords));
    } catch (_) {
      if (mounted) setState(() => _problem = "The mic isn't available. Type or paste your list instead.");
    }
  }

  @override
  void dispose() {
    _speech.cancel();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    final found = parseItems(_text.text, app.stores);
    final chosen = found.where((i) => !_left.contains(i.name)).toList();
    String storeOf(ParsedItem i) => _stores[i.name] ?? i.storeId ?? anyStoreId;

    void add() {
      final undo = [for (final i in chosen) app.lists!.add(name: i.name, storeId: storeOf(i), category: guessCategory(i.name), qty: i.qty, notes: i.notes)];
      showUndo(context, chosen.length == 1 ? 'Added ${chosen.first.name}' : 'Added ${chosen.length} items', () => [for (final u in undo) u()]);
      Navigator.pop(context);
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
        Text('Say it or paste it', style: theme.textTheme.titleLarge),
        Center(
          child: IconButton.filled(
            tooltip: _listening ? 'Stop listening' : 'Start listening', iconSize: 36, padding: const EdgeInsets.all(20),
            style: IconButton.styleFrom(backgroundColor: _listening ? theme.colorScheme.error : null),
            onPressed: _listen, icon: Icon(_listening ? Icons.stop : Icons.mic),
          ),
        ),
        Text(_problem ?? (_listening ? 'Listening…' : 'Try "Paneer at Desi Bazaar and eggs at HEB"'), textAlign: TextAlign.center),
        TextField(controller: _text, minLines: 2, maxLines: 6, maxLength: 3000, decoration: const InputDecoration(labelText: 'Your list', counterText: '', alignLabelWithHint: true), onChanged: (_) => setState(() {})),
        if (found.isNotEmpty) Text('Check before adding', style: theme.textTheme.labelLarge),
        for (final i in found)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading, value: !_left.contains(i.name),
            onChanged: (v) => setState(() => v! ? _left.remove(i.name) : _left.add(i.name)),
            title: Text(i.name),
            subtitle: Text([?i.qty, ?i.notes, if (app.stockFor(i.name)?.inStock ?? false) 'already in stock at home'].join(' · ')),
            secondary: TextButton(
              onPressed: () async {
                final id = await pickStore(context);
                if (id != null && mounted) setState(() => _stores[i.name] = id);
              },
              child: Text(app.storeName(storeOf(i))),
            ),
          ),
        FilledButton(onPressed: chosen.isEmpty ? null : add, child: Text(chosen.length < 2 ? 'Add to list' : 'Add ${chosen.length} items')),
      ]),
    );
  }
}
